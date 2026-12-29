#!/usr/bin/env python3
"""Deterministic multi-route gateway and manager tests using loopback only."""

import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import ssl
import urllib.error
import urllib.request
import uuid
from unittest.mock import patch
from websockets.sync.client import connect
from websockets.exceptions import ConnectionClosed, InvalidStatus

from test_gateway_transport import BINARY, ProbeFixture
import zedlink_manager as manager
from connection_support import endpoint_check


def free_port() -> int:
    with socket.socket() as candidate:
        candidate.bind(("127.0.0.1", 0))
        return candidate.getsockname()[1]


def generate_certificate(root: Path) -> tuple[Path, Path]:
    cert = root / "cert.pem"
    key = root / "key.pem"
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
         "-keyout", str(key), "-out", str(cert), "-days", "1",
         "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
        check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.chmod(key, 0o600)
    return cert, key


def request_identity(cert: Path, port: int) -> str:
    response = subprocess.check_output(
        ["curl", "--silent", "--show-error", "--fail", "--noproxy", "*",
         "--cacert", str(cert), f"https://localhost:{port}/v1/gateway"],
        text=True, timeout=5)
    return json.loads(response)["gateway_id"]


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="zedlink-routes.") as temporary:
        root = Path(temporary)
        project = root / "project"
        project.mkdir()
        state = root / "state"
        state.mkdir(mode=0o700)
        (state / "gateway").mkdir(mode=0o700)
        probe_dir = root / "probe"
        probe_dir.mkdir(mode=0o700)
        probe = ProbeFixture(probe_dir / "zedlink.sock")
        cert, key = generate_certificate(root)
        occupied = socket.socket()
        occupied.bind(("127.0.0.1", 0))
        occupied.listen()
        first, second = free_port(), occupied.getsockname()[1]
        legacy = {
            "project_root": str(project), "state_dir": str(state),
            "bind": f"127.0.0.1:{first}", "url": f"https://localhost:{first}",
            "cert": str(cert), "key": str(key), "zed_user_data_dir": "",
        }
        migrated = manager.validate(legacy)
        assert migrated["version"] == 2
        assert migrated["routes"][0]["id"] == "primary"
        migrated["routes"].append({
            "id": "loopback-two", "label": "Second loopback", "provider": "custom",
            "kind": "direct_tls", "bind": f"127.0.0.1:{second}",
            "url": f"https://localhost:{second}", "cert": str(cert), "key": str(key),
            "enabled": True,
        })
        configured = manager.validate(migrated)
        listener_file = manager.write_listener_file(configured)
        assert listener_file.stat().st_mode & 0o077 == 0
        listeners = json.loads(listener_file.read_text())
        assert [entry["id"] for entry in listeners["listeners"]] == ["primary", "loopback-two"]
        assert [entry["url"] for entry in listeners["listeners"]] == [
            f"https://localhost:{first}", f"https://localhost:{second}"]
        offline_dir = root / "offline-probe"
        offline_dir.mkdir(mode=0o700)
        configured["targets"][0]["probe"] = str(probe.path)
        configured["targets"].append({
            "id": "offline", "label": "Offline Zed",
            "probe": str(offline_dir / "zedlink.sock"),
        })
        configured = manager.validate(configured)
        target_file = manager.write_target_file(configured)
        assert target_file.stat().st_mode & 0o077 == 0
        assert [entry["id"] for entry in json.loads(target_file.read_text())["targets"]] == ["default", "offline"]

        # Simulate an unavailable second interface without changing the host network.
        with socket.socket() as busy:
            busy.bind(("127.0.0.1", first))
            busy.listen()
            failed = subprocess.run(
                [str(BINARY), "serve-targets", str(listener_file), str(target_file), str(state / "gateway")],
                capture_output=True, text=True, timeout=5)
            assert failed.returncode != 0 and "no configured TLS address is available" in failed.stderr
        server = subprocess.Popen(
            [str(BINARY), "serve-targets", str(listener_file), str(target_file),
             str(state / "gateway")], stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE, text=True)
        try:
            for _ in range(100):
                if (state / "gateway/admin.sock").exists():
                    try:
                        first_identity = request_identity(cert, first)
                        break
                    except subprocess.CalledProcessError:
                        pass
                if server.poll() is not None:
                    raise RuntimeError(f"gateway exited early: {server.stderr.read()}")
                time.sleep(0.05)
            else:
                raise RuntimeError("multi-route gateway did not become ready")
            context = ssl.create_default_context(cafile=str(cert))
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=context))
            with opener.open(f"https://localhost:{first}/v1/gateway", timeout=5) as response:
                assert json.load(response)["route_origins"] == [configured["routes"][0]["url"]]
            with patch.dict(os.environ, {"SSL_CERT_FILE": str(cert)}):
                active, waiting = manager.route_checks(configured)
                assert active["host_ready"] and not waiting["host_ready"]
                assert active["primary"] and waiting["enabled"] and not waiting["primary"]
                assert waiting["checks"][0]["check"] == "listener"
                with patch.object(manager, "primary_https_status", side_effect=AssertionError("unbound probe")):
                    status = manager.gateway_status(dict(configured, primary_route_id="loopback-two"))
                assert [row["bound"] for row in status["routes"]] == [True, False]
                assert status["gateway"]["https_state"] == "unreachable"
            blocked = subprocess.run(
                ["python3", str(manager.ROOT / "tools/pair_phone.py"), configured["routes"][1]["url"],
                 str(state / "gateway"), "--mode", "terminal", "--no-open"],
                capture_output=True, timeout=5)
            assert blocked.returncode != 0 and b"listener is unavailable" in blocked.stderr
            def https_post(path: str, payload: dict, token: str | None = None, port: int = first) -> dict:
                request = urllib.request.Request(f"https://localhost:{port}{path}",
                    data=json.dumps(payload).encode(), headers={"Content-Type": "application/json"})
                if token: request.add_header("Authorization", "Bearer " + token)
                with opener.open(request, timeout=5) as response:
                    return json.load(response)
            code = json.loads(subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "pair-short-code"], text=True))["code"]
            paired = https_post("/v1/pair", {"code": code, "device_name": "Disposable readiness test"})
            del code
            def verify_paired_access() -> None:
                response = https_post("/v1/rpc", {"version": 1, "request_id": str(uuid.uuid4()),
                    "method": "instance.list", "params": {}}, paired["token"])
                assert "result" in response and "error" not in response, "paired access lost"
            verify_paired_access()
            sent = {"version": 1, "request_id": "cross-route-send", "method": "thread.send",
                    "params": {"thread_id": "fixture-thread", "text": "harmless fixture"}}
            assert https_post("/v1/rpc", sent, paired["token"])["result"]["outcome"] == "unknown"
            assert probe.accepted == 1
            occupied.close()
            for _ in range(100):
                if manager.admin(state, "devices")["listeners"][1]["bound"]:
                    break
                time.sleep(0.1)
            else:
                raise AssertionError("second listener did not recover")
            second_identity = request_identity(cert, second)
            assert first_identity == second_identity
            lookup = {"version": 1, "request_id": "cross-route-lookup", "method": "request.status",
                      "params": {"original_request_id": sent["request_id"]}}
            pending = https_post("/v1/rpc", lookup, paired["token"], second)["result"]
            assert pending["known"] and pending["outcome"] == "unknown"
            # Exercise an explicit duplicate request. Clients must reconcile before any retry.
            assert https_post("/v1/rpc", sent, paired["token"], second)["result"]["outcome"] == "unknown"
            assert probe.accepted == 1
            probe.sequence += 1
            with connect(f"wss://localhost:{second}/v1/events?thread_id=fixture-thread",
                         ssl=context, subprotocols=["zedlink-v1", "zedlink-token-" + paired["token"]],
                         open_timeout=5, close_timeout=2) as stream:
                assert stream.subprotocol == "zedlink-v1"
                assert json.loads(stream.recv(timeout=5))["result"]["thread_id"] == "fixture-thread"
                assert stream.ping().wait(timeout=3)
            verify_paired_access()
            with patch.dict(os.environ, {"SSL_CERT_FILE": str(cert)}):
                for route in configured["routes"]:
                    assert endpoint_check(route, first_identity)["host_ready"]
                    assert not endpoint_check(route)["host_ready"]
                    assert not endpoint_check(route, str(uuid.uuid4()))["host_ready"]
            first_info = json.loads(subprocess.check_output(
                ["curl", "--silent", "--show-error", "--fail", "--noproxy", "*",
                 "--cacert", str(cert), f"https://localhost:{first}/v1/gateway"],
                text=True, timeout=5))
            assert first_info["route_origins"] == sorted([
                f"https://localhost:{first}", f"https://localhost:{second}"])
            assert manager.bridge_status(list(reversed(configured["targets"]))) == [False, True]
            # Use the real Worker handler with a local HTTPS gateway. The Access
            # layer and Cloudflare's WebSocket runtime still require live tests.
            challenge = json.loads(subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "pair-short-code"], text=True))
            subprocess.run(["node", str(manager.ROOT / "tools/test_worker_gateway.mjs")],
                           input=json.dumps({"origin": configured["routes"][1]["url"],
                                             "gateway": first_identity, "code": challenge["code"]}),
                           env={**os.environ, "NODE_EXTRA_CA_CERTS": str(cert)},
                           text=True, check=True, timeout=15)
            del challenge
            with patch.object(manager, "tailscale_preflight", return_value=("127.0.0.1", "localhost")), \
                 patch.object(manager, "tailscale_dns_preferences", return_value=(True, True)), \
                 patch.dict(os.environ, {"SSL_CERT_FILE": str(cert), "CURL_CA_BUNDLE": str(cert)}):
                checked = manager.tailscale_connection_checks(configured)
                assert checked["host_ready"], checked
                assert checked["phone_verified"] is False
                assert next(row for row in checked["checks"] if row["check"] == "identity")["status"] == "pass"
                replacement = root / "replacement"
                replacement.mkdir()
                replacement_cert, replacement_key = generate_certificate(replacement)
                trust_bundle = root / "test-trust-bundle.pem"
                trust_bundle.write_text(cert.read_text() + replacement_cert.read_text())
                changed = json.loads(json.dumps(configured))
                changed["routes"][0].update(cert=str(replacement_cert), key=str(replacement_key))
                with patch.dict(os.environ, {"SSL_CERT_FILE": str(trust_bundle), "CURL_CA_BUNDLE": str(trust_bundle)}):
                    stale = manager.tailscale_connection_checks(changed)
                    assert stale["host_ready"] is False
                    assert next(row for row in stale["checks"] if row["check"] == "loaded_certificate")["status"] == "fail"
            duplicate = subprocess.run(
                [str(BINARY), "serve-targets", str(listener_file), str(target_file),
                 str(state / "gateway")], capture_output=True, text=True, timeout=5)
            assert duplicate.returncode != 0
            assert "already owns this state directory" in duplicate.stderr
            admin = subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "devices"],
                text=True, timeout=5)
            assert json.loads(admin)["gateway_id"] == first_identity
            reloaded = subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "reload-tls"],
                text=True, timeout=5)
            assert json.loads(reloaded) == {
                "reloaded": True, "listeners": ["primary", "loopback-two"]}
            verify_paired_access()
            retained = json.loads(subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "devices"], text=True))
            assert retained["gateway_id"] == first_identity
            assert any(device["id"] == paired["device_id"] for device in retained["devices"])
            device_id = paired["device_id"]
            def set_policy(targets, lifetime="never"):
                return manager.configure_device_policy(configured, device_id, targets, lifetime)

            def denied(payload, status=403):
                for port in (first, second):
                    try:
                        https_post("/v1/rpc", payload, paired["token"], port)
                    except urllib.error.HTTPError as error:
                        assert error.code == status
                        error.close()
                    else:
                        raise AssertionError("request outside device policy was accepted")

            def open_events():
                return connect(f"wss://localhost:{second}/v1/events?thread_id=fixture-thread&target_id=default",
                               ssl=context, subprotocols=["zedlink-v1", "zedlink-token-" + paired["token"]],
                               open_timeout=5, close_timeout=2)
            probe.sequence += 1
            with open_events() as stream:
                assert "result" in json.loads(stream.recv(timeout=5))
                set_policy("only:offline")
                try:
                    while True:
                        stream.recv(timeout=5)
                except ConnectionClosed:
                    pass
            try:
                with open_events():
                    raise AssertionError("forbidden WebSocket opened")
            except InvalidStatus as error:
                assert error.response.status_code == 403
            listing = dict(version=1, request_id="scope-list", method="instance.list", params={"include_sessions": True})
            scoped = https_post("/v1/rpc", listing, paired["token"])["result"]
            assert [item["target_id"] for item in scoped["targets"]] == ["offline"]
            assert scoped["default_target_id"] == "offline" and "desktop_projects" not in scoped
            for method in ("thread.send", "session.resume", "desktop.open", "machine.wake", "instance.info"):
                denied(dict(sent, method=method, target_id="default"))
            denied(sent)
            assert probe.accepted == 1
            set_policy("none")
            assert not https_post("/v1/rpc", listing, paired["token"])["result"]["targets"]
            set_policy("only:default")
            assert https_post("/v1/rpc", lookup, paired["token"])["result"]["known"]
            assert manager.admin(state, "access", device_id, "view")["updated"]
            denied(sent)
            assert manager.admin(state, "access", device_id, "control")["updated"]
            expires = set_policy("only:default", "1")["expires_at"]
            time.sleep(max(0, expires - time.time()) + 0.1)
            denied(listing, 401)
            set_policy("all")
            verify_paired_access()
            assert manager.admin(state, "revoke", paired["device_id"])["revoked"]
            history = manager.admin(state, "access-history")["changes"]
            assert all(set(row) == {"device_id", "at", "action"} for row in history)
            assert [row["action"] for row in history if row["device_id"] == device_id] == [
                "pair", "policy", "policy", "policy", "view", "control", "policy", "policy", "revoke"]
            for port in (first, second):
                try:
                    https_post("/v1/rpc", lookup, paired["token"], port)
                except urllib.error.HTTPError as error:
                    assert error.code == 401
                    error.close()
                else:
                    raise AssertionError("revoked device retained access through another route")
            stopped = subprocess.check_output(
                [str(BINARY), "admin", str(state / "gateway"), "shutdown"],
                text=True, timeout=5)
            assert json.loads(stopped)["stopping"] is True
            assert server.wait(timeout=5) == 0
        finally:
            occupied.close()
            if server.poll() is None:
                server.terminate()
                server.communicate(timeout=3)
            probe.close()

        proxy = dict(configured["routes"][0])
        proxy.update(id="cloudflare", label="Cloudflare", provider="cloudflare",
                     kind="proxy_tls", bind=f"127.0.0.1:{free_port()}",
                     url="https://zedlink.example.test", origin_tls_name="localhost")
        proxy = manager.validate_route(proxy)
        template = manager.write_frontend_template(proxy, state)
        assert template and "originServerName: localhost" in template.read_text()
        assert "noTLSVerify" not in template.read_text()
        original = template.read_bytes()
        for bad in ("zedlink.example.test", "host:443", "https://invalid", "test\ninvalid"):
            try:
                manager.write_frontend_template(proxy, state, tunnel_host=bad)
            except ValueError:
                pass
            else:
                raise AssertionError("invalid Worker upstream was accepted")
        worker = manager.write_frontend_template(proxy, state, tunnel_host="origin.example.test")
        assert template.read_bytes() == original and worker.parent != template.parent
        assert "hostname: origin.example.test" in worker.read_text()
        assert "originServerName: localhost" in worker.read_text()
        assert "noTLSVerify" not in worker.read_text()
        config = json.loads((worker.parent / "wrangler.jsonc").read_text())
        assert config["vars"] == {"ZEDLINK_PUBLIC_ORIGIN": proxy["url"],
                                  "ZEDLINK_ORIGIN": "https://origin.example.test"}
        assert not config["workers_dev"] and not config["preview_urls"]
        for filename in ("worker.mjs", "wrangler.jsonc", "README.md"):
            generated = worker.parent / filename
            assert generated.is_file() and generated.stat().st_mode & 0o077 == 0

        invalid = dict(proxy, bind=f"192.168.1.5:{free_port()}")
        try:
            manager.validate_route(invalid)
        except ValueError as error:
            assert "loopback" in str(error)
        else:
            raise AssertionError("public frontend origin accepted a non-loopback bind")

    print("PASS: listener recovery, cross-route replay, revocation, WSS, HTTPS identity, TLS reload, multi-target manifest and shutdown")


if __name__ == "__main__":
    main()
