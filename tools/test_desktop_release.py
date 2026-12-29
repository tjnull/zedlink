"""No publication, real keys or installed applications."""
import tempfile
import subprocess
import os
import sys
import ssl
import threading
import urllib.error
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch
from desktop_release import BINARIES, ROOT, build, install


def test_watch(root, feed, public):
    from test_connection_routes import generate_certificate
    cert, key = generate_certificate(root)
    class Feed(SimpleHTTPRequestHandler):
        def __init__(self, *args):
            super().__init__(*args, directory=str(feed))
        def log_message(self, *args):
            pass
        def do_GET(self):
            if self.path.startswith("/redirect/"):
                self.send_response(302)
                self.send_header("Location", "/latest.json")
                self.end_headers()
                return
            super().do_GET()

    destination = root/"watch-install"
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    with ThreadingHTTPServer(("127.0.0.1",0),Feed) as server:
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        origin = f"https://localhost:{server.server_port}"
        thread = threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        try:
            with patch.dict(os.environ, SSL_CERT_FILE=str(cert)):
                for url in [origin+"/redirect",origin.replace("localhost","127.0.0.1")]:
                    try:
                        install(destination,url,public)
                    except urllib.error.URLError:
                        pass
                    else:
                        raise AssertionError("Unexpected redirect or certificate accepted")
                assert not (destination/"current.json").exists()
                process = subprocess.Popen([sys.executable,ROOT/"tools/desktop_release.py","watch",
                    destination,origin,public],stdout=subprocess.PIPE)
                try:
                    from test_native_agent_smoke import until
                    until(lambda: (destination/"current.json").exists(), timeout=10)
                    assert process.poll() is None
                    assert not install(destination,origin,public)
                finally:
                    process.terminate()
                    process.wait(timeout=5)
        finally:
            server.shutdown()
            thread.join()
    print("PASS watcher installed over trusted HTTPS, rejected redirects and wrong hostname")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        key,public=root/"signing",root/"trusted"
        subprocess.run(["openssl","genpkey","-algorithm","ED25519","-out",key],check=True)
        subprocess.run(["openssl","pkey","-in",key,"-pubout","-out",public],check=True)
        fake=root/"app"
        fake.write_bytes(b"test bundle")
        destination=root/"install"
        feed=root/"feed"
        dependent = root / "checkout-editor"
        dependent.write_bytes(b"prefix dev asset loading requires running from within the checkout suffix")
        try:
            build(feed, 1, key, dependent, fake)
        except ValueError as error:
            assert "util/debug-embed" in str(error) and not feed.exists()
        else:
            raise AssertionError("Signed an editor requiring the source checkout")
        print("PASS checkout-dependent editor rejected before signing")
        for n in [1,2]:
            current=destination/"current.json"
            previous=current.read_bytes() if current.exists() else None
            build(feed,n,key,fake,fake)
            assert install(destination,str(feed),public)
            assert not install(destination,str(feed),public)
            if previous:
                current.write_bytes(previous)
                assert install(destination,str(feed),public)
        before=(destination/"current.json").read_bytes()
        for n in [1,3,4]:
            channel=root/str(n)
            build(channel,n,key,fake,fake)
            if n==3: (channel/"latest.json").write_bytes(b"{}")
            if n==4: (channel/"4.zip").write_bytes(b"tampered")
            try:
                install(destination,str(channel),public)
            except ValueError:
                pass
            else:
                raise AssertionError("Untrusted update activated")
            assert before==(destination/"current.json").read_bytes()
        print("PASS signed installation, update, idempotency, downgrade, manifest and package tampering")
        if os.environ.get("ZEDLINK_TEST_FEED") == "1":
            test_watch(root,feed,public)
        if os.environ.get("ZEDLINK_TEST_BUNDLE") == "1":
            build(feed,5,key,ROOT/BINARIES["editor"],ROOT/BINARIES["gateway"])
            assert install(destination,str(feed),public)
            env = {k:v for k,v in os.environ.items() if not k.startswith(("ZEDLINK_", "XDG_"))}
            env.update(HOME=str(root), XDG_CONFIG_HOME=str(root/"config"))
            def run(*args):
                return subprocess.check_output([sys.executable, ROOT/"tools/desktop_release.py",
                        "run",destination,*args], env=env, cwd=root, timeout=20)
            run("host","--help")
            run("manager","--help")
            assert b"--user-data-dir" in run("editor","--help")
            from test_fcm_setup import check
            check(destination/"5"/BINARIES["gateway"])
            if os.environ.get("ZEDLINK_ISOLATED_XVFB") == "1":
                subprocess.run([sys.executable,"-c",
                    "import sys,runpy; sys.path[:0]=sys.argv[1:]; runpy.run_module('test_desktop_host', run_name='__main__')",
                    destination/"5/tools",ROOT/"tools"], cwd=root, check=True)
            print("PASS bundled editor, gateway, manager and host ·", (feed/"5.zip").stat().st_size, "bytes")


if __name__=="__main__":
    main()
