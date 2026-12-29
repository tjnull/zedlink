use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAX_NOTICES: usize = 128;
pub const HISTORY_SECONDS: u64 = 7 * 24 * 60 * 60;

pub fn unix_seconds() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

#[derive(Clone, Debug, Deserialize, Eq, Hash, PartialEq, Serialize)]
pub struct ThreadScope {
    pub target: String,
    pub instance: String,
    pub epoch: String,
    pub thread: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum NoticeKind {
    Approval,
    Input,
    Completed,
    Cancelled,
    RequestLimit,
    OutputLimit,
    Refused,
    Failed,
    Stopped,
}

impl NoticeKind {
    fn from_stop(reason: &str, failed: bool) -> Self {
        match reason {
            "completed" if failed => Self::Failed,
            "completed" => Self::Completed,
            "cancelled" => Self::Cancelled,
            "max_turn_requests" => Self::RequestLimit,
            "max_tokens" => Self::OutputLimit,
            "refusal" => Self::Refused,
            "error" => Self::Failed,
            _ => Self::Stopped,
        }
    }

    pub fn body(self) -> &'static str {
        match self {
            Self::Approval => "An agent session needs your approval.",
            Self::Input => "An agent session needs your input.",
            Self::Completed => "An agent session completed its turn.",
            Self::Cancelled => "An agent session was cancelled.",
            Self::RequestLimit => "An agent session reached its turn request limit.",
            Self::OutputLimit => "An agent session reached its output limit.",
            Self::Refused => "An agent request was refused.",
            Self::Failed => "An agent session stopped with an error.",
            Self::Stopped => "An agent session stopped. Open it to review the result.",
        }
    }

    pub fn push_lifetime(self) -> u64 {
        match self {
            Self::Approval | Self::Input => 300,
            _ => 3600,
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Notice {
    pub id: String,
    #[serde(flatten)]
    pub scope: ThreadScope,
    pub kind: NoticeKind,
    pub created: u64,
}

impl Notice {
    fn new(scope: &ThreadScope, kind: NoticeKind, identity: &str, created: u64) -> Self {
        let key = json!([scope, kind, identity]).to_string();
        Self {
            id: hex::encode(Sha256::digest(key)),
            scope: scope.clone(),
            kind,
            created,
        }
    }

    pub fn expired(&self, now: u64) -> bool {
        self.created > now || now - self.created >= HISTORY_SECONDS
    }
}

#[derive(Clone, Default, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Preferences {
    pub attention_only: bool,
    pub quiet_start: u8,
    pub quiet_end: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub snooze: Option<[u64; 2]>,
    pub muted: Vec<[String; 3]>,
}

impl Preferences {
    pub fn valid(&self) -> bool {
        self.quiet_start < 24
            && self.quiet_end < 24
            && self
                .snooze
                .is_none_or(|[start, end]| start < end && end - start <= 86400)
            && self.muted.len() <= MAX_NOTICES
            && self.muted.iter().all(|[target, kind, value]| {
                !target.is_empty()
                    && target.len() <= 64
                    && value.len() <= 512
                    && match kind.as_str() {
                        "workspace" => value.is_empty(),
                        "agent" | "thread" => !value.is_empty(),
                        _ => false,
                    }
            })
    }

    pub fn silent(&self, notice: &Notice, agent: &str, now: u64) -> bool {
        let hour = ((now / 3600) % 24) as u8;
        let quiet = if self.quiet_start <= self.quiet_end {
            (self.quiet_start..self.quiet_end).contains(&hour)
        } else {
            hour >= self.quiet_start || hour < self.quiet_end
        };
        quiet
            || self
                .snooze
                .is_some_and(|[start, end]| (start..end).contains(&now))
            || (self.attention_only
                && matches!(
                    notice.kind,
                    NoticeKind::Completed | NoticeKind::Stopped | NoticeKind::Cancelled
                ))
            || self.muted.iter().any(|[target, kind, value]| {
                target == &notice.scope.target
                    && match kind.as_str() {
                        "workspace" => true,
                        "agent" => value == agent,
                        "thread" => value == &notice.scope.thread,
                        _ => false,
                    }
            })
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Update {
    #[serde(default)]
    pub read: Vec<String>,
    pub preferences: Option<Preferences>,
}

impl Update {
    pub fn valid(&self) -> bool {
        self.read.len() <= MAX_NOTICES
            && self
                .read
                .iter()
                .all(|id| id.len() == 64 && id.bytes().all(|b| b.is_ascii_hexdigit()))
            && self.preferences.as_ref().is_none_or(Preferences::valid)
    }
}

#[derive(Clone, Default)]
pub struct Observation {
    pub status: String,
    pub approvals: HashSet<String>,
    pub inputs: HashSet<String>,
    pub had_error: bool,
    pub sequence: u64,
}

pub fn pending_approval_keys(snapshot: &Value) -> HashSet<String> {
    let mut keys = HashSet::new();
    let mut add = |rows: &Value, child: &str| {
        for row in rows.as_array().into_iter().flatten() {
            if let Some(id) = row["approval_id"].as_str() {
                keys.insert(json!([child, row["turn_id"], id]).to_string());
            }
        }
    };
    add(&snapshot["pending_approvals"], "");
    for child in snapshot["subagents"].as_array().into_iter().flatten() {
        if let Some(id) = child["session_id"].as_str() {
            add(&child["pending_approvals"], id);
        }
    }
    keys
}

pub fn changes(
    scope: &ThreadScope,
    previous: Option<&Observation>,
    current: &Observation,
    events: &[Value],
    created: u64,
) -> Vec<Notice> {
    let initial = Observation::default();
    let before = previous.unwrap_or(&initial);
    let mut notices = Vec::new();
    for (kind, ids, seen) in [
        (NoticeKind::Approval, &current.approvals, &before.approvals),
        (NoticeKind::Input, &current.inputs, &before.inputs),
    ] {
        for id in ids.difference(seen) {
            notices.push(Notice::new(scope, kind, id, created));
        }
    }

    let stops = events
        .iter()
        .filter_map(|event| {
            let sequence = event["sequence"].as_u64()?;
            if event["kind"] != "turn.stopped"
                || sequence <= before.sequence
                || sequence > current.sequence
            {
                return None;
            }
            Some((sequence, event["stop_reason"].as_str().unwrap_or("unknown")))
        })
        .collect::<Vec<_>>();
    if stops.is_empty() {
        if let Some(previous) = previous {
            let kind = if current.had_error && !previous.had_error {
                Some(NoticeKind::Failed)
            } else if previous.status == "Generating" && current.status == "Idle" {
                Some(NoticeKind::Stopped)
            } else {
                None
            };
            if let Some(kind) = kind {
                notices.push(Notice::new(
                    scope,
                    kind,
                    &format!("observed:{}", current.sequence),
                    created,
                ));
            }
        }
    } else {
        let latest = stops.last().map(|(sequence, _)| *sequence);
        for (sequence, reason) in stops {
            let failed = Some(sequence) == latest && current.status == "Idle" && current.had_error;
            notices.push(Notice::new(
                scope,
                NoticeKind::from_stop(reason, failed),
                &sequence.to_string(),
                created,
            ));
        }
    }

    notices
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scope() -> ThreadScope {
        ThreadScope {
            target: "one".into(),
            instance: "instance".into(),
            epoch: "epoch".into(),
            thread: "same".into(),
        }
    }

    #[test]
    fn snooze_is_bounded_and_optional() {
        let mut prefs: Preferences = serde_json::from_str(
            r#"{"attention_only":false,"quiet_start":0,"quiet_end":0,"muted":[]}"#,
        )
        .unwrap();
        assert!(
            serde_json::to_value(&prefs)
                .unwrap()
                .get("snooze")
                .is_none()
        );
        let event = Notice::new(&scope(), NoticeKind::Approval, "1", 0);
        prefs.snooze = Some([100, 200]);
        assert!(prefs.valid());
        assert!(!prefs.silent(&event, "Codex", 99));
        assert!(prefs.silent(&event, "Codex", 100));
        assert!(!prefs.silent(&event, "Codex", 200));
        for bounds in [[4, 4], [4, 3], [0, 86401]] {
            prefs.snooze = Some(bounds);
            assert!(!prefs.valid());
        }
    }

    #[test]
    fn alert_policy_scopes_muting_and_overnight_hours() {
        let mut prefs = Preferences {
            quiet_start: 22,
            quiet_end: 6,
            attention_only: true,
            ..Default::default()
        };
        let mut event = Notice::new(&scope(), NoticeKind::Approval, "1", 0);
        assert!(prefs.silent(&event, "Codex", 23 * 3600));
        assert!(prefs.silent(&event, "Codex", 0));
        assert!(!prefs.silent(&event, "Codex", 6 * 3600));
        prefs
            .muted
            .push(["one".into(), "agent".into(), "Codex".into()]);
        assert!(prefs.silent(&event, "Codex", 12 * 3600));
        assert!(!prefs.silent(&event, "Claude", 12 * 3600));
        event.scope.target = "other".into();
        assert!(!prefs.silent(&event, "Codex", 12 * 3600));
        event.kind = NoticeKind::Completed;
        assert!(prefs.silent(&event, "Codex", 12 * 3600));
        prefs.quiet_end = 24;
        assert!(!prefs.valid());
    }

    #[test]
    fn retains_each_new_request_and_terminal_event() {
        let before = Observation {
            sequence: 4,
            approvals: HashSet::from(["known".into()]),
            ..Observation::default()
        };
        let after = Observation {
            sequence: 8,
            approvals: HashSet::from(["known".into(), "child:request".into()]),
            inputs: HashSet::from(["question".into()]),
            ..Observation::default()
        };
        let events = [
            json!({"sequence":4,"kind":"turn.stopped","stop_reason":"completed"}),
            json!({"sequence":5,"kind":"turn.stopped","stop_reason":"completed"}),
            json!({"sequence":7,"kind":"turn.stopped","stop_reason":"cancelled"}),
            json!({"sequence":8,"kind":"turn.stopped","stop_reason":"max_tokens"}),
            json!({"sequence":9,"kind":"turn.stopped","stop_reason":"error"}),
        ];
        let notices = changes(&scope(), Some(&before), &after, &events, 100);
        assert_eq!(
            notices.iter().map(|notice| notice.kind).collect::<Vec<_>>(),
            [
                NoticeKind::Approval,
                NoticeKind::Input,
                NoticeKind::Completed,
                NoticeKind::Cancelled,
                NoticeKind::OutputLimit
            ]
        );
        assert!(changes(&scope(), Some(&after), &after, &events, 100).is_empty());
    }

    #[test]
    fn ids_are_stable_and_project_and_epoch_scoped() {
        let current = Observation {
            inputs: HashSet::from(["request".into()]),
            ..Observation::default()
        };
        let scope = scope();
        let id = changes(&scope, None, &current, &[], 100).remove(0).id;
        assert_eq!(id, changes(&scope, None, &current, &[], 101).remove(0).id);
        for changed in [
            ThreadScope {
                target: "two".into(),
                ..scope.clone()
            },
            ThreadScope {
                epoch: "next".into(),
                ..scope.clone()
            },
        ] {
            assert_ne!(id, changes(&changed, None, &current, &[], 100).remove(0).id);
        }
    }

    #[test]
    fn approval_keys_include_child_and_turn() {
        let approvals = json!({"pending_approvals":[{"approval_id":"same","turn_id":1}],
            "subagents":[{"session_id":"child","pending_approvals":[{"approval_id":"same","turn_id":1},{"approval_id":"same","turn_id":2}]}]});
        assert_eq!(pending_approval_keys(&approvals).len(), 3);
    }

    #[test]
    fn failed_or_unexplained_stops_have_distinct_labels() {
        let before = Observation {
            status: "Generating".into(),
            sequence: 4,
            ..Observation::default()
        };
        let after = Observation {
            status: "Idle".into(),
            sequence: 5,
            ..Observation::default()
        };
        let scope = scope();
        assert_eq!(
            changes(&scope, Some(&before), &after, &[], 100)[0].kind,
            NoticeKind::Stopped
        );
        let failure = Observation {
            had_error: true,
            ..after
        };
        let events = [json!({"sequence":5,"kind":"turn.stopped","stop_reason":"error"})];
        assert_eq!(
            changes(&scope, Some(&before), &failure, &events, 100)[0].kind,
            NoticeKind::Failed
        );
        assert!(changes(&scope, Some(&failure), &failure, &events, 100).is_empty());
    }
}
