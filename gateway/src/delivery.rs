use super::*;
use tokio::sync::mpsc;

#[derive(Clone, Copy)]
enum Channel {
    Web,
    Apple,
    Firebase,
}

enum Destination {
    Web(PushSubscription),
    Apple(ApnsDevice),
    Firebase(fcm::Registration),
}

impl Destination {
    fn device_id(&self) -> Uuid {
        match self {
            Self::Web(row) => row.device_id,
            Self::Apple(row) => row.device_id,
            Self::Firebase(row) => row.device_id,
        }
    }

    fn registered(&self, state: &Persisted) -> bool {
        match self {
            Self::Web(row) => state.push_subscriptions.contains(row),
            Self::Apple(row) => state.apns_devices.contains(row),
            Self::Firebase(row) => state.fcm_devices.contains(row),
        }
    }

    fn remove(&self, state: &mut Persisted) {
        match self {
            Self::Web(row) => state.push_subscriptions.retain(|other| other != row),
            Self::Apple(row) => state.apns_devices.retain(|other| other != row),
            Self::Firebase(row) => state.fcm_devices.retain(|other| other != row),
        }
    }
}

impl PushOutcome {
    fn retry_delay(&self, attempt: usize) -> Option<Duration> {
        match self {
            Self::Retry(delay) if attempt == 0 && *delay <= Duration::from_secs(30) => {
                Some((*delay).max(Duration::from_secs(1)))
            }
            _ => None,
        }
    }
}

impl Gateway {
    pub(super) fn delivery_queues(&self) -> Vec<mpsc::Sender<Notice>> {
        let mut channels = vec![Channel::Web];
        if self.0.apns.is_some() {
            channels.push(Channel::Apple);
        }
        if self.0.fcm.is_some() {
            channels.push(Channel::Firebase);
        }
        channels
            .into_iter()
            .map(|channel| {
                let (sender, mut receiver) = mpsc::channel::<Notice>(MAX_NOTICES);
                let gateway = self.clone();
                tokio::spawn(async move {
                    while let Some(notice) = receiver.recv().await {
                        let destinations: Vec<_> = {
                            let state = gateway.0.persisted.lock().await;
                            match channel {
                                Channel::Web => state
                                    .push_subscriptions
                                    .iter()
                                    .cloned()
                                    .map(Destination::Web)
                                    .collect(),
                                Channel::Apple => state
                                    .apns_devices
                                    .iter()
                                    .cloned()
                                    .map(Destination::Apple)
                                    .collect(),
                                Channel::Firebase => state
                                    .fcm_devices
                                    .iter()
                                    .cloned()
                                    .map(Destination::Firebase)
                                    .collect(),
                            }
                        };
                        if destinations.is_empty() || !gateway.still_shared(&notice).await {
                            continue;
                        }
                        stream::iter(destinations)
                            .for_each_concurrent(4, |destination| {
                                gateway.deliver(&notice, destination)
                            })
                            .await;
                    }
                });
                sender
            })
            .collect()
    }

    async fn still_shared(&self, notice: &Notice) -> bool {
        let scope = &notice.scope;
        let params = json!({"instance_id":scope.instance, "epoch":scope.epoch});
        let Some(list) = self
            .notice_probe(&scope.target, "thread.list", params)
            .await
        else {
            return false;
        };
        list["instance_id"] == scope.instance
            && list["epoch"] == scope.epoch
            && list["threads"].as_array().is_some_and(|threads| {
                threads
                    .iter()
                    .any(|thread| thread["thread_id"] == scope.thread)
            })
    }

    async fn deliver(&self, notice: &Notice, destination: Destination) {
        let id = destination.device_id();
        for attempt in 0..2 {
            let (gateway, unread) = {
                let visible = self.0.visible_notice_scopes.lock().await;
                let state = self.0.persisted.lock().await;
                let Some(device) = state.devices.iter().find(|device| device.id == id) else {
                    return;
                };
                let Some(agent) = visible.get(&notice.scope) else {
                    return;
                };
                let now = unix_seconds();
                if !self.visible_to(&device.policy, &notice.scope.target)
                    || now < notice.created
                    || now - notice.created >= notice.kind.push_lifetime()
                    || device.read.contains(&notice.id)
                    || !destination.registered(&state)
                    || device.preferences.silent(notice, agent, now)
                    || device.preferences.silent(notice, agent, notice.created)
                {
                    return;
                }
                let unread = state
                    .notice_history
                    .iter()
                    .filter(|event| {
                        visible.contains_key(&event.scope)
                            && self.visible_to(&device.policy, &event.scope.target)
                            && !event.expired(now)
                            && !device.read.contains(&event.id)
                    })
                    .count();
                (state.gateway_id.to_string(), unread)
            };
            let outcome = match &destination {
                Destination::Web(row) => {
                    self.send_push(row, notice.kind.body(), Some(notice), Some(unread))
                        .await
                }
                Destination::Apple(row) => {
                    let Some(provider) = &self.0.apns else { return };
                    provider
                        .send(
                            row,
                            notice.kind.body(),
                            &gateway,
                            Some(notice),
                            Some(unread),
                        )
                        .await
                }
                Destination::Firebase(row) => {
                    let Some(provider) = &self.0.fcm else { return };
                    provider
                        .send(row, notice, &gateway)
                        .await
                        .unwrap_or(PushOutcome::Failed)
                }
            };
            if matches!(outcome, PushOutcome::Sent) {
                return;
            }
            if outcome.retry_delay(attempt).is_none() {
                *self.0.push_failures.lock().await.entry(id).or_default() += 1;
            }
            match outcome {
                PushOutcome::Stale => {
                    let mut state = self.0.persisted.lock().await;
                    let mut next = state.clone();
                    destination.remove(&mut next);
                    if save(&self.0.directory, &next).is_ok() {
                        *state = next;
                    }
                    return;
                }
                // Unknown transport outcomes must not trigger a second delivery.
                PushOutcome::Retry(_) => {
                    let Some(delay) = outcome.retry_delay(attempt) else {
                        return;
                    };
                    tokio::time::sleep(delay).await;
                    if !self.still_shared(notice).await {
                        return;
                    }
                }
                _ => return,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn retry_is_bounded_and_only_for_explicit_provider_rejections() {
        assert_eq!(
            provider_retry(Some("12")).retry_delay(0),
            Some(Duration::from_secs(12))
        );
        assert_eq!(provider_retry(Some("45")).retry_delay(0), None);
        assert_eq!(provider_retry(Some("unknown")).retry_delay(0), None);
        let rejection = PushOutcome::Retry(Duration::from_secs(10));
        assert_eq!(rejection.retry_delay(0), Some(Duration::from_secs(10)));
        assert_eq!(rejection.retry_delay(1), None);
        assert_eq!(
            PushOutcome::Retry(Duration::ZERO).retry_delay(0),
            Some(Duration::from_secs(1))
        );
        for outcome in [
            PushOutcome::Sent,
            PushOutcome::Stale,
            PushOutcome::Failed,
            PushOutcome::Retry(Duration::from_secs(31)),
        ] {
            assert_eq!(outcome.retry_delay(0), None);
        }
    }
}
