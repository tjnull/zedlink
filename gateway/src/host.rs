//! Per-gateway opt-in. Only the workstation owner can set the hardware address.
//! A client supplies an opaque registration ID. It cannot choose an IP, port or packet.
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    fs,
    net::{Ipv4Addr, UdpSocket},
    path::Path,
    time::{Duration, Instant},
};
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Policy {
    metrics: bool,
    #[serde(default)]
    benchmark_metrics: bool,
    wake: Option<Destination>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Destination {
    id: Uuid,
    name: String,
    mac: [u8; 6],
}

pub(super) fn policy(directory: &Path) -> Option<Policy> {
    let path = directory.join("host.json");
    let info = path.symlink_metadata().ok()?;
    if !info.is_file() || !super::private(&path) || info.len() > 2048 {
        return None;
    }
    serde_json::from_slice(&fs::read(path).ok()?).ok()
}

// Optional counters exported by an existing local provider integration. No
// credential or upstream HTTP access. Reject unknown fields and stale windows.
#[derive(Deserialize, serde::Serialize)]
#[serde(deny_unknown_fields)]
struct ProviderLimit {
    provider: String,
    unit: String,
    limit: u64,
    remaining: u64,
    observed: u64,
    reset: u64,
}

impl ProviderLimit {
    fn current(&self, now: u64) -> bool {
        (1..=80).contains(&self.provider.len())
            && self
                .provider
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"-._".contains(&c))
            && matches!(self.unit.as_str(), "tokens" | "requests")
            && (1..=1_000_000_000_000).contains(&self.limit)
            && self.remaining <= self.limit
            && self.observed <= now
            && now - self.observed <= 300
            && self.reset > now
            && self.reset - now <= 366 * 86400
    }
}

fn provider_limits(directory: &Path) -> Option<Value> {
    let path = directory.join("provider-limits.json");
    let info = path.symlink_metadata().ok()?;
    if !info.is_file() || !super::private(&path) || info.len() > 8192 {
        return None;
    }
    let rows: Vec<ProviderLimit> = serde_json::from_slice(&fs::read(path).ok()?).ok()?;
    let now = super::unix_seconds();
    let active: Vec<_> = rows
        .into_iter()
        .filter(|row| row.current(now))
        .take(16)
        .collect();
    (!active.is_empty()).then(|| json!(active))
}

// Counters describe the gateway host. Never enumerate process names or read
// command lines, user information, network addresses or GPU identifiers.
pub(super) fn metrics(directory: &Path) -> Option<Value> {
    use std::sync::{LazyLock, Mutex};
    use sysinfo::System;
    struct Sampler {
        host: System,
        last: Option<(Instant, Value)>,
    }
    static SAMPLER: LazyLock<Mutex<Sampler>> = LazyLock::new(|| {
        Mutex::new(Sampler {
            host: System::new(),
            last: None,
        })
    });
    if !policy(directory)?.benchmark_metrics {
        return None;
    }
    let mut sampler = SAMPLER.lock().ok()?;
    if let Some((when, result)) = &sampler.last
        && when.elapsed() < Duration::from_secs(1)
    {
        return Some(result.clone());
    }
    // A long gap would attribute unrelated idle time to the next benchmark.
    let warmed = sampler
        .last
        .as_ref()
        .is_some_and(|(when, _)| when.elapsed() < Duration::from_secs(10));
    let host = &mut sampler.host;
    host.refresh_cpu_usage();
    host.refresh_memory();
    let total = host.total_memory();
    if total == 0 {
        return None;
    }
    let mut data = json!({
        "timestamp":super::unix_seconds(),
        "logical_cpus":host.cpus().len(),
        "memory_total_mib":total / 1048576,
        "memory_used_mib":total.saturating_sub(host.available_memory()) / 1048576,
        "swap_total_mib":host.total_swap() / 1048576,
        "swap_used_mib":host.used_swap() / 1048576
    });
    if warmed && !host.cpus().is_empty() && host.global_cpu_usage().is_finite() {
        data["cpu_percent"] = json!(host.global_cpu_usage().clamp(0.0, 100.0));
    }
    #[cfg(target_os = "linux")]
    {
        data["gpus"] = Value::Array(
            (0..8)
                .filter_map(|index| {
                    gpu_sample(
                        &Path::new("/sys/class/drm").join(format!("card{index}/device")),
                        index,
                    )
                })
                .collect(),
        );
    }
    if let Some(limits) = provider_limits(directory) {
        data["provider_limits"] = limits;
    }
    sampler.last = Some((Instant::now(), data.clone()));
    Some(data)
}

#[cfg(any(target_os = "linux", test))]
fn gpu_sample(device: &Path, index: usize) -> Option<Value> {
    let read = |name: &str| {
        fs::read_to_string(device.join(name))
            .ok()?
            .trim()
            .parse::<u64>()
            .ok()
    };
    let mut result = json!({});
    if let Some(busy) = read("gpu_busy_percent").filter(|n| *n <= 100) {
        result["busy_percent"] = json!(busy);
    }
    if let (Some(total), Some(used)) = (read("mem_info_vram_total"), read("mem_info_vram_used"))
        && total >= 1048576
        && used <= total
    {
        result["vram_total_mib"] = json!(total / 1048576);
        result["vram_used_mib"] = json!(used / 1048576);
    }
    if result.as_object()?.is_empty() {
        return None;
    }
    result["index"] = json!(index);
    Some(result)
}

fn memory_percent(info: &str) -> Option<u64> {
    let field = |key| {
        info.lines().find_map(|line| {
            line.strip_prefix(key)?
                .split_whitespace()
                .next()?
                .parse::<u64>()
                .ok()
        })
    };
    let total = field("MemTotal:")?;
    let available = field("MemAvailable:")?;
    total
        .checked_sub(available)?
        .checked_mul(100)?
        .checked_div(total)
}

impl Policy {
    pub(super) fn summary(&self, viewer: bool) -> Value {
        let mut summary = json!({});
        if self.metrics && cfg!(target_os = "linux") {
            if let Ok(info) = fs::read_to_string("/proc/meminfo")
                && let Some(used) = memory_percent(&info)
            {
                summary["memory_percent"] = json!(used);
            }
            if let Ok(info) = fs::read_to_string("/proc/loadavg")
                && let Some(load) = info
                    .split_whitespace()
                    .next()
                    .and_then(|v| v.parse::<f64>().ok())
            {
                summary["load_1m"] = json!(load);
            }
        }
        if let Some(target) = &self.wake
            && !viewer
        {
            summary["wake"] = json!({"id": target.id, "name":target.name});
        }
        summary
    }

    fn packet(&self, id: &str) -> Option<[u8; 102]> {
        let target = self.wake.as_ref()?;
        if target.id.to_string() != id || target.mac[0] & 1 != 0 || target.mac == [0; 6] {
            return None;
        }
        let mut packet = [255; 102];
        for slot in packet[6..].chunks_exact_mut(6) {
            slot.copy_from_slice(&target.mac);
        }
        Some(packet)
    }
}

pub(super) fn send(
    directory: &Path,
    params: &Value,
    last: &mut Option<Instant>,
) -> Result<(), &'static str> {
    let packet = policy(directory)
        .and_then(|policy| policy.packet(params["id"].as_str()?))
        .filter(|_| params.as_object().is_some_and(|obj| obj.len() == 1))
        .ok_or("WAKE_UNAVAILABLE")?;
    if last.is_some_and(|when| when.elapsed() < Duration::from_secs(60)) {
        return Err("WAKE_COOLDOWN");
    }
    *last = Some(Instant::now());
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).map_err(|_| "WAKE_FAILED")?;
    socket.set_broadcast(true).map_err(|_| "WAKE_FAILED")?;
    socket.set_nonblocking(true).map_err(|_| "WAKE_FAILED")?;
    socket
        .send_to(&packet, (Ipv4Addr::BROADCAST, 9))
        .map_err(|_| "WAKE_FAILED")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn provider_counters_are_recent_and_bounded() {
        let mut entry = ProviderLimit {
            provider: "demo".into(),
            unit: "tokens".into(),
            limit: 100,
            remaining: 40,
            observed: 500,
            reset: 1000,
        };
        assert!(entry.current(550));
        assert!(!entry.current(499));
        assert!(!entry.current(801));
        assert!(!entry.current(1000));
        entry.remaining = 101;
        assert!(!entry.current(550));
        entry.remaining = 40;
        entry.provider = "invalid/path".into();
        assert!(!entry.current(550));
    }

    #[test]
    fn gpu_requires_reported_counters() {
        let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
        fs::create_dir(&dir).unwrap();
        assert!(gpu_sample(&dir, 0).is_none());
        fs::write(dir.join("gpu_busy_percent"), "101").unwrap();
        fs::write(dir.join("mem_info_vram_total"), "1048576").unwrap();
        fs::write(dir.join("mem_info_vram_used"), "2097152").unwrap();
        assert!(gpu_sample(&dir, 0).is_none());
        fs::write(dir.join("gpu_busy_percent"), "36\n").unwrap();
        fs::write(dir.join("mem_info_vram_total"), "4194304").unwrap();
        assert_eq!(
            gpu_sample(&dir, 2),
            Some(json!({"busy_percent":36,"index":2,"vram_total_mib":4,"vram_used_mib":2}))
        );
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn only_registered_address_and_no_secret_in_summary() {
        let id = Uuid::new_v4();
        let mac = [2, 3, 4, 5, 6, 7];
        let policy = Policy {
            metrics: false,
            benchmark_metrics: false,
            wake: Some(Destination {
                id,
                name: "Office".into(),
                mac,
            }),
        };
        assert!(policy.packet("stale").is_none());
        assert_eq!(policy.summary(true), json!({}));
        assert_eq!(
            policy.summary(false),
            json!({"wake":{"id":id,"name":"Office"}})
        );
        let packet = policy.packet(&id.to_string()).unwrap();
        assert_eq!(&packet[..6], &[255; 6]);
        assert_eq!(&packet[6..], mac.repeat(16));
        assert!(!super::super::viewer_method("machine.wake"));
    }
    #[test]
    fn bounded_memory_reporting() {
        assert_eq!(
            memory_percent("MemTotal: 1000 kB\nMemAvailable: 354 kB"),
            Some(64)
        );
        assert_eq!(memory_percent("MemTotal: 1\nMemAvailable: 2"), None);
        assert_eq!(memory_percent("MemTotal: 0\nMemAvailable: 0"), None);
    }
}
