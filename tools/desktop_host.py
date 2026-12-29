#!/usr/bin/env python3
"""Owner-managed desktop catalog. Only opaque handles cross the network."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import shlex
import importlib.util
import socketserver
import sqlite3
import subprocess
import sys
import time
from urllib.parse import urlsplit
import uuid

import zedlink_manager as manager


SSH_KINDS = ("ssh", "ssh-container", "ssh-vm", "ssh-wsl")


def validate_remote_roots(roots):
    """The desktop owns the SSH authority. Each root opens in its own Zed window."""
    if not isinstance(roots, list) or not 1 <= len(roots) <= 8:
        raise ValueError("Use one to eight SSH workspace URLs")
    authority = None
    for root in roots:
        if (not isinstance(root, str) or len(root) > 2048 or
                not re.fullmatch(r"ssh://(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*@)?"
                                 r"(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*|\[[0-9a-fA-F:.]+\])"
                                 r"(?::[0-9]{1,5})?/[^?#\\\x00-\x1f\x7f]+", root)):
            raise ValueError("Use ssh://user@host/path with desktop SSH authentication")
        url = urlsplit(root)
        if url.port == 0 or ".." in url.path.split("/") or re.search(r"%2[eE]", url.path):
            raise ValueError("Choose a valid port and an explicit workspace path")
        if authority and authority != url.netloc:
            raise ValueError("All roots must use the same SSH user, host and port")
        authority = url.netloc
    if len(set(roots)) != len(roots):
        raise ValueError("Select distinct workspace paths")
    return roots


def destination(kind, value):
    if kind in SSH_KINDS:
        validate_remote_roots([value])
        return value
    path = Path(value).expanduser().resolve(strict=True)
    if not path.is_dir():
        raise ValueError("Select a workspace directory")
    if kind == "container" and not any((path / part).is_file() for part in
            (".devcontainer/devcontainer.json", ".devcontainer.json")):
        raise ValueError("A Dev Container configuration is required")
    if kind not in ("local", "container"):
        raise ValueError("Unknown workspace type")
    return str(path)


def database(state):
    db = sqlite3.connect(state / "desktop.sqlite3", isolation_level=None)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS projects (
            id TEXT PRIMARY KEY, name TEXT UNIQUE, kind TEXT, destination TEXT, opened INTEGER DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS receipts (
            id TEXT PRIMARY KEY, project TEXT, outcome TEXT
        );
    """)
    return db


def catalog(db):
    return [dict(id=row[0], name=row[1], kind=row[2], opened=row[3])
            for row in db.execute("SELECT id,name,kind,opened FROM projects ORDER BY opened DESC, name LIMIT 64")]


def register(db, name, kind, value):
    if not 1 <= len(name.strip()) <= 64 or any(ord(c) < 32 for c in name):
        raise ValueError("Use a short display name")
    value = destination(kind, value)
    if len(catalog(db)) >= 64:
        raise ValueError("Remove a workspace before adding another")
    handle = str(uuid.uuid4())
    db.execute("INSERT INTO projects(id,name,kind,destination) VALUES(?,?,?,?)",
               (handle, name.strip(), kind, value))
    return handle


def register_many(db, name, kind, roots):
    if len(roots) == 1:
        return [register(db, name, kind, roots[0])]
    if kind not in SSH_KINDS:
        raise ValueError("Multiple folders require an SSH host")
    validate_remote_roots(roots)
    db.execute("BEGIN IMMEDIATE")
    try:
        handles = [register(db, f"{name} {index}", kind, root)
                   for index, root in enumerate(roots, start=1)]
        db.commit()
        return handles
    finally:
        if db.in_transaction:
            db.rollback()


def launch(data, kind, value):
    command = [str(manager.ZED)]
    if data["zed_user_data_dir"]:
        command.extend(["--user-data-dir", data["zed_user_data_dir"]])
    if kind == "container":
        command.append("--dev-container")
    command.append(destination(kind, value))
    env = {key: val for key, val in os.environ.items()
           if not key.startswith(("ZEDLINK_", "GIT_"))}
    env["ZED_RELEASE_CHANNEL"] = "dev"
    env["ZEDLINK_DESKTOP"] = "1"
    return subprocess.Popen(command, env=env, cwd=manager.ROOT, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def dispatch(db, data, request, spawn=launch):
    if (Path(data["state_dir"])/"host.paused").exists():
        return {"error": "HOST_PAUSED"}
    if request.get("method") == "desktop.catalog":
        return {"projects": catalog(db)}
    params = request.get("params")
    if (request.get("method") != "desktop.open" or not isinstance(params, dict)
            or set(params) != {"id"} or not isinstance(params["id"], str)):
        return {"error": "INVALID_REQUEST"}
    handle = params["id"]
    key = hashlib.sha256(json.dumps([request["device"], request["request_id"]]).encode()).hexdigest()
    old = db.execute("SELECT project,outcome FROM receipts WHERE id=?", (key,)).fetchone()
    if old:
        return ({"error": "REQUEST_CONFLICT"} if old[0] != handle else
                {"outcome": old[1], "duplicate": True})
    now = int(time.time())
    db.execute("BEGIN IMMEDIATE")
    try:
        row = db.execute("SELECT kind,destination,opened FROM projects WHERE id=?", (handle,)).fetchone()
        if not row:
            return {"error": "WORKSPACE_UNAVAILABLE"}
        kind, value, last = row
        if now - last < 15 or db.execute("SELECT count(*) FROM projects WHERE opened>?", (now-30,)).fetchone()[0] >= 4:
            return {"error": "RATE_LIMITED"}
        try:
            if destination(kind, value) != value:
                return {"error": "WORKSPACE_UNAVAILABLE"}
        except (ValueError, OSError):
            return {"error": "WORKSPACE_UNAVAILABLE"}
        # A crash between reservation and spawn must never cause automatic relaunch.
        db.execute("INSERT INTO receipts VALUES (?,?,'unknown')", (key, handle))
        db.execute("UPDATE projects SET opened=? WHERE id=?", (now, handle))
        db.commit()
    finally:
        if db.in_transaction:
            db.rollback()
    try:
        spawn(data, kind, value)
        outcome = "requested"
    except (ValueError, OSError):
        outcome = "failed"
    db.execute("UPDATE receipts SET outcome=? WHERE id=?", (outcome, key))
    return {"outcome": outcome, "duplicate": False}


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(2)
        request = {}
        try:
            request = json.loads(self.rfile.readline(4097))
            if not isinstance(request, dict):
                return
            result = dispatch(self.server.db, self.server.data, request, self.server.spawn)
        except (OSError, KeyError, ValueError, sqlite3.Error):
            result = {"error": "WORKSPACE_UNAVAILABLE"}
        response = {"version": 1, "request_id": request.get("request_id")}
        if "error" in result:
            response["error"] = {"code": result["error"]}
        else:
            response["result"] = result
        self.wfile.write(json.dumps(response).encode() + b"\n")


def serve(state, db, data):
    import fcntl
    with (state / "desktop.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        path = state / "gateway/desktop.sock"
        if path.is_socket():
            path.unlink()
        children = []
        def spawn(*args):
            children.append(launch(*args))
        with socketserver.UnixStreamServer(str(path), Handler) as server:
            path.chmod(0o600)
            server.timeout = 1
            server.data, server.db, server.spawn = data, db, spawn
            tray = None
            if importlib.util.find_spec("PySide6") and (sys.platform == "darwin" or os.getenv("DISPLAY") or os.getenv("WAYLAND_DISPLAY")):
                tray = subprocess.Popen([sys.executable, str(Path(__file__).with_name("desktop_tray.py"))],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            check_at = 0
            stopped = False
            def stop(*_):
                nonlocal stopped
                stopped = True
            signal.signal(signal.SIGTERM, stop)
            try:
                while not stopped:
                    if time.monotonic() >= check_at:
                        children[:] = [p for p in children if p.poll() is None]
                        if manager.local_gateway_status(state)[0] == "unavailable" and not (state/"host.paused").exists():
                            children.append(manager.launch_gateway_detached("start-gateway"))
                        check_at = time.monotonic() + 30
                    server.handle_request()
            finally:
                path.unlink(missing_ok=True)
                if tray and tray.poll() is None:
                    tray.terminate()
                    tray.wait(timeout=5)


def host_command(action):
    script = Path(__file__).resolve()
    version = script.parents[1]
    if version.name.isdecimal() and (version.parent/"current.json").is_file():
        # Login and menu shortcuts should resolve the latest verified install on launch.
        return [sys.executable, str(script.with_name("desktop_release.py")), "run",
                str(version.parent), "host", action]
    return [sys.executable, str(script), action]


def install_login(enable):
    command = host_command("serve")
    if sys.platform == "darwin":
        path = Path.home() / "Library/LaunchAgents/dev.zedlink.desktop.plist"
        content = plistlib.dumps(dict(Label="dev.zedlink.desktop", ProgramArguments=command,
                                       RunAtLoad=True, KeepAlive={"SuccessfulExit":False})).decode()
    elif sys.platform.startswith("linux"):
        path = Path(os.getenv("XDG_CONFIG_HOME", Path.home()/".config")) / "autostart/zedlink-host.desktop"
        line = " ".join(manager.desktop_exec_argument(s) for s in command)
        content = f"[Desktop Entry]\nType=Application\nName=ZedLink Desktop Host\nExec={line}\nTerminal=false\n"
    else:
        raise ValueError("Unsupported login manager")
    if path.is_symlink() or (path.exists() and not any(
            name in path.read_text() for name in ("desktop_host.py", "desktop_release.py"))):
        raise ValueError("Unmanaged login entry")
    if enable:
        manager.write_private_text(path, content)
    else:
        path.unlink(missing_ok=True)


def install_identity():
    command = host_command("open")
    launcher = "#!/bin/sh\n# Managed by ZedLink Desktop\nexec " + shlex.join(command) + "\n"
    if sys.platform == "darwin":
        bundle = Path.home()/"Applications/ZedLink Desktop.app/Contents"
        script = bundle/"MacOS/zedlink-desktop"
        if bundle.exists() and (not script.is_file() or "Managed by ZedLink Desktop" not in script.read_text()):
            raise ValueError("Existing app is not managed by ZedLink Desktop")
        manager.write_private_text(bundle/"Info.plist", plistlib.dumps({
            "CFBundleIdentifier":"dev.zedlink.desktop","CFBundleName":"ZedLink Desktop",
            "CFBundleExecutable":"zedlink-desktop","CFBundlePackageType":"APPL",
            "CFBundleVersion":"1","CFBundleShortVersionString":"1.0"}).decode())
    else:
        location = Path(os.getenv("XDG_DATA_HOME",Path.home()/".local/share"))/"applications/dev.zedlink.desktop.desktop"
        if location.is_symlink() or (location.exists() and "X-ZedLink-Desktop=true" not in location.read_text()):
            raise ValueError("Unmanaged desktop shortcut")
        line = " ".join(manager.desktop_exec_argument(part) for part in command)
        manager.write_private_text(location, "[Desktop Entry]\nType=Application\nName=ZedLink Desktop\n"
            f"Exec={line}\nStartupWMClass=dev.zedlink.desktop\nTerminal=false\n"
            f"Icon={manager.ROOT / 'gateway/web/icons/icon-512.png'}\nCategories=Development;IDE;\nX-ZedLink-Desktop=true\n")
        script = Path.home()/".local/bin/zedlink-desktop"
    if script.is_symlink() or (script.exists() and "Managed by ZedLink Desktop" not in script.read_text()):
        raise ValueError("Unmanaged desktop executable")
    manager.write_private_text(script, launcher)
    script.chmod(0o700)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for name in ("serve", "open", "list", "enable-login", "disable-login", "pause", "resume", "isolate"):
        commands.add_parser(name)
    add = commands.add_parser("allow")
    add.add_argument("name")
    add.add_argument("kind", choices=("local", "container", *SSH_KINDS))
    add.add_argument("destination", nargs="+")
    commands.add_parser("remove").add_argument("id")
    args = parser.parse_args()
    os.umask(0o077)
    data = manager.validate(manager.read_config())
    state = Path(data["state_dir"])
    manager.private_directory(state)
    manager.private_directory(state / "gateway")
    db = database(state)
    if args.action == "serve":
        serve(state, db, data)
    elif args.action == "open":
        launch(data, "local", data["project_root"])
    elif args.action == "allow":
        if len(args.destination) > 1 and args.kind not in SSH_KINDS:
            parser.error("Multiple folders require an SSH workspace")
        for handle in register_many(db, args.name, args.kind, args.destination):
            print(handle)
    elif args.action == "list":
        print(json.dumps(catalog(db), indent=2))
    elif args.action == "remove":
        db.execute("DELETE FROM projects WHERE id=?", (args.id,))
    elif args.action in ("enable-login","disable-login"):
        install_login(args.action == "enable-login")
    elif args.action == "pause":
        (state/"host.paused").touch(mode=0o600)
    elif args.action == "resume":
        (state/"host.paused").unlink(missing_ok=True)
    elif args.action == "isolate":
        profile = state / "desktop-profile"
        manager.private_directory(profile)
        data["zed_user_data_dir"] = str(profile)
        if not manager.sync_zed_settings(data):
            if not manager.has_native_zedlink_settings(data):
                raise ValueError("Could not configure isolated profile")
        manager.save_config(data)
        install_identity()
        print("Isolated profile ready. Restart the desktop host before opening a workspace.")


if __name__ == "__main__":
    main()
