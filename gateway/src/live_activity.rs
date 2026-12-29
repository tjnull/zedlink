//! Up to four in-memory ActivityKit subscriptions per paired APNs device. Never send
//! identifiers, titles, prompts, tool arguments or model output to the widget.
use super::*;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Follow {
    scope: ThreadScope,
    turn: u64,
    token: String,
    #[serde(default)]
    subscription: Option<String>,
}

pub(super) type Subscriptions = HashMap<(Uuid, Option<Uuid>), tokio::task::JoinHandle<()>>;

fn remove(tasks: &mut Subscriptions, device: Uuid, subscription: Option<Uuid>) {
    tasks.retain(|(owner, id), task| {
        if *owner == device && (subscription.is_none() || *id == subscription) {
            task.abort();
            return false;
        }
        !task.is_finished()
    });
}

pub(super) async fn cancel(state: &Gateway, device: Uuid, subscription: Option<Uuid>) {
    remove(&mut *state.0.activities.lock().await, device, subscription);
}

fn available(tasks: &mut Subscriptions, key: (Uuid, Option<Uuid>)) -> bool {
    tasks.retain(|_, task| !task.is_finished());
    tasks.contains_key(&key) || tasks.keys().filter(|(owner, _)| *owner == key.0).count() < 4
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Stop {
    subscription: String,
}

fn phase(list: &Value, scope: &ThreadScope, turn: u64) -> &'static str {
    if list["instance_id"] != scope.instance || list["epoch"] != scope.epoch {
        return "unavailable";
    }
    let Some(thread) = list["threads"]
        .as_array()
        .and_then(|rows| rows.iter().find(|t| t["thread_id"] == scope.thread))
    else {
        return "unavailable";
    };
    if thread["current_turn_id"]
        .as_u64()
        .is_some_and(|id| id != turn)
    {
        return "stopped";
    }
    if thread["status"] == "Idle" {
        return if thread["had_error"] == true {
            "failed"
        } else {
            "finished"
        };
    }
    if thread["current_turn_id"] != turn {
        return "unavailable";
    }
    if thread["approval_count"].as_u64().unwrap_or_default() > 0 {
        return "approval";
    }
    if thread["input_count"].as_u64().unwrap_or_default() > 0 {
        return "input";
    }
    match thread["activity"]["phase"].as_str() {
        Some("preparing_tool" | "running_tool" | "paused_tool") => "tool",
        Some("compacting") => "compacting",
        _ => "working",
    }
}

fn ended(phase: &str) -> bool {
    matches!(phase, "unavailable" | "finished" | "failed" | "stopped")
}

fn payload(phase: &str, now: u64) -> Value {
    let mut aps = json!({"timestamp":now, "event":if ended(phase) {"end"} else {"update"},
        "content-state":{"phase":phase}});
    if ended(phase) {
        aps["dismissal-date"] = json!(now + 120);
    } else {
        aps["stale-date"] = json!(now + 180);
    }
    json!({"aps":aps})
}

pub(super) async fn stop(
    State(state): State<Gateway>,
    headers: HeaderMap,
    body: Bytes,
) -> impl IntoResponse {
    let Some(device) = state.authorize(&headers).await else {
        return (
            StatusCode::UNAUTHORIZED,
            Json(json!({"error":"UNAUTHENTICATED"})),
        );
    };
    let subscription = if body.is_empty() {
        None // Legacy clients stop the whole device.
    } else {
        let Some(id) = serde_json::from_slice::<Stop>(&body)
            .ok()
            .and_then(|request| Uuid::parse_str(&request.subscription).ok())
        else {
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error":"INVALID_REQUEST"})),
            );
        };
        Some(id)
    };
    cancel(&state, device, subscription).await;
    (StatusCode::OK, Json(json!({"enabled":false})))
}

pub(super) async fn follow(
    State(state): State<Gateway>,
    headers: HeaderMap,
    body: Bytes,
) -> impl IntoResponse {
    let fail = |status, code: &str| (status, Json(json!({"error":code})));
    let Some(device) = state.authorize(&headers).await else {
        return fail(StatusCode::UNAUTHORIZED, "UNAUTHENTICATED");
    };
    if state.0.apns.is_none() {
        return fail(StatusCode::SERVICE_UNAVAILABLE, "APNS_NOT_CONFIGURED");
    }
    let Ok(request) = serde_json::from_slice::<Follow>(&body) else {
        return fail(StatusCode::BAD_REQUEST, "INVALID_REQUEST");
    };
    if !valid_apns_token(&request.token) || state.target(Some(&request.scope.target)).is_err() {
        return fail(StatusCode::BAD_REQUEST, "INVALID_REQUEST");
    }
    if !state
        .permits_target(device, Some(&request.scope.target))
        .await
    {
        return fail(StatusCode::FORBIDDEN, "DEVICE_TARGET_DENIED");
    }
    let registration = state
        .0
        .persisted
        .lock()
        .await
        .apns_devices
        .iter()
        .find(|r| r.device_id == device)
        .cloned();
    let Some(registration) = registration else {
        return fail(StatusCode::CONFLICT, "NOTIFICATIONS_DISABLED");
    };
    let Some(list) = state
        .notice_probe(&request.scope.target, "thread.list", json!({}))
        .await
    else {
        return fail(StatusCode::CONFLICT, "UNAVAILABLE");
    };
    if ended(phase(&list, &request.scope, request.turn)) {
        return fail(StatusCode::CONFLICT, "TURN_UNAVAILABLE");
    }
    let Ok(id) = request
        .subscription
        .as_deref()
        .map(Uuid::parse_str)
        .transpose()
    else {
        return fail(StatusCode::BAD_REQUEST, "INVALID_REQUEST");
    };
    let mut tasks = state.0.activities.lock().await;
    let key = (device, id);
    if !available(&mut tasks, key) {
        return fail(StatusCode::CONFLICT, "ACTIVITY_LIMIT");
    }
    if let Some(old) = tasks.insert(
        key,
        tokio::spawn(monitor(state.clone(), registration, request)),
    ) {
        old.abort();
    }
    (StatusCode::OK, Json(json!({"enabled":true})))
}

async fn monitor(state: Gateway, registration: ApnsDevice, request: Follow) {
    let Some(provider) = &state.0.apns else {
        return;
    };
    let token = ApnsDevice {
        token: request.token,
        ..registration.clone()
    };
    let deadline = tokio::time::Instant::now() + Duration::from_secs(8 * 3600);
    let mut last = ("", 0);
    let mut failures = 0;
    while tokio::time::Instant::now() < deadline {
        tokio::time::sleep(Duration::from_secs(5)).await;
        let list = state
            .notice_probe(&request.scope.target, "thread.list", json!({}))
            .await;
        if !state
            .permits_target(registration.device_id, Some(&request.scope.target))
            .await
            || !state
                .0
                .persisted
                .lock()
                .await
                .apns_devices
                .contains(&registration)
        {
            return;
        }
        let now = unix_seconds();
        if list.is_none() && failures < 3 {
            failures += 1;
            continue;
        }
        let current = phase(&list.unwrap_or_default(), &request.scope, request.turn);
        if current == last.0 && now < last.1 + 90 {
            continue;
        }
        let outcome = provider
            .deliver(&token, payload(current, now), now + 120, None, true)
            .await;
        match outcome {
            PushOutcome::Sent => {
                if ended(current) {
                    return;
                }
                last = (current, now);
                failures = 0;
            }
            PushOutcome::Retry(delay) if failures < 3 => {
                failures += 1;
                tokio::time::sleep(delay).await;
            }
            _ => return,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn activities_are_independent_and_bounded_per_device() {
        let mut tasks = Subscriptions::new();
        let first = Uuid::new_v4();
        let other = Uuid::new_v4();
        for _ in 0..4 {
            let key = (first, Some(Uuid::new_v4()));
            assert!(available(&mut tasks, key));
            tasks.insert(key, tokio::spawn(std::future::pending()));
        }
        let existing = *tasks.keys().next().unwrap();
        assert!(available(&mut tasks, existing));
        assert!(!available(&mut tasks, (first, None)));
        assert!(available(&mut tasks, (other, existing.1)));
        tasks.insert((other, existing.1), tokio::spawn(std::future::pending()));
        remove(&mut tasks, first, existing.1);
        assert_eq!(tasks.len(), 4);
        assert!(available(&mut tasks, (first, None)));
        remove(&mut tasks, first, None);
        assert_eq!(tasks.len(), 1);
        assert!(tasks.contains_key(&(other, existing.1)));
        remove(&mut tasks, other, None);
    }

    #[test]
    fn activity_bound_to_exposed_turn() {
        let scope = ThreadScope {
            target: "t".into(),
            instance: "i".into(),
            epoch: "e".into(),
            thread: "s".into(),
        };
        let mut list = json!({"instance_id":"i","epoch":"e","threads":[{"thread_id":"s","current_turn_id":12,"status":"Generating","approval_count":1,"input_count":1}]});
        assert_eq!(phase(&list, &scope, 12), "approval");
        assert_eq!(phase(&list, &scope, 11), "stopped");
        list["threads"][0]["approval_count"] = json!(0);
        assert_eq!(phase(&list, &scope, 12), "input");
        list["threads"][0]["status"] = json!("Idle");
        assert_eq!(phase(&list, &scope, 12), "finished");
        list["threads"][0]["had_error"] = json!(true);
        assert_eq!(phase(&list, &scope, 12), "failed");
        list["epoch"] = json!("new");
        assert_eq!(phase(&list, &scope, 12), "unavailable");
        assert_eq!(phase(&Value::Null, &scope, 12), "unavailable");
    }
    #[test]
    fn activity_uses_minimal_widget_state() {
        assert_eq!(
            payload("tool", 10),
            json!({"aps":{"timestamp":10,"event":"update","content-state":{"phase":"tool"},"stale-date":190}})
        );
        assert_eq!(
            payload("finished", 10),
            json!({"aps":{"timestamp":10,"event":"end","content-state":{"phase":"finished"},"dismissal-date":130}})
        );
    }
}
