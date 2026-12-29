# ZedLink Desktop

[Installation](Installation.md) · [Machines](Machines.md) · [Client API](Client-API.md)

## SSH workspaces

Use an existing desktop SSH configuration with host verification. These registrations use Zed’s SSH transport. The guest or container must already be running and reachable from the desktop. Only allow hosts you trust. These commands do not provision or start virtual machines, WSL distributions or containers.

```sh
python3 tools/desktop_host.py allow "Build VM" ssh-vm ssh://dev@build-vm:2222/work/app ssh://dev@build-vm:2222/work/docs
python3 tools/desktop_host.py allow "WSL workspace" ssh-wsl ssh://dev@wsl-dev/work/app
python3 tools/desktop_host.py allow "Container" ssh-container ssh://dev@container-host:2202/work/project
```

You can supply up to eight folders for one SSH user, host and port per registration. ZedLink gives each folder a separate handle so Zed can open a single-root workspace. Select that entry from Connections or browser Home. Verify trust in Zed, then explicitly expose the intended thread. SSH credentials stay on the desktop.

## Reopen authorized workspaces

On Linux or macOS, finish gateway configuration first. The host runs under your desktop account. For an independent editor profile, run the following once from the repository root. It changes the manager's selected Zed profile, creates a separate launcher, and leaves the installed stock editor alone. Configure your model and SSH credentials in the appropriate desktop profile. Existing conversations stay in their original profile.

```sh
python3 tools/desktop_host.py isolate
python3 tools/desktop_host.py open
```

The Linux launcher is **ZedLink Desktop** or `~/.local/bin/zedlink-desktop`. macOS uses an experimental local app launcher in `~/Applications`. To retain your existing ZedLink profile and conversations, skip isolation.

Register only workspaces that every paired **control** device should be allowed to open. Replace these examples with trusted paths. Verify container configuration before granting access. Opening a container can start developer-defined commands.

```sh
python3 tools/desktop_host.py allow "Notes" local "$HOME/projects/notes"
python3 tools/desktop_host.py allow "Build machine" ssh ssh://dev@build-host/work/notes
python3 tools/desktop_host.py allow "Sandbox" container "$HOME/projects/container-example"
python3 tools/desktop_host.py list
python3 tools/desktop_host.py serve
```

Select **Open on desktop** on browser Home or in the mobile connection. The list orders up to 64 registered destinations by the most recent request. Devices receive display names, types, request times and opaque IDs. They cannot supply launch arguments or paths. A launch request does not grant conversation access. Complete trust and sign-in prompts in Zed, register the project in Projects and Windows where needed, and explicitly share a thread. A closed Zed window cannot run turns. The [isolated SSH test](Machines.md#repeat-the-ssh-workspace-test-on-linux) passed with a Fedora container. Separate physical hosts and the Dev Container launch path still need testing.

## Keep the host available

Run these commands from a second terminal when needed.

| Command after `python3 tools/desktop_host.py` | Effect |
| --- | --- |
| `enable-login` / `disable-login` | Install or remove the next-login XDG autostart entry or macOS LaunchAgent. |
| `pause` / `resume` | Hide the launch list and pause automatic gateway recovery, or resume both. Existing gateway sessions stay active. |
| `remove UUID` | Revoke future opens for one saved destination. Stop sharing existing sessions separately. |

The running host checks for an unavailable gateway every 30 seconds. Pause it before intentionally stopping the gateway. Restart the host after changing profiles. PySide6 and a desktop tray are optional for the status menu. Quitting the host leaves the gateway and Zed running.

## Notifications

Enable notifications in the phone OS and app. Configure Apple Push using the desktop manager with a matching app topic and signing environment. For Android use a build with Firebase messaging configured and place its private service account JSON in `STATE/gateway/fcm-account.json` (owner only) or set `ZEDLINK_FCM_ACCOUNT_FILE` to an absolute private path for the gateway. Never include credentials in the package.

```sh
gateway/target/debug/zedlink-gateway check-fcm /absolute/path/to/state/gateway
```

Restart the gateway after provider changes. Check the paired device registration again, background the app and request a test. Verify a real completion and approval on the locked phone. Local signing, provider acceptance and phone display are separate checks.

## Signed bundles and opt-in updates

Use Python 3.11 or newer and OpenSSL 3. Keep a private Ed25519 signing key outside the checkout on the signing system. Distribute its public key independently. Use a separate feed per OS and architecture. For a standalone package, use a release editor or compile the test editor with embedded assets. The ordinary debug build reads files from the source checkout and cannot run on its own. Build from reviewed binaries, supplying `--editor` and `--gateway` to override the local debug paths. The example creates a local feed and installs a versioned copy. No upload is performed.

```sh
cargo build --locked --manifest-path zed-source/Cargo.toml -p zed -j 1 --features util/debug-embed
python3 tools/desktop_release.py build "$HOME/private-feed" 1 /private/signing.pem
python3 tools/desktop_release.py install "$HOME/zedlink-app" "$HOME/private-feed" /trusted/release.pub
python3 tools/desktop_release.py run "$HOME/zedlink-app" host serve
```

Run the watcher as a separate process for checks at startup and every six hours. Replace the local feed with your trusted HTTPS feed if available.

```sh
python3 tools/desktop_release.py watch "$HOME/zedlink-app" "$HOME/private-feed" /trusted/release.pub
```

The updater validates the signed manifest, platform, increasing serial and archive hash before switching the active version. It refuses redirects and downgrades. Use `run` on the next launch to pick up the update. Login entries and desktop shortcuts created with the installed host resolve the active version on launch. Keep the version used to create the shortcuts installed. Running processes and shortcuts created from a checkout stay on their existing build. Windows bundles use the [native PowerShell launcher](Machines.md#native-windows-build-status) in the version folder. Bundle signatures do not replace OS signing, notarization, release testing or license review.
