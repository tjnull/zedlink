#!/usr/bin/env python3
"""Exercise independent projects in two windows of the same disposable Zed process."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid
from unittest.mock import patch

from test_acp_project_targets import command, desktop, manager, start_agent, until, xdo
from test_native_fixture import rpc
from test_zed_settings import configuration


def exercise(root):
    profile = root / "profile"
    data = manager.validate(configuration(root))
    first = Path(data["project_root"])
    other = root / "other-folder"
    other.mkdir()
    manager.add_project(data, str(other))
    data = manager.validate(manager.read_config())
    manager.write_target_file(data)
    primary, secondary = (row["probe"] for row in data["targets"])

    def open_default():
        # The Linux CLI contacts the listener under this user-data-dir only.
        assert (profile / "zed-preview.sock").is_socket()
        subprocess.run([manager.ZED.with_name("cli"), "--zed", manager.ZED,
                        "--user-data-dir", profile, "--new", first], check=True, timeout=20)
        until(lambda: reachable(primary))

    def reachable(path):
        try:
            return rpc(path, "instance.info", {})
        except RuntimeError as error:
            if str(error).endswith(": INSTANCE_UNAVAILABLE"):
                return None
            raise
        except (FileNotFoundError, ConnectionRefusedError, ConnectionResetError):
            return None

    def share(window, probe):
        command(window, "/remote-control")
        until(lambda: reachable(probe), timeout=8)
        return until(lambda: rpc(probe, "thread.list", {})["threads"], timeout=8)

    with desktop(profile, other, data) as process:
        window = start_agent(profile, other)
        assert not Path(primary).exists()
        assert reachable(secondary)
        assert not rpc(secondary, "thread.list", {})["threads"]
        rows = share(window, secondary)
        secondary_info = reachable(secondary)
        print("PASS secondary folder opens and shares alone")
        (profile / "ready").unlink()
        open_default()
        default_window = start_agent(profile, first)
        for handle in (window, default_window):
            assert int(subprocess.check_output(["xdotool", "getwindowpid", handle])) == process.pid
        primary_info = reachable(primary)
        assert primary_info["instance_id"] != secondary_info["instance_id"]
        assert not rpc(primary, "thread.list", {})["threads"]
        assert len(share(default_window, primary)) == len(rows) == 1
        print("PASS single Zed process with two windows, separate live instances and explicit sharing")
        assert rows[0]["desktop_selected"] is True
        scope = {key: primary_info[key] for key in ("instance_id", "epoch")}
        request_id = str(uuid.uuid4())
        xdo("windowfocus", "--sync", window)
        created = until(lambda: rpc(primary, "thread.create", scope, request_id).get("thread_id"))
        selected = [row["thread_id"] for row in rpc(primary, "thread.list", {})["threads"]
                    if row["desktop_selected"]]
        assert selected == [created]
        assert rpc(secondary, "thread.list", {})["threads"] == rows
        print("PASS remote creation selects only the requested project's Agent panel")
        xdo("windowfocus", "--sync", default_window)
        xdo("key", "ctrl+shift+w")
        until(lambda: not reachable(primary), timeout=12)
        assert reachable(secondary) == secondary_info
        assert rpc(secondary, "thread.list", {})["threads"] == rows
        open_default()
        assert reachable(primary)["epoch"] != primary_info["epoch"]
        assert rpc(primary, "thread.list", {})["threads"] == []
        assert reachable(secondary) == secondary_info
        print("PASS closing and reopening one folder drops its exposure, preserves the other and rotates epoch")


if __name__ == "__main__":
    if os.environ.get("ZEDLINK_ISOLATED_XVFB") != "1":
        sys.exit("Run on isolated Xvfb with ZEDLINK_ISOLATED_XVFB=1")
    with tempfile.TemporaryDirectory(prefix="zw") as temp:
        with patch.dict(os.environ, ZED_RELEASE_CHANNEL="preview", XDG_CONFIG_HOME=temp):
            exercise(Path(temp))
