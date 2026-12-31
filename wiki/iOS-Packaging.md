# iOS distribution packaging

[Build 28](iOS-Release-1.0.27.md) shares optional agent counts with the Activity widget.
`tools/package_ios_release.py` is the local four-product packaging entry point.
It needs installed Xcode, iPhoneOS/watchOS SDKs, XcodeGen, Python 3.12+ and PyYAML.
It never downloads toolchains or dispatches hosted builds.

## Private inputs

Pass `--config`, `--test-evidence` and `--output` to the helper. Keep these paths
outside the checkout. The private JSON configuration has:

| Field | Value |
| --- | --- |
| `team_id` | The Apple developer team |
| `signing_identity` | SHA-1 fingerprint of the existing Apple Distribution certificate |
| `keychain` | Path to the already unlocked signing keychain |
| `build_lock` | Shared directory lock used by all local heavy builds |
| `profiles` | Exact bundle-ID to local `.mobileprovision` path mapping for all four products |

The four IDs are `dev.zedlink.app`, `dev.zedlink.app.activity`,
`dev.zedlink.app.share` and `dev.zedlink.app.watchkitapp`.
Only the phone and Share extension use `group.dev.zedlink.app` for the inbox.
Only the phone needs production APNs. The phone and Activity extension each
keep their own application identifier first in `keychain-access-groups`. Their
second group is `$(AppIdentifierPrefix)dev.zedlink.agent-summary`. Each profile
must authorize both groups. The exporter checks the signed group order and
the resolved `ZedLinkSummaryAccessGroup` in each Info.plist. This configuration
requires the app identifier prefix to match the signing team ID.

The local test receipt contains `source_commit`, `conclusion`, `passed_tests`,
`failed_tests`, the run/evidence URL and explicit test selection. For build 28,
the recorded threshold is 125 passing selected tests with zero failures.
The release operator must verify the receipt against the original logs. It is
a local evidence record, not a cryptographic attestation. Any iOS source, project,
companion-checker or workflow difference from that commit blocks preparation.

## Stages

- `preflight` writes all profile problems to `preflight.json` and fails when any
  prerequisite is missing. A valid CMS content signature does not by itself
  establish certificate-chain trust; strict code-signing verification is mandatory.
- `prepare` additionally creates an isolated Git source snapshot, per-target
  manual Release settings, and four-profile `ExportOptions.plist`. It does not
  modify the tracked project or sign a product. Use a fresh output directory.
- `archive` runs preparation, XcodeGen, the Release archive, App Store export,
  and final IPA verification under the shared build lock. Use a fresh output
  directory; a prior `prepare` attempt is retained rather than overwritten.
- `verify` repeats checks on the existing exported IPA and its saved preflight
  record. It compares the executable platform and SDK from `vtool -show-build`
  with the device target and `DTSDKName` for each product. It never marks the
  build uploaded or device-tested.

After a verified IPA exists, the private uploader must check its hash and all four
bundle records, ensure the exact version/build is unused in Apple, and retain its
upload receipt. Apple processing, exact internal-group membership and testing-note
readback are separate required delivery checks. External beta review and App Store
review remain separate. Never reuse a two-product upload guard for this version.

## Validation boundaries

`tools/test_package_ios_release.py` checks release-gate regressions using synthetic
profiles. It does not replace a native archive/export or a signed-device test.
`tools/test_ios_companions.py` inspects the embedded products; the packaging helper
adds distribution-profile, certificate, entitlement, platform and version checks.

Paired-gateway acceptance, Watch synchronization, Share Sheet operation and
background notifications still require physical-device evidence.
