"""Release gate regressions using synthetic profiles; no Apple account needed."""
import copy
import datetime as dt
import hashlib
import unittest

from package_ios_release import (GROUP, GROUP_KEY, PRODUCTS, check_device_binary,
                                 check_entitlements, check_info, check_profile)


class ReleaseGateTests(unittest.TestCase):
    def setUp(self):
        self.team = "DEMO123456"
        self.cert = b"synthetic certificate fixture"
        self.config = {"team_id": self.team, "signing_identity": hashlib.sha1(self.cert).hexdigest()}
        self.now = dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc)

    def profile(self, identifier):
        ent = {"application-identifier": f"{self.team}.{identifier}",
               "com.apple.developer.team-identifier": self.team, "get-task-allow": False}
        ent["keychain-access-groups"] = [f"{self.team}.*", "com.apple.token"]
        if identifier in ("dev.zedlink.app", "dev.zedlink.app.share"):
            ent[GROUP_KEY] = [GROUP]
        if identifier == "dev.zedlink.app":
            ent["aps-environment"] = "production"
        return {"Entitlements": ent, "ExpirationDate": dt.datetime(2027, 1, 1),
                "TeamIdentifier": [self.team], "DeveloperCertificates": [self.cert]}

    def check(self, profile, identifier):
        check_profile(profile, identifier, self.config, self.now)

    def test_device_metadata_cannot_hide_a_simulator_slice_or_wrong_sdk(self):
        device = "cmd LC_BUILD_VERSION\n platform IOS\n minos 17.0\n sdk 26.5\n"
        watch = device.replace("IOS", "WATCHOS")
        check_device_binary("ZedLink", device, "iphoneos26.5")
        check_device_binary("ZedLinkWatch", watch, "watchos26.5")
        for output in ("", watch, device.replace("26.5", "17.0"),
                       device.replace("IOS", "IOSSIMULATOR") + device):
            with self.subTest(output=output), self.assertRaises(ValueError):
                check_device_binary("ZedLink", output, "iphoneos26.5")

    def test_four_distribution_profiles(self):
        for identifier, _ in PRODUCTS.values():
            with self.subTest(identifier=identifier):
                self.check(self.profile(identifier), identifier)

    def test_capability_without_assigned_group_is_rejected(self):
        for bid in ("dev.zedlink.app", "dev.zedlink.app.share"):
            for group in (None, [], ["group.example.unrelated"]):
                with self.subTest(bid=bid, group=group):
                    p = self.profile(bid)
                    if group is None:
                        del p["Entitlements"][GROUP_KEY]
                    else:
                        p["Entitlements"][GROUP_KEY] = group
                    with self.assertRaisesRegex(ValueError, "App Group mismatch"):
                        self.check(p, bid)

    def test_widget_profile_requires_shared_keychain_grant(self):
        for bid in ("dev.zedlink.app", "dev.zedlink.app.activity"):
            p = self.profile(bid)
            p["Entitlements"]["keychain-access-groups"] = [f"{self.team}.{bid}"]
            with self.assertRaisesRegex(ValueError, "Keychain"):
                self.check(p, bid)
            p["Entitlements"]["keychain-access-groups"].append(f"{self.team}.dev.zedlink.agent-summary")
            self.check(p, bid)

    def test_signed_default_keychain_group_stays_private(self):
        shared = f"{self.team}.dev.zedlink.agent-summary"
        for bid in ("dev.zedlink.app", "dev.zedlink.app.activity"):
            ent = self.profile(bid)["Entitlements"]
            private = f"{self.team}.{bid}"
            ent["keychain-access-groups"] = [private, shared]
            check_entitlements(ent, bid, self.team)
            for wrong in ([shared], [shared, private], [private], [f"{self.team}.*"],
                          [private, shared, f"{self.team}.dev.zedlink.app"]):
                ent["keychain-access-groups"] = wrong
                with self.assertRaisesRegex(ValueError, "Keychain"):
                    check_entitlements(ent, bid, self.team)

    def test_wrong_distribution_profile_is_rejected(self):
        bid = "dev.zedlink.app.watchkitapp"
        mutations = [
            ("ExpirationDate", dt.datetime(2025, 1, 1)),
            ("TeamIdentifier", ["OTHER12345"]),
            ("DeveloperCertificates", [b"different signer"]),
            ("ProvisionedDevices", ["synthetic-device"]),
            ("ProvisionsAllDevices", True),
        ]
        for key, value in mutations:
            with self.subTest(key=key):
                p = self.profile(bid)
                p[key] = value
                with self.assertRaises(ValueError):
                    self.check(p, bid)

    def test_wrong_entitlement_is_rejected(self):
        cases = [("dev.zedlink.app", "aps-environment", "development"),
                 ("dev.zedlink.app.share", "aps-environment", "production"),
                 ("dev.zedlink.app.watchkitapp", "application-identifier", f"{self.team}.dev.zedlink.app"),
                 ("dev.zedlink.app.activity", "aps-environment", "production"),
                 ("dev.zedlink.app.watchkitapp", GROUP_KEY, [GROUP]),
                 ("dev.zedlink.app.activity", GROUP_KEY, [GROUP]),
                 ("dev.zedlink.app.activity", "get-task-allow", True)]
        for bid, key, value in cases:
            with self.subTest(bid=bid, key=key):
                p = self.profile(bid)
                p["Entitlements"][key] = value
                with self.assertRaises(ValueError):
                    self.check(p, bid)

    def test_watch_version_platform_and_companion_are_checked(self):
        info = {"CFBundleIdentifier": "dev.zedlink.app.watchkitapp", "CFBundleShortVersionString": "1.0.26",
                "CFBundleVersion": "27", "WKApplication": True,
                "WKCompanionAppBundleIdentifier": "dev.zedlink.app", "CFBundleSupportedPlatforms": ["WatchOS"]}
        check_info(info, "ZedLinkWatch", "1.0.26", "27")
        for key, value in [("CFBundleVersion", "23"), ("WKCompanionAppBundleIdentifier", "other.app"),
                           ("CFBundleSupportedPlatforms", ["WatchSimulator"]), ("WKApplication", False)]:
            with self.subTest(key=key):
                changed = copy.deepcopy(info)
                changed[key] = value
                with self.assertRaises(ValueError):
                    check_info(changed, "ZedLinkWatch", "1.0.26", "27")

    def test_share_extension_cannot_be_activity_or_simulator(self):
        info = {"CFBundleIdentifier": "dev.zedlink.app.share", "CFBundleShortVersionString": "1.0.26",
                "CFBundleVersion": "27", "CFBundleSupportedPlatforms": ["iPhoneOS"],
                "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"}}
        check_info(info, "ZedLinkShare", "1.0.26", "27")
        for change in [{"CFBundleSupportedPlatforms": ["iPhoneSimulator"]},
                       {"NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}}]:
            with self.assertRaises(ValueError):
                check_info({**info, **change}, "ZedLinkShare", "1.0.26", "27")


if __name__ == "__main__":
    unittest.main()
