# Mobile Apps

[← Wiki home](README.md)

The SwiftUI and Jetpack Compose apps are native clients for the same ZedLink gateway. They do not contain an LLM runtime or model credentials.

The [UI assessment below](#ui-assessment-of-zed-mobile) compares ZedLink with another Zed Android companion. The source implementation status and remaining device gates are recorded beneath it.

## Release status

| Client | Install path | Current boundary |
| --- | --- | --- |
| Browser / PWA | Open the trusted HTTPS origin; optionally add it to the home screen | Most complete and easiest path |
| iOS | Build and sign locally with macOS and Xcode | [Simulator tests passed](https://github.com/tjnull/zedlink/actions/runs/49683131397) with demo UI fixtures. Physical-device coverage pending. |
| Android | Build a development APK with JDK 17, Android SDK, and Gradle | Source available; terminal and speech reports still need physical-device validation |

There is no documented stable App Store or Play Store release. Treat native packages as development builds.

The current iOS and Android source can display fenced Mermaid charts and layouts from an Agent reply through a bounded, paired-gateway PNG render request. Both keep the Mermaid source available to copy. This has passed a local gateway renderer test; the apps and an actual ACP conversation have not yet been checked on a phone with this change.

## Build iOS

You need macOS, Xcode, XcodeGen, a signing team, and a simulator or physical device. From the repository root:

```sh
bash tools/test_ios_local.sh build
```

Open the generated `ZedLink` project/scheme in Xcode, select your team and device, then build and run. Use a disposable Zed project and test pairing for UI tests. Do not point automated tests at an active personal conversation.

Before sharing a build, verify on a physical phone:

- pairing, reconnect, and route switching;
- transcript restoration and live updates;
- keyboard and safe-area layout in portrait and landscape;
- files, changes, terminal selection/creation/input, tasks, and debugger views;
- approvals, Stop, uncertain-delivery recovery, and stale request rejection;
- image selection/annotation, clipboard, dictation, and accessibility; and
- notification behavior while foregrounded, backgrounded, and terminated.

## Build Android

Use an existing JDK 17, Android SDK, and Gradle 8.10.2. Keep caches on disk outside the repository. From the repository root:

```sh
gradle -p android --no-daemon :app:testDebugUnitTest :app:assembleDebug :app:lintDebug
```

The debug APK is written to:

```text
android/app/build/outputs/apk/debug/app-debug.apk
```

Install it on a disposable test device:

```sh
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

Android rejects an update signed by a different key. Uninstalling clears app data and requires pairing again.

Every Android UI change must increment version/build metadata. When reporting a problem, copy **Settings → Help & about → Version, build, and interface revision**. The current source declares version **0.2.20 (22)** and interface revision **2026.12.13.1**. Local compilation and installation of this revision are pending.

## Monitoring multiple projects

Rebuild both the gateway and the patched editor. Install a fresh app build, then [share each disposable conversation](Configuration.md#monitor-two-local-projects-with-codex-acp). If the selected project goes offline, choose an available one explicitly. Pins and drafts follow the selected workspace and conversation.

On iOS the project menu above the search results filters the list without changing the conversation. The connection menu selects the destination for new sessions. Tap the online count to see each project's status and last sync. An offline selection leaves other reachable projects available. Finish a pending send or clear attachments before changing projects.

- **Latest activity** sorts by the last observed sharing or Agent event across projects.
- **Recently opened** orders available rows by your last visit on this device. The app remembers up to 100 gateway, project and conversation IDs with timestamps. An unshared thread can appear as a saved copy if cached in the selected project.
- **By project** and **By status** show collapsible sections. The **Updated** filter shows changes observed while you were away from a conversation.
- Search matches project, agent, title or thread ID. Identically named projects display part of their target ID to distinguish them.

For a device check, pair with an isolated gateway and open two disposable projects. Leave different unsent drafts in both. Start a harmless turn in one project and keep the other idle. Switch in both directions, verify the correct draft and approval indicator, deny a test permission once, then compare the reply on the phone with the same desktop conversation. Disconnect and reconnect mid-turn. Check that there is still one user entry. Stop sharing on the desktop, confirm the live row disappears, and re-share to check snapshot recovery. A cached iOS copy may remain labeled as saved.

If a send cannot be confirmed, check the desktop before clearing the pending receipt. Android stores the receipt identity before submitting. Returning to the conversation checks the original request on that instance. A recovered receipt has no retry payload after process termination. Local drafts are stored separately.

## Finding a session and copying a reply

In Sessions, use **Show all sessions** to clear a search and its activity filter together. The pin beside a recently opened session works the same way as the pin in the main list. To search the loaded messages on either phone, open **Session actions → Find in conversation**. After an assistant answer, **Copy reply** copies its Markdown to the phone clipboard and briefly shows **Copied**. Thinking stays in its own disclosure.

The November 30 test build passed 26 Android unit tests and 17 tests on an Android 16 emulator. The debug APK is version 0.2.18 (20), interface 2026.11.30.1. [Download the APK archive](https://github.com/tjnull/zedlink/actions/runs/46543950198/artifacts/15438063037) or [view the Android run](https://github.com/tjnull/zedlink/actions/runs/46543950198).

On an iPhone 16 Pro simulator running iOS 18.5, 40 unit tests and the Sessions UI test passed. The preview archive contains the light and dark screenshots and the Xcode result bundle. Physical iPhone installation requires a signed build. [iOS simulator run](https://github.com/tjnull/zedlink/actions/runs/46541898408) · [Download the previews](https://github.com/tjnull/zedlink/actions/runs/46541898408/artifacts/15436734521)

## Choosing a model and reasoning level on iPhone

Rebuild the iOS app and use a Zed build with the matching ZedLink patch. Open a shared conversation and tap the settings row above the message field. Tap the model to search by name or provider. After Zed confirms the selection, the available reasoning levels refresh. Tap a level to use it for the next turn. Pull down in Agent settings to refresh choices changed on the desktop.

The picker shows what the current agent advertises through [ACP session configuration](https://agentclientprotocol.com/protocol/v1/session-config-options). Some agents offer only a model, some offer separate reasoning levels, and others keep both controls in Zed. To use another agent, start a new session. For native Zed Agent threads the picker uses configured providers and the current model’s supported thinking levels.

Changes require a controlling device, an idle conversation and the desktop setting `zedlink.allow_agent_settings` enabled. Permission modes stay in Zed. If a choice changes while the picker is open, check the refreshed list before selecting again.

[View the iPhone simulator preview](../assets/screenshots/ios-model-settings-light.png) showing a sample ACP with High selected. The [manual iOS test run](https://github.com/tjnull/zedlink/actions/runs/49213192529) passed 44 unit tests and two UI tests, including a search and model change that revealed an additional reasoning level. The simulator used a disconnected fixture. A separate paired TLS test exercised a scripted ACP in real Zed. A physical iPhone round trip with a live provider remains open.

## Following an ACP turn

Both native clients have compact tool rows. Tap a row to read its output. The working indicator pulses during confirmed activity and becomes a static **Waiting for you** when Zed requests input or permission. Scroll back to read earlier messages, then tap **Review pending action** to return to the request. The pending card keeps the options supplied by desktop Zed.

For native Agent threads with pending edits, **Review edits** shows the file count and added and removed lines. With Git changes access enabled, it opens Changes, where the diff covers the working tree and may include other edits. **Keep all** and **Reject all** apply to the pending Agent edits. With Git changes access disabled, those decisions remain available in chat when the desktop permits them. External ACP agents manage their own configuration and can report tools and request permission through their exposed thread.

These are source changes for the next test build. The paired gateway and real Zed passed the scripted external ACP permission scenario locally. Reduced-motion behavior, scroll position, and physical-device approval still need native validation.

## Pairing

1. Keep patched Zed and the gateway running.
2. Connect the phone to the configured private route.
3. Verify the gateway HTTPS origin loads without a certificate warning.
4. Expose the intended conversation with `/remote-control` in desktop Zed.
5. In **Connections → Add**, scan or paste the pairing link.
6. Test HTTPS, compare the gateway identity, then pair and save.

Camera scanning must produce a reviewable connection draft before a network request. If scanning returns to Sessions, use **Paste pairing link**, record the app version, and include the exact route type in the issue.

## Workspace and terminal behavior

Both native apps expose capability-gated Files, Changes, Terminal, Tasks, Debug, and Activity views. Files are listed one entry per row and stay inside the exposed worktree.

The terminal selects or creates native Zed project terminals. Mobile input remains editable and visible before Return, then the authoritative Zed terminal refresh confirms delivery. Switch terminals by tapping the title. The native PTY is resized to the visible phone grid before subsequent commands so new directory listings fit the screen more naturally.

Terminal output is a bounded styled snapshot. Full-screen terminal applications, mouse input, exact cursor projection, and every custom font glyph are not established as fully supported.

## Dictation and clipboard

Dictation fills an editable draft and never sends automatically. Android provides the device speech popup and an explicit in-app path. Microphone permission alone does not guarantee that the installed speech service can record or transcribe; Android's global microphone control, speech-provider permission, language support, and provider health also matter.

An Android physical-device report of **unable to record audio** remains unresolved. Capture the exact popup text, Android version, device, speech provider, and app metadata. Test both the device popup and in-app option without exposing private transcript content.

Image paste and selection open an annotation review with freehand drawing, Undo, and Clear. Text clipboard actions show a preview. Neither path automatically submits content.

## Notifications and Apple Watch

iOS and Android local Agent alerts can cover approvals, request failures, observed native turn completion or cancellation, pending input, and context compaction while each app receives updates. Android source 0.2.17 (19) adds Mermaid diagram rendering for Agent Markdown, alongside adaptive Material 3 navigation, loaded-conversation search, and an unread count when following is paused. The installed apps require a new build to receive this update; device validation is pending. Apple Watch can mirror eligible iPhone notifications through the operating system.

To check mirroring:

1. enable ZedLink notifications on iPhone;
2. open **Settings → Notifications** in ZedLink and schedule the test notification;
3. lock the iPhone and keep the paired watch unlocked and on your wrist; and
4. check **Watch app → Notifications → ZedLink** if it remains on the phone.

The operating system chooses whether an alert appears on iPhone or Watch. ZedLink does not include a dedicated watch app. Local alerts require incoming updates. Background push is optional and needs separate provider configuration and physical validation.

### Optional background push

For iOS, sign the app with Push Notifications enabled for `dev.zedlink.app`. Set `ZEDLINK_APNS_KEY_FILE`, `ZEDLINK_APNS_TEAM_ID` and `ZEDLINK_APNS_KEY_ID` in the private gateway environment. Restrict the signing key to the owner. Restart the gateway, register under Notifications, and use the native push test on a physical phone. Verify both development and production separately.

### Review activity across projects

On iOS, choose **Activity** or tap the bell in Sessions. On Android, choose **Activity**. In a browser, open **Overview → Activity inbox**. Search by workspace, agent, session title or event. Open an event to read it or use **Mark all as read**. Events are shared through the paired gateway. Each paired device keeps its own read status and alert preferences.

**Alert preferences** lets you silence a workspace, an agent within a workspace, or a single session. Quiet hours use whole hours in UTC, can cross midnight and are off when both hours match. **Requests and failures only** suppresses routine completions, cancellations and stops. Muted events remain in the inbox. These preferences apply to gateway delivery. Older clients and local device features such as compaction reminders can behave differently. Failed attempts count provider errors for this device since the last gateway startup. A zero count does not confirm delivery.

On iOS, **Needs attention** shows current requests and failures from available shared workspaces. **Recent alerts** shows events recorded by the gateway for conversations still exposed. The gateway keeps up to 128 records for seven days. Alerts show a generic event description and routing identifiers. A tap opens the shared conversation after checking the gateway, workspace, editor instance, and session. Review permission requests in the app.

To check a signed build, pair the iPhone over the intended private route, open one disposable conversation in each of two workspaces, and enable **Settings → Notifications → Enable alerts**. Send **Send native push test**, lock the iPhone, and tap the test alert. Then trigger a turn completion and a permission or input request from the other workspace. Confirm one alert per event and that tapping opens the expected thread. Reconnect after an interval offline and check the inbox for missed alerts. Repeat with each configured ACP and record which events the agent actually reports to Zed. A test accepted by APNs is one step in this check.

For Android, the default build uses local notifications only. To build with Firebase Messaging, register the Android app in your own Firebase project. Provide the matching Firebase client configuration as the following Gradle properties in your private user Gradle settings outside this checkout.

| Property | Firebase client configuration |
| --- | --- |
| `zedlink.google_app_id` | Android app ID |
| `zedlink.google_api_key` | Android client API key |
| `zedlink.project_id` | Firebase project ID |
| `zedlink.gcm_defaultSenderId` | Sender ID or project number |

Set `ZEDLINK_FCM_ACCOUNT_FILE` in the gateway environment to a private mode-0600 service account JSON file outside the repository with permission to send FCM notifications for that project. Never package this file in the app. Restart the gateway. In the Firebase-enabled app, allow notifications and choose **Register push**. Registration is refreshed on reconnect. **Disable push** removes the registration from the current gateway. Disable push before removing the connection, or revoke the paired device on the gateway.

The Android gateway sends a generic notification through [FCM HTTP v1](https://firebase.google.com/docs/cloud-messaging/send/v1-api) with an opaque event ID. The app checks that ID against the current paired inbox before opening a session. Check a backgrounded phone for an approval alert and a completion alert. Open Sessions to review the request. Registration alone does not establish delivery. See [Firebase Android setup](https://firebase.google.com/docs/android/setup) and [FCM Android client guidance](https://firebase.google.com/docs/cloud-messaging/android/get-started).

### Find the right session

In New Session or New chat, choose the workspace before choosing the agent. Switching workspace changes the active workspace, even if you then cancel creation. The selected Zed instance supplies the available agents. Model and reasoning choices depend on what the agent reports and what desktop Zed allows. An unknown image or token limit means the agent did not report it.

Use the workspace overview to distinguish an offline editor from a live editor with no exposed sessions. Reopen the intended workspace in patched Zed and run `/remote-control` in the conversation if needed. A last-known entry can be stale. Wait for fresh workspace details before opening it. On iOS, archiving a session hides it locally. It stays shared in Zed, and it can reappear while running or waiting for attention.

Update the gateway, reload the browser and rebuild both native apps for the current controls. Android source is 0.2.22 (24), UI revision 2026.12.15.1. The gateway advertises `notifications.inbox` and `notifications.update` at `/v1/gateway`. A paired device is required to read or change the inbox.

## Device test report

Include:

- app version, build, and interface revision;
- phone model and OS version;
- gateway and patched-Zed revisions without private addresses;
- exact steps, expected result, and actual result;
- whether the same action works in the phone browser; and
- a redacted screenshot or exact error text.

Remove pairing codes, device tokens, private hostnames, IP addresses, certificate details, project names, and transcript content before posting.

## UI assessment of zed-mobile

Reviewed [piumalnipun9/zed-mobile at `5028e465`](https://github.com/piumalnipun9/zed-mobile/tree/5028e4652f2ff022b8bd12458020f7e5ed48f947) on 2026-10-30. Its [demo](https://github.com/piumalnipun9/zed-mobile/blob/5028e4652f2ff022b8bd12458020f7e5ed48f947/docs/demo.gif) and Compose source show a connected-desktop card, recent threads and project groups on one home screen, a prominent New thread action, and a compact chat with inline tool steps, plans, questions, and approval choices. An offscreen approval has a jump control. Changes has a dedicated file-review page. The demo and fixed-state screenshot tests show presentation; they do not prove a live Zed round trip. No source or artwork was copied.

The reference uses its own desktop fork and Android protocol. Its project catalog can open recently used projects and its Changes page can Keep/Reject edits. ZedLink has a different exposure policy and Git Stage/Unstage contract, so those operations cannot be imported as UI-only changes.

| Priority | ZedLink today | Proposed improvement | Required boundary |
| --- | --- | --- | --- |
| 1 | Android appends approvals and input requests after transcript entries; iOS shows them in separate stacks. | Place each pending decision beside its matching native tool or question entry. Add a compact **Review pending action** jump control when it is offscreen. | Fall back to a review section for paged-out entries. Preserve exact IDs/options, full decisive arguments, stale-state checks, and native permission behavior. Validate approval races and replay. |
| 2 | Sessions already has search, attention/running groups, and connection status; New session is a small toolbar `+`. | Add **Recent exposed sessions** and a clearly labeled **New session** action, including in the empty state. Show the selected gateway/target/project on each relevant row. | Recents are local display ordering only. Never reveal or open an unexposed project or thread. Keep creation capability-gated. |
| 3 | Changes is nested in Workspace, with bounded diff and Stage/Unstage. | Add a direct conversation shortcut to Changes and a clearer file list with line counts, per-file diff navigation, and truncated-diff labels. | Stage/Unstage must not be relabeled Keep/Reject. Native edit acceptance needs a separately verified, revision-guarded adapter path. |
| 4 | Agent/model settings are in session actions. The composer has limited space. | Show a compact, authoritative agent/model indicator near the composer that opens existing settings when supported. | Keep Send/Stop, attachments, and keyboard-safe layout usable at narrow widths. Do not infer provider health from Idle. |
| 5 | Both apps already pause auto-follow and offer Latest; iOS coalesces scroll updates. | Refine initial positioning and long-stream reading, then compare screenshots for empty, working, approval, question, offline, and long-content states. | Test real paged history and streaming, plus large text, VoiceOver/TalkBack, keyboard and landscape. Label all mock captures. |

Keep ZedLink's platform-native tabs/rail and its light/dark themes. The reference's drawer and mascot are not needed to gain its useful task flow. Keep profile-based HTTPS, pairing, and explicit thread exposure. A shared Kotlin UI rewrite would be separate work; these interaction improvements can be made in the existing SwiftUI and Compose clients.

### Implementation status, 2026-10-30

Both source clients now place root approvals and input requests beside their matching native transcript entries when the patched bridge supplies IDs. Older or paged-out entries use a review section. A pending-action jump control, recent exposed sessions, a labeled New Agent session action, direct Changes access, a file list, and an agent/model label are in source. iOS uses its existing diff file navigation; Android can select a file from the Changes list and shows additions/removals in the loaded diff. Counts describe only the loaded diff, which may be truncated. The session list still shows the selected gateway and target in its header; a per-row project label is not yet supported by the thread summary. A source audit restored the iOS Recently opened row's accessible thread identifier and added opt-in disposable-thread navigation checks for direct Changes and the recent row.

This source has not been compiled or exercised on a physical phone in the current environment. Permission races, replay, paged history, long streaming, accessibility, and home Wi-Fi routing remain to be validated under [TEST_PLAN.md](../docs/TEST_PLAN.md). Android source metadata is 0.2.17 (19), UI revision 2026.11.07.1. No hosted Actions were dispatched.

For the reported route failure with Tailscale connected, the owner initially observed browser/app failure on home Wi-Fi with earlier cellular success. Safari briefly said **“Server cannot be found”** for the same saved `/v1/gateway` URL on both home Wi-Fi and cellular. The saved hostname matches the workstation's current pairing address, and the workstation appears online in the iPhone Tailscale app. **Use Tailscale DNS settings** is enabled; home Wi-Fi DNS is Automatic, no separate DNS app/profile is reported, and iCloud Private Relay is off. Safari reached a certificate warning at the workstation's Tailscale IP and HTTPS port; the owner did not bypass it. That demonstrates private-route and TLS-port reachability for that test. The workstation reports MagicDNS enabled, and its Tailscale hostname matches the enabled route. After refreshing the iPhone's Tailscale DNS preference and tunnel, the normal hostname returned gateway JSON on cellular but still failed on home Wi-Fi. The later home Wi-Fi test below established a timeout by hostname and raw Tailscale IP. [Tailscale says MagicDNS resolves inside the client and bypasses router DNS rebinding filters](https://tailscale.com/docs/reference/faq/dns-rebinding). Do not save the raw IP as a profile or bypass its certificate warning.

The desktop **Review Devices** list is for existing credentials and revocation; **Open Browser QR** shows the current address, gateway identity, and one-time pairing code. The source Settings list is now paged and disambiguates same-name devices by ID suffix, pending a rebuilt patched Zed app. The workstation gateway and one patched Zed target were online at the later host check. Use **Connections → Check connection** on iPhone or **Connections → saved route → Check HTTPS and identity** on Android after hostname resolution works.

The later home Wi-Fi check (cellular off) showed timeout by both hostname and raw Tailscale IP. Host discovery ping to the iPhone worked, but WireGuard-level TSMP failed. A workstation Tailscale socket rebind restored TSMP. The failure had shifted from the earlier DNS symptom to an intermittent home Wi-Fi private path.
After the rebind, Safari loaded the `/v1/gateway` JSON and the native iOS app connected, but the app later dropped Offline and the WireGuard-level failure recurred while the gateway and patched Zed target stayed online. The owner switched the VMware guest from NAT to **Bridged**; its Ethernet address is now on the home LAN. The owner reported the gateway visible, the iOS connection **Live**, and the intended exposed native Agent conversation open with its latest desktop messages. The enabled Tailscale HTTPS route still passes trusted TLS and gateway identity checks. Sustained stability and a new same-thread Agent turn for this build remain unverified; the exact packet-loss mechanism was not isolated.

The iOS source now retries transient private-route failures while foregrounded, with bounded backoff; it does not switch endpoints or replay turns. This change is not in the installed app yet. A separate direct home-LAN profile is supported by the existing iOS and Android connection models, but the gateway still needs a LAN listener and a certificate trusted for a LAN hostname or IP. The current Tailscale certificate cannot validate an unrelated local address. Keep the Tailscale profile for away-from-home use and explicitly select the Local HTTPS profile at home after checking that both show the same gateway identity. No local HTTPS listener or phone trust has been configured yet. Do not save the raw Tailscale IP as an endpoint or bypass its certificate warning.
