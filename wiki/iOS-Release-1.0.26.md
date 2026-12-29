# ZedLink iOS 1.0.26 (27) compilation status

Checked December 29, 2026, 22:21 UTC on MacBook M2. **This candidate has not
been uploaded to TestFlight.** Native object compilation passed for all four
targets; a signed, installable build remains blocked by the execution environment.

## Source

Compiled `review/mobile-gateway-20261228` at
`65b1e7c51bc9618f6002188f49517692f8a6e6a4`, retaining its declared version
**1.0.26 (27)**. Release evidence is on `release/ios-1.0.26`.
No application-source changes were needed for these compiler checks.

This preview includes connection-draft editing/preservation, terminal and composer
updates, multiple Live Activities, a Watch summary companion, a Share extension,
hardware benchmark summaries, and remote-workspace controls. The earlier
project-search dismissal and Machines.swift compiler fixes are already in this source.
Use a matching preview gateway and patched Zed for integration acceptance.

## Verified checks

Installed toolchain: Xcode 26.6, iPhoneOS SDK 26.5, watchOS SDK 26.5.

| Check | Result |
| --- | --- |
| XcodeGen project generation | Passed |
| Full app Release and Debug SDK type-check | Passed |
| iPhone app native compilation | Passed, arm64 object |
| Live Activity extension native compilation | Passed, arm64 object |
| Share extension native compilation | Passed, arm64 object |
| Watch app native compilation | Passed, arm64_32 object |
| Companion source configuration check | Passed: target embedding declarations, bundle IDs, Share activation rules, App Group declarations and Watch icon |
| Public working-tree scan and diff check | Passed |

The compiler checks use `swiftc -typecheck` and `swiftc -emit-object
-whole-module-optimization -parse-as-library -swift-version 5` with the installed
platform SDKs. Targets are `arm64-apple-ios17.0` and `arm64_32-apple-watchos10.0`.
Release app compilation defines `ZEDLINK_APNS_production`; extensions use
`-application-extension`. Debug type-check defines `DEBUG` and the development
APNs condition. Existing `ApprovalNotifications.swift` Sendable warnings remain.

| Object | SHA-256 |
| --- | --- |
| App | `05f6b9184eb03a7c2a5a37b5294d39d046d98a48e4fd8c4844287538f61e2c07` |
| Live Activity | `d4adfd5424a959c4f7fd8ead4404a604fa88186da163e21152571dc949e1d897` |
| Share extension | `f65551980f71e5a9c355d78e01c021451678ec51c827cfb142de307984fd5832` |
| Watch app | `096b15a39da3b1fb52f3926dfb3611d8a4f91ff8444049980a9166a99bec829a` |

## Remaining build and release gates

The full `xcodebuild build` aborts with SIGABRT (subprocess -6 / shell status 134)
before target compilation. CoreSimulator service lookup is refused. The logs also
report unavailable file-event/cache services. No simulator tests, linked application,
asset packaging, signed archive/export, device installation, or TestFlight upload
completed in this run. Source configuration checks do not verify embedded products
in an actual `.app`. No hosted build was dispatched.

Resume in a Mac desktop execution session with working native services. Run the
full unit/UI suite on isolated data and the existing companion verifier against
the actual built app. Distribution provisioning must cover the new Watch and Share
bundle IDs and `group.dev.zedlink.app` for both the phone and Share extension.
Do not reuse the earlier two-bundle archive/export scripts unchanged. Verify all
four signed products and their matching version/build before uploading.

## Apple status, checked 22:18 UTC

Latest uploaded build remains **1.0.22 (23)**, **VALID / IN_BETA_TESTING** internally.
Its external state is **WAITING_FOR_BETA_REVIEW**. The newer source versions do
not establish delivery of builds 24 through 27.

ZedLink-only public enrollment: https://testflight.apple.com/join/zsq5tjtX

Public downloads await Apple's beta approval. Physical Watch synchronization,
Share Sheet operation, push/Live Activity delivery and live gateway behavior remain
unverified for this candidate. Android/Google Play delivery requires separate evidence.
