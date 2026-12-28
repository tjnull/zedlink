# User Guide

[← Wiki home](README.md)

## Gateway Home

New browsers open in **OLED black**. Use the sun or moon at the top of Home to switch between [OLED black](../assets/screenshots/gateway-oled.png) and [Light](../assets/screenshots/gateway-light.png). The browser remembers the theme for that gateway. You can also choose a theme while pairing or in **Settings → Appearance**.

**Current** shows desktop-selected sessions, running work and requests that need a response. Choose **Running** to see active turns, **Attention** to find pending decisions, or **Shared** to include idle shared sessions. Typing a search also includes idle sessions. To change scope, select a project in **Projects** and clear its filter when finished.

Choose a session to open the conversation. **Resume chat** returns to the selected conversation. The four-square button beside **New chat** takes you back to Home. Use [Machines](Machines.md) to monitor a separately paired computer.

## Sessions and live activity

Sessions are grouped by attention, running, and pinned state. Select a saved gateway first, then select the Zed target when a gateway advertises more than one instance. Drafts, event cursors, and uncertain sends remain scoped to that exact gateway, target, epoch, and thread.

The conversation view renders streamed responses, thinking, tool activity, failures, approvals, and current native Agent phase. Active phases can include responding, preparing or running a tool, waiting for approval, and compacting context. **Stop** cancels only the authoritative active turn.

Use **Load earlier conversation** to page backward. When you scroll away from the bottom, **Latest** returns to live following without moving older rows during polling.

## Monitor multiple projects in a browser

Open **Overview** from the desktop sidebar or the mobile tab bar. Each card groups shared conversations by project, with the agent, current status and observed duration or last activity when available. **Running** shows generating and retrying sessions. **Attention** collects approval requests, input requests and failed turns. The number beside Overview counts sessions needing attention. Projects that cannot be reached are labeled offline.

Select a conversation to return to its chat and draft. On mobile, **Chat** returns to the selected conversation from History or Settings. Overview refreshes automatically while the browser is active. It uses the gateway’s session summaries. Open a chat to review the full transcript or respond to a request.

## Change a model or reasoning level in the browser

Tap the model above the message field or go to **Settings → Session**. Open the model list to search by model name, description or provider. Select a model and wait for Zed to confirm it. The available reasoning levels can change with the model. Choose a level for the next turn. **Refresh choices** reads the current settings again without resending a change.

Only the controls shared by the current agent are available. A view-only device can inspect choices. To change them, use a controlling device and wait for an idle session. Native profile and thinking changes have a separate Apply button. Use **Choose agent** to switch conversations or start one with another agent. Approval modes stay in Zed.

The [desktop overview](../assets/screenshots/web-overview.png), [mobile overview](../assets/screenshots/web-mobile-overview.png) and [mobile reasoning controls](../assets/screenshots/web-mobile-reasoning.png) show sample data from an isolated browser fixture.

## View images and screenshots

Open a shared conversation and tap a thumbnail beneath a message or tool result. In a browser, choose **+ → Conversation images** for the gallery. On iOS and Android, choose **Conversation images** from the conversation menu. Use **Load earlier messages** in the gallery to include older images.

Use the zoom controls or pinch and drag to inspect details. On iOS, double-tap to zoom and use the share button to save or share the image. On Android and in the browser, choose **Save** to keep the original file. **Share** appears in browsers that support sharing files.

ZedLink can display PNG, JPEG and WebP images that Zed receives as image content. An agent may report a screenshot as a text path instead. If the file is in the shared project, open it under **Workspace → Files** on a controlling device with project access enabled. ZedLink does not follow arbitrary paths or external links from the conversation. File previews support the same image formats. Each image can be up to 2 MiB, 16 megapixels and 8,192 pixels per side.

Image access requires a matching updated Zed build, gateway and client. Sharing a thread allows paired viewers to see its embedded images, including images you sent. Hiding a thread stops new requests. Copies already saved or shared remain with their recipients.

## Send, retry, and rewind

The composer keeps a per-session draft. Review attachments and command arguments before sending. If delivery becomes uncertain, ZedLink preserves the request identity and asks you to reconcile or explicitly retry; reconnecting never creates a second submission automatically.

Rewind controls target the displayed checkpoint or turn. Confirm the target before applying them because later conversation state may be discarded by Zed.

## Slash commands

Type `/` or open the command picker. The list comes from the selected native thread and refreshes while connected.

| Source | Behavior |
| --- | --- |
| Native Zed | Commands such as `/compact` follow Zed's normal command and queue paths |
| Skills | Scoped skills load through Zed and keep editable instructions |
| MCP | Supported prompts appear with their advertised arguments |
| ACP agents | Codex, Claude Code, and other agents provide their own dynamic commands |
| `/remote-control` | Stops exposure after confirmation; starting exposure remains a desktop action |
| Feedback actions | Follow Zed's native feedback flow and require explicit confirmation |

Unknown commands are rejected. Local actions are never converted into model prompts. Commands that do not support attachments reject them rather than silently dropping them.

## Project files and search

Open **Workspace → Files** to browse from the configured project root. Folder navigation, breadcrumbs, text previews, wrap, find, and attachment actions remain inside that scope. Binary, unsafe, oversized, and partial files have explicit states. A partial preview cannot be attached as if it were a complete file.

![ZedLink file browser showing a synthetic source file](../assets/screenshots/file-browser.png)

Project search uses the native scoped bridge. It does not expose arbitrary filesystem paths.

## Changes and code review

Open **Workspace → Changes** to inspect the native diff and permitted Git actions. Stage and unstage controls appear only when the desktop capability is enabled. Review the target repository and file before applying an action.

![ZedLink code review with synthetic changes](../assets/screenshots/code-review.png)

Commit, branch, checkout, reset, push, pull, and hunk-level operations are not established as complete remote workflows.

## Terminals

Enable **View Project Terminals** and **Send Terminal Input** separately in desktop ZedLink settings. Open **Workspace → Terminal** to select an existing terminal.

- **New terminal** creates a project terminal only when `terminal.create` is advertised.
- Tap the terminal title to switch without closing other terminals.
- Command mode lets you review a complete line before Return.
- Browser Keyboard mode can stream keys directly.
- Esc, Tab, Ctrl C, arrows, Backspace, Return, and keyboard hide controls use the guarded terminal-input path.
- **List files one per line** prepares `ls -1F`; it never overwrites or executes an existing draft.
- Wrap and original-column modes change presentation only.

ZedLink projects a bounded styled terminal snapshot. It preserves line breaks and supported colors/styles but does not claim full terminal-emulator fidelity for editors, mouse input, or all custom glyphs. A phone-size PTY resize affects output produced afterward; old desktop-width output is not rewritten.

![ZedLink mobile terminal with synthetic output](../assets/screenshots/mobile-terminal.png)

When terminal delivery is unknown, inspect the desktop terminal before retrying.

## Images, annotations, clipboard, and dictation

Use the photo or attachment action to select an image. Native clients can paste an image from the phone clipboard and open an annotation review with drawing, Undo, and Clear. Attachments remain drafts until Send and must satisfy desktop permission, model vision support, and size/count limits.

Dictation fills an editable session or terminal draft. It never sends or executes automatically. Speech may use an on-device engine or the installed speech service; review the privacy notice and result before sending. Clipboard transfer is explicit and previewed.

## Parallel agents

Active child agents appear as compact rows with status and activity count. Open one to read its own transcript; the parent conversation stays in place. Completed children leave the active stream and remain available under **Agent history**.

- **Latest** resumes live following.
- **Load earlier activity** pages child history.
- **Continue agent** prepares an editable parent prompt.
- **Stop agent** appears only when that exact child turn is cancellable.
- Child approvals remain attached to their owning agent.

## Approvals and permissions

Zed remains authoritative. Approval cards show the native choices advertised for the current request. A response is accepted only for the matching gateway, target, epoch, thread, and request. A stale or already-resolved approval is rejected.

Never enable blanket mobile approval. Keep destructive project capabilities disabled until needed.

## Routine administration

| Location | Use it for |
| --- | --- |
| **Projects and Windows** | Register folders, inspect each bridge and session count, manage the gateway, and run diagnostics |
| **Paired Devices** | Create a pairing challenge, list devices, and revoke access |
| **Connection Providers** | Detect, save, activate, and check private routes |
| **Session and project permissions** | Enable the smallest required capability set |

Closing the gateway stops remote access without deleting pairings. Closing patched Zed makes its conversations unavailable without deleting them.
