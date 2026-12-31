"""Paired gateway to real publisher with an isolated loopback Appium protocol fixture."""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from multiprocessing import get_context
import threading
from PIL import Image

from share_simulator import LocalDriver, Simulator, serve
from test_native_agent_smoke import until


def _publish(state, platform, port):
    driver = LocalDriver(port, platform, "test-device")
    serve(state, "default", platform, Simulator(driver, control=platform == "ios"))


def exercise_simulator(state, paired, scope):
    recording = []
    pixels = io.BytesIO()
    Image.new("RGB", (400, 800), "#0077aa").save(pixels, "PNG")

    class Driver(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def answer(self, value):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(json.dumps({"value": value}).encode())

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.path == "/session":
                self.answer({"sessionId": "test", "capabilities": body["capabilities"]["alwaysMatch"]})
            else:
                assert self.path == "/session/test/actions"
                recording.append(body["actions"][0]["actions"])
                self.answer(None)

        def do_GET(self):
            if self.path == "/session/test/window/rect":
                self.answer({"width": 200, "height": 400})
            else:
                assert self.path == "/session/test/screenshot"
                self.answer(base64.b64encode(pixels.getvalue()).decode())

    def catalog():
        return paired("page.list", scope, target="default")["simulators"]

    with ThreadingHTTPServer(("127.0.0.1", 0), Driver) as http:
        threading.Thread(target=http.serve_forever, daemon=True).start()
        for platform in ("ios", "android"):
            process = get_context("spawn").Process(target=_publish, args=(state, platform, http.server_port))
            process.start()
            try:
                until(lambda: platform in catalog() or not process.is_alive())
                assert platform in catalog()
                def device(peer=False, **fields):
                    return paired("simulator.preview", {**scope, "platform": platform, **fields},
                                  target="default", other_device=peer)

                def denied(error, **fields):
                    try:
                        device(**fields)
                    except RuntimeError as exc:
                        assert str(exc).endswith(error), exc
                    else:
                        raise AssertionError(error)
                denied("PREVIEW_ACCESS_DENIED", thread_id="not-exposed")
                first = device()
                assert base64.b64decode(first["data"]).startswith(b"\xff\xd8")
                denied("PREVIEW_IN_USE", peer=True)
                tap = dict(action="tap", frame=first["frame"], x=1.0, y=0.0)
                if platform == "ios":
                    denied("INVALID_REQUEST", **{**tap, "x": 1.1})
                    second = device(**tap)
                    assert recording[0][0]["x"] == 199 and recording[0][0]["y"] == 0
                    denied("STALE_PREVIEW", **tap)
                    device(action="swipe", frame=second["frame"], x=0.2, y=0.5, end_x=1, end_y=1)
                    assert len(recording) == 2 and recording[-1][2]["y"] == 399
                else:
                    denied("PREVIEW_ACCESS_DENIED", **tap)
                paired.set_access("view")
                denied("DEVICE_READ_ONLY")
                paired.set_access("control")
            finally:
                process.terminate()
                process.join(timeout=4)
            assert len(recording) == 2
        http.shutdown()
    print("PASS paired simulator previews, scoped owner, taps, swipe, read-only, replay and revocation (fixture driver)")


def test_virtual_device_selection():
    from unittest.mock import patch
    from share_simulator import verify_virtual

    udid = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    with patch("share_simulator.subprocess.check_output") as command:
        command.return_value = json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
            {"udid": udid, "state": "Booted"}]}})
        verify_virtual("ios", udid)
        command.return_value = "1\n"
        verify_virtual("android", "emulator-5554")
        for platform, device, result in [
            ("ios", udid, '{"devices":{}}'),
            ("android", "emulator-5554", "0"),
            ("android", "physical-device", "1"),
        ]:
            command.return_value = result
            try:
                verify_virtual(platform, device)
            except ValueError:
                continue
            raise AssertionError("Accepted unverified simulator")


def test_expiry_resize_and_uncertain_gesture():
    from unittest.mock import Mock, patch

    driver = Mock()
    driver.size.return_value = (200, 400)
    pixels = io.BytesIO()
    Image.new("RGB", (200, 400)).save(pixels, "PNG")
    driver.capture.return_value = pixels.getvalue()
    publisher = Simulator(driver, control=True)

    def tap():
        frame = publisher.respond({"scope": "a"})["frame"]
        return dict(scope="a", action="tap", frame=frame, x=0.5, y=0.5)

    stale = {"error": "STALE_PREVIEW"}
    with patch("share_simulator.time.monotonic", return_value=100) as timer:
        action = tap()
        timer.return_value = 115
        assert publisher.respond(action) == stale
    action = tap()
    driver.size.return_value = (400, 200)
    assert publisher.respond(action) == stale
    driver.gesture.assert_not_called()
    driver.size.return_value = (200, 400)
    driver.gesture.side_effect = TimeoutError
    action = tap()
    try:
        publisher.respond(action)
    except TimeoutError:
        pass
    else:
        raise AssertionError("Expected an interrupted gesture")
    assert publisher.respond(action) == stale
    driver.gesture.assert_called_once()


if __name__ == "__main__":
    test_virtual_device_selection()
    test_expiry_resize_and_uncertain_gesture()
    print("PASS virtual selection, expiry, rotation and no repeated gesture on uncertain delivery")
