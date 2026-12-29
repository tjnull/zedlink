#!/usr/bin/env python3
"""Local, terminal-backed setup actions for Zed's task picker."""

import argparse
from contextlib import contextmanager
import fcntl
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import ipaddress
import plistlib
import shlex
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl
import hashlib
import webbrowser
import subprocess
import sys
import tempfile
import time
import uuid
from urllib.parse import urlsplit

from connection_support import endpoint_check, format_host, netbird_address, wireguard_addresses, zerotier_address


ROOT = Path(__file__).resolve().parent.parent
GATEWAY = ROOT / "gateway/target/debug/zedlink-gateway"
ZED = ROOT / "zed-source/target/debug/zed"
PROVIDERS = {
    "tailscale": "Tailscale",
    "netbird": "NetBird",
    "wireguard": "WireGuard",
    "zerotier": "ZeroTier",
    "twingate": "Twingate",
    "headscale": "Headscale",
    "cloudflare": "Cloudflare Tunnel + Access",
    "ssh-reverse": "SSH reverse tunnel + VPS/Caddy",
    "ssh-local": "Direct SSH forwarding",
    "lan": "Local LAN HTTPS",
    "custom": "Custom private HTTPS",
}
PROXY_PROVIDERS = {"cloudflare", "ssh-reverse"}
PROVIDER_HELP = {
    "tailscale": "Connect the tailnet and check MagicDNS, HTTPS certificates and access rules.",
    "headscale": "Check the Tailscale client is using your Headscale server. Supply your own trusted DNS name and certificate.",
    "netbird": "Permit phone-to-workstation TCP access in NetBird and check peer DNS.",
    "wireguard": "Check both peers' AllowedIPs, DNS and the gateway TCP port.",
    "zerotier": "Authorize both devices on the same private network and allow the listener port in your flow rules.",
    "twingate": "Enter the private IP reachable from your Connector. Grant the client access to the HTTPS resource and TCP port.",
    "lan": "Enter this workstation's private LAN address. Check local DNS, firewall rules and Wi-Fi client isolation.",
    "custom": "Enter the private listener address and verify the client can reach HTTPS and WSS.",
    "ssh-local": "Open the local forward on the client and resolve the HTTPS name to client loopback.",
    "ssh-reverse": "The VPS terminates TLS. Check Caddy's origin trust and keep the reverse forward on VPS loopback.",
    "cloudflare": "Cloudflare can read traffic. Protect the browser hostname with Access and check Tunnel origin trust.",
}
DESKTOP_ENTRY_NAME = "dev.zed.Zed-Dev.desktop"
DESKTOP_ENTRY_MARKER = "X-ZedLink-Managed=true"
CLI_LAUNCHER_MARKER = "# ZedLink managed patched-Zed launcher"
TAILSCALE_DNS_ADMIN_URL = "https://login.tailscale.com/admin/dns"
TAILSCALE_CERT_RENEWAL_WINDOW = "720h"
TAILSCALE_CERT_RENEWAL_SECONDS = 30 * 24 * 60 * 60
RENEWAL_SERVICE = "zedlink-certificate-renewal.service"
RENEWAL_TIMER = "zedlink-certificate-renewal.timer"


def config_path() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    return base / "zedlink/config.json"


def zed_settings_path(data: dict) -> Path:
    custom_data = str(data.get("zed_user_data_dir", "")).strip()
    if custom_data:
        return Path(custom_data) / "config/settings.json"
    base = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    return base / "zed/settings.json"


def sync_zed_settings(data: dict) -> bool:
    """Persist native bridge configuration in Zed's own settings file.

    Existing strict JSON settings are updated atomically. JSONC files with
    comments remain untouched because rewriting them would discard user text;
    the launcher retains its environment fallback for that case.
    """
    data = validate(data)
    path = zed_settings_path(data)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.is_symlink():
        raise ValueError(f"refusing to replace symbolic link: {path}")
    try:
        settings = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    except json.JSONDecodeError:
        print(f"Zed settings contain JSON comments or syntax ZedLink will not rewrite: {path}")
        print("Configure the ZedLink page in Zed Settings; launcher compatibility mode remains available.")
        return False
    if not isinstance(settings, dict):
        raise ValueError(f"Zed settings root must be an object: {path}")
    active_route = primary_route(data)
    existing_zedlink = settings.get("zedlink")
    if not isinstance(existing_zedlink, dict):
        existing_zedlink = {}
    desired = {
        "enabled": True,
        "state_directory": data["state_dir"],
        "project_root": data["project_root"],
        "start_gateway_on_launch": existing_zedlink.get("start_gateway_on_launch", True),
        "manager_path": str(Path(__file__).resolve()),
        "allow_session_creation": existing_zedlink.get("allow_session_creation", True),
        "allow_attachments": existing_zedlink.get("allow_attachments", True),
        "allow_project_context": existing_zedlink.get("allow_project_context", True),
        "allow_git_changes": existing_zedlink.get("allow_git_changes", True),
        "allow_approval_decisions": existing_zedlink.get("allow_approval_decisions", True),
        "allow_agent_settings": existing_zedlink.get("allow_agent_settings", True),
        "allow_terminal_read": existing_zedlink.get("allow_terminal_read", False),
        "allow_terminal_input": existing_zedlink.get("allow_terminal_input", False),
        "allow_task_control": existing_zedlink.get("allow_task_control", False),
        "allow_task_start": existing_zedlink.get("allow_task_start", False),
        "allow_debugger_read": existing_zedlink.get("allow_debugger_read", False),
        "allow_debugger_start": existing_zedlink.get("allow_debugger_start", False),
        "allow_debugger_control": existing_zedlink.get("allow_debugger_control", False),
        "connection_id": active_route["id"],
        "connection_label": active_route["label"],
        "connection_provider": active_route["provider"],
        "connection_enabled": active_route["enabled"],
        "connection_bind": active_route["bind"],
        "connection_url": active_route["url"],
        "connection_tls_certificate": active_route["cert"],
        "connection_tls_private_key": active_route["key"],
        "connection_origin_tls_name": active_route.get("origin_tls_name", ""),
    }
    if settings.get("zedlink") == desired:
        return True
    settings["zedlink"] = desired
    descriptor, temporary_name = tempfile.mkstemp(prefix="settings-", dir=path.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(settings, stream, indent=2)
            stream.write("\n")
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        if temporary.exists():
            temporary.unlink()
    print(f"Enabled the native ZedLink bridge in Zed Settings: {path}")
    return True


def has_native_zedlink_settings(data: dict) -> bool:
    """Return true when the selected Zed profile owns bridge configuration."""
    path = zed_settings_path(data)
    try:
        settings = json.loads(path.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        return False
    return isinstance(settings, dict) and isinstance(settings.get("zedlink"), dict)


def desktop_launcher_path() -> Path:
    if sys.platform == "darwin":
        return Path.home() / "Applications/ZedLink — Patched Zed.command"
    base = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share"))
    return base / "applications" / DESKTOP_ENTRY_NAME


def cli_launcher_path() -> Path:
    """Return the conventional per-user CLI location used by Zed's installer."""
    return Path.home() / ".local/bin/zed"


def install_cli_launcher(data: dict, path: Path | None = None) -> Path:
    """Install a guarded `zed` command that always starts the patched build."""
    data = validate(data)
    destination = path or cli_launcher_path()
    destination.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    if destination.is_symlink():
        raise ValueError(f"refusing to replace symbolic link: {destination}")
    if destination.exists() and CLI_LAUNCHER_MARKER not in destination.read_text(
            encoding="utf-8", errors="replace"):
        raise ValueError(f"zed command already exists and is not managed by ZedLink: {destination}")
    default_args = [data["project_root"]]
    user_data_dir = str(data.get("zed_user_data_dir", "")).strip()
    contents = "\n".join((
        "#!/usr/bin/env python3",
        CLI_LAUNCHER_MARKER,
        "import os",
        "import sys",
        f"executable = {str(ZED)!r}",
        f"default_args = {default_args!r}",
        f"user_data_dir = {user_data_dir!r}",
        "arguments = sys.argv[1:] or default_args",
        "command = [executable]",
        "if user_data_dir:",
        "    command += ['--user-data-dir', user_data_dir]",
        "command += arguments",
        "environment = os.environ.copy()",
        "environment['ZED_RELEASE_CHANNEL'] = 'dev'",
        "os.execve(executable, command, environment)",
        "",
    ))
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", dir=destination.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(contents)
        os.chmod(temporary, 0o755)
        temporary.replace(destination)
    finally:
        if temporary.exists():
            temporary.unlink()
    return destination


def remove_cli_launcher(path: Path | None = None) -> bool:
    destination = path or cli_launcher_path()
    if not destination.exists():
        return False
    if destination.is_symlink() or CLI_LAUNCHER_MARKER not in destination.read_text(
            encoding="utf-8", errors="replace"):
        raise ValueError(f"refusing to remove zed command not managed by ZedLink: {destination}")
    destination.unlink()
    return True


def desktop_exec_argument(value: str) -> str:
    if any(character in value for character in ("\n", "\r", "\0")):
        raise ValueError("desktop launcher path contains an unsupported character")
    escaped = value.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`").replace("$", "\\$")
    return f'"{escaped}"'


def refresh_desktop_database(directory: Path) -> None:
    updater = shutil.which("update-desktop-database")
    if updater:
        subprocess.run([updater, str(directory)], check=False,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def install_desktop_launcher(path: Path | None = None) -> Path:
    destination = path or desktop_launcher_path()
    destination.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    if destination.is_symlink():
        raise ValueError(f"refusing to replace symbolic link: {destination}")
    if destination.exists() and DESKTOP_ENTRY_MARKER not in destination.read_text(encoding="utf-8"):
        raise ValueError(f"desktop entry already exists and is not managed by ZedLink: {destination}")
    launcher = ROOT / "tools/launch_patched_zed.py"
    if sys.platform == "darwin":
        command = shlex.join([sys.executable, str(launcher)])
        write_private_text(destination, f"#!/bin/sh\n# {DESKTOP_ENTRY_MARKER}\nexec {command}\n")
        destination.chmod(0o700)
        return destination
    icon = ROOT / "gateway/web/icons/icon-512.png"
    contents = "\n".join((
        "[Desktop Entry]",
        "Version=1.0",
        "Type=Application",
        "Name=ZedLink — Patched Zed",
        "GenericName=Code Editor with ZedLink",
        "Comment=Open the patched Zed Dev build with native remote control",
        f"Exec={desktop_exec_argument(sys.executable)} {desktop_exec_argument(str(launcher))}",
        f"TryExec={ZED}",
        f"Icon={icon}",
        "Terminal=false",
        "Categories=Development;IDE;",
        "Keywords=zed;editor;agent;remote;zedlink;",
        "StartupNotify=false",
        "StartupWMClass=dev.zed.Zed-Dev",
        DESKTOP_ENTRY_MARKER,
        "",
    ))
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", dir=destination.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(contents)
        os.chmod(temporary, 0o644)
        temporary.replace(destination)
    finally:
        if temporary.exists():
            temporary.unlink()
    refresh_desktop_database(destination.parent)
    return destination


def remove_desktop_launcher(path: Path | None = None) -> bool:
    destination = path or desktop_launcher_path()
    if not destination.exists():
        return False
    if destination.is_symlink() or DESKTOP_ENTRY_MARKER not in destination.read_text(encoding="utf-8"):
        raise ValueError(f"refusing to remove desktop entry not managed by ZedLink: {destination}")
    destination.unlink()
    refresh_desktop_database(destination.parent)
    return True


def private_directory(path: Path) -> None:
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if path.is_symlink() or not path.is_dir() or path.stat().st_mode & 0o077:
        raise ValueError(f"directory must be private (0700): {path}")


def read_config() -> dict:
    path = config_path()
    if path.is_symlink() or path.stat().st_mode & 0o077:
        raise ValueError(f"configuration must be private (0600): {path}")
    return json.loads(path.read_text(encoding="utf-8"))


def tailscale_defaults() -> tuple[str | None, str | None]:
    """Return private address and MagicDNS name when a local Tailscale is available."""
    try:
        address = subprocess.check_output(
            ["tailscale", "ip", "-4"], text=True, timeout=3,
            stderr=subprocess.DEVNULL).strip().splitlines()[0]
        status = json.loads(subprocess.check_output(
            ["tailscale", "status", "--json"], text=True, timeout=3,
            stderr=subprocess.DEVNULL))
        hostname = str(status.get("Self", {}).get("DNSName", "")).rstrip(".")
        ipaddress.ip_address(address)
        return address, hostname or None
    except (FileNotFoundError, IndexError, ValueError, json.JSONDecodeError,
            subprocess.CalledProcessError, subprocess.TimeoutExpired):
        return None, None


def tailscale_preflight() -> tuple[str, str]:
    """Return a connected Tailscale address and MagicDNS name with useful errors."""
    if not shutil.which("tailscale"):
        raise ValueError(
            "Tailscale is not installed. Install it, run 'sudo tailscale up', then retry")
    try:
        result = subprocess.run(
            ["tailscale", "status", "--json"], capture_output=True, text=True,
            timeout=5, check=True)
        status = json.loads(result.stdout)
    except subprocess.TimeoutExpired as error:
        raise ValueError("Tailscale did not respond; check that tailscaled is running") from error
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or error.stdout or "tailscale status failed").strip()
        raise ValueError(f"Tailscale is unavailable: {detail}") from error
    except json.JSONDecodeError as error:
        raise ValueError("Tailscale returned an unreadable status response") from error

    backend = str(status.get("BackendState", "")).strip()
    if backend != "Running":
        hint = "run 'sudo tailscale up' and sign in" if backend in ("", "NeedsLogin", "Stopped") \
            else "open Tailscale and finish connecting this computer"
        raise ValueError(f"Tailscale is {backend or 'not connected'}; {hint}")
    self_status = status.get("Self", {})
    hostname = str(self_status.get("DNSName", "")).rstrip(".")
    addresses = self_status.get("TailscaleIPs", [])
    address = next((str(value) for value in addresses if ":" not in str(value)), "")
    if not address:
        try:
            address = subprocess.check_output(
                ["tailscale", "ip", "-4"], text=True, timeout=3,
                stderr=subprocess.DEVNULL).strip().splitlines()[0]
        except (IndexError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            raise ValueError("Tailscale is connected but has no IPv4 address") from error
    try:
        ipaddress.ip_address(address)
    except ValueError as error:
        raise ValueError("Tailscale returned an invalid private address") from error
    if not hostname:
        raise ValueError(
            f"Tailscale has no MagicDNS name. Enable MagicDNS and HTTPS at {TAILSCALE_DNS_ADMIN_URL}")
    return address, hostname


def tailscale_dns_preferences() -> tuple[bool | None, bool | None]:
    magic = accepted = None
    for command, field in ((["tailscale", "status", "--json"], "magic"),
                           (["tailscale", "debug", "prefs"], "local")):
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=5, check=True)
            values = json.loads(result.stdout)
            value = values.get("CurrentTailnet", {}).get("MagicDNSEnabled") if field == "magic" else values.get("CorpDNS")
            if isinstance(value, bool):
                if field == "magic": magic = value
                else: accepted = value
        except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
            pass
    return magic, accepted


def tailscale_route(data: dict, hostname: str) -> dict | None:
    enabled = [route for route in data["routes"] if route["enabled"] and route["kind"] == "direct_tls"]
    primary = next((route for route in enabled if route["id"] == data["primary_route_id"]), None)
    matches = [route for route in enabled if urlsplit(route["url"]).hostname == hostname]
    if primary in matches: return primary
    return next(iter(matches), None)


def tailscale_connection_checks(data: dict | None) -> dict:
    rows = []
    def report(key: str, status: str, detail: str) -> None:
        rows.append({"check": key, "status": status, "detail": detail})
    try:
        address, hostname = tailscale_preflight()
    except ValueError as error:
        report("tailscale", "fail", str(error))
        return {"checks": rows, "host_ready": False, "phone_verified": False}
    report("tailscale", "pass", "Connected to Tailscale")
    magic, accepted = tailscale_dns_preferences()
    report("magicdns", "pass" if magic is True else "fail" if magic is False else "unknown",
           "Enabled" if magic is True else "Enable MagicDNS in the Tailscale DNS administration page" if magic is False else "Tailnet setting could not be inspected; open Tailscale DNS settings")
    report("local_dns", "pass" if accepted is True else "warn" if accepted is False else "unknown",
           "Accepting Tailscale DNS" if accepted is True else "Local DNS acceptance is disabled" if accepted is False else "Local DNS preference unavailable")
    try:
        resolved = {item[4][0] for item in socket.getaddrinfo(hostname, None, type=socket.SOCK_STREAM)}
        report("dns", "pass" if address in resolved else "fail",
               "Hostname resolves to this Tailscale address" if address in resolved else "Hostname does not resolve to this Tailscale address")
    except OSError:
        report("dns", "fail", "Hostname lookup failed on this workstation")
    route = tailscale_route(data, hostname) if data else None
    if route is None:
        report("route", "fail", "No enabled connection matches this computer's Tailscale hostname; configure a Tailscale connection first")
        return {"checks": rows, "host_ready": False, "phone_verified": False}
    report("route", "pass", "Configured hostname matches this Tailscale computer")
    host = urlsplit(route["url"]).hostname
    port = urlsplit(route["url"]).port or 443
    bind_host, bind_port = split_bind(route["bind"])
    report("bind", "pass" if str(bind_host) == address and bind_port == port else "fail",
           "Listener uses the current private Tailscale address and client port" if str(bind_host) == address and bind_port == port else "Listener address/port differs from this Tailscale connection")
    healthy, detail = certificate_health(Path(route["cert"]), Path(route["key"]), hostname, require_trust=True)
    report("certificate_files", "pass" if healthy else "fail", detail)
    try:
        with socket.create_connection((host, port), timeout=5): pass
        report("tcp", "pass", "Gateway port is reachable from this workstation")
    except OSError:
        report("tcp", "fail", "Gateway port is unreachable from this workstation")
    try:
        with socket.create_connection((host, port), timeout=5) as raw:
            with ssl.create_default_context().wrap_socket(raw, server_hostname=host) as secure:
                served = secure.getpeercert(binary_form=True)
        report("served_tls", "pass", "Served certificate is trusted and matches the hostname")
        configured = subprocess.check_output(["openssl", "x509", "-in", route["cert"], "-outform", "DER"], timeout=5, stderr=subprocess.DEVNULL)
        same = hashlib.sha256(served).digest() == hashlib.sha256(configured).digest()
        report("loaded_certificate", "pass" if same else "fail",
               "Gateway is serving the configured certificate" if same else "Gateway still serves a different certificate; reload TLS or activate the configured route")
    except (OSError, subprocess.SubprocessError):
        report("served_tls", "fail", "Gateway TLS could not be verified; check trust, hostname and the active certificate")
    try:
        result = subprocess.run(["curl", "--silent", "--show-error", "--fail", "--noproxy", "*",
                                 "--connect-timeout", "5", "--max-time", "8", route["url"] + "/v1/gateway"],
                                check=True, capture_output=True, text=True, timeout=10)
        discovered = json.loads(result.stdout)
        actual = discovered["gateway_id"]
        if discovered.get("version") != 1 or not isinstance(actual, str): raise ValueError("invalid identity")
        uuid.UUID(actual)
        report("https", "pass", "HTTPS discovery returned a valid ZedLink gateway response")
        try:
            expected = admin(Path(data["state_dir"]), "devices")["gateway_id"]
            report("identity", "pass" if actual == expected else "fail",
                   "Gateway identity matches local paired-device state" if actual == expected else "Gateway identity differs; no pairing or credential sent")
        except (OSError, subprocess.SubprocessError, ValueError, KeyError):
            report("identity", "unknown", "Local gateway identity could not be verified")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError):
        report("https", "fail", "HTTPS discovery failed; no pairing request was sent")
    try:
        if sys.platform == "darwin":
            label, path, _ = mac_agent("renew-certificates")
            timer = path.is_file()
            active = subprocess.run(["launchctl", "print", f"gui/{os.getuid()}/{label}"],
                                    timeout=5, capture_output=True).returncode == 0
        else:
            timer = subprocess.run(["systemctl", "--user", "is-enabled", "--quiet", RENEWAL_TIMER], timeout=5, capture_output=True).returncode == 0
            active = subprocess.run(["systemctl", "--user", "is-active", "--quiet", RENEWAL_TIMER], timeout=5, capture_output=True).returncode == 0
        report("renewal", "pass" if timer and active else "warn",
               "Automatic renewal enabled and timer active" if timer and active else "Renewal timer enabled but inactive" if timer else "Automatic renewal not enabled")
    except (OSError, subprocess.SubprocessError): report("renewal", "unknown", "Renewal timer unavailable")
    required = {"tailscale", "magicdns", "dns", "route", "bind", "certificate_files", "tcp", "served_tls", "loaded_certificate", "https", "identity"}
    passed = {row["check"] for row in rows if row["status"] == "pass"}
    return {"checks": rows, "host_ready": required <= passed and not any(row["status"] == "fail" and row["check"] in required for row in rows), "phone_verified": False}


def print_tailscale_checks(result: dict) -> None:
    for row in result["checks"]: print(f"{row['status'].upper():7} {row['check']}: {row['detail']}")
    print("Host checks passed." if result["host_ready"] else "Host connection still needs attention.")
    print("Phone check pending: open the same HTTPS /v1/gateway URL on the phone, then Test HTTPS and pair. A host check cannot verify a phone's VPN route.")


def repair_tailscale_connection(data: dict | None) -> None:
    print_tailscale_checks(tailscale_connection_checks(data))
    address, hostname = tailscale_preflight()
    magic, accepted = tailscale_dns_preferences()
    if magic is not True:
        print(f"An administrator must enable MagicDNS and HTTPS at {TAILSCALE_DNS_ADMIN_URL}.")
        if input("Open that administration page? [y/N]: ").strip().lower() == "y":
            if not webbrowser.open(TAILSCALE_DNS_ADMIN_URL): print("Could not open the browser; use the printed URL.")
        input("Press Enter after the administrator finishes, or Ctrl-C to stop: ")
        magic, accepted = tailscale_dns_preferences()
        if magic is False: raise ValueError("MagicDNS is still disabled; repair stopped")
    if accepted is not True and input("Enable local Tailscale DNS acceptance? [y/N]: ").strip().lower() == "y":
        try:
            subprocess.run(["tailscale", "set", "--accept-dns=true"], check=True, capture_output=True, text=True, timeout=10)
        except (OSError, subprocess.SubprocessError) as error:
            raise ValueError("Could not enable local DNS acceptance. Check Tailscale operator permissions; no other VPN preferences were changed") from error
    route = tailscale_route(data, hostname) if data else None
    if route is None: raise ValueError("Configure an enabled connection using this computer's Tailscale hostname before repair")
    _, port = split_bind(route["bind"])
    port = urlsplit(route["url"]).port or port
    directory = config_path().parent / "tls"
    cert, key = directory / f"{hostname}.crt", directory / f"{hostname}.key"
    updated = json.loads(json.dumps(data))
    repaired = next(item for item in updated["routes"] if item["id"] == route["id"])
    repaired.update(provider="tailscale", bind=f"{address}:{port}", url=f"https://{hostname}:{port}", cert=str(cert), key=str(key))
    print(f"Repair plan for {route['label']}: private listener {repaired['bind']}, HTTPS {repaired['url']}")
    print(f"Certificate: {cert}\nPrivate key path: {key}")
    print("A trusted certificate will be requested if needed. Its hostname is published in Certificate Transparency logs. Gateway connections may briefly disconnect; native Zed agents remain running. Saved device authorization is preserved.")
    if input("Type REPAIR to apply this plan: ").strip() != "REPAIR":
        print("Repair cancelled; certificate and route configuration unchanged."); return
    ensure_tailscale_certificate(cert, key, hostname)
    updated = validate(updated)
    save_config(updated)
    sync_zed_settings(updated)
    changed = any(repaired[field] != route[field] for field in ("bind", "url", "cert", "key"))
    try:
        if changed: raise ValueError("Listener configuration changed")
        if admin(Path(updated["state_dir"]), "reload-tls").get("reloaded") is not True: raise ValueError("Reload rejected")
        print("Running gateway reloaded the validated certificate.")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError):
        restart_gateway_detached()
        print("Gateway activation requested; checking readiness below.")
    if input("Enable automatic certificate renewal? [Y/n]: ").strip().lower() != "n":
        try: install_certificate_renewal(updated)
        except (OSError, subprocess.SubprocessError, ValueError) as error:
            print(f"Renewal could not be enabled: {error}. Run install-renewal after resolving the prerequisite.")
    result = tailscale_connection_checks(updated)
    for attempt in range(4):
        if result["host_ready"]: break
        print(f"Rechecking gateway readiness ({attempt + 1}/4)...", flush=True)
        time.sleep(0.5)
        result = tailscale_connection_checks(updated)
    print_tailscale_checks(result)


def certificate_health(cert_path: Path, key_path: Path, hostname: str, *, require_trust: bool = False) -> tuple[bool, str]:
    """Validate a PEM pair without printing private key material."""
    if not cert_path.is_file() or not key_path.is_file():
        return False, "certificate or private key is missing"
    if key_path.stat().st_mode & 0o077:
        return False, "private key permissions must be 0600"
    try:
        try:
            ipaddress.ip_address(hostname)
            match = "-checkip"
        except ValueError:
            match = "-checkhost"
        checked = subprocess.run(
            ["openssl", "x509", "-in", str(cert_path), match, hostname, "-noout"],
            capture_output=True, text=True, timeout=5, check=True)
        if "does not match" in checked.stdout.lower():
            return False, "certificate validation failed for this hostname or IP"
        cert_public = subprocess.check_output(
            ["openssl", "x509", "-in", str(cert_path), "-pubkey", "-noout"],
            text=True, timeout=5)
        key_public = subprocess.check_output(
            ["openssl", "pkey", "-in", str(key_path), "-pubout"],
            text=True, timeout=5, stderr=subprocess.DEVNULL)
        if cert_public.strip() != key_public.strip():
            return False, "certificate and private key do not match"
        dates = subprocess.check_output(
            ["openssl", "x509", "-in", str(cert_path), "-dates", "-noout"],
            text=True, timeout=5).splitlines()
        starts, expires = (datetime.strptime(line.partition("=")[2], "%b %d %H:%M:%S %Y %Z")
                           .replace(tzinfo=timezone.utc) for line in dates)
    except FileNotFoundError:
        return False, "OpenSSL is required to validate the TLS certificate"
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError) as error:
        return False, f"certificate validation failed: {error}"
    if require_trust:
        try:
            # The PEM can contain intermediates. Keep roots in the system trust store.
            verified = subprocess.run(
                ["openssl", "verify", "-purpose", "sslserver",
                 "-verify_ip" if match == "-checkip" else "-verify_hostname", hostname,
                 "-untrusted", str(cert_path), str(cert_path)],
                capture_output=True, text=True, timeout=5)
        except (FileNotFoundError, subprocess.TimeoutExpired):
            return False, "certificate chain verification could not be completed"
        if verified.returncode != 0:
            return False, "certificate chain is not trusted by this host; replace self-signed or incomplete certificates with a trusted Tailscale certificate"
    now = datetime.now(timezone.utc)
    if starts > now:
        return False, f"certificate is not valid until {starts.isoformat()}"
    remaining = expires - now
    if remaining.total_seconds() <= 0:
        return False, f"certificate expired {expires.date().isoformat()}"
    return True, f"valid for {hostname} until {expires.date().isoformat()} ({remaining.days} days)"


def certificate_needs_renewal(cert_path: Path) -> bool:
    try:
        result = subprocess.run(
            ["openssl", "x509", "-in", str(cert_path), "-checkend",
             str(TAILSCALE_CERT_RENEWAL_SECONDS), "-noout"],
            capture_output=True, text=True, timeout=5)
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return True
    return result.returncode != 0


def split_bind(bind: str) -> tuple[ipaddress.IPv4Address | ipaddress.IPv6Address, int]:
    host, separator, port = bind.rpartition(":")
    if not separator or not port.isdigit() or not 1 <= int(port) <= 65535:
        raise ValueError("bind must be PRIVATE_IP:PORT")
    try:
        address = ipaddress.ip_address(host.strip("[]"))
    except ValueError as error:
        raise ValueError("bind host must be a numeric private or loopback IP") from error
    allowed = (address.is_loopback or
               isinstance(address, ipaddress.IPv4Address) and (
                   address in ipaddress.ip_network("10.0.0.0/8") or
                   address in ipaddress.ip_network("172.16.0.0/12") or
                   address in ipaddress.ip_network("192.168.0.0/16") or
                   address in ipaddress.ip_network("100.64.0.0/10")) or
               isinstance(address, ipaddress.IPv6Address) and
               address in ipaddress.ip_network("fc00::/7"))
    if not allowed:
        raise ValueError("gateway must bind to a private or loopback IP")
    return address, int(port)


def validate_origin(url: str) -> tuple[str, int | None]:
    if any(ord(c) <= 32 for c in url) or any(c in url for c in "@?#\\"):
        raise ValueError("use a plain HTTPS origin without credentials or extra parameters")
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.port == 0 or parsed.username or
            parsed.password or parsed.path not in ("", "/") or parsed.query or
            parsed.fragment):
        raise ValueError("URL must be a trusted HTTPS origin without a path")
    return parsed.hostname, parsed.port


def validate_route(route: dict) -> dict:
    identifier = str(route.get("id", "")).strip()
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", identifier):
        raise ValueError("route id must use lowercase letters, numbers, and dashes")
    provider = str(route.get("provider", "custom")).strip()
    if provider not in PROVIDERS:
        raise ValueError(f"unsupported route provider: {provider}")
    label = str(route.get("label", PROVIDERS[provider])).strip()
    if not label or len(label) > 80:
        raise ValueError("route label must contain 1 to 80 characters")
    bind = str(route.get("bind", "")).strip()
    address, bind_port = split_bind(bind)
    url = str(route.get("url", "")).strip().rstrip("/")
    _, url_port = validate_origin(url)
    kind = str(route.get("kind", "proxy_tls" if provider in PROXY_PROVIDERS else "direct_tls"))
    if kind not in ("direct_tls", "proxy_tls"):
        raise ValueError("route kind must be direct_tls or proxy_tls")
    if provider in PROXY_PROVIDERS and kind != "proxy_tls":
        raise ValueError("proxy providers require a loopback TLS origin")
    if provider == "ssh-local" and (kind != "direct_tls" or not address.is_loopback):
        raise ValueError("SSH local forwarding requires a direct loopback TLS listener")
    if kind == "direct_tls" and (url_port or 443) != bind_port:
        raise ValueError("direct route URL and bind port must match")
    if kind == "proxy_tls" and not address.is_loopback:
        raise ValueError("proxy frontend origins must bind only to loopback")
    if not str(route.get("cert", "")).strip() or not str(route.get("key", "")).strip():
        raise ValueError("TLS certificate and private key paths are required")
    enabled = bool(route.get("enabled", True))
    cert = Path(route["cert"]).expanduser().resolve()
    key = Path(route["key"]).expanduser().resolve()
    if enabled:
        if not cert.is_file() or not key.is_file():
            raise ValueError("certificate and key must be files")
        if key.stat().st_mode & 0o077:
            raise ValueError("TLS key must be mode 0600 or stricter")
    origin_tls_name = str(route.get("origin_tls_name", "")).strip()
    if kind == "proxy_tls" and not origin_tls_name:
        raise ValueError("proxy route requires the TLS hostname served by its local certificate")
    if origin_tls_name and (kind != "proxy_tls" or not valid_dns_name(origin_tls_name)):
        raise ValueError("invalid origin TLS hostname")
    if provider in PROXY_PROVIDERS and not valid_dns_name(urlsplit(url).hostname):
        raise ValueError("The proxy needs a dedicated DNS hostname")
    return {
        "id": identifier,
        "label": label,
        "provider": provider,
        "kind": kind,
        "bind": f"{format_host(str(address))}:{bind_port}",
        "url": url,
        "cert": str(cert),
        "key": str(key),
        "enabled": enabled,
        **({"origin_tls_name": origin_tls_name} if origin_tls_name else {}),
    }


def validate_target(target: dict, state: Path, project: Path) -> dict:
    identifier = str(target.get("id", "")).strip()
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,63}", identifier):
        raise ValueError("target id must use lowercase letters, numbers, dashes, or underscores")
    label = str(target.get("label", "")).strip()
    if not label or len(label) > 80:
        raise ValueError("target label must contain 1 to 80 characters")
    if "project_root" in target:
        root = Path(target["project_root"])
        if not root.is_absolute() or root == project or root.resolve() != root:
            raise ValueError("additional projects require a distinct canonical absolute path")
        # A different project must never inherit a running project's socket.
        digest = hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
        probe = state / "probes" / digest / "zedlink.sock"
        if target.get("probe", str(probe)) != str(probe) or len(os.fsencode(probe)) > 103:
            raise ValueError("managed project socket path is invalid or too long")
        return {"id": identifier, "label": label, "probe": str(probe), "project_root": str(root)}
    probe_value = target.get("probe") or state / "probe/zedlink.sock"
    probe = Path(probe_value).expanduser().resolve()
    if not probe.is_absolute():
        raise ValueError("target probe path must be absolute")
    return {"id": identifier, "label": label, "probe": str(probe)}


def legacy_route(data: dict) -> dict:
    return {
        "id": "primary",
        "label": "Tailscale" if "ts.net" in str(data.get("url", "")) else "Primary route",
        "provider": "tailscale" if "ts.net" in str(data.get("url", "")) else "custom",
        "kind": "direct_tls",
        "bind": data["bind"],
        "url": data["url"],
        "cert": data["cert"],
        "key": data["key"],
        "enabled": True,
    }


def validate(data: dict) -> dict:
    project = Path(data["project_root"]).expanduser().resolve(strict=True)
    if not project.is_dir():
        raise ValueError("project root must be an existing directory")
    state = Path(data["state_dir"]).expanduser().resolve()
    if not state.is_absolute():
        raise ValueError("state directory must be absolute")
    raw_routes = data.get("routes")
    if raw_routes is None:
        raw_routes = [legacy_route(data)]
    if not isinstance(raw_routes, list) or not 1 <= len(raw_routes) <= 16:
        raise ValueError("configure between 1 and 16 routes")
    routes = [validate_route(route) for route in raw_routes]
    ids = [route["id"] for route in routes]
    binds = [split_bind(route["bind"]) for route in routes if route["enabled"]]
    if len(ids) != len(set(ids)):
        raise ValueError("route ids must be unique")
    if len(binds) != len(set(binds)):
        raise ValueError("enabled route bind addresses must be unique")
    if not any(route["enabled"] for route in routes):
        raise ValueError("at least one route must be enabled")
    primary_id = str(data.get("primary_route_id", routes[0]["id"]))
    if primary_id not in ids:
        raise ValueError("primary route does not exist")
    if not next(route for route in routes if route["id"] == primary_id)["enabled"]:
        raise ValueError("primary route must be enabled")
    profile = data.get("zed_user_data_dir", "")
    if profile:
        profile = str(Path(profile).expanduser().resolve(strict=True))
        if not Path(profile).is_dir():
            raise ValueError("Zed user data directory must exist")
    raw_targets = data.get("targets") or [{
        "id": "default", "label": project.name or "This Zed",
        "probe": str(state / "probe/zedlink.sock"),
    }]
    if not isinstance(raw_targets, list) or not 1 <= len(raw_targets) <= 16:
        raise ValueError("configure between 1 and 16 Zed targets")
    targets = [validate_target(target, state, project) for target in raw_targets]
    target_ids = [target["id"] for target in targets]
    if len(target_ids) != len(set(target_ids)):
        raise ValueError("Zed target ids must be unique")
    if len({target["probe"] for target in targets}) != len(targets):
        raise ValueError("Zed targets must use distinct projects and probe sockets")
    return dict(version=2, project_root=str(project), state_dir=str(state),
                primary_route_id=primary_id, routes=routes, targets=targets,
                zed_user_data_dir=profile)


def primary_route(data: dict) -> dict:
    return next(route for route in data["routes"] if route["id"] == data["primary_route_id"])


def connection_route_from_settings(settings: dict) -> dict:
    zedlink = settings.get("zedlink")
    if not isinstance(zedlink, dict):
        raise ValueError("ZedLink settings are unavailable; run 'ZedLink: Repair setup'")
    provider = str(zedlink.get("connection_provider", "")).strip()
    route = {
        "id": str(zedlink.get("connection_id", "")).strip(),
        "label": str(zedlink.get("connection_label", "")).strip(),
        "provider": provider,
        "kind": "proxy_tls" if provider in PROXY_PROVIDERS else "direct_tls",
        "bind": str(zedlink.get("connection_bind", "")).strip(),
        "url": str(zedlink.get("connection_url", "")).strip(),
        "cert": str(zedlink.get("connection_tls_certificate", "")).strip(),
        "key": str(zedlink.get("connection_tls_private_key", "")).strip(),
        "enabled": bool(zedlink.get("connection_enabled", True)),
    }
    origin_tls_name = str(zedlink.get("connection_origin_tls_name", "")).strip()
    if origin_tls_name and provider in PROXY_PROVIDERS:
        route["origin_tls_name"] = origin_tls_name
    return route


def read_zed_settings(data: dict) -> dict:
    path = zed_settings_path(data)
    try:
        settings = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        raise ValueError("Zed settings use JSON comments; save this connection through settings.json") from error
    if not isinstance(settings, dict):
        raise ValueError("Zed settings root must be an object")
    return settings


def write_zed_settings(data: dict, settings: dict) -> None:
    path = zed_settings_path(data)
    if path.is_symlink():
        raise ValueError(f"refusing to replace symbolic link: {path}")
    descriptor, temporary_name = tempfile.mkstemp(prefix="settings-", dir=path.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(settings, stream, indent=2)
            stream.write("\n")
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        if temporary.exists():
            temporary.unlink()


def provider_defaults(provider: str) -> tuple[str | None, str | None]:
    address = None
    hostname = None
    if provider in ("tailscale", "headscale"):
        address, hostname = tailscale_defaults()
    elif provider == "netbird":
        address, hostname = netbird_defaults()
    elif provider == "wireguard":
        address, hostname = wireguard_defaults()
    elif provider == "zerotier":
        address = zerotier_address()
    elif provider in PROXY_PROVIDERS or provider == "ssh-local":
        address = "127.0.0.1"
    return address, hostname


def check_route_certificate(route: dict) -> None:
    if route["enabled"]:
        hostname = route.get("origin_tls_name") or urlsplit(route["url"]).hostname
        valid, detail = certificate_health(Path(route["cert"]), Path(route["key"]), hostname)
        if not valid:
            raise ValueError(f"Check the listener certificate for {hostname}. {detail}")


def prepare_connection_settings(data: dict, settings: dict) -> dict:
    zedlink = settings.get("zedlink")
    if not isinstance(zedlink, dict):
        raise ValueError("ZedLink settings are unavailable; run 'ZedLink: Repair setup'")
    provider = str(zedlink.get("connection_provider", "")).strip()
    if provider not in PROVIDERS:
        raise ValueError(f"unsupported connection provider: {provider}")
    current = primary_route(data)
    try:
        _, port = split_bind(str(zedlink.get("connection_bind", "")))
    except ValueError:
        port = next_route_port(data)
    address, hostname = provider_defaults(provider)
    if address is None:
        raise ValueError(
            f"No unique address detected. {PROVIDER_HELP[provider]} Enter the listener manually.")
    updated = json.loads(json.dumps(settings))
    draft = updated["zedlink"]
    draft["connection_label"] = PROVIDERS[provider]
    draft["connection_bind"] = f"{format_host(address)}:{port}"
    switching = current.get("provider") != provider
    if switching:
        for field, key in (("connection_url", "url"), ("connection_tls_certificate", "cert"),
                           ("connection_tls_private_key", "key"), ("connection_origin_tls_name", "origin_tls_name")):
            if draft.get(field) == current.get(key):
                draft[field] = ""
    if hostname and not draft.get("connection_url"):
        draft["connection_url"] = f"https://{hostname}:{port}"
    if provider not in PROXY_PROVIDERS:
        draft["connection_origin_tls_name"] = ""
    return updated


def update_connection_from_settings(data: dict, settings: dict) -> dict:
    route = connection_route_from_settings(settings)
    routes = [dict(existing) for existing in data["routes"]]
    existing_index = next(
        (index for index, existing in enumerate(routes) if existing["id"] == route["id"]),
        None)
    if existing_index is None:
        if len(routes) >= 16:
            raise ValueError("a maximum of 16 connection profiles is supported")
        routes.append(route)
    else:
        routes[existing_index] = route
    updated = dict(data)
    updated["routes"] = routes
    updated["primary_route_id"] = route["id"]
    updated = validate(updated)
    check_route_certificate(primary_route(updated))
    return updated


def select_connection_from_settings(data: dict, settings: dict) -> dict:
    zedlink = settings.get("zedlink")
    if not isinstance(zedlink, dict):
        raise ValueError("ZedLink settings are unavailable; run 'ZedLink: Repair setup'")
    identifier = str(zedlink.get("connection_id", "")).strip()
    route = next((route for route in data["routes"] if route["id"] == identifier), None)
    if route is None:
        raise ValueError(f"connection profile does not exist: {identifier}")
    if not route["enabled"]:
        raise ValueError("enable the connection before making it primary")
    check_route_certificate(route)
    updated = dict(data)
    updated["primary_route_id"] = identifier
    return validate(updated)


def launch_gateway_detached(action: str) -> subprocess.Popen:
    if action not in ("start-gateway", "restart-gateway"):
        raise ValueError(f"unsupported detached gateway action: {action}")
    return subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), action],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def restart_gateway_detached() -> None:
    launch_gateway_detached("restart-gateway")


def explain_tailscale_certificate_error(detail: str) -> str:
    lower = detail.lower()
    if "permission" in lower or "access denied" in lower:
        return (f"{detail}\nAllow this Linux user to request certificates with "
                "'sudo tailscale set --operator=$USER', then retry.")
    if "https" in lower or "cert domain" in lower or "not allowed" in lower:
        return (f"{detail}\nEnable MagicDNS and HTTPS at {TAILSCALE_DNS_ADMIN_URL}. "
                "A tailnet Owner, Admin, or Network admin may need to do this.")
    if "rate" in lower or "too many certificates" in lower:
        return f"{detail}\nCertificate issuance is rate limited; do not repeatedly retry."
    return detail


def ensure_tailscale_certificate(
        cert_path: Path, key_path: Path, hostname: str, *, renew: bool = False,
        confirm: bool = True) -> None:
    healthy, detail = certificate_health(cert_path, key_path, hostname, require_trust=True)
    if healthy and not renew:
        print(f"Tailscale TLS certificate: {detail}")
        return
    if cert_path.exists() or key_path.exists():
        if not cert_path.is_file() or not key_path.is_file():
            raise ValueError("only one TLS file exists; remove or repair the incomplete certificate pair")
        print(f"\nThe existing TLS certificate needs attention: {detail}")
    else:
        print("\nThe TLS certificate files do not exist yet.")
    print(f"ZedLink can request a certificate for {hostname} with Tailscale.")
    print("Certificate issuance publishes this hostname in public Certificate Transparency logs.")
    verb = "Renew" if cert_path.exists() and key_path.exists() else "Create"
    if confirm:
        create = input(f"{verb} the certificate and key now? [Y/n]: ").strip().lower()
        if create not in ("", "y", "yes"):
            raise ValueError("TLS certificate setup was cancelled; create the files and run setup again")
    else:
        print(f"{verb}ing the certificate automatically.")
    if cert_path.parent != key_path.parent:
        raise ValueError("automatic certificate creation requires certificate and key in the same directory")
    private_directory(config_path().parent)
    private_directory(cert_path.parent)
    with tempfile.TemporaryDirectory(prefix="tailscale-cert-", dir=cert_path.parent) as temporary:
        staged_cert = Path(temporary) / "certificate.pem"
        staged_key = Path(temporary) / "private-key.pem"
        try:
            subprocess.run(
                ["tailscale", "cert", "--min-validity", TAILSCALE_CERT_RENEWAL_WINDOW,
                 "--cert-file", str(staged_cert), "--key-file", str(staged_key), hostname],
                capture_output=True, text=True, timeout=60, check=True)
        except subprocess.CalledProcessError as error:
            message = (error.stderr or error.stdout or "tailscale cert failed").strip()
            raise ValueError(explain_tailscale_certificate_error(message)) from error
        except subprocess.TimeoutExpired as error:
            raise ValueError("Tailscale certificate request timed out; check tailscaled connectivity") from error
        os.chmod(staged_cert, 0o600)
        os.chmod(staged_key, 0o600)
        staged_ok, staged_detail = certificate_health(staged_cert, staged_key, hostname, require_trust=True)
        if not staged_ok:
            raise ValueError(f"Tailscale returned an unusable certificate: {staged_detail}")
        staged_cert.replace(cert_path)
        staged_key.replace(key_path)
    print(f"Saved TLS certificate: {cert_path}")
    print(f"Saved private TLS key: {key_path}")
    print(f"Certificate check: {staged_detail}")


def setup_tailscale_certificate() -> None:
    print("\nZedLink Tailscale setup")
    print("This checks the workstation connection, MagicDNS name, and browser-trusted HTTPS certificate.")
    address, hostname = tailscale_preflight()
    print(f"PASS  Tailscale connected: {address}")
    print(f"PASS  MagicDNS hostname: {hostname}")
    tls_directory = config_path().parent / "tls"
    cert_path = tls_directory / f"{hostname}.crt"
    key_path = tls_directory / f"{hostname}.key"
    healthy, detail = certificate_health(cert_path, key_path, hostname, require_trust=True)
    if healthy:
        print(f"PASS  HTTPS certificate: {detail}")
        renew = input("Renew it now anyway? [y/N]: ").strip().lower() in ("y", "yes")
        if renew:
            ensure_tailscale_certificate(cert_path, key_path, hostname, renew=True)
    else:
        ensure_tailscale_certificate(cert_path, key_path, hostname, renew=True)
    print("\nClient device check")
    print("1. Install Tailscale on the phone or computer.")
    print("2. Sign in to the same tailnet and leave Tailscale connected.")
    print(f"3. Open https://{hostname}:44679 after the ZedLink gateway starts.")
    print("4. Pair the browser or app with ZedLink; tailnet access alone is not authorization.")
    if config_path().is_file():
        enable_certificate_renewal_during_setup(validate(read_config()))
    else:
        print("Automatic renewal will be enabled when you run ZedLink project setup.")


def renew_tailscale_certificates(data: dict, *, force: bool = False) -> int:
    routes = [route for route in data["routes"]
              if route["enabled"] and route["provider"] == "tailscale"]
    if not routes:
        raise ValueError("no enabled Tailscale connection profile is configured")
    pending = []
    for route in routes:
        hostname = urlsplit(route["url"]).hostname or ""
        cert_path = Path(route["cert"])
        key_path = Path(route["key"])
        healthy, detail = certificate_health(cert_path, key_path, hostname, require_trust=True)
        if healthy and not force and not certificate_needs_renewal(cert_path):
            print(f"PASS  {route['label']}: {detail}; renewal is not needed")
        else:
            pending.append((route, hostname, cert_path, key_path, detail))
    if not pending:
        return 0
    address, detected_hostname = tailscale_preflight()
    print(f"Tailscale connected at {address} as {detected_hostname}.")
    renewed = 0
    for route, hostname, cert_path, key_path, detail in pending:
        if hostname != detected_hostname:
            raise ValueError(
                f"profile {route['id']} uses {hostname}, but this Tailscale client is "
                f"{detected_hostname}; update the profile instead of silently changing identity")
        print(f"RENEW {route['label']}: {detail}")
        ensure_tailscale_certificate(
            cert_path, key_path, hostname, renew=True, confirm=False)
        renewed += 1
    if renewed:
        state = Path(data["state_dir"])
        try:
            result = admin(state, "reload-tls")
            if result.get("reloaded") is not True:
                raise ValueError("gateway rejected the TLS reload")
            print(f"Reloaded TLS for {len(result.get('listeners', []))} running gateway listener(s).")
        except (OSError, subprocess.CalledProcessError, ValueError, KeyError):
            print("Gateway is offline; it will load the renewed certificate on its next start.")
    return renewed


def systemd_user_directory() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    return base / "systemd/user"


def systemd_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def renewal_unit_paths() -> tuple[Path, Path]:
    directory = systemd_user_directory()
    return directory / RENEWAL_SERVICE, directory / RENEWAL_TIMER


def write_private_text(path: Path, content: str) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(prefix=path.name + "-", dir=path.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(content)
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        if temporary.exists():
            temporary.unlink()


def mac_agent(action: str) -> tuple[str, Path, dict]:
    if action not in ("renew-certificates", "start-gateway"):
        raise ValueError("Unsupported login agent")
    label = "dev.zedlink." + action
    path = Path.home() / "Library/LaunchAgents" / (label + ".plist")
    environment = {"PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"}
    if "XDG_CONFIG_HOME" in os.environ:
        environment["XDG_CONFIG_HOME"] = os.environ["XDG_CONFIG_HOME"]
    settings = dict(Label=label, RunAtLoad=True, EnvironmentVariables=environment,
                    ProgramArguments=[sys.executable, str(Path(__file__).resolve()), action],
                    ZedLinkManaged=True)
    if action == "renew-certificates":
        settings["StartInterval"] = 86400
    return label, path, settings


def manage_mac_agent(action: str, operation: str) -> None:
    if sys.platform != "darwin" or operation not in {"install", "remove", "status"}:
        raise ValueError("Login agents require macOS")
    label, path, settings = mac_agent(action)
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{label}"
    loaded = subprocess.run(["launchctl", "print", service], capture_output=True).returncode == 0
    if operation == "status":
        print(f"{label} installed={path.is_file()} loaded={loaded}")
        return
    if path.is_symlink() or (loaded and not path.exists()):
        raise ValueError(f"Refusing to change an unmanaged login agent: {label}")
    if path.exists():
        old = plistlib.loads(path.read_bytes())
        if old.get("Label") != label or old.get("ZedLinkManaged") is not True:
            raise ValueError(f"Refusing to change an unmanaged login agent: {path}")
    if operation == "remove":
        if loaded:
            subprocess.run(["launchctl", "bootout", service], check=True)
        path.unlink(missing_ok=True)
        return
    if loaded:
        if settings != old:
            raise ValueError("Remove the existing login agent before changing its installation.")
        return
    write_private_text(path, plistlib.dumps(settings).decode("utf-8"))
    subprocess.run(["launchctl", "bootstrap", domain, str(path)], check=True)


def install_certificate_renewal(data: dict) -> None:
    tailscale_routes = [route for route in data["routes"]
                        if route["enabled"] and route["provider"] == "tailscale"]
    if not tailscale_routes:
        raise ValueError("configure and enable a Tailscale connection before enabling renewal")
    for route in tailscale_routes:
        hostname = urlsplit(route["url"]).hostname or ""
        healthy, detail = certificate_health(Path(route["cert"]), Path(route["key"]), hostname, require_trust=True)
        if not healthy:
            raise ValueError(f"set up the {route['label']} certificate first: {detail}")
    if sys.platform == "darwin":
        manage_mac_agent("renew-certificates", "install")
        return
    service_path, timer_path = renewal_unit_paths()
    manager = systemd_quote(str(Path(__file__).resolve()))
    python = systemd_quote(sys.executable)
    service = f"""[Unit]
Description=Renew ZedLink Tailscale HTTPS certificates

[Service]
Type=oneshot
ExecStart={python} {manager} renew-certificates
NoNewPrivileges=true
PrivateTmp=true
"""
    timer = f"""[Unit]
Description=Check ZedLink Tailscale HTTPS certificates

[Timer]
OnBootSec=10m
OnUnitActiveSec=12h
RandomizedDelaySec=1h
Persistent=true
Unit={RENEWAL_SERVICE}

[Install]
WantedBy=timers.target
"""
    write_private_text(service_path, service)
    write_private_text(timer_path, timer)
    subprocess.run(["systemctl", "--user", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "--user", "enable", "--now", RENEWAL_TIMER], check=True)
    print("Automatic Tailscale certificate renewal is enabled.")
    print("ZedLink checks every 12 hours and renews only inside the final 30 days.")
    print("A running gateway reloads the validated certificate without losing pairings or sessions.")


def certificate_renewal_status(data: dict) -> None:
    if sys.platform == "darwin":
        manage_mac_agent("renew-certificates", "status")
        return
    service_path, timer_path = renewal_unit_paths()
    enabled = subprocess.run(
        ["systemctl", "--user", "is-enabled", "--quiet", RENEWAL_TIMER]).returncode == 0
    active = subprocess.run(
        ["systemctl", "--user", "is-active", "--quiet", RENEWAL_TIMER]).returncode == 0
    print(f"Automatic renewal: {'enabled' if enabled else 'disabled'}")
    print(f"Renewal timer: {'active' if active else 'inactive'}")
    print(f"Service file: {'installed' if service_path.is_file() else 'missing'}")
    print(f"Timer file: {'installed' if timer_path.is_file() else 'missing'}")
    for route in data["routes"]:
        if route["enabled"] and route["provider"] == "tailscale":
            hostname = urlsplit(route["url"]).hostname or ""
            healthy, detail = certificate_health(Path(route["cert"]), Path(route["key"]), hostname, require_trust=True)
            state = "PASS" if healthy else "FAIL"
            due = "renewal due" if certificate_needs_renewal(Path(route["cert"])) else "renewal not due"
            print(f"{state}  {route['label']}: {detail}; {due}")


def remove_certificate_renewal() -> None:
    if sys.platform == "darwin":
        manage_mac_agent("renew-certificates", "remove")
        return
    service_path, timer_path = renewal_unit_paths()
    subprocess.run(
        ["systemctl", "--user", "disable", "--now", RENEWAL_TIMER],
        capture_output=True, text=True)
    for path in (timer_path, service_path):
        if path.exists():
            path.unlink()
    subprocess.run(["systemctl", "--user", "daemon-reload"], check=True)
    print("Automatic Tailscale certificate renewal is disabled.")


def enable_certificate_renewal_during_setup(data: dict) -> None:
    if not any(route["enabled"] and route["provider"] == "tailscale"
               for route in data["routes"]):
        return
    try:
        install_certificate_renewal(data)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Automatic certificate renewal was not enabled: {error}")
        print("Run 'ZedLink: Enable automatic certificate renewal' after fixing that issue.")


def save_config(data: dict) -> None:
    data = validate(data)
    path = config_path()
    private_directory(path.parent)
    state = Path(data["state_dir"])
    for directory in (state, state / "probe", state / "gateway"):
        private_directory(directory)
    temporary = None
    try:
        descriptor, name = tempfile.mkstemp(prefix="config-", dir=path.parent)
        temporary = Path(name)
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(data, stream, indent=2)
            stream.write("\n")
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        if temporary and temporary.exists():
            temporary.unlink()
    print(f"Saved private configuration: {path}")
    print("No model settings or device credentials were changed.")


def configure() -> None:
    try:
        saved = read_config()
    except FileNotFoundError:
        old = {}
    else:
        old = validate(saved)

    print("\nZedLink connection setup")
    current = primary_route(old) if old else None
    provider = current["provider"] if current else choose_provider()
    answers = {
        "project_root": prompt_value("Project to open in patched Zed", old.get("project_root", "")),
        "state_dir": prompt_value("Private state directory", old.get("state_dir", str(Path.home() / ".local/state/zedlink"))),
        "zed_user_data_dir": prompt_value("Existing Zed user data directory (blank for default profile)",
                                          old.get("zed_user_data_dir", ""), required=False),
    }
    updated_route = prompt_route(old or {"routes": []}, provider, current=current, primary=True)
    route_id = updated_route["id"]
    routes = [route for route in old.get("routes", []) if route["id"] != route_id]
    routes.insert(0, updated_route)
    data = {
        "version": 2,
        "project_root": answers["project_root"],
        "state_dir": answers["state_dir"],
        "primary_route_id": route_id,
        "routes": routes,
        "zed_user_data_dir": answers["zed_user_data_dir"],
    }
    if (old and old["state_dir"] == str(Path(answers["state_dir"]).expanduser().resolve())
            and old["project_root"] == str(Path(answers["project_root"]).expanduser().resolve())):
        data["targets"] = old["targets"]
    elif old and len(old["targets"]) > 1:
        raise ValueError("Changing the default folder or state directory would discard registered projects. "
                         "Use Projects and Windows to register this folder instead.")
    data = validate(data)
    if not old:
        private_directory(Path(data["state_dir"]))
        template = write_frontend_template(primary_route(data), Path(data["state_dir"]))
        if template:
            print(f"Frontend template: {template}")
    save_config(data)
    sync_zed_settings(data)
    enable_certificate_renewal_during_setup(data)


def quick_setup(project_root: str) -> None:
    project = Path(project_root).expanduser().resolve(strict=True)
    if not project.is_dir():
        raise ValueError("current Zed worktree must be a directory")
    if not ZED.is_file() or not GATEWAY.is_file():
        print("Building the pinned patched Zed and gateway. The first build may take a while.")
        subprocess.run(["bash", str(ROOT / "tools/install_linux.sh")], check=True)
    try:
        saved = read_config()
    except FileNotFoundError:
        address, hostname = tailscale_defaults()
        if not address or not hostname:
            raise ValueError("automatic setup requires a connected Tailscale client; use 'ZedLink: Configure' for another route")
        tls_directory = config_path().parent / "tls"
        cert_path = tls_directory / f"{hostname}.crt"
        key_path = tls_directory / f"{hostname}.key"
        ensure_tailscale_certificate(cert_path, key_path, hostname)
        route = dict(
            id="tailscale", label="Tailscale", provider="tailscale", kind="direct_tls",
            enabled=True,
            bind=f"{address}:44679", url=f"https://{hostname}:44679",
            cert=str(cert_path), key=str(key_path),
        )
        data = dict(
            version=2,
            project_root=str(project),
            state_dir=str(Path.home() / ".local/state/zedlink"),
            primary_route_id="tailscale",
            routes=[route],
            zed_user_data_dir="",
        )
    else:
        # Missing files in an existing profile must never trigger first-time setup.
        data = validate(saved)
        if data["project_root"] != str(project):
            if not any(target.get("project_root") == str(project) for target in data["targets"]):
                add_project(data, str(project))
            else:
                print("This folder is already registered. Use /remote-control in the intended conversation.")
            return
    save_config(data)
    sync_zed_settings(data)
    enable_certificate_renewal_during_setup(data)
    subprocess.run([sys.executable, str(ROOT / "tools/zed_task_installer.py"), "install"],
                   check=True)
    launcher = install_desktop_launcher()
    cli = install_cli_launcher(data)
    print(f"\nZedLink is configured for this Zed project: {project}")
    print("Global ZedLink tasks are installed and available from any Zed project.")
    print(f"Application launcher installed: {launcher}")
    print(f"Patched Zed command installed: {cli}")
    print("Next: open 'ZedLink — Patched Zed', then use /remote-control in its Agent thread.")


def netbird_defaults() -> tuple[str | None, str | None]:
    try:
        status = json.loads(subprocess.check_output(
            ["netbird", "status", "--json"], text=True, timeout=4,
            stderr=subprocess.DEVNULL))
        return netbird_address(status)
    except (OSError, ValueError, json.JSONDecodeError,
            subprocess.CalledProcessError, subprocess.TimeoutExpired):
        pass
    return None, None


def wireguard_defaults() -> tuple[str | None, str | None]:
    addresses = wireguard_addresses()
    # Choosing the wrong interface would silently select a different network.
    return (addresses[0], None) if len(addresses) == 1 else (None, None)


def next_route_port(data: dict) -> int:
    used = {split_bind(route["bind"])[1] for route in data["routes"]}
    for port in range(44679, 44779):
        if port not in used:
            return port
    raise ValueError("no free ZedLink route port in the managed range")


def prompt_value(label: str, default: str = "", required: bool = True) -> str:
    while True:
        suffix = f" [{default}]" if default else ""
        value = input(f"{label}{suffix}: ").strip() or default
        if value or not required:
            return value
        print("  A value is required.")


def valid_dns_name(host: str) -> bool:
    return len(host) <= 253 and all(
        re.fullmatch(r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?", part)
        for part in host.split("."))


def write_frontend_template(route: dict, state: Path, *, tunnel_host: str | None = None) -> Path | None:
    if route["provider"] not in ("cloudflare", "ssh-reverse", "ssh-local"):
        return None
    directory = state / "frontends" / route["id"]
    private_directory(directory.parent)
    private_directory(directory)
    address, port = split_bind(route["bind"])
    public_hostname = urlsplit(route["url"]).hostname
    origin_name = route.get("origin_tls_name", public_hostname)
    if route["provider"] == "cloudflare":
        if tunnel_host is not None:
            if not valid_dns_name(tunnel_host) or tunnel_host.lower() == public_hostname:
                raise ValueError("Enter a separate Tunnel DNS hostname without a scheme or path")
            # Regenerating must preserve any reviewed local secrets or edits.
            directory = Path(tempfile.mkdtemp(prefix="worker-", dir=directory))
            source = ROOT / "deploy/cloudflare-worker"
            config = json.loads((source / "wrangler.jsonc").read_text(encoding="utf-8"))
            config["vars"].update(ZEDLINK_PUBLIC_ORIGIN=route["url"], ZEDLINK_ORIGIN=f"https://{tunnel_host}")
            for filename in ("worker.mjs", "README.md"):
                write_private_text(directory / filename, (source / filename).read_text(encoding="utf-8"))
            write_private_text(directory / "wrangler.jsonc", json.dumps(config, indent=2) + "\n")
        content = f"""# Replace the two placeholders after creating a named Cloudflare Tunnel.
# Protect {route['url']} with a Cloudflare Access self-hosted application.
{f'# Restrict {tunnel_host} to the Worker service token. Review README.md.' if tunnel_host else '# Direct browser route without a Worker.'}
tunnel: REPLACE_WITH_TUNNEL_UUID
credentials-file: /private/path/REPLACE_WITH_TUNNEL_UUID.json
ingress:
  - hostname: {tunnel_host or public_hostname}
    service: https://{format_host(str(address))}:{port}
    originRequest:
      originServerName: {origin_name}
      connectTimeout: 10s
  - service: http_status:404
"""
        path = directory / "cloudflared.yml"
    elif route["provider"] == "ssh-reverse":
        public_port = urlsplit(route["url"]).port or 443
        content = f"""# VPS Caddyfile. The reverse SSH port stays on VPS loopback.
https://{public_hostname}:{public_port} {{
    reverse_proxy https://127.0.0.1:{port} {{
        transport http {{
            tls_server_name {origin_name}
        }}
    }}
}}

# Workstation command template. Replace USER and VPS_HOST.
# ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \\
#   -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes -R 127.0.0.1:{port}:{format_host(str(address))}:{port} USER@VPS_HOST
"""
        path = directory / "Caddyfile"
    else:
        content = f"""Open an SSH local forward from the client computer:

ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 \\
  -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes -L 127.0.0.1:{port}:{format_host(str(address))}:{port} USER@ZED_WORKSTATION

Map {public_hostname} to 127.0.0.1 on that client, then open {route['url']}.
The hostname must match the configured TLS certificate. Keep strict host-key checking enabled.
"""
        path = directory / "README.txt"
    if path.exists():
        path = Path(tempfile.mkdtemp(prefix="frontend-", dir=directory)) / path.name
    write_private_text(path, content)
    return path


def choose_provider() -> str:
    print("\nConnection providers")
    keys = list(PROVIDERS)
    for index, key in enumerate(keys, 1):
        print(f"{index}. {PROVIDERS[key]}")
    choice = prompt_value("Provider number", "1")
    if not choice.isdigit() or not 1 <= int(choice) <= len(keys):
        raise ValueError("invalid provider number")
    return keys[int(choice) - 1]


def prompt_route(data: dict, provider: str, *, current=None, primary=False) -> dict:
    current = current or {}
    print(f"Setting up {PROVIDERS[provider]}")
    identifier = current.get("id", provider)
    label = current.get("label", PROVIDERS[provider])
    if not primary:
        existing = {route["id"] for route in data["routes"]}
        counter = 2
        while identifier in existing:
            identifier = f"{provider}-{counter}"
            counter += 1
        identifier = prompt_value("Route ID", identifier)
        label = prompt_value("Display name", label)
    port = split_bind(current["bind"])[1] if current else next_route_port(data)
    address, hostname = provider_defaults(provider)
    kind = current.get("kind", "proxy_tls" if provider in PROXY_PROVIDERS else "direct_tls")
    print(PROVIDER_HELP[provider])
    if provider == "cloudflare":
        print("For a Worker, enter its public URL here. The Tunnel uses a separate hostname.")
    if provider in ("netbird", "wireguard", "zerotier", "headscale", "tailscale") and not address:
        print("No unique private address detected. Enter the intended VPN listener manually.")
    default_bind = f"{format_host(address)}:{port}" if address else ""
    bind = prompt_value("Private or loopback listener IP:port", current.get("bind", default_bind))
    _, port = split_bind(bind)
    suggested_url = f"https://{hostname}:{port}" if hostname else ""
    url = prompt_value("Public trusted HTTPS origin" if kind == "proxy_tls" else "Trusted HTTPS origin",
                       current.get("url", suggested_url))
    client_host, _ = validate_origin(url)
    origin_name = None
    if kind == "proxy_tls":
        origin_name = prompt_value("Hostname covered by the local origin certificate",
                                   current.get("origin_tls_name", ""))
    if provider == "tailscale" and hostname and client_host == hostname:
        tls = config_path().parent / "tls"
        cert = current.get("cert", str(tls / f"{hostname}.crt"))
        key = current.get("key", str(tls / f"{hostname}.key"))
        ensure_tailscale_certificate(Path(cert), Path(key), hostname)
    else:
        print(f"The certificate must cover {origin_name or client_host}. Check trust on the connecting device.")
        cert = prompt_value("TLS certificate PEM path", current.get("cert", ""))
        key = prompt_value("TLS private key PEM path", current.get("key", ""))
    enabled = primary or prompt_value("Enable this listener on gateway restart? (y/N)", "n").lower() == "y"
    route = validate_route(dict(id=identifier, label=label, provider=provider, kind=kind, bind=bind,
                                url=url, cert=cert, key=key, enabled=enabled,
                                origin_tls_name=origin_name or ""))
    check_route_certificate(route)
    return route


def add_route(data: dict) -> dict:
    route = prompt_route(data, choose_provider())
    updated = dict(data)
    updated["routes"] = data["routes"] + [route]
    updated = validate(updated)
    template = write_frontend_template(route, Path(updated["state_dir"]))
    save_config(updated)
    print(f"Added {'enabled' if route['enabled'] else 'disabled'} listener definition: {route['label']}")
    print("The provider route remains unavailable until its VPN, connector, tunnel, or SSH path is configured.")
    if template:
        print(f"Frontend template: {template}")
    print("Run 'ZedLink: Restart gateway' to activate enabled listener changes.")
    return updated


def manage_routes(data: dict) -> None:
    print("\nConfigured ZedLink routes")
    for index, route in enumerate(data["routes"], 1):
        flags = []
        if route["id"] == data["primary_route_id"]:
            flags.append("primary")
        flags.append("enabled" if route["enabled"] else "disabled")
        print(f"{index}. {route['label']} [{route['provider']}] {route['url']} -> {route['bind']} ({', '.join(flags)})")
    print("\na. Add route\nt. Toggle enabled\np. Make primary\nr. Remove route\ng. Generate frontend template\nw. Generate Cloudflare Worker and Tunnel templates\nEnter. Exit")
    action = input("Action: ").strip().lower()
    if not action:
        return
    if action == "a":
        add_route(data)
        return
    if action not in ("t", "p", "r", "g", "w"):
        raise ValueError("invalid route action")
    choice = prompt_value("Route number")
    if not choice.isdigit() or not 1 <= int(choice) <= len(data["routes"]):
        raise ValueError("invalid route number")
    index = int(choice) - 1
    route = data["routes"][index]
    updated = dict(data)
    updated["routes"] = [dict(item) for item in data["routes"]]
    if action == "t":
        updated["routes"][index]["enabled"] = not route["enabled"]
        check_route_certificate(updated["routes"][index])
    elif action == "p":
        if not route["enabled"]:
            raise ValueError("enable the route before making it primary")
        check_route_certificate(route)
        updated["primary_route_id"] = route["id"]
    elif action == "r":
        if len(updated["routes"]) == 1:
            raise ValueError("cannot remove the only route")
        if updated["primary_route_id"] == route["id"]:
            raise ValueError("Choose another enabled primary route before removing this one")
        if input(f"Type REMOVE to delete {route['label']}: ").strip() != "REMOVE":
            return
        updated["routes"].pop(index)
    else:
        tunnel_host = None
        if action == "w":
            if route["provider"] != "cloudflare":
                raise ValueError("Choose a Cloudflare Tunnel + Access profile")
            print(f"Public Worker origin is {route['url']}. Cloudflare terminates TLS.")
            tunnel_host = prompt_value("Separate Access-protected Tunnel hostname")
        template = write_frontend_template(route, Path(data["state_dir"]), tunnel_host=tunnel_host)
        if template is None:
            raise ValueError("this route does not use a generated frontend template")
        print(f"Frontend template: {template}")
        return
    save_config(updated)
    print("Route configuration updated. Run 'ZedLink: Restart gateway' to apply it.")


def write_listener_file(data: dict) -> Path:
    state = Path(data["state_dir"])
    directory = state / "gateway"
    private_directory(directory)
    path = directory / "listeners.json"
    payload = {
        "version": 1,
        "listeners": [
            {key: route[key] for key in ("id", "bind", "cert", "key", "url")}
            for route in data["routes"] if route["enabled"]
        ],
    }
    descriptor, name = tempfile.mkstemp(prefix="listeners-", dir=directory)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(payload, stream, indent=2)
            stream.write("\n")
        os.chmod(temporary, 0o600)
        temporary.replace(path)
    finally:
        if temporary.exists():
            temporary.unlink()
    return path


def write_target_file(data: dict, *, stage=False) -> Path:
    state = Path(data["state_dir"])
    for target in data["targets"]:
        if "project_root" in target:
            private_directory(state / "probes")
            private_directory(Path(target["probe"]).parent)
    directory = state / "gateway"
    private_directory(directory)
    path = directory / ("targets.next" if stage else "targets.json")
    write_private_text(path, json.dumps({"version": 1, "targets": data["targets"]}, indent=2) + "\n")
    return path


AUTOMATION_ACTIONS = ("discovery-on", "discovery-off", "reconnect-on", "reconnect-off",
                      "include-project", "exclude-project", "share-new", "manual-share")


@contextmanager
def project_update(state: Path):
    # Two editor processes can approve different folders at the same time.
    private_directory(state)
    descriptor = os.open(state, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def read_automation(state: Path) -> dict:
    path = state / "automation.json"
    try:
        metadata = path.lstat()
    except FileNotFoundError:
        return dict(version=1, discover=True, reconnect=True, excluded=[], share_new=[])
    if path.is_symlink() or not path.is_file() or metadata.st_mode & 0o077 or metadata.st_size > 131072:
        raise ValueError("Automation settings must be a private local file.")
    policy = json.loads(path.read_text(encoding="utf-8"))
    if (not isinstance(policy, dict) or policy.get("version") != 1
            or any(type(policy.get(key)) is not bool for key in ("discover", "reconnect"))
            or any(not isinstance(policy.get(key), list)
                   or any(not isinstance(item, str) or not Path(item).is_absolute() for item in policy[key])
                   for key in ("excluded", "share_new"))):
        raise ValueError("Invalid project automation settings.")
    return policy


def project_path(data: dict, target: dict) -> str | None:
    if target["probe"] == str(Path(data["state_dir"]) / "probe/zedlink.sock"):
        return data["project_root"]
    return target.get("project_root")


def update_automation(data: dict, action: str, identifier: str | None) -> None:
    state = Path(data["state_dir"])
    policy = read_automation(state)
    if action in ("discovery-on", "discovery-off"):
        policy["discover"] = action == "discovery-on"
    elif action in ("reconnect-on", "reconnect-off"):
        policy["reconnect"] = action == "reconnect-on"
    else:
        target = next((item for item in data["targets"] if item["id"] == identifier), None)
        root = project_path(data, target) if target else None
        if not root or action not in AUTOMATION_ACTIONS:
            raise ValueError("Select a registered local project.")
        excluded, share_new = set(policy["excluded"]), set(policy["share_new"])
        if action == "exclude-project":
            excluded.add(root)
            share_new.discard(root)
        elif action == "include-project":
            excluded.discard(root)
        elif action == "share-new":
            if root.startswith("/.zedlink-remote-v1/"):
                raise ValueError("Use /remote-control in each remote conversation.")
            if root in excluded or not policy["reconnect"]:
                raise ValueError("Enable project reconnection before automatic sharing.")
            share_new.add(root)
        else:
            share_new.discard(root)
        policy.update(excluded=sorted(excluded), share_new=sorted(share_new))
    write_private_text(state / "automation.json", json.dumps(policy))
    print("Automation settings saved.")


def apply_projects(data: dict) -> None:
    state = Path(data["state_dir"])
    status, _, _ = local_gateway_status(state)
    if status == "unavailable":
        write_target_file(data)
        print("Saved. The gateway will use these projects on startup.")
        return
    if status == "online":
        staged = write_target_file(data, stage=True)
        try:
            if admin(state, "reload-targets").get("reloaded") is True:
                print("Project list updated. Other connections stayed open.")
                return
        except (ValueError, OSError, subprocess.CalledProcessError):
            pass
        finally:
            staged.unlink(missing_ok=True)
    print("Saved. Live update unconfirmed. Restart the updated gateway to apply pending changes.")


def add_project(data: dict, project_root: str) -> None:
    if project_root.startswith("/.zedlink-remote-v1/"):
        state = Path(data["state_dir"])
        if not re.fullmatch(r"/\.zedlink-remote-v1/remote-[a-zA-Z0-9_-]{0,32}-[0-9a-f]{24}", project_root) or \
                project_root not in open_projects(state, read_automation(state)):
            raise ValueError("Select a remote workspace currently advertised by patched Zed.")
        root = Path(project_root)
    else:
        root = Path(project_root).expanduser().resolve(strict=True)
    if not project_root.startswith("/.zedlink-remote-v1/") and (not root.is_dir() or root == Path(root.anchor)):
        raise ValueError("choose a project directory")
    identifier = "project-" + hashlib.sha256(os.fsencode(root)).hexdigest()[:16]
    target = {"id": identifier, "label": root.name, "project_root": str(root)}
    updated = validate({**data, "targets": [*data["targets"], target]})
    save_config(updated)
    apply_projects(updated)


def set_workspace_access(data: dict, identifier: str, controls: set[str]) -> None:
    target = next((target for target in data["targets"] if target["id"] == identifier), None)
    root = project_path(data, target) if target else None
    if not root or root.startswith("/.zedlink-remote-v1/") or controls - {"edit", "git", "sync"}:
        raise ValueError("Choose a registered local project and one or more supported controls.")
    parent = Path(target["probe"]).parent
    private_directory(parent)
    write_private_text(parent / "workspace-access.json", json.dumps({
        "project_root": root, "edit": "edit" in controls, "git": "git" in controls, "sync": "sync" in controls,
    }))


def remove_project(data: dict, identifier: str) -> None:
    target = next((item for item in data["targets"] if item["id"] == identifier), None)
    if not target or not target.get("project_root"):
        raise ValueError("Choose a registered additional project. Refresh the list and try again.")
    if not target["project_root"].startswith("/.zedlink-remote-v1/"):
        set_workspace_access(data, identifier, set())
    updated = validate({**data, "targets": [item for item in data["targets"] if item["id"] != identifier]})
    policy = read_automation(Path(data["state_dir"]))
    for key in ("excluded", "share_new"):
        policy[key] = [root for root in policy[key] if root != target["project_root"]]
    save_config(updated)
    write_private_text(Path(data["state_dir"]) / "automation.json", json.dumps(policy))
    apply_projects(updated)


def manage_targets(data: dict) -> None:
    print("\nConfigured patched Zed targets")
    for index, target in enumerate(data["targets"], 1):
        print(f"{index}. {target['label']} [{target['id']}] -> {target.get('project_root', target['probe'])}")
    print("\np. Add project for /remote-control\na. Add existing probe socket\nr. Remove target\nEnter. Exit")
    action = input("Action: ").strip().lower()
    if not action:
        return
    updated = dict(data)
    updated["targets"] = [dict(target) for target in data["targets"]]
    if action == "p":
        print("Registered projects reconnect automatically on open unless disabled. Existing conversations stay private until shared.")
        add_project(data, prompt_value("Project directory"))
        return
    if action == "a":
        identifier = prompt_value("Target id (lowercase)")
        label = prompt_value("Target label")
        probe = prompt_value("Absolute private probe socket path")
        updated["targets"].append({"id": identifier, "label": label, "probe": probe})
    elif action == "r":
        if len(updated["targets"]) == 1:
            raise ValueError("cannot remove the only Zed target")
        choice = prompt_value("Target number")
        if not choice.isdigit() or not 1 <= int(choice) <= len(updated["targets"]):
            raise ValueError("invalid target number")
        selected = updated["targets"][int(choice) - 1]
        if selected["probe"] == str(Path(data["state_dir"]) / "probe/zedlink.sock"):
            raise ValueError("Keep the default project registered. Choose an additional project.")
        if selected.get("project_root"):
            remove_project(data, selected["id"])
            return
        updated["targets"].pop(int(choice) - 1)
    else:
        raise ValueError("invalid target action")
    updated = validate(updated)
    save_config(updated)
    apply_projects(updated)


def choose_route(data: dict) -> dict:
    enabled = [route for route in data["routes"] if route["enabled"]]
    if len(enabled) == 1:
        return enabled[0]
    primary = primary_route(data)
    print("Choose the origin this device can reach:")
    for index, route in enumerate(enabled, 1):
        marker = " (default)" if route["id"] == primary["id"] else ""
        print(f"{index}. {route['label']} — {route['url']}{marker}")
    answer = input("Route number [default]: ").strip()
    if not answer:
        return primary
    if not answer.isdigit() or not 1 <= int(answer) <= len(enabled):
        raise ValueError("invalid route number")
    return enabled[int(answer) - 1]


def pairing_command(route: dict, state: Path, mode: str | None) -> list[str]:
    command = [sys.executable, str(ROOT / "tools/pair_phone.py"), route["url"], str(state / "gateway")]
    if mode:
        command += ["--mode", mode]
    if route["provider"] == "cloudflare":
        # Access can redirect before ZedLink can remove the URL fragment.
        command.append("--manual-code")
    return command


def listener_problem(route: dict, listeners: list | None) -> str | None:
    if listeners is None:
        return None  # Older gateways only report identity and device count.
    for listener in listeners:
        if (listener["id"] == route["id"] and listener["url"] == route["url"]
                and split_bind(listener["bind"]) == split_bind(route["bind"])):
            if listener["bound"] is True:
                return None
            return "Waiting for the configured address. Check the interface and port. The gateway will retry."
    return "The running gateway has different listener settings. Restart it to apply this profile."


def check_route(route: dict, expected: str | None, listeners=None) -> dict:
    problem = listener_problem(route, listeners)
    if problem:
        return {"host_ready": False, "phone_verified": False, "checks": [
            {"check": "listener", "status": "fail", "detail": problem}]}
    if route.get("provider") == "ssh-local":
        result = endpoint_check(route, expected, local_origin=True)
        result["origin_ready"] = result["host_ready"]
        result["checks"].append({"check": "client_forward", "status": "unknown",
                                 "detail": "Test the SSH forward and HTTPS name on the client."})
        return result
    result = endpoint_check(route, expected)
    if route["kind"] == "proxy_tls":
        local = endpoint_check(route, expected, local_origin=True)
        result["origin_ready"] = local["host_ready"]
        result["origin_elapsed_ms"] = local.get("elapsed_ms")
        result["origin_certificate_expires_at"] = local.get("certificate_expires_at")
        for row in local["checks"]:
            if row["check"] == "expiry":
                result["checks"].insert(0, {**row, "check": "origin_expiry"})
        result["checks"].insert(0, {
            "check": "loopback_origin", "status": local["checks"][-1]["status"],
            "detail": "Verified local gateway over TLS" if local["host_ready"] else local["checks"][-1]["detail"],
        })
        result["host_ready"] = result["host_ready"] and result["origin_ready"]
    return result


def route_checks(data: dict) -> list[dict]:
    expected = None
    listeners = None
    try:
        local = admin(Path(data["state_dir"]), "devices")
        expected = local["gateway_id"]
        listeners = local.get("listeners")
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError):
        pass
    results = []
    for route in data["routes"]:
        if not route["enabled"]:
            result = {"host_ready": False, "phone_verified": False, "checks": [
                {"check": "route", "status": "skip", "detail": "Disabled"}]}
        else:
            result = check_route(route, expected, listeners)
        provider = route.get("provider", "custom")
        if route["enabled"] and not result["host_ready"]:
            result["checks"].append({"check": "provider", "status": "hint", "detail": PROVIDER_HELP[provider]})
        results.append({"id": route["id"], "label": route["label"], "provider": provider,
                        "enabled": route["enabled"], "primary": route["id"] == data.get("primary_route_id"),
                        **result})
    return results


def check_routes(data: dict) -> None:
    for result in route_checks(data):
        timing = f" · {result['elapsed_ms']} ms" if "elapsed_ms" in result else ""
        print(f"{result['label']} [{result['provider']}]{timing}")
        for row in result["checks"]:
            print(f"  {row['status'].upper()} {row['check']}: {row['detail']}")
    print("Workstation checks only. Device pairing, WSS, and a physical-phone round trip need separate tests.")


def check_selected_connection(data: dict, settings: dict) -> str:
    zedlink = settings.get("zedlink")
    if not isinstance(zedlink, dict):
        raise ValueError("ZedLink settings are unavailable; run 'ZedLink: Repair setup'")
    identifier = str(zedlink.get("connection_id", "")).strip()
    route = next((route for route in data["routes"] if route["id"] == identifier), None)
    if route is None:
        raise ValueError("save this connection before checking it")
    if not route["enabled"]:
        raise ValueError("enable and save this connection before checking it")

    try:
        local = admin(Path(data["state_dir"]), "devices")
        expected_gateway_id = local["gateway_id"]
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as error:
        raise ValueError("the local ZedLink gateway is unavailable") from error

    result = check_route(route, expected_gateway_id, local.get("listeners"))
    if not result["host_ready"]:
        raise ValueError(" ".join(row["detail"] for row in result["checks"]
                                  if row["status"] != "pass" or row["check"] == "loopback_origin"))
    if route["provider"] == "ssh-local":
        return f"{route['label']} passed local TLS and identity checks. Test the SSH forward on the client."
    return (f"{route['label']} passed trusted TLS, HTTPS, and gateway identity checks. "
            "Device authorization and live updates still require a paired-client test.")


def stop_gateway(state: Path) -> bool:
    status, _, _ = local_gateway_status(state)
    if status == "unavailable":
        return False
    if status != "online":
        raise ValueError("Local gateway status unknown. Check the admin socket before stopping.")
    result = admin(state, "shutdown")
    if result.get("stopping") is not True:
        raise ValueError("gateway rejected the shutdown request")
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        time.sleep(0.1)
        if local_gateway_status(state)[0] == "unavailable":
            return True
    raise ValueError("gateway did not stop within five seconds")


def admin(state: Path, action: str, identifier: str | None = None, access: str | None = None,
          lifetime: str | None = None) -> dict:
    if not GATEWAY.is_file():
        raise ValueError("build the gateway first (ZedLink: Install / build)")
    command = [str(GATEWAY), "admin", str(state / "gateway"), action]
    if identifier:
        command.append(identifier)
    if access:
        command.append(access)
    if lifetime:
        command.append(lifetime)
    try:
        return json.loads(subprocess.check_output(command, text=True, stderr=subprocess.DEVNULL, timeout=8))
    except subprocess.TimeoutExpired as error:
        raise ValueError("Gateway management request timed out. Refresh status before retrying.") from error


def configure_device_policy(data: dict, identifier: str, projects: str, lifetime: str) -> dict:
    identifier = str(uuid.UUID(identifier))
    if projects not in ("all", "none"):
        selected = projects.removeprefix("only:").split(",")
        if not projects.startswith("only:") or not set(selected) <= {row["id"] for row in data["targets"]}:
            raise ValueError("Choose all, none or only:ID,ID using registered target IDs")
    if lifetime != "never" and (not lifetime.isdecimal() or not 1 <= int(lifetime) <= 31536000):
        raise ValueError("Choose never or an authorization lifetime from 1 to 31536000 seconds")
    result = admin(Path(data["state_dir"]), "device-policy", identifier, projects, lifetime)
    if result.get("updated") is not True:
        raise ValueError("Device policy was not saved. Check the paired device and running gateway version.")
    return result


def paired_devices(state: Path) -> dict:
    result = admin(state, "devices")
    if not isinstance(result.get("gateway_id"), str) or not isinstance(result.get("devices"), list):
        raise ValueError("gateway returned an invalid paired-device response")
    return result


def revoke_device(state: Path, identifier: str) -> None:
    uuid.UUID(identifier)
    result = admin(state, "revoke", identifier)
    if result.get("revoked") is not True:
        raise ValueError("device is no longer paired")


def memory_report(proc: Path = Path("/proc")) -> list[str]:
    """Read Linux counters only. Never collect command lines, environment or project names."""
    def counters(path: Path) -> dict[str, int]:
        return {key: int(value) // 1024 for key, value in re.findall(
            r"^(\w+):\s+(\d+) kB$", path.read_text(errors="replace"), re.MULTILINE)}

    try:
        system = counters(proc / "meminfo")
        available, total = system["MemAvailable"], system["MemTotal"]
        free_swap, swap = system["SwapFree"], system["SwapTotal"]
        processes = list(proc.glob("[0-9]*"))
    except (OSError, KeyError):
        return ["INFO  Linux memory counters unavailable"]
    lines = [f"INFO  RAM available {available}/{total} MiB, swap free {free_swap}/{swap} MiB"]
    if total and available * 10 <= total and (not swap or free_swap * 10 <= swap):
        lines.append("WARN  Low memory. Save work and pause heavy tasks before starting another build.")
    for task in sorted(processes):
        try:
            if not task.name.isdecimal() or task.stat().st_uid != os.getuid():
                continue
            name = (task / "comm").read_text(errors="replace").strip()
            if name not in {"zed", "zedlink-gateway"}:
                continue
            usage = counters(task / "status")
            if "VmRSS" not in usage:
                continue
            lines.append(f"INFO  {name} PID {task.name} resident {usage['VmRSS']} MiB, "
                         f"swap {usage.get('VmSwap', 0)} MiB, peak resident {usage.get('VmHWM', 0)} MiB")
        except OSError:
            continue  # Process exited or /proc visibility is restricted.
    return lines


def recent_zed_memory_events() -> list[str]:
    # Ask the journal to select only nohang's victim records, never its command-line dumps.
    pattern = rf"^ *PID: +[0-9]+, name: zed, state: .*EUID: {os.getuid()},"
    try:
        result = subprocess.run(
            ["journalctl", "--no-pager", "--quiet", "-t", "nohang", "--since", "24 hours ago",
             "-o", "short-iso", "-n", "3", "--grep", pattern],
            capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return []
    events = []
    for line in result.stdout.splitlines():
        record = re.match(r"^([0-9T:+-]+) .* nohang\[\d+\]: +PID: +(\d+), name: zed, state:", line)
        if record:
            events.append(f"WARN  {record[1]} nohang selected Zed PID {record[2]} under memory pressure")
    return events


def diagnose(data: dict) -> None:
    state = Path(data["state_dir"])
    failures = 0

    def report(ok: bool, label: str, detail: str) -> None:
        nonlocal failures
        print(f"{'PASS' if ok else 'FAIL'}  {label}: {detail}")
        if not ok:
            failures += 1

    if sys.platform.startswith("linux"):
        for line in memory_report() + recent_zed_memory_events():
            print(line)
    report(Path(data["project_root"]).is_dir(), "Project", data["project_root"])
    report(state.is_dir() and not state.is_symlink() and state.stat().st_mode & 0o077 == 0,
           "Private state", "directory exists with private permissions")
    report(ZED.is_file(), "Patched Zed", str(ZED))
    report(GATEWAY.is_file(), "Gateway binary", str(GATEWAY))

    settings_path = zed_settings_path(data)
    try:
        native = json.loads(settings_path.read_text(encoding="utf-8")).get("zedlink", {})
        settings_ok = (
            native.get("enabled") is True
            and native.get("state_directory") == data["state_dir"]
            and native.get("project_root") == data["project_root"]
            and native.get("manager_path") == str(Path(__file__).resolve())
        )
    except (FileNotFoundError, json.JSONDecodeError, AttributeError):
        settings_ok = False
    report(settings_ok, "Native settings", str(settings_path))

    for route in data["routes"]:
        if not route["enabled"]:
            continue
        certificate = Path(route["cert"])
        key = Path(route["key"])
        hostname = route.get("origin_tls_name") or urlsplit(route["url"]).hostname or ""
        route_ok, route_detail = certificate_health(certificate, key, hostname, require_trust=route["provider"] == "tailscale")
        report(route_ok, f"TLS route {route['label']}", route_detail)

    bridges = bridge_status(data["targets"])
    for target, online in zip(data["targets"], bridges):
        print(f"INFO  {target['label']} [{target['id']}]: {'connected' if online else 'offline'}")
    report(any(bridges), "Native bridge", f"{sum(bridges)} of {len(bridges)} registered targets connected")

    try:
        devices = admin(state, "devices")["devices"]
        gateway_detail = f"online with {len(devices)} paired device(s)"
        gateway_ok = True
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError):
        gateway_detail = "offline"
        gateway_ok = False
    report(gateway_ok, "Gateway", gateway_detail)

    print("INFO  Model provider: owned and tested by the selected Agent thread inside Zed")
    if failures:
        raise ValueError(f"diagnostics found {failures} problem(s); run 'ZedLink: Repair setup'")


def bridge_status(targets: list[dict]) -> list[bool]:
    def connected(target: dict) -> bool:
        try:
            output = subprocess.check_output(
                [sys.executable, str(ROOT / "tools/zedlink_probe_client.py"),
                 "--socket", target["probe"], "info"], timeout=3, stderr=subprocess.DEVNULL)
            info = json.loads(output)["result"]
            return bool(info.get("instance_id") and info.get("epoch"))
        except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, AttributeError):
            return False

    with ThreadPoolExecutor(max_workers=4) as pool:
        return list(pool.map(connected, targets))


def repair(data: dict) -> None:
    state = Path(data["state_dir"])
    for directory in (state, state / "probe", state / "gateway"):
        private_directory(directory)
    if not sync_zed_settings(data):
        raise ValueError("native settings use JSON comments; update the ZedLink Settings page manually")
    subprocess.run([sys.executable, str(ROOT / "tools/zed_task_installer.py"), "install"],
                   check=True)
    install_desktop_launcher()
    install_cli_launcher(data)
    try:
        admin(state, "devices")
        gateway_started = False
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError):
        subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "start-gateway"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            start_new_session=True)
        gateway_started = True
        for _ in range(50):
            time.sleep(0.1)
            try:
                admin(state, "devices")
                break
            except (OSError, subprocess.CalledProcessError, ValueError, KeyError):
                continue
        else:
            raise ValueError("gateway did not become ready within five seconds")
    print("Repaired native settings, tasks, launchers, and private directories.")
    print("Started the configured gateway." if gateway_started else "Gateway was already running.")
    print("Restart patched Zed once if it was open so the updated bridge settings take effect.")


def local_gateway_status(state: Path, *, details: dict | None = None) -> tuple[str, str | None, int]:
    """Read the gateway's existing devices response without requiring a matching CLI build."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
            stream.settimeout(2)
            try:
                stream.connect(str(state / "gateway/admin.sock"))
            except (FileNotFoundError, ConnectionRefusedError):
                return "unavailable", None, 0
            stream.sendall(b'{"method":"devices"}\n')
            with stream.makefile("rb") as reader:
                line = reader.readline(1024 * 1024)
            if not line.endswith(b"\n"):
                raise ValueError("Incomplete status")
            payload = json.loads(line)
            if not isinstance(payload, dict) or not isinstance(payload.get("devices"), list):
                raise ValueError("Invalid status")
            identifier = str(uuid.UUID(str(payload.get("gateway_id"))))
            if details is not None and isinstance(payload.get("listeners"), list):
                details["listeners"] = payload["listeners"]
            return "online", identifier, len(payload["devices"])
    except (OSError, ValueError):
        # A timeout, permission error or malformed reply is not evidence of a stopped process.
        return "unknown", None, 0


def primary_https_status(route: dict, expected: str | None) -> str:
    if not route["enabled"] or route.get("provider") == "ssh-local":
        return "unchecked"
    try:
        result = subprocess.run(
            ["curl", "-q", "--silent", "--fail", "--proto", "=https", "--max-time", "3",
             "--noproxy", "*", "--max-filesize", "16384", "--write-out", "\\n%{http_code}",
             f"{route['url']}/v1/gateway"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=4, text=True, errors="replace")
    except subprocess.TimeoutExpired:
        return "unreachable"
    except OSError:
        return "unchecked"
    if result.returncode in (51, 60, 77, 83, 90, 91):
        return "tls_error"
    if result.returncode:
        return "unreachable"
    try:
        body, _, status = result.stdout.rpartition("\n")
        if status != "200":
            return "invalid"
        response = json.loads(body)
        if (not isinstance(response, dict) or type(response.get("version")) is not int
                or response["version"] != 1):
            return "invalid"
        identity = str(uuid.UUID(str(response.get("gateway_id"))))
    except (ValueError, RecursionError):
        return "invalid"
    if expected is None:
        return "unverified"
    return "verified" if identity == expected else "mismatch"


def request_gateway_start(state: Path, action: str) -> None:
    # An old listener may still be responding while a detached restart is in flight.
    path = state / "gateway/admin.sock"
    try:
        previous = path.stat().st_ctime_ns if action == "restart-gateway" else None
    except FileNotFoundError:
        previous = None
    process = launch_gateway_detached(action)
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        time.sleep(0.15)
        if process.poll() not in (None, 0):
            raise ValueError("Gateway launch failed. Run Diagnostics and check the configured listener.")
        try:
            if previous is not None and path.stat().st_ctime_ns == previous:
                continue
        except FileNotFoundError:
            continue
        if local_gateway_status(state)[0] == "online":
            return
    raise ValueError("Gateway launch was requested but readiness is unconfirmed. Refresh before retrying.")


def open_projects(state: Path, policy: dict) -> list[str]:
    directory = state / "windows"
    if not policy["discover"]:
        return []
    try:
        if (state.is_symlink() or state.stat().st_mode & 0o077 or directory.is_symlink()
                or directory.stat().st_mode & 0o077):
            return []
        candidates = list(directory.glob("*.sock"))
    except OSError:
        return []
    roots = set()
    deadline = time.monotonic() + 1.5
    for path in candidates:
        if time.monotonic() >= deadline:
            break
        try:
            if not path.stem.isdecimal() or path.is_symlink() or not path.is_socket() or path.stat().st_mode & 0o077:
                continue
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
                stream.settimeout(0.35)
                try:
                    stream.connect(str(path))
                except ConnectionRefusedError:
                    # The editor exited without an opportunity to remove its discovery socket.
                    if not Path("/proc", path.stem).exists() and Path("/proc/self").exists():
                        path.unlink(missing_ok=True)
                    continue
                with stream.makefile("rb") as reader:
                    paths = json.loads(reader.readline(262144))
            if isinstance(paths, list):
                roots.update(root for root in paths if isinstance(root, str) and Path(root).is_absolute()
                             and root not in policy["excluded"])
        except (OSError, ValueError):
            continue
    return sorted(roots)


def gateway_status(data: dict) -> dict:
    state = Path(data["state_dir"])

    policy = read_automation(state)

    def inspect_target(target: dict) -> dict:
        primary = target["probe"] == str(state / "probe/zedlink.sock")
        online = False
        shared = running = attention = None
        try:
            response = subprocess.run(
                [sys.executable, str(ROOT / "tools/zedlink_probe_client.py"),
                 "--socket", target["probe"], "list"],
                check=True, timeout=2, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL)
            rows = json.loads(response.stdout)["result"]["threads"]
            shared = len(rows)
            running = sum(row.get("status") == "Generating" for row in rows)
            attention = sum(bool(row.get("approval_count") or row.get("input_count")
                                 or (row.get("had_error") and row.get("status") == "Idle")) for row in rows)
            online = True
        except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError):
            pass
        return {
            "id": target["id"],
            "primary": primary,
            "project_root": project_path(data, target),
            "excluded": project_path(data, target) in policy["excluded"],
            "share_new": project_path(data, target) in policy["share_new"],
            "label": target["label"],
            "probe": target["probe"],
            "online": online,
            "shared": shared,
            "running": running,
            "attention": attention,
        }

    details = {}
    admin_state, gateway_id, paired_devices = local_gateway_status(state, details=details)
    listeners = details.get("listeners")
    primary = primary_route(data)
    with ThreadPoolExecutor(max_workers=5) as pool:
        route_check = None if listener_problem(primary, listeners) else pool.submit(primary_https_status, primary, gateway_id)
        targets = list(pool.map(inspect_target, data["targets"]))
        https_state = route_check.result() if route_check else "unreachable"
    try:
        loaded = json.loads((state / "gateway/targets.json").read_text(encoding="utf-8"))
        projects_pending = loaded != {"version": 1, "targets": data["targets"]}
    except (OSError, ValueError):
        projects_pending = True

    routes = []
    for route in data["routes"]:
        routes.append({
            "id": route["id"],
            "label": route["label"],
            "provider": route.get("provider", "custom"),
            "url": route["url"],
            "bind": route["bind"],
            "enabled": route["enabled"],
            "primary": route["id"] == data["primary_route_id"],
            "bound": None if listeners is None else listener_problem(route, listeners) is None,
        })

    return {
        "configured": True,
        "projects_pending": projects_pending,
        "discover": policy["discover"],
        "open_projects": open_projects(state, policy),
        "reconnect": policy["reconnect"],
        "project_root": data["project_root"],
        "state_dir": data["state_dir"],
        "targets": targets,
        "routes": routes,
        "gateway": {
            "online": admin_state == "online",
            "admin_state": admin_state,
            "https_state": https_state,
            "built": GATEWAY.is_file(),
            "paired_devices": paired_devices,
        },
        "patched_zed": {
            "built": ZED.is_file(),
            "executable": str(ZED),
            "launcher_installed": desktop_launcher_path().is_file(),
            "command_installed": cli_launcher_path().is_file(),
        },
    }


APNS_FIELDS = ("KEY_FILE", "TEAM_ID", "KEY_ID", "TOPIC")


def apns_environment(state: Path, settings: dict | None = None) -> dict:
    environment = os.environ.copy()
    if settings is None:
        path = state / "apns.json"
        # Explicit service configuration wins as a unit. Never mix two signing identities.
        if "ZEDLINK_APNS_KEY_FILE" in environment or not path.exists():
            return environment
        if path.is_symlink() or not path.is_file() or path.stat().st_mode & 0o077:
            raise ValueError("APNs settings must be a private file (0600)")
        settings = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(settings, dict) or set(settings) != set(APNS_FIELDS) or not all(
            isinstance(value, str) and value for value in settings.values()):
        raise ValueError("Invalid APNs settings. Run configure-apns again.")
    key = Path(settings["KEY_FILE"])
    if not key.is_absolute() or key.is_symlink() or not key.is_file() or key.stat().st_mode & 0o077:
        raise ValueError("Use a private Apple signing key file (0600) outside the project.")
    if key.resolve().is_relative_to(ROOT.resolve()):
        raise ValueError("Keep the Apple signing key outside the source tree.")
    for name in APNS_FIELDS:
        environment["ZEDLINK_APNS_" + name] = settings[name]
    return environment


def check_apns(environment: dict) -> None:
    if not environment.get("ZEDLINK_APNS_KEY_FILE"):
        raise ValueError("Apple Push is not configured. Run configure-apns first.")
    if not GATEWAY.is_file():
        raise ValueError("Build the gateway before checking APNs.")
    result = subprocess.run([GATEWAY, "check-apns"], env=environment, capture_output=True)
    if result.returncode:
        raise ValueError("APNs signing check failed. Check the updated gateway, Apple .p8 key, team ID, key ID and app bundle ID.")


def configure_host(state: Path) -> None:
    """Change what a paired device can see and wake. No network traffic during setup."""
    metrics = sys.platform.startswith("linux") and input(
        "Show Linux memory use and one-minute load to paired devices? [y/N] ").strip().lower() == "y"
    name = input("Name of a computer on this LAN to wake (blank disables Wake-on-LAN): ").strip()
    target = None
    if name:
        if not name.isprintable() or len(name) > 48:
            raise ValueError("Use a name up to 48 printable characters.")
        value = input("Ethernet address of that computer (xx:xx:xx:xx:xx:xx): ").strip()
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", value):
            raise ValueError("Expected six hexadecimal octets.")
        mac = list(bytes.fromhex(value.replace(":", "")))
        if mac[0] & 1 or not any(mac):
            raise ValueError("Expected an individual Ethernet address.")
        target = dict(name=name, id=str(uuid.uuid4()), mac=mac)
    private_directory(state)
    private_directory(state / "gateway")
    detailed = input("Share CPU, RAM, swap and supported GPU counters with paired devices for benchmarks? [y/N] ").strip().lower() == "y"
    write_private_text(state / "gateway/host.json", json.dumps(dict(metrics=metrics, benchmark_metrics=detailed, wake=target)))
    print("Saved host settings. Only control devices can request a wake packet.")


def configure_apns(state: Path) -> None:
    private_directory(state)
    print("Use the Apple Push Notifications signing key for your iOS app. Enter a file path only.")
    settings = {
        "KEY_FILE": str(Path(input("Absolute path to the private .p8 file: ").strip()).expanduser()),
        "TEAM_ID": input("Apple team ID: ").strip(),
        "KEY_ID": input("Apple key ID: ").strip(),
        "TOPIC": input("Signed app bundle ID [dev.zedlink.app]: ").strip() or "dev.zedlink.app",
    }
    check_apns(apns_environment(state, settings))
    write_private_text(state / "apns.json", json.dumps(settings))
    print("Local signing passed. Saved the key path and IDs only. Restart the gateway and test on the phone.")
    if "ZEDLINK_APNS_KEY_FILE" in os.environ:
        print("The existing APNs service environment takes precedence over saved settings.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("configure-host", "install-login", "remove-login", "login-status", "quick-setup", "configure", "tailscale-setup",
                                           "tailscale-check", "tailscale-check-json", "tailscale-repair",
                                           "install-renewal", "renewal-status",
                                           "renew-certificates", "remove-renewal",
                                           "manage-routes", "manage-targets", "workspace-access", "add-project", "remove-project", *AUTOMATION_ACTIONS,
                                           "check-routes", "check-routes-json", "status", "status-json", "start-zed",
                                           "start-gateway", "restart-gateway", "stop-gateway", "configure-apns", "check-apns",
                                           "start-gateway-detached", "restart-gateway-detached",
                                           "install-launcher", "remove-launcher",
                                           "install-cli", "remove-cli",
                                           "pair", "pair-browser", "pair-terminal", "pair-primary", "pair-primary-terminal",
                                           "devices", "devices-json", "view-device", "control-device", "revoke",
                                           "device-policy", "access-history",
                                           "revoke-device", "diagnose", "memory", "repair",
                                           "save-connection", "select-connection",
                                           "detect-connection", "check-connection"))
    parser.add_argument("project_root", nargs="?")
    parser.add_argument("--targets", help="Device scope: all, none or only:ID,ID")
    parser.add_argument("--lifetime", help="Device authorization duration in seconds, or never")
    args = parser.parse_args()
    try:
        if args.action in {"install-login", "remove-login", "login-status"}:
            if args.action == "install-login":
                validate(read_config())
            manage_mac_agent("start-gateway", args.action.replace("-login", "").replace("login-", ""))
            return
        if args.action == "memory":
            for line in memory_report() + recent_zed_memory_events():
                print(line)
            return
        if args.action == "configure":
            configure()
            return
        if args.action == "tailscale-setup":
            setup_tailscale_certificate()
            return
        if args.action in ("tailscale-check", "tailscale-check-json", "tailscale-repair"):
            data = validate(read_config()) if config_path().exists() else None
            if args.action == "tailscale-repair": repair_tailscale_connection(data)
            else:
                result = tailscale_connection_checks(data)
                if args.action == "tailscale-check-json": print(json.dumps(result))
                else:
                    print_tailscale_checks(result)
                    if not result["host_ready"]: sys.exit(1)
            return
        if args.action == "quick-setup":
            if not args.project_root:
                raise ValueError("quick setup requires the current Zed worktree path")
            quick_setup(args.project_root)
            return
        if not config_path().exists():
            if args.action == "status-json":
                print(json.dumps({
                    "configured": False,
                    "gateway": {"online": False, "built": GATEWAY.is_file(), "paired_devices": 0},
                    "patched_zed": {"built": ZED.is_file(), "executable": str(ZED),
                                    "launcher_installed": desktop_launcher_path().is_file(),
                                    "command_installed": cli_launcher_path().is_file()},
                    "project_root": "", "state_dir": "", "targets": [], "routes": [],
                }))
                return
            if args.action == "status":
                print("Setup: not configured")
                print("Next step: open Zed's task picker and run 'ZedLink: Configure'.")
                print(f"Patched Zed: {'built' if ZED.is_file() else 'not built'}")
                print(f"Gateway binary: {'built' if GATEWAY.is_file() else 'not built'}")
                return
            raise ValueError("setup is not configured; run 'ZedLink: Configure' first")
        data = validate(read_config())
        state = Path(data["state_dir"])
        if args.action == "configure-host":
            configure_host(state)
        elif args.action == "configure-apns":
            configure_apns(state)
        elif args.action == "check-apns":
            check_apns(apns_environment(state))
            print("Local APNs signing passed. Check delivery on the signed iPhone app.")
        elif args.action == "manage-routes":
            manage_routes(data)
        elif args.action == "install-renewal":
            install_certificate_renewal(data)
        elif args.action == "renewal-status":
            certificate_renewal_status(data)
        elif args.action == "renew-certificates":
            renewed = renew_tailscale_certificates(data)
            print(f"Renewed {renewed} Tailscale certificate(s).")
        elif args.action == "remove-renewal":
            remove_certificate_renewal()
        elif args.action == "workspace-access":
            with project_update(state):
                data = validate(read_config())
                for target in data["targets"]:
                    print(f"{target['id']}  {target['label']}")
                identifier = args.project_root or prompt_value("Target ID")
                print("This applies to paired controllers on this project. Editing can change source files.")
                print("Git runs local hooks. Sync can publish commits or merge from origin.")
                value = prompt_value("Type edit, git, sync (comma separated), or off to revoke")
                controls = set() if value == "off" else {item.strip() for item in value.split(",")}
                set_workspace_access(data, identifier, controls)
                print("Permissions saved. Reconnect to refresh the available controls.")
        elif args.action == "manage-targets":
            manage_targets(data)
        elif args.action in ("add-project", "remove-project", *AUTOMATION_ACTIONS):
            with project_update(state):
                data = validate(read_config())
                if args.action == "add-project":
                    if not args.project_root:
                        raise ValueError("add-project requires the project directory")
                    add_project(data, args.project_root)
                elif args.action == "remove-project":
                    remove_project(data, args.project_root or "")
                else:
                    update_automation(data, args.action, args.project_root)
        elif args.action == "detect-connection":
            settings = prepare_connection_settings(data, read_zed_settings(data))
            write_zed_settings(data, settings)
            print("Detected provider defaults. Review the URL and TLS fields before saving.")
        elif args.action == "save-connection":
            updated = update_connection_from_settings(data, read_zed_settings(data))
            save_config(updated)
            sync_zed_settings(updated)
            restart_gateway_detached()
            route = primary_route(updated)
            print(f"Saved {route['label']} ({route['provider']}). Restart requested. Use Check Connection to verify readiness.")
        elif args.action == "check-connection":
            print(check_selected_connection(data, read_zed_settings(data)))
        elif args.action == "select-connection":
            updated = select_connection_from_settings(data, read_zed_settings(data))
            save_config(updated)
            sync_zed_settings(updated)
            restart_gateway_detached()
            route = primary_route(updated)
            print(f"Selected {route['label']} ({route['provider']}). Restart requested. Use Check Connection to verify readiness.")
        elif args.action == "diagnose":
            diagnose(data)
        elif args.action == "repair":
            repair(data)
        elif args.action == "check-routes":
            check_routes(data)
        elif args.action == "check-routes-json":
            print(json.dumps({"routes": route_checks(data)}))
        elif args.action == "status":
            print(f"Default project: {data['project_root']}")
            print("Zed targets:")
            status = gateway_status(data)
            if status["projects_pending"]:
                print("  Project changes pending. Start or restart the gateway.")
            for target, health in zip(data["targets"], status["targets"]):
                availability = (f"online, {health['shared']} shared, {health['running']} running, "
                                f"{health['attention']} need attention"
                                if health["online"] else "offline")
                print(f"  {target['label']} [{availability}] {health['project_root'] or target['probe']}")
                if "project_root" in target and not health["online"]:
                    print("    Open this project in patched Zed and select /remote-control in its Agent thread.")
            print("Gateway routes:")
            for route in status["routes"]:
                state_label = "enabled" if route["enabled"] else "disabled"
                if route["bound"] is not None:
                    state_label += ", bound" if route["bound"] else ", unbound"
                primary_label = ", primary" if route["id"] == data["primary_route_id"] else ""
                print(f"  {route['label']}: {route['url']} -> {route['bind']} ({state_label}{primary_label})")
            print(f"Patched Zed: {'built' if ZED.is_file() else 'not built'}")
            print(f"Patched Zed executable: {ZED}")
            print(f"Patched Zed launcher: {'installed' if desktop_launcher_path().is_file() else 'not installed'}")
            print(f"Patched Zed command: {'installed' if cli_launcher_path().is_file() else 'not installed'}")
            print(f"Gateway binary: {'built' if GATEWAY.is_file() else 'not built'}")
            if status["gateway"]["online"]:
                print(f"Gateway admin: online; paired devices: {status['gateway']['paired_devices']}")
            else:
                print(f"Gateway admin: {status['gateway']['admin_state']}")
            print(f"Primary HTTPS route: {status['gateway']['https_state']}")
        elif args.action == "status-json":
            print(json.dumps(gateway_status(data)))
        elif args.action == "install-launcher":
            launcher = install_desktop_launcher()
            print(f"Installed application launcher: {launcher}")
            print("Open 'ZedLink — Patched Zed' from the application menu for future remote-control sessions.")
        elif args.action == "remove-launcher":
            removed = remove_desktop_launcher()
            print("Removed the ZedLink application launcher." if removed else "ZedLink application launcher is not installed.")
        elif args.action == "install-cli":
            cli = install_cli_launcher(data)
            print(f"Installed patched Zed command: {cli}")
            print("Use 'zed', 'zed .', or 'zed path/to/file'.")
        elif args.action == "remove-cli":
            removed = remove_cli_launcher()
            print("Removed the ZedLink zed command." if removed else "ZedLink zed command is not installed.")
        elif args.action == "start-zed":
            if not ZED.is_file():
                raise ValueError("build patched Zed first (ZedLink: Install / build)")
            for directory in (state, state / "probe"):
                private_directory(directory)
            environment = os.environ.copy()
            environment["ZED_RELEASE_CHANNEL"] = "dev"
            if not has_native_zedlink_settings(data):
                environment.update(ZEDLINK_PROBE_DIR=str(state / "probe"),
                                   ZEDLINK_PROBE_PROJECT_ROOT=data["project_root"])
            command = [str(ZED)]
            if data["zed_user_data_dir"]:
                command += ["--user-data-dir", data["zed_user_data_dir"]]
            command.append(data["project_root"])
            print("Starting patched Zed as a separate Zed Dev instance.", flush=True)
            print(f"Executable: {ZED}", flush=True)
            print(f"Project: {data['project_root']}", flush=True)
            print("Use /remote-control only in the Zed Dev window; ordinary Zed does not contain it.",
                  flush=True)
            os.execve(str(ZED), command, environment)
        elif args.action in ("start-gateway", "restart-gateway"):
            if not GATEWAY.is_file():
                raise ValueError("build gateway first (ZedLink: Install / build)")
            for directory in (state, state / "gateway"):
                private_directory(directory)
            environment = apns_environment(state)
            if "ZEDLINK_APNS_KEY_FILE" in environment:
                check_apns(environment)
            if args.action == "restart-gateway" and stop_gateway(state):
                print("Stopped the existing ZedLink gateway.")
            status, _, paired = local_gateway_status(state)
            if status == "online":
                print(f"ZedLink gateway is already running with {paired} paired devices.")
                print("Restart the gateway to apply route changes.")
                return
            if status == "unknown":
                raise ValueError("Local gateway status unknown. Check the admin socket before starting.")
            listener_file = write_listener_file(data)
            target_file = write_target_file(data)
            os.execve(str(GATEWAY), [str(GATEWAY), "serve-targets", str(listener_file),
                                     str(target_file), str(state / "gateway")], environment)
        elif args.action in ("start-gateway-detached", "restart-gateway-detached"):
            foreground_action = args.action.removesuffix("-detached")
            request_gateway_start(state, foreground_action)
            print("The local ZedLink gateway is responding.")
        elif args.action == "stop-gateway":
            if stop_gateway(state):
                print("ZedLink gateway stopped.")
            else:
                print("Local gateway control socket is unavailable. Check the primary HTTPS route.")
        elif args.action in ("pair", "pair-browser", "pair-terminal"):
            route = choose_route(data) if args.action == "pair-terminal" else primary_route(data)
            mode = None if args.action == "pair" else args.action.removeprefix("pair-")
            subprocess.run(pairing_command(route, state, mode), check=True)
        elif args.action in ("pair-primary", "pair-primary-terminal"):
            mode = "terminal" if args.action == "pair-primary-terminal" else "browser"
            subprocess.run(pairing_command(primary_route(data), state, mode), check=True)
        elif args.action in ("view-device", "control-device"):
            identifier = str(uuid.UUID(args.project_root or ""))
            level = args.action.split("-")[0]
            if not admin(state, "access", identifier, level).get("updated"):
                raise ValueError("device is no longer paired")
            print(f"Device access updated to {level}. Refresh the paired app.")
        elif args.action == "device-policy":
            if not args.project_root or not args.targets or not args.lifetime:
                raise ValueError("Use device-policy DEVICE_ID --targets only:ID,ID --lifetime SECONDS")
            configure_device_policy(data, args.project_root, args.targets, args.lifetime)
            print("Device policy saved. Refresh the client to update its project list.")
        elif args.action == "access-history":
            history = admin(state, "access-history")
            if "changes" not in history:
                raise ValueError("The running gateway does not provide device access history")
            for change in history["changes"]:
                at = datetime.fromtimestamp(change["at"], timezone.utc)
                print(f"{at.isoformat()}  {change['device_id']}  {change['action']}")
        elif args.action == "devices":
            result = paired_devices(state)
            print(f"Gateway {result['gateway_id']}")
            for device in result["devices"]:
                level = "view" if device.get("read_only") else "control"
                targets = device.get("allowed_targets")
                scope = "all" if targets is None else ", ".join(sorted(targets)) or "none"
                deadline = device.get("expires_at")
                expiry = datetime.fromtimestamp(deadline, timezone.utc).isoformat() if deadline else "never"
                print(f"{device['id']}  {device['name']}  [{level}]  projects {scope}  expiry {expiry}")
            if not result["devices"]:
                print("No paired devices.")
        elif args.action == "devices-json":
            print(json.dumps(paired_devices(state), separators=(",", ":")))
        elif args.action == "revoke-device":
            if not args.project_root:
                raise ValueError("revoke-device requires a device ID")
            revoke_device(state, args.project_root)
            print("Device revoked.")
        elif args.action == "revoke":
            devices = admin(state, "devices")["devices"]
            if not devices:
                print("No paired devices.")
                return
            for index, device in enumerate(devices, 1):
                print(f"{index}. {device['name']} ({device['id']})")
            choice = input("Number to revoke (blank cancels): ").strip()
            if not choice:
                return
            if not choice.isdigit() or not 1 <= int(choice) <= len(devices):
                raise ValueError("invalid device number")
            device = devices[int(choice) - 1]
            if input(f"Type REVOKE to remove {device['name']}: ").strip() != "REVOKE":
                return
            result = admin(state, "revoke", device["id"])
            if result.get("revoked") is not True:
                raise ValueError(f"revoke failed: {result.get('error', 'unknown error')}")
            print("Device revoked.")
    except (FileNotFoundError, ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"ZedLink: {error}\n")


if __name__ == "__main__":
    main()
