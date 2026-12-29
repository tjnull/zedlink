"""Disposable TLS fixtures, not provider or native-Zed validation."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import patch

import connection_support as support
import zedlink_manager as manager

IDENTITY = "00000000-0000-0000-0000-000000000001"


class DiscoveryTests(unittest.TestCase):
    def test_zerotier_requires_one_private_network_and_address(self):
        row = dict(status="OK", type="PRIVATE", assignedAddresses=["10.17.3.1/24", "fe80::1/64"])
        for networks, expected in (
            ([row], "10.17.3.1"), ([dict(row, assignedAddresses=["fd10::1/64"])], "fd10::1"),
            ([row, row], None), ([dict(row, type="PUBLIC")], None),
            ([dict(row, status="ACCESS_DENIED")], None),
            ([dict(row, assignedAddresses=["10.0.0.1", "10.0.0.2"])], None),
            ([dict(row, assignedAddresses=["8.8.8.8", None])], None), (None, None)
        ):
            with patch.object(support.subprocess, "check_output", return_value=json.dumps(networks)) as call:
                self.assertEqual(manager.provider_defaults("zerotier"), (expected, None))
                self.assertEqual(call.call_args.args[0], ["zerotier-cli", "-j", "listnetworks"])
        with patch.object(support.subprocess, "check_output", side_effect=PermissionError):
            self.assertEqual(manager.provider_defaults("zerotier"), (None, None))

    def test_access_login_keeps_code_out_of_qr(self):
        route = {"provider": "cloudflare", "url": "https://gateway.example.test"}
        for mode in ("browser", "terminal", None):
            self.assertIn("--manual-code", manager.pairing_command(route, Path("/fixture"), mode))
            private = dict(route, provider="wireguard")
            self.assertNotIn("--manual-code", manager.pairing_command(private, Path("/fixture"), mode))

    def test_netbird_cidr_and_disconnection(self):
        status = {"netbirdIp": "100.64.10.20/16", "fqdn": "zed.netbird.cloud.",
                  "management": {"connected": True}}
        self.assertEqual(support.netbird_address(status), ("100.64.10.20", "zed.netbird.cloud"))
        for value in ({}, [], dict(status, daemonStatus="NeedsLogin"),
                      dict(status, management={"connected": False}),
                      dict(status, netbirdIp="8.8.8.8"), dict(status, netbirdIp="bad")):
            self.assertEqual(support.netbird_address(value), (None, None))
        ipv6 = dict(status, netbirdIp="", netbirdIpv6="fd00::10/64")
        self.assertEqual(support.netbird_address(ipv6)[0], "fd00::10")
        self.assertEqual(support.format_host("fd00::10"), "[fd00::10]")

    def test_wireguard_read_only_discovery_and_ambiguity(self):
        rows = [{"addr_info": [{"scope": "global", "local": "10.40.0.1"},
                               {"scope": "link", "local": "fe80::1"}]}]
        with patch.object(support.subprocess, "check_output", side_effect=["wg0\n", json.dumps(rows)]) as command:
            self.assertEqual(support.wireguard_addresses(), ["10.40.0.1"])
        self.assertEqual(command.call_args_list[0].args[0], ["wg", "show", "interfaces"])
        self.assertEqual(command.call_args_list[1].args[0], ["ip", "-json", "address", "show", "dev", "wg0"])
        with patch.object(manager, "wireguard_addresses", return_value=["10.40.0.1", "10.50.0.1"]):
            self.assertEqual(manager.wireguard_defaults(), (None, None))
        with patch.object(support.subprocess, "check_output", side_effect=PermissionError):
            self.assertEqual(support.wireguard_addresses(), [])

    def test_ipv6_settings_discovery_preserves_certificate_review(self):
        settings = {"zedlink": {"connection_provider": "wireguard", "connection_bind": "",
                                "connection_url": "https://zed.vpn.example:44680"}}
        data = {"primary_route_id": "primary", "routes": [{
            "id": "primary", "bind": "127.0.0.1:44679", "cert": "/fixture/cert",
            "key": "/fixture/key", "url": "https://localhost:44679"}]}
        with patch.object(manager, "wireguard_addresses", return_value=["fd00::10"]):
            prepared = manager.prepare_connection_settings(data, settings)
        self.assertEqual(prepared["zedlink"]["connection_bind"], "[fd00::10]:44680")
        self.assertEqual(prepared["zedlink"]["connection_url"], settings["zedlink"]["connection_url"])
        self.assertEqual(settings["zedlink"]["connection_bind"], "")


class EndpointTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="zedlink-connection-test-")
        root = Path(cls.temporary.name)
        cert, key = root / "cert.pem", root / "key.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-keyout", str(key), "-out", str(cert), "-days", "1", "-subj", "/CN=localhost",
                        "-addext", "subjectAltName=DNS:localhost"], check=True, capture_output=True)
        cls.cert = cert
        cls.requests = []
        cls.status = 200
        cls.body = json.dumps({"version": 1, "gateway_id": IDENTITY}).encode()

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                cls.requests.append((self.path, dict(self.headers)))
                self.send_response(cls.status)
                if cls.status == 302:
                    self.send_header("Location", "https://should-never-be-contacted.invalid/secret")
                self.end_headers()
                self.wfile.write(cls.body)

            def log_message(self, *args):
                pass

        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        cls.server.socket = context.wrap_socket(cls.server.socket, server_side=True)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.route = {"url": f"https://localhost:{cls.server.server_port}"}

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()
        cls.temporary.cleanup()

    def setUp(self):
        type(self).status = 200
        type(self).body = json.dumps({"version": 1, "gateway_id": IDENTITY}).encode()
        self.requests.clear()
        self.trust = patch.dict(os.environ, {"SSL_CERT_FILE": str(self.cert)})
        self.trust.start()
        self.addCleanup(self.trust.stop)

    def test_verified_same_gateway_without_credentials(self):
        result = support.endpoint_check(self.route, IDENTITY)
        self.assertTrue(result["host_ready"])
        self.assertGreaterEqual(result["elapsed_ms"], 0)
        self.assertLessEqual(result["certificate_days_remaining"], 1)
        self.assertTrue(any(item["check"] == "expiry" and item["status"] == "warn" for item in result["checks"]))
        self.assertFalse(result["phone_verified"] or result["authorization_verified"] or result["stream_verified"])
        self.assertEqual(len(self.requests), 1)
        path, headers = self.requests[0]
        self.assertEqual(path, "/v1/gateway")
        self.assertNotIn("Authorization", headers)
        self.assertNotIn("Cookie", headers)

    def test_first_run_and_reconfiguration_all_providers(self):
        self.assertEqual(manager.PROVIDERS.keys(), manager.PROVIDER_HELP.keys())
        for provider in manager.PROVIDERS:
            manual = provider in ("lan", "twingate", "custom")
            local = provider in manager.PROXY_PROVIDERS or provider == "ssh-local"
            address = "127.0.0.1" if local else "10.40.0.1"
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as folder, \
                    patch.dict(os.environ, XDG_CONFIG_HOME=folder), redirect_stdout(io.StringIO()), \
                    patch.object(manager, "tailscale_defaults", return_value=(address, "peer.test")) as tailscale, \
                    patch.object(manager, "ensure_tailscale_certificate", side_effect=AssertionError("unexpected issuance")), \
                    patch.object(manager, "zerotier_address", return_value=address), \
                    patch.object(manager, "wireguard_addresses", return_value=[address]), \
                    patch.object(manager, "netbird_defaults", return_value=(address, "localhost")):
                provider_choice = str(list(manager.PROVIDERS).index(provider) + 1)
                answers = [provider_choice, folder, str(Path(folder) / "state"), folder,
                           f"{address}:44679" if manual else ""]
                if provider in manager.PROXY_PROVIDERS:
                    answers.extend(["https://zed.example.test", "localhost"])
                else:
                    answers.append("https://localhost:44679")
                answers.extend([str(self.cert), str(self.cert.with_name("key.pem"))])
                with patch("builtins.input", side_effect=answers):
                    manager.configure()
                saved = manager.validate(manager.read_config())
                route = manager.primary_route(saved)
                self.assertEqual(route["provider"], provider)
                self.assertEqual(route["bind"], f"{address}:44679")
                self.assertTrue(route["enabled"])
                with patch("builtins.input", return_value=""):
                    manager.configure()
                self.assertEqual(manager.validate(manager.read_config()), saved)
                if provider not in ("tailscale", "headscale"):
                    tailscale.assert_not_called()
                if provider in manager.PROXY_PROVIDERS:
                    self.assertEqual(route["origin_tls_name"], "localhost")
                    self.assertEqual(route["kind"], "proxy_tls")
                wrong = dict(route, origin_tls_name="wrong.example.test") if local and provider != "ssh-local" else dict(
                    route, url="https://wrong.example.test:44679")
                with self.assertRaisesRegex(ValueError, "certificate"):
                    manager.check_route_certificate(wrong)

    def test_ssh_templates_and_local_check(self):
        port = self.server.server_port
        route = dict(id="local", provider="ssh-local", bind=f"127.0.0.1:{port}",
                     url=f"https://localhost:{port}", cert=str(self.cert), key=str(self.cert.with_name("key.pem")))
        with self.assertRaisesRegex(ValueError, "loopback"):
            manager.validate_route(dict(route, bind=f"10.1.2.3:{port}"))
        with patch.object(support.http.client.HTTPSConnection, "connect", side_effect=AssertionError("client DNS")):
            result = manager.check_route(manager.validate_route(route), IDENTITY)
        self.assertTrue(result["origin_ready"])
        self.assertEqual(result["checks"][-1]["status"], "unknown")
        with tempfile.TemporaryDirectory() as folder:
            route["bind"] = f"[::1]:{port}"
            for flag, profile in (("L", route), ("R", dict(route, id="relay", provider="ssh-reverse",
                    url="https://relay.example.test:8443", origin_tls_name="localhost"))):
                validated = manager.validate_route(profile)
                template = manager.write_frontend_template(validated, Path(folder))
                content = template.read_text()
                self.assertIn(f"-{flag} 127.0.0.1:{port}:[::1]:{port}", content)
                self.assertIn("StrictHostKeyChecking=yes", content)
                if flag == "R":
                    self.assertIn("https://relay.example.test:8443", content)
                    self.assertIn("tls_server_name localhost", content)
                self.assertNotEqual(template, manager.write_frontend_template(validated, Path(folder)))

    def test_backup_stays_disabled_and_primary_removal_requires_selection(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()), \
                patch.dict(os.environ, XDG_CONFIG_HOME=folder):
            data = manager.validate(dict(project_root=folder, state_dir=str(Path(folder) / "state"),
                                         bind="127.0.0.1:44679", url="https://localhost:44679",
                                         cert=str(self.cert), key=str(self.cert.with_name("key.pem"))))
            manager.save_config(data)
            choices = [str(list(manager.PROVIDERS).index("cloudflare") + 1), "", "", "",
                       "https://worker.example.test", "localhost", str(self.cert), str(self.cert.with_name("key.pem")), ""]
            with patch("builtins.input", side_effect=choices):
                updated = manager.add_route(data)
            self.assertFalse(updated["routes"][1]["enabled"])
            with patch("builtins.input", side_effect=["r", "1"]), self.assertRaisesRegex(ValueError, "primary"):
                manager.manage_routes(updated)
            self.assertEqual(manager.read_config(), updated)
            with patch("builtins.input", side_effect=["t", "2"]):
                manager.manage_routes(updated)
            self.assertTrue(manager.read_config()["routes"][1]["enabled"])
            self.assertEqual(manager.read_config()["primary_route_id"], data["primary_route_id"])

    def test_unavailable_backup_files_do_not_block_primary(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()):
            data = manager.validate(dict(project_root=folder, state_dir=folder,
                                         bind="127.0.0.1:44679", url="https://localhost:44679",
                                         cert=str(self.cert), key=str(self.cert.with_name("key.pem"))))
            backup = dict(data["routes"][0], id="backup", enabled=False, key=str(Path(folder) / "absent"))
            data["routes"].append(backup)
            loaded = manager.validate(data)
            self.assertEqual(len(json.loads(manager.write_listener_file(loaded).read_text())["listeners"]), 1)
            with patch("builtins.input", side_effect=["t", "2"]), self.assertRaisesRegex(ValueError, "missing"):
                manager.manage_routes(loaded)
            self.assertFalse(loaded["routes"][1]["enabled"])
            backup.update(enabled=True, key=str(self.cert.with_name("key.pem")))
            with self.assertRaisesRegex(ValueError, "unique"):
                manager.validate(data)

    def test_status_rejects_redirects_and_incompatible_versions(self):
        for status, version in ((302, 1), (200, 2), (200, True)):
            body = json.dumps(dict(version=version, gateway_id=IDENTITY))
            reply = subprocess.CompletedProcess([], 0, stdout=f"{body}\n{status}")
            with patch.object(manager.subprocess, "run", return_value=reply):
                self.assertEqual(manager.primary_https_status(dict(self.route, enabled=True), IDENTITY), "invalid")

    def test_mismatched_origin_certificate_rejected_before_activation(self):
        with self.assertRaisesRegex(ValueError, "certificate"):
            manager.check_route_certificate(dict(enabled=True, provider="cloudflare",
                origin_tls_name="wrong.example.test", cert=str(self.cert), key=str(self.cert.with_name("key.pem"))))

    def test_private_connector_tls_is_independent_of_public_access(self):
        route = dict(url="https://worker.example.test", kind="proxy_tls", origin_tls_name="localhost",
                     bind=f"127.0.0.1:{self.server.server_port}")
        with patch.object(support.http.client.HTTPSConnection, "connect", side_effect=socket.gaierror):
            result = manager.check_route(route, IDENTITY)
        self.assertTrue(result["origin_ready"])
        self.assertFalse(result["host_ready"])
        self.assertEqual(self.requests[0][1]["Host"], "worker.example.test")
        self.assertEqual(result["checks"][-1]["check"], "dns")
        route.update(origin_tls_name="wrong.example.test")
        mismatch = support.endpoint_check(route, IDENTITY, local_origin=True)
        self.assertFalse(mismatch["host_ready"])
        self.assertEqual(mismatch["checks"][-1]["check"], "tls")

    def test_identity_unknown_or_mismatched_never_passes(self):
        for expected in (None, "00000000-0000-0000-0000-000000000002"):
            self.assertFalse(support.endpoint_check(self.route, expected)["host_ready"])

    def test_proxy_login_and_redirect_not_followed_or_logged(self):
        for status in (302, 401, 403):
            type(self).status = status
            type(self).body = b"secret-provider-body"
            self.requests.clear()
            result = support.endpoint_check(self.route, IDENTITY)
            self.assertEqual(len(self.requests), 1)
            self.assertFalse(result["host_ready"])
            self.assertNotIn("secret", json.dumps(result))
            self.assertEqual(result["checks"][-1]["check"], "frontend")

    def test_invalid_discovery_is_bounded(self):
        for body in (b"<html>login</html>", b"[]", b"x" * 16385,
                     b'{"version":2}', b'{"version":true}', b'{"version":1,"gateway_id":1}'):
            type(self).body = body
            result = support.endpoint_check(self.route, IDENTITY)
            self.assertFalse(result["host_ready"])
            self.assertEqual(result["checks"][-1]["check"], "protocol")

    def test_tls_mismatch(self):
        result = support.endpoint_check({"url": self.route["url"].replace("localhost", "127.0.0.1")}, IDENTITY)
        self.assertFalse(result["host_ready"])
        self.assertEqual(result["checks"][-1]["check"], "tls")

    def test_dns_failure_and_disabled_routes(self):
        with patch.object(support.http.client.HTTPSConnection, "connect", side_effect=socket.gaierror):
            self.assertEqual(support.endpoint_check(self.route)["checks"][-1]["check"], "dns")
        with patch.object(manager, "admin", side_effect=ValueError), patch.object(manager, "endpoint_check") as probe:
            results = manager.route_checks({"state_dir": self.temporary.name, "routes": [
                {"id": "disabled", "label": "Disabled", "enabled": False}]})
            self.assertEqual(results[0]["checks"][0]["status"], "skip")
            probe.assert_not_called()


if __name__ == "__main__":
    unittest.main()
