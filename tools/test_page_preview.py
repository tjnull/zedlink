"""Opt-in Firefox check invoked by ZEDLINK_TEST_PAGE=1 test_acp_chat_review.py."""
import base64
import io
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
import threading

from PIL import Image
from share_localhost import page_url, publisher_path
from test_native_agent_smoke import until
from test_gateway_transport import admin


def exercise_preview(directory, paired, scope):
    submissions = []
    outside = []
    class Site(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            submissions.append(self.rfile.read(int(self.headers["Content-Length"])))
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b'<a href="/">Saved</a>')

        def do_GET(self):
            if self.path.startswith("/outside"):
                outside.append(1)
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            if self.path == "/form":
                self.wfile.write(b'<form method=post action="/save"><input name=note><input type=password disabled>'
                                 b'<select name=kind><option>First</option><option>Second</option></select>'
                                 b'<button>Send</button></form>')
                return
            self.wfile.write(b'<body style="margin:0"><script>document.body.style.background="#008080"</script></body>')

            other = f"http://localhost:{self.server.server_port}/outside"
            self.wfile.write(f'<a href="/form">Form</a> <a href="{other}">Outside</a>'
                             f'<button onclick="fetch(\'{other}\')">Check</button>'.encode())

    def preview(url, other_device=False, **overrides):
        return paired("page.preview", {**scope, "url": url, **overrides}, target="default", other_device=other_device)

    def rejected(url, code, **overrides):
        try:
            preview(url, **overrides)
        except RuntimeError as error:
            assert str(error).endswith(code), error
        else:
            raise AssertionError("Expected preview rejection")

    with ThreadingHTTPServer(("127.0.0.1", 0), Site) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}"
        state = directory / "gateway"
        path = publisher_path(state, "default", page_url(url))
        process = subprocess.Popen([sys.executable, Path(__file__).with_name("share_localhost.py"),
                                    "--state-dir", state, "--target", "default", url])
        try:
            until(lambda: path.is_socket() or process.poll() is not None)
            assert path.is_socket(), "Publisher failed"
            assert "page.preview" in paired("instance.info")["capabilities"]
            def pages():
                return paired("page.list", scope, target="default")["pages"]
            until(lambda: pages() == [{"url": url + "/", "interactive": False}])
            for suffix in ("", "/"):
                result = preview(url + suffix)
                assert result["mime_type"] == "image/jpeg"
                image = Image.open(io.BytesIO(base64.b64decode(result["data"])))
                red, green, blue = image.getpixel((100, 100))
                assert red < 10 and abs(green - 128) < 10 and abs(blue - 128) < 10
            device, = admin(state, "devices")["devices"]
            assert admin(state, "access", device["id"], "view")["updated"]
            assert "page.preview" not in paired("instance.info")["capabilities"]
            rejected(url, "DEVICE_READ_ONLY")
            assert admin(state, "access", device["id"], "control")["updated"]
            rejected(url, "PREVIEW_ACCESS_DENIED", thread_id="unexposed")
            rejected(url, "PREVIEW_ACCESS_DENIED", epoch="old")
            rejected(url + "/different", "PAGE_NOT_SHARED")
            rejected("https://example.com/", "INVALID_PREVIEW_URL")
        finally:
            process.terminate()
            process.wait(timeout=12)
        assert not path.exists() and not pages()
        rejected(url, "PAGE_NOT_SHARED")
        print("PASS local JS page via paired Zed session, recapture, exact URL, stale scope, exposure and stop sharing")

        live = path.with_name("live-" + path.name[5:])
        process = subprocess.Popen([sys.executable, Path(__file__).with_name("share_localhost.py"),
                                    "--interactive", "--state-dir", state, "--target", "default", url])
        def act(frame, action, **fields):
            return preview(url, interactive=True, frame=frame["frame"], action=action, **fields)
        try:
            until(lambda: live.is_socket() or process.poll() is not None)
            assert live.is_socket()
            until(lambda: pages() == [{"url": url + "/", "interactive": True}])
            rejected(url, "PAGE_NOT_SHARED")
            rejected(url, "PREVIEW_ACCESS_DENIED", interactive=True, epoch="wrong")
            first = preview(url, interactive=True)
            rejected(url, "PREVIEW_IN_USE", interactive=True, other_device=True)
            assert [c["label"] for c in first["controls"]] == ["Form", "Check"]
            second = act(first, "click", index=1)
            rejected(url, "STALE_PREVIEW", interactive=True, frame=first["frame"], action="click", index=0)
            assert not outside
            form = act(second, "click", index=0)
            previous = act(form, "back")
            assert previous["path"] == first["path"]
            form = act(previous, "forward")
            rejected(url, "STALE_PREVIEW", interactive=True, frame=previous["frame"], action="forward")
            assert form["path"] == "/form" and [c["kind"] for c in form["controls"]] == ["text","select","click"]
            form = act(form, "text", index=0, value="Hello")
            form = act(form, "select", index=1, option=1)
            sent = act(form, "click", index=2)
            assert sent["path"] == "/save"
            rejected(url, "STALE_PREVIEW", interactive=True, frame=form["frame"], action="click", index=2)
            assert submissions == [b"note=Hello&kind=Second"]
            assert act(sent, "back")["path"] == "/form"
            assert not outside
            print("PASS interactive navigation, form submission, single-use frames and blocked second origin")
        finally:
            process.terminate()
            process.wait(timeout=15)
            server.shutdown()
    from test_simulator_preview import exercise_simulator
    exercise_simulator(state, paired, scope)
