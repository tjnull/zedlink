# Configuration

[Multiple computers, remote workspaces and project permissions](Machines.md)

[← Wiki home](README.md)

ZedLink needs two independent controls: a trusted network route to the gateway and explicit application authorization. A working VPN or ping does not pair a device.

## Configure patched Zed

Open `Ctrl+,` in **ZedLink — Patched Zed**, then select **ZedLink**.

![Native ZedLink settings in an isolated profile](../assets/screenshots/zed-settings.png)

The important settings are:

| Setting | Meaning |
| --- | --- |
| **Enable ZedLink** | Starts the private native bridge with patched Zed |
| **Private State Directory** | Stores local bridge state outside the repository |
| **Projects and Windows** | Shows open local folders, registration, bridge status, sessions and gateway controls |
| **Default Project Root** | The folder assigned to the default bridge during setup. Leave it in place when adding folders. |
| **Start Gateway on Launch** | Starts the saved gateway profile with patched Zed |
| **ZedLink Manager** | Points Zed to this repository's management script |
| **Session, file, Git, terminal, task and debugger permissions** | Set capabilities across registered projects. The controls are shared by windows that use these settings. |

Existing conversations require explicit sharing. An online project may also allow project controls and session creation. Disable capabilities you do not need.

## Recommended Tailscale setup

1. Install Tailscale on the Zed workstation and client device.
2. Sign both into the same tailnet.
3. In the Tailscale DNS admin page, enable **MagicDNS** and **HTTPS Certificates**.
4. Read the certificate-transparency notice. The requested machine hostname becomes public in Certificate Transparency logs, so rename a sensitive hostname first.
5. Run **ZedLink: Set up / renew Tailscale HTTPS**.
6. Run **ZedLink: Set up this project**.
7. Open **Settings → ZedLink → Connection Providers**, select the Tailscale profile, and choose **Check Connection**.

If certificate issuance needs permission on Linux:

```sh
sudo tailscale set --operator="$USER"
```

Then rerun certificate setup. ZedLink validates hostname coverage, matching certificate and key, private-key permissions, and expiration before activation.

### Certificate renewal

Normal Tailscale setup can install a systemd user timer. It checks twice daily with randomized delay and renews only when the certificate is near expiration. A validated replacement is moved into place and the running gateway reloads it without changing the gateway identity or paired devices.

Use **Settings → ZedLink → Tailscale HTTPS** or these tasks:

- **Enable automatic certificate renewal**
- **Certificate renewal status**
- **Check certificate renewal now**

## Connection profiles

Open **Settings → ZedLink → Connection Providers**. Each profile records a private listener, the HTTPS origin clients trust, TLS material, and provider-specific proxy rules.

Supported profiles include Tailscale, Headscale, WireGuard, NetBird, ZeroTier, Twingate, local LAN HTTPS, Cloudflare Tunnel with Access, SSH reverse tunnels, direct SSH forwarding, and custom private HTTPS.

To save a profile:

1. Enter a short lowercase profile ID.
2. Choose the provider.
3. Use **Detect Provider Defaults** where offered, or enter the private listener supplied by that network.
4. Confirm the HTTPS origin and TLS paths.
5. Choose **Save & Activate**.
6. Choose **Check Connection** and confirm the returned gateway identity.

The workstation check verifies its own route, certificate trust, listener, and gateway identity. Complete the final check on the phone by opening the same HTTPS origin there without a certificate warning.

> [!WARNING]
> Never disable TLS verification or silently fall back to a public endpoint. A self-signed certificate must be explicitly trusted on every client, or replaced with a certificate that client already trusts.

## Multiple workstations and Zed instances

Clients keep authorization and drafts separate for each paired gateway. One gateway may also advertise multiple patched Zed instances. Select the intended gateway under **Connections**, then the intended **Zed target** above Sessions.

An unavailable target remains selected and visibly unavailable. ZedLink does not reroute an uncertain send to another target.

### Monitor two local projects with Codex ACP

Use one local project folder per window. After upgrading, restart the gateway once and relaunch each patched Zed process when your work is safe. The updated gateway applies project registrations live. Older gateways show a pending change until restarted.

1. Open **Settings → ZedLink → Projects and Windows**. Check the full paths and choose **Register project** once for each additional folder. This authorizes the project's enabled controls for paired devices. Keep **Default Project Root** unchanged. Registration also works from the ZedLink checkout with `python3 tools/zedlink_manager.py add-project "/absolute/path/to/second-project"`.
2. In each window, open the existing top-level Codex ACP or Zed Agent conversation. Choose **Share with ZedLink**, or type `/remo` and choose **Remote Control**. The sharing button changes to **Shared with ZedLink · Stop sharing**. The exact desktop commands `/remote-control` and `/remote control` also work. This toggles sharing, so repeat only to stop sharing.
3. Open Sessions on your paired device. Search, filter, pin or open an exposed thread under another project name. The client verifies the workspace, instance, epoch and thread before opening the conversation. The workspace selector is still available when another project has no exposed conversations, its summary is unavailable or you want to create a new session. Run `python3 tools/zedlink_manager.py status` for local bridge availability and the number of shared and generating threads.

The overview uses a paired `instance.list` request with `include_sessions` set to true. It checks four targets at a time. It excludes message bodies and activity details. Each workspace has a 48 KiB summary budget. If a summary exceeds that budget or discovery fails, select that workspace to request its full list. Older gateways only return workspace choices. A duration is measured from observed activity while shared. Reopening a conversation after a sharing gap requires a fresh snapshot.

### Window automation

The **Automation** section in **Projects and Windows** controls the following behavior.

| Control | Behavior |
| --- | --- |
| **Discovery on** | Lists open, single-folder local projects across patched Zed processes using the same private state directory. Unregistered paths stay local to the workstation. Switch off to hide suggestions. |
| **Reconnect on** | Opens the bridge when a registered project appears. A registration made while the window is open takes effect within a few seconds. Switching it off leaves existing connections alone. Use `/remote-control` to start a bridge manually. |
| **Auto-share new sessions** | Off by default. Confirm once per project. New top-level Agent and ACP sessions created after opting in become visible to paired devices on their first user message. Empty drafts, existing conversations, restored history and child sessions are excluded. |
| **Stop auto-sharing new sessions** | Stops future automatic sharing. To hide a currently shared conversation, select **Stop sharing** in its desktop thread. |
| **Exclude** | Disconnects the project and clears its automatic sharing preference. **Include project** restores eligibility, with conversations private until shared. |
| **Forget project** | Removes an additional folder's registration and sharing preference. Project files and Zed history stay in place. |

**Start Gateway on Launch** uses the saved route when patched Zed starts. Keep it enabled for automatic startup. Closing the last window for a project removes its bridge and its shared list. The registration remains until forgotten. Reopening creates a new instance and epoch. Use **Share with ZedLink** on a restored conversation if you want to resume it on a phone. Project registration and automatic sharing do not approve agent requests.

The gateway accepts up to 16 targets. A project socket has one owning Zed process. Use that process for other threads in the same project. For a manually launched process with its own `ZEDLINK_PROBE_DIR` and `ZEDLINK_PROBE_PROJECT_ROOT`, use **a. Add existing probe socket**. Standalone socket entries have no automatic project mapping. After restarting Zed, explicitly share the intended conversations again.

## Device access

A paired device initially has the controls enabled by desktop Zed. Use the local manager to switch a paired device to viewing only or restore control. Replace `DEVICE_ID` with the identifier from the first command.

```sh
python3 tools/zedlink_manager.py devices
python3 tools/zedlink_manager.py view-device DEVICE_ID
python3 tools/zedlink_manager.py control-device DEVICE_ID
```

The setting applies to every configured target on this gateway. A viewer can read exposed conversations, history, agent settings, approval details, queues, and review information. The gateway blocks sends, changes, approval decisions, project browsing, terminal, debugger, clipboard and task operations. Refresh the client to update its controls. Revoking the device remains the way to end access. If you roll back to an older gateway without device roles, revoke view-only devices first.

## Models and external agents

ZedLink uses the model and Agent configuration already selected in Zed. It does not store provider keys or call an LLM directly. New native Agent sessions use the current Zed model/profile. Codex, Claude Code, and other ACP agents retain their configuration in Zed.

## Configuration checks

Use these in order:

```sh
python3 tools/zedlink_manager.py status
python3 tools/zedlink_manager.py diagnose
python3 tools/zedlink_manager.py check-routes
```

If Zed exits unexpectedly on Linux, run `python3 tools/zedlink_manager.py memory`. This works without a connected editor, pairing or a configured project. It reads available RAM, free swap, each local Zed and gateway process's resident and swapped memory, and up to three recent Zed selections by `nohang` in the last 24 hours. Journal access and `nohang` vary by system. An empty event list does not rule out memory pressure.

Run the command again to compare the same process ID over time. If RAM and swap are both low, save your work, pause heavy jobs and close unused editor instances normally. The report is read-only and does not change memory limits, stop processes or transmit data.

For Tailscale-specific failures, use **Check Tailscale Connection** followed by **Guided Tailscale Repair**. The repair flow checks client state, MagicDNS, HTTPS certificates, active gateway identity, and renewal without changing unrelated Zed settings.

Continue with [Pairing and first run](Pairing-and-First-Run.md).
