"""Prepare, archive and verify all four iOS release products on a signing Mac.

Requires Xcode, XcodeGen and PyYAML already installed. Account-specific inputs
and artifacts belong outside the repository. This tool does not upload builds.
"""
import argparse
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

PRODUCTS = {
    "ZedLink": ("dev.zedlink.app", "."),
    "ZedLinkActivity": ("dev.zedlink.app.activity", "PlugIns/ZedLinkActivity.appex"),
    "ZedLinkShare": ("dev.zedlink.app.share", "PlugIns/ZedLinkShare.appex"),
    "ZedLinkWatch": ("dev.zedlink.app.watchkitapp", "Watch/ZedLinkWatch.app"),
}
GROUP_KEY = "com.apple.security.application-groups"
GROUP = "group.dev.zedlink.app"
SUMMARY_TARGETS = ("dev.zedlink.app", "dev.zedlink.app.activity")
SUMMARY_GROUP = "dev.zedlink.agent-summary"
SOURCE_PATHS = ["ios", "tools/test_ios_companions.py", ".github/workflows/ios-preview.yml"]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(args, **kwargs):
    return subprocess.check_output([str(a) for a in args], **kwargs)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def save(path, value):
    Path(path).write_text(json.dumps(value, indent=2) + "\n")


def decode_profile(path):
    # Verify the CMS content signature while decoding. Certificate-chain and
    # executable-signature verification are required separately by codesign.
    return plistlib.loads(run([
        "/usr/bin/openssl", "cms", "-verify", "-inform", "DER", "-noverify",
        "-in", path,
    ], stderr=subprocess.DEVNULL))


def check_entitlements(ent, identifier, team, *, profile=False):
    require(ent.get("application-identifier") == f"{team}.{identifier}",
            f"Wrong application identifier: {identifier}")
    require(ent.get("com.apple.developer.team-identifier") == team,
            f"Wrong entitlement team: {identifier}")
    require(ent.get("get-task-allow") is False, f"Not distribution entitlements: {identifier}")
    expected_groups = [GROUP] if identifier in ("dev.zedlink.app", "dev.zedlink.app.share") else []
    require(ent.get(GROUP_KEY, []) == expected_groups,
            f"App Group mismatch: {identifier}; expected {expected_groups}")
    grants = ent.get("keychain-access-groups", [])
    private = f"{team}.{identifier}"
    shared = f"{team}.{SUMMARY_GROUP}"
    if identifier in SUMMARY_TARGETS:
        if profile:
            require(isinstance(grants, list) and (f"{team}.*" in grants or {private, shared}.issubset(grants)),
                    f"Profile lacks summary Keychain access: {identifier}")
        else:
            # The first group is the default for private keys and credentials.
            require(grants == [private, shared], f"Unsafe Keychain groups: {identifier}")
    elif not profile:
        require(grants in ([], [private]), f"Unexpected Keychain access: {identifier}")
    if identifier == "dev.zedlink.app":
        require(ent.get("aps-environment") == "production", "Phone must use production APNs")
    else:
        require("aps-environment" not in ent, f"Unexpected APNs entitlement: {identifier}")


def check_profile(profile, identifier, config, now=None):
    now = now or dt.datetime.now(dt.timezone.utc)
    expiration = profile["ExpirationDate"]
    if expiration.tzinfo is None:
        expiration = expiration.replace(tzinfo=dt.timezone.utc)
    require(expiration > now, f"Expired profile: {identifier}")
    require(profile.get("TeamIdentifier") == [config["team_id"]], f"Wrong profile team: {identifier}")
    require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices"),
            f"Profile is not for App Store distribution: {identifier}")
    check_entitlements(profile["Entitlements"], identifier, config["team_id"], profile=True)
    certificate = config["signing_identity"].upper()
    require(len(certificate) == 40 and all(c in "0123456789ABCDEF" for c in certificate),
            "signing_identity must be the distribution certificate SHA-1 fingerprint")
    require(any(hashlib.sha1(c).hexdigest().upper() == certificate
                for c in profile["DeveloperCertificates"]), f"Wrong certificate: {identifier}")


def check_device_binary(target, load_commands, sdk_name):
    """Match every Mach-O slice to its device platform and Info.plist SDK."""
    platform = "watchos" if target == "ZedLinkWatch" else "iphoneos"
    expected = "WATCHOS" if platform == "watchos" else "IOS"
    sdk = re.fullmatch(platform + r"(\d+(?:\.\d+)*)", sdk_name)
    require(sdk is not None, f"Missing or incorrect device SDK: {target}")
    slices = load_commands.split("cmd LC_BUILD_VERSION")[1:]
    require(slices, f"Missing build version in executable: {target}")
    for section in slices:
        fields = dict(re.findall(r"^\s*(platform|sdk)\s+(\S+)", section, re.M))
        require(fields.get("platform") == expected, f"Wrong executable platform: {target}")
        require(fields.get("sdk") == sdk.group(1), f"Executable SDK mismatch: {target}")


def check_info(info, target, version, build):
    identifier, _ = PRODUCTS[target]
    require(info.get("CFBundleIdentifier") == identifier, f"Wrong bundle ID: {target}")
    require(info.get("CFBundleShortVersionString") == version, f"Wrong version: {target}")
    require(info.get("CFBundleVersion") == build, f"Wrong build: {target}")
    if target == "ZedLink":
        require(info.get("NSSupportsLiveActivities") is True, "Live Activities declaration missing")
    elif target == "ZedLinkWatch":
        require(info.get("WKApplication") is True, "Watch app declaration missing")
        require(info.get("WKCompanionAppBundleIdentifier") == "dev.zedlink.app", "Wrong Watch companion")
        require("WatchOS" in info.get("CFBundleSupportedPlatforms", []), "Watch is not a device build")
    else:
        point = "com.apple.widgetkit-extension" if target == "ZedLinkActivity" else "com.apple.share-services"
        require(info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == point,
                f"Wrong extension point: {target}")
    if target != "ZedLinkWatch":
        require("iPhoneOS" in info.get("CFBundleSupportedPlatforms", []), f"Not an iPhone device build: {target}")


def preflight(repo, config, receipt):
    import yaml

    spec = yaml.safe_load((repo / "ios/project.yml").read_text())
    source = run(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
    require(not run(["git", "status", "--porcelain"], cwd=repo, text=True).strip(), "Commit the reviewed changes first")
    require(receipt.get("conclusion") == "success" and receipt.get("passed_tests", 0) >= 125
            and receipt.get("failed_tests") == 0, "Missing successful build-28 test evidence")
    tested = receipt["source_commit"]
    require(len(tested) == 40 and all(c in "0123456789abcdef" for c in tested), "Invalid tested commit")
    require(not run(["git", "diff", tested, source, "--", *SOURCE_PATHS], cwd=repo),
            "iOS source/configuration differs from the verified test commit")
    expected = {v[0] for v in PRODUCTS.values()}
    require(set(config["profiles"]) == expected, "Exactly four provisioning profiles are required")
    profiles, errors = {}, []
    for target, (identifier, _) in PRODUCTS.items():
        require(spec["targets"][target]["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] == identifier,
                f"Project bundle ID changed: {target}")
        path = Path(config["profiles"][identifier]).expanduser().resolve()
        try:
            require(path.is_file(), f"Missing profile: {identifier}")
            profile = decode_profile(path)
            check_profile(profile, identifier, config)
            profiles[identifier] = {"path": str(path), "uuid": profile["UUID"],
                                    "name": profile["Name"], "sha256": digest(path)}
        except (ValueError, KeyError, subprocess.CalledProcessError) as error:
            errors.append(str(error))
    return spec, {"source_commit": source, "tested_commit": tested,
                  "test_evidence": receipt, "profiles": profiles, "errors": errors,
                  "version": str(spec["settings"]["base"]["MARKETING_VERSION"]),
                  "build": str(spec["settings"]["base"]["CURRENT_PROJECT_VERSION"])}


def prepare(repo, out, config, receipt):
    import yaml

    spec, report = preflight(repo, config, receipt)
    out.mkdir(parents=True, exist_ok=True)
    save(out / "preflight.json", report)
    require(not report["errors"], "; ".join(report["errors"]))
    snapshot = out / "source"
    require(not snapshot.exists(), "Use a new output directory; do not overwrite an earlier attempt")
    snapshot.mkdir()
    archive = out / "source.tar"
    with archive.open("wb") as stream:
        subprocess.run(["git", "archive", report["source_commit"], "ios", "tools/test_ios_companions.py"],
                       cwd=repo, stdout=stream, check=True)
    with tarfile.open(archive) as tar:
        tar.extractall(snapshot, filter="data")
    # Only the isolated snapshot gets account-specific Release signing settings.
    for target, (identifier, _) in PRODUCTS.items():
        settings = spec["targets"][target]["settings"].setdefault("configs", {}).setdefault("Release", {})
        settings.update(DEVELOPMENT_TEAM=config["team_id"], CODE_SIGN_STYLE="Manual",
                        CODE_SIGN_IDENTITY=config["signing_identity"],
                        PROVISIONING_PROFILE_SPECIFIER=report["profiles"][identifier]["uuid"])
    (snapshot / "ios/project.yml").write_text(yaml.safe_dump(spec, sort_keys=False))
    options = {"method": "app-store-connect", "destination": "export", "signingStyle": "manual",
               "teamID": config["team_id"], "signingCertificate": config["signing_identity"],
               "manageAppVersionAndBuildNumber": False, "uploadSymbols": True,
               "provisioningProfiles": {bid: p["uuid"] for bid, p in report["profiles"].items()}}
    (out / "ExportOptions.plist").write_bytes(plistlib.dumps(options))
    report["snapshot_signing_spec_sha256"] = digest(snapshot / "ios/project.yml")
    save(out / "preflight.json", report)
    return report


def logged(args, path, cwd=None):
    with path.open("x") as stream:
        subprocess.run([str(a) for a in args], cwd=cwd, stdout=stream, stderr=subprocess.STDOUT, check=True)


def verify_ipa(ipa, out, config, report):
    checks = []
    with tempfile.TemporaryDirectory(prefix="verify-", dir=out) as tmp:
        root = Path(tmp)
        with zipfile.ZipFile(ipa) as archive:
            for entry in archive.infolist():
                path = root / entry.filename
                require(path.resolve().is_relative_to(root.resolve()), "Unsafe ZIP entry")
                if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                    link = archive.read(entry).decode("utf-8")
                    require((path.parent / link).resolve().is_relative_to(root.resolve()), "Unsafe ZIP symlink")
        # ditto preserves executable modes and framework symlinks for codesign.
        run(["ditto", "-x", "-k", ipa, root])
        apps = list((root / "Payload").glob("*.app"))
        require(len(apps) == 1, "Expected exactly one payload app")
        app = apps[0]
        actual = {p.relative_to(app).as_posix() for pattern in ("*.app", "*.appex") for p in app.rglob(pattern)}
        require(actual == {p for _, p in PRODUCTS.values() if p != "."}, "Missing or unexpected embedded products")
        run([sys.executable, out / "source/tools/test_ios_companions.py", app])
        for target, (identifier, location) in PRODUCTS.items():
            bundle = app / location
            info = plistlib.loads((bundle / "Info.plist").read_bytes())
            check_info(info, target, report["version"], report["build"])
            executable = bundle / info["CFBundleExecutable"]
            require(executable.is_file(), f"Missing executable: {target}")
            check_device_binary(target, run(["xcrun", "vtool", "-show-build", executable], text=True),
                                info.get("DTSDKName", ""))
            run(["codesign", "--verify", "--deep", "--strict", bundle], stderr=subprocess.STDOUT)
            ent = plistlib.loads(run(["codesign", "-d", "--entitlements", ":-", bundle], stderr=subprocess.DEVNULL))
            check_entitlements(ent, identifier, config["team_id"])
            if identifier in SUMMARY_TARGETS:
                require(info.get("ZedLinkSummaryAccessGroup") == ent["keychain-access-groups"][1],
                        f"Widget runtime Keychain group mismatch: {target}")
            profile = decode_profile(bundle / "embedded.mobileprovision")
            check_profile(profile, identifier, config)
            require(profile["UUID"] == report["profiles"][identifier]["uuid"], f"Unexpected exported profile: {target}")
            certificate_prefix = root / (target + "-certificate-")
            # codesign treats a space-separated optional prefix as another input file.
            run(["codesign", "-d", f"--extract-certificates={certificate_prefix}", bundle], stderr=subprocess.DEVNULL)
            signer = hashlib.sha1(Path(str(certificate_prefix) + "0").read_bytes()).hexdigest().upper()
            require(signer == config["signing_identity"].upper(), f"Unexpected signing certificate: {target}")
            checks.append({"target": target, "bundle": identifier, "version": report["version"],
                           "build": report["build"], "strict_signature": True, "profile": profile["Name"],
                           "distribution_entitlements": True})
    result = {"artifact": ipa.name, "sha256": digest(ipa), "bytes": ipa.stat().st_size,
              "version": report["version"], "build": report["build"], "bundles": checks,
              "source_commit": report["source_commit"], "test_evidence": report["test_evidence"],
              "signed": True, "uploaded": False, "physical_device_verification": "not performed"}
    save(out / "ipa-verification.json", result)
    return result


def archive(repo, out, config, receipt):
    lock = Path(config["build_lock"]).expanduser()
    lock.mkdir()  # Refuse overlapping heavy jobs; never remove somebody else's lock.
    try:
        report = prepare(repo, out, config, receipt)
        snapshot = out / "source"
        logged(["xcodegen", "generate", "--spec", "project.yml"], out / "xcodegen.log", snapshot / "ios")
        keychain = Path(config["keychain"]).expanduser()
        require(keychain.is_file(), "Signing keychain does not exist; unlock it before archiving")
        logged(["xcodebuild", "archive", "-project", "ios/ZedLink.xcodeproj", "-scheme", "ZedLink",
                "-configuration", "Release", "-destination", "generic/platform=iOS", "-jobs", "4",
                "-archivePath", out / "ZedLink.xcarchive", "-derivedDataPath", out / "derived-data",
                "OTHER_CODE_SIGN_FLAGS=--keychain " + shlex.quote(str(keychain))], out / "archive.log", snapshot)
        logged(["xcodebuild", "-exportArchive", "-archivePath", out / "ZedLink.xcarchive",
                "-exportPath", out / "export", "-exportOptionsPlist", out / "ExportOptions.plist"], out / "export.log")
        files = list((out / "export").glob("*.ipa"))
        require(len(files) == 1, "Expected one exported IPA")
        ipa = out / f"ZedLink-{report['version']}-{report['build']}.ipa"
        shutil.copy2(files[0], ipa)
        return verify_ipa(ipa, out, config, report)
    finally:
        lock.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["preflight", "prepare", "archive", "verify"])
    parser.add_argument("--config", required=True, type=Path)
    parser.add_argument("--test-evidence", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    os.umask(0o077)
    repo, out = args.repo.resolve(), args.output.resolve()
    require(not out.is_relative_to(repo), "Keep signing inputs and artifacts outside the source repository")
    config = json.loads(args.config.read_text())
    receipt = json.loads(args.test_evidence.read_text())
    if args.action == "preflight":
        _, result = preflight(repo, config, receipt)
        out.mkdir(parents=True, exist_ok=True)
        save(out / "preflight.json", result)
        require(not result["errors"], "; ".join(result["errors"]))
    elif args.action == "prepare":
        result = prepare(repo, out, config, receipt)
    elif args.action == "archive":
        result = archive(repo, out, config, receipt)
    else:
        report = json.loads((out / "preflight.json").read_text())
        ipa = out / f"ZedLink-{report['version']}-{report['build']}.ipa"
        result = verify_ipa(ipa, out, config, report)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
