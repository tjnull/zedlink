# ZedLink iOS 1.0.27 (28)

**Build 28 is available on internal TestFlight.** Net Works Lab LLC signed
and uploaded the build on December 30, 2026. Apple reported `VALID` and
`IN_BETA_TESTING`. Internal group membership and testing notes were verified.

## Source and validation

[TJ’s mobile revision](https://github.com/tjnull/zedlink/commit/c9b00c026db2367d5a366fa6e441405db4f373a4)
declared 1.0.26 (27), already in use on TestFlight. The
[signed release source](https://github.com/tjnull/zedlink/commit/84c17fe76f4df4d6367f50479fb605fe25c020e2)
includes the 1.0.27 (28) version change and the widget storage fix.
The simulator suite and distribution archive used the same release commit.

| Check | Result |
| --- | --- |
| [Existing CI run](https://github.com/tjnull/zedlink/actions/runs/52695839686) on TJ’s revision | 101 unit and 24 selected UI tests passed |
| Local iPhone 17 Pro Max simulator, iOS 26.5 | 102 unit and 24 UI tests passed, zero failures, 12 paired-gateway tests skipped |
| Packaging regressions | Nine passed, including checks for missing groups and a shared default Keychain group |
| Local Release archive and App Store Connect export | iPhone, Watch, Share and Activity all signed and verified as 1.0.27 (28) |
| Exported IPA | All four executables, platforms, profiles, distribution certificate and signed entitlements verified |

The CI and local runs overlap. Physical installation, Watch synchronization,
Share Sheet behavior, push delivery, widget refresh and a live gateway round
trip still need device checks.

## Widget and Live Activities

The Activity distribution profile listed no App Groups. The widget now reads
only the two optional agent counts and their timestamp through a dedicated
device-only Keychain group. The phone and widget each retain their own private
default group. The Share inbox App Group belongs to the app and Share extension.
See [packaging checks](iOS-Packaging.md) for the exact signing requirements.

In Settings, turn on **Share agent counts with Siri and widgets** and add
**ZedLink → Agent status** on the Home Screen. Samples expire after 90 seconds.
Widget refresh timing depends on iOS. Check the Lock Screen separately for
Live Activities while a task is running.

## External testing

[ZedLink Testers](https://testflight.apple.com/join/zsq5tjtX) is the separate
external group. On December 30, Apple accepted build 28 for external review.
Builds 23, 27 and 28 are waiting for beta review. The link is enabled with
no device filters or tester cap. Automatic notifications are on. The public
page still declined enrollment after submission. Check the page again
after Apple approves an external build before sharing the link publicly.
