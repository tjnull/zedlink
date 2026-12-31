# ZedLink iOS 1.0.27 (28)

On December 30, 2026, the local simulator suite and unsigned Release archive
passed. **Build 28 has not been uploaded.** The Activity widget needs a new
distribution profile granting the shared App Group.

## Source and validation

[TJ’s source](https://github.com/tjnull/zedlink/commit/c9b00c026db2367d5a366fa6e441405db4f373a4)
still declared 1.0.26 (27), already used on TestFlight. The
[release commit](https://github.com/tjnull/zedlink/commit/55f186a10ad51a3eaea40b10983f807132fc6814)
changes only the version and build under `ios/`. The distribution checks now
require the widget App Group and at least 125 passing tests.

| Check | Result |
| --- | --- |
| [Existing CI run](https://github.com/tjnull/zedlink/actions/runs/52695839686) on the upstream revision | 101 unit and 24 selected UI tests passed |
| Local build 28 on the iPhone 17 Pro Max simulator, iOS 26.5 | 101 unit and 24 UI tests passed, zero failures, 12 paired-gateway tests skipped |
| Packaging regression tests | Seven passed, including rejection of missing or unrelated groups |
| Simulator and device archive | Embedded Activity, Share and Watch executables and versions verified |
| Unsigned device Release archive | Device platforms, SDK 26.5, version 1.0.27, build 28 and asset catalogs checked |

The two simulator runs exercise overlapping tests. Live gateway integration,
physical installation, Watch synchronization, Share Sheet behavior, push and
widget updates still need device checks. See [workspace tools](Mobile-Apps.md)
for the matching gateway requirements.

## Signing

The new Agent status widget reads opt-in, short-lived counts from
`group.dev.zedlink.app`. Xcode enabled App Groups on `dev.zedlink.app.activity`,
but the generated profile contained an empty group list. In Apple Developer,
[assign the existing group](https://developer.apple.com/help/account/identifiers/enable-app-capabilities)
to the Activity identifier, then regenerate its distribution profile.
Keep the current phone, Share and Watch profiles. Verify all four signatures
and the three App Group grants before upload.

## TestFlight

[Build 27](iOS-Release-1.0.26.md) is available internally. The
[ZedLink Testers link](https://testflight.apple.com/join/zsq5tjtX) is enabled
without a tester limit. Apple reports builds 23 and 27 waiting for external
beta review. The public page still declines enrollment.
