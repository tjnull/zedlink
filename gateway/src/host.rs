//! Per-gateway opt-in. Only the workstation owner can set the hardware address.
//! A client supplies an opaque registration ID. It cannot choose an IP, port or packet.
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    fs,
    net::{Ipv4Addr, UdpSocket},
    os::unix::fs::PermissionsExt,
    path::Path,
    time::{Duration, Instant},
};
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Policy {
    metrics: bool,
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
    if !info.is_file() || info.permissions().mode() & 0o077 != 0 || info.len() > 2048 {
        return None;
    }
    serde_json::from_slice(&fs::read(path).ok()?).ok()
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
    fn only_registered_address_and_no_secret_in_summary() {
        let id = Uuid::new_v4();
        let mac = [2, 3, 4, 5, 6, 7];
        let policy = Policy {
            metrics: false,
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
