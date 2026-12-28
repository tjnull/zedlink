# Multiple computers and project controls

Each computer runs a separate patched Zed and gateway. Pair each gateway independently using its verified HTTPS address. A second connection to the same gateway is another route to the same machine. A VPN provides reachability. Pairing and the desktop sharing controls determine access.

## Monitor two computers

1. Open a disposable project in each patched Zed and share the intended conversation with `/remote-control`. Leave Zed open.
2. In the mobile apps, pair each gateway under **Connections**. Choose **Machines → Monitor machines**, then select one route per computer. Checks run about every ten seconds while the overview is active, up to three machines at once.
3. Select a running, selected or attention-needed session. Search includes idle sessions. Archived and locally removed sessions are excluded from this overview. Opening a result checks the live desktop instance, epoch and conversation.
4. On the web, go to **Home → Machines → Monitor another machine**. Use only a trusted gateway's HTTPS origin. Pair in the new tab if needed and confirm the requesting origin. The other tab shares project, running and attention counts. It keeps its credentials and transcripts separate. Keep both tabs open. Use the stop control in the sharing tab to disconnect.

The mobile clients are source changes pending native validation. Two separate TLS gateways were tested with simulated editor connections on Linux. Separate real Linux Zed processes were tested behind one gateway.

## Host coverage

| Environment | Current status |
| --- | --- |
| Patched Zed on Linux | Local native and browser tests passed. |
| Patched Zed on macOS | Experimental Unix build, launcher and login agents. No Mac build or live Mac session has been verified. |
| Native Windows Zed | Unsupported. The bridge is compiled only for Unix and the gateway uses Unix domain sockets. |
| Linux Zed inside WSL 2 | PowerShell launcher available. WSL and GUI operation still need a Windows test. |
| SSH, WSL and container projects opened inside patched Zed | Experimental support for explicitly shared live conversations in single-root remote workspaces. Real remote hosts still need validation. |
| Standard Zed without the patch | Cannot expose an existing native thread through this bridge. |

### macOS host

Use an existing Rust toolchain matching the pinned Zed revision, Python 3.10 or later, Xcode with Metal tools and a matching macOS WebRTC SDK. Set `LK_CUSTOM_WEBRTC` to the external SDK directory and run `bash tools/setup_zed_ide.sh`. The shared build entry point checks prerequisites before building. The launcher is installed under `~/Applications`. Keep the private state path short enough for Unix sockets.

After configuring a trusted HTTPS route, use these commands for an optional per-user gateway login agent.

```sh
python3 tools/zedlink_manager.py install-login
python3 tools/zedlink_manager.py login-status
python3 tools/zedlink_manager.py remove-login
```

Installation loads the agent immediately and starts it at login. Removal unloads the managed agent and can stop that gateway. The certificate renewal commands use a separate daily login agent for Tailscale. Review the actual HTTPS endpoint after renewal.

### Windows with a Linux GUI distribution

Install and configure the Linux build inside your [WSL 2 distribution with GUI support](https://learn.microsoft.com/en-us/windows/wsl/tutorials/gui-apps). Use the Linux checkout path from PowerShell. The following example uses the Ubuntu distribution.

```powershell
.\tools\Start-ZedLinkWsl.ps1 -Distribution Ubuntu -LinuxRepository /home/you/zedlink -Action status
.\tools\Start-ZedLinkWsl.ps1 -Distribution Ubuntu -LinuxRepository /home/you/zedlink -Action start-zed
```

The launcher runs the Linux manager inside the selected distribution. Verify the private route to the gateway from your phone. Its network address can differ from the Windows host's. Windows-native Zed remains separate.

### Native Windows build status

The gateway enables vendored OpenSSL on Windows for the Web Push dependency. An offline Linux cross-check for `x86_64-pc-windows-gnu` built the Windows libraries with MinGW and reached the gateway code. The build still fails on Unix sockets, socket file checks and Unix permission APIs. The Zed bridge itself is gated by `cfg(unix)`. A Windows port needs private per-user communication and equivalent checks on the gateway state, signing keys and admin endpoint. Keep the existing access checks in place while porting.

### Remote workspaces

Configure the gateway with a local project first. In the patched editor, open one connected remote folder. Under **ZedLink → Projects and Windows**, find its advertised registration key and choose **Register project**. Share each required thread in the desktop window. Switching hosts or changing roots can produce a new registration key.

Remote projects expose a restricted set of conversation methods, including text submission, queue management, cancellation and permission review. Desktop-local files, uploads, Git, terminal, debugger, task execution, new thread creation and automatic thread sharing are excluded from this path. The agent retains its existing project and tool permissions. Review tool requests carefully.

## Project editing and Git

On the desktop, run `python3 tools/zedlink_manager.py workspace-access`. Select the local project ID and enter a comma-separated list of grants. Enter `off` to revoke all three. This replaces the previous selection. Reconnect or refresh the session to see updated controls.

| Grant | What a paired control device can do |
| --- | --- |
| `edit` | Edit eligible existing text files up to 256 KiB through Zed buffers. Stale revisions, dirty or conflicting buffers, excluded paths and symlinks are rejected. |
| `git` | Commit staged changes, create or switch branches, stash tracked changes and apply the newest stash. Applying keeps the stash. |
| `sync` | Pull or push the current branch using the repository's configured `origin`. Pull can cause conflicts and push can publish commits. |

These grants apply to **all paired controllers for that project**. The desktop project context and Git settings still apply. Viewer devices cannot use the mutation methods. Existing stage and unstage actions retain their own desktop settings. Repository hooks and existing Git credentials can be used. No interactive credential prompt is forwarded. Review the branch and staged changes before confirming a command. If confirmation is lost, check the desktop before trying again.

## Phone alerts and local protection

On iOS, use **Settings → Notifications** to enable alerts and sync monitored machines. Each gateway needs a working Apple Push setup matching the signed app. Test each gateway with the phone locked. Confirm receipt on the Lock Screen. Disable alerts with the machines reachable before removing monitored routes to unregister the device. On Android, configure Firebase push separately on each connected gateway. A notification for another monitored machine requires confirmation before switching.

In the iOS conversation menu, **Session actions** searches commands and workspace tools. **Remind me to return** schedules a local notification with no draft content. It cannot submit a message or approve a request.

App lock is optional on iOS and Android 11 or later. It requests biometrics or device credentials on return. Save file edits before leaving an editor sheet. Notification previews and Live Activities have separate privacy controls.

## Host counters and Wake-on-LAN

Run `python3 tools/zedlink_manager.py configure-host` on an always-on gateway. The Linux memory percentage and one-minute load average are optional. Load average reflects queued and active work.

To wake another computer on the same LAN, enter its name and Ethernet address at the desktop prompt. Only one target is supported per gateway. Leave the name blank to turn off wake requests. A paired controller can confirm the wake action under **Machines**. The gateway sends a fixed UDP broadcast on port 9, limited to one per minute per running gateway. The client supplies only the configured target ID. A successful send reports packet transmission. Hardware, LAN broadcast support and host power settings determine whether the destination starts. A sleeping gateway cannot wake itself.
