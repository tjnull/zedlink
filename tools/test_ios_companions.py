"""Check XcodeGen inputs with PyYAML or verify a compiled simulator .app."""
import json
import plistlib
import struct
import sys
from pathlib import Path


def verify_bundle(app):
    def product(bundle):
        with (bundle / "Info.plist").open("rb") as file:
            info = plistlib.load(file)
        if not (bundle / info["CFBundleExecutable"]).is_file():
            raise ValueError(f"Missing executable in {bundle.name}")
        return info

    phone = product(app)
    if phone.get("NSSupportsLiveActivities") is not True:
        raise ValueError("The phone app does not declare Live Activities")
    identifier = phone["CFBundleIdentifier"]
    for location, suffix, point in (
        ("PlugIns/ZedLinkActivity.appex", ".activity", "com.apple.widgetkit-extension"),
        ("PlugIns/ZedLinkShare.appex", ".share", "com.apple.share-services"),
        ("Watch/ZedLinkWatch.app", ".watchkitapp", None),
    ):
        info = product(app / location)
        if info["CFBundleIdentifier"] != identifier + suffix:
            raise ValueError(f"Bundle ID mismatch in {location}")
        for key in ("CFBundleVersion", "CFBundleShortVersionString"):
            if info[key] != phone[key]:
                raise ValueError(f"{key} mismatch in {location}")
        if point:
            if info["NSExtension"]["NSExtensionPointIdentifier"] != point:
                raise ValueError(f"Wrong extension point in {location}")
        elif info.get("WKCompanionAppBundleIdentifier") != identifier:
            raise ValueError("Watch companion bundle ID mismatch")
        print(f"PASS embedded {location} build {info['CFBundleVersion']}")


def verify_sources():
    import yaml

    root = Path(__file__).resolve().parents[1] / "ios"
    config = yaml.safe_load((root / "project.yml").read_text())
    targets = config["targets"]
    phone = targets["ZedLink"]
    embedded = {d["target"] for d in phone["dependencies"] if d.get("embed")}
    assert {"ZedLinkWatch", "ZedLinkShare", "ZedLinkActivity"} <= embedded

    def settings(name):
        return targets[name]["settings"]["base"]

    def plist(name, key="INFOPLIST_FILE"):
        return plistlib.loads((root / settings(name)[key]).read_bytes())

    base = settings("ZedLink")["PRODUCT_BUNDLE_IDENTIFIER"]
    ids = set()
    for name in embedded:
        bundle = settings(name)["PRODUCT_BUNDLE_IDENTIFIER"]
        assert bundle.startswith(base + ".") and bundle not in ids
        ids.add(bundle)
        for source in targets[name]["sources"]:
            assert (root / source).exists(), source
        if name != "ZedLinkWatch":
            assert targets[name]["type"] == "app-extension"
            assert settings(name)["APPLICATION_EXTENSION_API_ONLY"]
            assert plist(name)["CFBundleVersion"] == "$(CURRENT_PROJECT_VERSION)"
    assert plist("ZedLink")["NSSupportsLiveActivities"]
    assert plist("ZedLinkActivity")["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
    group = "com.apple.security.application-groups"
    assert plist("ZedLink", "CODE_SIGN_ENTITLEMENTS")[group] == [f"group.{base}"]
    assert group not in plist("ZedLinkActivity", "CODE_SIGN_ENTITLEMENTS")
    for target in ("ZedLink", "ZedLinkActivity"):
        assert plist(target, "CODE_SIGN_ENTITLEMENTS")["keychain-access-groups"] == [
            "$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)",
            "$(AppIdentifierPrefix)dev.zedlink.agent-summary",
        ]
        assert plist(target)["ZedLinkSummaryAccessGroup"] == "$(DEVELOPMENT_TEAM).dev.zedlink.agent-summary"
    assert "ZedLink/AgentSummary.swift" in targets["ZedLinkActivity"]["sources"]
    entitlements = plist("ZedLinkShare", "CODE_SIGN_ENTITLEMENTS")
    assert entitlements[group] == [f"group.{base}"] and "aps-environment" not in entitlements
    extension = plist("ZedLinkShare")["NSExtension"]
    assert extension["NSExtensionPointIdentifier"] == "com.apple.share-services"
    rules = extension["NSExtensionAttributes"]["NSExtensionActivationRule"]
    assert rules["NSExtensionActivationSupportsText"]
    assert rules["NSExtensionActivationSupportsFileWithMaxCount"] == 1
    assert rules["NSExtensionActivationSupportsImageWithMaxCount"] == 1
    assert rules["NSExtensionActivationSupportsWebURLWithMaxCount"] == 1
    assert "ZedLink/ShareInbox.swift" in targets["ZedLinkShare"]["sources"]
    print("PASS Share extension rules, shared App Group and Live Activity configuration")

    assert targets["ZedLinkWatch"]["platform"] == "watchOS"
    assert targets["ZedLinkWatch"]["type"] == "application"
    assert "ZedLink/WatchReport.swift" in targets["ZedLinkWatch"]["sources"]
    assert settings("ZedLinkWatch")["INFOPLIST_KEY_WKCompanionAppBundleIdentifier"] == base
    assert settings("ZedLinkWatch")["INFOPLIST_KEY_WKApplication"]
    icons = root / "ZedLinkWatch/Assets.xcassets/AppIcon.appiconset"
    icon, = json.loads((icons / "Contents.json").read_bytes())["images"]
    assert icon["platform"] == "watchos"
    png = (icons / icon["filename"]).read_bytes()
    assert struct.unpack(">II", png[16:24]) == (1024, 1024) and png[25] == 2
    print("PASS Watch companion, icon and embedded target declarations")


if __name__ == "__main__":
    if len(sys.argv) == 1:
        verify_sources()
    elif len(sys.argv) == 2:
        verify_bundle(Path(sys.argv[1]))
    else:
        sys.exit("Usage: python3 tools/test_ios_companions.py [path/to/ZedLink.app]")
