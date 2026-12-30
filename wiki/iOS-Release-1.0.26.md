# ZedLink iOS 1.0.26 (27) release status

Updated December 29, 2026. **Build 27 has not been uploaded to TestFlight.**
TJ's completed simulator run passed 111 tests and checked all three embedded
products. All four device executables also linked on the Mac. Signed
packaging remains blocked by local execution services and App Group provisioning.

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

### Existing GitHub simulator run

[Run 52554225671](https://github.com/tjnull/zedlink/actions/runs/52554225671),
job `preview`, completed successfully on December 29 at the exact application
source `65b1e7c51bc9618f6002188f49517692f8a6e6a4`. The Mac agent read its job logs
and retained the artifact before its two-day expiry; it did not dispatch a run.

- 91 unit tests passed.
- 20 selected UI tests passed: four onboarding and sixteen Sessions preview tests.
- Zero failures in the selected tests.
- Actual simulator `.app` checks passed for the embedded Live Activity, Share
  extension and Watch app, all carrying build 27.

The workflow selected those UI classes explicitly. The eleven paired-gateway
`SessionWorkspaceUITests` were not selected; they must not be counted as passing
or skipped. This run does not establish physical-device behavior or distribution
signing. Its artifact SHA-256 is
`31d694d16654b8a8006d939fb3cd35ebc5b653d2f6c4ff8174a053a96f8574cd`.

### Local compilation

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

### Local device linking and host tests

On December 29 Eastern time, the Mac linked the four verified object files with
the installed Apple toolchain. The first direct link used the minimum OS as the
SDK version. Passing the installed SDK path to the Clang linker driver with
`-Xclang-linker -isysroot -Xclang-linker <sdk-path>` corrected this. Apple's
`vtool -show-build` confirmed iOS 17.0 minimum for the phone and extensions,
watchOS 10.0 minimum for the Watch, and SDK 26.5 for all four binaries.

The companion checker passed on a diagnostic app layout containing those
executables and locally expanded property lists. Both asset catalog compiles
timed out. This layout lacks a completed Xcode archive and distribution signatures.

Seven existing test methods ran successfully with macOS XCTest using portable
Swift sources and extracted declarations. They cover Share inbox retention,
Watch summary fields and expiry, model selection, and notification deduplication.
These overlap the CI suite. The Share test used a temporary directory and did
not exercise a provisioned App Group on a device.

## Four-product release automation

The new [packaging helper](../tools/package_ios_release.py) handles the phone,
Activity extension, Share extension and Watch app. It creates an isolated snapshot
with per-target Release signing settings and an export mapping for four profiles.
The tracked project remains usable with automatic signing for other developers.

Its preflight requires a clean commit, recorded passing test evidence, and no iOS
source/configuration difference from the tested commit. It checks profile expiry,
team, distribution certificate, production push and actual App Group grants.
An enabled capability with no assigned group fails preflight.

After archive/export, verification requires four device products, matching
versions/builds, correct extension points and Watch companion, expected embedded
profiles, strict code signatures, signing certificate and distribution entitlements.
An IPA verification receipt is written only after these gates pass. The helper
does not upload. Account-specific configuration, profiles and receipts stay outside
the repository; see [packaging setup](iOS-Packaging.md).

Seven local packaging regression tests pass, including rejection of missing groups,
wrong certificates, development/ad hoc profiles, stale Watch versions and simulator
products. These tests validate the release checks; native archive/export has not run
successfully in this executor. The IPA verifier checks the Mach-O platform
and SDK against the bundle metadata. The check passed for both executables in
the earlier build 23 IPA and all four build 27 diagnostic executables. XcodeGen
also produced the expected four Release profile mappings in an isolated dry run
with synthetic identifiers.

## Provisioning progress and remaining gates

Apple API readback confirmed the new Share and Watch bundle IDs were missing.
Both are now registered. The Watch App Store profile is created and installed;
its CMS content signature and expected certificate/entitlements were checked.
macOS trust/signing verification remains a separate uncompleted gate.

The Share App ID has the App Groups capability enabled. **The group is not yet
assigned**, and no incomplete Share profile was issued. The phone's existing
production-push profile has no App Group grant. Its current profile was preserved
until group assignment can be completed and replacement profiles obtained.

Register/assign `group.dev.zedlink.app` to the phone and Share App IDs using the
Developer portal or Xcode, then regenerate those two profiles. Enabling the
capability alone does not assign a group. Apple's [capability instructions](https://developer.apple.com/help/account/identifiers/enable-app-capabilities)
describe the assignment and affected profile regeneration.

### Local execution blocker

The full `xcodebuild build` aborts with SIGABRT (subprocess -6 / shell status 134)
before target compilation. CoreSimulator service lookup is refused. The logs also
report unavailable file-event/cache services. A fresh `xcodebuild -list` probe at
23:42 UTC also aborted with -6. The generic build, dedicated QA simulator run,
and automatic provisioning attempt all stopped in CoreDevice discovery at
`xpc_add_bundle`. Local iOS simulator testing, signing, installation, and
TestFlight upload remain incomplete. The successful simulator evidence above
comes from TJ's existing GitHub run.

Resume in a Mac desktop execution session with working native services. Run the
applicable unit/UI checks on isolated data and the existing companion verifier
against the actual device app. Complete App Group assignment and both affected
profiles, then use the four-product packaging path. Verify the signed IPA before
uploading and read back Apple processing and exact tester-group access afterward.

## Apple status, rechecked December 29 Eastern time

Latest uploaded build remains **1.0.22 (23)**, **VALID / IN_BETA_TESTING** internally.
Its external state is **WAITING_FOR_BETA_REVIEW**. The newer source versions do
not establish delivery of builds 24 through 27.

ZedLink-only public enrollment: https://testflight.apple.com/join/zsq5tjtX

Public downloads await Apple's beta approval. Physical Watch synchronization,
Share Sheet operation, push/Live Activity delivery and live gateway behavior remain
unverified for this candidate. Android/Google Play delivery requires separate evidence.
