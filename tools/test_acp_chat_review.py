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


def exercise(directory):
    from test_gateway_transport import BINARY, admin, http
    from test_native_agent_smoke import ROOT, until
    from test_native_fixture import rpc

    project, profile, probe, state = [directory / name for name in ("project", "profile", "probe", "gateway")]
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
    cert, key = directory / "cert.pem", directory / "key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                    "-keyout", key, "-out", cert], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    key.chmod(0o600)
    context = ssl.create_default_context(cafile=str(cert))
    with socket.socket() as candidate:
        candidate.bind(("127.0.0.1", 0))
        port = candidate.getsockname()[1]
    origin = f"https://localhost:{port}"
    endpoint = str(probe / "zedlink.sock")
    env = {**os.environ, "ZEDLINK_PROBE_DIR": str(probe), "ZEDLINK_PROBE_PROJECT_ROOT": str(project)}
    with running([ROOT / "zed-source/target/debug/zed", "--user-data-dir", profile, project], env=env), running(
        [BINARY, "serve", f"127.0.0.1:{port}", cert, key, endpoint, state]
    ):
        until(lambda: (state / "admin.sock").exists() and Path(endpoint).exists())
        code = admin(state, "pair-short-code")["code"]
        status, device = http(origin, context, "/v1/pair", "POST", {"code": code, "device_name": "Disposable review test"})
        assert status == 200

        def paired(method, params=None, request_id=None):
            request = {"version": 1, "request_id": request_id or str(uuid.uuid4()), "method": method, "params": params or {}}
            status, reply = http(origin, context, "/v1/rpc", "POST", request, device["token"])
            assert status == 200 and reply["request_id"] == request["request_id"]
            if "error" in reply:
                raise RuntimeError(method + ": " + reply["error"]["code"])
            return reply["result"]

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
        choose(high, "effort", "low", "THREAD_BUSY")

        def pending():
            snapshot = paired("thread.snapshot", scope)
            return snapshot if snapshot["pending_approvals"] else None
        snapshot = until(pending)
        assert snapshot["activity"]["phase"] == "waiting_for_approval"
        target, = paired("instance.list", {"include_sessions": True})["targets"]
        summary, = target["threads"]
        assert summary["thread_id"] == thread_id and summary["approval_count"] == 1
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
        until(lambda: paired("thread.snapshot", scope)["status"] == "Idle")
        until(lambda: {row["kind"] for row in paired("notifications.inbox")["events"]} == {"completed", "approval"})
        mobile = paired("thread.snapshot", scope)
        desktop = rpc(endpoint, "thread.snapshot", scope)
        for key in ("instance_id", "epoch", "thread_id", "last_sequence", "entries_markdown", "pending_approvals"):
            assert mobile[key] == desktop[key], key
        assert mobile["pending_approvals"] == []
        assert paired("thread.list")["threads"][0]["approval_count"] == 0
        entries = mobile["entries_markdown"]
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
