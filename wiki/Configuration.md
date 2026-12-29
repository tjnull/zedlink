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

### Choosing and checking a provider

For a first installation, run `python3 tools/zedlink_manager.py configure` and
choose the provider. This creates an enabled primary listener. To add a second
route, run `python3 tools/zedlink_manager.py manage-routes` and choose **a**.
Additional listeners default to disabled. Use **t** to enable a prepared listener
and restart the gateway. Use **p** to choose a new primary before removing the old one.

| Provider | Workstation setup | Phone setup |
| --- | --- | --- |
| Tailscale | Connect the tailnet. Confirm the MagicDNS name and provision a matching certificate. | Connect Tailscale and check the hostname and TCP access policy. |
| NetBird | Connect the peer. Check the detected address, [peer DNS](https://docs.netbird.io/manage/dns) and TCP access policy for the listener port. | Connect NetBird, choose **NetBird**, and test the certificate-valid HTTPS name. |
| WireGuard | On Linux, discovery suggests a single eligible private interface address. If several addresses are available, enter the correct one manually. | Activate the tunnel, check [AllowedIPs](https://www.wireguard.com/quickstart/) and DNS, then choose **WireGuard**. |
| ZeroTier | [CLI discovery](https://docs.zerotier.com/cli/) suggests an address only for one authorized private network with one eligible private IP. Otherwise enter it manually. | Authorize both devices on the same network and check DNS and flow rules. |
| Twingate | Bind to the private IP your Connector can reach. Configure the [resource](https://www.twingate.com/docs/resources) and its TCP port. | Connect Twingate with an authorized account and test the resource hostname. |
| Headscale | Verify the local Tailscale client uses your Headscale server. Supply your own certificate and DNS name. | Connect to the same server and verify DNS and trust. |
| Local LAN HTTPS | Use a stable private LAN address. Allow the gateway port on the trusted LAN. | Join the LAN and check local network permission and Wi-Fi client isolation. |
| Cloudflare Tunnel + Access | Bind to loopback. Use **g** for the direct Tunnel template or **w** for the [Worker and Tunnel templates](../deploy/cloudflare-worker/README.md). | Use a browser for interactive Access login, then pair ZedLink separately. Cloudflare terminates TLS and can read the traffic. |
| SSH reverse tunnel | Use **g** for the VPS Caddyfile and reverse forward. Verify the VPS host key. Keep the forwarded port on VPS loopback. | Choose **SSH relay** and test the public HTTPS name and live updates. The VPS can read the traffic. |
| Direct SSH forwarding | Use **g** for the [OpenSSH local forward](https://man.openbsd.org/ssh.1). Verify the workstation host key. | Choose **SSH local forward** only if an external forward is reachable from this device and the TLS name resolves to client loopback. A desktop browser is usually simpler. |
| Custom private HTTPS | Enter the intended private address and trusted HTTPS origin. Check any proxy preserves WebSocket upgrades and subprotocols. | Choose **Custom HTTPS** and verify the expected gateway identity before pairing. |

The manager never imports VPN keys. Use a certificate that covers the selected
hostname or IP and a trust chain accepted by the phone. A Tailscale certificate
for a different hostname will fail. For Cloudflare, the connector must trust the
local certificate and the browser must trust the public hostname.

Run `python3 tools/zedlink_manager.py check-routes` for a readable report or
`python3 tools/zedlink_manager.py check-routes-json` for structured results.
The check sends no device credentials. It compares discovery with the local
gateway identity and tests proxy loopback TLS separately. The report includes
elapsed time and warns when a served certificate has less than 14 days left.
For proxy routes, check the public and local certificates separately. Timing
reflects the workstation's path. Choose another profile explicitly to switch
networks. ZedLink never switches a private route to a public endpoint on its own. A private CA installed
only in cloudflared may need to be trusted by the workstation for that check.
An Access login can block the public probe even when a signed-in browser works.
For SSH local forwarding the workstation checks its own origin directly. Verify
the client-side forward separately. Mobile route choices give setup instructions.
Connect the external VPN or SSH client before testing.

Use `python3 tools/zedlink_manager.py status` to distinguish an enabled profile
from a bound listener. If one enabled listener starts, the gateway retries other
occupied or unavailable addresses at intervals of up to 30 seconds. It keeps the
configured address and port. Pairing through a waiting listener is unavailable.
If no listener can bind, restore a configured address or free its port and start
the gateway again. A disabled backup can wait for its certificate files.

Only the Tailscale browser route has a recorded physical iPhone round trip.
For each new route, check
the gateway identity, pair, open an explicitly shared thread, and verify that
a single prompt and its response appear in desktop Zed. Reconnect and confirm
there is no duplicate turn.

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

The role applies to all projects available to this device. A viewer can read exposed conversations, history, agent settings, approval details, queues, and review information. The gateway blocks sends, changes, approval decisions, project browsing, terminal, debugger, clipboard and task operations. Refresh the client to update its controls. Revoking the device remains the way to end access. If you roll back to an older gateway without device roles, revoke view-only devices first.

### Limit a device to specific projects or a time window

Pairing starts with access to all registered projects, without an expiration.
Only pair a trusted device. A policy takes effect when you save it. To allow
only the default project for the next hour, use the following commands.

```sh
python3 tools/zedlink_manager.py device-policy DEVICE_ID --targets only:default --lifetime 3600
python3 tools/zedlink_manager.py devices
python3 tools/zedlink_manager.py access-history
```

Each update replaces both limits and keeps the current role. Supply
`only:ID,ID` with registered target IDs, `none` to hide all projects, or
`all` to include future projects too. Use 1 to 31536000 seconds or `never`.
A limited project list disables desktop project launching and machine wake.
The gateway filters sessions, streams, alerts and mute rules by project.
Expiration blocks further requests. Changing access leaves running Zed turns
and previously downloaded content in place. Use `revoke-device DEVICE_ID`
to invalidate the credential permanently.

The gateway stores the last 128 device changes with time, device ID and action.
Grants follow a project ID and its local bridge path. Revoke restricted devices
before reusing that pair for a different directory or downgrading to a gateway
without these controls. A project grant controls routing. Review enabled
terminal, task and agent permissions separately because these run as the
desktop user.

## Models and external agents

ZedLink uses the model and Agent configuration already selected in Zed. It does not store provider keys or call an LLM directly. New native Agent sessions use the current Zed model/profile. Codex, Claude Code, and other ACP agents retain their configuration in Zed.

## Configuration checks

Use these in order:

```sh
python3 tools/zedlink_manager.py status
python3 tools/zedlink_manager.py diagnose
python3 tools/zedlink_manager.py check-routes
```

The diagnostic checks each registered bridge. One reachable project satisfies
the bridge check. Review individual results for any other windows you expect
to be online.

If Zed exits unexpectedly on Linux, run `python3 tools/zedlink_manager.py memory`. This works without a connected editor, pairing or a configured project. It reads available RAM, free swap, each local Zed and gateway process's resident and swapped memory, and up to three recent Zed selections by `nohang` in the last 24 hours. Journal access and `nohang` vary by system. An empty event list does not rule out memory pressure.

Run the command again to compare the same process ID over time. If RAM and swap are both low, save your work, pause heavy jobs and close unused editor instances normally. The report is read-only and does not change memory limits, stop processes or transmit data.

For Tailscale-specific failures, use **Check Tailscale Connection** followed by **Guided Tailscale Repair**. The repair flow checks client state, MagicDNS, HTTPS certificates, active gateway identity, and renewal without changing unrelated Zed settings.

Continue with [Pairing and first run](Pairing-and-First-Run.md).
