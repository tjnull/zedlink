#!/usr/bin/env python3
"""Verify native ZedLink settings synchronization without touching a real profile."""

import json
import os
import sys
from pathlib import Path
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

import zedlink_manager as manager


def configuration(root: Path) -> dict:
    project = root / "project"
    state = root / "state"
    profile = root / "zed-profile"
    project.mkdir()
    state.mkdir(mode=0o700)
    profile.mkdir()
    cert = root / "cert.pem"
    key = root / "key.pem"
    cert.write_text("fixture", encoding="utf-8")
    key.write_text("fixture", encoding="utf-8")
    os.chmod(key, 0o600)
    return {
        "version": 2,
        "project_root": str(project),
        "state_dir": str(state),
        "primary_route_id": "fixture",
        "routes": [{
            "id": "fixture",
            "label": "Fixture",
            "provider": "custom",
            "kind": "direct_tls",
            "bind": "127.0.0.1:44679",
            "url": "https://localhost:44679",
            "cert": str(cert),
            "key": str(key),
            "enabled": True,
        }],
        "zed_user_data_dir": str(profile),
    }


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="zedlink-settings.") as temporary:
        root = Path(temporary)
        data = configuration(root)
        settings_path = manager.zed_settings_path(data)
        settings_path.parent.mkdir(parents=True)
        settings_path.write_text('{"theme": "One Dark"}\n', encoding="utf-8")

        assert manager.sync_zed_settings(data)
        saved = json.loads(settings_path.read_text(encoding="utf-8"))
        assert saved["theme"] == "One Dark"
        assert saved["zedlink"] == {
            "enabled": True,
            "state_directory": data["state_dir"],
            "project_root": data["project_root"],
            "start_gateway_on_launch": True,
            "manager_path": str(Path(manager.__file__).resolve()),
            "allow_session_creation": True,
            "allow_attachments": True,
            "allow_project_context": True,
            "allow_git_changes": True,
            "allow_approval_decisions": True,
            "allow_agent_settings": True,
            "allow_terminal_read": False,
            "allow_terminal_input": False,
            "allow_task_control": False,
            "allow_task_start": False,
            "allow_debugger_read": False,
            "allow_debugger_start": False,
            "allow_debugger_control": False,
            "connection_id": "fixture",
            "connection_label": "Fixture",
            "connection_provider": "custom",
            "connection_enabled": True,
            "connection_bind": "127.0.0.1:44679",
            "connection_url": "https://localhost:44679",
            "connection_tls_certificate": str(root / "cert.pem"),
            "connection_tls_private_key": str(root / "key.pem"),
            "connection_origin_tls_name": "",
        }
        assert settings_path.stat().st_mode & 0o077 == 0
        before = settings_path.read_bytes()
        assert manager.sync_zed_settings(data)
        assert settings_path.read_bytes() == before
        assert manager.has_native_zedlink_settings(data)

        saved["zedlink"]["enabled"] = False
        saved["zedlink"]["allow_git_changes"] = False
        saved["zedlink"]["allow_task_start"] = True
        saved["zedlink"]["allow_debugger_read"] = True
        saved["zedlink"]["allow_debugger_start"] = True
        saved["zedlink"]["allow_debugger_control"] = True
        settings_path.write_text(json.dumps(saved), encoding="utf-8")
        assert manager.has_native_zedlink_settings(data)
        assert json.loads(settings_path.read_text())["zedlink"]["enabled"] is False
        assert manager.sync_zed_settings(data)
        repaired = json.loads(settings_path.read_text(encoding="utf-8"))["zedlink"]
        assert repaired["enabled"] is True
        assert repaired["allow_git_changes"] is False
        assert repaired["allow_task_start"] is True
        assert repaired["allow_debugger_read"] is True
        assert repaired["allow_debugger_start"] is True
        assert repaired["allow_debugger_control"] is True

        connection_settings = {"zedlink": dict(repaired)}
        connection_settings["zedlink"].update({
            "connection_id": "loopback-two",
            "connection_label": "Loopback two",
            "connection_provider": "ssh-local",
            "connection_bind": "127.0.0.1:44680",
            "connection_url": "https://localhost:44680",
        })
        with patch.object(manager, "certificate_health", return_value=(True, "settings fixture")):
            updated = manager.update_connection_from_settings(data, connection_settings)
        assert updated["primary_route_id"] == "loopback-two"
        assert len(updated["routes"]) == 2
        assert updated["routes"][1]["provider"] == "ssh-local"
        connection_settings["zedlink"]["connection_id"] = "fixture"
        with patch.object(manager, "certificate_health", return_value=(True, "settings fixture")):
            selected = manager.select_connection_from_settings(updated, connection_settings)
        assert selected["primary_route_id"] == "fixture"
        connection_settings["zedlink"].update({
            "connection_provider": "ssh-local",
            "connection_bind": "",
        })
        prepared = manager.prepare_connection_settings(data, connection_settings)
        assert prepared["zedlink"]["connection_bind"] == "127.0.0.1:44680"
        assert prepared["zedlink"]["connection_tls_private_key"] == ""
        assert prepared["zedlink"]["connection_tls_certificate"] == ""
        assert prepared["zedlink"]["connection_url"] == "https://localhost:44680"
        connection_settings["zedlink"]["connection_origin_tls_name"] = "stale.example.test"
        assert "origin_tls_name" not in manager.connection_route_from_settings(connection_settings)
        connection_settings["zedlink"]["connection_bind"] = "8.8.8.8:44680"
        try:
            manager.update_connection_from_settings(data, connection_settings)
        except ValueError as error:
            assert "private or loopback" in str(error)
        else:
            raise AssertionError("public listener was accepted")

        checked_settings = {"zedlink": {"connection_id": "fixture"}}
        response = {"host_ready": True, "checks": []}
        with patch.object(manager, "admin", return_value={"gateway_id": "gateway-fixture"}), \
             patch.object(manager, "endpoint_check", return_value=response) as request:
            result = manager.check_selected_connection(data, checked_settings)
        assert "trusted TLS, HTTPS, and gateway identity" in result
        assert request.call_args.args[0]["url"] == "https://localhost:44679"
        assert request.call_args.args[1] == "gateway-fixture"

        mismatch = {"host_ready": False, "checks": [{"status": "fail", "detail": "endpoint belongs to a different ZedLink gateway"}]}
        with patch.object(manager, "admin", return_value={"gateway_id": "gateway-fixture"}), \
             patch.object(manager, "endpoint_check", return_value=mismatch):
            try:
                manager.check_selected_connection(data, checked_settings)
            except ValueError as error:
                assert "different ZedLink gateway" in str(error)
            else:
                raise AssertionError("gateway identity mismatch was accepted")

        device_id = "00000000-0000-0000-0000-000000000001"
        device_response = {
            "gateway_id": "gateway-fixture",
            "devices": [{"id": device_id, "name": "Safari on iPhone"}],
        }
        with patch.object(manager, "admin", return_value=device_response) as request:
            assert manager.paired_devices(Path(data["state_dir"])) == device_response
        request.assert_called_once_with(Path(data["state_dir"]), "devices")

        validated = manager.validate(data)
        extra = root / "second project"
        extra.mkdir()
        with patch.object(manager, "config_path", return_value=root / "private/config.json"):
            manager.add_project(validated, str(extra))
            saved_targets = manager.validate(manager.read_config())
            assert saved_targets["targets"][:1] == validated["targets"]
            second = saved_targets["targets"][1]
            assert second["project_root"] == str(extra)
            assert manager.validate(saved_targets) == saved_targets
            state = Path(saved_targets["state_dir"])
            assert manager.read_automation(state)["share_new"] == []
            for action in ("discovery-off", "reconnect-off"):
                manager.update_automation(saved_targets, action, None)
            assert not manager.read_automation(state)["discover"]
            assert not manager.read_automation(state)["reconnect"]
            for action in ("discovery-on", "reconnect-on"):
                manager.update_automation(saved_targets, action, None)
            manager.update_automation(saved_targets, "share-new", second["id"])
            assert manager.read_automation(state)["share_new"] == [str(extra)]
            assert (state / "automation.json").stat().st_mode & 0o077 == 0
            manager.update_automation(saved_targets, "manual-share", second["id"])
            assert manager.read_automation(state)["share_new"] == []
            for directory in (extra, Path(validated["project_root"]), root / "nonexistent"):
                try:
                    manager.add_project(saved_targets, str(directory))
                except (ValueError, FileNotFoundError):
                    pass
                else:
                    raise AssertionError("duplicate or absent project accepted")
            assert manager.read_config() == saved_targets
            for invalid in (dict(second, probe=validated["targets"][0]["probe"]),
                            dict(second, project_root="relative")):
                try:
                    manager.validate({**saved_targets, "targets": [invalid]})
                except ValueError:
                    pass
                else:
                    raise AssertionError("invalid managed target accepted")
            manifest = manager.write_target_file(saved_targets)
            assert json.loads(manifest.read_text())["targets"] == saved_targets["targets"]
            assert Path(second["probe"]).parent.stat().st_mode & 0o077 == 0
            assert not Path(second["probe"]).exists()
            with patch.object(manager, "ZED", Path(__file__)), patch.object(manager, "GATEWAY", Path(__file__)):
                manager.quick_setup(str(extra))
                assert manager.read_config() == saved_targets
                broken = {**saved_targets, "project_root": str(root / "unmounted")}
                with patch.object(manager, "read_config", return_value=broken), patch.object(
                        manager, "tailscale_defaults", side_effect=AssertionError("unexpected first-time setup")):
                    for action in (manager.configure, lambda: manager.quick_setup(str(extra))):
                        try:
                            action()
                        except FileNotFoundError:
                            pass
                        else:
                            raise AssertionError("missing default folder replaced the existing profile")
                third = root / "third" / extra.name
                third.mkdir(parents=True)
                with patch.object(manager, "local_gateway_status", return_value=("online", "gateway", 1)), \
                     patch.object(manager, "admin", return_value={"error": "INVALID_REQUEST"}):
                    manager.quick_setup(str(third))
                assert not (manifest.parent / "targets.next").exists()
                registered = manager.validate(manager.read_config())
                assert registered["project_root"] == data["project_root"]
                assert registered["targets"][:2] == saved_targets["targets"]
                assert registered["targets"][2]["id"] != second["id"]
                with patch.object(manager, "local_gateway_status", return_value=("unavailable", None, 0)), patch.object(
                        manager.subprocess, "run", side_effect=OSError("offline")):
                    pending = manager.gateway_status(registered)
                    assert pending["projects_pending"]
                    assert pending["targets"][0]["primary"]
                    assert pending["targets"][1]["project_root"] == str(extra)
                    assert pending["targets"][2]["shared"] is None
                    for identifier in ("default", "missing"):
                        try:
                            manager.remove_project(registered, identifier)
                        except ValueError:
                            pass
                        else:
                            raise AssertionError("removed a missing or primary project")
                    manager.remove_project(registered, registered["targets"][2]["id"])
                    assert not manager.gateway_status(manager.read_config())["projects_pending"]
                    assert manager.read_config() == saved_targets
                    assert third.is_dir()
        probe_response = SimpleNamespace(returncode=0, stdout=json.dumps({"result": {"threads": [
            {"status": "Idle", "title": "private test title"}, {"status": "Generating", "approval_count": 1}
        ]}}))
        with patch.object(manager, "local_gateway_status", return_value=("online", device_id, 1)), \
             patch.object(manager.subprocess, "run", return_value=probe_response):
            status = manager.gateway_status(validated)
        assert status["configured"] is True
        assert status["project_root"] == data["project_root"]
        assert status["targets"][0]["online"] is True
        assert status["targets"][0]["shared"] == 2 and status["targets"][0]["running"] == 1
        assert status["targets"][0]["attention"] == 1
        assert "private test title" not in json.dumps(status)
        assert status["routes"][0]["primary"] is True
        assert status["gateway"]["online"] is True
        assert status["gateway"]["paired_devices"] == 1
        assert status["gateway"]["https_state"] == "invalid"
        json.dumps(status)

        with patch.object(manager, "local_gateway_status", return_value=("unknown", None, 0)), \
             patch.object(manager, "admin", side_effect=AssertionError("unexpected shutdown")):
            try:
                manager.stop_gateway(root)
            except ValueError as error:
                assert "unknown" in str(error)
            else:
                raise AssertionError("unconfirmed socket treated as stopped")

        with patch.object(manager, "admin", return_value={"revoked": True}) as request:
            manager.revoke_device(Path(data["state_dir"]), device_id)
        request.assert_called_once_with(Path(data["state_dir"]), "revoke", device_id)
        with patch.object(manager, "admin") as request:
            try:
                manager.revoke_device(Path(data["state_dir"]), "not-a-device-id")
            except ValueError:
                pass
            else:
                raise AssertionError("invalid device ID was accepted")
        request.assert_not_called()

        with patch.object(manager.subprocess, "Popen") as launch:
            manager.launch_gateway_detached("start-gateway")
            manager.launch_gateway_detached("restart-gateway")
        assert launch.call_count == 2
        assert launch.call_args_list[0].args[0][-1] == "start-gateway"
        assert launch.call_args_list[1].args[0][-1] == "restart-gateway"

        # Settings actions choose the primary route without prompting for a route.
        for action, mode in [("pair-primary", "browser"), ("pair-primary-terminal", "terminal"),
                             ("pair", None), ("pair-browser", "browser")]:
            with patch.object(sys, "argv", ["zedlink_manager.py", action]), \
                 patch.object(manager, "config_path", return_value=root / "configured.json"), \
                 patch.object(manager, "read_config", return_value=data), \
                 patch.object(manager, "choose_route", side_effect=AssertionError("Pairing window must not prompt in a hidden terminal")), \
                 patch.object(manager.subprocess, "run") as launch:
                (root / "configured.json").write_text("{}")
                manager.main()
                if mode:
                    assert launch.call_args.args[0][-2:] == ["--mode", mode]
                else:
                    assert "--mode" not in launch.call_args.args[0]
                assert launch.call_args.args[0][2] == data["routes"][0]["url"]

        settings_source = (manager.ROOT / "zed-source/crates/settings_ui/src/page_data.rs").read_text()
        for control in ("Projects and Windows", "Register project", "Default Project Root",
                        "remove-project", "bridges online", "Active connection", "HTTPS verified",
                        "Local gateway status unknown", "Auto-refresh on",
                        "Run Diagnostics", "Paired Devices", "Pair New Device",
                        "Show Terminal QR", "Open Browser QR",
                        "View or Revoke Paired Devices", "Tailscale HTTPS",
                        "Enable Automatic Renewal", "Check for Renewal Now"):
            assert control in settings_source

        settings_path.write_text("{\n  // keep this comment\n}\n", encoding="utf-8")
        assert not manager.sync_zed_settings(data)
        assert not manager.has_native_zedlink_settings(data)
        assert "keep this comment" in settings_path.read_text(encoding="utf-8")

    print("PASS: native Zed settings sync, runtime controls, device management, and JSONC preservation")


if __name__ == "__main__":
    main()
