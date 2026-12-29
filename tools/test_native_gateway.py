"""Exercise the built host gateway with disposable TLS and native local IPC, without an editor."""

import contextlib
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import uuid


ROOT = Path(__file__).resolve().parents[1]
BINARY = (
    ROOT
    / "gateway/target/debug"
    / ("zedlink-gateway.exe" if os.name == "nt" else "zedlink-gateway")
)


def exercise(root):
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    bind = f"127.0.0.1:{port}"
    cert, key = root / "cert.pem", root / "key.pem"
    subprocess.run(
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-keyout",
            key,
            "-out",
            cert,
            "-days",
            "1",
            "-subj",
            "/CN=localhost",
            "-addext",
            "subjectAltName=DNS:localhost",
        ],
        check=True,
        stderr=subprocess.DEVNULL,
    )
    key.chmod(0o600)
    state = root / "host"
    if os.name == "nt":
        project = root / "empty"
        project.mkdir()
        subprocess.run(
            [
                "pwsh",
                "-NoProfile",
                "-NonInteractive",
                "-File",
                ROOT / "tools/Start-ZedLinkNative.ps1",
                "Initialize",
                "-State",
                state,
                "-Project",
                project,
                "-Bind",
                bind,
                "-Certificate",
                cert,
                "-PrivateKey",
                key,
            ],
            check=True,
        )
        cert, key = state / "tls.crt", state / "tls.key"
    else:
        state.mkdir(mode=0o700)
        for name in ("gateway", "probe"):
            (state / name).mkdir(mode=0o700)
    env = {k: v for k, v in os.environ.items() if not k.startswith("ZEDLINK_")}
    assert len(os.fsencode(state / "gateway/admin.sock")) < 104
    client = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(
            context=ssl.create_default_context(cafile=str(cert))
        ),
    )

    def api(path, body=None, token=None):
        request = urllib.request.Request(
            f"https://localhost:{port}/v1/" + path,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Content-Type": "application/json"},
        )
        if token is not None:
            request.add_header("Authorization", "Bearer " + token)
        try:
            with client.open(request, timeout=5) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as error:
            return error.code, None

    def admin(*args):
        return json.loads(
            subprocess.check_output(
                [BINARY, "admin", state / "gateway", *args],
                env=env,
                timeout=8,
                stderr=subprocess.PIPE,
            )
        )

    @contextlib.contextmanager
    def serve():
        process = subprocess.Popen(
            [
                BINARY,
                "serve",
                bind,
                cert,
                key,
                state / "probe/zedlink.sock",
                state / "gateway",
            ],
            env=env,
        )
        try:
            deadline = time.monotonic() + 30
            last_error = None
            while True:
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("Native gateway failed to become ready") from last_error
                try:
                    admin("devices")
                    status, info = api("gateway")
                    assert status == 200 and info["version"] == 1
                    break
                except subprocess.CalledProcessError as exc:
                    # Only the readiness check runs here. Never log admin responses.
                    last_error = RuntimeError(exc.stderr.decode(errors="replace")[:300])
                    time.sleep(0.2)
                except urllib.error.URLError as exc:
                    last_error = exc
                    time.sleep(0.2)
            yield info["gateway_id"]
            assert admin("shutdown")["stopping"]
            process.wait(timeout=12)
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=8)

    with serve() as identity:
        code = admin("pair-short-code")["code"]
        body = {"code": code, "device_name": "Disposable native check"}
        status, device = api("pair", body)
        assert status == 200 and device["gateway_id"] == identity
        assert api("pair", body)[0] != 200
        token = device["token"]

        def registry():
            rid = str(uuid.uuid4())
            status, response = api(
                "rpc",
                dict(version=1, request_id=rid, method="instance.list", params={}),
                token,
            )
            assert status == 200 and response["request_id"] == rid
            return response["result"]

        assert registry()["targets"][0]["available"] is False
        assert admin("access", device["device_id"], "view")["read_only"]
        assert registry()["read_only"]
    with serve() as restarted:
        assert restarted == identity and registry()["read_only"]
        admin("revoke", device["device_id"])
        assert (
            api(
                "rpc",
                dict(
                    version=1,
                    request_id=str(uuid.uuid4()),
                    method="instance.list",
                    params={},
                ),
                token,
            )[0]
            == 401
        )
    print(
        "PASS native IPC, TLS, one-use pairing, offline discovery, role persistence, restart and revocation"
    )


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory(
        prefix="zl-", dir=None if os.name == "nt" else "/var/tmp"
    ) as directory:
        exercise(Path(directory))
