#!/usr/bin/env python3
"""Exercise Projects and Windows status against disposable loopback listeners."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
from unittest.mock import patch
import uuid

import zedlink_manager as manager
from test_connection_routes import free_port, generate_certificate
from test_zed_settings import configuration


def setup(root):
    data = configuration(root)
    cert, _ = generate_certificate(root)
    port = free_port()
    data["routes"][0].update(bind=f"127.0.0.1:{port}", url=f"https://localhost:{port}")
    os.environ.update(XDG_CONFIG_HOME=str(root), CURL_CA_BUNDLE=str(cert), NO_PROXY="localhost", no_proxy="localhost")
    manager.save_config(data)
    return manager.validate(manager.read_config())


def run(action):
    return subprocess.run([sys.executable, manager.__file__, action], check=True,
                          timeout=18, capture_output=True, text=True).stdout


def status():
    return json.loads(run("status-json"))["gateway"]


def exercise(root):
    data = setup(root)
    state = Path(data["state_dir"])
    route = manager.primary_route(data)
    assert status()["admin_state"] == "unavailable"
    with socket.socket(socket.AF_UNIX) as unexpected:
        unexpected.bind(str(state / "gateway/admin.sock"))
        unexpected.listen()
        assert manager.local_gateway_status(state)[0] == "unknown"
    assert manager.local_gateway_status(state)[0] == "unavailable"
    print("PASS unresponsive and stale sockets have different states")
    try:
        run("start-gateway-detached")
        old = manager.local_gateway_status(state)
        assert old[0] == "online" and old[1]
        current = status()
        assert current["online"] and current["https_state"] == "verified"
        assert old[1] not in json.dumps(current)
        assert not manager.gateway_status(data)["targets"][0]["online"]
        run("start-gateway-detached")
        assert manager.local_gateway_status(state) == old
        assert manager.primary_https_status(route, str(uuid.uuid4())) == "mismatch"
        assert manager.primary_https_status(route, None) == "unverified"
        with patch.dict(os.environ, CURL_CA_BUNDLE=str(root / "no-ca")):
            current = status()
            assert current["online"] and current["https_state"] == "tls_error"
        other = {**route, "url": f"https://localhost:{free_port()}"}
        assert manager.primary_https_status(other, old[1]) == "unreachable"
        with patch.object(manager, "GATEWAY", root / "missing"):
            current = manager.gateway_status(data)["gateway"]
            assert current["online"] and not current["built"] and current["https_state"] == "verified"
        print("PASS admin, HTTPS, trust, wrong identity, missing executable and offline project isolation")
        # Independent approvals from two settings windows must not overwrite each other.
        folders = [root / "windows" / name / "same-label" for name in ("one", "two")]
        for folder in folders:
            folder.mkdir(parents=True)
        processes = [subprocess.Popen([sys.executable, manager.__file__, "add-project", folder],
                                      stdout=subprocess.DEVNULL) for folder in folders]
        assert all(process.wait(timeout=20) == 0 for process in processes)
        updated = manager.validate(manager.read_config())
        assert {target["project_root"] for target in updated["targets"][1:]} == set(map(str, folders))
        assert not manager.gateway_status(updated)["projects_pending"]
        active = state / "gateway/targets.json"
        previous = active.read_bytes()
        invalid = manager.write_target_file({**updated, "targets": list(reversed(updated["targets"]))}, stage=True)
        try:
            manager.admin(state, "reload-targets")
        except (subprocess.CalledProcessError, ValueError):
            pass
        else:
            raise AssertionError("live replacement changed the default project")
        assert active.read_bytes() == previous
        invalid.unlink()
        assert manager.local_gateway_status(state) == old
        print("PASS concurrent registration, same-name folders, invalid replacement rejected")
        stamp = (state / "gateway/admin.sock").stat().st_ctime_ns
        run("restart-gateway-detached")
        assert (state / "gateway/admin.sock").stat().st_ctime_ns != stamp
        assert manager.local_gateway_status(state) == old
        assert status()["https_state"] == "verified"
    finally:
        run("stop-gateway")
    assert status()["admin_state"] == "unavailable"
    print("PASS detached start, repeated start, restart readiness, stable identity and shutdown")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="zstatus-") as folder, patch.dict(os.environ):
        exercise(Path(folder))
