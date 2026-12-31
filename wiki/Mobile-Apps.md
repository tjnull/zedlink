# Mobile Apps

[← Wiki home](README.md)

The SwiftUI and Jetpack Compose apps are native clients for the same ZedLink gateway. They do not contain an LLM runtime or model credentials.

The [UI assessment below](#ui-assessment-of-zed-mobile) compares ZedLink with another Zed Android companion. The source implementation status and remaining device gates are recorded beneath it.

## iOS 1.0.27 (28) workspace tools

These features require the updated iOS client. Desktop previews and quota reports also require the matching gateway. [Build 28 is on internal TestFlight](iOS-Release-1.0.27.md). Live device checks are pending.

### Find and follow work

Open **Home** from Sessions with the house button or ⌘K. Search for a project, machine, agent or conversation across the current connection and monitored machines. Search also matches terminals in the active project. Archived and removed conversations stay hidden.

- **Workspace terminals** opens a terminal full screen. Enable **Show live output** to sample up to three matches every five seconds while Home is active. Each sample shows the last three nonempty lines. Output may contain secrets. Leaving the foreground disables previews.
- **Model usage & hardware** shows the active conversation's reported token counts and capacity. Host counters require opt-in through `python3 tools/zedlink_manager.py configure-host`. The gateway host can differ from the inference machine. Provider limits appear only for fresh matching reports.
- **Coordinate agents** holds instructions and up to eight destinations in memory. Confirm a destination to prepare a draft. Review and send from that conversation, then return to Home for the next one. Existing drafts block insertion. Each destination keeps its normal approvals.
- Tap the speaker beside an assistant reply to read it aloud. Tap again to stop. Playback stops when the reply disappears or the app leaves the foreground.

### Share files and dictate drafts

Use the Share Sheet or **+ → Shared items** in a conversation. Review the content and remove secrets before sending. UTF-8 logs, configs and copyable text PDFs become excerpts of up to 2,800 UTF-8 bytes. The reader accepts files up to 12 MiB and checks up to 20 PDF pages. Scanned and encrypted PDFs need a separate text export. Unused drafts expire on the next inbox check after 24 hours.

Ask Siri to “Draft a message in ZedLink”. The authenticated shortcut accepts an optional destination label. Choose the actual conversation and review the message in Shared items when parked. The shortcut cannot send or approve work.

Enable **Share agent counts with Siri and widgets** in Settings. Ask Siri to “Check agent status in ZedLink” or add the **Agent status** widget. On compatible iOS 26 CarPlay systems, select the car in Settings → General → CarPlay and add the small widget. Only the latest running and attention counts and sample time are shared. The freshness window is 90 seconds. Widget refresh timing depends on iOS. This uses WidgetKit and Siri, with no dedicated in-car app.

The widget uses a dedicated device-only Keychain group for those counts. The app and Share extension use `group.dev.zedlink.app` for the inbox. See [iOS packaging](iOS-Packaging.md) for signing requirements.

### View a development page or virtual device

Start a publisher on the same Unix host as the gateway. Set `STATE` to the gateway's private directory containing `admin.sock`. Substitute the exposed project ID for `default`. Run only the command for the desired preview.

```sh
python3 tools/share_localhost.py http://localhost:3000/ --target default --state-dir "$STATE"
python3 tools/share_simulator.py ios "$SIMULATOR_UDID" --target default --state-dir "$STATE"
python3 tools/share_simulator.py android emulator-5554 --target default --state-dir "$STATE"
```

Select a shared conversation and open **Desktop previews** in Home or the conversation menu. Only explicitly published services appear. Pages containing a query or fragment stay out of discovery. Use `--interactive` for a trusted interactive page. Stop each publisher with Ctrl+C. An abrupt kill can leave a stale socket behind.

Virtual devices require Pillow, a loopback Appium server on port 4723 and a booted, disposable device. Use Xcode, simctl and the XCUITest driver on macOS for iOS, or adb and UiAutomator2 for Android. Leave Appium bound to 127.0.0.1. The first paired controller and conversation to open the device claim it until the publisher stops. Viewing is the default. **Adding `--control` allows taps and swipes across the entire virtual device.** Keep personal data and accounts off that device. Refresh before interacting with a frame older than 15 seconds. If a gesture times out, inspect the next frame before deciding whether to repeat it.

## Release status

| Client | Install path | Current boundary |
| --- | --- | --- |
| Browser / PWA | Open the trusted HTTPS origin; optionally add it to the home screen | Most complete and easiest path |
| iOS | Build and sign locally with macOS and Xcode. An [experimental xtool preview](#local-iphone-preview-with-xtool) is also available in source. | [Simulator tests passed](https://github.com/tjnull/zedlink/actions/runs/49683131397) with demo UI fixtures. Physical-device coverage pending. |
| Android | Build a development APK with JDK 17, Android SDK, and Gradle | Source available; terminal and speech reports still need physical-device validation |

There is no documented stable App Store or Play Store release. Treat native packages as development builds.

The current iOS and Android source can display fenced Mermaid charts and layouts from an Agent reply through a bounded, paired-gateway PNG render request. Both keep the Mermaid source available to copy. This has passed a local gateway renderer test; the apps and an actual ACP conversation have not yet been checked on a phone with this change.

## iOS 1.0.26 (27) internal TestFlight

This source update needs an iOS 17+ phone, a paired watchOS 10+ Watch for the companion, and Xcode with both platform SDKs. Enable the App Group `group.dev.zedlink.app` on the phone and Share extension provisioning profiles. Sign the app and its three embedded products. The earlier simulator result above covers a previous version.

[Build 27](iOS-Release-1.0.26.md) is available on internal TestFlight.
The local simulator and CI each passed 91 unit and 20 UI tests. The local
run skipped 11 paired-gateway tests. The signed IPA passed checks for all
four products. External testers still await Apple beta review of builds 23 and 27.

| Feature | How to try it |
| --- | --- |
| [Live Activities](#lock-screen-progress) | Choose **Follow on Lock Screen** in each running conversation. Each turn gets a number. Stop individual activities from the conversation or Settings. |
| Apple Watch | Install the companion and turn on **Settings → Notifications → Apple Watch → Share agent summary**. While the iPhone app is active and unlocked, the Watch receives the current workspace’s running and review counts and generic phases for followed turns. After 90 seconds without a refresh, it shows **Last known**. Review approvals on the phone. |
| Share Sheet | Share one photo, HTTP(S) link, or up to 3,000 UTF-8 bytes of text to ZedLink. Choose **Save to shared items**. In a conversation choose **+ → Shared items → Add to draft**. Review before sending. Manage unused items in Settings. The local inbox holds up to 12 items and removes expired entries when next checked after 24 hours. |
| Hardware benchmarks | On the desktop run `python3 tools/zedlink_manager.py configure-host` and opt into benchmark counters. Open **Benchmarks** on a paired device with full project access. CPU, RAM, swap and available Linux GPU counters describe the gateway machine. A remote inference server can have different utilization. Results include sampled peaks and average CPU in CSV and JSON when available. |
| Remote workspaces | Use the [desktop allowlist](Desktop-Host.md#ssh-workspaces) to register SSH workspaces in containers, VMs or WSL. |

## iOS 1.0.25 (26) local candidate

The changes below are in source. This build still needs Xcode and a physical device check.

| Where | What to try |
| --- | --- |
| Sessions → Dashboard | Review machines you opted in to monitor. Search projects and agents, check response times and open an exposed session. |
| Message queue | Choose **Run next** to prioritize your follow-up. **Move to draft** asks Zed to remove a waiting message and restores the full text after confirmation. Edit it and send again when ready. |
| Composer | Choose **Image from Files**, drop one image, or paste a screenshot. Review the image before adding it to a message. |
| Terminal | Start in Draft mode. Open the input modes menu for Direct keys or Hidden input. Search the loaded output or switch between open terminal tabs. |
| Activity → Alert preferences | Pause alerts for 15 minutes, one hour or eight hours, then tap Save. Paused requests remain in Activity. |
| Settings → Notifications | Run a delayed push test and lock the phone. Check delivery history after returning. Apple acceptance and a device receipt are separate observations. |
| Settings → Verify agent approvals | Require local authentication before granting a permission. Rejections stay available. |
| Benchmarks | Verify the selected model in desktop Zed. Compare elapsed times and pass counts, add an exact-answer test, or share JSON and CSV text. Enable saved history for future runs on this workspace. |
| Home Screen and Shortcuts | Add the medium ZedLink widget or use the Sessions and Activity shortcuts. Navigation never sends a prompt or authorizes a tool. |

Queue editing requires an empty composer and a recent text-only message sent from this device on the current connection. Changing the queue never stops the active turn. A moved message loses its queue position. Uncertain delivery is tracked separately for each conversation.

Direct keys send input immediately. Use Draft for paste and review. Hidden input masks text on the phone only. Use it only when the remote program has disabled echo. Saved terminal commands stay in memory and clear on reconnect.

The updated gateway enables streamed terminal snapshots and alert snoozing. Older gateways use periodic terminal reads and hide snooze. The gateway still needs Apple Push configuration for background delivery.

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

### Local iPhone preview with xtool

The experimental SwiftPM configuration in `ios/` builds the same SwiftUI sources under a separate **ZedLink Local** identity. It has not been compiled or signed here. The [Linux setup guide](https://xtool.sh/documentation/xtool/installation-linux/) covers Swift, usbmuxd, an iOS SDK derived from Apple's Xcode download, and Apple signing. A trusted physical iPhone must be reachable over USB. If Linux runs in a VM, pass the device through to the guest.

With those prerequisites already configured, the intended [xtool device workflow](https://xtool.sh/tutorials/xtool/first-app/) from the repository root is

```sh
cd ios
xtool dev
```

Launch **ZedLink Local** on the phone. The debug configuration opens a labeled Sessions demo with sample data. Check Current, Running, Shared, project filtering, text size and light/dark appearance. Open **Update the project documentation** to try the composer, photo review and removal in an offline sample conversation. Sending, session creation and pairing are disabled in the preview. To test the gateway, set `ZedLinkSessionPreview` to false in `ios/Local-Info.plist`, rebuild, relaunch and pair this separate install against a disposable workspace. The local build omits the APNs entitlement. Use the Xcode project for notification provisioning and XCTest.

Repeat `xtool dev` and relaunch after edits. This workflow provides no live SwiftUI canvas or automatic screen feed to the assistant. Use device screenshots for visual review. No hosted runner is involved.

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

Every Android UI change must increment version/build metadata. When reporting a problem, copy **Settings → Help & about → Version, build, and interface revision**. The current source declares version **0.2.25 (27)** and interface revision **2026.12.27.3**. Local compilation and installation of this revision are pending.

## iPhone Duo and resizable windows

Build the iPhone target with the iOS 27.1 SDK or newer for both displays. The minimum deployment target remains iOS 17. See [Apple’s iPhone Duo preparation guide](https://developer.apple.com/iphone-duo/prepare/). A narrow window shows one conversation. A wide conversation can show the project's Current and Shared sessions alongside the chat. The sidebar collapses in compact height and with accessibility text sizes.

For a local test, use a disposable simulator in Xcode and run the session preview tests. Fold, unfold and rotate while editing a draft and reviewing a photo. Check the active conversation, input focus, toolbar, tab bar, keyboard, send button and any pending approval. Rotation tests alone do not validate the fold transition. Device testing is pending.

## Finding current sessions

Both phones start on **Current**. A conversation must be shared and either selected in its desktop Agent panel, working, waiting for approval or waiting for input. Pending requests and running work appear first in the default ordering. An idle conversation selected on the desktop says **Selected in Zed**. An old failure, a pin or a previous visit alone does not make a session current.

- **Running** narrows the list to work in progress, including retries and context compaction. Pending decisions stay in **Current** and **More → Needs attention**.
- **Shared** includes other idle conversations exposed for remote access. Older editors without the desktop selection field require this view to find idle sessions.
- **More** includes pins, requests or failures, Archived and Removed. iOS also has **Saved copies** for offline reading.

### Swipe actions on iPhone and Android

Swipe right on a session to **Archive** it on this device. Use **More → Archived** and swipe right again to **Restore**. Archived sessions leave Current and Shared. Active work can still appear in Running and Needs attention.

Swipe left to **Delete** and confirm. This removes the local draft, pin and any saved iPhone transcript. Resolve a pending send first. If the desktop session is still shared, use **More → Removed → Restore** to show it again. Deleted drafts cannot be recovered. You can also long-press a row on iPhone or use the row menu on Android.

Neither action stops, unshares or deletes the desktop conversation. The device keeps the session ID to filter future refreshes. Gateway alert preferences are separate. Mute the session if you also want to stop alerts.

To create a session, tap the **square and pencil** in Sessions on iOS or **+** on Android. Select a workspace and agent, optionally add a title and choose **Create**. The action requires a connected device with control access and session creation enabled. The updated editor opens the same thread in that workspace's Agent panel. Replaying the request leaves later desktop selections alone. Reopen the updated patched editor and restart the updated gateway when safe, then install the new clients. Already running processes and installed apps keep their previous behavior until updated.

With multiple projects, tap **Switch** beside the project name in **New Session**. Search by project name or ID. Available projects appear first with counts when known. The checkmark shows the current destination. Offline and stale entries cannot be selected. Choosing a project changes the active workspace immediately and reloads its agents. Your optional title stays in the form. Check the project and agent before tapping **Create**. Cancel closes the form and leaves the chosen workspace active.

## Connections on iPhone

In the updated iOS source, **Connections** shows the current computer once, with its status, route and HTTPS address. Tap its name to read or copy the full address, reconnect or edit the profile. Use **+** to add another address. Under **Other connections**, tap a name to inspect that route or **Connect** to switch.

**Check connection** opens a five-step report for HTTPS, gateway identity, device authorization, desktop Zed and shared sessions. A failed step stops the check. The remaining steps show **Skipped**. The timestamp belongs to the last manual check. A route name such as Tailscale identifies the saved configuration. Check the VPN app itself for tunnel status.

Select an available project under **Workspaces**. Expand **Shared sessions** to see the selected workspace's exposed conversations. When disconnected, a list from the last successful check is labeled with its check time.

## Monitoring multiple projects

Rebuild both the gateway and the patched editor. Install a fresh app build, then [share each disposable conversation](Configuration.md#monitor-two-local-projects-with-codex-acp). If the selected project goes offline, choose an available one explicitly. Pins and drafts follow the selected workspace and conversation.

On iOS tap the **folder** beside the connection status to filter by project. Open the workspace name to switch destinations or choose **Workspace overview** for each project's status and last sync. The magnifying glass opens search. The sliders open more filters, sorting and compact rows. **Activity** has pending decisions and recent alerts. Sessions updates automatically while connected. Pull down to check immediately. An offline selection leaves other reachable projects available. Finish a pending send or clear attachments before changing projects.

- **Latest activity** sorts by the last observed sharing or Agent event across projects.
- **Recently opened** orders available rows by your last visit on this device. The app remembers up to 100 gateway, project and conversation IDs with timestamps. Previously unopened sessions remain visible after the visited ones within each priority group.
- **By project** and **By status** show collapsible sections. The **Updated** filter shows changes observed while you were away from a conversation.
- Search matches project, agent, title or thread ID. Identically named projects display part of their target ID to distinguish them.

For a device check, pair with an isolated gateway and open two disposable projects. Leave different unsent drafts in both. Start a harmless turn in one project and keep the other idle. Switch in both directions, verify the correct draft and approval indicator, deny a test permission once, then compare the reply on the phone with the same desktop conversation. Disconnect and reconnect mid-turn. Check that there is still one user entry. Stop sharing on the desktop, confirm the live row disappears, and re-share to check snapshot recovery. A cached iOS copy may remain labeled as saved.

If a send cannot be confirmed, check the desktop before clearing the pending receipt. Android stores the receipt identity before submitting. Returning to the conversation checks the original request on that instance. A recovered receipt has no retry payload after process termination. Local drafts are stored separately.

## Workspace and conversation shortcuts

On iOS, tap **+** and open the project picker. Search by name or project ID, then tap the star to favorite a workspace. The current workspace menu also has a favorite action. The Sessions screen shows available favorites and recent destinations below the workspace name. Selecting a destination uses the existing connection and session selection flow. Favorites and the last eight projects are saved locally per gateway.

Use **Settings → Diagnostics** to check the selected route, the gateway identity and response time, desktop workspace availability, and the conversation event stream. Checks repeat every 12 seconds while the view is active. A reachable HTTPS endpoint alone cannot identify which tunnel carried the traffic. Check the system VPN app if the route is unclear.

In chat, tap the changes icon for the project diff. **Errors** cycles through failed tool calls in loaded history. Load earlier messages to include older failures. The outstanding review button jumps to approval or input cards. Review each decision explicitly in the conversation.

## Viewing a desktop localhost page

A phone on another network can view a read-only desktop browser snapshot over its existing paired HTTPS route. The phone still needs to reach the gateway. Keep the development server bound to loopback. Only share trusted test pages without secrets. The desktop browser runs their scripts in a fresh profile and may load their external resources.

1. Run the updated gateway and open a shared thread with a controlling device. Project context access must be enabled in Zed. Check **Settings → Diagnostics** for **Desktop page previews** and **Project ID**.
2. Start the development site on the workstation. From the ZedLink repository on that machine, share the exact URL in your conversation. For example, for project ID `default` run

   ```sh
   python3 tools/share_localhost.py --target default http://localhost:3000/
   ```

   The helper uses installed Firefox, geckodriver, Selenium and Pillow. For a single configured project, omit `--target`. If needed, add `--state-dir /path/to/private/gateway/state`. The default is `~/.local/state/zedlink`. Run one helper per page.
3. In the iOS or Android session, tap **Preview desktop page** underneath the link. Pinch to zoom. **Refresh** captures the current browser view, including hot reload changes. For static pages without hot reload, restart the helper to reload the site. The screenshot covers up to the first 3600 pixels. Forms and links inside the snapshot are inactive.
4. Press **Ctrl+C** on the workstation to stop new captures. Previously displayed or saved images may remain on devices.

Read-only sharing applies to **all controlling devices with an exposed conversation in that project**. It does not publish a port, forward cookies from your regular browser or allow devices to navigate the page. Use the same scheme, host, port, path, query and fragment. Supported hosts are `localhost`, `127.0.0.1` and `[::1]`. HTTPS needs a trusted certificate. If a page redirects, share its final local address and use that link in chat.

### Interactive preview

On the updated iPhone app or gateway web client, open a localhost link using **Preview**. For interaction, explicitly start the desktop publisher in interactive mode with a trusted, disposable development site.

```sh
python3 tools/share_localhost.py --interactive --target default http://localhost:3000/
```

Replace the target and URL with the project ID and exact link. The first paired controller to request the page binds this browser to that device and exposed thread. Stop with Ctrl+C and restart to change users or threads. This grants access to the **whole development origin**, including same-origin pages reached through links and forms. Submissions can change data. Use test values only. Avoid secrets and services with access to production.

Use **Back**, **Home**, **Up**, **Down** and the visible controls below the image. Apply each field individually before submitting. **Refresh** reads the current browser view without resubmitting. If an action is unconfirmed, check the page before trying it again. Controls cover visible same-origin links, buttons, text inputs and single-choice selects. Password fields, uploads, pop-ups and cross-origin flows are unsupported. Android uses the read-only publisher.

## Sending a photo on iPhone

Copy a screenshot, press and hold in the message field, then choose **Paste**. You can also use **+ → Paste image from phone** or the **photo** icon. Draw on the review if needed and tap **Attach**. Tap a thumbnail to edit it, or **×** to remove it. The up arrow sends the draft. You can add a caption before sending.

- A photo alone requires the updated desktop Zed patch. An older editor or a draft with project files needs a message. Check **Settings → Diagnostics → Photos without a caption**.
- If attachments are unavailable, check the desktop ZedLink setting `allow_attachments`, device access and the selected model’s image support. Switch to an image-capable model before sending.
- The app prepares JPEGs up to 1600 pixels on the long edge and 1 MiB each. Up to eight attachments share a 2 MiB request limit including base64 and request fields. Send fewer photos together if prompted.
- If delivery is uncertain, check the same conversation on the desktop before attempting a new send.

## Viewing images from a conversation

Tap a thumbnail under a message to open it full screen. **Conversation images** collects images from the loaded messages, including agent and tool output. When an agent saves an image in the project, ask it to link the PNG, JPEG or WebP with a path relative to the project root. Linked files require project context on desktop Zed. Hidden, ignored and outside-project files remain private. A linked file shows the current version on disk.

Tap a project-relative Markdown link to open a visible image or read a text file within the paired project. HTML files open as source. Use the localhost publisher for a running page. A link to an ignored folder such as this repository’s original docs preview directory stays inaccessible. For the Connections mockups, open **Workspace → Files → assets → screenshots** and select the dark or light iOS Connections PNG.

## Returning to a draft on iPhone

Switch conversations or projects on the same saved connection. **Current** includes live, unarchived sessions marked **Draft with attachments**. Reopen the session to continue. Photos and project file selections stay in memory for that Zed window and thread. The app keeps up to 16 MiB of draft photos across sessions. Disconnecting, changing profiles, quitting the app or restarting the Zed window can discard those attachments. Text drafts stay on the phone until cleared or the saved connection is removed.

## Reviewing follow-ups and delivery on iPhone

**Return** adds a line. While the agent is busy, tap **Queue** to send a follow-up. The keyboard stays open so you can write another after Zed acknowledges the first. The separate red **Stop** control cancels the active turn.

Tap **Manage** beside the queue to see **Up next**. Choose **Run next** on a later follow-up to put it first. This leaves the current turn running. External ACP agents receive the follow-up after the turn finishes. Outstanding approval requests still need a decision. Reordering needs the updated gateway and Zed patch. You can move a message ahead of your own waiting messages only. Desktop, other-device and steering entries keep their priority.

**Remove** applies to one follow-up sent by this device. **Clear all queued messages** needs desktop permission and a separate confirmation. It includes messages from other devices. If the queue changes while you review it, check the updated order before trying again.

If a reply gets lost, return to **Sessions** and tap **Review delivery**. The app checks the original request with Zed when it reconnects. **Check status** only reads the receipt. **Retry same request** needs the original in-memory message, pairing and live session. **Clear** forgets the local delivery record. Check the desktop conversation before clearing or submitting the message again.

## Finding a session and copying a reply

When a search has no matches, use **Show shared sessions** to clear it and return to the shared list. To search the loaded messages on either phone, open **Session actions → Find in conversation**. After an assistant answer, **Copy reply** copies its Markdown to the phone clipboard and briefly shows **Copied**. Thinking stays in its own disclosure.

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

## Desktop identity and settings

Updated Zed windows report their short computer name and OS over the paired connection. Sessions, Connections, Settings and the gateway identify the computer running the Zed editor. A remote project can run elsewhere. A Windows desktop running native Zed reports Windows even when its gateway is in WSL. Zed running inside Linux reports Linux. Older bridges may supply only the saved connection name.

Settings groups the current connection, appearance, notifications, device locking, a terminal font preview and connection diagnostics. The OLED option uses the existing dark theme preference.

## Benchmarks on iPhone

1. Open an idle, shared conversation in a disposable project with a local model configured in Zed or its ACP. Leave the draft and queue empty.
2. Select **Benchmarks** after **Activity**, either in the tab bar or by scrolling the workspace tabs. Check the desktop, conversation, model and harness. **Agent settings** opens the selectors offered by this session. An ACP can keep its provider private, so verify the actual local endpoint on the desktop.
3. Choose a test. **Model** checks exact arithmetic with no observed tools. **Harness** also asks for one directory listing. **Skill** requests the installed skill name you enter. Choose a trusted skill appropriate for the task. **Multi-agent** requests two child agents, each with a different calculation.
4. Review the exact message and confirm once. This sends a real turn to the selected session. Resolve ordinary approval requests in Sessions. **End measurement** leaves desktop work running.
5. Compare elapsed time, first observed reply, tools and new child agents across runs. Times include requests, agent work, approvals and refresh delays. These are small integration checks. They cannot measure raw inference throughput or overall model quality. Repeating in the same chat can change results because earlier answers are in context.

The app checks the final answer and available tool or child-session evidence. A correct answer without enough evidence shows **Setup unverified**. Hidden tool details, a different tool name or an ACP without child-session reporting can cause this result. Overlapping user turns invalidate a run. The last 20 results stay in memory for this session. Changing sessions or disconnecting clears them.

## Workspace and terminal behavior

Both native apps expose capability-gated Files, Changes, Terminal, Tasks, Debug, and Activity views. Files are listed one entry per row and stay inside the exposed worktree.

The terminal selects or creates native Zed project terminals. Switch terminals by tapping the title. The native PTY is resized to the visible phone grid before subsequent commands so new directory listings fit the screen more naturally.

On iPhone the draft sits directly above the keyboard. Open **Keys** for Tab, arrows, Escape, Ctrl C and Type only. Hide the keyboard to restore extra controls on a compact landscape screen. The text size and wrap options are shared with Settings.

In the updated iOS terminal, the bright cursor and separate draft show the exact text waiting to be sent. Return inserts a line break. **Run** submits the draft with Return. **Enter** sends an empty Return. **Type only** sends the draft without adding Return, and **Tab** sends it with a completion request. A pasted line break or control sequence prompts for confirmation. Arrow keys, Escape and Ctrl C go directly to the selected terminal and leave your unsent draft in place.

Use the menu beside the terminal name to adjust text size and line wrapping. A draft stays in memory for that terminal until sent, cleared or disconnected. If delivery is uncertain, inspect the terminal before retrying. Commands can execute even when the acknowledgement fails to reach your phone.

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

The operating system chooses whether an alert appears on iPhone or Watch. The
1.0.26 candidate also includes the optional summary companion described above;
its device synchronization remains unverified. Local alerts require incoming
updates. Background push is optional and needs separate provider configuration
and physical validation.

### Optional background push

For iPhone alerts outside the app, the desktop gateway uses Apple Push Notification service (APNs). The gateway, Zed window and shared session must remain available. Local tests alone cannot verify background delivery.

#### Automated iPhone push test

Use a manager-operated gateway with a working private HTTPS profile. The test uses the current registration and sends one generic notification. It does not run a model or act on a Zed thread. No public listener or hosted build is needed.

1. In Apple Developer, [enable Push Notifications](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns) on the phone App ID. Use a bundle ID your team controls. The default is `dev.zedlink.app`. Provision `group.<bundle-id>` for the app and its `.share` extension. A team Account Holder or Admin can [create an APNs key](https://developer.apple.com/help/account/keys/create-a-private-key). For this Debug test, select Sandbox and restrict the key to the phone topic where available. Save the downloaded `.p8` securely outside the checkout on the gateway workstation. Keep a private backup. The Mac installer needs only the Team ID, bundle ID and device UDID.
2. On the Mac, sign into Xcode, install the iOS and watchOS SDKs and XcodeGen, and connect a trusted iPhone with Developer Mode enabled. Get its UDID from Xcode’s Devices and Simulators window. Run the following from the checkout or the unpacked Mac test kit. Replace the quoted values in both commands.

```sh
python3 tools/apns_install.py --team "YOUR_TEAM_ID" --udid "IPHONE_UDID" --topic "YOUR_BUNDLE_ID"
```

The installer stages a temporary copy in the Mac user cache, applies the bundle prefix and App Group, generates the project, and builds Debug with Xcode automatic signing. Xcode can register the device and update provisioning on your team. The installer checks the embedded products, code signatures and signed development entitlement before installing and launching the app. This replaces any installed copy with the same bundle ID. Resolve any Apple account or capability errors in Xcode. The Linux preview lacks the entitlement.

3. On the gateway workstation, run this from the repository root in a private terminal. Use a permanent absolute key path. Omit `--pair` if already paired. If your Apple filename differs from `AuthKey_KEYID.p8`, supply `--key-id` or answer the prompt.

```sh
python3 tools/apns.py setup --team "YOUR_TEAM_ID" --key "/private/path/AuthKey_KEYID.p8" --topic "YOUR_BUNDLE_ID" --pair
```

Setup sets the selected key to mode 0600 in place, builds the gateway offline with one worker, checks local signing, saves the path and IDs, and restarts the managed gateway. Restart briefly interrupts connections and clears activity subscriptions. The optional QR replaces any pending pairing challenge. Use **Scan workstation QR** in ZedLink and verify the address and gateway identity. Avoid saving the terminal output. With `--setup-only`, setup stops before the test. Running setup without signing arguments reuses saved settings. For an externally managed service use the manual environment below and restart through its service manager.

4. Keep the test gateway selected. In the iPhone app open **Settings → Notifications → Enable alerts**, accept iOS permission and retry registration if needed. Select the intended pairing number in the terminal. Lock the phone immediately, wait ten seconds and tap the notification. Unlock ZedLink with its private route available. Leave the phone’s own test button alone during this run. A second test replaces the previous result after the send completes.
5. The terminal reports Apple acceptance and the matching tap separately. A timeout leaves the tap unconfirmed. Check the selected gateway, Focus and Watch routing. The receipt expires five minutes after scheduling. A tap can also come from Notification Center, so verify the Lock Screen visually. Then use an explicitly shared disposable native thread. Trigger a permission request, review and deny it once, and confirm a single completion alert when the turn finishes. Verify that each alert opens that same thread.

To check the configuration without sending, or repeat only the test, run the desired command.

```sh
python3 tools/apns.py doctor
python3 tools/apns.py test
```

`test` defaults to sandbox. Use `--environment production` only with a production signed app and matching APNs key. The gateway loads a single provider key at a time. `--device` accepts the pairing UUID shown in the picker, which is different from the iPhone UDID. `--timeout` sets each wait to 30–300 seconds, default 180. The tool never retries a notification automatically.

#### Manual setup and web alternative

1. Sign the iOS app with [Push Notifications enabled for its App ID](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns). The default app ID is `dev.zedlink.app`. Match the build's `APNS_ENVIRONMENT` to the signing profile. Development uses the sandbox, and production uses the production provider. A simulator preview or unsigned build cannot verify the signed phone configuration.
2. Keep the Apple APNs signing key outside the checkout on the workstation. Restrict the file to the owner with mode 0600. Never paste the key contents into a command or chat.
3. From the project root, use the updated gateway and run these commands. The setup asks for the absolute path to the .p8 file, Apple team ID, key ID and signed bundle ID.

```bash
python3 tools/zedlink_manager.py configure-apns
python3 tools/zedlink_manager.py check-apns
python3 tools/zedlink_manager.py restart-gateway-detached
```

The manager stores the file path and identifiers in the private state directory's `apns.json`. The signing check runs locally without contacting Apple. Restart briefly interrupts phone connections. For service-managed deployments, the existing environment takes precedence when `ZEDLINK_APNS_KEY_FILE` is set. Set `ZEDLINK_APNS_TEAM_ID`, `ZEDLINK_APNS_KEY_ID` and optionally `ZEDLINK_APNS_TOPIC` in that same service environment.

4. In **Settings → Notifications**, allow notifications, retry registration, and choose **Test background alerts in 10 seconds**. Lock the phone. Reopen Settings to check whether Apple accepted the test. Check iOS Lock Screen, banner, Focus and Watch settings if it did not appear. Verify a real completion and an approval separately.

Without an Apple signing key, you can use [Home Screen web push](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers). Open the gateway in Safari, choose **Share → Add to Home Screen**, launch from that icon, pair the web app and select **Web alerts → Enable notifications**. Choose **Test in 10 seconds** and lock the phone. The gateway handles the countdown. Reopen Web alerts to see whether the push service accepted the test. Alerts open the Home Screen web app. This requires trusted HTTPS and separate browser permission.

### Lock Screen progress

Generate the iOS project from `ios/project.yml` and sign both the app and its embedded **ZedLinkActivity** widget. If you change the app bundle ID, update the extension ID to use that prefix followed by `.activity`. The xtool demo excludes the widget.

With Live Activities allowed in iPhone Settings, open a running conversation with a confirmed turn ID, tap the conversation menu and choose **Follow on Lock Screen**. **Stop following agent** ends tracking and leaves the desktop turn running. The Lock Screen shows generic phases and time since you started following. It never offers approval actions. Follow up to four turns per phone. Background tracking of multiple turns requires the updated gateway. The number visible at once depends on iOS.

With Apple Push registered, the gateway uses the separate [ActivityKit push token](https://developer.apple.com/documentation/ActivityKit/starting-and-updating-live-activities-with-activitykit-push-notifications) to update or end the activity while ZedLink is suspended. Otherwise updates require the foreground app. The display marks old status stale after three minutes. A gateway restart clears the subscription. Stop and start following again to register it. Physical delivery still needs validation on a signed iPhone.

### Review activity across projects

The iOS Activity overview shows running sessions, attention requests, unread alerts and seven days of available inbox events. The chart only includes retained alerts. Workspace Activity shows session entries, queue size, pending approvals, context use when reported and child agents. Debug shows the adapter, launch configurations, active and terminated sessions, thread IDs, execution state and pause count. While Debug is visible and the app is active, supported session data refreshes every five seconds.

On iOS, choose **Activity** or tap the bell in Sessions. On Android, choose **Activity**. In a browser, open **Overview → Activity inbox**. Search by workspace, agent, session title or event. Open an event to read it or use **Mark all as read**. Events are shared through the paired gateway. Each paired device keeps its own read status and alert preferences.

**Alert preferences** lets you silence a workspace, an agent within a workspace, or a single session. Quiet hours use whole hours in UTC, can cross midnight and are off when both hours match. **Requests and failures only** suppresses routine completions, cancellations and stops. Muted events remain in the inbox. These preferences apply to gateway delivery. Older clients and local device features such as compaction reminders can behave differently. Failed attempts count provider errors for this device since the last gateway startup. A zero count does not confirm delivery.

On iOS, **Needs attention** shows current requests and failures from available shared workspaces. **Recent alerts** shows events recorded by the gateway for conversations still exposed. The gateway keeps up to 128 records for seven days. Alerts show a generic event description and routing identifiers. A tap opens the shared conversation after checking the gateway, workspace, editor instance, and session. Review permission requests in the app.

To check a signed build, pair the iPhone over the intended private route, open one disposable conversation in each of two workspaces, and enable **Settings → Notifications → Enable alerts**. Choose **Test background alerts in 10 seconds**, lock the iPhone, and tap the test alert. Then trigger a turn completion and a permission or input request from the other workspace. Confirm one alert per event and that tapping opens the expected thread. Reconnect after an interval offline and check the inbox for missed alerts. Repeat with each configured ACP and record which events the agent actually reports to Zed. A test accepted by APNs is one step in this check.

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

Update the gateway, reload the browser and rebuild both native apps for the current controls. See the Android build section for the current interface revision. The gateway advertises `notifications.inbox` and `notifications.update` at `/v1/gateway`. A paired device is required to read or change the inbox.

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

This source has not been compiled or exercised on a physical phone in the current environment. Permission races, replay, paged history, long streaming, accessibility, and home Wi-Fi routing remain to be validated under [the release checklist](Project-Status.md#remaining-release-gates). Android source metadata is 0.2.17 (19), UI revision 2026.11.07.1. No hosted Actions were dispatched.

For the reported route failure with Tailscale connected, the owner initially observed browser/app failure on home Wi-Fi with earlier cellular success. Safari briefly said **“Server cannot be found”** for the same saved `/v1/gateway` URL on both home Wi-Fi and cellular. The saved hostname matches the workstation's current pairing address, and the workstation appears online in the iPhone Tailscale app. **Use Tailscale DNS settings** is enabled; home Wi-Fi DNS is Automatic, no separate DNS app/profile is reported, and iCloud Private Relay is off. Safari reached a certificate warning at the workstation's Tailscale IP and HTTPS port; the owner did not bypass it. That demonstrates private-route and TLS-port reachability for that test. The workstation reports MagicDNS enabled, and its Tailscale hostname matches the enabled route. After refreshing the iPhone's Tailscale DNS preference and tunnel, the normal hostname returned gateway JSON on cellular but still failed on home Wi-Fi. The later home Wi-Fi test below established a timeout by hostname and raw Tailscale IP. [Tailscale says MagicDNS resolves inside the client and bypasses router DNS rebinding filters](https://tailscale.com/docs/reference/faq/dns-rebinding). Do not save the raw IP as a profile or bypass its certificate warning.

The desktop **Review Devices** list is for existing credentials and revocation; **Open Browser QR** shows the current address, gateway identity, and one-time pairing code. The source Settings list is now paged and disambiguates same-name devices by ID suffix, pending a rebuilt patched Zed app. The workstation gateway and one patched Zed target were online at the later host check. Use **Connections → Check connection** on iPhone or **Connections → saved route → Check HTTPS and identity** on Android after hostname resolution works.

The later home Wi-Fi check (cellular off) showed timeout by both hostname and raw Tailscale IP. Host discovery ping to the iPhone worked, but WireGuard-level TSMP failed. A workstation Tailscale socket rebind restored TSMP. The failure had shifted from the earlier DNS symptom to an intermittent home Wi-Fi private path.
After the rebind, Safari loaded the `/v1/gateway` JSON and the native iOS app connected, but the app later dropped Offline and the WireGuard-level failure recurred while the gateway and patched Zed target stayed online. The owner switched the VMware guest from NAT to **Bridged**; its Ethernet address is now on the home LAN. The owner reported the gateway visible, the iOS connection **Live**, and the intended exposed native Agent conversation open with its latest desktop messages. The enabled Tailscale HTTPS route still passes trusted TLS and gateway identity checks. Sustained stability and a new same-thread Agent turn for this build remain unverified; the exact packet-loss mechanism was not isolated.

The iOS source now retries transient private-route failures while foregrounded, with bounded backoff; it does not switch endpoints or replay turns. This change is not in the installed app yet. A separate direct home-LAN profile is supported by the existing iOS and Android connection models, but the gateway still needs a LAN listener and a certificate trusted for a LAN hostname or IP. The current Tailscale certificate cannot validate an unrelated local address. Keep the Tailscale profile for away-from-home use and explicitly select the Local HTTPS profile at home after checking that both show the same gateway identity. No local HTTPS listener or phone trust has been configured yet. Do not save the raw Tailscale IP as an endpoint or bypass its certificate warning.
