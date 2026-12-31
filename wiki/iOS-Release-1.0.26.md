# ZedLink iOS 1.0.26 (27) release status

**Build 27 is available on internal TestFlight.** Apple processed 1.0.26 (27)
and confirmed access for the internal group. On December 30, the external ZedLink Testers group
had builds 23 and 27 awaiting Apple beta review.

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
executables and locally expanded property lists. The initial asset catalog compiles
timed out. The subsequent signed Xcode archive below supersedes this diagnostic build.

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
products. The local archive, export and signature checks also passed. The IPA verifier checks the Mach-O platform
and SDK against the bundle metadata. The check passed for both executables in
the earlier build 23 IPA and all four build 27 diagnostic executables. XcodeGen
also produced the expected four Release profile mappings in an isolated dry run
with synthetic identifiers.

## Local simulator and signed distribution

After a Mac restart and installation of the watchOS 26.5 runtime, Xcode 26.6
completed the local iOS 26.5 simulator run at `c7e4539`.
91 unit and 20 UI tests passed with zero failures. The 11 paired-gateway tests
were skipped locally. The embedded Share, Live Activity and Watch products
passed the companion checks on both the simulator app and the device archive.

The phone and Share profiles both grant `group.dev.zedlink.app`. The phone
retains production push. Four profiles were validated before local archive
and export. The verifier passes the optional certificate prefix directly to
`codesign` with an equals sign. The archive used `7f4a6b7cb63bd965c27e5f49e8c8ebac40f85c76`
with unchanged iOS inputs from the simulator run.

All four exported products passed strict signature, distribution certificate,
profile, entitlement, device SDK, platform, identifier and version checks.
IPA SHA-256 is `e187a2ad684ba252e5ac735de10334a17e9883bfe808e0e712b69c4517880027`.

## TestFlight

Apple reported **1.0.26 (27) VALID / IN_BETA_TESTING** at 20:57 Eastern on
December 29, 2026. Upload warning 90725 flags the iOS 27 SDK requirement
for uploads starting in April 2027.
The internal group's build assignment and the testing notes were verified.
Internal availability does not confirm a physical installation.

The [ZedLink Testers enrollment link](https://testflight.apple.com/join/zsq5tjtX) is enabled.
On December 30, we submitted build 27 for external review and retained build 23.
Apple reports **WAITING_FOR_BETA_REVIEW** for both builds. The public group
has no enrollment cap and automatic notifications are enabled.
Public downloads remain unconfirmed. Physical Watch synchronization, Share
Sheet operation, push and Live Activity delivery, and a live gateway round trip
still need device checks. Android and Google Play delivery remain separate.
