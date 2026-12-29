<p align="center">
  <img src="assets/zedlink-banner.svg" width="100%" alt="ZedLink — Start in Zed. Pick up on your phone.">
</p>

<p align="center">
  <strong>Continue the same Zed Agent conversation from a browser, iPhone, or Android device.</strong><br>
  Review a diff, approve a command, or queue a follow-up. Your credentials stay on the desktop.
</p>

<p align="center">
  <a href="#quick-start"><strong>Get started</strong></a> &nbsp;·&nbsp;
  <a href="wiki/Pairing-and-First-Run.md">Pair a device</a> &nbsp;·&nbsp;
  <a href="#demos">Videos</a> &nbsp;·&nbsp;
  <a href="#platforms">Platforms</a> &nbsp;·&nbsp;
  <a href="wiki/README.md">Documentation</a>
</p>

<p align="center">
  <a href="https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/handoff.mp4">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="assets/recordings/handoff.png">
      <img src="assets/recordings/handoff.gif" width="100%" alt="A desktop browser asks how Orbit Notes handles retries. A paired phone opens the same conversation, approves the test command, and sees all three tests pass.">
    </picture>
  </a>
  <br>
  <a href="https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/handoff.mp4"><strong>Download the demo · 0:29</strong></a> &nbsp;·&nbsp;
  <a href="#demos">Watch the full walkthrough · 1:24</a>
</p>

> **Development preview** · Start with a Linux desktop and a browser. ZedLink requires [patched Zed 1.33.0](wiki/Installation.md). Stock Zed cannot share an existing thread through ZedLink. The demo uses a scripted local model and a phone-sized browser.

## Quick start

Have a model working in Zed and a private route with trusted HTTPS. Check the [Linux build requirements](wiki/Installation.md#requirements) first, including Rust 1.100.0 and the WebRTC SDK.

```sh
git clone https://github.com/tjnull/zedlink.git
cd zedlink
bash tools/setup_zed_ide.sh
```

1. **Open your project.** Follow the installer, then launch **ZedLink — Patched Zed**. Enable ZedLink in Settings.
2. **Share a conversation.** In the Agent panel, enter `/remote-control` in the thread you want to continue. Choose **Remote Control**.
3. **Pair your phone.** Start the gateway in **Settings → ZedLink → Projects and Windows**. Open **Paired Devices**, choose **Open Browser QR**, and [verify the pairing details](wiki/Pairing-and-First-Run.md).
4. **Try the handoff.** Open that thread on your phone and ask a question. Watch the same message and reply appear in desktop Zed.

Keep Zed and the gateway open. If your phone disconnects, the agent keeps working. Use `/remote-control` again to stop sharing the thread.

[Configure HTTPS](wiki/Configuration.md) · [Use multiple machines](wiki/Machines.md) · [Troubleshoot a connection](wiki/Troubleshooting.md)

## Inside the gateway

<picture>
  <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/gateway-light.png">
  <img src="assets/screenshots/gateway-oled.png" width="100%" alt="Gateway Home for Orbit Notes with Current, Attention, Running and Shared filters, plus project files and machine controls">
</picture>

<p align="center">
  <a href="assets/screenshots/gateway-oled.png">OLED desktop</a> ·
  <a href="assets/screenshots/gateway-light.png">Light desktop</a> ·
  <a href="assets/screenshots/gateway-phone.png">OLED phone</a> ·
  <a href="assets/screenshots/gateway-phone-light.png">Light phone</a>
</p>

| If you want to… | Open |
| --- | --- |
| Find an agent that needs a decision | **[Home](wiki/User-Guide.md#gateway-home)** → **Attention**. Use **Current** for selected or active threads and **Shared** for idle ones. |
| Give the agent its next task | **[Chats](wiki/User-Guide.md)**. Queue a follow-up in a native Zed Agent or Zed-hosted ACP conversation. External agents receive it after the current turn finishes. |
| Check a change before approving it | **[Workspace](wiki/Machines.md#project-editing-and-git)**. Inspect files and diffs. Terminal, debugger, editing, and Git controls depend on desktop permissions. |
| Return to a completed job | **[Activity](wiki/Mobile-Apps.md#review-activity-across-projects)**. Open the alert to return to its original project and conversation. |
| Switch computers | **[Machines](wiki/Machines.md)**. Pair each gateway independently. Updated Zed windows report the desktop name and operating system. |

## Demos

Follow a retry policy review in **Orbit Notes**, a disposable Python project. Zed handles the native thread, permission request, terminal, and child-agent history.

<details>
<summary><strong>▶ Full walkthrough on GitHub · 1 min 24 sec</strong></summary>

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="assets/recordings/walkthrough-poster.png">
  <img src="assets/recordings/walkthrough.gif" width="100%" alt="A ZedLink user opens a shared thread, inspects the retry function, approves a test run, and reopens a child agent’s review">
</picture>

The preview loops. For playback controls or reduced motion, use the MP4 downloads below.

</details>

**Download the videos** · MP4

- [**Desktop to phone**](https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/handoff.mp4) · **0:29** &nbsp; Follow the conversation across both screens.
- [**Desktop review**](https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/desktop-browser.mp4) · **0:28** &nbsp; Switch themes and inspect the retry function in `src/reconnect.py`.
- [**Mobile approval**](https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/mobile-browser.mp4) · **0:20** &nbsp; Review the exact command, allow it once, and read the test results.
- [**Full walkthrough**](https://raw.githubusercontent.com/tjnull/zedlink/main/assets/recordings/zedlink-in-action.mp4) · **1:24** &nbsp; Skip to 0:34 for approvals or 0:50 for delegation and Agent history.

[Chapters and recording instructions](assets/recordings/README.md) · [Screenshots and capture notes](assets/screenshots/README.md)

[Desktop host and signed updates](wiki/Desktop-Host.md) · [Client API and examples](wiki/Client-API.md)

## Platforms

| Platform | What you can use today |
| --- | --- |
| **Linux + browser** | The best-tested setup. Use trusted HTTPS in a desktop or mobile browser. On iPhone, Safari’s **Add to Home Screen** also works. |
| **[iOS](ios/)** | SwiftUI development client. Browse registered projects, open tool output on demand and run [local model benchmarks](wiki/Mobile-Apps.md#benchmarks-on-iphone). Signed device testing is pending. |
| **[Android](android/)** | Compose development client with project switching, compact tool output and delivery tracking. See the [mobile build guide](wiki/Mobile-Apps.md) for requirements and device testing. |
| **[macOS host](wiki/Machines.md#macos-host)** | [Native gateway tests passed](https://github.com/tjnull/zedlink/actions/runs/52230528724/job/161517083580) on macOS 15. Live editor and device testing is pending. |
| **[Windows host](wiki/Machines.md#windows-with-a-linux-gui-distribution)** | The experimental WSL 2 launcher runs Linux Zed. [Native gateway tests passed](https://github.com/tjnull/zedlink/actions/runs/52230528724/job/161517084038) on Windows Server 2025. The native editor and real device path remain experimental. |
| **[Remote workspaces](wiki/Machines.md#remote-workspaces)** | Limited conversation controls for explicitly shared single-root SSH, container, and WSL projects. |

Updating the gateway leaves installed mobile apps unchanged. Background push delivery requires a configured provider and device verification. [See what has been tested](wiki/Project-Status.md).

<details>
<summary><strong>Preview the iPhone connection screens</strong> · design mockups</summary>

These earlier layout studies use sample data. The current SwiftUI screens still need native visual verification.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="assets/screenshots/ios-connections-light.png">
  <img src="assets/screenshots/ios-connections-dark.png" width="100%" alt="Illustrated iPhone Connections and Connection details layouts with workspaces, a connection check, and pairing diagnostics">
</picture>

[Dark mockup](assets/screenshots/ios-connections-dark.png) · [Light mockup](assets/screenshots/ios-connections-light.png)

</details>

## Access and privacy

A paired device reaches the gateway over authenticated HTTPS and WebSocket. The gateway talks to Zed through a private local socket. Zed controls which projects and threads are shared and which tools require approval. Your phone needs both network access and device authorization.

Start with [view-only access](wiki/Configuration.md#device-access) for a device that only needs to follow progress. Revoke access from the desktop if you lose a device. Keep pairing codes and QR links private.

[Security guide](wiki/Security.md) · [Report a vulnerability](SECURITY.md)

## Build and contribute

The [gateway and web UI](gateway/), [protocol](protocol-core/), [mobile clients](wiki/Mobile-Apps.md), and [test tools](tools/) live here. The [maintained Zed fork](https://github.com/tjnull/zed/tree/zedlink/native-agent-remote-control) and [bundled patch](patches/zed-native-agent-remote-control.patch) target [Zed 1.33.0 at `3b41dc2`](https://github.com/zed-industries/zed/commit/3b41dc26161f439597e42a189131869c46775d8c).

```sh
bash tools/check_linux.sh
python3 tools/test_gateway_transport.py
python3 tools/check_public_release.py
```

[Contributing](CONTRIBUTING.md) · [Development guide](wiki/Development.md) · [Source packages](wiki/Development.md#prepare-a-source-package) · [Upstream proposal](wiki/Zed-Upstream-Proposal.md)

---

Thanks to **Ringmast4r** and **diablo_rain** for testing and reporting device issues, and to the [Zed contributors](wiki/Credits.md) for the editor.

ZedLink is licensed under [Apache 2.0](LICENSE). The Zed fork retains its upstream licenses.
