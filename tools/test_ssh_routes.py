"""Exercise both generated forwards against a disposable loopback-only OpenSSH server."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import pwd
import shlex
import shutil
import socket
import ssl
import subprocess
import tempfile
import time
import urllib.request
import uuid

from websockets.sync.client import connect

from test_connection_routes import BINARY, ProbeFixture, free_port, generate_certificate
import zedlink_manager as manager


@contextmanager
def running(command, address, port):
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.PIPE, text=True)
    try:
        for _ in range(100):
            if process.poll() is not None:
                raise RuntimeError(process.stderr.read())
            try:
                with socket.create_connection((address, port), timeout=0.2):
                    break
            except OSError:
                time.sleep(0.05)
        else:
            raise TimeoutError(f"{command[0]} did not start")
        yield
    finally:
        process.terminate()
        process.communicate(timeout=5)


def exercise(root):
    sshd = shutil.which("sshd")
    if not sshd or os.getuid() == 0:
        raise RuntimeError("Run as an ordinary Linux user with OpenSSH server installed")
    for name in ("host", "client"):
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", root / name], check=True)
    port, ssh_port = free_port(), free_port()
    while ssh_port == port:
        ssh_port = free_port()
    user = pwd.getpwuid(os.getuid()).pw_name
    config = root / "sshd_config"
    config.write_text(f"""ListenAddress 127.0.0.1:{ssh_port}
HostKey {root}/host
PidFile {root}/pid
AllowUsers {user}
AuthorizedKeysFile {root}/client.pub
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
MaxSessions 0
AllowAgentForwarding no
AllowStreamLocalForwarding no
GatewayPorts no
PermitOpen 127.0.0.2:{port}
PermitListen 127.0.0.1:{port}
""")
    known_hosts = root / "known_hosts"
    known_hosts.write_text(f"[127.0.0.1]:{ssh_port} " + (root / "host.pub").read_text())
    cert, key = generate_certificate(root)
    context = ssl.create_default_context(cafile=str(cert))
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=context))
    url = f"https://localhost:{port}"
    state = root / "state"
    probe_dir = root / "probe"
    probe_dir.mkdir(mode=0o700)
    probe = ProbeFixture(probe_dir / "zedlink.sock")
    try:
        with running([sshd, "-D", "-e", "-f", config], "127.0.0.1", ssh_port), \
                running([str(BINARY), "serve", f"127.0.0.2:{port}", cert, key, probe.path, state],
                        "127.0.0.2", port):
            device = None
            for provider in ("ssh-local", "ssh-reverse"):
                route = dict(id=provider, provider=provider, bind=f"127.0.0.2:{port}", url=url,
                             cert=str(cert), key=str(key))
                if provider == "ssh-reverse":
                    route.update(origin_tls_name="localhost", url="https://relay.example.test")
                path = manager.write_frontend_template(manager.validate_route(route), root)
                # Parse the generated command without a shell. Replace the placeholder with the fixture.
                lines = [s.removeprefix("# ") for s in path.read_text().splitlines()]
                start = next(i for i, s in enumerate(lines) if s.startswith("ssh -N "))
                argv = shlex.split(lines[start].removesuffix("\\") + lines[start + 1])[:-1]
                argv += ["-F", "/dev/null", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
                         "-o", "IdentityAgent=none", "-o", "GlobalKnownHostsFile=/dev/null",
                         "-o", f"UserKnownHostsFile={known_hosts}", "-i", root / "client",
                         "-p", str(ssh_port), f"{user}@127.0.0.1"]
                with running(argv, "127.0.0.1", port):
                    with opener.open(url + "/v1/gateway", timeout=5) as reply:
                        info = json.load(reply)
                    if device is None:
                        code = json.loads(subprocess.check_output(
                            [BINARY, "admin", state, "pair-short-code"]))["code"]
                        payload = json.dumps(dict(code=code, device_name="Temporary SSH test")).encode()
                        request = urllib.request.Request(url + "/v1/pair", data=payload,
                                                         headers={"Content-Type": "application/json"})
                        with opener.open(request, timeout=5) as reply:
                            device = json.load(reply)
                    assert info["gateway_id"] == device["gateway_id"] and info["version"] == 1
                    request = urllib.request.Request(url + "/v1/rpc",
                        data=json.dumps(dict(version=1, request_id=str(uuid.uuid4()),
                                             method="instance.list", params={})).encode(),
                        headers={"Content-Type": "application/json", "Authorization": "Bearer " + device["token"]})
                    with opener.open(request, timeout=5) as reply:
                        assert "result" in json.load(reply)
                    probe.sequence += 1
                    with connect(f"wss://localhost:{port}/v1/events?thread_id=fixture-thread", ssl=context,
                                 subprotocols=["zedlink-v1", "zedlink-token-" + device["token"]],
                                 open_timeout=5, close_timeout=2) as stream:
                        assert json.loads(stream.recv(timeout=5))["result"]["thread_id"] == "fixture-thread"
                    print(f"PASS {provider} OpenSSH loopback, HTTPS identity, authenticated RPC and WSS")
    finally:
        probe.close()


if __name__ == "__main__":
    # OpenSSH checks every parent of AuthorizedKeysFile. Keep strict modes on.
    with tempfile.TemporaryDirectory(prefix=".zedlink-ssh-", dir=Path.home()) as directory:
        exercise(Path(directory))
