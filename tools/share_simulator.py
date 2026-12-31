#!/usr/bin/env python3
"""Share a single disposable booted iOS Simulator or Android emulator via local Appium."""
import argparse
import base64
import hashlib
import http.client
import io
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import subprocess
import time

from PIL import Image
from interactive_page import serve_control


def verify_virtual(platform, device):
    def output(*args):
        return subprocess.check_output(args, timeout=10, text=True, stderr=subprocess.DEVNULL)

    if platform == "ios" and re.fullmatch(r"[A-Fa-f0-9-]{36}", device):
        groups = json.loads(output("xcrun", "simctl", "list", "devices", "booted", "-j"))["devices"]
        if any(row["udid"] == device and row["state"] == "Booted"
               for runtime, rows in groups.items() if ".iOS-" in runtime for row in rows):
            return
    if platform == "android" and re.fullmatch(r"emulator-[0-9]{4,5}", device):
        if output("adb", "-s", device, "shell", "getprop", "ro.kernel.qemu").strip() == "1":
            return
    raise ValueError("Select a booted simulator or emulator.")


class LocalDriver:
    def __init__(self, port, platform, device):
        self.port = port
        ios = platform == "ios"
        caps = {"platformName": "iOS" if ios else "Android", "appium:udid": device,
                "appium:automationName": "XCUITest" if ios else "UiAutomator2",
                "appium:noReset": True, "appium:newCommandTimeout": 900}
        session = self.call("POST", "/session", {"capabilities": {"alwaysMatch": caps}}, timeout=120)
        identifier = session["sessionId"]
        if not re.fullmatch(r"[\w-]{1,128}", identifier):
            raise ValueError("Invalid local session.")
        self.path = "/session/" + identifier
        returned = session["capabilities"]
        actual = returned.get("udid") or returned.get("appium:udid") or returned.get("deviceUDID")
        if actual != device:
            self.close()
            raise ValueError("Simulator identity not confirmed.")

    def call(self, method, path, body=None, timeout=3):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=timeout)
        try:
            connection.request(method, path, None if body is None else json.dumps(body),
                               {"Content-Type": "application/json"})
            response = connection.getresponse()
            if response.status != 200:
                raise ValueError("Local driver unavailable.")
            return json.loads(response.read(16 << 20))["value"]
        finally:
            connection.close()

    def size(self):
        rect = self.call("GET", self.path + "/window/rect")
        return rect["width"], rect["height"]

    def capture(self):
        return base64.b64decode(self.call("GET", self.path + "/screenshot"), validate=True)

    def gesture(self, points):
        def move(point, duration):
            return {"type": "pointerMove", "duration": duration, "origin": "viewport",
                    "x": point[0], "y": point[1]}
        actions = [move(points[0], 0), {"type": "pointerDown", "button": 0}]
        if len(points) > 1:
            actions.append(move(points[1], 320))
        actions.append({"type": "pointerUp", "button": 0})
        self.call("POST", self.path + "/actions", {"actions": [
            {"type": "pointer", "id": "finger", "parameters": {"pointerType": "touch"}, "actions": actions}]})

    def close(self):
        self.call("DELETE", self.path)


class Simulator:
    def __init__(self, driver, control=False):
        self.driver = driver
        self.control = control
        self.owner = self.frame = self.size = None
        self.expires = 0

    def respond(self, request):
        scope = request["scope"]
        if not scope or (self.owner and scope != self.owner):
            return {"error": "PREVIEW_IN_USE"}
        if "action" in request:
            if not self.control:
                return {"error": "PREVIEW_ACCESS_DENIED"}
            if not self.frame or request.get("frame") != self.frame or time.monotonic() >= self.expires:
                return {"error": "STALE_PREVIEW"}
            self.frame = None  # consume before any uncertain I/O
            if request["action"] not in ("tap", "swipe") or self.size != self.driver.size():
                return {"error": "STALE_PREVIEW"}
            points = []
            for prefix in (["", "end_"] if request["action"] == "swipe" else [""]):
                pair = request[prefix + "x"], request[prefix + "y"]
                if not all(type(n) in (int, float) and 0 <= n <= 1 for n in pair):
                    return {"error": "INVALID_REQUEST"}
                points.append([round(n * (span - 1)) for n, span in zip(pair, self.size)])
            self.driver.gesture(points)
            time.sleep(0.25)
        self.frame = None
        size = self.driver.size()
        image = Image.open(io.BytesIO(self.driver.capture()))
        if (not all(0 < n < 10000 for n in size) or image.width * image.height > 16000000
                or abs((image.width / image.height) / (size[0] / size[1]) - 1) > 0.03):
            return {"error": "STALE_PREVIEW"}
        image.thumbnail((1100, 1800))
        out = io.BytesIO()
        image.convert("RGB").save(out, format="JPEG", quality=74)
        if out.tell() > 700 * 1024:
            return {"error": "STALE_PREVIEW"}
        self.owner, self.size = scope, size
        self.expires = time.monotonic() + 15
        self.frame = secrets.token_hex(16)
        return {"frame": self.frame, "interactive": True, "touch": self.control, "controls": [],
                "mime_type": "image/jpeg", "data": base64.b64encode(out.getvalue()).decode("ascii")}


def serve(directory, target, platform, session):
    key = hashlib.sha256(f"{target}\n{platform}".encode()).hexdigest()[:24]
    path = directory / f"sim-{key}.sock"
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(str(path))
        try:
            path.chmod(0o600)
            listener.listen(2)
            print("Sharing simulator with the first paired controller and thread. Ctrl+C to stop.", flush=True)
            while True:
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(3)
                    try:
                        serve_control(connection, session)
                    except OSError:
                        pass
        finally:
            path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=["ios", "android"])
    parser.add_argument("device", help="Simulator UDID or emulator-NNNN")
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--target", required=True)
    parser.add_argument("--port", type=int, default=4723)
    parser.add_argument("--control", action="store_true", help="Allow taps and swipes on this entire virtual device")
    args = parser.parse_args()
    directory = args.state_dir.resolve()
    if (directory.stat().st_uid != os.getuid() or directory.stat().st_mode & 0o077
            or not (directory / "admin.sock").is_socket()):
        parser.error("Choose the running gateway's private directory.")
    config = directory / "targets.json"
    targets = {row["id"] for row in json.loads(config.read_text())["targets"]} if config.exists() else {"default"}
    if args.target not in targets:
        parser.error("Unknown project.")
    verify_virtual(args.platform, args.device)
    driver = LocalDriver(args.port, args.platform, args.device)
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        serve(directory, args.target, args.platform, Simulator(driver, args.control))
    except KeyboardInterrupt:
        pass
    finally:
        driver.close()


if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("Unable to share simulator. Check the private gateway, virtual device and local Appium driver.") from None
