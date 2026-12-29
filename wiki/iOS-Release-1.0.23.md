# ZedLink iOS 1.0.23 (24) build status

Checked on MacBook M2, December 29, 2026 at 01:04 UTC (December 28 evening Eastern).
This version is **not uploaded to TestFlight**.
The installed Xcode is 26.6 (17F113), with the iOS 26.5 SDK.

## Source and changes

Latest mobile preview: `review/mobile-gateway-20261228` at
`09c8c1ac2ea588f79cb7c8d661d88b55621ea2aa`. Main remains
`e7df33c3ae9169b5ef2788a63af074749589bf82`.
Compiled release source: `195a850eb44f7060718abcae4dd8b1acc56723ff`
on `release/ios-1.0.23`. The preview was merged into the existing candidate;
build number 24 is unchanged because it has never been uploaded.

Includes the new session/terminal/activity UI, connections and multi-machine controls,
workspace actions, benchmark UI, message editing and optional device app lock.
The latest preview additionally brings registered-workspace opening, on-demand
tool output, undo for rejected edits, more private-route guidance and delivery
tracking shared across routes to the same gateway. Use the matching preview
gateway and patched Zed 1.33.0 for integration testing.
The earlier native project-search dismissal fix is retained because main had not
included it. App and Activity extension versions/signing settings are aligned.

The native compiler rejected the nested machine-session query as too complex to
type-check. Typed intermediate arrays fix that error while preserving filtering,
query matching and priority ordering.

## Verified and blocked

- Full app iPhone SDK Swift type-check: **passed** after the query fix.
- Full app and Activity extension arm64 object compilation: **passed**.
- XcodeGen project generation, public working-tree scan and diff checks: **passed**.
- Full Xcode build: **blocked**, reproduced with this exact source; xcodebuild
  aborts with SIGABRT (subprocess return -6, shell status 134) before compiling targets in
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

Fresh object evidence:

| Artifact | Bytes | SHA-256 |
| --- | ---: | --- |
| App arm64 object | 26,747,872 | `2b1aff904df92c9053c802d0861d219cd9bfef772fe4d2c0744cd62e21c6e001` |
| Activity extension arm64 object | 182,736 | `473bebe13415eafdb4e3684eb059264db60e6c54c045e4cabc9cfe271f892f86` |

The existing Swift 5 Sendable warning in `ApprovalNotifications.swift` remains.
No current unit/UI test pass, linked application, signed IPA or device installation
is claimed. The earlier 78 passing tests belong to 1.0.22 (23), not this candidate.

## Separate public TestFlight group

The owner requested a ZedLink-only public self-enrollment group. **ZedLink Testers**
is an external group attached only to ZedLink. The existing internal Net Works Team
group is unchanged. The already-verified **1.0.22 (23)** was attached and submitted
for external beta review; a fresh Apple readback at 01:01 UTC on December 29 still
reports **WAITING_FOR_BETA_REVIEW**. Internal 1.0.22 (23) remains
**VALID / IN_BETA_TESTING**; Apple has no build 24.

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
