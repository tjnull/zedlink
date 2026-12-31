#!/usr/bin/env python3
"""Publish one trusted, local development page to a ZedLink project until Ctrl+C."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
from urllib.parse import urlsplit, urlunsplit


def page_url(raw):
    if not raw.isascii() or len(raw) > 2048 or re.search(r'[\x00-\x20\\]', raw):
        raise ValueError("Use a percent-encoded local URL.")
    parts = urlsplit(raw)
    if (parts.scheme not in ("http", "https") or
            not re.fullmatch(r"(?:localhost|127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?", parts.netloc)
            or parts.port == 0 or any(piece.lower().replace("%2e", ".") in (".", "..") for piece in parts.path.split("/"))):
        raise ValueError("Use a localhost, 127.0.0.1 or [::1] web URL without credentials.")
    host = "[::1]" if parts.hostname == "::1" else parts.hostname
    if parts.port and parts.port != (443 if parts.scheme == "https" else 80):
        host += ":" + str(parts.port)
    return urlunsplit((parts.scheme, host, parts.path or "/", parts.query, parts.fragment))


def publisher_path(directory, target, page):
    key = hashlib.sha256(f"{target}\n{page}".encode()).hexdigest()[:24]
    return directory / f"page-{key}.sock"


def capture(browser, page, resize=True):
    from PIL import Image
    if browser.current_url != page:
        return None
    if resize:
        height = browser.execute_script("return document.documentElement.scrollHeight")
        browser.set_window_size(1024, min(3600, max(900, height + 90)))
    pixels = browser.get_screenshot_as_png()
    if browser.current_url != page:
        return None
    image = Image.open(io.BytesIO(pixels)).convert("RGB")
    image.thumbnail((1280, 3600))
    for quality in [88, 70, 48]:
        output = io.BytesIO()
        image.save(output, format="JPEG", quality=quality)
        if output.tell() <= 700 * 1024:
            return output.getvalue()
    return None


def share(directory, target, page, interactive=False):
    from selenium import webdriver
    from selenium.webdriver.firefox.service import Service
    driver = shutil.which("geckodriver")
    if not driver or not shutil.which("firefox"):
        raise ValueError("Firefox and geckodriver must be installed.")
    if (directory.stat().st_uid != os.getuid() or directory.stat().st_mode & 0o077
            or not (directory / "admin.sock").is_socket()):
        raise ValueError("Choose a running gateway's private state directory.")
    config = directory / "targets.json"
    targets = {row["id"]: row["label"] for row in json.loads(config.read_text())["targets"]} if config.exists() else {"default": "Default project"}
    if not target and len(targets) == 1:
        target = next(iter(targets))
    if target not in targets:
        raise ValueError("Choose --target from " + ", ".join(f"{key} ({label})" for key, label in targets.items()))
    path = publisher_path(directory, target, page)
    if interactive:
        path = path.with_name("live-" + path.name[5:])
    if len(os.fsencode(path)) > 107:
        raise ValueError("This state directory is too long for a local preview socket. Use a shorter gateway state path.")
    if path.exists():
        raise ValueError("Already shared or stale preview socket. Check the existing publisher.")
    options = webdriver.FirefoxOptions()
    options.add_argument("-headless")
    options.accept_insecure_certs = False
    options.set_preference("network.proxy.type", 0)
    options.set_preference("permissions.default.desktop-notification", 2)
    options.set_preference("media.peerconnection.enabled", False)
    options.set_preference("dom.disable_open_during_load", True)
    options.set_preference("permissions.default.camera", 2)
    options.set_preference("permissions.default.microphone", 2)
    options.set_preference("permissions.default.geo", 2)
    with webdriver.Firefox(service=Service(driver), options=options) as browser:
        browser.set_page_load_timeout(15)
        browser.set_window_size(1024, 900)
        if interactive:
            from interactive_page import PageSession, restrict_navigation, serve_control
            restrict_navigation(browser, page)
            browser.set_page_load_timeout(6)
            session = PageSession(browser, page, capture)
        browser.get(page)
        if browser.current_url != page:
            raise ValueError("Page redirected. Share the final local URL explicitly.")
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(str(path))
            try:
                path.chmod(0o600)
                listener.listen(2)
                # Avoid advertising query tokens or URL fragments.
                if "?" not in page and "#" not in page:
                    path.with_suffix(".listing").write_text(page, encoding="ascii")
                mode = "an interactive origin for the first device and session" if interactive else "a read-only page"
                print(f"Sharing {mode} in {target}. Press Ctrl+C to stop.", flush=True)
                while True:
                    connection, _ = listener.accept()
                    with connection:
                        connection.settimeout(3)
                        if interactive:
                            try:
                                serve_control(connection, session)
                            except OSError:
                                pass
                            continue
                        # Read-only sharing accepts no browser input.
                        data = capture(browser, page)
                        if data:
                            try:
                                connection.sendall(data)
                            except OSError:
                                pass
            finally:
                path.unlink(missing_ok=True)
                path.with_suffix(".listing").unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url", help="Exact trusted development URL without credentials or secrets")
    parser.add_argument("--target", help="ZedLink project ID, required with multiple projects")
    parser.add_argument("--state-dir", type=Path, default=Path.home() / ".local/state/zedlink")
    parser.add_argument("--interactive", action="store_true",
                        help="Allow one controlling device/session to navigate and submit forms on this trusted development origin. Use disposable data.")
    args = parser.parse_args()
    def stop(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, stop)
    try:
        share(args.state_dir.resolve(), args.target, page_url(args.url), args.interactive)
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, ImportError) as exc:
        parser.exit(1, f"Could not share page. {exc}\n")
    except Exception:
        parser.exit(1, "Browser failed. Check Firefox, geckodriver, the local web server and certificate trust.\n")


if __name__ == "__main__":
    main()
