//! A test tap returns a random value sent only in the alert. Reading test status
//! (even through the private admin socket) never supplies a valid receipt.
use super::*;

const RECEIPT_TTL: Duration = Duration::from_secs(300);

pub(super) struct Test {
    id: Uuid,
    receipt: Uuid,
    started: Instant,
    pub result: &'static str,
    pub opened: bool,
}

impl Test {
    fn new() -> Self {
        Self {
            id: Uuid::new_v4(),
            receipt: Uuid::new_v4(),
            started: Instant::now(),
            result: "scheduled",
            opened: false,
        }
    }

    fn payload(&self, gateway_id: Uuid) -> Value {
        let (mut payload, _, _) = apns_payload(
            "Tap to confirm this background test with ZedLink.",
            &gateway_id.to_string(),
            None,
        );
        payload["test_receipt"] = json!(self.receipt);
        payload["aps"].as_object_mut().unwrap().remove("category");
        payload
    }

    fn acknowledge(&mut self, receipt: Uuid) -> bool {
        if self.receipt != receipt || self.started.elapsed() > RECEIPT_TTL {
            return false;
        }
        self.opened = true;
        true
    }
}

pub(super) async fn status(state: &Gateway) -> Value {
    let persisted = state.0.persisted.lock().await;
    let tests = state.0.apns_tests.lock().await;
    let devices = persisted
        .apns_devices
        .iter()
        .filter_map(|registration| {
            let device = persisted
                .devices
                .iter()
                .find(|d| d.id == registration.device_id && d.policy.active())?;
            let test = tests.get(&device.id);
            Some(json!({
                "id":device.id, "name":device.name, "environment":registration.environment,
                "test_id":test.map(|t|t.id), "result":test.map(|t|t.result),
                "opened":test.is_some_and(|t|t.opened)
            }))
        })
        .collect::<Vec<_>>();
    json!({"topic":state.0.apns.as_ref().map(|p| &p.topic), "devices":devices})
}

pub(super) async fn schedule(
    state: &Gateway,
    device: Uuid,
    environment: Option<&str>,
) -> Result<Uuid, &'static str> {
    if state.0.apns.is_none() {
        return Err("APNS_NOT_CONFIGURED");
    }
    let persisted = state.0.persisted.lock().await;
    if !persisted
        .devices
        .iter()
        .any(|d| d.id == device && d.policy.active())
    {
        return Err("UNAUTHENTICATED");
    }
    let registration = persisted
        .apns_devices
        .iter()
        .find(|r| r.device_id == device)
        .ok_or("NOTIFICATIONS_DISABLED")?
        .clone();
    if environment.is_some_and(|env| env != registration.environment) {
        return Err("ENVIRONMENT_MISMATCH");
    }
    let mut tests = state.0.apns_tests.lock().await;
    if tests.get(&device).is_some_and(|t| t.result == "scheduled") {
        return Err("TEST_PENDING");
    }
    let test = Test::new();
    let id = test.id;
    tests.insert(device, test);
    let state = state.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(10)).await;
        let payload = {
            let persisted = state.0.persisted.lock().await;
            let mut tests = state.0.apns_tests.lock().await;
            let Some(test) = tests.get(&device).filter(|t| t.id == id) else {
                return;
            };
            if !persisted.apns_devices.contains(&registration)
                || !persisted
                    .devices
                    .iter()
                    .any(|d| d.id == device && d.policy.active())
            {
                tests.remove(&device);
                return;
            }
            test.payload(persisted.gateway_id)
        };
        let Some(provider) = &state.0.apns else {
            return;
        };
        let outcome = provider
            .deliver(&registration, payload, 0, None, false)
            .await;
        let mut tests = state.0.apns_tests.lock().await;
        if let Some(test) = tests.get_mut(&device).filter(|t| t.id == id) {
            test.result = match outcome {
                PushOutcome::Sent => "accepted",
                PushOutcome::Stale => "expired",
                _ => "failed",
            };
        }
    });
    Ok(id)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Receipt {
    receipt: Uuid,
}

pub(super) async fn opened(
    State(state): State<Gateway>,
    headers: HeaderMap,
    Json(body): Json<Receipt>,
) -> impl IntoResponse {
    let Some(device) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let mut tests = state.0.apns_tests.lock().await;
    if tests
        .get_mut(&device)
        .is_some_and(|test| test.acknowledge(body.receipt))
    {
        (StatusCode::OK, Json(json!({"opened":true})))
    } else {
        (StatusCode::CONFLICT, Json(json!({"error":"STALE_TEST"})))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apns_tap_requires_current_payload_and_preserves_provider_outcome() {
        let mut test = Test::new();
        let payload = test.payload(Uuid::new_v4());
        assert_eq!(payload["type"], "push_test");
        assert!(payload["aps"].get("category").is_none());
        let receipt: Uuid = serde_json::from_value(payload["test_receipt"].clone()).unwrap();
        assert!(!test.acknowledge(test.id));
        assert!(!Test::new().acknowledge(receipt));
        assert!(!test.opened);
        assert!(test.acknowledge(receipt));
        assert_eq!(test.result, "scheduled");
        test.result = "accepted";
        assert!(test.acknowledge(receipt));
        assert_eq!(test.result, "accepted");
        test.started -= RECEIPT_TTL + Duration::from_secs(1);
        assert!(!test.acknowledge(receipt));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn apns_simulated_tap_is_scoped_to_the_registered_pairing() -> Result<()> {
        let root = std::env::temp_dir().join(Uuid::new_v4().to_string());
        DirBuilder::new().mode(0o700).create(&root)?;
        let state = Gateway::load(
            root.clone(),
            vec![ProbeTarget {
                id: "default".into(),
                label: "fixture".into(),
                probe: root.join("probe.sock"),
            }],
            vec![],
        )?;
        fs::remove_dir_all(root)?;
        let device = Uuid::new_v4();
        let mut persisted = state.0.persisted.lock().await;
        for (id, byte) in [(device, 1), (Uuid::new_v4(), 2)] {
            persisted.devices.push(serde_json::from_value(json!({
                "id":id, "name":"fixture", "digest":hex::encode(digest(&[byte;32]))
            }))?);
        }
        persisted.apns_devices.push(ApnsDevice {
            device_id: device,
            token: "ab".repeat(32),
            environment: "sandbox".into(),
        });
        let mut test = Test::new();
        let payload = test.payload(persisted.gateway_id);
        drop(persisted);
        let receipt = serde_json::from_value(payload["test_receipt"].clone())?;
        test.result = "accepted";
        state.0.apns_tests.lock().await.insert(device, test);
        let snapshot = status(&state).await;
        assert!(
            !snapshot
                .to_string()
                .contains(payload["test_receipt"].as_str().unwrap())
        );
        assert_eq!(snapshot["devices"][0]["opened"], false);
        for (byte, expected) in [
            (2, StatusCode::CONFLICT),
            (1, StatusCode::OK),
            (1, StatusCode::OK),
        ] {
            let mut headers = HeaderMap::new();
            headers.insert(
                "authorization",
                format!("Bearer {}", hex::encode([byte; 32])).parse()?,
            );
            let response = opened(State(state.clone()), headers, Json(Receipt { receipt })).await;
            assert_eq!(response.into_response().status(), expected);
            assert_eq!(status(&state).await["devices"][0]["opened"], byte == 1);
        }
        Ok(())
    }
}
