"""End-to-end disposable SSH workspace. No host mounts, published ports or saved keys."""

from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import shlex
import shutil
import ssl
import subprocess
import tempfile
from threading import Thread
from http.server import ThreadingHTTPServer
import time
from unittest.mock import patch
import uuid

import desktop_host
import deterministic_model_fixture as fixture
import zedlink_manager as manager
from test_acp_project_targets import command, xdo
from test_gateway_status import setup, run
from test_gateway_transport import admin, http
from test_native_agent_smoke import until
from test_native_fixture import rpc


def isolated(root):
    env = {
        k: os.environ[k]
        for k in ("PATH", "DISPLAY", "XAUTHORITY", "LANG", "TMPDIR")
        if k in os.environ
    }
    # Do not inherit API keys, SSH agent, user settings, keyring or history.
    env.update(
        HOME=str(root),
        XDG_CONFIG_HOME=str(root / "config"),
        XDG_CACHE_HOME=str(root / "cache"),
        XDG_DATA_HOME=str(root / "data"),
        XDG_STATE_HOME=str(root / "state-home"),
        GIT_CONFIG_NOSYSTEM="1",
        ZED_RELEASE_CHANNEL="dev",
        DBUS_SESSION_BUS_ADDRESS="unix:path=" + str(root / "no-session-bus"),
    )
    return env


def docker(*args, data=None):
    return (
        subprocess.check_output(["docker", *args], input=data, timeout=40)
        .decode()
        .strip()
    )


def ssh_client(root, address, client, port=22):
    config = root / "ssh_config"
    config.write_text(f"""Host {address}
    User tester
    Port {port}
    IdentityFile {client}
    IdentitiesOnly yes
    IdentityAgent none
    StrictHostKeyChecking yes
    UserKnownHostsFile {root}/known_hosts
    GlobalKnownHostsFile /dev/null
    BatchMode yes
    ConnectTimeout {15 if port != 22 else 5}
Host * !{address}
    ProxyCommand /bin/false
""")
    for tool in ("ssh", "scp"):
        wrapper = root / tool
        wrapper.write_text(
            "#!/bin/sh\nexec "
            + shlex.join([shutil.which(tool), "-F", str(config)])
            + ' "$@"\n'
        )
        wrapper.chmod(0o700)

    def remote(*args):
        return (
            subprocess.check_output([root / "ssh", address, *args], timeout=25 if port != 22 else 10)
            .decode()
            .strip()
        )

    return remote


@contextmanager
def ssh_host(root):
    name = "zl-ssh-" + uuid.uuid4().hex[:12]
    with ExitStack() as stack:
        docker("network", "create", "--internal", name)
        stack.callback(docker, "network", "rm", name)
        container = docker(
            "run",
            "--detach",
            "--pull=never",
            "--network",
            name,
            "--name",
            name,
            "--memory",
            "1g",
            "--pids-limit",
            "256",
            "--cpus",
            "2",
            "zedlink-test-ssh:local",
        )
        stack.callback(docker, "rm", "-f", container)
        address = docker(
            "inspect",
            "-f",
            "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
            container,
        )
        client = root / "client"
        subprocess.run(
            [
                "ssh-keygen",
                "-q",
                "-t",
                "ed25519",
                "-N",
                "",
                "-C",
                "fixture",
                "-f",
                client,
            ],
            check=True,
        )
        docker(
            "exec",
            "-i",
            "-u",
            "tester",
            container,
            "sh",
            "-c",
            "umask 077; cat > ~tester/.ssh/authorized_keys; echo disposable > ~tester/workspace/check.txt",
            data=(root / "client.pub").read_bytes(),
        )
        public = docker("exec", container, "cat", "/run/test_host_key.pub")
        (root / "known_hosts").write_text(address + " " + public + "\n")
        remote = ssh_client(root, address, client)
        assert remote("cat workspace/check.txt") == "disposable"
        print(
            "PASS key-only SSH into disposable Linux host on an internal Docker network"
        )
        yield address, remote


@contextmanager
def model():
    server = ThreadingHTTPServer(("127.0.0.1", 0), fixture.Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_port}/v1"
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


def exercise(root, address, remote, url, kind="ssh-container"):
    (root / ".bash_profile").write_text('export PATH="$HOME:$PATH"\n')
    data = setup(root)
    state = Path(data["state_dir"])
    profile = Path(data["zed_user_data_dir"])
    config = profile / "config"
    config.mkdir(exist_ok=True)
    (config / "settings.json").write_text(
        json.dumps(
            {
                "zedlink": {
                    "enabled": True,
                    "state_directory": str(state),
                    "project_root": data["project_root"],
                    "start_gateway_on_launch": False,
                    "allow_session_creation": True,
                    "allow_project_context": True,
                },
                "session": {"trust_all_worktrees": True},
                "telemetry": {"diagnostics": False, "metrics": False},
                "agent": {
                    "default_model": {"provider": "openai", "model": "zedlink-fixture"},
                    "default_profile": "ask",
                },
                "language_models": {
                    "openai": {
                        "api_url": url,
                        "available_models": [
                            {
                                "name": "zedlink-fixture",
                                "max_tokens": 131072,
                                "max_output_tokens": 2048,
                                "capabilities": {"chat_completions": True},
                            }
                        ],
                    }
                },
            }
        )
    )
    (config / "keymap.json").write_text(
        json.dumps(
            [{"context": "Workspace", "bindings": {"ctrl-alt-u": "agent::ToggleFocus"}}]
        )
    )
    db = desktop_host.database(state)
    workspace = remote("cd workspace && pwd -P")
    target = f"ssh://tester@{address}{workspace}"
    remote("mkdir -p second && echo scoped > second/second.txt")
    second = f"ssh://tester@{address}" + remote("cd second && pwd -P")
    handle, another = desktop_host.register_many(db, "Disposable SSH", kind, [target, second])
    assert handle != another
    base = manager.primary_route(data)["url"]
    context = ssl.create_default_context(cafile=str(root / "cert.pem"))

    def paired(method, params=None, target_id=None, request_id=None):
        body = dict(
            version=1,
            request_id=request_id or str(uuid.uuid4()),
            method=method,
            params=params or {},
        )
        if target_id:
            body["target_id"] = target_id
        status, response = http(base, context, "/v1/rpc", "POST", body, device["token"])
        assert status == 200 and response["request_id"] == body["request_id"], (
            method,
            status,
        )
        if "error" in response:
            raise RuntimeError(method + " " + response["error"]["code"])
        return response["result"]

    with ExitStack() as stack:

        def cleanup():
            for path in Path("/proc").glob("[0-9]*/cmdline"):
                try:
                    argv = path.read_bytes().split(b"\0")
                    if (
                        argv[0] == os.fsencode(manager.ZED)
                        and os.fsencode(profile) in argv
                    ):
                        os.kill(int(path.parent.name), 15)
                except (OSError, IndexError):
                    pass
            if manager.local_gateway_status(state)[0] == "online":
                run("stop-gateway")

        stack.callback(cleanup)
        host = subprocess.Popen(["python3", desktop_host.__file__, "serve"])
        stack.callback(host.wait, 6)
        stack.callback(host.terminate)
        until(lambda: manager.local_gateway_status(state)[0] == "online")
        code = admin(state / "gateway", "pair-short-code")["code"]
        status, device = http(
            base,
            context,
            "/v1/pair",
            "POST",
            dict(code=code, device_name="SSH fixture"),
        )
        assert status == 200
        catalog = paired("instance.list")["desktop_projects"]
        assert {item["id"] for item in catalog} == {handle, another}
        item = catalog[0]
        assert item["id"] == handle and item["kind"] == kind
        assert address not in json.dumps(item) and workspace not in json.dumps(item)
        assert paired("desktop.open", {"id": handle})["outcome"] == "requested"

        def discovered():
            return next(
                (
                    p
                    for p in manager.open_projects(
                        state, manager.read_automation(state)
                    )
                    if p.startswith("/.zedlink-remote-v1/remote-workspace-")
                ),
                None,
            )

        try:
            key = until(discovered, timeout=120 if kind == "ssh-vm" else 50)
        except AssertionError:
            print(
                "Workspace discovery failed. Remote server installed:",
                bool(remote("find . -name 'zed-remote-server*' -print -quit")),
            )
            raise
        print("PASS paired launch and live remote workspace discovery from Zed")
        manager.add_project(data, key)
        row = manager.validate(manager.read_config())["targets"][-1]
        endpoint = row["probe"]
        tid = row["id"]
        until(lambda: Path(endpoint).is_socket(), timeout=12)
        info = paired("instance.info", target_id=tid)
        assert info["remote_workspace"] and not set(info["capabilities"]).intersection(
            {
                "thread.create",
                "terminal.input",
                "project.file",
                "project.save",
                "changes.git",
                "debugger.control",
            }
        )
        assert paired("thread.list", target_id=tid)["threads"] == []
        print("PASS registration, no auto-share, restricted remote capabilities")
        window = subprocess.check_output(
            ["xdotool", "search", "--onlyvisible", "--name", "workspace"], text=True
        ).splitlines()[-1]
        xdo("windowfocus", "--sync", window)
        xdo("key", "Escape")
        time.sleep(0.5)
        xdo("key", "ctrl+alt+u")
        time.sleep(1.5)
        command(window, "/remote-control")
        rows = until(
            lambda: paired("thread.list", target_id=tid)["threads"], timeout=12
        )
        assert len(rows) == 1
        scope = {k: info[k] for k in ("instance_id", "epoch")}
        scope["thread_id"] = rows[0]["thread_id"]
        for method in ("thread.create", "project.file", "terminal.list"):
            try:
                paired(method, scope, tid)
            except RuntimeError as error:
                assert "UNSUPPORTED_CAPABILITY" in str(error), method
            else:
                raise AssertionError("Unexpected remote permission for " + method)
        print(
            "PASS native remote restrictions on creation, file reads and terminal access"
        )
        args = dict(scope, text="ZEDLINK_FIXTURE_STREAM " + uuid.uuid4().hex)
        send_id = str(uuid.uuid4())
        receipt = paired("thread.send", args, tid, send_id)
        assert paired("thread.send", args, tid, send_id) == receipt

        def reply():
            result = paired("thread.snapshot", scope, tid)
            if result.get("had_error"):
                raise RuntimeError("Remote agent reported an error")
            return (
                result
                if result["status"] == "Idle" and len(result["entries_markdown"]) >= 2
                else None
            )

        page = until(reply, timeout=30)
        assert all(page[k] == v for k, v in scope.items())
        assert (
            page["entries_markdown"]
            == rpc(endpoint, "thread.snapshot", scope)["entries_markdown"]
        )
        assert fixture.COUNTERS["stream"] == 1
        assert sum(args["text"] in x for x in page["entries_markdown"]) == 1
        assert (
            sum(
                "Fixture stream response complete." in x
                for x in page["entries_markdown"]
            )
            == 1
        )
        assert remote("cat workspace/check.txt") == "disposable"
        print(
            "PASS explicitly exposed remote thread, one native model turn, paired replay and desktop agreement"
        )
        paired("thread.unexpose", scope, tid)
        assert not paired("thread.list", target_id=tid)["threads"]
        print("PASS remote thread unshared")


def run_fixture(launch=ssh_host, kind="ssh-container"):
    if os.getenv("ZEDLINK_ISOLATED_XVFB") != "1" or not os.getenv("DISPLAY"):
        raise SystemExit("Use a disposable Xvfb display")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="zlssh-", dir="/var/tmp") as temp:
        root = Path(temp)
        binary = root / "remote-server"
        subprocess.run(
            ["strip", "-o", binary, manager.ZED.with_name("remote-server")], check=True
        )
        with launch(root) as (address, remote), model() as url:
            env = isolated(root)
            env.update(
                ZED_ALLOW_EMULATED_GPU="1",
                PATH=str(root) + ":" + env["PATH"],
                ZED_COPY_REMOTE_SERVER=str(binary),
                OPENAI_API_KEY="disposable-fixture",
            )
            with patch.dict(os.environ, env, clear=True):
                exercise(root, address, remote, url, kind)


if __name__ == "__main__":
    run_fixture()
