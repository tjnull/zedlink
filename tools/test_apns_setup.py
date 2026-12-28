"""Disposable APNs configuration and local signing. Never contact Apple."""
import json
import os
import ssl
from pathlib import Path
import subprocess
import tempfile
import time
from unittest.mock import patch

import zedlink_manager as manager


def rejected(action):
    try:
        action()
    except ValueError:
        return
    raise AssertionError("Invalid APNs configuration was accepted")


def check_paired_registration(root, env):
    from test_acp_chat_review import running
    from test_connection_routes import free_port, generate_certificate
    from test_gateway_transport import http, admin
    from test_native_agent_smoke import until

    cert, key = generate_certificate(root)
    state = root / "gateway"
    port = free_port()
    context = ssl.create_default_context(cafile=str(cert))
    origin = f"https://localhost:{port}"
    path = "/v1/notifications/apns"
    with running([manager.GATEWAY, "serve", f"127.0.0.1:{port}", cert, key, root / "unused.sock", state], env=env):
        until(lambda: (state / "admin.sock").exists())
        code = admin(state, "pair-short-code")["code"]
        status, device = http(origin, context, "/v1/pair", "POST", {"code": code, "device_name": "Disposable phone"})
        assert status == 200

        def request(suffix="", method="GET", data=None):
            return http(origin, context, path + suffix, method, data, device["token"])

        assert request() == (200, {"supported": True, "enabled": False, "topic": "dev.fixture.app"})
        registration = {"environment": "sandbox", "token": "ab" * 32}
        assert request(method="POST", data=registration) == (200, {"enabled": True})
        activity = "/v1/notifications/activity"
        follow = {"scope": {"target": "default", "instance": "i", "epoch": "e", "thread": "s"},
                  "token": "12" * 32, "turn": 1}
        assert http(origin, context, activity, "POST", follow)[0] == 401
        assert http(origin, context, activity, "POST", {**follow, "token": ""}, device["token"])[0] == 400
        assert http(origin, context, activity, "POST", follow, device["token"])[0] == 409
        assert http(origin, context, activity, "DELETE", None, device["token"]) == (200, {"enabled": False})
        assert request("/test", "POST", {"delay_seconds": 20})[0] == 400
        assert request("/test", "POST", {"delay_seconds": 10}) == (200, {"scheduled": True})
        assert request("/test", "POST", {"delay_seconds": 10})[0] == 409
        assert request(method="POST", data=registration)[0] == 200
        assert request()[1]["last_test"] == "scheduled"
        assert request(method="DELETE")[0] == 200
        time.sleep(10.2)
        assert request() == (200, {"supported": True, "enabled": False, "topic": "dev.fixture.app"})
    print("PASS paired HTTPS registration, delayed test deduplication and cancellation without sending")


def exercise(root):
    state = root / "state"
    key = root / "test.p8"
    subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt",
                    "ec_paramgen_curve:P-256", "-out", key], check=True)
    key.chmod(0o600)
    with patch("builtins.input", side_effect=[str(key), "TEAM123456", "KEY1234567", "dev.fixture.app"]):
        manager.configure_apns(state)
    config = state / "apns.json"
    assert config.stat().st_mode & 0o077 == 0
    assert "PRIVATE KEY" not in config.read_text()
    settings = json.loads(config.read_text())
    env = manager.apns_environment(state)
    assert env["ZEDLINK_APNS_TOPIC"] == "dev.fixture.app"
    manager.check_apns(env)
    check_paired_registration(root, env)
    for name in ["TOPIC", "KEY_ID", "TEAM_ID"]:
        rejected(lambda: manager.check_apns(manager.apns_environment(state, {**settings, name: "invalid value"})))
    rejected(lambda: manager.apns_environment(state, {**settings, "PATH": "/other"}))
    config.chmod(0o644)
    rejected(lambda: manager.apns_environment(state))
    config.chmod(0o600)
    key.chmod(0o644)
    rejected(lambda: manager.apns_environment(state))
    with patch.dict(os.environ, {"ZEDLINK_APNS_KEY_FILE": "/other"}):
        assert "ZEDLINK_APNS_TEAM_ID" not in manager.apns_environment(state)
    print("PASS private settings, offline P-256 signing, service precedence and invalid settings")


if __name__ == "__main__":
    clean = {key: value for key, value in os.environ.items() if not key.startswith("ZEDLINK_APNS_")}
    with patch.dict(os.environ, clean, clear=True), tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
