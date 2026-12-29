"""Exercise enrollment over a disposable discovery socket and inspect macOS launch files."""
import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import sys
import tempfile
import threading
from unittest.mock import patch

import zedlink_manager as manager
from test_zed_settings import configuration


def rejects(fn, *args):
    try:
        fn(*args)
    except ValueError:
        return
    raise AssertionError("Unexpected access granted")


def test_remote(root):
    data = manager.validate(configuration(root))
    state = Path(data["state_dir"])
    folder = state / "windows"
    folder.mkdir(mode=0o700)
    handle = "/.zedlink-remote-v1/remote-app-" + "c" * 24
    with patch.object(manager, "save_config") as save, patch.object(manager, "apply_projects"):
        rejects(manager.add_project, data, handle)
        path = folder / f"{os.getpid()}.sock"
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(path))
            path.chmod(0o600)
            server.listen()
            server.settimeout(3)
            def announce():
                with server.accept()[0] as connection:
                    connection.sendall((json.dumps([handle]) + "\n").encode())
            with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(root)}):
                sender = threading.Thread(target=announce)
                sender.start()
                manager.add_project(data, handle)
                sender.join(timeout=4)
        save.assert_called_once()
        updated = save.call_args.args[0]
        remote = updated["targets"][-1]
        assert remote["project_root"] == handle
        assert updated["targets"][0]["probe"] != remote["probe"]
        rejects(manager.set_workspace_access, updated, remote["id"], {"edit"})
        rejects(manager.update_automation, updated, "share-new", remote["id"])
        rejects(manager.add_project, data, handle)
    print("PASS live discovery required, separate remote socket, no auto-share or local edit grant")


def test_host_policy(root):
    with patch.object(sys, "platform", "linux"):
        with patch("builtins.input", side_effect=["y", "Test", "02:03:04:05:06:07", "y"]):
            manager.configure_host(root)
        policy = root / "gateway/host.json"
        assert policy.stat().st_mode & 0o777 == 0o600
        config = json.loads(policy.read_bytes())
        assert config["metrics"] and config["benchmark_metrics"] and config["wake"]["mac"] == [2, 3, 4, 5, 6, 7]
        with patch("builtins.input", side_effect=["n", "Invalid", "ff:ff:ff:ff:ff:ff"]):
            rejects(manager.configure_host, root)
        assert json.loads(policy.read_bytes()) == config
        with patch("builtins.input", side_effect=["n", "", "n"]):
            manager.configure_host(root)
        assert json.loads(policy.read_bytes()) == {"metrics": False, "benchmark_metrics": False, "wake": None}
    print("PASS private host policy, invalid address rejected and wake disabled")


def test_darwin_files(root):
    with patch.object(sys, "platform", "darwin"), patch.object(Path, "home", return_value=root):
        launcher = manager.install_desktop_launcher()
        assert launcher.stat().st_mode & 0o777 == 0o700
        subprocess.run(["sh", "-n", launcher], check=True)
        assert manager.remove_desktop_launcher()
        with patch.object(manager.subprocess, "run") as run:
            run.return_value.returncode = 1
            for action in ("start-gateway", "renew-certificates"):
                label, path, expected = manager.mac_agent(action)
                manager.manage_mac_agent(action, "install")
                parsed = plistlib.loads(path.read_bytes())
                assert parsed == expected and parsed["Label"] == label
                assert parsed["ProgramArguments"][-1] == action
                assert ("StartInterval" in parsed) == (action == "renew-certificates")
                assert path.stat().st_mode & 0o777 == 0o600
                assert run.call_args.args[0][:2] == ["launchctl", "bootstrap"]
                manager.manage_mac_agent(action, "remove")
                assert not path.exists()
                path.write_bytes(plistlib.dumps(dict(Label=label)))
                rejects(manager.manage_mac_agent, action, "install")
                rejects(manager.manage_mac_agent, action, "remove")
    print("PASS macOS launcher syntax, private plists and unmanaged-file protection (mock launchctl)")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="zh") as temp:
        test_remote(Path(temp))
        test_darwin_files(Path(temp))
        test_host_policy(Path(temp))
