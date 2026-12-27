# ZedLink

Continue a desktop Zed Agent conversation from a browser or phone. Expose a thread in Zed, pair a device over HTTPS, and use that device to send a message, inspect the project, or resolve a tool request. Zed runs the tools and keeps the conversation and model credentials on your workstation.

[Installation](wiki/Installation.md) · [Pair a device](wiki/Pairing-and-First-Run.md) · [Mobile apps](wiki/Mobile-Apps.md) · [Security](wiki/Security.md)

## Watch the walkthrough

**Orbit Notes** is a small Python project with a retry policy and three unit tests. The two recordings follow the same conversation in patched Zed 1.31.0.

<table>
  <tr>
    <th>Desktop browser</th>
    <th>Mobile browser</th>
  </tr>
  <tr>
    <td align="center"><a href="assets/recordings/desktop-browser.mp4"><img src="assets/recordings/desktop-browser.png" width="620" alt="Play the desktop walkthrough showing the retry policy in the project workspace"></a></td>
    <td align="center"><a href="assets/recordings/mobile-browser.mp4"><img src="assets/recordings/mobile-browser.png" width="180" alt="Play the mobile walkthrough showing the completed test run"></a></td>
  </tr>
  <tr>
    <td><a href="assets/recordings/desktop-browser.mp4"><strong>Watch the code review · 22s</strong></a><br>Ask how retries are timed, then inspect the Python implementation in Workspace.</td>
    <td><a href="assets/recordings/mobile-browser.mp4"><strong>Watch the test run · 18s</strong></a><br>Resume the thread, review the command, and allow Zed to run the tests.</td>
  </tr>
</table>

Both films use the gateway and native Zed thread with a scripted local model. The mobile film uses Chromium’s touch-enabled phone viewport. [Recording details](assets/recordings/README.md)

> [!IMPORTANT]
> ZedLink requires a patched Zed build. The Linux installer targets Zed 1.33.0 from pinned upstream source and applies the integration patch. The browser client is the most complete path today. [Host installation](wiki/Installation.md)

## Choose your client

| Client | Current status |
| --- | --- |
| Browser / installed web app | Most complete path. Connect over trusted HTTPS; no native app build required. |
| iOS | SwiftUI source with local Agent alerts and Apple Watch notification mirroring. Requires a macOS/Xcode build and signing; device validation is ongoing. |
| Android | Compose source and development APK builds. Terminal keyboard visibility and speech recording have unresolved device reports; the latest layout fix still needs verification. |

Native apps connect to the same gateway. Updating the gateway or website does **not** update an installed app: build and install a new native package. See [mobile setup and known issues](wiki/Mobile-Apps.md).

## How it works

1. Open a project in patched Zed and explicitly expose an Agent conversation with `/remote-control`.
2. Start the local gateway and pair your device over trusted HTTPS.
3. Select that conversation remotely. Your messages enter the same Zed-hosted thread, using its existing model and permissions.

```text
Phone, tablet, or browser
          │  HTTPS / WebSocket + device pairing
          ▼
    ZedLink gateway
          │  private local Unix socket
          ▼
    Patched desktop Zed
          └─ Exposed conversation · configured model · tools · project
```

For multiple windows, [register each additional folder once](wiki/Configuration.md#monitor-two-local-projects-with-codex-acp). Authorized projects reconnect on open. Choose **Share with ZedLink** or type `/remote-control` in an existing conversation. Optionally [auto-share new sessions](wiki/Configuration.md#window-automation) in a specific project after the first user message. Sessions shows shared threads from the other workspaces under their project names. This includes Codex ACP threads hosted in Zed. Rebuild the gateway, patched Zed and native apps for the new overview. Open [Activity](wiki/Mobile-Apps.md#review-activity-across-projects) to review recent requests and completions across shared workspaces or adjust alert preferences for this device.

Zed must remain open. Disconnecting your phone does not stop the agent. ZedLink does not run a separate model client, and your model credentials remain on the host.

## What you can do

| Feature | What it gives you |
| --- | --- |
| Conversations | Continue native Zed Agent or configured Zed-hosted ACP conversations, including Codex and Claude Code |
| Live work | Read streamed responses, expandable thinking, tool output, errors, and pending approvals; stop a running turn |
| Workspace | Browse folders, read files, search project text, attach context, and review highlighted code and diffs |
| Terminal & debugger | Opt-in access to existing Zed terminals, configured tasks, and native debugger controls |
| Connections | Save gateway profiles, switch Zed targets, pair devices, [limit a device to viewing](wiki/Configuration.md#device-access), and revoke access |
| Mobile input | Editable voice drafts, explicit text clipboard transfers, wrapped terminal output, and saved drafts |

Availability follows the selected agent and permissions advertised by the bridge. See [validation and remaining gaps](wiki/Project-Status.md) for limits, including native client parity and approval coverage.

<details>
<summary><strong>Configure connections inside patched Zed</strong></summary>

![Native ZedLink settings in an isolated demo profile](assets/screenshots/zed-settings.png)

Use ZedLink Settings to configure connections, check connectivity, manage gateway status and paired devices, and choose which remote controls are enabled.

</details>

## Get started

**You need:** a Linux host, Rust/Cargo, Git, Python 3, [Zed build dependencies](wiki/Installation.md#requirements), and a trusted HTTPS route reachable from your device. Tailscale is the recommended first setup. The first patched Zed build can take a while.

```sh
git clone https://github.com/tjnull/zedlink.git
cd zedlink
bash tools/setup_zed_ide.sh
```

The guided setup builds patched Zed and the gateway, configures the connection, and installs Zed tasks. For Tailscale, sign both devices into your tailnet and enable MagicDNS and HTTPS certificates first. Setup can provision certificates and install automatic renewal.

Then:

1. Launch **ZedLink — Patched Zed** and open the project you want to use.
2. Enable ZedLink in Settings and expose the desired conversation with `/remote-control`.
3. Start the gateway and choose **Pair a device**. Use either the browser QR page or the terminal QR option.
4. Open the trusted HTTPS address on your device, pair, and select the session.

For connection problems, use **Check Tailscale Connection** and **Guided Tailscale Repair** in ZedLink settings. The guided flow checks DNS, certificate trust, the active gateway certificate, and renewal before a separate phone-side HTTPS check. See the [troubleshooting guide](wiki/Troubleshooting.md#phone-can-ping-but-https-times-out).

Follow the [installation guide](wiki/Installation.md), [configuration guide](wiki/Configuration.md), and [pairing guide](wiki/Pairing-and-First-Run.md) for the full walkthrough.

## Security & status

- Network access alone never grants control: devices must pair, and TLS is required.
- Only explicitly exposed projects and conversations are available remotely.
- Terminal, debugger, and desktop clipboard access require their respective permissions.
- Zed remains authoritative for execution and approvals. Remote clients do not blanket-approve tools.

The Linux/browser path has local gateway fixtures and real patched-Zed tests; a physical iPhone Safari same-thread round trip over Tailscale has also been recorded. These results do not establish every feature on every client. Signed app releases, background notifications requiring push credentials, and broader physical-device testing remain pending. See [project status](wiki/Project-Status.md) and the [public-release checklist](wiki/Development.md#public-release-check).

Report vulnerabilities through [SECURITY.md](SECURITY.md).

## Develop & contribute

The repository contains the gateway and web UI in `gateway/`, protocol types in `protocol-core/`, native client source in `ios/` and `android/`, and setup/test tools in `tools/`. The ignored `zed-source/` checkout comes from the maintained fork; the reviewable integration patch is in `patches/`.

```sh
bash tools/check_linux.sh
python3 tools/test_gateway_transport.py
python3 tools/check_public_release.py
```

Start with [CONTRIBUTING.md](CONTRIBUTING.md), [development and testing](wiki/Development.md), and the [Zed upstream proposal](wiki/Zed-Upstream-Proposal.md). The bridge is based on pinned upstream revision `3b41dc26161f439597e42a189131869c46775d8c` (Zed 1.33.0); see the proposal for the extension API gaps and core contribution path.

## Credits

Thank you to **Ringmast4r** and **diablo_rain** for helping test ZedLink and supporting the project. Their feedback helps identify device issues and improve the experience.

ZedLink builds on Zed and its contributors' work. See [credits](wiki/Credits.md) for acknowledgements and the separate licensing boundary.

## License

[Apache License 2.0](LICENSE). The separately maintained Zed fork retains its upstream licenses.
