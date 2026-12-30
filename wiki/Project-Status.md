# Project Status and Validation

[← Wiki home](README.md)

ZedLink is public development software. Shared protocol support does not prove that every browser, native app, route, or device behaves the same.

## Current client status

| Area | Status |
| --- | --- |
| Linux host and browser/PWA | Most complete path; authenticated gateway fixtures and isolated native Zed tests exist |
| Same-thread remote control | Demonstrated for explicitly exposed native Agent threads; Zed remains authoritative |
| iPhone Safari | A physical same-thread round trip over trusted Tailscale HTTPS has been recorded |
| iOS native app | [Build 27](iOS-Release-1.0.26.md) is available on internal TestFlight. Local and [CI](https://github.com/tjnull/zedlink/actions/runs/52554225671) simulator runs each passed 111 tests. Four signed products verified. External beta review of build 23 and physical integration checks remain pending. |
| Android native app | Source and development build metadata implemented; current terminal input/layout and speech fixes need fresh device validation |
| Background native notifications | APNs and optional Android FCM integration in source. Provider configuration and physical delivery remain unverified |
| Apple Watch | A dedicated summary companion is implemented and compiled; simulator embedding checks pass. Distribution and physical Watch synchronization remain pending. |
| App-store releases | No stable App Store or Play Store release documented |

## Host and automation roadmap

| Priority | Evidence and next check |
| --- | --- |
| [Windows host](Machines.md#windows-with-a-linux-gui-distribution) | The WSL launcher targets Linux Zed. [Native gateway tests](https://github.com/tjnull/zedlink/actions/runs/52230528724) passed on Windows Server 2025 and macOS 15 at `1a4b1a7`. Both jobs used an offline editor. Verify the full editor and a paired device on each platform. |
| [Remote projects and computers](Machines.md) | Two local gateway processes with simulated editors passed browser checks. Separate real Linux editors also passed behind one gateway. Verify two physical hosts, remote SSH, WSL and container projects, including reconnect and host isolation. |
| Background notifications | Register real APNs and FCM devices, put each app in the background, trigger an approval and a completed turn, then verify that each alert opens the correct thread once. |
| Release packages | The [source packaging script](Development.md#prepare-a-source-package) produced matching archives in a local test. Local test-key signing, upgrade, downgrade refusal and tamper detection passed. Production signing, recovery drills and release review remain open. |
| Scheduled agent execution | No scheduler ships today. Any schedule needs an explicit project, a live authorized session, duplicate-run protection and normal tool approvals. |
| Automatic updates | The opt-in [desktop watcher](Desktop-Host.md#signed-bundles-and-opt-in-updates) stages verified packages for the next launch. A local HTTPS feed passed. There is no published update feed. |

## Verified behavior

- explicit desktop exposure through `/remote-control`;
- same-thread browser prompting and streamed native transcript updates;
- authenticated pairing and persistent normal-browser authorization;
- same-request replay/deduplication and native cancellation in isolated fixtures;
- `/compact` through the native command path;
- live reasoning, tool activity, errors, and approvals in bounded snapshots;
- scoped project files, search, changes, terminals, tasks, and debugger bridge tests;
- configured ACP agent discovery and browser fixture coverage;
- local discovery across separate patched Zed processes, one-time registration, live removal and project exclusion with an unchanged gateway identity and an existing pairing
- opt-in first-message sharing of new native Agent and scripted ACP conversations with empty drafts kept private
- two windows in one patched Zed process with separate shared sessions, including closing and reopening one project while the other stays available
- two separate patched Zed processes started in reverse order with identical scripted ACP session IDs, project switching in paired Firefox, separate drafts and removed-target recovery
- per-device read status, alert muting, filtered history after unsharing, restart recovery, and exact browser alert routing across identical ACP thread IDs
- gateway enforcement of view-only devices and summary isolation across projects
- forced snapshot recovery across hidden activity and refusal to re-execute retired prompt IDs
- multiple named Zed targets without cross-target failover; and
- Web Push registration/service-worker behavior in deterministic tests.

The [December 27 walkthroughs](../assets/recordings/README.md) show a real Linux Zed 1.33.0 session, a phone-sized browser resuming it, and a separate child-agent history test with a scripted provider.

## Remaining release gates

- signed native app distribution;
- Android compilation and tests for the current source, and a signed iOS build connected to a live desktop;
- physical-device terminal, keyboard, dictation, camera, image annotation, and notification tests;
- APNs/FCM background delivery;
- a real external Codex or Claude Code end-to-end conversation for every advertised control;
- a physical test switching between two simultaneously running patched Zed instances;
- live certificate-renewal/reload validation near an actual renewal window;
- broader VPN/provider/browser/device coverage;
- complete rich tool and image-output parity; and
- Git history privacy cleanup and final public release audit.

## Deliberate boundaries

ZedLink does not include a generic remote shell, blanket mobile auto-approval, direct model credentials, automatic uncertain-send retries, public fallback routes, or access to unexposed projects and conversations.

## Interpreting test claims

- **Implemented** means source exists.
- **Compiled** means a relevant toolchain produced an artifact.
- **Tests passed** names the exact local or device checks that ran.
- **Device verified** requires the stated physical-device round trip.
- **Release ready** additionally requires signing, security/privacy review, documentation, and supported distribution.

See [Development and testing](Development.md) for reproducible commands and [Mobile apps](Mobile-Apps.md) for device reporting.
