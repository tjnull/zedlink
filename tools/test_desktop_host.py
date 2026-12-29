"""Exercise a real paired gateway, private desktop host and disposable patched Zed."""
import json
import os
from pathlib import Path
import signal
import ssl
import subprocess
import sys
import tempfile
import time
import uuid
from unittest.mock import patch

import desktop_host
from test_gateway_status import setup, run
from test_gateway_transport import admin, http
from test_gateway_transport import webdriver, FirefoxOptions, FirefoxService, WebDriverWait, By
from test_native_agent_smoke import until
import zedlink_manager as manager


def exercise(root):
    os.environ.update(HOME=str(root), XDG_DATA_HOME=str(root/"share"), XDG_CACHE_HOME=str(root/"cache"))
    data = setup(root)
    state = Path(data["state_dir"])
    base = manager.primary_route(data)["url"]
    context = ssl.create_default_context(cafile=str(root/"cert.pem"))
    db = desktop_host.database(state)
    folder = Path(data["project_root"])
    handle = desktop_host.register(db, "Disposable", "local", folder)
    remote = desktop_host.register(db, "SSH", "ssh", "ssh://example.invalid/workspace")
    (folder/".devcontainer").mkdir()
    (folder/".devcontainer/devcontainer.json").write_text("{}")
    container = desktop_host.register(db, "Container", "container", folder)
    with patch.object(subprocess, "Popen") as spawn:
        for name, key in (("ssh",remote), ("container",container)):
            request = dict(method="desktop.open", params={"id":key}, device="mock", request_id=str(uuid.uuid4()))
            assert desktop_host.dispatch(db,data,request)["outcome"] == "requested"
            argv = spawn.call_args.args[0]
            assert argv[-1] == ("ssh://example.invalid/workspace" if name=="ssh" else str(folder))
            assert ("--dev-container" in argv) == (name == "container")
            assert not spawn.call_args.kwargs.get("shell")
        for kind in desktop_host.SSH_KINDS:
            roots = ["ssh://dev@[::1]:2222/workspace", "ssh://dev@[::1]:2222/project"]
            desktop_host.validate_remote_roots(roots)
            desktop_host.launch(data, kind, roots[0])
            assert spawn.call_args.args[0][-1] == roots[0]
            assert not spawn.call_args.kwargs.get("shell")
        for invalid in (["ssh://dev@host/p", "ssh://dev@other/p"], ["ssh://dev:password@host/p"],
                        ["ssh://-option/p"], ["ssh://host:99999/p"], ["ssh://host/../escape"],
                        ["ssh://host/p", "ssh://host/p"], ["ssh://host/p", "--dev-container"]):
            try:
                desktop_host.validate_remote_roots(invalid)
            except ValueError:
                continue
            raise AssertionError("Invalid SSH catalog entry accepted")
    print("PASS SSH, WSL, VM and container launch arguments with mocked process")
    def control(action):
        subprocess.run([sys.executable, desktop_host.__file__, action],check=True)
    control("enable-login")
    control("disable-login")
    with patch.object(sys, "platform", "darwin"):
        desktop_host.install_login(True)
        desktop_host.install_identity()
        assert (root/"Library/LaunchAgents/dev.zedlink.desktop.plist").exists()
        assert (root/"Applications/ZedLink Desktop.app/Contents/MacOS/zedlink-desktop").is_file()
        desktop_host.install_login(False)
    control("isolate")
    profile = str(state/"desktop-profile")
    data = manager.validate(manager.read_config())
    assert data["zed_user_data_dir"] == profile
    assert manager.has_native_zedlink_settings(data)
    host = None
    def start():
        nonlocal host
        host = subprocess.Popen([sys.executable, desktop_host.__file__, "serve"])
        until(lambda: (state/"gateway/desktop.sock").exists() and manager.local_gateway_status(state)[0]=="online")
    def stop():
        if host and host.poll() is None:
            host.terminate()
            host.wait(timeout=6)
    def rpc(method, params, request_id=None):
        return http(base,context,"/v1/rpc","POST",dict(version=1, method=method,params=params,
                request_id=request_id or str(uuid.uuid4())),device["token"])
    def children():
        for file in Path("/proc").glob("[0-9]*/cmdline"):
            try:
                argv = file.read_bytes().split(b"\0")
                if argv[0] == os.fsencode(manager.ZED) and os.fsencode(profile) in argv:
                    yield int(file.parent.name)
            except (OSError, IndexError):
                pass
    try:
        start()
        code = admin(state/"gateway", "pair-short-code")["code"]
        status,device = http(base,context,"/v1/pair","POST",dict(code=code,device_name="Disposable test"))
        assert status==200
        def catalog():
            status, response = rpc("instance.list", {})
            assert status==200
            return response["result"].get("desktop_projects", [])
        assert len(catalog())==3 and str(root) not in json.dumps(catalog())
        admin(state/"gateway","access",device["device_id"],"view")
        assert not catalog() and rpc("desktop.open",dict(id=handle))[0]==403
        admin(state/"gateway","access",device["device_id"],"control")
        control("pause")
        assert not catalog() and rpc("desktop.open",dict(id=handle))[1]["error"]["code"]=="HOST_PAUSED"
        control("resume")
        options = FirefoxOptions()
        options.add_argument("-headless")
        options.accept_insecure_certs = True  # Disposable loopback cert.
        options.set_preference("network.proxy.type", 0)
        with webdriver.Firefox(service=FirefoxService("/usr/bin/geckodriver"), options=options) as browser:
            wait = WebDriverWait(browser, 12)
            browser.get(base + "/#gateway=" + device["gateway_id"])
            wait.until(lambda d: d.find_element(By.ID,"gateway-id").text == device["gateway_id"])
            code = admin(state/"gateway","pair-short-code")["code"]
            browser.find_element(By.ID,"pair-code").send_keys(code)
            browser.find_element(By.ID,"pair-button").click()
            wait.until(lambda d: "Open on desktop" in d.find_element(By.ID,"workspace-home").text)
            launch = browser.find_element(By.XPATH, "//*[@id='workspace-home']//button[contains(.,'Disposable')]")
            launch.click()
            wait.until(lambda d: d.switch_to.alert).dismiss()
            assert not list(children())
            print("PASS Firefox offline workspace catalog and canceled launch")
        assert rpc("desktop.open",dict(id=handle,path="extra"))[0]==400
        assert rpc("desktop.open",dict(id=str(uuid.uuid4())))[1]["error"]["code"]=="WORKSPACE_UNAVAILABLE"
        op=str(uuid.uuid4())
        assert rpc("desktop.open",dict(id=handle),op)[1]["result"]["outcome"]=="requested"
        until(lambda: list(children()))
        until(lambda: (state/"probe/zedlink.sock").is_socket())
        until(lambda: rpc("instance.list",{})[1]["result"]["targets"][0]["available"])
        print("PASS controller opened isolated Zed through paired TLS while all projects were offline")
        stop()
        start()
        assert rpc("desktop.open",dict(id=handle),op)[1]["result"]["duplicate"]
        assert rpc("desktop.open",dict(id=remote),op)[1]["error"]["code"]=="REQUEST_CONFLICT"
        durations=[]
        for _ in range(30):
            before=time.monotonic()
            assert any(p["id"]==handle for p in catalog())
            durations.append(1000*(time.monotonic()-before))
        print("PASS durable replay, role enforcement, 30 HTTPS registry reads, p50 %.1f ms, p95 %.1f ms" %
              (sorted(durations)[14],sorted(durations)[28]))
    finally:
        stop()
        for pid in children():
            os.kill(pid,signal.SIGTERM)
        until(lambda: not list(children()))
        if manager.local_gateway_status(state)[0]=="online":
            run("stop-gateway")


if __name__=="__main__":
    assert os.environ.get("ZEDLINK_ISOLATED_XVFB")=="1"
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="zlhost-") as folder:
        exercise(Path(folder))
