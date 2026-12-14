#!/usr/bin/env python3
"""Drive two isolated patched Zed windows and scripted ACP agents on Xvfb."""
import json
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import time
import uuid
from unittest.mock import patch

import zedlink_manager as manager
from test_acp_chat_review import agent_config, running
from test_native_agent_smoke import until
from test_native_fixture import rpc
from test_zed_settings import configuration


def peer(profile):
    def emit(**fields):
        print(json.dumps({"jsonrpc": "2.0", **fields}), flush=True)

    model, effort = "quick", "low"
    for line in sys.stdin:
        message = json.loads(line)
        method = message.get("method")
        request_id = message.get("id")
        if method == "initialize":
            emit(id=request_id, result={"protocolVersion": 1, "agentCapabilities": {}})
        elif method == "session/new":
            # Deliberately identical IDs in the two projects.
            result = {"sessionId": "shared-fixture-id"}
            if profile.name == "second":
                result["configOptions"] = agent_config(model, effort)
            emit(id=request_id, result=result)
            (profile / "ready").touch()
        elif method == "session/set_config_option":
            assert profile.name == "second"
            params = message["params"]
            assert params["sessionId"] == "shared-fixture-id"
            if params["configId"] == "engine" and params["value"] in ("quick", "deep"):
                model, effort = params["value"], "low"
            elif params["configId"] == "effort" and params["value"] == "high" and model == "deep":
                effort = "high"
            else:
                emit(id=request_id, error={"code": -32602, "message": "Unavailable"})
                continue
            emit(id=request_id, result={"configOptions": agent_config(model, effort)})
        elif method in ("session/prompt", "session/cancel"):
            with (profile / "calls").open("a") as calls:
                print(method, file=calls)
            # Leave the one test prompt running until the desktop process exits.
        elif request_id is not None:
            emit(id=request_id, error={"code": -32601, "message": "Unsupported fixture method"})


def desktop(profile, project, data):
    config = profile / "config"
    config.mkdir(parents=True)
    agent = "zedlink-fixture"
    (config / "settings.json").write_text(json.dumps({
        "zedlink": {"enabled": True, "state_directory": data["state_dir"],
                    "project_root": data["project_root"], "start_gateway_on_launch": False},
        "session": {"trust_all_worktrees": True},
        "agent_servers": {agent: {"type": "custom", "command": sys.executable,
                                  "args": [str(Path(__file__).resolve()), "--peer", str(profile)]}},
    }))
    (config / "keymap.json").write_text(json.dumps([
        {"context": "Workspace", "bindings": {"ctrl-alt-u": ["agent::NewExternalAgentThread", {"agent": agent}]}}
    ]))
    env = {key: value for key, value in os.environ.items() if not key.startswith("ZEDLINK_PROBE_")}
    return running([manager.ZED, "--user-data-dir", profile, project], env=env)


def xdo(*arguments):
    subprocess.run(["xdotool", *arguments], check=True)


def start_agent(profile, project):
    def find_window():
        result = subprocess.run(["xdotool", "search", "--onlyvisible", "--name", project.name],
                                capture_output=True, text=True)
        return result.stdout.strip().splitlines() if result.returncode == 0 else None
    window, = until(find_window)
    xdo("windowfocus", "--sync", window)
    time.sleep(1)
    xdo("key", "Escape")
    time.sleep(1)
    xdo("key", "ctrl+alt+u")

    until((profile / "ready").exists, timeout=10)
    time.sleep(0.5)
    return window


def command(window, draft, key="Return"):
    xdo("windowfocus", "--sync", window)
    xdo("type", "--delay", "30", draft)
    time.sleep(0.4)
    xdo("key", key)
    time.sleep(0.5)


def browser_switch(origin, gateway_state, gateway_id, other_id, start_turns):
    from selenium import webdriver
    from selenium.webdriver.common.by import By
    from selenium.webdriver.firefox.options import Options
    from selenium.webdriver.firefox.service import Service
    from selenium.webdriver.support.ui import WebDriverWait
    from test_gateway_transport import admin

    options = Options()
    options.add_argument("-headless")
    options.accept_insecure_certs = True  # Only for this disposable localhost certificate.
    options.set_preference("network.proxy.type", 0)
    with webdriver.Firefox(service=Service("/usr/bin/geckodriver"), options=options) as browser:
        wait = WebDriverWait(browser, 20)
        browser.set_window_size(1400, 940)
        browser.get(origin + "/#gateway=" + gateway_id)
        wait.until(lambda driver: driver.find_element(By.ID, "gateway-id").text == gateway_id)
        browser.find_element(By.ID, "pair-code").send_keys(admin(gateway_state, "pair-short-code")["code"])
        browser.find_element(By.ID, "pair-button").click()

        def loaded(target, expected):
            wait.until(lambda driver: driver.execute_script(
                "return document.getElementById('target-select').value === arguments[0] && "
                "document.querySelectorAll('.thread-item').length === 2 && "
                "document.querySelector('.thread-item.active') !== null && "
                "document.getElementById('history-loading').classList.contains('hidden') && "
                "document.getElementById('prompt').value === arguments[1]", target, expected))

        def click(selector):
            wait.until(lambda driver: (el := driver.find_element(By.CSS_SELECTOR, selector))
                       and el.is_displayed() and el.is_enabled() and el).click()

        def selected(model, effort):
            wait.until(lambda driver: driver.execute_script(
                "return document.getElementById('quick-model').textContent === arguments[0] && document.getElementById('quick-level').textContent === arguments[1] && !document.getElementById('refresh-options').disabled",
                model, effort))

        loaded("default", "")
        browser.find_element(By.ID, "prompt").send_keys("First workspace draft")
        click("#open-monitor")
        wait.until(lambda driver: len(driver.find_elements(By.CLASS_NAME, "monitor-session")) == 2)
        click(".monitor-session:not([aria-current])")
        loaded(other_id, "")
        selected("Quick", "Low")
        browser.find_element(By.ID, "prompt").send_keys("Second workspace draft")
        click("#quick-settings")
        assert not browser.find_elements(By.CSS_SELECTOR, "[data-choice=ask], [data-choice=high]")
        click(".browse-models")
        browser.find_element(By.ID, "model-query").send_keys("deep")
        assert not browser.find_elements(By.CSS_SELECTOR, "[data-choice=quick]")
        click("[data-choice=deep]")
        selected("Deep", "Low")
        click("[data-choice=high]")
        selected("Deep", "High")
        click("#settings-back")
        loaded(other_id, "Second workspace draft")
        browser.set_window_size(440, 850)
        click("#back-sessions")
        click("#tab-monitor")
        click(".monitor-session:not([aria-current])")
        loaded("default", "First workspace draft")
        selected("Agent settings", "")
        click("#back-sessions")
        click(".thread-item:not(.active)")
        loaded(other_id, "Second workspace draft")
        selected("Deep", "High")
        click("#quick-settings")
        click(".browse-models")
        click("[data-choice=quick]")
        selected("Quick", "Low")
        assert not browser.find_elements(By.CSS_SELECTOR, "[data-choice=high]")
        click("#tab-chat")
        loaded(other_id, "Second workspace draft")
        click("#back-sessions")
        click("#tab-monitor")
        click("[data-status=running]")
        wait.until(lambda driver: "No sessions running" in driver.find_element(By.ID, "monitor-grid").text)
        receipt = start_turns()
        wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, '.monitor-session[data-activity=running]')) == 2)
        click(".monitor-session[aria-current]")
        click("#quick-settings")
        wait.until(lambda driver: not driver.find_element(By.CSS_SELECTOR, "[data-choice=low]").is_enabled())
        print("PASS paired Firefox desktop and mobile model selection, effort refresh, scoped drafts and two concurrent running sessions")
        browser.get(origin + "/?target=removed-workspace")
        wait.until(lambda driver: "Saved workspace removed" in driver.find_element(By.ID, "notice").get_attribute("textContent"))
        assert not browser.find_elements(By.CSS_SELECTOR, ".thread-item.active")
        print("PASS Firefox paired workspace switching, draft isolation and removed workspace recovery")
        return receipt


def exercise(root):
    from test_connection_routes import free_port, generate_certificate
    from test_gateway_transport import admin, http
    data = manager.validate(configuration(root))
    primary = Path(data["project_root"])
    second = root / "another-folder"
    second.mkdir()
    first_profile, second_profile = root / "first", root / "second"
    for project in (primary, second):
        subprocess.run(["git", "init", "-q", project], check=True)
    state = Path(data["state_dir"])
    cert, key = generate_certificate(root)
    port = free_port()
    origin = f"https://localhost:{port}"
    data["routes"][0].update(bind=f"127.0.0.1:{port}", url=origin, cert=str(cert), key=str(key))
    with patch.object(manager, "config_path", return_value=root / "manager/config.json"):
        manager.add_project(data, str(second))
        data = manager.validate(manager.read_config())
    first, other = data["targets"]
    assert first["id"] == "default" and other["project_root"] == str(second)
    listeners = manager.write_listener_file(data)
    manifest = manager.write_target_file(data)
    assert manifest.stat().st_mode & 0o077 == 0
    assert Path(other["probe"]).parent.stat().st_mode & 0o077 == 0
    print("Starting first editor")
    with desktop(first_profile, primary, data):
        until(Path(first["probe"]).exists)
        window = start_agent(first_profile, primary)
        assert not rpc(first["probe"], "thread.list", {})["threads"]
        command(window, "/remo")
        until(lambda: rpc(first["probe"], "thread.list", {})["threads"], timeout=6)
        print("First desktop ACP thread exposed")
        with desktop(second_profile, second, data):
            window = start_agent(second_profile, second)
            assert not Path(other["probe"]).exists()
            contents = manifest.read_text()
            manifest.write_text(json.dumps({"version": 1, "targets": [first]}))
            command(window, "/remote control")
            assert not Path(other["probe"]).exists()
            assert not (second_profile / "calls").exists()
            manifest.write_text(contents)
            manifest.chmod(0o644)
            command(window, "/remote-control")
            assert not Path(other["probe"]).exists()
            assert not (second_profile / "calls").exists()
            manifest.chmod(0o600)
            command(window, "/remote-control")
            until(Path(other["probe"]).exists, timeout=6)
            print("Second desktop ACP thread exposed")
            gateway_env = {k: v for k, v in os.environ.items() if not k.startswith(("ZEDLINK_APNS_", "ZEDLINK_FCM_"))}
            with running([manager.GATEWAY, "serve-targets", listeners, manifest, state / "gateway"], env=gateway_env):
                until((state / "gateway/admin.sock").exists)
                code = admin(state / "gateway", "pair-short-code")["code"]
                context = ssl.create_default_context(cafile=str(cert))
                status, device = http(origin, context, "/v1/pair", "POST",
                                      {"code": code, "device_name": "Two project fixture"})
                assert status == 200

                def paired(target, method, params=None, identifier=None):
                    request = {"version": 1, "request_id": identifier or str(uuid.uuid4()),
                               "method": method, "params": params or {}, "target_id": target["id"]}
                    status, reply = http(origin, context, "/v1/rpc", "POST", request, device["token"])
                    assert status == 200 and reply["request_id"] == request["request_id"]
                    return reply

                def scope(target):
                    result = paired(target, "thread.list")["result"]
                    thread, = result["threads"]
                    assert thread["agent"]["kind"] == "external_acp"
                    assert thread["thread_id"] == "shared-fixture-id"
                    return {"instance_id": result["instance_id"], "epoch": result["epoch"],
                            "thread_id": thread["thread_id"]}

                def overview():
                    return paired(first, "instance.list", {"include_sessions": True})["result"]["targets"]

                one, two = scope(first), scope(other)
                assert [item["target_id"] for item in overview()] == [first["id"], other["id"]]
                for item in overview():
                    row, = item["threads"]
                    assert row["approval_count"] == row["input_count"] == 0
                    assert "entries_markdown" not in row and "agent_error" not in row
                assert admin(state / "gateway", "access", device["device_id"], "view")["read_only"]
                assert scope(first) == one
                assert "thread.send" not in paired(first, "instance.info")["result"]["capabilities"]
                assert not paired(first, "thread.settings", one)["result"]["selectors"]
                for action in ("thread.send", "thread.settings.update", "thread.unexpose", "approval.respond", "terminal.input", "clipboard.read"):
                    request = {"version": 1, "request_id": str(uuid.uuid4()), "method": action,
                               "params": two, "target_id": other["id"]}
                    status, response = http(origin, context, "/v1/rpc", "POST", request, device["token"])
                    assert status == 403 and response["error"] == "DEVICE_READ_ONLY"
                assert admin(state / "gateway", "access", device["device_id"], "control")["updated"]
                status, response = http(origin, context, "/v1/notifications/fcm", "POST",
                                        {"enabled": True, "token": "x" * 64}, device["token"])
                assert status == 503 and response["error"] == "FCM_NOT_CONFIGURED"
                assert one["epoch"] != two["epoch"] and one["instance_id"] != two["instance_id"]
                for key in ("instance_id", "epoch"):
                    stale = {**two, key: one[key]}
                    for method in ("thread.list", "thread.snapshot", "thread.history", "thread.events", "thread.settings"):
                        assert paired(other, method, stale)["error"]["code"] == "INSTANCE_UNAVAILABLE"
                assert paired(other, "thread.send", {**one, "text": "Wrong target"})["error"]["code"] == "INSTANCE_UNAVAILABLE"
                assert not (second_profile / "calls").exists()
                send = {**two, "text": "Wait for the fixture"}
                identifier = str(uuid.uuid4())
                def start_turns():
                    assert paired(first, "thread.snapshot", one)["result"]["status"] == "Idle"
                    assert not (first_profile / "calls").exists()
                    assert not paired(first, "thread.settings", one)["result"]["selectors"]
                    assert paired(other, "thread.settings", two)["result"]["selectors"][0]["current"] == "quick"
                    assert "result" in paired(first, "thread.send", {**one, "text": "Monitor fixture"})
                    return paired(other, "thread.send", send, identifier)

                receipt = browser_switch(origin, state / "gateway", device["gateway_id"], other["id"], start_turns)
                assert "result" in receipt and paired(other, "thread.send", send, identifier) == receipt
                until((second_profile / "calls").exists)
                row, = overview()[1]["threads"]
                assert row["status"] == "Generating" and row["last_activity_ms"] > 0
                cursor = row["last_sequence"]
                command(window, "/remote control", "ctrl+shift+Return")
                assert overview()[1]["threads"] == []
                assert not paired(other, "thread.list")["result"]["threads"]
                assert paired(other, "thread.snapshot", two)["error"]["code"] == "THREAD_NOT_EXPOSED"
                assert scope(first) == one
                command(window, "/remote-control")
                assert scope(other) == two
                assert paired(other, "thread.events", {**two, "after_sequence": cursor})["error"]["code"] == "RESYNC_REQUIRED"
                assert paired(other, "thread.send", send, identifier) == receipt
                snapshot = paired(other, "thread.snapshot", two)["result"]
                assert paired(other, "thread.unexpose", two)["result"]["outcome"] == "unexposed"
                assert overview()[1]["threads"] == []
                command(window, "/remote-control")
                assert paired(other, "thread.events", {**two, "after_sequence": snapshot["last_sequence"]})["error"]["code"] == "RESYNC_REQUIRED"
                assert snapshot["status"] == "Generating"
                assert paired(first, "thread.snapshot", one)["result"]["status"] == "Generating"
                assert (second_profile / "calls").read_text().splitlines() == ["session/prompt"]
                assert (first_profile / "calls").read_text().splitlines() == ["session/prompt"]
                print("PASS two desktop ACP threads, target isolation, paired TLS, retry, hide and reshare during a turn")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--peer":
        peer(Path(sys.argv[2]))
    elif os.environ.get("ZEDLINK_ISOLATED_XVFB") == "1":
        with tempfile.TemporaryDirectory(prefix="zp") as folder:
            exercise(Path(folder))
    else:
        sys.exit("Run only on an isolated xvfb-run display with ZEDLINK_ISOLATED_XVFB=1")
