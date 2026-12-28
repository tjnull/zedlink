# Building a ZedLink client

[Desktop setup](Desktop-Host.md) · [Pairing](Pairing-and-First-Run.md) · [Security](Security.md)

Use the gateway over trusted HTTPS. It relays operations to Zed. Keep model credentials on the desktop. An external client needs a paired device credential, a gateway identity and an explicitly selected target. Discover capabilities at runtime because device roles, permissions, project types and bridge revisions vary.

## Pair once

1. In desktop Zed expose a test thread with `/remote-control`. Generate a pairing code in Paired Devices and read the gateway ID there.
2. Fetch `GET /v1/gateway` without credentials. Require a valid TLS chain and hostname, version 1 and the expected `gateway_id`. Reject redirects. A VPN alone does not authenticate a gateway.
3. Send `POST /v1/pair` with JSON fields `code` and `device_name`. A successful response includes `device_id`, `gateway_id` and `token`. Compare the ID again. Store credentials in Keychain or Android Keystore-backed storage, scoped to the verified gateway. Never put them in query strings, telemetry or screenshots.
4. Use `Authorization: Bearer <device token>` and `Content-Type: application/json` for `POST /v1/rpc`. Verify gateway identity again before using a saved route. On 401 stop and request pairing. Respect 403 even when a control was previously available.

## Select a workspace

Send this body with a new request UUID.

```json
{"version":1,"request_id":"example-list-001","method":"instance.list","params":{"include_sessions":true}}
```

Abridged example response with synthetic identifiers

```json
{
  "version": 1,
  "request_id": "example-list-001",
  "result": {
    "read_only": false,
    "targets": [{"target_id":"sample","label":"Notes","available":true}],
    "desktop_projects": [{"id":"00000000-0000-0000-0000-000000000001","name":"Notes","kind":"local","opened":0}],
    "push_providers":{"apple":false,"firebase":false},
    "push_registered":{"apple":false,"firebase":false}
  }
}
```

For target operations add `target_id` at the envelope's top level. Match both the version and request ID of every reply. Expect either `result` or `error.code` in RPC responses. HTTP-level errors can use a string `error`. A syntactically successful reply alone does not establish execution.

| Method | Contract |
|---|---|
| `desktop.open` | Control devices only. Send only `{"id":"<desktop project UUID>"}` from the optional catalog. A requested launch may still need credentials, workspace trust or container setup on the desktop. Refresh discovery. Never auto-share a thread. |
| `instance.info` | Read `instance_id`, `epoch`, `capabilities` and optional desktop identity. Keep the target fixed. |
| `session.resume` | Supply a target and optional remembered thread, instance and epoch. Set `compact_tools:true` to request a compact transcript when supported. Validate the returned scope before applying a prefetched snapshot. |
| `thread.list` | Enumerate exposed conversations in that instance. Treat unavailable workspaces separately from an empty list. |
| `thread.snapshot` | Supply instance ID, epoch and thread ID. Store `last_sequence`, `entry_start_index`, `entries_markdown` and corresponding `entries_meta`. Use `compact_tools:true` only with `thread.tool_output` support. |
| `thread.history` | Use `before_entry_index` to load earlier entries. Preserve the same compact mode and scope. |
| `thread.tool_output` | Add the exposed entry's `call_id`. Returns `call_id`, plain `text` and `truncated`. Render as untrusted text. Output is capped at 65,536 UTF-8 bytes. |
| `thread.send` | Add `text` and persist a new request ID before sending. ACP follow-ups may queue while the active turn continues. |
| `request.status` | Send `instance_id`, `epoch` and `original_request_id` using the same credential. Preserve unknown delivery and reconcile with the snapshot. Never retry a prompt under a new ID automatically. |
| `thread.queue` | Read current entries. Use the returned handles and expected order for removal or priority. Other devices' queued prompts cannot be claimed. See the [queue tests](../tools/test_acp_chat_review.py). |
| `thread.cancel` | Add the exact `turn_id` from the current snapshot. Never cancel a replacement turn. |
| `thread.approvals` | Render current authorization details, native options and the exact turn. Suppress approval for incomplete details. |
| `approval.respond` | Only after user confirmation, include the pending `approval_id`, `turn_id` and native decision such as `approve_once` if offered. Re-read on stale state. |
| `thread.edit_review` | Read pending changes and optional opaque `undo_token`. |
| `thread.edit_review.respond` | Include `expected_last_sequence` and action `keep_all`, `reject_all` or `undo_reject`. Undo requires the current token. Reconcile with the native review and files. Zed restores eligible buffers on a best-effort basis. |
| `notifications.inbox` | Read device-specific events, read state and delivery diagnostics. A provider registration does not confirm on-device display. |

For conversation methods use `instance_id`, `epoch` and `thread_id` inside `params`. Ignore unknown optional fields. Hide features whose capabilities are absent. On `INSTANCE_UNAVAILABLE` or a changed epoch, discard cursors and reconcile the selected instance before continuing. On `RESYNC_REQUIRED`, replace the cached transcript from a snapshot. On `REQUEST_CONFLICT` or `STALE_SEQUENCE`, refresh and ask the user to review the new state.

## Live updates

Use `wss://<verified-host>/v1/events?target_id=…&thread_id=…&after_sequence=…` with URL-encoded identifiers. Browser clients offer subprotocols `zedlink-v1` and `zedlink-token-<device token>`. Never log WebSocket headers. The gateway selects the nonsecret protocol. Validate instance, epoch and thread for every event batch. An illustrative result inside the v1 envelope is shown below.

```json
{"instance_id":"instance-a","epoch":"epoch-a","thread_id":"thread-a","last_sequence":42,"events":[{"sequence":42,"kind":"turn.stopped","stop_reason":"completed"}]}
```

Use events as refresh signals. Recover dropped connections with snapshots. A disconnection does not end a turn. Recheck the native state before showing completion or sending a decision.

## Client examples

The following read-only examples assume an already verified route and a paired credential. In the native examples, `client` is the existing target-scoped gateway client. For full implementations see [Swift](../ios/ZedLink/GatewayClient.swift), [Kotlin](../android/app/src/main/java/dev/zedlink/app/GatewayClient.kt), [browser](../gateway/web/app.js) and [Python](../tools/zedlink_gateway_client.py).

```swift
let registry = try await client.rpc("instance.list", params: ["include_sessions": true])
let targets = registry["targets"] as? [[String: Any]] ?? []
```

```kotlin
val registry = client.rpc("instance.list", JSONObject().put("include_sessions", true))
val targets = registry.getJSONArray("targets")
```

```javascript
async function discover(token) {
  const request_id = crypto.randomUUID()
  const response = await fetch("/v1/rpc", {
    method: "POST", redirect: "error", cache: "no-store",
    headers: {"Content-Type": "application/json", Authorization: "Bearer " + token},
    body: JSON.stringify({version: 1, request_id, method: "instance.list", params: {}})
  })
  const reply = await response.json()
  if (!response.ok || reply.version !== 1 || reply.request_id !== request_id || !reply.result)
    throw new Error("Discovery failed")
  return reply.result.targets
}
```

```python
import uuid
from zedlink_gateway_client import endpoint, opener, read_token, request

def discover(url, credential_path):
    base, transport = endpoint(url), opener(None)
    saved = read_token(credential_path)
    if request(transport, base, "/v1/gateway")["gateway_id"] != saved["gateway_id"]:
        raise ValueError("Gateway identity changed")
    rid = str(uuid.uuid4())
    body = dict(version=1, request_id=rid, method="instance.list", params={})
    reply = request(transport, base, "/v1/rpc", "POST", body, saved["token"])
    if reply.get("version") != 1 or reply.get("request_id") != rid:
        raise ValueError("Unexpected response")
    return reply["result"]["targets"]
```

Run the Python example with `tools/` on the import path. Avoid logging discovery results, which can contain private workspace metadata.
