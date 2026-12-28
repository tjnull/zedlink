# Screenshot provenance

These images document the interface, not release certification. No screenshots use the owner's running Zed instance, urizen project, model credentials, or conversations.

## Gateway Home on Zed 1.33.0

[OLED black](gateway-oled.png), [Light](gateway-light.png) [phone OLED](gateway-phone.png) and [phone Light](gateway-phone-light.png) were captured with the [browser film recorder](../recordings/README.md) on December 27, 2026. Chromium connected to an isolated HTTPS gateway and patched Zed in a disposable Orbit Notes project. The recorder opened **Shared** to show four disposable conversations. It expanded the viewports to capture the full page at 1280 × 855 and 390 × 1349. The browser used a scripted local provider for the demo turns.

## Earlier browser captures

`desktop-conversation.png`, `mobile-conversation.png`, `mobile-terminal.png`, `file-browser.png`, and `no-sessions.png` were captured from browser build **2026.10.12.13** on October 12, 2026.

The capture script creates a disposable `zedlink-demo` project, temporary gateway state, a loopback TLS certificate, and a new Selenium Firefox profile. It renders the production HTML/CSS/JavaScript against synthetic protocol responses. Conversation text and terminal output are demo data, not results from an actual model or shell execution. Mobile images use a narrow desktop Firefox viewport; they are not physical iPhone captures or native SwiftUI/Compose screenshots.

Regenerate locally after building the gateway:

```sh
cargo build --manifest-path gateway/Cargo.toml --offline
python3 tools/capture_readme_screenshots.py
```

Dependencies match the [browser test setup](../../wiki/Development.md): Firefox, geckodriver, Selenium, Python websockets, and OpenSSL.

## Native Settings capture

`zed-settings.png` shows the actual Settings UI of the patched Zed build in a **new user-data profile** with a disposable `zedlink-demo` project. A separate Xvfb display prevents capturing the user's current desktop. Bridge startup and gateway auto-start are disabled; no existing devices or connections are loaded.

```sh
env -u WAYLAND_DISPLAY ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 \
  xvfb-run -a -s '-screen 0 1280x960x24' \
  python3 tools/capture_readme_screenshots.py --native-settings
```

Requires the locally built patched Zed binary, Xvfb, xdotool, and ImageMagick `import`. All temporary profiles and projects are removed when capture completes. Screenshots are inspected before use.

`code-review.png` is an older synthetic UI capture retained for documentation compatibility; the current README uses `file-browser.png` instead.

The [interactive interface walkthrough](../recordings/README.md) uses this same isolated browser fixture; it contains no host desktop or OS branding.

## Native iOS Sessions captures

`ios-sessions-dark.png` and `ios-sessions-light.png` are actual SwiftUI captures from an isolated hosted iPhone simulator at revision **589b158** ([successful build and tests](https://github.com/tjnull/zedlink/actions/runs/38340097403)). They show Debug-only sample **Orbit Notes** sessions, not a live gateway or model. No owner project, host desktop or Linux branding appears.

The captures include the explicit DEMO PREVIEW label. Sample conversation navigation was disabled in that build, which dims those rows; real connected session rows remain enabled. Revision **0bcc0f3** preserves normal colors while preventing sample navigation through hit testing. GitHub refused its capture run before starting because of account billing/spending limits ([blocked run](https://github.com/tjnull/zedlink/actions/runs/38340876963)); these images therefore do not claim to show that final preview-only correction.

Regenerate using the manual **iOS build and Sessions preview** workflow once runner access is available. The workflow compiles the app, runs unit and Sessions UI tests, launches `--zedlink-demo`, and captures both appearances using `simctl`. Simulator presentation is not evidence of a physical phone/native-agent round trip.

## Browser overview and reasoning controls

The web-overview, web-mobile-overview and web-mobile-reasoning PNGs show build `2026.12.14.1` using the Chromium presentation fixture in `python3 tools/test_web_agents.py`. The data is synthetic. Quick and Deep are example names. The images use desktop Chromium at 1440 and 390 CSS pixels. The separate paired tests use isolated Zed projects.

## iPhone Connections layout mockups

[Dark](ios-connections-dark.png) and [light](ios-connections-light.png) show synthetic data in a browser layout study of the Connections screen. They illustrate the proposed design. Native rendering still needs simulator and iPhone verification.
