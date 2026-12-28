# ZedLink iOS 1.0.22 (23) validation

Release prepared on MacBook M2, 2026-12-27 (America/New_York), with Xcode 26.6 (17F113).

## Source and scope

Upstream: `ios-preview-20261227` at `15422a797faed9f01503784e291426ae62c2bd5f`.
Release branch: `release/ios-1.0.22`; compiled source: `c783c664f85ffeb56b111f440e25501b1f52b23d`.
`main` was still `dc7e8f19e25b7c891c51bba24883d38745134774` when checked.

The release adds matching app/extension version numbers and manual Release signing.
The focused native fix dismisses project search before returning to New Session,
restoring its toolbar and preserving the draft title. The Activity UI test accepts
the current system search dismissal label, Close, as well as Cancel.

The preview contains redesigned Sessions navigation/search/filter/archive controls,
photo review/edit/remove improvements, cross-project Activity/notification controls,
project discovery/recovery changes, and a WidgetKit Live Activity extension.
Use a matching preview gateway and patched Zed; the phone alone does not update them.
No shared gateway, Android or desktop implementation was changed in this release.

## Reproducible local validation

Use a fresh isolated iPhone 17 Pro Max simulator with iOS 26.5 (23F77).
Demo fixtures contain synthetic projects and no live agent connection.
From the repository root:

```sh
xcodegen generate --spec ios/project.yml
xcodebuild test -project ios/ZedLink.xcodeproj -scheme ZedLink \
  -configuration Debug -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -derivedDataPath "$BUILD_DIR/test-dd" -resultBundlePath "$BUILD_DIR/final-tests.xcresult" \
  -parallel-testing-enabled NO -jobs 4 CODE_SIGNING_ALLOWED=NO
python3.12 tools/check_public_release.py
git diff --check
```

Final result: **78 passed (64 unit + 14 UI), 11 skipped, 0 failed**.
`check_public_release.py` working-tree checks and `git diff --check` passed.
The skipped checks and remaining integration limitations are listed below.

The original UI run exposed a real project-search toolbar failure and an outdated
Activity search button lookup. The search regression was reproduced with explicit
waits before the app fix. Final checks retain draft/workspace assertions, require
Create and Cancel, keep demo creation disabled, and confirm search/keyboard dismissal.
The native fix uses SwiftUI's search environment as described in
[Apple's search activation documentation](https://developer.apple.com/documentation/swiftui/managing-search-interface-activation).

## Signed artifact and Apple delivery

Both `dev.zedlink.app` and `dev.zedlink.app.activity` are distribution-signed as
1.0.22 (23), with matching dedicated provisioning profiles. Strict signature checks
passed for both; app production APNs entitlement, Live Activity support and the
WidgetKit extension type were verified from the exported IPA.

Artifact: `ZedLink-1.0.22-23.ipa` (4987854 bytes).
SHA-256: `f91ae8a8c32a914d0c6355311e5927dbb5f02da9abcd1acd4eb3f8338727fc01`.

Apple reports the build as **VALID / IN_BETA_TESTING**. Exact build membership
in the existing internal **Net Works Team** group and testing-note readback were
verified at 2026-12-28T01:38:28.127876+00:00; the group has 6 testers.
No tester installation is claimed. See [sanitized release evidence](releases/ios-1.0.22.json).

## Unperformed integration checks

The 11 SessionWorkspace UI checks require an isolated paired gateway and exposed
native Zed thread and are skipped. No new physical iPhone same-thread round trip,
background APNs/Live Activity delivery, Apple Watch behavior, camera or dictation
acceptance was performed. App and extension signing are not proof of those behaviors.
The iOS source is the reference for Android parity; no Android/Google Play delivery
is claimed by this Mac build. App Store 1.0.16 was REJECTED when checked separately;
this preview does not establish public App Store availability.

Retain exact test logs/result bundles, archive/export logs and sanitized delivery
receipts in the private local release kit. No signing keys, credentials, owner data
or raw device logs belong in this repository.

Apple accepted the upload with warning 90725: this build uses the iOS 26.5 SDK.
The upload response says releases uploaded starting April 2027 require iOS 27 SDK
(Xcode 27 or later). This did not block the current upload.
