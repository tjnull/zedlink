"""Prepare a manager-operated gateway or verify a native Apple Push round trip."""
import argparse
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time
import uuid

import zedlink_manager as manager
from apns_install import install_arguments, install_phone

DEFAULT_TOPIC = "dev.zedlink.app"


def build():
    if sys.platform.startswith("linux"):
        subprocess.run(["free", "-h"], check=True)
        subprocess.run(["df", "-h", "/tmp", str(manager.ROOT)], check=True)
    target = manager.GATEWAY.parents[1]
    target.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target) as scratch:
        subprocess.run(["cargo", "build", "--manifest-path", "gateway/Cargo.toml",
                        "--offline", "--locked", "-j", "1"], cwd=manager.ROOT, check=True,
                       env=dict(os.environ, TMPDIR=scratch, CARGO_TARGET_DIR=str(target),
                                RUSTUP_AUTO_INSTALL="0"))


def settings_for_key(key, team, key_id, topic):
    key = Path(key).expanduser().absolute()
    if key.suffix != ".p8" or key.is_symlink() or key.resolve().is_relative_to(manager.ROOT):
        raise ValueError("Choose your own .p8 file outside the checkout, without a symlink.")
    match = re.fullmatch(r"AuthKey_([A-Z0-9]{10})\.p8", key.name)
    if match:
        if key_id and key_id != match[1]:
            raise ValueError("Key ID differs from the Apple filename.")
        key_id = match[1]
    key_id = key_id or input("Apple Key ID: ").strip()
    team = team or input("Apple Team ID: ").strip()
    if not all(re.fullmatch(r"[A-Z0-9]{10}", value) for value in (team, key_id)):
        raise ValueError("Use the ten-character Apple Team ID and Key ID.")
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", topic):
        raise ValueError("Use the signed app bundle ID.")
    # Tighten permissions only on the specified, owner-controlled key.
    with os.fdopen(os.open(key, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        info = os.fstat(f.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
                or info.st_size > 16384 or f.readline(64).split() != [b"-----BEGIN", b"PRIVATE", b"KEY-----"]):
            raise ValueError("Expected a private Apple .p8 file owned by this user.")
        os.fchmod(f.fileno(), 0o600)
    return dict(KEY_FILE=str(key), KEY_ID=key_id, TEAM_ID=team, TOPIC=topic)


def setup(state, args):
    if "ZEDLINK_APNS_KEY_FILE" in os.environ:
        raise ValueError("APNs service environment takes precedence. Configure that service and use test.")
    manager.private_directory(state)
    manager.private_directory(state / "probe")
    path = state / "apns.json"
    if not args.key and (args.team or args.key_id or args.topic):
        raise ValueError("Supply --key with the new signing identity.")
    settings = None
    if args.key or not path.exists():
        key = args.key or input("Path to the Apple .p8 outside this checkout (will set 0600): ").strip()
        settings = settings_for_key(key, args.team, args.key_id, args.topic or DEFAULT_TOPIC)
    environment = manager.apns_environment(state, settings)
    if not args.skip_build:
        build()
    manager.check_apns(environment)
    print("PASS local signing. Restarting the managed gateway.", flush=True)
    if settings:
        manager.write_private_text(path, json.dumps(settings))
    manager.request_gateway_start(state, "restart-gateway")
    if status(state)["topic"] != environment["ZEDLINK_APNS_TOPIC"]:
        raise ValueError("Running gateway topic differs from the saved signing identity.")
    print("PASS gateway loaded Apple Push. Pair the signed app and enable alerts.")


def status(state):
    reply = manager.admin(state, "apns-status")
    if not reply.get("topic") or not isinstance(reply.get("devices"), list):
        raise ValueError("The running gateway needs Apple Push setup or an updated binary.")
    return reply


def test(state, args):
    print("Enable alerts in Settings → Notifications on the paired iPhone. Waiting for registration.", flush=True)
    deadline = time.monotonic() + args.timeout
    while True:
        reply = status(state)
        phones = [d for d in reply["devices"] if d["environment"] == args.environment
                  and (not args.device or d["id"] == args.device)]
        if phones:
            break
        if time.monotonic() >= deadline:
            raise ValueError(f"No matching {args.environment} registration. Check the signed topic, "
                             "environment, pairing and iPhone notification permission.")
        time.sleep(2)
    print(f"Gateway topic {reply['topic']} ({args.environment})")
    if not args.device:
        for index, row in enumerate(phones, 1):
            print(f"{index}. {ascii(row['name'])}  {row['id']}")
        choice = input("Number of the iPhone to test: ").strip()
        if choice not in {str(i) for i in range(1, len(phones) + 1)}:
            raise ValueError("Select one registered iPhone.")
        phone = phones[int(choice) - 1]
    else:
        phone = phones[0]
    result = manager.admin(state, "apns-test", phone["id"], args.environment)
    if not result.get("test_id"):
        raise ValueError("Test not scheduled. Check for a pending test or changed registration.")
    print("Lock the iPhone now. Tap the alert after 10 seconds and unlock ZedLink.", flush=True)
    wait_for_tap(state, phone["id"], result["test_id"], args.timeout)


def wait_for_tap(state, device, test_id, timeout):
    deadline = time.monotonic() + timeout
    accepted = False
    while time.monotonic() < deadline:
        row = next((d for d in status(state)["devices"] if d["id"] == device), None)
        if not row or row.get("test_id") != test_id:
            raise ValueError("Test replaced, gateway restarted or registration lost. No automatic resend.")
        if row["result"] == "expired":
            raise ValueError("APNs rejected this registration. Retry native push registration.")
        if row["result"] == "failed":
            raise ValueError("No APNs acceptance. Check key scope, signing environment, gateway clock and outbound HTTPS.")
        if row["result"] == "accepted":
            if not accepted:
                print("PASS Apple accepted this test. Waiting for the paired app to confirm the tap.", flush=True)
                accepted = True
            if row["opened"] is True:
                print("PASS the paired app returned this test’s receipt. Verify Lock Screen presentation visually.")
                return
        time.sleep(1)
    if accepted:
        raise ValueError("Tap unconfirmed. Check Focus, Apple Watch, the app version and the active gateway route.")
    raise ValueError("Provider outcome unknown. No automatic resend.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("doctor", help="Check local signing and the running gateway without sending")
    install = commands.add_parser("install", help="Mac only. Sign a Debug build, install and launch it")
    install_arguments(install)
    config = commands.add_parser("setup", help="Build offline, check signing and restart the managed gateway")
    config.add_argument("--key", help="Path to an Apple .p8 file outside the checkout. Sets mode 0600")
    config.add_argument("--key-id", help="Inferred from AuthKey_KEYID.p8 when available")
    config.add_argument("--team")
    config.add_argument("--topic", help="Signed app bundle ID (default dev.zedlink.app)")
    config.add_argument("--skip-build", action="store_true", help="Use an already updated gateway binary")
    config.add_argument("--pair", action="store_true", help="Show a new primary route pairing QR in this terminal")
    config.add_argument("--setup-only", action="store_true", help="Stop before sending a test")
    run = commands.add_parser("test", help="Schedule one test on a selected registered iPhone")
    for command in (config, run):
        command.add_argument("--device", type=lambda s: str(uuid.UUID(s)), help="Gateway pairing UUID to skip the picker")
        command.add_argument("--environment", choices=["sandbox", "production"], default="sandbox")
        command.add_argument("--timeout", type=int, default=180, help="Seconds per wait, 30 to 300")
    args = parser.parse_args()
    if args.command == "install":
        install_phone(args.team, args.udid, args.topic)
        return
    if not 30 <= getattr(args, "timeout", 180) <= 300:
        parser.error("Use --timeout between 30 and 300.")
    if not manager.config_path().exists():
        raise ValueError("Configure ZedLink first using ZedLink: Configure.")
    data = manager.validate(manager.read_config())
    state = Path(data["state_dir"])
    if args.command == "doctor":
        environment = manager.apns_environment(state)
        if not environment.get("ZEDLINK_APNS_KEY_FILE"):
            raise ValueError("Apple Push is not configured. Run python3 tools/apns.py setup with your .p8 path.")
        manager.check_apns(environment)
        print("PASS local signing")
        reply = status(state)
        if reply["topic"] != environment.get("ZEDLINK_APNS_TOPIC", DEFAULT_TOPIC):
            raise ValueError("Running gateway uses a different topic.")
        print(f"PASS gateway topic {reply['topic']}. Active Apple registrations {len(reply['devices'])}.")
        return
    if args.command == "setup":
        if args.pair and not sys.stdout.isatty():
            raise ValueError("Use --pair in a private interactive terminal to keep pairing codes out of logs.")
        setup(state, args)
        if args.pair:
            subprocess.run(manager.pairing_command(manager.primary_route(data), state, "terminal") + ["--no-open"], check=True)
        if args.setup_only:
            return
    test(state, args)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, EOFError) as error:
        sys.exit(f"ZedLink — {error or 'Input required.'}")
    except (OSError, subprocess.SubprocessError) as error:
        sys.exit(f"ZedLink — {type(error).__name__}. Check local tools, file permissions and gateway status.")
