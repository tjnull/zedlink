"""Disposable APNs configuration and local signing. Never contact Apple."""
import json
import os
import ssl
from pathlib import Path
import subprocess
import tempfile
import time
import uuid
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
    from test_gateway_transport import http, admin, ProbeFixture
    from contextlib import closing
    from test_native_agent_smoke import until

    cert, key = generate_certificate(root)
    state = root / "gateway"
    state.mkdir(mode=0o700, exist_ok=True)
    account = state / "fcm-account.json"
    account.touch(mode=0o600)
    private = subprocess.check_output(["openssl", "genpkey", "-algorithm", "RSA",
        "-pkeyopt", "rsa_keygen_bits:2048"], stderr=subprocess.DEVNULL).decode()
    account.write_text(json.dumps(dict(project_id="test-project", client_email="test@example.invalid",
                                      private_key=private)))
    env = {k:v for k,v in env.items() if k != "ZEDLINK_FCM_ACCOUNT_FILE"}
    port = free_port()
    context = ssl.create_default_context(cafile=str(cert))
    origin = f"https://localhost:{port}"
    path = "/v1/notifications/apns"
    with closing(ProbeFixture(root / "activity.sock")) as probe, running(
        [manager.GATEWAY, "serve", f"127.0.0.1:{port}", cert, key, probe.path, state], env=env
    ):
        until(lambda: (state / "admin.sock").exists())
        code = admin(state, "pair-short-code")["code"]
        status, device = http(origin, context, "/v1/pair", "POST", {"code": code, "device_name": "Disposable phone"})
        assert status == 200

        def request(suffix="", method="GET", data=None):
            return http(origin, context, path + suffix, method, data, device["token"])

        def registrations():
            status, reply = http(origin, context, "/v1/rpc", "POST",
                dict(version=1, request_id=str(uuid.uuid4()), method="instance.list", params={}), device["token"])
            assert status == 200
            assert reply["result"]["push_providers"] == dict(apple=True, firebase=True)
            return reply["result"]["push_registered"]
        assert registrations() == dict(apple=False, firebase=False)
        fcm = "/v1/notifications/fcm"
        assert http(origin, context, fcm, "POST", dict(enabled=True,token="short"), device["token"])[0] == 400
        assert http(origin, context, fcm, "POST", dict(enabled=True,token="test"*12), device["token"])[0] == 200
        assert registrations() == dict(apple=False, firebase=True)
        assert request() == (200, {"supported": True, "enabled": False, "topic": "dev.fixture.app"})
        registration = {"environment": "sandbox", "token": "ab" * 32}
        assert request(method="POST", data=registration) == (200, {"enabled": True})
        assert registrations() == dict(apple=True, firebase=True)
        assert http(origin, context, fcm, "POST", dict(enabled=False),device["token"])[0] == 200
        assert registrations() == dict(apple=True, firebase=False)
        activity = "/v1/notifications/activity"
        follow = {"scope": {"target": "default", "instance": "i", "epoch": "e", "thread": "s"},
                  "token": "12" * 32, "turn": 1}
        assert http(origin, context, activity, "POST", follow)[0] == 401
        assert http(origin, context, activity, "POST", {**follow, "token": ""}, device["token"])[0] == 400
        assert http(origin, context, activity, "POST", follow, device["token"])[0] == 409
        assert http(origin, context, activity, "DELETE", None, device["token"]) == (200, {"enabled": False})
        probe.active_turn_id = 1
        probe.extra_thread = True
        probe.secondary_turn_id = 2
        def activity_request(index, method="POST", token=None):
            identity = {"subscription": str(uuid.UUID(int=index))}
            payload = identity if method == "DELETE" else {
                **identity, "token": token or f"{index:02x}" * 32, "turn": 1 if index % 2 else 2,
                "scope": {"target": "default", "instance": "fixture-instance", "epoch": "fixture-epoch",
                          "thread": "fixture-thread" if index % 2 else "fixture-second"}}
            return http(origin, context, activity, method, payload, device["token"])
        try:
            for index in (1, 2, 3, 4):
                assert activity_request(index)[0] == 200
            assert activity_request(1, token="af" * 32)[0] == 200
            assert http(origin, context, activity, "DELETE", {"subscription": "invalid"}, device["token"])[0] == 400
            assert activity_request(5)[0] == 409
            assert activity_request(1, "DELETE")[0] == 200
            assert activity_request(5)[0] == 200
            assert activity_request(6)[0] == 409
            print("PASS paired concurrent activity registration, rotation, scoped stop and capacity")
        finally:
            assert http(origin, context, activity, "DELETE", None, device["token"])[0] == 200
        identifier = device["device_id"]
        assert admin(state, "apns-test", identifier, "production") == {"error": "ENVIRONMENT_MISMATCH"}
        assert admin(state, "apns-test", str(uuid.uuid4()), "sandbox") == {"error": "UNAUTHENTICATED"}
        assert request("/test", "POST", {"delay_seconds": 20})[0] == 400
        assert request("/test", "POST", {"delay_seconds": 10}) == (200, {"scheduled": True})
        assert request("/test", "POST", {"delay_seconds": 10})[0] == 409
        assert request(method="POST", data=registration)[0] == 200
        assert request()[1]["last_test"] == "scheduled"
        assert admin(state, "apns-test", identifier, "sandbox") == {"error": "TEST_PENDING"}
        assert request(method="POST", data={**registration, "token": "cd" * 32})[0] == 200
        assert "last_test" not in request()[1]
        test_id = admin(state, "apns-test", identifier, "sandbox")["test_id"]
        snapshot = admin(state, "apns-status")
        assert snapshot["topic"] == "dev.fixture.app"
        row, = snapshot["devices"]
        assert row["id"] == identifier and row["test_id"] == test_id and row["result"] == "scheduled"
        assert not row["opened"] and "token" not in row and "receipt" not in row
        assert request("/test", "POST", {"delay_seconds": 10})[0] == 409
        assert http(origin, context, path + "/opened", "POST", {"receipt": test_id})[0] == 401
        assert request("/opened", "POST", {"receipt": test_id})[0] == 409
        assert request()[1]["opened"] is False
        assert "test_receipt" not in request()[1]
        print("PASS private scheduling, rotation, duplicate suppression and rejection of forged taps")
        assert request(method="DELETE")[0] == 200
        assert registrations() == dict(apple=False, firebase=False)
        print("PASS APNs and Firebase provider discovery, registration and removal over paired HTTPS")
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
