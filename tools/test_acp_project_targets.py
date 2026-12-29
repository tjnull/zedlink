#!/usr/bin/env python3
"""Drive two isolated patched Zed windows and scripted ACP agents on Xvfb."""
import base64
import json
import os
from pathlib import Path
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zlib
from unittest.mock import patch

import zedlink_manager as manager
from test_acp_chat_review import agent_config, running
from test_native_agent_smoke import until
from test_native_fixture import rpc
from test_zed_settings import configuration


def sample_png():
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    size = struct.pack(">IIBBBBB", 640, 320, 8, 2, 0, 0, 0)
    pixels = (b"\0" + b"\x30\x60\xa0" * 640) * 320
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", size) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def peer(profile):
    def emit(**fields):
        print(json.dumps({"jsonrpc": "2.0", **fields}), flush=True)

    def finish_on_signal(prompt_id):
        until((profile / "finish-turn").exists, timeout=300)
        emit(id=prompt_id, result={"stopReason": "end_turn"})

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
            if method == "session/prompt" and profile.name == "second":
                image = {"type": "image", "mimeType": "image/png", "data": base64.b64encode(sample_png()).decode()}
                for update in [
                    {"sessionUpdate": "agent_message_chunk", "content": image},
                    {"sessionUpdate": "tool_call", "toolCallId": "picture", "kind": "read",
                     "status": "completed", "title": "Screenshot", "content": [{"type": "content", "content": image}]},
                ]:
                    emit(method="session/update", params={"sessionId": "shared-fixture-id", "update": update})
            if method == "session/prompt":
                threading.Thread(target=finish_on_signal, args=(request_id,), daemon=True).start()
        elif request_id is not None:
            emit(id=request_id, error={"code": -32601, "message": "Unsupported fixture method"})


def desktop(profile, project, data, *, auto_start=False):
    config = profile / "config"
    config.mkdir(parents=True)
    agent = "zedlink-fixture"
    (config / "settings.json").write_text(json.dumps({
        "zedlink": {"enabled": True, "state_directory": data["state_dir"],
                    "project_root": data["project_root"], "start_gateway_on_launch": auto_start,
                    "manager_path": str(Path(manager.__file__).resolve()),
                    "allow_project_context": profile.name == "second"},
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


def browser_switch(origin, gateway_state, gateway_id, other_id, start_turns, completions=None):
    from selenium import webdriver
    from selenium.webdriver.common.action_chains import ActionChains
    from selenium.webdriver.common.by import By
    from selenium.webdriver.firefox.options import Options
    from selenium.webdriver.firefox.service import Service
    from selenium.webdriver.support.ui import WebDriverWait
    from test_gateway_transport import admin

    options = Options()
    options.add_argument("-headless")
    options.accept_insecure_certs = True  # Only for this disposable localhost certificate.
    download = gateway_state.parent / "downloads"
    download.mkdir(exist_ok=True)
    options.set_preference("browser.download.folderList", 2)
    options.set_preference("browser.download.dir", str(download))
    options.set_preference("browser.download.alwaysOpenPanel", False)
    options.set_preference("browser.helperApps.neverAsk.saveToDisk", "image/png")
    options.set_preference("network.proxy.type", 0)
    with webdriver.Firefox(service=Service("/usr/bin/geckodriver"), options=options) as browser:
        wait = WebDriverWait(browser, 20)
        browser.set_window_size(1400, 940)
        browser.get(origin + "/#gateway=" + gateway_id)
        wait.until(lambda driver: driver.find_element(By.ID, "gateway-id").text == gateway_id)
        browser.find_element(By.ID, "pair-code").send_keys(admin(gateway_state, "pair-short-code")["code"])
        browser.find_element(By.ID, "pair-button").click()

        wait.until(lambda driver: driver.find_elements(By.ID, "home-chat"))
        machine = socket.gethostname().split(".")[0][:64] + " · Linux"
        wait.until(lambda driver: driver.execute_script(
            "return document.querySelector('.wh-resources')?.textContent.includes(arguments[0])", machine))
        print("PASS gateway home reports the paired desktop name and Linux")
        browser.find_element(By.ID, "home-chat").click()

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
        if completions:
            click("#open-monitor")
            click("#activity-open")
            wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, ".activity-event[data-unread=true]")) == 2)
            search = browser.find_element(By.ID, "activity-search")
            search.send_keys("absent keyword")
            wait.until(lambda driver: not driver.find_elements(By.CLASS_NAME, "activity-event"))
            browser.execute_script("arguments[0].value='completed'; arguments[0].dispatchEvent(new Event('input'))", search)
            click("#activity-options summary")
            click("#activity-important")
            click("#activity-form button")
            wait.until(lambda driver: not driver.find_element(By.ID, "activity-options").get_attribute("open"))
            other = completions[other_id]["id"]
            click(f'.activity-event[data-event="{other}"]')
            loaded(other_id, "")
            click("#open-monitor")
            click("#activity-open")
            try:
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, f'.activity-event[data-event="{other}"][data-unread=false]'))
            except Exception:
                print("Inbox state", browser.execute_script("""
                    return {visible: !document.getElementById('activity-panel').hidden,
                        rows: document.querySelectorAll('.activity-event').length,
                        unread: document.querySelectorAll('.activity-event[data-unread=true]').length,
                        status: !!document.getElementById('activity-status').textContent,
                        notice: !!document.getElementById('notice').textContent};
                """))
                raise
            assert len(browser.find_elements(By.CSS_SELECTOR, ".activity-event[data-unread=true]")) == 1
            click("#activity-options summary")
            assert browser.find_element(By.ID, "activity-important").is_selected()
            browser.get(origin + "/?event=" + "0" * 64)
            wait.until(lambda driver: "expired" in driver.find_element(By.ID, "notice").get_attribute("textContent"))
            assert not browser.find_elements(By.CSS_SELECTOR, ".thread-item.active")
            browser.get(origin + "/?event=" + completions["default"]["id"])
            loaded("default", "")
            print("PASS browser activity search, preferences, exact project routing, expired event rejection and read receipt")
            return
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
        click("#tab-chat")

        def image_visible(save=False):
            wait.until(lambda driver: driver.execute_script(
                "return document.querySelector('#viewer-photo').naturalWidth === 640 && "
                "!document.querySelector('#viewer-photo').hidden"))
            assert browser.find_element(By.ID, "viewer-save").get_attribute("href").startswith("blob:")
            if save:
                click("#viewer-save")
                saved = download / "zedlink-image.png"
                wait.until(lambda _: saved.exists() and saved.read_bytes() == sample_png())
            click("#viewer-in")
            assert browser.find_element(By.ID, "viewer-fit").text == "200%"
            stage = browser.find_element(By.ID, "viewer-stage")
            before = stage.get_property("scrollLeft")
            ActionChains(browser).move_to_element(stage).click_and_hold().move_by_offset(-45, 0).release().perform()
            wait.until(lambda _: stage.get_property("scrollLeft") > before)
            click("#image-viewer [data-dismiss]")

        wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, ".entry-images button")) == 3)
        for tile in browser.find_elements(By.CSS_SELECTOR, ".entry-images button"):
            browser.execute_script("arguments[0].scrollIntoView({block:'center'})", tile)
            wait.until(lambda driver: driver.execute_script(
                "return arguments[0].querySelector('img')?.naturalWidth === 384", tile))
        click(".entry-images button")
        image_visible(save=True)
        click("#show-actions")
        click("#action-images")
        wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, "#gallery-grid img")) == 3)
        click("#gallery-grid button")
        image_visible()
        click("#image-gallery [data-dismiss]")
        browser.set_window_size(1400, 940)
        click(".entry-images button")
        image_visible()
        click("#show-actions")
        click("#action-file")
        click('.context-row[data-path="screen.png"]')
        image_visible()
        print("PASS desktop and mobile Firefox image thumbnails, gallery, zoom, drag, exact downloaded bytes and project image")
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
    (second / "screen.png").write_bytes(sample_png())
    generated = "assets/screenshots/Generated preview.png"
    (second / generated).parent.mkdir(parents=True)
    (second / generated).write_bytes(sample_png())
    (second / ".gitignore").write_text("/private-output/\n")
    (second / "private-output").mkdir()
    (second / "private-output/screen.png").write_bytes(sample_png())
    (second / ".hidden.png").write_bytes(sample_png())
    (second / "link.png").symlink_to("screen.png")
    (second / "oversize.png").write_bytes(b"x" * 2097153)
    (second / "invalid.png").write_text("<svg/>")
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
    contents = manifest.read_text()
    manifest.write_text(json.dumps({"version": 1, "targets": [first]}))
    print("Starting the additional project before the default editor")
    with desktop(second_profile, second, data):
        second_window = start_agent(second_profile, second)
        assert not Path(first["probe"]).exists(), "Another project claimed the default bridge"
        with desktop(first_profile, primary, data):
            until(Path(first["probe"]).exists)
            window = start_agent(first_profile, primary)
            assert not rpc(first["probe"], "thread.list", {})["threads"]
            command(window, "/remo")
            until(lambda: rpc(first["probe"], "thread.list", {})["threads"], timeout=6)
            print("PASS default window owns the default bridge regardless of launch order")
            window = second_window
            assert not Path(other["probe"]).exists()
            command(window, "/remote control")
            assert not Path(other["probe"]).exists()
            assert not (second_profile / "calls").exists()
            manifest.chmod(0o644)
            manifest.write_text(contents)
            command(window, "/remote-control")
            assert not Path(other["probe"]).exists()
            assert not (second_profile / "calls").exists()
            manifest.chmod(0o600)
            command(window, "/remote-control")
            until(Path(other["probe"]).exists, timeout=6)
            print("Second desktop ACP thread exposed")
            gateway_env = {k: v for k, v in os.environ.items() if not k.startswith(("ZEDLINK_APNS_", "ZEDLINK_FCM_"))}
            gateway_command = [manager.GATEWAY, "serve-targets", listeners, manifest, state / "gateway"]
            with running(gateway_command, env=gateway_env) as gateway:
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
                    assert thread["last_activity_ms"] > 0
                    assert thread["thread_id"] == "shared-fixture-id"
                    return {"instance_id": result["instance_id"], "epoch": result["epoch"],
                            "thread_id": thread["thread_id"]}

                def overview():
                    return paired(first, "instance.list", {"include_sessions": True})["result"]["targets"]

                one, two = scope(first), scope(other)
                assert "project.image" not in paired(first, "instance.info")["result"]["capabilities"]
                assert paired(first, "project.image", {**one, "path": "screen.png"})["error"]["code"] == "UNSUPPORTED_CAPABILITY"
                assert [item["target_id"] for item in overview()] == [first["id"], other["id"]]
                for item in overview():
                    assert item["desktop_os"] == sys.platform
                    assert item["desktop_name"] == socket.gethostname().split(".")[0][:64]
                    assert item["remote_workspace"] is False
                    row, = item["threads"]
                    assert row["approval_count"] == row["input_count"] == 0
                    assert "entries_markdown" not in row and "agent_error" not in row
                assert admin(state / "gateway", "access", device["device_id"], "view")["read_only"]
                assert scope(first) == one
                assert "thread.send" not in paired(first, "instance.info")["result"]["capabilities"]
                assert not paired(first, "thread.settings", one)["result"]["selectors"]
                for action in ("project.image", "thread.send", "thread.settings.update", "thread.unexpose", "approval.respond", "terminal.input", "clipboard.read"):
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
                send = {**two, "text": "Wait for the fixture", "uploads": [
                    {"name": "fixture.png", "mime_type": "image/png", "data": base64.b64encode(sample_png()).decode()}
                ]}
                identifier = str(uuid.uuid4())
                image_request = {}

                def check_images():
                    def page():
                        result = paired(other, "thread.snapshot", two)["result"]
                        return result if sum(bool(row.get("image_ids")) for row in result["entries_meta"]) == 3 else None
                    result = until(page)
                    assert base64.b64encode(sample_png()).decode() not in json.dumps(result)
                    history = paired(other, "thread.history", two)["result"]
                    assert history["entries_meta"] == result["entries_meta"]
                    assert {row["kind"] for row in result["entries_meta"] if row.get("image_ids")} == {"user", "assistant", "tool"}
                    for index, row in enumerate(result["entries_meta"], result["entry_start_index"]):
                        if row.get("image_ids"):
                            image_request.update(two, entry_index=index, image_id=row["image_ids"][0])
                            full = paired(other, "thread.image", image_request)["result"]
                            assert base64.b64decode(full["data"]) == sample_png()
                            thumb = paired(other, "thread.image", {**image_request, "thumbnail": True})["result"]
                            assert struct.unpack(">II", base64.b64decode(thumb["data"])[16:24]) == (384, 192)
                    assert paired(first, "thread.image", image_request)["error"]["code"] == "INSTANCE_UNAVAILABLE"
                    assert paired(other, "thread.image", {**image_request, "image_id": "0"})["error"]["code"] == "RESYNC_REQUIRED"
                    assert paired(first, "thread.image", {**image_request, **one})["error"]["code"] == "RESYNC_REQUIRED"
                    assert admin(state / "gateway", "access", device["device_id"], "view")["read_only"]
                    assert paired(other, "thread.image", image_request)["result"]["mime_type"] == "image/png"
                    assert admin(state / "gateway", "access", device["device_id"], "control")["updated"]
                    project = paired(other, "project.image", {**two, "path": "screen.png"})["result"]
                    assert base64.b64decode(project["data"]) == sample_png()
                    linked = paired(other, "project.image", {**two, "path": generated})["result"]
                    assert base64.b64decode(linked["data"]) == sample_png()
                    for name in ["private-output/screen.png", ".hidden.png", "../screen.png", "link.png",
                                 "invalid.png", "oversize.png"]:
                        assert "error" in paired(other, "project.image", {**two, "path": name})
                    print("PASS paired image bytes, thumbnails, history, project files and stale image rejection")

                def start_turns():
                    assert paired(first, "thread.snapshot", one)["result"]["status"] == "Idle"
                    assert not (first_profile / "calls").exists()
                    assert not paired(first, "thread.settings", one)["result"]["selectors"]
                    assert paired(other, "thread.settings", two)["result"]["selectors"][0]["current"] == "quick"
                    assert "result" in paired(first, "thread.send", {**one, "text": "Monitor fixture"})
                    response = paired(other, "thread.send", send, identifier)
                    check_images()
                    return response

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
                assert paired(other, "thread.image", image_request)["error"]["code"] == "THREAD_NOT_EXPOSED"
                assert paired(other, "project.image", {**two, "path": "screen.png"})["error"]["code"] == "THREAD_NOT_EXPOSED"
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

                request = {"version": 1, "request_id": str(uuid.uuid4()), "method": "notifications.inbox", "params": {}}
                assert http(origin, context, "/v1/rpc", "POST", request)[0] == 401

                def inbox():
                    result = paired(first, "notifications.inbox")["result"]
                    assert result["gateway_id"] == device["gateway_id"]
                    assert result["push_enabled"] is False
                    return result["events"]

                inbox()
                for profile in (first_profile, second_profile):
                    (profile / "finish-turn").touch()

                def completed():
                    alerts = inbox()
                    return alerts if {row["target"] for row in alerts if row["kind"] == "completed"} == {first["id"], other["id"]} else None

                alerts = until(completed)
                completions = {row["target"]: row for row in alerts if row["kind"] == "completed"}
                assert len(alerts) == len({row["id"] for row in alerts}) == 2
                for target, identity in [(first, one), (other, two)]:
                    alert = completions[target["id"]]
                    assert (alert["instance"], alert["epoch"], alert["thread"]) == (
                        identity["instance_id"], identity["epoch"], identity["thread_id"])
                    assert set(alert) == {"id", "kind", "created", "target", "instance", "epoch", "thread"}
                time.sleep(2.2)
                assert inbox() == alerts
                assert admin(state / "gateway", "access", device["device_id"], "view")["read_only"]
                assert inbox() == alerts
                assert admin(state / "gateway", "access", device["device_id"], "control")["updated"]
                prefs = {"attention_only": False, "quiet_start": 0, "quiet_end": 0,
                         "muted": [[other["id"], "thread", two["thread_id"]]]}
                first_read = [completions[first["id"]]["id"]]
                assert paired(first, "notifications.update", {"read": first_read, "preferences": prefs})["result"]["updated"]
                result = paired(first, "notifications.inbox")["result"]
                assert result["read"] == first_read and result["preferences"] == prefs
                assert result["silenced"] == [completions[other["id"]]["id"]]
                assert result["supports_snooze"]
                now = int(time.time())
                paused = dict(prefs, snooze=[now, now + 900])
                assert paired(first, "notifications.update", {"preferences": paused})["result"]["updated"]
                paused_result = paired(first, "notifications.inbox")["result"]
                assert paused_result["preferences"] == paused
                assert set(paused_result["silenced"]) == {row["id"] for row in paused_result["events"]}
                assert paired(first, "notifications.update", {"preferences": prefs})["result"]["updated"]
                assert paired(first, "notifications.inbox")["result"]["silenced"] == result["silenced"]
                print("PASS: temporary snooze and resume preserve workspace mutes and inbox history")
                def restrict_to_first():
                    assert admin(state / "gateway", "device-policy", device["device_id"],
                                 "only:" + first["id"], "never")["updated"]

                restrict_to_first()
                metric_request = dict(version=1, request_id=str(uuid.uuid4()), method="machine.metrics", params={})
                assert http(origin, context, "/v1/rpc", "POST", metric_request, device["token"])[0] == 403
                assert http(origin, context, "/v1/rpc", "POST", dict(metric_request, target_id=first["id"]), device["token"])[0] == 403
                print("PASS project-restricted devices cannot read host-wide benchmark counters")
                scoped = paired(first, "notifications.inbox")["result"]
                assert scoped["events"] == [completions[first["id"]]]
                assert scoped["read"] == first_read and scoped["silenced"] == []
                assert scoped["preferences"] == dict(prefs, muted=[])
                forbidden = dict(request, method="notifications.update", params={"preferences": prefs})
                assert http(origin, context, "/v1/rpc", "POST", forbidden, device["token"])[0] == 400
                assert paired(first, "notifications.update", {"preferences": scoped["preferences"]})["result"]["updated"]
                assert admin(state / "gateway", "device-policy", device["device_id"], "all", "never")["updated"]
                restored = paired(first, "notifications.inbox")["result"]
                assert restored["preferences"] == prefs and restored["events"] == alerts
                print("PASS scoped device sees only its project and preserves hidden notification preferences")
                bad = dict(request, method="notifications.update", params={"preferences": dict(prefs, quiet_start=24)})
                assert http(origin, context, "/v1/rpc", "POST", bad, device["token"])[0] == 400
                browser_switch(origin, state / "gateway", device["gateway_id"], other["id"], None, completions)
                assert paired(first, "notifications.inbox")["result"]["read"] == first_read
                assert paired(other, "thread.unexpose", two)["result"]["outcome"] == "unexposed"
                until(lambda: inbox() == [completions[first["id"]]])
                print("PASS authenticated multi-project alert inbox, matching native epochs, deduplication and exposure filtering")

                restrict_to_first()
                assert admin(state / "gateway", "shutdown")["stopping"]
                assert gateway.wait(timeout=10) == 0
                exact = [completions[first["id"]]]
                with running(gateway_command, env=gateway_env) as restarted:
                    def gateway_ready():
                        assert restarted.poll() is None, "Disposable gateway exited during restart"
                        try:
                            status, info = http(origin, context, "/v1/gateway")
                            return status == 200 and info["gateway_id"] == device["gateway_id"]
                        except OSError:
                            return False

                    until(gateway_ready)
                    assert [t["target_id"] for t in overview()] == [first["id"]]
                    assert paired(first, "notifications.inbox")["result"]["preferences"] == dict(prefs, muted=[])
                    assert admin(state / "gateway", "device-policy", device["device_id"], "all", "never")["updated"]
                    print("PASS device project limits survived gateway restart")
                    until(lambda: inbox() == exact)
                    time.sleep(2.2)
                    assert inbox() == exact
                    result = paired(first, "notifications.inbox")["result"]
                    assert result["read"] == first_read and result["preferences"] == prefs
                    assert not result["silenced"]
                print("PASS restarting the disposable gateway retained pairings and one visible alert without replay")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--peer":
        peer(Path(sys.argv[2]))
    elif os.environ.get("ZEDLINK_ISOLATED_XVFB") == "1":
        with tempfile.TemporaryDirectory(prefix="zp") as folder:
            exercise(Path(folder))
    else:
        sys.exit("Run only on an isolated xvfb-run display with ZEDLINK_ISOLATED_XVFB=1")
