"""Check XcodeGen inputs with PyYAML. This does not build or sign any app."""
import json
import plistlib
import struct
from pathlib import Path

import yaml


def main():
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
    entitlements = plist("ZedLinkShare", "CODE_SIGN_ENTITLEMENTS")
    assert entitlements[group] == [f"group.{base}"] and "aps-environment" not in entitlements
    extension = plist("ZedLinkShare")["NSExtension"]
    assert extension["NSExtensionPointIdentifier"] == "com.apple.share-services"
    rules = extension["NSExtensionAttributes"]["NSExtensionActivationRule"]
    assert rules["NSExtensionActivationSupportsText"]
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
    main()
