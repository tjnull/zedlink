#!/usr/bin/env python3
"""Check the mobile review protocol through TLS and real Zed with a scripted ACP peer."""
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager


def agent_config(model, effort):
    levels = ["low"] if model == "quick" else ["low", "high"]
    return [
        {"type": "select", "id": "engine", "category": "model", "name": "Model",
         "currentValue": model, "options": [{"group": "test", "name": "Fixture", "options": [
             {"name": "Quick", "value": "quick"}, {"name": "Deep", "value": "deep"},
             {"name": "Unavailable", "value": "unavailable"}]}]},
        {"type": "select", "id": "effort", "category": "thought_level", "name": "Reasoning",
         "currentValue": effort, "options": [{"name": v.title(), "value": v} for v in levels]},
        {"type": "select", "id": "mode", "category": "mode", "name": "Mode",
         "currentValue": "ask", "options": [{"name": "Ask", "value": "ask"}]},
    ]


def scripted_agent():
    """A read-only ACP fixture. Permission is solely an observable choice."""
    def emit(**fields):
        print(json.dumps({"jsonrpc": "2.0", **fields}), flush=True)

    session = str(uuid.uuid4())
    model, effort = "quick", "low"

    prompt_id = None
    marker = ""
    for line in sys.stdin:
        message = json.loads(line)
        method = message.get("method")
        request_id = message.get("id")
        if method == "initialize":
            emit(id=request_id, result={"protocolVersion": 1, "agentCapabilities": {},
                                        "agentInfo": {"name": "Review fixture", "version": "1"}})
        elif method == "session/new":
            emit(id=request_id, result={"sessionId": session, "configOptions": agent_config(model, effort)})
        elif method == "session/set_config_option":
            params = message["params"]
            assert params["sessionId"] == session
            key, value = params["configId"], params["value"]
            if key == "engine" and value == "unavailable":
                emit(id=request_id, error={"code": -32602, "message": "Unavailable"})
                continue
            if key == "engine" and value == "deep":
                model = value
            elif key == "effort" and value == "high" and model == "deep":
                effort = value
            else:
                raise AssertionError("Unexpected configuration request")
            emit(id=request_id, result={"configOptions": agent_config(model, effort)})
        elif method == "session/prompt":
            prompt_id = request_id
            marker = message["params"]["prompt"][-1]["text"].split()[-1]
            if message["params"]["prompt"][-1]["text"].startswith("ZedLink benchmark "):
                emit(method="session/update", params={"sessionId": session, "update": {
                    "sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "102,104"}}})
                emit(id=prompt_id, result={"stopReason": "end_turn"})
                continue
            if marker in ("order-first", "order-second"):
                emit(method="session/update", params={"sessionId": session, "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": f"Received {marker}."}}})
                emit(id=prompt_id, result={"stopReason": "end_turn"})
                continue
            if marker == "receipt-fixture" and os.environ.get("ZEDLINK_TEST_RECEIPTS") == "1":
                emit(id=prompt_id, result={"stopReason": "end_turn"})
                continue
            # Long enough to scroll away from the newest entry before the permission arrives.
            text = "\n\n".join(f"Review fixture paragraph {index}." for index in range(32))
            emit(method="session/update", params={"sessionId": session, "update": {
                "sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}}})
            time.sleep(4)
            tool = {"toolCallId": "fixture-read-" + marker, "title": "Inspect fixture", "kind": "read"}
            emit(method="session/update", params={"sessionId": session, "update": {
                "sessionUpdate": "tool_call", **tool, "status": "in_progress"}})
            emit(id="permission", method="session/request_permission", params={
                "sessionId": session, "toolCall": tool, "options": [
                    {"optionId": "once", "name": "Allow once", "kind": "allow_once"},
                    {"optionId": "deny", "name": "Deny once", "kind": "reject_once"}]})
        elif method is None and request_id == "permission":
            assert message["result"]["outcome"]["optionId"] == "deny"
            emit(method="session/update", params={"sessionId": session, "update": {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": f"Fixture decision received {marker}."}}})
            emit(id=prompt_id, result={"stopReason": "end_turn"})
        elif request_id is not None:
            emit(id=request_id, error={"code": -32601, "message": "Unsupported fixture method"})


@contextmanager
def running(command, **kwargs):
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kwargs)
    try:
        yield process
    finally:
        process.terminate()
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


@contextmanager
def paired_gateway(directory, endpoint, *, dual_route=False):
    from test_gateway_transport import BINARY, admin, http
    from test_native_agent_smoke import until

    state = directory / "gateway"
    cert, key = directory / "cert.pem", directory / "key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                    "-keyout", key, "-out", cert], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    key.chmod(0o600)
    context = ssl.create_default_context(cafile=str(cert))
    with socket.socket() as candidate:
        candidate.bind(("127.0.0.1", 0))
        port = candidate.getsockname()[1]
        if dual_route:
            with socket.socket() as alternate:
                alternate.bind(("127.0.0.1", 0))
                second_port = alternate.getsockname()[1]
    origin = f"https://localhost:{port}"
    command = [BINARY, "serve", f"127.0.0.1:{port}", cert, key, endpoint, state]
    if dual_route:
        import zedlink_manager as manager
        routes = [dict(id=name, enabled=True, bind=f"127.0.0.1:{number}",
                       cert=str(cert), key=str(key), url=f"https://localhost:{number}")
                  for name, number in [("primary", port), ("backup", second_port)]]
        manifest = manager.write_listener_file(dict(state_dir=directory, routes=routes))
        command = [BINARY, "serve-routes", manifest, endpoint, state]
    with running(command):
        until(lambda: (state / "admin.sock").exists() and Path(endpoint).exists())
        code = admin(state, "pair-short-code")["code"]
        status, device = http(origin, context, "/v1/pair", "POST", {"code": code, "device_name": "Disposable review test"})
        assert status == 200

        peer = None
        def paired(method, params=None, request_id=None, target=None, *, other_device=False, backup=False):
            nonlocal peer
            if other_device and peer is None:
                code = admin(state, "pair-short-code")["code"]
                status, peer = http(origin, context, "/v1/pair", "POST", {"code": code, "device_name": "Queue peer"})
                assert status == 200
            request = {"version": 1, "request_id": request_id or str(uuid.uuid4()), "method": method, "params": params or {}}
            if target is not None:
                request["target_id"] = target
            if backup:
                assert dual_route
            selected = routes[1]["url"] if backup else origin
            status, reply = http(selected, context, "/v1/rpc", "POST", request, (peer if other_device else device)["token"])
            if status == 403 and reply.get("error") == "DEVICE_READ_ONLY":
                raise RuntimeError(method + ": DEVICE_READ_ONLY")
            assert status == 200 and reply["request_id"] == request["request_id"]
            if "error" in reply:
                raise RuntimeError(method + ": " + reply["error"]["code"])
            return reply["result"]

        def set_access(mode):
            assert admin(state, "access", device["device_id"], mode)["read_only"] == (mode == "view")

        def events(params):
            from urllib.parse import urlencode
            from websockets.sync.client import connect
            return connect(f"wss://localhost:{port}/v1/events?" + urlencode(params), ssl=context,
                           subprotocols=["zedlink-v1", "zedlink-token-" + device["token"]],
                           open_timeout=5, close_timeout=2)

        paired.events = events
        paired.set_access = set_access
        paired.origin, paired.state = origin, state
        paired.gateway_id = http(origin, context, "/v1/gateway")[1]["gateway_id"]
        assert paired.gateway_id == device["gateway_id"]
        if dual_route:
            assert http(routes[1]["url"], context, "/v1/gateway")[1]["gateway_id"] == paired.gateway_id
        yield paired


def exercise_queue(paired, scope):
    ids = [str(uuid.uuid4()) for _ in range(3)]
    params = {**scope, "text": "Identical follow-up"}
    receipts = [paired("thread.send", params, request_id) for request_id in ids]
    assert all(r["outcome"] == "queued" for r in receipts)
    entries = paired("thread.queue", scope)["entries"]
    assert [e["original_request_id"] for e in entries] == ids
    handles = [e["queue_entry_id"] for e in entries]
    assert handles == [r["queue_entry_id"] for r in receipts]
    peer = paired("thread.queue", scope, other_device=True)["entries"]
    assert len(peer) == 3 and all("original_request_id" not in e for e in peer)
    assert all("native_request_id" not in e for e in entries + peer)
    removal = {**scope, "original_request_id": ids[0], "queue_entry_id": handles[0]}
    assert paired("thread.queue.remove", removal, other_device=True)["outcome"] == "unknown"
    priority = {**scope, "original_request_id": ids[2], "queue_entry_id": handles[2],
                "expected_queue_entry_ids": handles}
    assert paired("thread.queue.prioritize", priority, other_device=True)["outcome"] == "unknown"
    paired.set_access("view")
    try:
        assert all("original_request_id" not in e for e in paired("thread.queue", scope)["entries"])
        for method in ("thread.queue.remove", "thread.queue.clear", "thread.queue.prioritize"):
            try:
                paired(method, removal)
            except RuntimeError as error:
                assert str(error).endswith("DEVICE_READ_ONLY")
            else:
                raise AssertionError("View-only device changed the queue")
    finally:
        paired.set_access("control")
    for method, args, expected in [
        ("thread.queue.prioritize", {**priority, "queue_entry_id": handles[1]}, "REQUEST_CONFLICT"),
        ("thread.queue.prioritize", {**priority, "epoch": "stale"}, "INSTANCE_UNAVAILABLE"),
        ("thread.queue.prioritize", {**priority, "expected_queue_entry_ids": handles[1:]}, "REQUEST_CONFLICT"),
        ("thread.queue.remove", {**removal, "queue_entry_id": handles[1]}, "REQUEST_CONFLICT"),
        ("thread.queue.remove", {**removal, "epoch": "stale"}, "INSTANCE_UNAVAILABLE"),
        ("thread.queue.clear", {**scope, "expected_queue_entry_ids": handles[:2]}, "REQUEST_CONFLICT"),
    ]:
        try:
            paired(method, args)
        except RuntimeError as error:
            assert str(error).endswith(expected), str(error)
        else:
            raise AssertionError("Stale queue change accepted")
    before = paired("thread.snapshot", scope)
    assert before["current_turn_id"] is not None
    assert paired("thread.queue.prioritize", priority)["outcome"] == "prioritized"
    assert paired("thread.send", params, ids[2])["queue_entry_id"] == handles[2]
    assert [e["original_request_id"] for e in paired("thread.queue", scope)["entries"]] == [ids[2], ids[0], ids[1]]
    assert paired("thread.snapshot", scope)["current_turn_id"] == before["current_turn_id"]
    try:
        paired("thread.queue.prioritize", priority)
    except RuntimeError as error:
        assert str(error).endswith("REQUEST_CONFLICT")
    else:
        raise AssertionError("Replayed a stale priority change")
    for _ in range(2):
        assert paired("thread.queue.remove", removal)["outcome"] == "removed"
    assert [e["original_request_id"] for e in paired("thread.queue", scope)["entries"]] == [ids[2], ids[1]]
    assert paired("thread.queue.clear", {**scope, "expected_queue_entry_ids": [handles[2], handles[1]]})["removed"] == 2
    assert paired("thread.queue", scope)["count"] == 0
    for request_id in ids:
        status = paired("request.status", {**scope, "original_request_id": request_id})
        assert status["thread_id"] == scope["thread_id"] and status["outcome"] == "removed"
        assert paired("thread.send", params, request_id)["outcome"] == "removed"
    assert paired("thread.queue", scope)["count"] == 0
    # Owning the candidate alone does not authorize jumping over another controller.
    other_id, mine = str(uuid.uuid4()), str(uuid.uuid4())
    other = paired("thread.send", params, other_id, other_device=True)["queue_entry_id"]
    last = paired("thread.send", params, mine)["queue_entry_id"]
    try:
        paired("thread.queue.prioritize", {**scope, "original_request_id": mine,
               "queue_entry_id": last, "expected_queue_entry_ids": [other, last]})
    except RuntimeError as error:
        assert str(error).endswith("REQUEST_CONFLICT"), str(error)
    else:
        raise AssertionError("Priority displaced another device")
    assert [e["queue_entry_id"] for e in paired("thread.queue", scope)["entries"]] == [other, last]
    assert paired("thread.queue.clear", {**scope, "expected_queue_entry_ids": [other, last]})["removed"] == 2
    print("PASS: non-interrupting ACP priority, device-owned queue removal, duplicate previews, stale changes, replay and clear receipts")


def exercise(directory):
    from test_native_agent_smoke import ROOT, until
    from test_native_fixture import rpc

    project, profile, probe = [directory / name for name in ("project", "profile", "probe")]
    project.mkdir()
    probe.mkdir(mode=0o700)
    (profile / "config").mkdir(parents=True)
    agent = "zedlink-review-fixture"
    (profile / "config/settings.json").write_text(json.dumps({
        "zedlink": {"allow_session_creation": True, "allow_approval_decisions": True,
                    "allow_agent_settings": True},
        "session": {"trust_all_worktrees": True},
        "agent_servers": {agent: {"type": "custom", "command": sys.executable,
                                  "args": [str(Path(__file__).resolve()), "--scripted-agent"]}},
    }))
    endpoint = str(probe / "zedlink.sock")
    env = {**os.environ, "ZEDLINK_PROBE_DIR": str(probe), "ZEDLINK_PROBE_PROJECT_ROOT": str(project)}
    with running([ROOT / "zed-source/target/debug/zed", "--user-data-dir", profile, project], env=env), paired_gateway(directory, endpoint) as paired:
        def ready():
            try:
                return paired("thread.create.options")
            except RuntimeError as error:
                if str(error).endswith("INSTANCE_UNAVAILABLE"):
                    return None
                raise
        options = until(ready)
        assert any(item["id"] == agent and item["kind"] == "external_acp" for item in options["agents"])
        info = paired("instance.info")
        scope = {k: info[k] for k in ("instance_id", "epoch")}
        create_id = str(uuid.uuid4())
        thread_id = until(lambda: paired("thread.create", {**scope, "agent_id": agent}, create_id).get("thread_id"))
        scope["thread_id"] = thread_id
        thread, = paired("thread.list")["threads"]
        assert thread["thread_id"] == thread_id and thread["agent"]["kind"] == "external_acp"
        assert thread["desktop_selected"] is True
        if os.environ.get("ZEDLINK_TEST_PAGE") == "1":
            from test_page_preview import exercise_preview
            exercise_preview(directory, paired, scope)
        initial = paired("thread.settings", scope)
        assert initial["configuration_owner"] == "external_agent"
        engine, level = initial["selectors"]
        assert engine["choices"][0]["group"] == "Fixture" and engine["current"] == "quick"
        assert level["category"] == "thought_level" and len(level["choices"]) == 1

        def choose(settings, key, value, expected_error=None):
            try:
                updated = paired("thread.settings.update", {**scope, "selector_id": key,
                    "value_id": value, "selector_revision": settings["selector_revision"]})
            except RuntimeError as error:
                assert expected_error and str(error).endswith(expected_error), str(error)
                return
            assert not expected_error
            return updated

        choose(initial, "mode", "ask", "INVALID_REQUEST")
        choose(initial, "effort", "high", "INVALID_REQUEST")
        choose(initial, "engine", "unavailable", "AGENT_SETTINGS_FAILED")
        deep = choose(initial, "engine", "deep")
        assert deep["selectors"][0]["current"] == "deep" and len(deep["selectors"][1]["choices"]) == 2
        choose(initial, "effort", "high", "STALE_SETTINGS")
        high = choose(deep, "effort", "high")
        assert high["selectors"][1]["current"] == "high"
        assert paired("thread.settings", scope)["selectors"] == high["selectors"]
        try:
            paired("thread.edit_review", scope)
        except RuntimeError as error:
            assert str(error).endswith("UNSUPPORTED_CAPABILITY"), str(error)
        else:
            raise AssertionError("External ACP thread reported a native Agent edit review")
        nonce = uuid.uuid4().hex
        marker = "Check review " + nonce
        send_id = str(uuid.uuid4())
        first = paired("thread.send", {**scope, "text": marker}, send_id)
        assert paired("thread.send", {**scope, "text": marker}, send_id) == first

        def working():
            snap = paired("thread.snapshot", scope)
            return snap["status"] == "Generating" and not snap["pending_approvals"] and any(
                "Review fixture paragraph" in entry for entry in snap["entries_markdown"])
        until(working)
        active_receipt = paired("request.status", {**scope, "original_request_id": send_id})
        assert active_receipt["desktop_turn_active"] and not active_receipt["submission_completed"]
        choose(high, "effort", "low", "THREAD_BUSY")

        def pending():
            snapshot = paired("thread.snapshot", scope)
            return snapshot if snapshot["pending_approvals"] else None
        snapshot = until(pending)
        assert snapshot["activity"]["phase"] == "waiting_for_approval"
        exercise_queue(paired, scope)
        followups = []
        for name in ("order-first", "order-second"):
            request = str(uuid.uuid4())
            reply = paired("thread.send", {**scope, "text": name}, request)
            assert reply["outcome"] == "queued"
            followups.append(reply["queue_entry_id"])
        assert paired("thread.queue.prioritize", {
            **scope, "original_request_id": request, "queue_entry_id": followups[-1],
            "expected_queue_entry_ids": followups,
        })["outcome"] == "prioritized"
        target, = paired("instance.list", {"include_sessions": True})["targets"]
        summary, = target["threads"]
        assert summary["thread_id"] == thread_id and summary["approval_count"] == 1
        assert summary["desktop_selected"] is True
        assert summary["last_sequence"] >= snapshot["last_sequence"]
        assert "pending_approvals" not in summary and "detail" not in summary["activity"]
        approval, = snapshot["pending_approvals"]
        assert approval["approval_id"] == "fixture-read-" + nonce
        assert any("Status: Waiting for confirmation" in row for row in snapshot["entries_markdown"])
        alerts = until(lambda: paired("notifications.inbox")["events"])
        notice, = alerts
        assert notice["kind"] == "approval" and notice["thread"] == thread_id and notice["epoch"] == scope["epoch"]
        assert nonce not in json.dumps(notice)
        choice, = [option for option in approval["permission_options"]["decisions"] if option["option_kind"] == "reject_once"]
        decision = {**scope, "turn_id": approval["turn_id"], "approval_id": approval["approval_id"], "option_id": choice["option_id"]}
        assert paired("approval.respond", decision)["outcome"] == "resolved"
        def drained():
            snap = paired("thread.snapshot", scope)
            return snap["status"] == "Idle" and any("Received order-first." in row for row in snap["entries_markdown"])
        until(drained)
        assert paired("thread.queue", scope)["count"] == 0
        until(lambda: {row["kind"] for row in paired("notifications.inbox")["events"]} == {"completed", "approval"})
        mobile = paired("thread.snapshot", scope)
        desktop = rpc(endpoint, "thread.snapshot", scope)
        for key in ("instance_id", "epoch", "thread_id", "last_sequence", "entries_markdown", "pending_approvals"):
            assert mobile[key] == desktop[key], key
        assert mobile["pending_approvals"] == []
        assert paired("thread.list")["threads"][0]["approval_count"] == 0
        entries = mobile["entries_markdown"]
        received = [name for row in entries if row.startswith("## Assistant")
                    for name in ("order-first", "order-second") if f"Received {name}." in row]
        assert received == ["order-second", "order-first"], received
        print("PASS: ACP received both follow-ups once, in priority order after the original decision")
        assert sum(marker in row for row in entries) == 1
        assert sum(row.startswith("## Assistant") and f"Fixture decision received {nonce}." in row for row in entries) == 1
        assert any("Status: Rejected" in row for row in entries)
        try:
            paired("approval.respond", decision)
        except RuntimeError as error:
            assert str(error).endswith(("STALE_TURN", "STALE_APPROVAL")), str(error)
        else:
            raise AssertionError("Resolved permission accepted again")
        print("PASS: paired TLS and desktop agree on the exposed ACP thread, one prompt, pending permission, denial and final reply")

        run_id = str(uuid.uuid4()).upper()
        prompt = (f"ZedLink benchmark {run_id}\nUse no tools. Compute 17 × 6 and 13 × 8. "
                  "Do not edit files, run commands or use network tools. "
                  "Return only the two results in order, separated by a comma with no spaces.")
        submission = {**scope, "text": prompt}
        start = mobile["total_entries"]
        receipt = paired("thread.send", submission, run_id)
        assert receipt["outcome"] != "queued"
        def accepted():
            check = paired("request.status", {**scope, "original_request_id": run_id})
            return check if check.get("submission_completed") else None
        checked = until(accepted)
        assert not checked["desktop_turn_active"] and not checked["submission_accepted"]
        assert checked["native_request_id"].endswith(":" + run_id) and checked["entry_index"] == start

        def answered():
            updated = paired("thread.snapshot", scope)
            return updated if updated["status"] == "Idle" and updated["total_entries"] >= start + 2 else None
        result = until(answered)
        turn = result["entries_markdown"][start - result["entry_start_index"]:]
        assert len(turn) == 2 and turn[0].strip() in ("## User\n\n" + prompt, "## User (checkpoint)\n\n" + prompt), repr(turn[0][:65])
        assert turn[1].strip() == "## Assistant\n\n102,104", repr(turn[1][:65])
        assert paired("thread.send", submission, run_id) == receipt
        assert paired("thread.snapshot", scope)["total_entries"] == start + 2
        print("PASS: scripted benchmark request, legacy completion receipt, exact native answer and idempotent replay")

        if os.environ.get("ZEDLINK_TEST_RECEIPTS") == "1":
            for index in range(256):
                request_id = f"receipt-{index}"
                params = {**scope, "text": "receipt-fixture"}
                try:
                    response = rpc(endpoint, "thread.send", params, request_id)
                except RuntimeError as error:
                    raise AssertionError(f"Could not submit receipt fixture {index}") from error
                assert response["outcome"] != "queued"
                until(lambda: rpc(endpoint, "thread.list", {})["threads"][0]["status"] == "Idle")
                time.sleep(0.03)
            assert rpc(endpoint, "thread.send", params, request_id) == response
            assert not paired("request.status", {**scope, "original_request_id": send_id})["known"]
            try:
                paired("thread.send", {**scope, "text": marker}, send_id)
            except RuntimeError as error:
                assert str(error).endswith("REQUEST_CONFLICT")
            else:
                raise AssertionError("Retired request became executable again")
            print("PASS receipt rollover, latest replay and refusal of an evicted request")


if __name__ == "__main__":
    if sys.argv[1:] == ["--scripted-agent"]:
        scripted_agent()
    elif len(sys.argv) == 1:
        with tempfile.TemporaryDirectory(prefix="zedlink-acp-review-") as folder:
            exercise(Path(folder))
    else:
        sys.exit("Usage: test_acp_chat_review.py [--scripted-agent]")
