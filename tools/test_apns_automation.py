"""Disposable gateway and simulated signing/receipt tests. Never send to APNs."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import uuid

import apns
import apns_install
import zedlink_manager as manager


class AutomationTests(unittest.TestCase):
    def test_manager_setup_restart_and_doctor(self):
        from test_connection_routes import free_port, generate_certificate

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            state = root / "state"
            manager.private_directory(state)
            manager.private_directory(state / "probe")
            cert, tls_key = generate_certificate(root)
            port = free_port()
            config = dict(project_root=str(root), state_dir=str(state),
                          bind=f"127.0.0.1:{port}", url=f"https://localhost:{port}",
                          cert=str(cert), key=str(tls_key))
            manager.write_private_text(root / "zedlink/config.json", json.dumps(config))
            key = root / "AuthKey_KEY1234567.p8"
            subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt",
                            "ec_paramgen_curve:P-256", "-out", key], check=True)
            key.chmod(0o644)
            env = {k: v for k, v in os.environ.items() if not k.startswith("ZEDLINK_")}
            env["XDG_CONFIG_HOME"] = directory

            def run(*args, success=True):
                process = subprocess.run([sys.executable, "-B", apns.__file__, *args],
                                         env=env, capture_output=True, text=True, timeout=20)
                self.assertEqual(process.returncode == 0, success, process.stderr)
                self.assertNotIn("PRIVATE KEY", process.stdout + process.stderr)
                self.assertNotIn(key.name, process.stdout + process.stderr)
                return process.stdout

            options = ["setup", "--skip-build", "--setup-only"]
            try:
                run(*options, "--key", key, "--team", "TEAM123456", "--topic", "dev.fixture.phone")
                self.assertEqual(key.stat().st_mode & 0o777, 0o600)
                saved = (state / "apns.json").read_text()
                self.assertEqual(json.loads(saved)["KEY_ID"], "KEY1234567")
                self.assertNotIn("PRIVATE KEY", saved)
                before = manager.paired_devices(state)["gateway_id"]
                run(*options, "--key", key, "--team", "BAD", success=False)
                self.assertEqual((state / "apns.json").read_text(), saved)
                run(*options)
                self.assertEqual(manager.paired_devices(state)["gateway_id"], before)
                self.assertIn("dev.fixture.phone", run("doctor"))
                self.assertEqual(apns.status(state)["devices"], [])
            finally:
                manager.stop_gateway(state)

    def test_simulated_receipt_and_replacement(self):
        device, run = str(uuid.uuid4()), str(uuid.uuid4())
        args = argparse.Namespace(environment="sandbox", device=device, timeout=30)

        def snapshot(result, opened=False, test_id=run):
            return dict(topic="dev.fixture.phone", devices=[dict(id=device, environment="sandbox",
                        result=result, opened=opened, test_id=test_id)])

        with patch.object(apns, "status", side_effect=[snapshot(None), snapshot("scheduled"),
                  snapshot("accepted"), snapshot("accepted", True)]), patch.object(apns.time, "sleep"), \
                patch.object(manager, "admin", return_value={"test_id": run}) as admin, patch("builtins.print"):
            apns.test(None, args)
            admin.assert_called_once_with(None, "apns-test", device, "sandbox")
        for invalid in (snapshot("accepted", True, "other"), snapshot("failed"), snapshot("expired")):
            with patch.object(apns, "status", return_value=invalid), self.assertRaises(ValueError):
                apns.wait_for_tap(None, device, run, 30)
        with patch.object(apns, "status", return_value=snapshot("accepted")), \
                patch.object(apns.time, "monotonic", side_effect=[0, 1, 32]), patch.object(apns.time, "sleep"), \
                patch("builtins.print"), self.assertRaisesRegex(ValueError, "Tap unconfirmed"):
            apns.wait_for_tap(None, device, run, 30)

    def test_staged_ios_and_simulated_entitlements(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            topic = "dev.fixture.phone"
            apns_install.stage_project(root, topic)
            self.assertIn(topic + ".watchkitapp", (root / "project.yml").read_text())
            self.assertIn("group." + topic, (root / "ZedLink/ShareInbox.swift").read_text())
            self.assertIn(topic + ".agent-summary", (root / "ZedLink/AgentSummary.swift").read_text())
            for name in ["ZedLink", "ZedLinkShare"]:
                entitlements = plistlib.loads((root / name / (name + ".entitlements")).read_bytes())
                self.assertEqual(entitlements["com.apple.security.application-groups"], ["group." + topic])
            widget = plistlib.loads((root / "ZedLinkActivity/ZedLinkActivity.entitlements").read_bytes())
            self.assertNotIn("com.apple.security.application-groups", widget)
            self.assertEqual(widget["keychain-access-groups"][1], "$(AppIdentifierPrefix)" + topic + ".agent-summary")
            with patch.object(apns_install, "verify_bundle"), patch.object(subprocess, "run"), \
                    patch.object(subprocess, "check_output") as output, patch("builtins.print"):
                def signature(suffix, environment="development"):
                    return plistlib.dumps({"aps-environment": environment,
                        "application-identifier": "TEAM123456." + topic + suffix,
                        "com.apple.developer.team-identifier": "TEAM123456",
                        "keychain-access-groups": ["TEAM123456." + topic + suffix,
                                                  "TEAM123456." + topic + ".agent-summary"] if suffix in ("", ".activity") else [],
                        "com.apple.security.application-groups": ["group." + topic] if suffix in ("", ".share") else []})
                output.side_effect = [signature(s) for s in ("", ".share", ".activity", ".watchkitapp")]
                apns_install.verify_signing(root, "TEAM123456", topic)
                bad_widget = plistlib.loads(signature(".activity"))
                bad_widget["keychain-access-groups"][0] = "TEAM123456." + topic
                output.side_effect = [signature(""), signature(".share"), plistlib.dumps(bad_widget)]
                with self.assertRaisesRegex(ValueError, "Keychain"):
                    apns_install.verify_signing(root, "TEAM123456", topic)
                output.side_effect = [signature("", "production")]
                with self.assertRaisesRegex(ValueError, "development"):
                    apns_install.verify_signing(root, "TEAM123456", topic)


if __name__ == "__main__":
    unittest.main()
