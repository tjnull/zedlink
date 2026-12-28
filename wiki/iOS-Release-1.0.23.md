# ZedLink iOS 1.0.23 (24) build status

Checked on MacBook M2, December 28, 2026. This version is **not uploaded to TestFlight**.
The installed Xcode is 26.6 (17F113), with the iOS 26.5 SDK.

## Source and changes

Upstream `main`: `e7df33c3ae9169b5ef2788a63af074749589bf82`.
Release source: `9cf1f5f140acfc675cfb2cc52e704a21b6946a6f` on `release/ios-1.0.23`.

Includes the new session/terminal/activity UI, connections and multi-machine controls,
workspace actions, benchmark UI, message editing and optional device app lock.
The earlier native project-search dismissal fix is retained because main had not
included it. App and Activity extension versions/signing settings are aligned.

The native compiler rejected the nested machine-session query as too complex to
type-check. Typed intermediate arrays fix that error while preserving filtering,
query matching and priority ordering.

## Verified and blocked

- Full app iPhone SDK Swift type-check: **passed** after the query fix.
- Full app and Activity extension arm64 object compilation: **passed**.
- XcodeGen project generation, public working-tree scan and diff checks: **passed**.
- Full Xcode build: **blocked**; xcodebuild exits 134 before compiling targets in
  this execution session. CoreSimulator service access fails with connection refused.
  Launch Services and system DNS configuration are also unavailable to this executor.
- Unit/UI test execution, signed archive/export and upload: **not completed**.
  The object files are compiler evidence, not installable IPA files.

Compiler checks used `swiftc -typecheck`, followed by `swiftc -emit-object
-whole-module-optimization`, with `-parse-as-library -swift-version 5
-target arm64-apple-ios17.0`, the installed iPhoneOS SDK and an isolated module cache.
The app used `ZEDLINK_APNS_production`; the extension used `-application-extension`.
Retain logs and object hashes in the private release kit. Re-run the full native
suite, signed archive and distribution verification in a working Mac desktop
execution session before uploading build 24. Do not infer a test pass from compilation.

## Separate public TestFlight group

The owner requested a ZedLink-only public self-enrollment group. **ZedLink Testers**
is an external group attached only to ZedLink. The existing internal Net Works Team
group is unchanged. The already-verified **1.0.22 (23)** was attached and submitted
for external beta review; Apple reports **WAITING_FOR_BETA_REVIEW**.

Enrollment URL: https://testflight.apple.com/join/zsq5tjtX

The public link is enabled, but public download availability still depends on
Apple approving the beta. The link is not evidence that build 24 was delivered.
Public-link testers appear anonymous in App Store Connect; the link does not collect
a visible name/email list. [Apple's public-link guidance](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/).

Beta contact/description/privacy and workstation setup requirements were supplied
using the existing app review contact. No hosted login/demo account was invented;
this is a companion for a user-controlled patched Zed/gateway. Production build 23
has no development demo entry point. Background notifications and Live Activities
still require separate physical-device acceptance. App Store 1.0.16 remains a
separate rejected submission; no new public App Store submission was made.
