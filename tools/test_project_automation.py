#!/usr/bin/env python3
"""Drive the real manager, patched editor and paired gateway with disposable ACP projects."""
import json
from http.server import ThreadingHTTPServer
import threading
import deterministic_model_fixture as model
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import time
from unittest.mock import patch
import uuid

from test_acp_project_targets import command, desktop, manager, running, start_agent, until, xdo
from test_gateway_status import setup
from test_gateway_transport import http


def manage(*args, success=True):
    process = subprocess.run([sys.executable, manager.__file__, *args], capture_output=True,
                             timeout=20, text=True)
    assert (process.returncode == 0) == success, process.stderr
    return process.stdout


def native_first_message(root, data, overview):
    primary = Path(data["project_root"])
    profile = root / "native"
    config = profile / "config"
    config.mkdir(parents=True)
    model.FIXTURE_ROOT = primary
    server = ThreadingHTTPServer(("127.0.0.1", 0), model.Handler)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        manage("share-new", "default")
        (config / "settings.json").write_text(json.dumps({
            "zedlink": {"enabled": True, "state_directory": data["state_dir"],
                        "project_root": str(primary), "start_gateway_on_launch": False},
            "session": {"trust_all_worktrees": True},
            "agent": {"default_model": {"provider": "openai", "model": "zedlink-fixture"},
                      "tool_permissions": {"default": "confirm"}},
            "language_models": {"openai": {"api_url": f"http://127.0.0.1:{server.server_port}/v1",
                "available_models": [{"name": "zedlink-fixture", "max_tokens": 131072,
                                      "max_output_tokens": 2048, "capabilities": {"chat_completions": True}}]}}
        }))
        (config / "keymap.json").write_text(json.dumps([
            {"context": "Workspace", "bindings": {"ctrl-alt-u": "agent::NewThread"}}
        ]))
        env = {key: value for key, value in os.environ.items() if not key.startswith("ZEDLINK_PROBE_")}
        env["OPENAI_API_KEY"] = "disposable-fixture"
        with running([manager.ZED, "--user-data-dir", profile, primary], env=env):
            until(lambda: overview()["default"]["available"])
            window = until(lambda: subprocess.run(["xdotool", "search", "--onlyvisible", "--name", primary.name],
                           capture_output=True, text=True).stdout.strip().splitlines())
            handle, = window
            xdo("windowfocus", "--sync", handle)
            time.sleep(1)
            xdo("key", "Escape")
            time.sleep(1)
            xdo("key", "ctrl+alt+u")
            time.sleep(2)
            assert overview()["default"]["threads"] == []
            command(handle, "ZEDLINK_FIXTURE_STREAM")
            until(lambda: model.COUNTERS["stream"] == 1, timeout=12)
            rows = until(lambda: overview()["default"].get("threads"), timeout=8)
            assert len(rows) == 1 and rows[0]["agent"]["kind"] == "zed"
            until(lambda: overview()["default"]["threads"][0]["status"] == "Idle", timeout=9)
            assert model.COUNTERS["stream"] == 1
            print("PASS native Agent first prompt appeared through the original pairing with one fixture model call")
    finally:
        server.shutdown()
        server.server_close()
        worker.join()


def exercise(root):
    data = setup(root)
    route = manager.primary_route(data)
    context = ssl.create_default_context(cafile=route["cert"])
    primary = Path(data["project_root"])
    other = root / "additional"
    other.mkdir()
    state = Path(data["state_dir"])
    try:
        with desktop(root / "first", primary, data, auto_start=True):
            until(lambda: manager.local_gateway_status(state)[0] == "online", timeout=25)
            print("PASS editor launch started the disposable gateway automatically")
            code = manager.admin(state, "pair-short-code")["code"]
            status, device = http(route["url"], context, "/v1/pair", "POST",
                                  {"code": code, "device_name": "Automation fixture"})
            assert status == 200
            socket_stamp = (state / "gateway/admin.sock").stat().st_ctime_ns

            def overview():
                request = {"version": 1, "request_id": str(uuid.uuid4()), "method": "instance.list",
                           "params": {"include_sessions": True}}
                status, reply = http(route["url"], context, "/v1/rpc", "POST", request, device["token"])
                assert status == 200 and reply["request_id"] == request["request_id"]
                return {item["target_id"]: item for item in reply["result"]["targets"]}

            first = start_agent(root / "first", primary)
            assert overview()["default"]["threads"] == []
            command(first, "/remote-control")
            original = overview()["default"]
            assert len(original["threads"]) == 1
            with desktop(root / "second", other, data):
                start_agent(root / "second", other)
                assert list(overview()) == ["default"]
                assert set(json.loads(manage("status-json"))["open_projects"]) == {str(primary), str(other)}
                manage("discovery-off")
                assert json.loads(manage("status-json"))["open_projects"] == []
                manage("discovery-on")
                assert list(overview()) == ["default"]
                print("PASS local discovery across two processes, discovery off and unapproved folder absent from paired list")
                manage("add-project", other)
                target = manager.read_config()["targets"][1]["id"]
                until(lambda: overview().get(target, {}).get("available"), timeout=9)
                assert overview()[target]["threads"] == []
                manage("share-new", target)
                time.sleep(2.3)
                assert overview()[target]["threads"] == []
                print("PASS live approval automatically connected the open project, existing ACP stayed private")
            until(lambda: not overview()[target]["available"])
            assert json.loads(manage("status-json"))["open_projects"] == [str(primary)]
            with desktop(root / "third", other, data):
                window = start_agent(root / "third", other)
                assert not overview()[target]["threads"]
                (root / "third" / "finish-turn").touch()
                command(window, "Hello automation fixture")
                shared = until(lambda: overview()[target].get("threads"), timeout=8)
                assert len(shared) == 1 and shared[0]["thread_id"] == "shared-fixture-id"
                command(window, "/remote-control")
                time.sleep(2.4)
                assert overview()[target]["threads"] == []
                command(window, "/remote-control")
                assert len(overview()[target]["threads"]) == 1
                manage("exclude-project", target)
                until(lambda: not overview()[target]["available"], timeout=9)
                manage("share-new", target, success=False)
                manage("include-project", target)
                until(lambda: overview()[target]["available"], timeout=9)
                assert overview()[target]["threads"] == []
                assert manager.read_automation(state)["share_new"] == []
                print("PASS opt-in sharing, manual stop, exclusion and private reconnection")
                manage("reconnect-off")
            with desktop(root / "fourth", other, data):
                start_agent(root / "fourth", other)
                assert not overview()[target]["available"]
                manage("reconnect-on")
                until(lambda: overview()[target]["available"], timeout=9)
                assert not overview()[target]["threads"]
                manage("remove-project", target)
                assert list(overview()) == ["default"]
                assert overview()["default"]["epoch"] == original["epoch"]
                assert overview()["default"]["threads"] == original["threads"]
                assert socket_stamp == (state / "gateway/admin.sock").stat().st_ctime_ns
                print("PASS reconnect preference and live removal preserved default session, pairing and gateway")
        native_first_message(root, data, overview)
    finally:
        manage("stop-gateway")


if __name__ == "__main__":
    if os.environ.get("ZEDLINK_ISOLATED_XVFB") != "1":
        sys.exit("Run only on an isolated xvfb-run display with ZEDLINK_ISOLATED_XVFB=1")
    with tempfile.TemporaryDirectory(prefix="zauto-") as folder, patch.dict(os.environ):
        for key in list(os.environ):
            if key.startswith(("ZEDLINK_APNS_", "ZEDLINK_FCM_")):
                del os.environ[key]
        exercise(Path(folder))
