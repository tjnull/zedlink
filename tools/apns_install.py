"""Build an isolated XcodeGen Debug project and verify it before device installation."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from test_ios_companions import verify_bundle

def install_arguments(parser):
    parser.add_argument("--team", required=True)
    parser.add_argument("--udid", required=True, help="Connected iPhone identifier from Xcode")
    parser.add_argument("--topic", default="dev.zedlink.app")


IOS = Path(__file__).resolve().parents[1] / "ios"


def stage_project(stage, topic):
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", topic):
        raise ValueError("Use the signed app bundle ID.")
    for name in ("ZedLink", "ZedLinkActivity", "ZedLinkShare", "ZedLinkWatch", "ZedLinkTests", "ZedLinkUITests"):
        shutil.copytree(IOS / name, stage / name, ignore=shutil.ignore_patterns("*.p8", "*.p12", "*.mobileprovision"))
    for name in ("project.yml", "ZedLink-Info.plist"):
        shutil.copyfile(IOS / name, stage / name)
    # Keep the companion, extension IDs and shared container under the same identity.
    for name in ("project.yml", "ZedLink/ZedLink.entitlements", "ZedLinkShare/ZedLinkShare.entitlements",
                 "ZedLink/ShareInbox.swift"):
        path = stage / name
        source = path.read_text()
        if "dev.zedlink.app" not in source:
            raise ValueError(f"Check the bundle reference in {name} before installing.")
        path.write_text(source.replace("dev.zedlink.app", topic))
    # A development bundle ID must not share widget state with the release app.
    if topic != "dev.zedlink.app":
        for name in ("ZedLink/ZedLink.entitlements", "ZedLinkActivity/ZedLinkActivity.entitlements",
                     "ZedLink-Info.plist", "ZedLinkActivity/Info.plist", "ZedLink/AgentSummary.swift"):
            path = stage / name
            source = path.read_text()
            if "dev.zedlink.agent-summary" not in source:
                raise ValueError(f"Missing widget group reference in {name}.")
            path.write_text(source.replace("dev.zedlink.agent-summary", topic + ".agent-summary"))


def verify_signing(app, team, topic):
    verify_bundle(app)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    for bundle, suffix in [(app, ""), (app / "PlugIns/ZedLinkShare.appex", ".share"),
                           (app / "PlugIns/ZedLinkActivity.appex", ".activity"),
                           (app / "Watch/ZedLinkWatch.app", ".watchkitapp")]:
        identity = topic + suffix
        entitlements = plistlib.loads(subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", "--xml", bundle], stderr=subprocess.DEVNULL))
        if (entitlements.get("com.apple.developer.team-identifier") != team or
                entitlements.get("application-identifier", "").partition(".")[2] != identity):
            raise ValueError(f"Unexpected signing team or identity for {bundle.name}.")
        if not suffix and entitlements.get("aps-environment") != "development":
            raise ValueError("Enable development Push Notifications for the app in Apple Developer.")
        groups = ["group." + topic] if suffix in ("", ".share") else []
        if entitlements.get("com.apple.security.application-groups", []) != groups:
            raise ValueError("Provision the same App Group on the app and Share extension.")
        if suffix in ("", ".activity"):
            summary = "dev.zedlink.agent-summary" if topic == "dev.zedlink.app" else topic + ".agent-summary"
            if entitlements.get("keychain-access-groups") != [team + "." + identity, team + "." + summary]:
                raise ValueError("Check private and shared widget Keychain groups.")
    print("PASS signed development APNs entitlement, app group and embedded identities")


def install_phone(team, udid, topic):
    if sys.platform != "darwin":
        raise ValueError("NOT RUN. Device installation requires macOS, Xcode and XcodeGen.")
    if not re.fullmatch(r"[A-Z0-9]{10}", team) or not re.fullmatch(r"[0-9A-Fa-f-]{20,48}", udid):
        raise ValueError("Use your Apple Team ID and the physical iPhone UDID shown in Xcode.")
    for tool in ("xcodegen", "xcodebuild", "xcrun", "codesign"):
        if not shutil.which(tool):
            raise ValueError(f"Missing {tool}. Check your installed Xcode toolchain.")
    subprocess.run(["xcrun", "--find", "devicectl"], check=True)
    cache = Path.home() / "Library/Caches"
    with tempfile.TemporaryDirectory(prefix="zedlink-phone-", dir=cache) as directory:
        stage = Path(directory)
        stage_project(stage, topic)
        subprocess.run(["xcodegen", "generate"], cwd=stage, check=True)
        derived = stage / "DerivedData"
        subprocess.run(["xcodebuild", "-project", "ZedLink.xcodeproj", "-scheme", "ZedLink",
                        "-configuration", "Debug", "-destination", f"platform=iOS,id={udid}",
                        "-derivedDataPath", derived, "-jobs", "1", "-allowProvisioningUpdates",
                        "-allowProvisioningDeviceRegistration", f"DEVELOPMENT_TEAM={team}", "build"],
                       cwd=stage, check=True)
        app = derived / "Build/Products/Debug-iphoneos/ZedLink.app"
        verify_signing(app, team, topic)
        device = ["xcrun", "devicectl", "device"]
        subprocess.run([*device, "install", "app", "--device", udid, app], check=True)
        subprocess.run([*device, "process", "launch", "--device", udid, topic], check=True)
    print("Open your gateway profile and enable alerts in Settings → Notifications.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    install_arguments(parser)
    args = parser.parse_args()
    try:
        install_phone(args.team, args.udid, args.topic)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"ZedLink — {error}")
