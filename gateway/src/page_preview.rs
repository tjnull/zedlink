//! Only talk to a workstation publisher for an explicitly shared URL. Interactive
//! publishers accept scoped, single-use control IDs, never arbitrary fetches.
use super::*;

const MAX_JPEG: u64 = 700 * 1024;

fn socket_name(target: &str, raw: &str) -> Option<String> {
    if raw.len() > 2048 || !raw.is_ascii() || raw.bytes().any(|b| b <= 32 || b == b'\\') {
        return None;
    }
    let page = url::Url::parse(raw).ok()?;
    // Check the literal authority as well as the parsed URL. The URL parser
    // normalizes alternate IPv4 spellings and dot segments.
    let authority = raw.split_once("://")?.1.split(['/', '?', '#']).next()?;
    let host = page.host_str()?;
    let suffix = authority.strip_prefix(host)?;
    if !matches!(page.scheme(), "http" | "https")
        || !matches!(host, "localhost" | "127.0.0.1" | "[::1]")
        || !(suffix.is_empty()
            || suffix.strip_prefix(':').is_some_and(|port| {
                port.parse::<u16>().is_ok_and(|n| n > 0) && port.bytes().all(|b| b.is_ascii_digit())
            }))
        || raw.split(['?', '#']).next()?.split('/').any(|segment| {
            matches!(
                segment.to_ascii_lowercase().replace("%2e", ".").as_str(),
                "." | ".."
            )
        })
    {
        return None;
    }
    let key = Sha256::digest(format!("{target}\n{page}").as_bytes());
    Some(format!("page-{}.sock", hex::encode(&key[..12])))
}

async fn exposed(gateway: &Gateway, target: &str, params: &Value) -> bool {
    let read = |method: &str| {
        json!({
            "version":1, "request_id":Uuid::new_v4().to_string(), "method":method, "params":{}
        })
    };
    let info = read("instance.info");
    let list = read("thread.list");
    let (Ok(info), Ok(list)) = tokio::join!(
        gateway.probe(Some(target), &info),
        gateway.probe(Some(target), &list)
    ) else {
        return false;
    };
    let info = &info["result"];
    let list = &list["result"];
    ["instance_id", "epoch"].iter().all(|&field| {
        params[field].is_string() && params[field] == list[field] && params[field] == info[field]
    }) && info["capabilities"]
        .as_array()
        .is_some_and(|caps| caps.iter().any(|c| c == "project.image"))
        && params["thread_id"].is_string()
        && list["threads"].as_array().is_some_and(|rows| {
            rows.iter()
                .any(|row| row["thread_id"] == params["thread_id"])
        })
}

async fn frame(path: &Path) -> Result<Vec<u8>> {
    if fs::symlink_metadata(path)?.file_type().is_symlink() {
        bail!("invalid preview socket");
    }
    validate_probe_socket(path)?;
    let mut data = Vec::new();
    connect_local(path)
        .await?
        .take(MAX_JPEG + 1)
        .read_to_end(&mut data)
        .await?;
    if data.len() as u64 > MAX_JPEG
        || !data.starts_with(&[255, 216, 255])
        || !data.ends_with(&[255, 217])
    {
        bail!("invalid preview");
    }
    Ok(data)
}

fn simulator_name(target: &str, platform: &str) -> Option<String> {
    if !matches!(platform, "ios" | "android") {
        return None;
    }
    let key = Sha256::digest(format!("{target}\n{platform}").as_bytes());
    Some(format!("sim-{}.sock", hex::encode(&key[..12])))
}

fn available(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|m| !m.file_type().is_symlink())
        && validate_probe_socket(path).is_ok()
}

// Only enumerate publisher registrations inside the private gateway directory.
// Never probe ports or return the local socket paths.
fn catalog(directory: &Path, target: &str) -> Value {
    let mut pages = std::collections::BTreeMap::new();
    if let Ok(entries) = fs::read_dir(directory) {
        for entry in entries.flatten().take(1024) {
            let path = entry.path();
            if path.extension().is_none_or(|ext| ext != "listing")
                || !fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() <= 2048)
            {
                continue;
            }
            let Ok(url) = fs::read_to_string(&path) else {
                continue;
            };
            if url.contains(['?', '#']) {
                continue;
            }
            let Some(name) = socket_name(target, &url) else {
                continue;
            };
            let socket = path.with_extension("sock");
            let live = name.replacen("page-", "live-", 1);
            let interactive = socket == directory.join(live);
            if (!interactive && socket != directory.join(name)) || !available(&socket) {
                continue;
            }
            pages
                .entry(url)
                .and_modify(|value| *value |= interactive)
                .or_insert(interactive);
            if pages.len() >= 32 {
                break;
            }
        }
    }
    let devices: Vec<_> = ["ios", "android"]
        .into_iter()
        .filter(|os| {
            simulator_name(target, os).is_some_and(|name| available(&directory.join(name)))
        })
        .collect();
    let pages: Vec<_> = pages
        .into_iter()
        .map(|(url, interactive)| json!({"url":url,"interactive":interactive}))
        .collect();
    json!({"pages":pages,"simulators":devices})
}

fn control_request(params: &Value, device: Uuid, simulator: bool) -> Option<Value> {
    let identity = json!([
        device,
        params["instance_id"],
        params["epoch"],
        params["thread_id"]
    ]);
    let mut request = json!({"scope":hex::encode(Sha256::digest(identity.to_string().as_bytes()))});
    if let Some(action) = params.get("action") {
        let frame = params["frame"].as_str()?;
        if frame.len() != 32 || !frame.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        request["frame"] = json!(frame);
        request["action"] = action.clone();
        if simulator {
            let coordinates = match action.as_str()? {
                "tap" => &["x", "y"][..],
                "swipe" => &["x", "y", "end_x", "end_y"][..],
                _ => return None,
            };
            for &field in coordinates {
                request[field] = json!(params[field].as_f64().filter(|n| (0.0..=1.0).contains(n))?);
            }
            return Some(request);
        }
        match action.as_str()? {
            "back" | "forward" | "home" => (),
            "scroll" if matches!(params["direction"].as_i64(), Some(-1 | 1)) => {
                request["direction"] = params["direction"].clone()
            }
            "text" | "click" | "select" => {
                request["index"] = json!(params["index"].as_u64().filter(|n| *n < 64)?);
                if action == "text" {
                    let text = params["value"].as_str()?;
                    if text.len() > 1024
                        || text
                            .chars()
                            .any(|c| c.is_control() || ('\u{e000}'..='\u{f8ff}').contains(&c))
                    {
                        return None;
                    }
                    request["value"] = json!(text);
                } else if action == "select" {
                    request["option"] = json!(params["option"].as_u64().filter(|n| *n < 64)?);
                }
            }
            _ => return None,
        }
    }
    Some(request)
}

async fn interact(path: &Path, command: Value) -> Result<Value> {
    if fs::symlink_metadata(path)?.file_type().is_symlink() {
        bail!("invalid socket");
    }
    validate_probe_socket(path)?;
    let mut socket = connect_local(path).await?;
    socket.write_all(format!("{command}\n").as_bytes()).await?;
    let mut response = Vec::new();
    socket.take(1_500_001).read_to_end(&mut response).await?;
    if response.len() > 1_500_000 {
        bail!("oversized preview");
    }
    Ok(serde_json::from_slice(&response)?)
}

pub(super) async fn render(
    state: &Gateway,
    method: &str,
    target: Option<&str>,
    params: &Value,
    device: Uuid,
    request_id: &str,
) -> (StatusCode, Json<Value>) {
    let error = |code: &str| {
        (
            StatusCode::OK,
            Json(json!({
                "version":1, "request_id":request_id, "error":{"code":code}
            })),
        )
    };
    let Some(target) = target.filter(|id| state.target(Some(id)).is_ok()) else {
        return error("UNKNOWN_TARGET");
    };
    let Ok(_permit) = state.0.preview_limit.try_acquire() else {
        return error("RENDER_BUSY");
    };
    if !exposed(state, target, params).await {
        return error("PREVIEW_ACCESS_DENIED");
    }
    let simulator = method == "simulator.preview";
    let result = if method == "page.list" {
        catalog(&state.0.directory, target)
    } else {
        let name = if simulator {
            params["platform"]
                .as_str()
                .and_then(|os| simulator_name(target, os))
        } else {
            params["url"]
                .as_str()
                .and_then(|url| socket_name(target, url))
        };
        let Some(name) = name else {
            return error("INVALID_PREVIEW_URL");
        };
        let interactive = state.0.directory.join(name.replacen("page-", "live-", 1));
        if simulator || (params["interactive"] == true && interactive.exists()) {
            let Some(command) = control_request(params, device, simulator) else {
                return error("INVALID_REQUEST");
            };
            if !state
                .0
                .persisted
                .lock()
                .await
                .devices
                .iter()
                .any(|d| d.id == device && !d.read_only)
            {
                return error("PREVIEW_ACCESS_DENIED");
            }
            let Ok(Ok(reply)) =
                tokio::time::timeout(Duration::from_secs(9), interact(&interactive, command)).await
            else {
                return error("PREVIEW_UNCONFIRMED");
            };
            if let Some(code) = reply["error"].as_str() {
                return error(match code {
                    "STALE_PREVIEW"
                    | "PREVIEW_ACCESS_DENIED"
                    | "PREVIEW_IN_USE"
                    | "INVALID_REQUEST" => code,
                    _ => "PREVIEW_UNCONFIRMED",
                });
            }
            if reply["interactive"] != true
                || reply["mime_type"] != "image/jpeg"
                || !reply["data"].is_string()
                || !reply["frame"].is_string()
                || !reply["controls"].as_array().is_some_and(|c| c.len() <= 64)
            {
                return error("PREVIEW_UNCONFIRMED");
            }
            reply
        } else {
            if params.get("action").is_some() {
                return error("PAGE_NOT_SHARED");
            }
            let path = state.0.directory.join(name);
            let Ok(Ok(bytes)) = tokio::time::timeout(Duration::from_secs(4), frame(&path)).await
            else {
                return error("PAGE_NOT_SHARED");
            };
            json!({"mime_type":"image/jpeg","data":STANDARD.encode(bytes)})
        }
    };
    if !exposed(state, target, params).await
        || !state
            .0
            .persisted
            .lock()
            .await
            .devices
            .iter()
            .any(|d| d.id == device && !d.read_only)
    {
        return error("PREVIEW_ACCESS_DENIED");
    }
    (
        StatusCode::OK,
        Json(json!({
            "version":1, "request_id":request_id,
            "result":result
        })),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_frame_control_is_bounded_and_scoped() {
        let device = Uuid::new_v4();
        let mut p =
            json!({"frame":"a".repeat(32),"action":"text","index":0,"value":"test","url":"unused"});
        let command = control_request(&p, device, false).unwrap();
        assert!(command.get("url").is_none());
        assert_ne!(
            command["scope"],
            control_request(&p, Uuid::new_v4(), false).unwrap()["scope"]
        );
        p["value"] = json!(char::from_u32(0xe004).unwrap().to_string());
        assert!(control_request(&p, device, false).is_none());
        p["action"] = json!("navigate");
        assert!(control_request(&p, device, false).is_none());
        p["action"] = json!("forward");
        let command = control_request(&p, device, false).unwrap();
        assert_eq!(command["action"], "forward");
        assert!(command.get("url").is_none());
        p["action"] = json!("click");
        p["index"] = json!(64);
        assert!(control_request(&p, device, false).is_none());
    }

    #[test]
    fn simulator_controls_require_bounded_points_and_frame() {
        let device = Uuid::new_v4();
        let mut p = json!({"action":"tap","x":0.0,"y":1.0,"frame":"a".repeat(32)});
        assert!(control_request(&p, device, true).is_some());
        assert!(control_request(&p, device, false).is_none());
        p["action"] = json!("swipe");
        assert!(control_request(&p, device, true).is_none());
        p["end_x"] = json!(0.5);
        p["end_y"] = json!(1.001);
        assert!(control_request(&p, device, true).is_none());
        p["end_y"] = json!(0.5);
        assert!(control_request(&p, device, true).is_some());
        assert_ne!(simulator_name("a", "ios"), simulator_name("b", "ios"));
        assert!(simulator_name("a", "other").is_none());
        assert!(!viewer_method("page.list") && !viewer_method("simulator.preview"));
    }

    #[test]
    fn exact_local_pages_are_scoped_to_the_project() {
        let name = socket_name("default", "http://localhost:3000").unwrap();
        assert_eq!(
            name,
            socket_name("default", "http://localhost:3000/").unwrap()
        );
        assert_ne!(
            Some(name.clone()),
            socket_name("one", "http://localhost:3000/")
        );
        assert_ne!(
            Some(name),
            socket_name("default", "http://localhost:3000/about")
        );
        assert_eq!(
            socket_name("one", "http://localhost:80?tab=1"),
            socket_name("one", "http://localhost/?tab=1")
        );
        assert!(socket_name("one", "http://[::1]:8080/dashboard").is_some());
        assert!(socket_name("one", "https://127.0.0.1:5543/").is_some());
        for raw in [
            "file:///etc/",
            "http://localhost.example/",
            "http://user@localhost/",
            "http://localhost@other/",
            "http://127.1/",
            "http://localhost/a/../b",
            "http://localhost:0/",
            "https://example.com/",
        ] {
            assert!(socket_name("one", raw).is_none());
        }
        assert!(!viewer_method("page.preview"));
        let mut info = json!({"capabilities":["project.image"]});
        apply_device_access(&mut info, false);
        assert_eq!(info["capabilities"][1], "page.preview");
        apply_device_access(&mut info, true);
        assert_eq!(info["capabilities"], json!([]));
    }
}
