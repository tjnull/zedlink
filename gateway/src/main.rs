#[cfg(windows)]
mod windows_ipc;
#[cfg(unix)]
use std::{
    fs::{DirBuilder, Permissions},
    os::unix::fs::{DirBuilderExt, FileTypeExt, PermissionsExt},
};
#[cfg(windows)]
use tokio::net::TcpStream as LocalStream;
#[cfg(unix)]
use tokio::net::{UnixListener, UnixStream as LocalStream};

fn private(path: &Path) -> bool {
    #[cfg(windows)]
    {
        windows_ipc::private(path)
    }
    #[cfg(unix)]
    {
        fs::symlink_metadata(path)
            .is_ok_and(|m| !m.is_symlink() && m.permissions().mode() & 0o077 == 0)
    }
}

async fn connect_local(path: impl AsRef<Path>) -> std::io::Result<LocalStream> {
    #[cfg(unix)]
    {
        LocalStream::connect(path).await
    }
    #[cfg(windows)]
    {
        let path = path.as_ref().to_owned();
        let stream = tokio::task::spawn_blocking(move || windows_ipc::connect(&path)).await??;
        stream.set_nonblocking(true)?;
        LocalStream::from_std(stream)
    }
}

mod agent_artwork;
mod delivery;
mod fcm;
mod host;
mod live_activity;
mod notices;
mod page_preview;

use notices::{MAX_NOTICES, Notice, NoticeKind, Observation, ThreadScope, unix_seconds};

use anyhow::{Context, Result, bail};
use axum::{
    Json, Router,
    body::{Body, Bytes},
    extract::{
        DefaultBodyLimit, Path as AxumPath, Query, State, WebSocketUpgrade,
        ws::{Message, WebSocket},
    },
    http::{HeaderMap, HeaderName, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use axum_server::tls_rustls::RustlsConfig;
use base64::{
    Engine as _,
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
};
use futures_util::{SinkExt, StreamExt, stream};
use isahc::{
    HttpClient,
    config::{RedirectPolicy, VersionNegotiation},
    prelude::*,
};
use jwt_simple::prelude::*;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, OpenOptions},
    io::Write,
    net::{IpAddr, SocketAddr},
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};
use subtle::ConstantTimeEq;
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    sync::{Mutex, Notify, Semaphore, broadcast},
    task::JoinSet,
};
use uuid::Uuid;
use web_push::{
    ContentEncoding, IsahcWebPushClient, SubscriptionInfo, Urgency, VapidSignatureBuilder,
    WebPushClient, WebPushError, WebPushMessageBuilder,
};

const MAX_RPC: usize = 2 * 1024 * 1024;
const MAX_PROBE_RESPONSE: u64 = 4 * 1024 * 1024;
const PAIR_TTL: Duration = Duration::from_secs(300);
const MAX_DEVICES: usize = 32;
const MAX_WEBSOCKETS: usize = 64;
const MAX_DIAGRAM_SOURCE: usize = 8 * 1024;
const MAX_DIAGRAM_PNG: usize = 700 * 1024;
const EVENT_POLL: Duration = Duration::from_secs(1);
const NOTIFICATION_POLL: Duration = Duration::from_secs(2);
const PUSH_TIMEOUT: Duration = Duration::from_secs(12);

#[derive(Clone)]
struct Gateway(Arc<Inner>);
struct Inner {
    directory: PathBuf,
    targets: std::sync::RwLock<Vec<ProbeTarget>>,
    tls_identities: Vec<TlsIdentity>,
    persisted: Mutex<Persisted>,
    visible_notice_scopes: Mutex<HashMap<ThreadScope, String>>,
    push_failures: Mutex<HashMap<Uuid, u64>>,
    activities: Mutex<live_activity::Subscriptions>,
    web_tests: Mutex<HashMap<Uuid, WebPushTest>>,
    apns_tests: Mutex<HashMap<Uuid, (Uuid, &'static str)>>,
    pairing: Mutex<Option<Pairing>>,
    pairing_updates: broadcast::Sender<PairingUpdate>,
    probe_limit: Arc<Semaphore>,
    websocket_limit: Arc<Semaphore>,
    diagram_limit: Arc<Semaphore>,
    preview_limit: Semaphore,
    last_wake: Mutex<Option<Instant>>,
    shutdown: Arc<Notify>,
    push_client: IsahcWebPushClient,
    apns: Option<ApnsProvider>,
    fcm: Option<fcm::Provider>,
}
struct ApnsProvider {
    topic: String,
    team_id: String,
    key_id: String,
    key_pem: String,
    cached_token: std::sync::Mutex<Option<(Instant, String)>>,
    client: HttpClient,
}
#[derive(Clone)]
struct TlsIdentity {
    id: String,
    url: Option<String>,
    bind: SocketAddr,
    bound: Arc<std::sync::atomic::AtomicBool>,
    cert: PathBuf,
    key: PathBuf,
    config: RustlsConfig,
}
#[derive(Clone, Serialize, Deserialize)]
struct Persisted {
    gateway_id: Uuid,
    devices: Vec<Device>,
    #[serde(default)]
    access_history: Vec<AccessChange>,
    #[serde(default)]
    vapid_private_key: String,
    #[serde(default)]
    push_subscriptions: Vec<PushSubscription>,
    #[serde(default)]
    apns_devices: Vec<ApnsDevice>,
    #[serde(default)]
    fcm_devices: Vec<fcm::Registration>,
    #[serde(default)]
    notice_history: Vec<Notice>,
}
#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
struct ApnsDevice {
    device_id: Uuid,
    token: String,
    environment: String,
}
#[derive(Clone, Serialize, Deserialize)]
struct AccessChange {
    at: u64,
    device_id: Uuid,
    action: String,
}

impl Persisted {
    fn record_access(&mut self, device_id: Uuid, action: &str) {
        self.access_history.push(AccessChange {
            at: unix_seconds(),
            device_id,
            action: action.to_owned(),
        });
        self.access_history
            .drain(..self.access_history.len().saturating_sub(128));
    }
}

#[derive(Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
struct DevicePolicy {
    targets: Option<HashMap<String, PathBuf>>,
    expires_at: Option<u64>,
}

impl DevicePolicy {
    fn active(&self) -> bool {
        self.expires_at
            .is_none_or(|deadline| unix_seconds() < deadline)
    }

    fn allows(&self, target: &ProbeTarget) -> bool {
        self.active()
            && self
                .targets
                .as_ref()
                .is_none_or(|allowed| allowed.get(&target.id) == Some(&target.probe))
    }
}

#[derive(Clone, Serialize, Deserialize)]
struct Device {
    #[serde(default)]
    policy: DevicePolicy,
    #[serde(default)]
    preferences: notices::Preferences,
    #[serde(default)]
    read: HashSet<String>,
    #[serde(default)]
    read_only: bool,
    id: Uuid,
    name: String,
    digest: String,
}
#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
struct PushSubscription {
    device_id: Uuid,
    subscription: SubscriptionInfo,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ApnsRegistrationRequest {
    token: String,
    environment: String,
}
struct Pairing {
    id: Uuid,
    digest: [u8; 32],
    watch_digest: [u8; 32],
    kind: PairingKind,
    expires: Instant,
    attempts: u8,
}
#[derive(Clone, Serialize)]
struct PairingUpdate {
    pairing_id: Uuid,
    status: &'static str,
    attempts_remaining: u8,
}
#[derive(Clone, Copy)]
enum PairingKind {
    Hex,
    Decimal,
}
#[derive(Deserialize)]
struct PairRequest {
    code: String,
    device_name: String,
}
#[derive(Deserialize)]
struct EventQuery {
    #[serde(default)]
    thread_id: String,
    terminal_id: Option<String>,
    instance_id: Option<String>,
    epoch: Option<String>,
    after_sequence: Option<u64>,
    target_id: Option<String>,
}
#[derive(Deserialize)]
struct PairingEventQuery {
    pairing_id: String,
}
#[derive(Deserialize)]
struct UnsubscribeRequest {
    endpoint: String,
}
#[derive(Deserialize)]
struct NotificationTestRequest {
    endpoint: String,
    #[serde(default)]
    delay_seconds: u8,
}

struct WebPushTest {
    id: Uuid,
    endpoint: String,
    status: &'static str,
}

enum PushOutcome {
    Retry(Duration),
    Sent,
    Stale,
    Failed,
}

#[derive(Clone, Deserialize)]
struct TlsListenerConfig {
    id: String,
    bind: SocketAddr,
    cert: PathBuf,
    key: PathBuf,
    #[serde(default)]
    url: Option<String>,
}

#[derive(Deserialize)]
struct ListenerFile {
    version: u8,
    listeners: Vec<TlsListenerConfig>,
}

#[derive(Clone, Deserialize)]
struct ProbeTarget {
    id: String,
    label: String,
    probe: PathBuf,
}

#[derive(Deserialize)]
struct TargetFile {
    version: u8,
    targets: Vec<ProbeTarget>,
}

fn application(state: Gateway) -> Router {
    Router::new()
        .route("/", get(browser_page))
        .route("/app.js", get(browser_script))
        .route("/ui.js", get(browser_ui_bundle))
        .route("/style.css", get(browser_style))
        .route("/manifest.webmanifest", get(browser_manifest))
        .route("/service-worker.js", get(browser_service_worker))
        .route("/fonts/terminal-icons.woff2", get(browser_terminal_font))
        .route("/icons/agents/{file}", get(browser_agent_artwork))
        .route("/icons/icon-192.png", get(browser_icon_192))
        .route("/icons/icon-512.png", get(browser_icon_512))
        .route("/v1/gateway", get(info))
        .route("/v1/pair", post(pair))
        .route("/v1/pairing-events", get(pairing_events))
        .route(
            "/v1/rpc",
            post(rpc).layer(axum::middleware::map_response(no_store)),
        )
        .route("/v1/events", get(events))
        .route("/v1/notifications/config", get(notification_config))
        .route("/v1/notifications/subscribe", post(notification_subscribe))
        .route("/v1/notifications/status", post(notification_status))
        .route(
            "/v1/notifications/unsubscribe",
            post(notification_unsubscribe),
        )
        .route("/v1/notifications/test", post(notification_test))
        .route(
            "/v1/notifications/apns",
            get(apns_status).post(apns_register).delete(apns_unregister),
        )
        .route("/v1/notifications/fcm", post(fcm::update))
        .route(
            "/v1/notifications/activity",
            post(live_activity::follow).delete(live_activity::stop),
        )
        .route("/v1/notifications/apns/test", post(apns_test))
        .layer(DefaultBodyLimit::max(MAX_RPC))
        .with_state(state)
}

fn validate_listener(listener: &TlsListenerConfig) -> Result<()> {
    if listener.id.trim().is_empty() || listener.id.len() > 64 {
        bail!("listener id must contain 1 to 64 characters");
    }
    if !private_ip(listener.bind.ip()) {
        bail!(
            "listener {} must bind a loopback or private address",
            listener.id
        );
    }
    if !listener.cert.is_absolute() || !listener.key.is_absolute() {
        bail!(
            "listener {} certificate and key paths must be absolute",
            listener.id
        );
    }
    if !private(&listener.key) {
        bail!(
            "listener {} TLS private key must be mode 0600 or stricter",
            listener.id
        );
    }
    if let Some(origin) = &listener.url {
        let parsed = url::Url::parse(origin).context("invalid listener HTTPS origin")?;
        if parsed.scheme() != "https"
            || parsed.host_str().is_none()
            || parsed.username() != ""
            || parsed.password().is_some()
            || parsed.path() != "/"
            || parsed.query().is_some()
            || parsed.fragment().is_some()
        {
            bail!(
                "listener {} URL must be a trusted HTTPS origin",
                listener.id
            );
        }
    }
    Ok(())
}

async fn run_gateway(
    listeners: Vec<TlsListenerConfig>,
    targets: Vec<ProbeTarget>,
    directory: PathBuf,
) -> Result<()> {
    if listeners.is_empty() || listeners.len() > 16 {
        bail!("configure between 1 and 16 TLS listeners");
    }
    if !directory.is_absolute() {
        bail!("state path must be absolute");
    }
    let admin_socket = directory.join("admin.sock");
    if admin_socket.exists() && connect_local(&admin_socket).await.is_ok() {
        bail!("another ZedLink gateway already owns this state directory");
    }
    let mut addresses = HashSet::new();
    let mut ids = HashSet::new();
    for listener in &listeners {
        validate_listener(listener)?;
        if !ids.insert(listener.id.clone()) {
            bail!("duplicate listener id");
        }
        if !addresses.insert(listener.bind) {
            bail!("duplicate listener address: {}", listener.bind);
        }
    }

    let mut servers_to_start = Vec::with_capacity(listeners.len());
    let mut tls_identities = Vec::with_capacity(listeners.len());
    for listener in listeners {
        let tls = RustlsConfig::from_pem_file(&listener.cert, &listener.key)
            .await
            .with_context(|| format!("load TLS identity for listener {}", listener.id))?;
        let socket = bind_route(listener.bind).await?;
        let identity = TlsIdentity {
            id: listener.id,
            url: listener.url,
            bind: listener.bind,
            bound: Arc::new(std::sync::atomic::AtomicBool::new(socket.is_some())),
            cert: listener.cert,
            key: listener.key,
            config: tls,
        };
        tls_identities.push(identity.clone());
        servers_to_start.push((identity, socket));
    }
    if servers_to_start.iter().all(|(_, socket)| socket.is_none()) {
        bail!("no configured TLS address is available. Check VPN interfaces and occupied ports");
    }
    let state = Gateway::load(directory, targets, tls_identities)?;
    let admin = state.clone();
    tokio::spawn(async move {
        if let Err(error) = admin.admin_server().await {
            eprintln!("admin socket stopped: {error:#}");
        }
    });
    let notifications = state.clone();
    tokio::spawn(async move { notifications.notification_monitor().await });

    let mut servers = JoinSet::new();
    for (listener, socket) in servers_to_start {
        let app = application(state.clone());
        servers.spawn(async move {
            let socket = match socket {
                Some(socket) => socket,
                None => {
                    eprintln!(
                        "ZedLink route {} waiting for configured address",
                        listener.id
                    );
                    let mut delay = 1;
                    loop {
                        tokio::time::sleep(Duration::from_secs(delay)).await;
                        if let Some(socket) = bind_route(listener.bind).await? {
                            break socket;
                        }
                        delay = (delay * 2).min(30);
                    }
                }
            };
            let server = axum_server::from_tcp_rustls(socket, listener.config)?;
            listener
                .bound
                .store(true, std::sync::atomic::Ordering::Relaxed);
            eprintln!(
                "ZedLink route {} listening on https://{}",
                listener.id, listener.bind
            );
            server
                .serve(app.into_make_service())
                .await
                .with_context(|| format!("listener {} stopped", listener.id))
        });
    }
    tokio::select! {
        result = servers.join_next() => match result {
            Some(result) => result.context("gateway listener task failed")??,
            None => bail!("no gateway listener started"),
        },
        _ = state.0.shutdown.notified() => return Ok(()),
    }
    bail!("gateway listener stopped unexpectedly")
}

// A VPN can come up after the gateway. Only retry the original private
// address. Invalid configuration, TLS failures and permission errors are fatal.
async fn bind_route(address: SocketAddr) -> std::io::Result<Option<std::net::TcpListener>> {
    use std::io::ErrorKind::{AddrInUse, AddrNotAvailable};
    match tokio::net::TcpListener::bind(address).await {
        Ok(socket) => socket.into_std().map(Some),
        Err(error) if matches!(error.kind(), AddrInUse | AddrNotAvailable) => Ok(None),
        Err(error) => Err(error),
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    match args.first().map(String::as_str) {
        Some("check-fcm") if args.len() == 2 => {
            fcm::Provider::configured(Path::new(&args[1]))?
                .context("Firebase is not configured")?
                .assertion()?;
            println!("Local Firebase signing passed. No message was sent.");
            Ok(())
        }
        Some("check-apns") if args.len() == 1 => {
            let provider = ApnsProvider::from_environment()?.context("APNs is not configured")?;
            provider.provider_token()?;
            println!("Local APNs signing check passed. Apple delivery has not been tested.");
            Ok(())
        }
        Some("serve") if args.len() == 6 => {
            let address: SocketAddr = args[1].parse().context("invalid listen address")?;
            let probe = PathBuf::from(&args[4]);
            let directory = PathBuf::from(&args[5]);
            run_gateway(
                vec![TlsListenerConfig {
                    id: "primary".into(),
                    bind: address,
                    cert: PathBuf::from(&args[2]),
                    key: PathBuf::from(&args[3]),
                    url: None,
                }],
                vec![ProbeTarget {
                    id: "default".into(),
                    label: "This Zed".into(),
                    probe,
                }],
                directory,
            )
            .await
        }
        Some("serve-routes") if args.len() == 4 => {
            let path = PathBuf::from(&args[1]);
            if !path.is_absolute() {
                bail!("listener configuration path must be absolute");
            }
            if !private(&path) {
                bail!("listener configuration must be mode 0600 or stricter");
            }
            let config: ListenerFile = serde_json::from_slice(&fs::read(&path)?)
                .context("invalid listener configuration")?;
            if config.version != 1 {
                bail!("unsupported listener configuration version");
            }
            run_gateway(
                config.listeners,
                vec![ProbeTarget {
                    id: "default".into(),
                    label: "This Zed".into(),
                    probe: PathBuf::from(&args[2]),
                }],
                PathBuf::from(&args[3]),
            )
            .await
        }
        Some("serve-targets") if args.len() == 4 => {
            let listeners_path = PathBuf::from(&args[1]);
            let targets_path = PathBuf::from(&args[2]);
            for path in [&listeners_path, &targets_path] {
                if !path.is_absolute() {
                    bail!("configuration paths must be absolute");
                }
                if !private(path) {
                    bail!("configuration files must be mode 0600 or stricter");
                }
            }
            let listeners: ListenerFile = serde_json::from_slice(&fs::read(listeners_path)?)
                .context("invalid listener configuration")?;
            let targets: TargetFile = serde_json::from_slice(&fs::read(targets_path)?)
                .context("invalid target configuration")?;
            if listeners.version != 1 || targets.version != 1 {
                bail!("unsupported configuration version");
            }
            run_gateway(
                listeners.listeners,
                targets.targets,
                PathBuf::from(&args[3]),
            )
            .await
        }
        Some("admin") if args.len() >= 3 => {
            let command = match args[2].as_str() {
                "pair-code" if args.len() == 3 => json!({"method":"pair-code"}),
                "pair-short-code" if args.len() == 3 => json!({"method":"pair-short-code"}),
                "access" if args.len() == 5 && matches!(args[4].as_str(), "view" | "control") => {
                    json!({"method":"access","device_id":args[3],"read_only":args[4]=="view"})
                }
                "access-history" if args.len() == 3 => json!({"method":"access-history"}),
                "device-policy" if args.len() == 6 => {
                    json!({"method":"device-policy","device_id":args[3],"targets":args[4],"lifetime":args[5]})
                }
                "devices" if args.len() == 3 => json!({"method":"devices"}),
                "reload-targets" if args.len() == 3 => json!({"method":"reload-targets"}),
                "reload-tls" if args.len() == 3 => json!({"method":"reload-tls"}),
                "shutdown" if args.len() == 3 => json!({"method":"shutdown"}),
                "revoke" if args.len() == 4 => json!({"method":"revoke","device_id":args[3]}),
                _ => bail!(
                    "admin STATE_DIR pair-code|pair-short-code|devices|access-history|device-policy DEVICE_ID all|none|only:ID,ID never|SECONDS|reload-targets|reload-tls|shutdown|revoke DEVICE_ID|access DEVICE_ID view|control"
                ),
            };
            let mut stream = connect_local(Path::new(&args[1]).join("admin.sock")).await?;
            stream
                .write_all(serde_json::to_string(&command)?.as_bytes())
                .await?;
            stream.write_all(b"\n").await?;
            let mut response = String::new();
            BufReader::new(stream).read_line(&mut response).await?;
            print!("{response}");
            Ok(())
        }
        _ => bail!(
            "serve PRIVATE_IP:PORT CERT_PEM KEY_PEM PROBE_SOCKET STATE_DIR | serve-routes LISTENERS_JSON PROBE_SOCKET STATE_DIR | serve-targets LISTENERS_JSON TARGETS_JSON STATE_DIR | admin STATE_DIR pair-code|pair-short-code|devices|access-history|device-policy DEVICE_ID all|none|only:ID,ID never|SECONDS|reload-targets|reload-tls|shutdown|revoke DEVICE_ID|access DEVICE_ID view|control"
        ),
    }
}
fn static_response(content_type: &'static str, body: &'static str) -> Response {
    let mut response = Response::new(Body::from(body));
    let headers = response.headers_mut();
    headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(
        HeaderName::from_static("x-content-type-options"),
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(
        HeaderName::from_static("x-frame-options"),
        HeaderValue::from_static("DENY"),
    );
    headers.insert(
        HeaderName::from_static("referrer-policy"),
        HeaderValue::from_static("no-referrer"),
    );
    headers.insert(
        HeaderName::from_static("content-security-policy"),
        HeaderValue::from_static(
            "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' blob:; font-src 'self'; manifest-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
        ),
    );
    response
}
async fn browser_page() -> Response {
    static_response(
        "text/html; charset=utf-8",
        include_str!("../web/index.html"),
    )
}
async fn browser_script() -> Response {
    static_response(
        "text/javascript; charset=utf-8",
        include_str!("../web/app.js"),
    )
}
async fn browser_ui_bundle() -> Response {
    static_response(
        "text/javascript; charset=utf-8",
        include_str!("../web/ui.js"),
    )
}
async fn browser_style() -> Response {
    static_response("text/css; charset=utf-8", include_str!("../web/style.css"))
}
async fn browser_manifest() -> Response {
    static_response(
        "application/manifest+json; charset=utf-8",
        include_str!("../web/manifest.webmanifest"),
    )
}
async fn browser_service_worker() -> Response {
    static_response(
        "text/javascript; charset=utf-8",
        include_str!("../web/service-worker.js"),
    )
}
fn static_bytes(content_type: &'static str, body: &'static [u8]) -> Response {
    let mut response = Response::new(Body::from(body));
    let headers = response.headers_mut();
    headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type));
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(
        HeaderName::from_static("x-content-type-options"),
        HeaderValue::from_static("nosniff"),
    );
    response
}
async fn browser_terminal_font() -> Response {
    static_bytes(
        "font/woff2",
        include_bytes!("../web/fonts/terminal-icons.woff2"),
    )
}

async fn browser_agent_artwork(AxumPath(file): AxumPath<String>) -> Response {
    let Some(bytes) = agent_artwork::get(&file) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let mut response = static_bytes("image/svg+xml", bytes);
    response.headers_mut().insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; sandbox"),
    );
    response
}

async fn browser_icon_192() -> Response {
    static_bytes("image/png", include_bytes!("../web/icons/icon-192.png"))
}
async fn browser_icon_512() -> Response {
    static_bytes("image/png", include_bytes!("../web/icons/icon-512.png"))
}
fn private_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            ip.is_loopback()
                || ip.is_private()
                || (ip.octets()[0] == 100 && (64..=127).contains(&ip.octets()[1]))
        }
        IpAddr::V6(ip) => ip.is_loopback() || (ip.segments()[0] & 0xfe00 == 0xfc00),
    }
}
fn digest(bytes: &[u8]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(b"ZedLink gateway credential v1\0");
    hash.update(bytes);
    hash.finalize().into()
}
fn new_vapid_private_key() -> String {
    loop {
        let bytes: [u8; 32] = rand::random();
        let encoded = URL_SAFE_NO_PAD.encode(bytes);
        if VapidSignatureBuilder::from_base64_no_sub(&encoded).is_ok() {
            return encoded;
        }
    }
}

fn valid_apns_token(token: &str) -> bool {
    (32..=512).contains(&token.len())
        && token.len().is_multiple_of(2)
        && token.bytes().all(|byte| byte.is_ascii_hexdigit())
}

impl ApnsProvider {
    fn from_environment() -> Result<Option<Self>> {
        let key_file = match std::env::var("ZEDLINK_APNS_KEY_FILE") {
            Ok(path) => PathBuf::from(path),
            Err(std::env::VarError::NotPresent) => return Ok(None),
            Err(_) => bail!("invalid APNs key path"),
        };
        let team_id = std::env::var("ZEDLINK_APNS_TEAM_ID").context("APNs team ID missing")?;
        let key_id = std::env::var("ZEDLINK_APNS_KEY_ID").context("APNs key ID missing")?;
        let topic =
            std::env::var("ZEDLINK_APNS_TOPIC").unwrap_or_else(|_| "dev.zedlink.app".into());
        if topic.is_empty()
            || topic.len() > 255
            || !topic
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'.'))
        {
            bail!("invalid APNs bundle ID");
        }
        if ![&team_id, &key_id].iter().all(|id| {
            id.len() == 10
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit())
        }) {
            bail!("invalid APNs team or key ID");
        }
        let metadata = fs::metadata(&key_file).context("APNs key file unavailable")?;
        if !metadata.is_file() || !private(&key_file) {
            bail!("APNs key file must be private");
        }
        let key_pem = fs::read_to_string(key_file).context("APNs key file unreadable")?;
        ES256KeyPair::from_pem(&key_pem).context("invalid APNs signing key")?;
        let client = HttpClient::builder()
            .timeout(PUSH_TIMEOUT)
            .redirect_policy(RedirectPolicy::None)
            .version_negotiation(VersionNegotiation::http2())
            .build()
            .context("APNs HTTP/2 client unavailable")?;
        Ok(Some(Self {
            topic,
            team_id,
            key_id,
            key_pem,
            cached_token: std::sync::Mutex::new(None),
            client,
        }))
    }

    fn provider_token(&self) -> Result<String> {
        let mut cache = self
            .cached_token
            .lock()
            .map_err(|_| anyhow::anyhow!("APNs token cache unavailable"))?;
        if let Some((signed_at, token)) = cache.as_ref()
            && signed_at.elapsed() < Duration::from_secs(45 * 60)
        {
            return Ok(token.clone());
        }
        let key = ES256KeyPair::from_pem(&self.key_pem)?;
        let mut claims =
            Claims::create(jwt_simple::prelude::Duration::from_mins(50)).with_issuer(&self.team_id);
        claims.expires_at = None;
        claims.invalid_before = None;
        let token = key.with_key_id(&self.key_id).sign(claims)?;
        *cache = Some((Instant::now(), token.clone()));
        Ok(token)
    }

    async fn send(
        &self,
        registration: &ApnsDevice,
        body: &str,
        gateway_id: &str,
        notice: Option<&Notice>,
        unread: Option<usize>,
    ) -> PushOutcome {
        let (mut payload, expiration, collapse_id) = apns_payload(body, gateway_id, notice);
        if let Some(count) = unread {
            payload["aps"]["badge"] = json!(count);
        }
        self.deliver(registration, payload, expiration, collapse_id, false)
            .await
    }

    async fn deliver(
        &self,
        registration: &ApnsDevice,
        payload: Value,
        expiration: u64,
        collapse_id: Option<&str>,
        activity: bool,
    ) -> PushOutcome {
        if !valid_apns_token(&registration.token) {
            return PushOutcome::Failed;
        }
        let Ok(token) = self.provider_token() else {
            return PushOutcome::Failed;
        };
        let host = if registration.environment == "sandbox" {
            "api.sandbox.push.apple.com"
        } else {
            "api.push.apple.com"
        };
        let topic = if activity {
            format!("{}.push-type.liveactivity", self.topic)
        } else {
            self.topic.clone()
        };
        let mut request =
            isahc::Request::post(format!("https://{host}/3/device/{}", registration.token))
                .header("authorization", format!("bearer {token}"))
                .header("apns-topic", topic)
                .header(
                    "apns-push-type",
                    if activity { "liveactivity" } else { "alert" },
                )
                .header(
                    "apns-priority",
                    if activity && payload["aps"]["event"] != "end" {
                        "5"
                    } else {
                        "10"
                    },
                )
                .header("apns-expiration", expiration.to_string())
                .header("content-type", "application/json");
        if let Some(id) = collapse_id {
            request = request.header("apns-collapse-id", id);
        }
        let request = request.body(payload.to_string());
        let Ok(request) = request else {
            return PushOutcome::Failed;
        };
        match tokio::time::timeout(PUSH_TIMEOUT, self.client.send_async(request)).await {
            Ok(Ok(response)) if response.status().is_success() => PushOutcome::Sent,
            Ok(Ok(response)) if response.status().as_u16() == 410 => PushOutcome::Stale,
            Ok(Ok(response)) if response.status().as_u16() == 503 => provider_retry(
                response
                    .headers()
                    .get("retry-after")
                    .and_then(|v| v.to_str().ok()),
            ),
            _ => PushOutcome::Failed,
        }
    }
}

fn provider_retry(header: Option<&str>) -> PushOutcome {
    // Never shorten a provider's requested delay or retry an unknown transport outcome.
    match header {
        None => PushOutcome::Retry(Duration::from_secs(10)),
        Some(value) => match value.parse::<u64>() {
            Ok(seconds @ 1..=30) => PushOutcome::Retry(Duration::from_secs(seconds)),
            _ => PushOutcome::Failed,
        },
    }
}

fn apns_payload<'a>(
    body: &str,
    gateway_id: &str,
    notice: Option<&'a Notice>,
) -> (Value, u64, Option<&'a str>) {
    let mut payload = json!({
        "aps": {"alert": {"title": "ZedLink", "body": body}, "sound": "default", "category": "ZEDLINK_REVIEW"},
        "gateway": gateway_id, "type": "push_test",
    });
    let Some(notice) = notice else {
        return (payload, 0, None);
    };
    let scope = &notice.scope;
    payload["aps"]["thread-id"] = json!(format!(
        "zedlink:{gateway_id}:{}:{}",
        scope.target, scope.thread
    ));
    payload["type"] = json!("push");
    payload["event"] = json!(notice.id);
    payload["kind"] = json!(notice.kind);
    payload["created"] = json!(notice.created.to_string());
    payload["instance"] = json!(scope.instance);
    payload["epoch"] = json!(scope.epoch);
    payload["target"] = json!(scope.target);
    payload["thread"] = json!(scope.thread);
    (
        payload,
        notice.created + notice.kind.push_lifetime(),
        Some(&notice.id),
    )
}

fn valid_subscription(subscription: &SubscriptionInfo) -> bool {
    let public_key = URL_SAFE_NO_PAD.decode(subscription.keys.p256dh.as_bytes());
    let auth = URL_SAFE_NO_PAD.decode(subscription.keys.auth.as_bytes());
    let trusted_endpoint = url::Url::parse(&subscription.endpoint)
        .ok()
        .filter(|endpoint| {
            endpoint.scheme() == "https"
                && endpoint.username().is_empty()
                && endpoint.password().is_none()
                && endpoint.port_or_known_default() == Some(443)
        })
        .and_then(|endpoint| endpoint.host_str().map(str::to_owned))
        .is_some_and(|host| {
            host == "fcm.googleapis.com"
                || host == "push.apple.com"
                || host.ends_with(".push.apple.com")
                || host == "push.services.mozilla.com"
                || host.ends_with(".push.services.mozilla.com")
        });
    trusted_endpoint
        && subscription.endpoint.len() <= 2048
        && !subscription.keys.p256dh.is_empty()
        && subscription.keys.p256dh.len() <= 256
        && !subscription.keys.auth.is_empty()
        && subscription.keys.auth.len() <= 256
        && matches!(public_key.as_deref(), Ok([4, ..]) if public_key.as_ref().is_ok_and(|key| key.len() == 65))
        && auth.as_ref().is_ok_and(|secret| secret.len() == 16)
}

#[cfg(windows)]
fn create_state_file(directory: &Path, temporary: &Path) -> Result<fs::File> {
    use std::os::windows::{ffi::OsStrExt, fs::OpenOptionsExt, io::AsRawHandle};
    use windows_sys::Win32::{
        Foundation::{GENERIC_WRITE, LocalFree},
        Security::{
            Authorization::{GetNamedSecurityInfoW, SE_FILE_OBJECT, SetSecurityInfo},
            OWNER_SECURITY_INFORMATION,
        },
        Storage::FileSystem::WRITE_OWNER,
    };

    // Elevated Windows processes can create files owned by Administrators.
    // Copy the verified directory owner onto the new handle before writing.
    // The inherited ACL and owner are both checked again by save().
    let file = OpenOptions::new()
        .write(true)
        .access_mode(GENERIC_WRITE | WRITE_OWNER)
        .create_new(true)
        .open(temporary)?;
    let name: Vec<_> = directory.as_os_str().encode_wide().chain([0]).collect();
    let mut descriptor = std::ptr::null_mut();
    let mut owner = std::ptr::null_mut();
    // SAFETY: name is NUL-terminated. The returned descriptor owns the SID
    // until LocalFree, and the new file stays open throughout SetSecurityInfo.
    unsafe {
        let status = GetNamedSecurityInfoW(
            name.as_ptr(),
            SE_FILE_OBJECT,
            OWNER_SECURITY_INFORMATION,
            &mut owner,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            &mut descriptor,
        );
        if status != 0 {
            return Err(std::io::Error::from_raw_os_error(status as i32).into());
        }
        let status = SetSecurityInfo(
            file.as_raw_handle(),
            SE_FILE_OBJECT,
            OWNER_SECURITY_INFORMATION,
            owner,
            std::ptr::null_mut(),
            std::ptr::null(),
            std::ptr::null(),
        );
        LocalFree(descriptor);
        if status != 0 {
            return Err(std::io::Error::from_raw_os_error(status as i32).into());
        }
    }
    Ok(file)
}

fn save(directory: &Path, state: &Persisted) -> Result<()> {
    let temporary = directory.join(format!("state-{}.tmp", Uuid::new_v4()));
    #[cfg(windows)]
    let mut file = create_state_file(directory, &temporary)?;
    #[cfg(unix)]
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)?;
    #[cfg(unix)]
    fs::set_permissions(&temporary, Permissions::from_mode(0o600))?;
    if !private(&temporary) {
        bail!("state file must be private");
    }
    file.write_all(&serde_json::to_vec(state)?)?;
    file.sync_all()?;
    fs::rename(&temporary, directory.join("state.json"))?;
    #[cfg(unix)]
    fs::File::open(directory)?.sync_all()?;
    Ok(())
}
impl Gateway {
    fn validate_targets(targets: &[ProbeTarget]) -> Result<()> {
        if targets.is_empty() || targets.len() > 16 {
            bail!("configure between 1 and 16 Zed targets");
        }
        let mut target_ids = HashSet::new();
        let mut probes = HashSet::new();
        for target in targets {
            if target.id.is_empty()
                || target.id.len() > 64
                || !target
                    .id
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
                || target.label.trim().is_empty()
                || target.label.len() > 80
                || !target_ids.insert(target.id.clone())
                || !probes.insert(&target.probe)
                || !target.probe.is_absolute()
            {
                bail!("invalid or duplicate Zed target");
            }
            let probe_parent =
                fs::metadata(target.probe.parent().context("probe parent missing")?)?;
            if !probe_parent.is_dir()
                || !private(target.probe.parent().context("probe parent missing")?)
            {
                bail!(
                    "native probes must be in private directories with private socket permissions"
                );
            }
            if target.probe.exists() {
                validate_probe_socket(&target.probe)?;
            }
        }
        Ok(())
    }

    fn targets(&self) -> std::sync::RwLockReadGuard<'_, Vec<ProbeTarget>> {
        self.0
            .targets
            .read()
            .unwrap_or_else(|error| error.into_inner())
    }

    fn reload_targets(&self) -> Result<()> {
        // Only the local manager can stage this file in the private gateway directory.
        let path = self.0.directory.join("targets.next");
        let metadata = fs::symlink_metadata(&path)?;
        if !metadata.is_file() || !private(&path) || metadata.len() > 131072 {
            bail!("invalid staged project list");
        }
        let next: TargetFile = serde_json::from_slice(&fs::read(&path)?)?;
        if next.version != 1 {
            bail!("unsupported project list version");
        }
        Self::validate_targets(&next.targets)?;
        let mut active = self
            .0
            .targets
            .write()
            .unwrap_or_else(|error| error.into_inner());
        // An unscoped client must never be redirected. Existing IDs keep their socket.
        if active.first().map(|item| &item.id) != next.targets.first().map(|item| &item.id)
            || active.iter().any(|old| {
                next.targets
                    .iter()
                    .any(|item| item.id == old.id && item.probe != old.probe)
            })
        {
            bail!("changing the default project or rebinding a target requires a restart");
        }
        fs::rename(path, self.0.directory.join("targets.json"))?;
        *active = next.targets;
        Ok(())
    }

    fn load(
        directory: PathBuf,
        targets: Vec<ProbeTarget>,
        tls_identities: Vec<TlsIdentity>,
    ) -> Result<Self> {
        Self::validate_targets(&targets)?;
        if !directory.exists() {
            #[cfg(unix)]
            DirBuilder::new().mode(0o700).create(&directory)?;
            #[cfg(windows)]
            bail!("create the owner-only state directory first");
        }
        let metadata = fs::metadata(&directory)?;
        if !metadata.is_dir() || !private(&directory) {
            bail!("state directory must be private");
        }
        let file = directory.join("state.json");
        let mut persisted: Persisted = if file.exists() {
            let metadata = fs::metadata(&file)?;
            if !metadata.is_file() || !private(&file) {
                bail!("state file must be private");
            }
            serde_json::from_slice(&fs::read(file)?)?
        } else {
            let initial = Persisted {
                gateway_id: Uuid::new_v4(),
                devices: vec![],
                access_history: vec![],
                vapid_private_key: new_vapid_private_key(),
                push_subscriptions: vec![],
                apns_devices: vec![],
                fcm_devices: vec![],
                notice_history: vec![],
            };
            save(&directory, &initial)?;
            initial
        };
        if persisted.vapid_private_key.is_empty() {
            persisted.vapid_private_key = new_vapid_private_key();
            save(&directory, &persisted)?;
        }
        VapidSignatureBuilder::from_base64_no_sub(&persisted.vapid_private_key)
            .context("invalid saved Web Push key")?;
        let (pairing_updates, _) = broadcast::channel(16);
        let fcm = fcm::Provider::configured(&directory)?;
        Ok(Self(Arc::new(Inner {
            directory,
            targets: std::sync::RwLock::new(targets),
            tls_identities,
            persisted: Mutex::new(persisted),
            visible_notice_scopes: Mutex::new(HashMap::new()),
            push_failures: Mutex::new(HashMap::new()),
            activities: Mutex::new(HashMap::new()),
            web_tests: Mutex::new(HashMap::new()),
            apns_tests: Mutex::new(HashMap::new()),
            pairing: Mutex::new(None),
            pairing_updates,
            probe_limit: Arc::new(Semaphore::new(16)),
            websocket_limit: Arc::new(Semaphore::new(MAX_WEBSOCKETS)),
            diagram_limit: Arc::new(Semaphore::new(2)),
            preview_limit: Semaphore::new(2),
            last_wake: Mutex::new(None),
            shutdown: Arc::new(Notify::new()),
            push_client: IsahcWebPushClient::new().context("Web Push client unavailable")?,
            apns: ApnsProvider::from_environment()?,
            fcm,
        })))
    }
    async fn authorize(&self, headers: &HeaderMap) -> Option<Uuid> {
        let token = headers
            .get("authorization")?
            .to_str()
            .ok()?
            .strip_prefix("Bearer ")?;
        self.authorize_token(token).await
    }
    async fn authorize_token(&self, token: &str) -> Option<Uuid> {
        let bytes = hex::decode(token).ok()?;
        if bytes.len() != 32 {
            return None;
        }
        let hash = digest(&bytes);
        self.0
            .persisted
            .lock()
            .await
            .devices
            .iter()
            .find_map(|device| {
                let stored = hex::decode(&device.digest).ok()?;
                (stored.len() == 32 && bool::from(stored.ct_eq(&hash)) && device.policy.active())
                    .then_some(device.id)
            })
    }
    async fn access(&self, id: Uuid) -> Option<(bool, DevicePolicy)> {
        self.0
            .persisted
            .lock()
            .await
            .devices
            .iter()
            .find(|device| device.id == id && device.policy.active())
            .map(|device| (device.read_only, device.policy.clone()))
    }

    async fn permits_target(&self, device_id: Uuid, target_id: Option<&str>) -> bool {
        let Ok(target) = self.target(target_id) else {
            return false;
        };
        self.0
            .persisted
            .lock()
            .await
            .devices
            .iter()
            .any(|device| device.id == device_id && device.policy.allows(&target))
    }

    fn visible_to(&self, policy: &DevicePolicy, target_id: &str) -> bool {
        self.targets()
            .iter()
            .any(|target| target.id == target_id && policy.allows(target))
    }

    fn target(&self, target_id: Option<&str>) -> Result<ProbeTarget> {
        let targets = self.targets();
        match target_id {
            Some(id) => targets
                .iter()
                .find(|target| target.id == id)
                .cloned()
                .context("unknown Zed target"),
            None => targets.first().cloned().context("no Zed target configured"),
        }
    }

    async fn probe(&self, target_id: Option<&str>, request: &Value) -> Result<Value> {
        let _permit = self
            .0
            .probe_limit
            .clone()
            .try_acquire_owned()
            .context("probe request limit reached")?;
        let encoded = serde_json::to_vec(request)?;
        if encoded.len() > MAX_RPC {
            bail!("oversized probe request");
        }
        let probe = self.target(target_id)?.probe;
        self.exchange(&probe, &encoded, request).await
    }

    async fn desktop_request(
        &self,
        method: &str,
        params: Value,
        device_id: Uuid,
        id: &str,
    ) -> Result<Value> {
        let path = self.0.directory.join("desktop.sock");
        let request =
            json!({"version":1,"request_id":id,"method":method,"device":device_id,"params":params});
        let encoded = serde_json::to_vec(&request)?;
        let _permit = self.0.probe_limit.clone().try_acquire_owned()?;
        tokio::time::timeout(
            Duration::from_secs(2),
            self.exchange(&path, &encoded, &request),
        )
        .await?
    }

    async fn exchange(&self, probe: &Path, encoded: &[u8], request: &Value) -> Result<Value> {
        validate_probe_socket(probe)?;
        let mut stream =
            tokio::time::timeout(Duration::from_secs(3), connect_local(probe)).await??;
        stream.write_all(encoded).await?;
        stream.write_all(b"\n").await?;
        let mut response = Vec::new();
        tokio::time::timeout(Duration::from_secs(6), async {
            BufReader::new(stream)
                .take(MAX_PROBE_RESPONSE + 1)
                .read_until(b'\n', &mut response)
                .await
        })
        .await??;
        if response.len() as u64 > MAX_PROBE_RESPONSE || !response.ends_with(b"\n") {
            bail!("invalid probe response");
        }
        let response: Value = serde_json::from_slice(&response)?;
        if response["version"] != 1
            || response["request_id"] != request["request_id"]
            || response.get("result").is_some() == response.get("error").is_some()
        {
            bail!("invalid probe response envelope");
        }
        Ok(response)
    }

    async fn target_summary(&self, target: &ProbeTarget, include_sessions: bool) -> Value {
        let mut item = json!({"target_id": target.id, "label": target.label, "available": false});
        let read = |method: &str, params: Value| {
            json!({
                "version":1, "request_id":Uuid::new_v4().to_string(), "method":method, "params":params
            })
        };
        let Ok(Ok(response)) = tokio::time::timeout(
            Duration::from_secs(2),
            self.probe(Some(&target.id), &read("instance.info", json!({}))),
        )
        .await
        else {
            return item;
        };
        let info = &response["result"];
        if !info["instance_id"].is_string() || !info["epoch"].is_string() {
            return item;
        }
        item["available"] = json!(true);
        for field in [
            "instance_id",
            "epoch",
            "capabilities",
            "project",
            "desktop_name",
            "desktop_os",
            "remote_workspace",
        ] {
            if let Some(value) = info.get(field) {
                item[field] = value.clone();
            }
        }
        if include_sessions {
            let scope = json!({"instance_id":info["instance_id"], "epoch":info["epoch"]});
            if let Ok(Ok(reply)) = tokio::time::timeout(
                Duration::from_secs(2),
                self.probe(Some(&target.id), &read("thread.list", scope)),
            )
            .await
                && reply["result"]["instance_id"] == info["instance_id"]
                && reply["result"]["epoch"] == info["epoch"]
                && let Some(rows) = reply["result"]["threads"].as_array()
            {
                // Never include tool details, transcripts or full error messages in the overview.
                let summaries = rows
                    .iter()
                    .map(|thread| {
                        let mut summary = json!({});
                        for field in [
                            "thread_id",
                            "desktop_selected",
                            "title",
                            "status",
                            "agent",
                            "current_turn_id",
                            "had_error",
                            "last_sequence",
                            "last_activity_ms",
                            "running_observed_ms",
                            "approval_count",
                            "input_count",
                        ] {
                            if let Some(value) = thread.get(field) {
                                summary[field] = value.clone();
                            }
                        }
                        summary["retrying"] = json!(thread["retry_status"].is_object());
                        if let Some(phase) = thread["activity"]["phase"].as_str() {
                            summary["activity"] = json!({"phase":phase});
                        }
                        summary
                    })
                    .collect::<Vec<_>>();
                item["threads"] = json!(summaries);
                if serde_json::to_vec(&item).map_or(true, |encoded| encoded.len() > 48 * 1024) {
                    item["threads"] = Value::Null;
                }
            }
        }
        item
    }

    async fn instance_list(&self, include_sessions: bool, policy: &DevicePolicy) -> Value {
        let snapshot = self
            .targets()
            .iter()
            .filter(|target| policy.allows(target))
            .cloned()
            .collect::<Vec<_>>();
        let targets = stream::iter(
            snapshot
                .iter()
                .map(|target| self.target_summary(target, include_sessions))
                .collect::<Vec<_>>(),
        )
        .buffered(4)
        .collect::<Vec<_>>()
        .await;
        json!({"targets": targets, "default_target_id": snapshot.first().map(|target| target.id.as_str())})
    }
    async fn admin_server(&self) -> Result<()> {
        let path = self.0.directory.join("admin.sock");
        if path.exists() {
            fs::remove_file(&path)?;
        }
        #[cfg(unix)]
        let listener = UnixListener::bind(&path)?;
        #[cfg(windows)]
        let listener = windows_ipc::bind(&path)?;
        #[cfg(unix)]
        fs::set_permissions(&path, Permissions::from_mode(0o600))?;
        loop {
            #[cfg(unix)]
            let (stream, _) = listener.accept().await?;
            #[cfg(windows)]
            let stream = match listener.accept() {
                Ok((socket, _)) => {
                    socket.set_nonblocking(true)?;
                    LocalStream::from_std(socket.into())?
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    continue;
                }
                Err(error) => return Err(error.into()),
            };
            let state = self.clone();
            tokio::spawn(async move {
                if let Err(error) = state.admin_command(stream).await {
                    eprintln!("admin command failed: {error:#}");
                }
            });
        }
    }
    async fn admin_command(&self, stream: LocalStream) -> Result<()> {
        let mut reader = BufReader::new(stream);
        let mut request = Vec::new();
        (&mut reader)
            .take(2049)
            .read_until(b'\n', &mut request)
            .await?;
        if request.len() > 2048 || !request.ends_with(b"\n") {
            bail!("invalid admin request");
        }
        let request: Value = serde_json::from_slice(&request)?;
        let shutdown = request["method"].as_str() == Some("shutdown");
        let response = match request["method"].as_str() {
            Some("pair-code") => {
                let code: [u8; 32] = rand::random();
                let watch_token: [u8; 32] = rand::random();
                let id = Uuid::new_v4();
                let mut pairing = self.0.pairing.lock().await;
                if let Some(previous) = pairing.as_ref() {
                    drop(self.0.pairing_updates.send(PairingUpdate {
                        pairing_id: previous.id,
                        status: "replaced",
                        attempts_remaining: 0,
                    }));
                }
                *pairing = Some(Pairing {
                    id,
                    digest: digest(&code),
                    watch_digest: digest(&watch_token),
                    kind: PairingKind::Hex,
                    expires: Instant::now() + PAIR_TTL,
                    attempts: 0,
                });
                json!({"code":hex::encode(code),"pairing_id":id,
                    "watch_token":hex::encode(watch_token),"expires_seconds":PAIR_TTL.as_secs()})
            }
            Some("pair-short-code") => {
                let code = format!("{:010}", rand::random_range(0..10_000_000_000_u64));
                let watch_token: [u8; 32] = rand::random();
                let id = Uuid::new_v4();
                let mut pairing = self.0.pairing.lock().await;
                if let Some(previous) = pairing.as_ref() {
                    drop(self.0.pairing_updates.send(PairingUpdate {
                        pairing_id: previous.id,
                        status: "replaced",
                        attempts_remaining: 0,
                    }));
                }
                *pairing = Some(Pairing {
                    id,
                    digest: digest(code.as_bytes()),
                    watch_digest: digest(&watch_token),
                    kind: PairingKind::Decimal,
                    expires: Instant::now() + PAIR_TTL,
                    attempts: 0,
                });
                json!({"code":code,"pairing_id":id,
                    "watch_token":hex::encode(watch_token),"expires_seconds":PAIR_TTL.as_secs()})
            }
            Some("access-history") => {
                json!({"changes":self.0.persisted.lock().await.access_history})
            }
            Some("device-policy") => {
                let id = Uuid::parse_str(request["device_id"].as_str().context("missing device")?)?;
                let targets = match request["targets"].as_str().context("missing targets")? {
                    "all" => None,
                    "none" => Some(HashMap::new()),
                    ids => {
                        let ids = ids.strip_prefix("only:").context("expected only:ID,ID")?;
                        let mut grants = HashMap::new();
                        for target_id in ids.split(',') {
                            let target = self.target(Some(target_id))?;
                            grants.insert(target.id, target.probe);
                        }
                        Some(grants)
                    }
                };
                let expires_at = match request["lifetime"].as_str().context("missing lifetime")? {
                    "never" => None,
                    value => {
                        let seconds = value.parse::<u64>()?;
                        if !(1..=31_536_000).contains(&seconds) {
                            bail!("invalid lifetime");
                        }
                        Some(unix_seconds() + seconds)
                    }
                };
                let mut persisted = self.0.persisted.lock().await;
                let mut next = persisted.clone();
                if let Some(device) = next.devices.iter_mut().find(|device| device.id == id) {
                    device.policy = DevicePolicy {
                        targets,
                        expires_at,
                    };
                    next.record_access(id, "policy");
                    save(&self.0.directory, &next)?;
                    *persisted = next;
                    json!({"updated":true,"expires_at":expires_at})
                } else {
                    json!({"updated":false})
                }
            }
            Some("access") => {
                let id = Uuid::parse_str(request["device_id"].as_str().context("missing device")?)?;
                let read_only = request["read_only"]
                    .as_bool()
                    .context("missing access level")?;
                let mut persisted = self.0.persisted.lock().await;
                let mut next = persisted.clone();
                if let Some(device) = next.devices.iter_mut().find(|device| device.id == id) {
                    device.read_only = read_only;
                    next.record_access(id, if read_only { "view" } else { "control" });
                    save(&self.0.directory, &next)?;
                    *persisted = next;
                    json!({"updated":true, "read_only":read_only})
                } else {
                    json!({"updated":false})
                }
            }
            Some("devices") => {
                let persisted = self.0.persisted.lock().await;
                json!({"gateway_id":persisted.gateway_id,
                    "listeners":self.0.tls_identities.iter().map(|listener| json!({
                        "id": listener.id, "bind": listener.bind, "url": listener.url,
                        "bound": listener.bound.load(std::sync::atomic::Ordering::Relaxed)
                    })).collect::<Vec<_>>(),
                    "devices":persisted.devices.iter().map(|device| json!({
                        "id":device.id,
                        "name":device.name, "read_only":device.read_only,
                        "allowed_targets":device.policy.targets.as_ref().map(|allowed| allowed.keys().collect::<Vec<_>>()),
                        "expires_at":device.policy.expires_at, "active":device.policy.active(),
                        "notifications":persisted.push_subscriptions.iter().any(|subscription| subscription.device_id == device.id)
                            || persisted.fcm_devices.iter().any(|row|row.device_id==device.id)
                            || persisted.apns_devices.iter().any(|registration| registration.device_id == device.id)
                    })).collect::<Vec<_>>()})
            }
            Some("shutdown") => json!({"stopping":true}),
            Some("reload-targets") => {
                self.reload_targets()?;
                self.0
                    .visible_notice_scopes
                    .lock()
                    .await
                    .retain(|scope, _| self.target(Some(&scope.target)).is_ok());
                json!({"reloaded":true})
            }
            Some("reload-tls") => {
                let mut replacements = Vec::with_capacity(self.0.tls_identities.len());
                for identity in &self.0.tls_identities {
                    let replacement = RustlsConfig::from_pem_file(&identity.cert, &identity.key)
                        .await
                        .with_context(|| {
                            format!("reload TLS identity for listener {}", identity.id)
                        })?;
                    replacements.push(replacement);
                }
                let mut listeners = Vec::with_capacity(replacements.len());
                for (identity, replacement) in self.0.tls_identities.iter().zip(replacements) {
                    identity.config.reload_from_config(replacement.get_inner());
                    listeners.push(identity.id.clone());
                }
                json!({"reloaded":true,"listeners":listeners})
            }
            Some("revoke") => {
                let id =
                    Uuid::parse_str(request["device_id"].as_str().context("device ID missing")?)?;
                let mut persisted = self.0.persisted.lock().await;
                let mut next = persisted.clone();
                let before = next.devices.len();
                next.fcm_devices.retain(|row| row.device_id != id);
                next.devices.retain(|device| device.id != id);
                next.push_subscriptions
                    .retain(|subscription| subscription.device_id != id);
                next.apns_devices
                    .retain(|registration| registration.device_id != id);
                if next.devices.len() != before {
                    next.record_access(id, "revoke");
                    save(&self.0.directory, &next)?;
                    *persisted = next;
                }
                let revoked = persisted.devices.len() != before;
                drop(persisted);
                self.0.push_failures.lock().await.remove(&id);
                self.0.web_tests.lock().await.remove(&id);
                self.0.apns_tests.lock().await.remove(&id);
                live_activity::cancel(self, id, None).await;
                json!({"revoked":revoked})
            }
            _ => json!({"error":"INVALID_REQUEST"}),
        };
        let mut stream = reader.into_inner();
        stream
            .write_all(serde_json::to_string(&response)?.as_bytes())
            .await?;
        stream.write_all(b"\n").await?;
        if shutdown {
            self.0.shutdown.notify_one();
        }
        Ok(())
    }

    fn vapid_public_key(&self, persisted: &Persisted) -> Result<String> {
        let builder = VapidSignatureBuilder::from_base64_no_sub(&persisted.vapid_private_key)?;
        Ok(URL_SAFE_NO_PAD.encode(builder.get_public_key()))
    }

    async fn send_push(
        &self,
        record: &PushSubscription,
        body: &str,
        notice: Option<&Notice>,
        unread: Option<usize>,
    ) -> PushOutcome {
        let private_key = self.0.persisted.lock().await.vapid_private_key.clone();
        let signature = match VapidSignatureBuilder::from_base64(&private_key, &record.subscription)
            .and_then(|builder| builder.build())
        {
            Ok(signature) => signature,
            Err(_) => return PushOutcome::Failed,
        };
        let payload = json!({
            "title": "ZedLink",
            "body": body,
            "tag": notice.map_or("zedlink-test", |event| event.id.as_str()),
            "event": notice.map(|event| &event.id),
            "unread": unread,
            "kind": notice.map(|event| event.kind),
        });
        let encoded = match serde_json::to_vec(&payload) {
            Ok(encoded) => encoded,
            Err(_) => return PushOutcome::Failed,
        };
        let mut builder = WebPushMessageBuilder::new(&record.subscription);
        builder.set_payload(ContentEncoding::Aes128Gcm, &encoded);
        builder.set_ttl(300);
        builder.set_urgency(
            if notice.is_some_and(|n| matches!(n.kind, NoticeKind::Approval | NoticeKind::Input)) {
                Urgency::High
            } else {
                Urgency::Normal
            },
        );
        builder.set_vapid_signature(signature);
        let message = match builder.build() {
            Ok(message) => message,
            Err(_) => return PushOutcome::Failed,
        };
        match tokio::time::timeout(PUSH_TIMEOUT, self.0.push_client.send(message)).await {
            Ok(Ok(())) => PushOutcome::Sent,
            Ok(Err(WebPushError::ServerError { retry_after, .. })) => {
                PushOutcome::Retry(retry_after.unwrap_or(Duration::from_secs(10)))
            }
            Ok(Err(WebPushError::EndpointNotFound(_) | WebPushError::EndpointNotValid(_))) => {
                PushOutcome::Stale
            }
            _ => PushOutcome::Failed,
        }
    }

    async fn update_inbox(&self, device_id: Uuid, update: notices::Update) -> Result<bool> {
        let visible = self.0.visible_notice_scopes.lock().await;
        let mut persisted = self.0.persisted.lock().await;
        let mut next = persisted.clone();
        let device = next
            .devices
            .iter_mut()
            .find(|device| device.id == device_id)
            .context("device removed")?;
        if let Some(mut preferences) = update.preferences {
            if device.policy.targets.is_some() {
                // Editing the visible inbox must preserve hidden projects' mute rules.
                let visible_rule = |rule: &[String; 3]| self.visible_to(&device.policy, &rule[0]);
                if !preferences.muted.iter().all(visible_rule) {
                    return Ok(false);
                }
                preferences.muted.extend(
                    device
                        .preferences
                        .muted
                        .iter()
                        .filter(|rule| !visible_rule(rule))
                        .cloned(),
                );
                if !preferences.valid() {
                    return Ok(false);
                }
            }
            device.preferences = preferences;
        }
        let now = unix_seconds();
        for event in &next.notice_history {
            if visible.contains_key(&event.scope)
                && self.visible_to(&device.policy, &event.scope.target)
                && !event.expired(now)
                && update.read.contains(&event.id)
            {
                device.read.insert(event.id.clone());
            }
        }
        save(&self.0.directory, &next)?;
        *persisted = next;
        Ok(true)
    }

    async fn notice_inbox(&self, device_id: Uuid) -> Value {
        let failures = self
            .0
            .push_failures
            .lock()
            .await
            .get(&device_id)
            .copied()
            .unwrap_or_default();
        let visible = self.0.visible_notice_scopes.lock().await;
        let persisted = self.0.persisted.lock().await;
        let Some(device) = persisted
            .devices
            .iter()
            .find(|device| device.id == device_id)
        else {
            return Value::Null;
        };
        let now = unix_seconds();
        let mut read = vec![];
        let mut silenced = vec![];
        let mut events = vec![];
        for event in persisted.notice_history.iter().rev().filter(|event| {
            !event.expired(now) && self.visible_to(&device.policy, &event.scope.target)
        }) {
            let Some(agent) = visible.get(&event.scope) else {
                continue;
            };
            if device.read.contains(&event.id) {
                read.push(&event.id);
            }
            if device.preferences.silent(event, agent, event.created)
                || device.preferences.silent(event, agent, now)
            {
                silenced.push(&event.id);
            }
            events.push(event);
        }
        let mut preferences = device.preferences.clone();
        preferences
            .muted
            .retain(|[target, _, _]| self.visible_to(&device.policy, target));
        json!({
            "gateway_id": persisted.gateway_id,
            "push_enabled": self.0.apns.is_some() && persisted.apns_devices.iter().any(|row| row.device_id == device_id),
            "supports_snooze": true, "preferences": preferences, "read":read, "silenced":silenced, "push_failures":failures,
            "events": events,
        })
    }

    async fn scan_notices(
        &self,
        target: &ProbeTarget,
        previous: &HashMap<ThreadScope, Observation>,
    ) -> (
        HashMap<ThreadScope, String>,
        HashMap<ThreadScope, Observation>,
        Vec<Notice>,
    ) {
        let mut observed = HashMap::new();
        let mut visible = HashMap::new();
        let mut notices = Vec::new();
        let Some(list) = self
            .notice_probe(&target.id, "thread.list", json!({}))
            .await
        else {
            // Keep cursors across transport failures. Hide those rows until exposure is verified again.
            observed.extend(
                previous
                    .iter()
                    .filter(|(scope, _)| scope.target == target.id)
                    .map(|(scope, row)| (scope.clone(), row.clone())),
            );
            return (visible, observed, notices);
        };
        let (Some(instance), Some(epoch), Some(threads)) = (
            list["instance_id"].as_str(),
            list["epoch"].as_str(),
            list["threads"].as_array(),
        ) else {
            observed.extend(
                previous
                    .iter()
                    .filter(|(scope, _)| scope.target == target.id)
                    .map(|(scope, row)| (scope.clone(), row.clone())),
            );
            return (visible, observed, notices);
        };
        for thread in threads {
            let Some(id) = thread["thread_id"].as_str() else {
                continue;
            };
            let scope = ThreadScope {
                target: target.id.clone(),
                instance: instance.to_owned(),
                epoch: epoch.to_owned(),
                thread: id.to_owned(),
            };
            visible.insert(
                scope.clone(),
                thread["agent"]["name"]
                    .as_str()
                    .unwrap_or("Zed Agent")
                    .to_owned(),
            );
            let old = previous.get(&scope);
            if let Some((observation, events)) = self.observe_notices(&scope, thread, old).await {
                notices.extend(notices::changes(
                    &scope,
                    old,
                    &observation,
                    &events,
                    unix_seconds(),
                ));
                observed.insert(scope, observation);
            } else if let Some(old) = old {
                observed.insert(scope, old.clone());
            }
        }
        (visible, observed, notices)
    }

    async fn notice_probe(&self, target: &str, method: &str, params: Value) -> Option<Value> {
        let request =
            json!({"version": 1, "method": method, "params": params, "request_id": Uuid::new_v4()});
        tokio::time::timeout(Duration::from_secs(2), self.probe(Some(target), &request))
            .await
            .ok()?
            .ok()?
            .get("result")
            .cloned()
    }

    async fn observe_notices(
        &self,
        scope: &ThreadScope,
        thread: &Value,
        previous: Option<&Observation>,
    ) -> Option<(Observation, Vec<Value>)> {
        let mut observation = Observation {
            status: thread["status"].as_str()?.to_owned(),
            had_error: thread["had_error"].as_bool().unwrap_or(false),
            sequence: thread["last_sequence"].as_u64()?,
            ..Observation::default()
        };
        let params =
            json!({"instance_id": scope.instance, "epoch": scope.epoch, "thread_id": scope.thread});
        let matches_scope = |value: &Value| {
            value["instance_id"] == scope.instance
                && value["epoch"] == scope.epoch
                && value["thread_id"] == scope.thread
        };
        if thread["approval_count"].as_u64() != Some(0) {
            let mut bounded = params.clone();
            bounded["tail_entry_count"] = json!(1);
            let result = self
                .notice_probe(&scope.target, "thread.snapshot", bounded)
                .await?;
            if !matches_scope(&result) || !result["pending_approvals"].is_array() {
                return None;
            }
            observation.approvals = notices::pending_approval_keys(&result);
        }
        if thread["input_count"].as_u64() != Some(0) {
            let result = self
                .notice_probe(&scope.target, "thread.elicitations", params.clone())
                .await?;
            // Older probes validate the request scope but only echo the thread ID.
            if result["thread_id"] != scope.thread {
                return None;
            }
            observation.inputs = result["elicitations"]
                .as_array()?
                .iter()
                .filter(|row| row["status"] == "pending")
                .filter_map(|row| row["elicitation_id"].as_str().map(str::to_owned))
                .collect();
        }
        let after = previous.map(|row| row.sequence).or_else(|| {
            // A short turn can finish before its first listing. Only replay recent native
            // activity on initial discovery, and still deduplicate by its native sequence.
            thread["last_activity_ms"]
                .as_u64()
                .filter(|last| (unix_seconds() * 1000).saturating_sub(*last) <= 15_000)
                .map(|_| 0)
        });
        let mut events = Vec::new();
        if let Some(after) = after.filter(|sequence| *sequence < observation.sequence) {
            events = match self.notice_events(scope, after).await? {
                Some(events) => events,
                None => {
                    // Re-exposure or a pruned event ring can invalidate a cursor while
                    // newer stop events are still available. Find a valid recent suffix.
                    let mut lower = after.max(observation.sequence.saturating_sub(65));
                    let mut upper = observation.sequence;
                    let mut replay = Vec::new();
                    while upper.saturating_sub(lower) > 1 {
                        let mid = lower + (upper - lower) / 2;
                        match self.notice_events(scope, mid).await? {
                            Some(events) => {
                                upper = mid;
                                replay = events;
                            }
                            None => lower = mid,
                        }
                    }
                    replay
                }
            };
        }
        Some((observation, events))
    }

    async fn notice_events(&self, scope: &ThreadScope, after: u64) -> Option<Option<Vec<Value>>> {
        let request = json!({
            "version": 1, "method": "thread.events", "request_id": Uuid::new_v4(),
            "params": {"instance_id":scope.instance, "epoch":scope.epoch, "thread_id":scope.thread,
                       "after_sequence":after}
        });
        let reply = tokio::time::timeout(
            Duration::from_secs(2),
            self.probe(Some(&scope.target), &request),
        )
        .await
        .ok()?
        .ok()?;
        if let Some(result) = reply.get("result") {
            if result["instance_id"] != scope.instance
                || result["epoch"] != scope.epoch
                || result["thread_id"] != scope.thread
            {
                return None;
            }
            return Some(Some(result["events"].as_array()?.clone()));
        }
        (reply["error"]["code"] == "RESYNC_REQUIRED").then_some(None)
    }

    async fn notification_monitor(&self) {
        let queues = self.delivery_queues();
        let mut previous = HashMap::new();
        let mut interval = tokio::time::interval(NOTIFICATION_POLL);
        interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            interval.tick().await;
            if self.0.persisted.lock().await.devices.is_empty() {
                previous.clear();
                self.0.visible_notice_scopes.lock().await.clear();
                continue;
            }
            let mut scans = stream::iter(self.targets().clone())
                .map(|target| {
                    let previous = &previous;
                    async move { self.scan_notices(&target, previous).await }
                })
                .buffer_unordered(4);
            let mut visible = HashMap::new();
            let mut next = HashMap::new();
            let mut notices = Vec::new();
            while let Some((scopes, observations, batch)) = scans.next().await {
                visible.extend(scopes);
                next.extend(observations);
                notices.extend(batch);
            }
            drop(scans);
            {
                let mut current = self.0.visible_notice_scopes.lock().await;
                visible.retain(|scope, _| self.target(Some(&scope.target)).is_ok());
                notices.retain(|event| visible.contains_key(&event.scope));
                *current = visible;
            }
            match self.record_notices(notices).await {
                Ok(recorded) => {
                    previous = next;
                    for notice in recorded {
                        // The inbox retains notices when the push queue is full or delivery fails.
                        for queue in &queues {
                            if queue.try_send(notice.clone()).is_err() {
                                eprintln!("ZedLink push queue full, saved alert in inbox");
                            }
                        }
                    }
                }
                Err(_) => eprintln!("ZedLink could not save the notification inbox"),
            }
        }
    }

    async fn record_notices(&self, notices: Vec<Notice>) -> Result<Vec<Notice>> {
        let mut persisted = self.0.persisted.lock().await;
        let mut ids = persisted
            .notice_history
            .iter()
            .map(|notice| notice.id.clone())
            .collect::<HashSet<_>>();
        let new = notices
            .into_iter()
            .filter(|notice| ids.insert(notice.id.clone()))
            .collect::<Vec<_>>();
        let now = unix_seconds();
        let prune = persisted
            .notice_history
            .first()
            .is_some_and(|notice| notice.expired(now));
        if new.is_empty() && !prune {
            return Ok(vec![]);
        }
        let mut next = persisted.clone();
        next.notice_history.retain(|notice| !notice.expired(now));
        next.notice_history.extend(new.iter().cloned());
        if next.notice_history.len() > MAX_NOTICES {
            next.notice_history
                .drain(..next.notice_history.len() - MAX_NOTICES);
        }
        for device in &mut next.devices {
            device
                .read
                .retain(|id| next.notice_history.iter().any(|event| &event.id == id));
        }
        save(&self.0.directory, &next)?;
        let has_delivery = !next.push_subscriptions.is_empty()
            || (self.0.apns.is_some() && !next.apns_devices.is_empty())
            || (self.0.fcm.is_some() && !next.fcm_devices.is_empty());
        *persisted = next;
        Ok(if has_delivery { new } else { vec![] })
    }
}

#[cfg(windows)]
fn validate_probe_socket(probe: &Path) -> Result<()> {
    if !windows_ipc::is_endpoint(probe) {
        bail!("invalid local endpoint");
    }
    Ok(())
}
#[cfg(unix)]
fn validate_probe_socket(probe: &Path) -> Result<()> {
    let metadata = fs::metadata(probe).context("native probe socket unavailable")?;
    let parent = fs::metadata(probe.parent().context("probe parent missing")?)?;
    if !metadata.file_type().is_socket()
        || metadata.permissions().mode() & 0o077 != 0
        || !parent.is_dir()
        || parent.permissions().mode() & 0o077 != 0
    {
        bail!("native probe must be in a private directory with private socket permissions");
    }
    Ok(())
}
async fn info(State(state): State<Gateway>) -> Json<Value> {
    let mut origins = state
        .0
        .tls_identities
        .iter()
        .filter(|listener| listener.bound.load(std::sync::atomic::Ordering::Relaxed))
        .filter_map(|listener| listener.url.as_deref())
        .collect::<Vec<_>>();
    origins.sort_unstable();
    origins.dedup();
    Json(json!({
        "version": 1,
        "gateway_id": state.0.persisted.lock().await.gateway_id,
        "route_origins": origins,
        "gateway_capabilities": ["notifications.inbox", "notifications.update", "terminal.stream", "activity.multiple", "machine.metrics"],
    }))
}
async fn pair(State(state): State<Gateway>, Json(request): Json<PairRequest>) -> impl IntoResponse {
    if request.device_name.trim().is_empty() || request.device_name.len() > 64 {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    let mut pairing = state.0.pairing.lock().await;
    let Some(active) = pairing.as_mut() else {
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"PAIRING_UNAVAILABLE"})),
        );
    };
    if Instant::now() >= active.expires || active.attempts >= 5 {
        drop(state.0.pairing_updates.send(PairingUpdate {
            pairing_id: active.id,
            status: "expired",
            attempts_remaining: 0,
        }));
        *pairing = None;
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"PAIRING_EXPIRED"})),
        );
    }
    active.attempts += 1;
    let valid = match active.kind {
        PairingKind::Hex => {
            let decoded = hex::decode(&request.code).unwrap_or_default();
            decoded.len() == 32 && bool::from(active.digest.ct_eq(&digest(&decoded)))
        }
        PairingKind::Decimal => {
            request.code.len() == 10
                && request.code.bytes().all(|byte| byte.is_ascii_digit())
                && bool::from(active.digest.ct_eq(&digest(request.code.as_bytes())))
        }
    };
    if !valid {
        drop(state.0.pairing_updates.send(PairingUpdate {
            pairing_id: active.id,
            status: "attempt_failed",
            attempts_remaining: 5_u8.saturating_sub(active.attempts),
        }));
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"PAIRING_INVALID"})),
        );
    }
    let mut persisted = state.0.persisted.lock().await;
    if persisted.devices.len() >= MAX_DEVICES {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            Json(json!({"error":"RATE_LIMITED"})),
        );
    }
    let token: [u8; 32] = rand::random();
    let id = Uuid::new_v4();
    let mut next = persisted.clone();
    next.devices.push(Device {
        policy: DevicePolicy::default(),
        preferences: Default::default(),
        read: HashSet::new(),
        read_only: false,
        id,
        name: request.device_name,
        digest: hex::encode(digest(&token)),
    });
    next.record_access(id, "pair");
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    drop(state.0.pairing_updates.send(PairingUpdate {
        pairing_id: active.id,
        status: "paired",
        attempts_remaining: 5_u8.saturating_sub(active.attempts),
    }));
    *pairing = None;
    (
        StatusCode::OK,
        Json(json!({"device_id":id,"token":hex::encode(token),"gateway_id":persisted.gateway_id})),
    )
}

async fn pairing_events(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Query(query): Query<PairingEventQuery>,
    upgrade: WebSocketUpgrade,
) -> Response {
    let Ok(pairing_id) = Uuid::parse_str(&query.pairing_id) else {
        return StatusCode::BAD_REQUEST.into_response();
    };
    let watch_token = headers
        .get(header::SEC_WEBSOCKET_PROTOCOL)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| {
            value.split(',').map(str::trim).find_map(|protocol| {
                protocol
                    .strip_prefix("zedlink-pairing-token-")
                    .map(str::to_owned)
            })
        })
        .and_then(|token| hex::decode(token).ok());
    let Some(watch_token) = watch_token.filter(|token| token.len() == 32) else {
        return StatusCode::UNAUTHORIZED.into_response();
    };
    let watch_digest = digest(&watch_token);
    let receiver = state.0.pairing_updates.subscribe();
    let mut pairing = state.0.pairing.lock().await;
    let Some(active) = pairing.as_ref() else {
        return StatusCode::GONE.into_response();
    };
    if active.id != pairing_id || !bool::from(active.watch_digest.ct_eq(&watch_digest)) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    if Instant::now() >= active.expires {
        drop(state.0.pairing_updates.send(PairingUpdate {
            pairing_id,
            status: "expired",
            attempts_remaining: 0,
        }));
        *pairing = None;
        return StatusCode::GONE.into_response();
    }
    drop(pairing);
    let Ok(permit) = state.0.websocket_limit.clone().try_acquire_owned() else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    upgrade
        .protocols(["zedlink-pairing-v1"])
        .on_upgrade(move |socket| pairing_event_stream(socket, state, pairing_id, receiver, permit))
        .into_response()
}

async fn send_pairing_event(socket: &mut WebSocket, event: Value) -> bool {
    tokio::time::timeout(
        Duration::from_secs(5),
        socket.send(Message::Text(event.to_string().into())),
    )
    .await
    .is_ok_and(|result| result.is_ok())
}

async fn pairing_event_stream(
    mut socket: WebSocket,
    state: Gateway,
    pairing_id: Uuid,
    mut receiver: broadcast::Receiver<PairingUpdate>,
    _permit: tokio::sync::OwnedSemaphorePermit,
) {
    let mut interval = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            update = receiver.recv() => {
                match update {
                    Ok(update) if update.pairing_id == pairing_id => {
                        let terminal = matches!(update.status, "paired" | "expired" | "replaced");
                        if !send_pairing_event(&mut socket, json!({
                            "pairing_id": update.pairing_id,
                            "status": update.status,
                            "attempts_remaining": update.attempts_remaining,
                        })).await || terminal {
                            break;
                        }
                    }
                    Ok(_) => {}
                    Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
            _ = interval.tick() => {
                let (status, expires_seconds, attempts_remaining) = {
                    let mut pairing = state.0.pairing.lock().await;
                    match pairing.as_ref() {
                        Some(active) if active.id == pairing_id && Instant::now() < active.expires => (
                            "active",
                            active.expires.saturating_duration_since(Instant::now()).as_secs(),
                            5_u8.saturating_sub(active.attempts),
                        ),
                        Some(active) if active.id == pairing_id => {
                            *pairing = None;
                            ("expired", 0, 0)
                        }
                        _ => ("replaced", 0, 0),
                    }
                };
                if status == "expired" {
                    drop(state.0.pairing_updates.send(PairingUpdate {
                        pairing_id,
                        status,
                        attempts_remaining,
                    }));
                }
                if !send_pairing_event(&mut socket, json!({
                    "pairing_id": pairing_id,
                    "status": status,
                    "expires_seconds": expires_seconds,
                    "attempts_remaining": attempts_remaining,
                })).await || status != "active" {
                    break;
                }
            }
        }
    }
    if let Err(error) = socket.close().await {
        eprintln!("pairing event stream close failed: {error}");
    }
}

async fn notification_config(
    State(state): State<Gateway>,
    headers: HeaderMap,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let persisted = state.0.persisted.lock().await;
    let public_key = match state.vapid_public_key(&persisted) {
        Ok(public_key) => public_key,
        Err(_) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(json!({"error":"INTERNAL_ERROR"})),
            );
        }
    };
    let enabled = persisted
        .push_subscriptions
        .iter()
        .any(|subscription| subscription.device_id == device_id);
    (
        StatusCode::OK,
        Json(json!({
            "version": 1,
            "supported": true,
            "enabled": enabled,
            "application_server_key": public_key,
        })),
    )
}

async fn notification_subscribe(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(subscription): Json<SubscriptionInfo>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    if !valid_subscription(&subscription) {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_SUBSCRIPTION"})),
        );
    }
    let mut persisted = state.0.persisted.lock().await;
    let mut next = persisted.clone();
    next.push_subscriptions
        .retain(|record| record.subscription.endpoint != subscription.endpoint);
    next.push_subscriptions.push(PushSubscription {
        device_id,
        subscription,
    });
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    (StatusCode::OK, Json(json!({"enabled":true})))
}

async fn notification_unsubscribe(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(request): Json<UnsubscribeRequest>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    if request.endpoint.is_empty() || request.endpoint.len() > 2048 {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    let mut persisted = state.0.persisted.lock().await;
    let mut next = persisted.clone();
    next.push_subscriptions.retain(|record| {
        record.device_id != device_id || record.subscription.endpoint != request.endpoint
    });
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    state
        .0
        .web_tests
        .lock()
        .await
        .retain(|id, test| *id != device_id || test.endpoint != request.endpoint);
    (StatusCode::OK, Json(json!({"enabled":false})))
}

async fn notification_status(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(request): Json<UnsubscribeRequest>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    if request.endpoint.is_empty() || request.endpoint.len() > 2048 {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    let enabled = state
        .0
        .persisted
        .lock()
        .await
        .push_subscriptions
        .iter()
        .any(|record| {
            record.device_id == device_id && record.subscription.endpoint == request.endpoint
        });
    let last_test = state
        .0
        .web_tests
        .lock()
        .await
        .get(&device_id)
        .filter(|test| enabled && test.endpoint == request.endpoint)
        .map(|test| test.status);
    (
        StatusCode::OK,
        Json(json!({"enabled":enabled, "last_test":last_test})),
    )
}

async fn notification_test(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(request): Json<NotificationTestRequest>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let subscription = state
        .0
        .persisted
        .lock()
        .await
        .push_subscriptions
        .iter()
        .find(|record| {
            record.device_id == device_id && record.subscription.endpoint == request.endpoint
        })
        .cloned();
    let Some(subscription) = subscription else {
        return (
            StatusCode::CONFLICT,
            Json(json!({"error":"NOTIFICATIONS_DISABLED"})),
        );
    };
    if request.delay_seconds == 10 {
        let id = Uuid::new_v4();
        {
            let mut tests = state.0.web_tests.lock().await;
            if tests
                .get(&device_id)
                .is_some_and(|test| test.status == "scheduled")
            {
                return (
                    StatusCode::CONFLICT,
                    Json(json!({"error":"PUSH_TEST_PENDING"})),
                );
            }
            tests.insert(
                device_id,
                WebPushTest {
                    id,
                    endpoint: request.endpoint,
                    status: "scheduled",
                },
            );
        }
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs(10)).await;
            // Recheck ownership and keys after the delay. Revocation and
            // unsubscribe also invalidate the task if the device re-pairs.
            let present = state
                .0
                .persisted
                .lock()
                .await
                .push_subscriptions
                .contains(&subscription);
            {
                let mut tests = state.0.web_tests.lock().await;
                if !tests.get(&device_id).is_some_and(|test| test.id == id) {
                    return;
                }
                if !present {
                    tests.remove(&device_id);
                    return;
                }
            }
            let result = match state
                .send_push(
                    &subscription,
                    "Your ZedLink background test arrived.",
                    None,
                    None,
                )
                .await
            {
                PushOutcome::Sent => "accepted",
                PushOutcome::Stale => "expired",
                PushOutcome::Retry(_) | PushOutcome::Failed => "failed",
            };
            if let Some(test) = state
                .0
                .web_tests
                .lock()
                .await
                .get_mut(&device_id)
                .filter(|test| test.id == id)
            {
                test.status = result;
            }
        });
        return (StatusCode::ACCEPTED, Json(json!({"scheduled":true})));
    }
    if request.delay_seconds != 0 {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    match state
        .send_push(
            &subscription,
            "Notifications are ready for this device.",
            None,
            None,
        )
        .await
    {
        PushOutcome::Sent => (StatusCode::OK, Json(json!({"delivered":true}))),
        PushOutcome::Stale => (
            StatusCode::GONE,
            Json(json!({"error":"SUBSCRIPTION_EXPIRED"})),
        ),
        PushOutcome::Failed | PushOutcome::Retry(_) => (
            StatusCode::BAD_GATEWAY,
            Json(json!({"error":"PUSH_DELIVERY_FAILED"})),
        ),
    }
}

async fn apns_status(State(state): State<Gateway>, headers: HeaderMap) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let enabled = state
        .0
        .persisted
        .lock()
        .await
        .apns_devices
        .iter()
        .any(|record| record.device_id == device_id);
    let mut status = json!({"supported":state.0.apns.is_some(), "enabled":enabled});
    if let Some(provider) = &state.0.apns {
        status["topic"] = json!(provider.topic);
        if let Some((_, result)) = state.0.apns_tests.lock().await.get(&device_id) {
            status["last_test"] = json!(result);
        }
    }
    (StatusCode::OK, Json(status))
}

async fn apns_register(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(request): Json<ApnsRegistrationRequest>,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    if state.0.apns.is_none() {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"APNS_NOT_CONFIGURED"})),
        );
    }
    if !valid_apns_token(&request.token)
        || !matches!(request.environment.as_str(), "sandbox" | "production")
    {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    let token = request.token.to_ascii_lowercase();
    let mut persisted = state.0.persisted.lock().await;
    if persisted.apns_devices.iter().any(|record| {
        record.device_id == device_id
            && record.token == token
            && record.environment == request.environment
    }) {
        return (StatusCode::OK, Json(json!({"enabled":true})));
    }
    let mut next = persisted.clone();
    next.apns_devices
        .retain(|record| record.device_id != device_id && record.token != token);
    next.apns_devices.push(ApnsDevice {
        device_id,
        token,
        environment: request.environment,
    });
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    state.0.apns_tests.lock().await.remove(&device_id);
    (StatusCode::OK, Json(json!({"enabled":true})))
}

async fn apns_unregister(State(state): State<Gateway>, headers: HeaderMap) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let mut persisted = state.0.persisted.lock().await;
    let mut next = persisted.clone();
    next.apns_devices
        .retain(|record| record.device_id != device_id);
    if save(&state.0.directory, &next).is_err() {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error":"INTERNAL_ERROR"})),
        );
    }
    *persisted = next;
    state.0.apns_tests.lock().await.remove(&device_id);
    live_activity::cancel(&state, device_id, None).await;
    (StatusCode::OK, Json(json!({"enabled":false})))
}

async fn apns_test(
    State(state): State<Gateway>,
    headers: HeaderMap,
    body: Bytes,
) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let Some(provider) = &state.0.apns else {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"APNS_NOT_CONFIGURED"})),
        );
    };
    let registration = state
        .0
        .persisted
        .lock()
        .await
        .apns_devices
        .iter()
        .find(|record| record.device_id == device_id)
        .cloned();
    let Some(registration) = registration else {
        return (
            StatusCode::CONFLICT,
            Json(json!({"error":"NOTIFICATIONS_DISABLED"})),
        );
    };
    let gateway_id = state.0.persisted.lock().await.gateway_id.to_string();
    if !body.is_empty() {
        let options = serde_json::from_slice::<Value>(&body).unwrap_or(Value::Null);
        if options == json!({"delay_seconds":10}) {
            let id = Uuid::new_v4();
            let mut tests = state.0.apns_tests.lock().await;
            if tests
                .get(&device_id)
                .is_some_and(|(_, status)| *status == "scheduled")
            {
                return (StatusCode::CONFLICT, Json(json!({"error":"TEST_PENDING"})));
            }
            tests.insert(device_id, (id, "scheduled"));
            drop(tests);
            let gateway = state.clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(10)).await;
                // Disabling alerts, rotating the registration or revoking the device cancels this test.
                let current = gateway
                    .0
                    .persisted
                    .lock()
                    .await
                    .apns_devices
                    .contains(&registration);
                let mut tests = gateway.0.apns_tests.lock().await;
                if tests.get(&device_id).map(|test| test.0) != Some(id) {
                    return;
                }
                if !current {
                    tests.remove(&device_id);
                    return;
                }
                drop(tests);
                let Some(provider) = &gateway.0.apns else {
                    return;
                };
                let outcome = provider
                    .send(
                        &registration,
                        "Background test from your ZedLink gateway.",
                        &gateway_id,
                        None,
                        None,
                    )
                    .await;
                let mut tests = gateway.0.apns_tests.lock().await;
                if let Some(test) = tests.get_mut(&device_id).filter(|test| test.0 == id) {
                    test.1 = match outcome {
                        PushOutcome::Sent => "accepted",
                        PushOutcome::Stale => "expired",
                        _ => "failed",
                    };
                }
            });
            return (StatusCode::OK, Json(json!({"scheduled":true})));
        }
        if options != json!({}) {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
    }
    match provider
        .send(
            &registration,
            "Native push is ready for this device.",
            &gateway_id,
            None,
            None,
        )
        .await
    {
        PushOutcome::Sent => (StatusCode::OK, Json(json!({"delivered":true}))),
        PushOutcome::Stale => (
            StatusCode::GONE,
            Json(json!({"error":"SUBSCRIPTION_EXPIRED"})),
        ),
        PushOutcome::Failed | PushOutcome::Retry(_) => (
            StatusCode::BAD_GATEWAY,
            Json(json!({"error":"PUSH_FAILED"})),
        ),
    }
}

fn viewer_method(method: &str) -> bool {
    matches!(
        method,
        "instance.list"
            | "machine.metrics"
            | "instance.info"
            | "notifications.inbox"
            | "notifications.update"
            | "session.resume"
            | "thread.list"
            | "thread.snapshot"
            | "thread.events"
            | "thread.history"
            | "thread.tool_output"
            | "thread.image"
            | "thread.commands"
            | "thread.settings"
            | "thread.elicitations"
            | "thread.queue"
            | "thread.edit_review"
            | "thread.approvals"
            | "request.status"
            | "diagram.render"
    )
}

fn apply_device_access(info: &mut Value, read_only: bool) {
    if !info.is_object() {
        return;
    }
    info["read_only"] = json!(read_only);
    if !read_only
        && let Some(items) = info["capabilities"].as_array_mut()
        && items.iter().any(|item| item == "project.image")
    {
        items.push(json!("page.preview"));
    }
    if read_only && let Some(items) = info["capabilities"].as_array_mut() {
        items.retain(|item| {
            item.as_str().is_some_and(|name| {
                viewer_method(name) || matches!(name, "thread.snapshot.delta" | "thread.subagents")
            })
        });
    }
}

// Queue previews are shared, but only the originating controller gets a mutation handle.
fn scope_queue_entries(result: &mut Value, device: &str, read_only: bool) {
    let Some(entries) = result.get_mut("entries").and_then(Value::as_array_mut) else {
        return;
    };
    let prefix = format!("{device}:");
    for entry in entries.iter_mut().filter_map(Value::as_object_mut) {
        entry.remove("original_request_id");
        let native_id = entry.remove("native_request_id");
        if !read_only
            && let Some(id) = native_id
                .as_ref()
                .and_then(Value::as_str)
                .and_then(|id| id.strip_prefix(&prefix))
                .filter(|id| !id.is_empty() && id.len() <= 80)
        {
            entry.insert("original_request_id".into(), json!(id));
        }
    }
}

async fn no_store(mut response: Response) -> Response {
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

async fn rpc(State(state): State<Gateway>, headers: HeaderMap, body: Bytes) -> impl IntoResponse {
    let Some(device_id) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let Some((read_only, policy)) = state.access(device_id).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let response = scoped_rpc(&state, body, device_id, read_only, &policy).await;
    // A slow probe can complete after the administrator changes the device's scope.
    if state.access(device_id).await != Some((read_only, policy)) {
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"DEVICE_ACCESS_CHANGED"})),
        );
    }
    response
}

async fn scoped_rpc(
    state: &Gateway,
    body: Bytes,
    device_id: Uuid,
    read_only: bool,
    policy: &DevicePolicy,
) -> (StatusCode, Json<Value>) {
    if body.len() > MAX_RPC {
        return (
            StatusCode::PAYLOAD_TOO_LARGE,
            Json(json!({"error":"PAYLOAD_TOO_LARGE"})),
        );
    }
    let mut request: Value = match serde_json::from_slice(&body) {
        Ok(request) => request,
        Err(_) => {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
    };
    let Some(method) = request["method"].as_str().map(str::to_owned) else {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    };
    if !matches!(
        method.as_str(),
        "instance.list"
            | "machine.metrics"
            | "machine.wake"
            | "desktop.open"
            | "notifications.inbox"
            | "notifications.update"
            | "session.resume"
            | "diagram.render"
            | "page.preview"
            | "instance.info"
            | "thread.list"
            | "thread.create"
            | "thread.create.options"
            | "thread.rename"
            | "thread.unexpose"
            | "thread.snapshot"
            | "thread.history"
            | "thread.tool_output"
            | "thread.image"
            | "thread.events"
            | "thread.commands"
            | "thread.settings"
            | "thread.settings.update"
            | "thread.elicitations"
            | "elicitation.respond"
            | "thread.queue"
            | "thread.queue.clear"
            | "thread.queue.remove"
            | "thread.queue.prioritize"
            | "thread.edit_review"
            | "thread.edit_review.respond"
            | "terminal.list"
            | "terminal.snapshot"
            | "clipboard.read"
            | "clipboard.write"
            | "terminal.input"
            | "terminal.create"
            | "terminal.resize"
            | "task.list"
            | "task.stop"
            | "task.catalog"
            | "task.run"
            | "debugger.catalog"
            | "debugger.launch"
            | "debugger.snapshot"
            | "debugger.control"
            | "thread.approvals"
            | "approval.respond"
            | "project.files"
            | "project.directory"
            | "project.file"
            | "project.image"
            | "project.search"
            | "changes.snapshot"
            | "changes.diff"
            | "project.save"
            | "changes.git"
            | "changes.sync"
            | "changes.stage"
            | "changes.unstage"
            | "thread.send"
            | "thread.cancel"
            | "subagent.cancel"
            | "thread.rewind_image"
            | "thread.rewind"
            | "request.status"
    ) {
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"UNSUPPORTED_CAPABILITY"})),
        );
    }
    if read_only && !viewer_method(&method) {
        return (
            StatusCode::FORBIDDEN,
            Json(json!({"error":"DEVICE_READ_ONLY"})),
        );
    }
    let Some(original_request_id) = request["request_id"]
        .as_str()
        .filter(|id| !id.is_empty() && id.len() <= 80)
        .map(str::to_owned)
    else {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    };
    let target_id = request
        .get("target_id")
        .and_then(Value::as_str)
        .map(str::to_owned);
    if target_id
        .as_ref()
        .is_some_and(|id| id.is_empty() || id.len() > 64)
    {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error":"INVALID_REQUEST"})),
        );
    }
    if let Some(object) = request.as_object_mut() {
        object.remove("target_id");
    }
    if policy.targets.is_some()
        && !matches!(
            method.as_str(),
            "instance.list" | "notifications.inbox" | "notifications.update"
        )
    {
        if matches!(
            method.as_str(),
            "desktop.open" | "machine.wake" | "machine.metrics"
        ) || !state
            .target(target_id.as_deref())
            .is_ok_and(|target| policy.allows(&target))
        {
            return (
                StatusCode::FORBIDDEN,
                Json(json!({"error":"DEVICE_TARGET_DENIED"})),
            );
        }
    }
    if method == "page.preview" {
        return page_preview::render(
            state,
            target_id.as_deref(),
            &request["params"],
            device_id,
            &original_request_id,
        )
        .await;
    }
    if method == "diagram.render" {
        if state.target(target_id.as_deref()).is_err() {
            return (
                StatusCode::NOT_FOUND,
                Json(json!({"error":"UNKNOWN_TARGET"})),
            );
        }
        let source = request["params"]["source"].as_str().unwrap_or("");
        if source.is_empty() || source.len() > MAX_DIAGRAM_SOURCE {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_DIAGRAM"})),
            );
        }
        let Ok(permit) = state.0.diagram_limit.clone().try_acquire_owned() else {
            return (
                StatusCode::TOO_MANY_REQUESTS,
                Json(json!({"error":"RENDER_BUSY"})),
            );
        };
        let source = source.to_owned();
        // Rendering can be expensive. Keep it off the async gateway workers and
        // bound the raster size and response before returning anything to a client.
        let rendered = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            render_mermaid_png(&source)
        })
        .await;
        let Ok(Some(png)) = rendered else {
            return (
                StatusCode::UNPROCESSABLE_ENTITY,
                Json(json!({"error":"INVALID_DIAGRAM"})),
            );
        };
        if png.len() > MAX_DIAGRAM_PNG {
            return (
                StatusCode::PAYLOAD_TOO_LARGE,
                Json(json!({"error":"DIAGRAM_TOO_LARGE"})),
            );
        }
        return (
            StatusCode::OK,
            Json(json!({
                "version": 1, "request_id": original_request_id,
                "result": {"mime_type":"image/png", "png_base64": STANDARD.encode(png)}
            })),
        );
    }
    if method == "machine.metrics" {
        if target_id.is_some()
            || !request["params"]
                .as_object()
                .is_some_and(|args| args.is_empty())
        {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
        let state_dir = state.0.directory.clone();
        let metrics = tokio::task::spawn_blocking(move || host::metrics(&state_dir))
            .await
            .ok()
            .flatten();
        return (
            StatusCode::OK,
            Json(json!({"version":1, "request_id":original_request_id,
            "result":{"enabled":metrics.is_some(), "sample":metrics}})),
        );
    }
    if method == "machine.wake" {
        let mut last = state.0.last_wake.lock().await;
        let mut response = json!({"version":1,"request_id":original_request_id});
        match host::send(&state.0.directory, &request["params"], &mut last) {
            Ok(()) => response["result"] = json!({"sent":true}),
            Err(code) => response["error"] = json!({"code":code}),
        }
        return (StatusCode::OK, Json(response));
    }
    if method == "desktop.open" {
        let params = &request["params"];
        if params.as_object().is_none_or(|obj| obj.len() != 1)
            || params["id"]
                .as_str()
                .is_none_or(|id| Uuid::parse_str(id).is_err())
        {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
        return match state
            .desktop_request(&method, params.clone(), device_id, &original_request_id)
            .await
        {
            Ok(response) => (StatusCode::OK, Json(response)),
            Err(_) => (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"DESKTOP_UNAVAILABLE"})),
            ),
        };
    }
    if method == "instance.list" {
        let mut result = state
            .instance_list(request["params"]["include_sessions"] == true, policy)
            .await;
        result["read_only"] = json!(read_only);
        let devices = state.0.persisted.lock().await;
        result["push_registered"] = json!({
            "apple":state.0.apns.is_some() && devices.apns_devices.iter().any(|d|d.device_id==device_id),
            "firebase":state.0.fcm.is_some() && devices.fcm_devices.iter().any(|d|d.device_id==device_id),
        });
        drop(devices);
        result["push_providers"] =
            json!({"apple":state.0.apns.is_some(), "firebase":state.0.fcm.is_some()});
        if !read_only
            && policy.targets.is_none()
            && state.0.directory.join("desktop.sock").exists()
            && let Ok(response) = state
                .desktop_request(
                    "desktop.catalog",
                    json!({}),
                    device_id,
                    &original_request_id,
                )
                .await
            && let Some(projects) = response["result"]["projects"].as_array()
        {
            result["desktop_projects"] = json!(projects);
        }
        if policy.targets.is_none()
            && let Some(policy) = host::policy(&state.0.directory)
        {
            result["host"] = policy.summary(read_only);
        }
        if let Some(targets) = result["targets"].as_array_mut() {
            for target in targets {
                apply_device_access(target, read_only);
            }
        }
        return (
            StatusCode::OK,
            Json(json!({"version":1,"request_id":original_request_id,"result":result})),
        );
    }
    if method == "notifications.update" {
        let Ok(update) = serde_json::from_value::<notices::Update>(request["params"].take()) else {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        };
        if !update.valid() {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
        match state.update_inbox(device_id, update).await {
            Ok(true) => (),
            Ok(false) => {
                return (
                    StatusCode::BAD_REQUEST,
                    Json(json!({"error":"INVALID_REQUEST"})),
                );
            }
            Err(_) => {
                return (
                    StatusCode::INTERNAL_SERVER_ERROR,
                    Json(json!({"error":"UPDATE_FAILED"})),
                );
            }
        }
        return (
            StatusCode::OK,
            Json(json!({"version":1,"request_id":original_request_id,"result":{"updated":true}})),
        );
    }
    if method == "notifications.inbox" {
        let result = state.notice_inbox(device_id).await;
        return (
            StatusCode::OK,
            Json(json!({"version": 1, "request_id": original_request_id, "result": result})),
        );
    }
    if method == "session.resume" {
        let Some(target_id) = target_id.as_deref() else {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        };
        let Ok(target) = state.target(Some(target_id)) else {
            return (
                StatusCode::NOT_FOUND,
                Json(json!({"error":"UNKNOWN_TARGET"})),
            );
        };
        let params = &request["params"];
        let thread_id = params["thread_id"].as_str();
        let pending_id = params["pending_request_id"].as_str();
        if thread_id.is_some_and(|id| id.is_empty() || id.len() > 128)
            || pending_id.is_some_and(|id| id.is_empty() || id.len() > 80)
            || params
                .get("thread_id")
                .is_some_and(|value| !value.is_null() && !value.is_string())
            || params
                .get("pending_request_id")
                .is_some_and(|value| !value.is_null() && !value.is_string())
        {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
        let native_request = |method: &str, params: Value| {
            json!({
                "version": 1, "request_id": Uuid::new_v4().to_string(), "method": method, "params": params,
            })
        };
        let info_response = state
            .probe(Some(target_id), &native_request("instance.info", json!({})))
            .await;
        let Ok(info_response) = info_response else {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
            );
        };
        let Some(info) = info_response.get("result") else {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
            );
        };
        let list_response = state
            .probe(Some(target_id), &native_request("thread.list", json!({})))
            .await;
        let Ok(list_response) = list_response else {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
            );
        };
        let Some(list) = list_response.get("result") else {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
            );
        };
        if !info["instance_id"].is_string()
            || !info["epoch"].is_string()
            || !list["threads"].is_array()
            || info["instance_id"] != list["instance_id"]
            || info["epoch"] != list["epoch"]
        {
            return (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
            );
        }
        let mut snapshot = Value::Null;
        if let Some(thread_id) = thread_id
            && list["threads"].as_array().is_some_and(|threads| {
                threads
                    .iter()
                    .any(|thread| thread["thread_id"] == thread_id)
            })
        {
            let tail_count = if params["instance_id"] == info["instance_id"]
                && params["epoch"] == info["epoch"]
            {
                16
            } else {
                64
            };
            let mut snapshot_params = json!({"thread_id":thread_id, "tail_entry_count":tail_count});
            if params["compact_tools"] == true
                && info["capabilities"]
                    .as_array()
                    .is_some_and(|caps| caps.iter().any(|cap| cap == "thread.tool_output"))
            {
                snapshot_params["compact_tools"] = json!(true);
            }
            let response = state
                .probe(
                    Some(target_id),
                    &native_request("thread.snapshot", snapshot_params),
                )
                .await;
            let Ok(response) = response else {
                return (
                    StatusCode::SERVICE_UNAVAILABLE,
                    Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
                );
            };
            if let Some(result) = response.get("result") {
                if result["instance_id"] != info["instance_id"]
                    || result["epoch"] != info["epoch"]
                    || result["thread_id"] != thread_id
                {
                    return (
                        StatusCode::SERVICE_UNAVAILABLE,
                        Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
                    );
                }
                snapshot = result.clone();
            }
        }
        let mut pending_status = Value::Null;
        if let Some(pending_id) = pending_id {
            let response = state
                .probe(
                    Some(target_id),
                    &native_request(
                        "request.status",
                        json!({
                            "instance_id": info["instance_id"], "epoch": info["epoch"],
                            "original_request_id": format!("{device_id}:{pending_id}"),
                        }),
                    ),
                )
                .await;
            if let Ok(response) = response
                && let Some(result) = response.get("result")
            {
                pending_status = result.clone();
            }
        }
        let mut result = json!({
            "instance_id": info["instance_id"], "epoch": info["epoch"], "capabilities": info["capabilities"],
            "target": {"target_id": target_id, "label": target.label, "available": true},
            "threads": list["threads"], "snapshot": snapshot, "pending_status": pending_status,
        });
        apply_device_access(&mut result, read_only);
        // Leave room for the RPC envelope inside the client's 4 MiB response cap.
        let max_result_size = MAX_PROBE_RESPONSE as usize - 512;
        if serde_json::to_vec(&result).is_ok_and(|body| body.len() > max_result_size) {
            result["snapshot"] = Value::Null;
        }
        if serde_json::to_vec(&result).is_ok_and(|body| body.len() > max_result_size) {
            return (
                StatusCode::PAYLOAD_TOO_LARGE,
                Json(json!({"error":"RESPONSE_TOO_LARGE"})),
            );
        }
        return (
            StatusCode::OK,
            Json(json!({"version":1,"request_id":original_request_id,"result":result})),
        );
    }
    if matches!(
        method.as_str(),
        "thread.send"
            | "thread.create"
            | "thread.rewind_image"
            | "terminal.input"
            | "terminal.create"
            | "terminal.resize"
            | "task.stop"
            | "task.run"
            | "debugger.launch"
            | "debugger.control"
            | "project.save"
            | "changes.git"
            | "changes.sync"
            | "changes.stage"
            | "changes.unstage"
    ) {
        request["request_id"] = json!(format!("{device_id}:{original_request_id}"));
    } else if matches!(
        method.as_str(),
        "request.status" | "thread.queue.remove" | "thread.queue.prioritize"
    ) {
        if method != "request.status"
            && (request["params"]["queue_entry_id"].as_u64().is_none()
                || request["params"]["thread_id"]
                    .as_str()
                    .is_none_or(str::is_empty))
        {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        }
        let Some(original_send_id) = request["params"]["original_request_id"]
            .as_str()
            .filter(|id| !id.is_empty() && id.len() <= 80)
            .map(str::to_owned)
        else {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        };
        request["params"]["original_request_id"] = json!(format!("{device_id}:{original_send_id}"));
    }
    match state.probe(target_id.as_deref(), &request).await {
        Ok(mut response) => {
            response["request_id"] = json!(original_request_id);
            if method == "thread.queue"
                && let Some(result) = response.get_mut("result")
            {
                scope_queue_entries(result, &device_id.to_string(), read_only);
            }
            if method == "instance.info"
                && let Some(result) = response.get_mut("result")
            {
                apply_device_access(result, read_only);
            }
            (StatusCode::OK, Json(response))
        }
        Err(_) => (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error":"INSTANCE_UNAVAILABLE"})),
        ),
    }
}

fn render_mermaid_png(source: &str) -> Option<Vec<u8>> {
    use merman::svg::{HeadlessRenderer, SvgPipeline};
    use resvg::{tiny_skia, usvg};
    if source.is_empty() || source.len() > MAX_DIAGRAM_SOURCE {
        return None;
    }
    let svg = HeadlessRenderer::new()
        .with_strict_parsing()
        .with_vendored_text_measurer()
        .render_svg_with_pipeline_sync(source, &SvgPipeline::resvg_safe())
        .ok()
        .flatten()?;
    if svg.len() > 4 * 1024 * 1024 {
        return None;
    }
    let mut fonts = usvg::fontdb::Database::new();
    fonts.load_system_fonts();
    let options = usvg::Options {
        fontdb: Arc::new(fonts),
        // Mermaid text is client supplied. Never let SVG hrefs read host files.
        image_href_resolver: usvg::ImageHrefResolver {
            resolve_data: usvg::ImageHrefResolver::default_data_resolver(),
            resolve_string: Box::new(|_, _| None),
        },
        ..Default::default()
    };
    let tree = usvg::Tree::from_str(&svg, &options).ok()?;
    let size = tree.size();
    let scale = (1200.0 / size.width()).min(800.0 / size.height()).min(2.0);
    if !scale.is_finite() || scale <= 0.0 {
        return None;
    }
    let width = (size.width() * scale).ceil().max(1.0) as u32;
    let height = (size.height() * scale).ceil().max(1.0) as u32;
    let mut pixmap = tiny_skia::Pixmap::new(width, height)?;
    pixmap.fill(tiny_skia::Color::WHITE);
    resvg::render(
        &tree,
        tiny_skia::Transform::from_scale(scale, scale),
        &mut pixmap.as_mut(),
    );
    pixmap.encode_png().ok()
}
async fn events(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Query(query): Query<EventQuery>,
    upgrade: WebSocketUpgrade,
) -> impl IntoResponse {
    let websocket_token = headers
        .get(header::SEC_WEBSOCKET_PROTOCOL)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| {
            value
                .split(',')
                .map(str::trim)
                .find_map(|protocol| protocol.strip_prefix("zedlink-token-").map(str::to_owned))
        });
    let device_id = if let Some(device_id) = state.authorize(&headers).await {
        Some(device_id)
    } else if let Some(token) = websocket_token.as_deref() {
        state.authorize_token(token).await
    } else {
        None
    };
    let Some(device_id) = device_id else {
        return StatusCode::UNAUTHORIZED.into_response();
    };
    if let Some(id) = &query.terminal_id {
        if !query.thread_id.is_empty()
            || query.after_sequence.is_some()
            || id.is_empty()
            || id.len() > 128
            || [query.instance_id.as_ref(), query.epoch.as_ref()]
                .iter()
                .any(|v| v.is_none_or(|s| s.is_empty() || s.len() > 128))
        {
            return StatusCode::BAD_REQUEST.into_response();
        }
        if !matches!(state.access(device_id).await, Some((false, _))) {
            return StatusCode::FORBIDDEN.into_response();
        }
    } else if query.thread_id.is_empty() || query.thread_id.len() > 128 {
        return StatusCode::BAD_REQUEST.into_response();
    }
    if state.target(query.target_id.as_deref()).is_err() {
        return StatusCode::NOT_FOUND.into_response();
    }
    if !state
        .permits_target(device_id, query.target_id.as_deref())
        .await
    {
        return StatusCode::FORBIDDEN.into_response();
    }
    let Ok(permit) = state.0.websocket_limit.clone().try_acquire_owned() else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    upgrade
        .protocols(["zedlink-v1"])
        .on_upgrade(move |socket| event_stream(socket, state, device_id, query, permit))
        .into_response()
}
async fn event_stream(
    mut socket: WebSocket,
    state: Gateway,
    device_id: Uuid,
    query: EventQuery,
    _permit: tokio::sync::OwnedSemaphorePermit,
) {
    let mut sequence = query.after_sequence.unwrap_or(0);
    // This socket is read-only. Keep all input on the idempotent RPC path.
    let terminal = query.terminal_id.is_some();
    let mut previous = None;
    let mut quiet = 0u8;
    let mut next_poll = tokio::time::Instant::now();
    'stream: loop {
        tokio::select! {
            biased;
            incoming = socket.recv() => match incoming {
                Some(Ok(Message::Ping(payload))) => {
                    if !tokio::time::timeout(Duration::from_secs(5), socket.send(Message::Pong(payload)))
                        .await
                        .is_ok_and(|result| result.is_ok())
                    {
                        break;
                    }
                    continue;
                }
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => continue,
            },
            _ = tokio::time::sleep_until(next_poll) => {}
        }
        if !state
            .permits_target(device_id, query.target_id.as_deref())
            .await
        {
            break;
        }
        let request = if let Some(id) = &query.terminal_id {
            if !matches!(state.access(device_id).await, Some((false, _))) {
                break;
            }
            json!({"version":1,"request_id":Uuid::new_v4().to_string(),
                "method":"terminal.snapshot","params":{"terminal_id":id,
                    "instance_id":query.instance_id,"epoch":query.epoch}})
        } else {
            json!({"version":1,"request_id":Uuid::new_v4().to_string(),
                "method":"thread.events","params":{"thread_id":query.thread_id,"after_sequence":sequence}})
        };
        next_poll = tokio::time::Instant::now() + EVENT_POLL;
        // The native probe can take six seconds. Keep reading the socket while it
        // is pending so a client heartbeat is answered without waiting for Zed.
        let probe = state.probe(query.target_id.as_deref(), &request);
        tokio::pin!(probe);
        let response = loop {
            tokio::select! {
                incoming = socket.recv() => match incoming {
                    Some(Ok(Message::Ping(payload))) => {
                        if !tokio::time::timeout(Duration::from_secs(5), socket.send(Message::Pong(payload)))
                            .await.is_ok_and(|result| result.is_ok()) {
                            break 'stream;
                        }
                    }
                    Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break 'stream,
                    Some(Ok(_)) => {}
                },
                result = &mut probe => break result,
            }
        };
        let response = match response {
            Ok(response) => response,
            Err(_) => json!({"version":1,"error":{"code":"INSTANCE_UNAVAILABLE"}}),
        };
        // A device may be revoked while the native poll is in flight.
        if !state
            .permits_target(device_id, query.target_id.as_deref())
            .await
        {
            break;
        }
        let stop = response.get("error").is_some();
        if terminal && !stop {
            let result = &response["result"];
            if !matches!(state.access(device_id).await, Some((false, _)))
                || result["instance_id"].as_str() != query.instance_id.as_deref()
                || result["epoch"].as_str() != query.epoch.as_deref()
                || result["terminal"]["terminal_id"].as_str() != query.terminal_id.as_deref()
            {
                break;
            }
            // A fresh request ID is assigned each time. Compare only the bounded
            // screen, and back off when the terminal stops changing.
            let unchanged = previous.as_ref() == Some(result);
            quiet = if unchanged {
                quiet.saturating_add(1)
            } else {
                0
            };
            next_poll = tokio::time::Instant::now()
                + Duration::from_millis(if quiet > 8 { 750 } else { 180 });
            if unchanged {
                continue;
            }
            previous = Some(result.clone());
        } else if let Some(next) = response["result"]["last_sequence"].as_u64() {
            sequence = next;
        }
        if tokio::time::timeout(
            Duration::from_secs(5),
            socket.send(Message::Text(response.to_string().into())),
        )
        .await
        .map_or(true, |result| result.is_err())
            || stop
        {
            break;
        }
    }
    if let Err(error) = socket.close().await {
        eprintln!("event stream close failed: {error}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queue_receipts_are_private_to_the_originating_controller() {
        let mut queue = json!({"entries":[
            {"native_request_id":"a:own", "queue_entry_id":7},
            {"native_request_id":"ab:foreign", "original_request_id":"forged"},
            {"native_request_id":null}
        ]});
        let mut viewer = queue.clone();
        scope_queue_entries(&mut viewer, "a", true);
        assert_eq!(viewer["entries"], json!([{"queue_entry_id":7},{},{}]));
        scope_queue_entries(&mut queue, "a", false);
        assert_eq!(
            queue["entries"],
            json!([{"queue_entry_id":7,"original_request_id":"own"},{},{}])
        );
        assert!(!viewer_method("thread.queue.clear"));
    }

    #[test]
    fn viewer_capabilities_match_rpc_access() {
        let mut info = json!({"capabilities":["thread.send","thread.snapshot","thread.snapshot.delta","approval.respond","thread.approvals","future.action"]});
        apply_device_access(&mut info, true);
        assert_eq!(
            info["capabilities"],
            json!([
                "thread.snapshot",
                "thread.snapshot.delta",
                "thread.approvals"
            ])
        );
        assert!(viewer_method("thread.image"));
        assert!(!viewer_method("project.image"));
        assert!(!viewer_method("future.action"));
        assert!(!viewer_method("thread.queue.remove"));
        assert!(!viewer_method("thread.queue.prioritize"));
    }

    #[test]
    fn renders_bounded_agent_diagrams_without_a_model() {
        for source in [
            "flowchart LR\n  Phone --> Gateway --> Zed",
            "pie title Work\n  \"Done\" : 75\n  \"Remaining\" : 25",
        ] {
            let png = render_mermaid_png(source).expect("Mermaid should render");
            assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
            assert!(png.len() <= MAX_DIAGRAM_PNG);
            let width = u32::from_be_bytes(png[16..20].try_into().unwrap());
            let height = u32::from_be_bytes(png[20..24].try_into().unwrap());
            assert!((1..=1200).contains(&width));
            assert!((1..=800).contains(&height));
        }
        assert!(render_mermaid_png("ordinary prose").is_none());
        assert!(render_mermaid_png(&"x".repeat(MAX_DIAGRAM_SOURCE + 1)).is_none());
    }

    #[test]
    fn creates_stable_vapid_key_pair() {
        let private_key = new_vapid_private_key();
        let first = VapidSignatureBuilder::from_base64_no_sub(&private_key).unwrap();
        let second = VapidSignatureBuilder::from_base64_no_sub(&private_key).unwrap();
        assert_eq!(first.get_public_key(), second.get_public_key());
        assert_eq!(first.get_public_key().len(), 65);
    }

    #[test]
    fn validates_web_push_subscription_shape() {
        let subscription = SubscriptionInfo::new(
            "https://fcm.googleapis.com/device".to_owned(),
            URL_SAFE_NO_PAD.encode([4_u8].into_iter().chain([7_u8; 64]).collect::<Vec<_>>()),
            URL_SAFE_NO_PAD.encode([9_u8; 16]),
        );
        assert!(valid_subscription(&subscription));

        let mut insecure = subscription.clone();
        insecure.endpoint = "http://push.example.test/device".into();
        assert!(!valid_subscription(&insecure));

        let mut private_endpoint = subscription.clone();
        private_endpoint.endpoint = "https://127.0.0.1/device".into();
        assert!(!valid_subscription(&private_endpoint));

        let mut malformed = subscription;
        malformed.keys.p256dh = URL_SAFE_NO_PAD.encode([4_u8; 32]);
        assert!(!valid_subscription(&malformed));
    }

    #[test]
    fn apns_tokens_are_bounded_and_provider_claims_are_scoped() -> Result<()> {
        assert!(valid_apns_token(&"ab".repeat(32)));
        assert!(!valid_apns_token("ab/../device"));
        assert!(!valid_apns_token(&"ab".repeat(257)));
        let provider = ApnsProvider {
            topic: "dev.zedlink.app".into(),
            team_id: "ABCDEFGHIJ".into(),
            key_id: "KLMNOPQRST".into(),
            key_pem: ES256KeyPair::generate().to_pem()?,
            cached_token: std::sync::Mutex::new(None),
            client: HttpClient::new()?,
        };
        let signed = provider.provider_token()?;
        assert_eq!(signed, provider.provider_token()?);
        let parts = signed.split('.').collect::<Vec<_>>();
        assert_eq!(parts.len(), 3);
        let header: Value = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(parts[0])?)?;
        let claims: Value = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(parts[1])?)?;
        assert_eq!(header["alg"], "ES256");
        assert_eq!(header["kid"], "KLMNOPQRST");
        assert_eq!(claims["iss"], "ABCDEFGHIJ");
        assert!(claims["iat"].is_number());
        assert!(claims.get("exp").is_none());
        Ok(())
    }

    #[test]
    fn apns_events_route_by_epoch_and_expire_without_content() {
        let notice = Notice {
            id: "c".repeat(64),
            scope: ThreadScope {
                target: "second".into(),
                instance: "instance".into(),
                epoch: "epoch".into(),
                thread: "thread".into(),
            },
            kind: NoticeKind::Approval,
            created: 100,
        };
        let (payload, expiration, collapse) =
            apns_payload(notice.kind.body(), "gateway", Some(&notice));
        assert_eq!(expiration, 400);
        assert_eq!(collapse, Some(notice.id.as_str()));
        assert_eq!(payload["epoch"], "epoch");
        assert_eq!(payload["target"], "second");
        assert_eq!(payload["created"], "100");
        assert_eq!(payload["event"], notice.id);
        assert_eq!(payload["aps"]["category"], "ZEDLINK_REVIEW");
        assert!(payload.get("approval").is_none() && payload.get("arguments").is_none());
        assert_eq!(apns_payload("test", "gateway", None).0["type"], "push_test");
    }

    #[test]
    fn loads_state_from_before_notifications() {
        let gateway_id = Uuid::new_v4();
        let state: Persisted = serde_json::from_value(json!({
            "gateway_id": gateway_id,
            "devices": [],
        }))
        .unwrap();
        assert_eq!(state.gateway_id, gateway_id);
        assert!(state.vapid_private_key.is_empty());
        assert!(state.push_subscriptions.is_empty());
        assert!(state.apns_devices.is_empty());
    }
}
