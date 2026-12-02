# Gateway web UI

The gateway serves a local, installable browser UI for the same exposed desktop Zed Agent threads. The chat layout takes cues from Open WebUI: a quiet history rail, a centered reading column, a central empty-chat composer, and distinct prompt and assistant turns. OLED uses a pure-black canvas and rail. Graphite, Slate and Paper remain saved browser-local alternatives.

History starts with New chat, a full-width title search, and grouped conversations. Chats → Options contains message search, manual refresh, filters, and tags. Settings stays at the bottom on desktop and in the footer navigation on phones. Long titles wrap fully. The boxed Z toggles the desktop rail. On phones, the boxed Z in the chat opens history and the boxed Z next to ZedLink returns to the active chat. Reopening the current live conversation keeps its draft, scroll position and socket without another gateway request. Model calls and credentials remain in Zed.

The composer uses one compact row on wide screens and places the draft above its controls on narrower screens. It grows as you type, with attachment/actions, the active agent picker, dictation, and Send/Stop controls. The agent label opens an anchored dropdown; Current chat settings opens the existing session controls and returns to the draft. Settings otherwise opens a dedicated page. Connection diagnostics live under Settings → Connection, and appearance preferences live under Settings → Appearance. Settings keeps the selected category when the viewport changes between desktop and phone layouts. If the gateway cannot be reached during pairing, use **Retry gateway connection** and verify its identity once it responds.

The sidebar follows three documented patterns: [ChatGPT sidebar search](https://help.openai.com/en/articles/10056348-finding-your-chats-projects-and-files-in-chatgpt) makes history search easy to find, [Claude conversation management](https://support.claude.com/en/articles/8230524-delete-or-rename-a-conversation) keeps chat management in contextual menus, and [Open WebUI history and search](https://docs.openwebui.com/features/chat-conversations/chat-features/history-search/) groups chats and places list-wide controls in the Chats menu. ZedLink keeps its immediate title filter and on-demand message search separate to avoid scanning exposed message content during typing.

## Choose or switch agents

Select the agent name in the composer to open a compact dropdown of **Built in** and **External agents**. It queries the selected target’s `thread.create.options`; configured ACP agents appear under their actual names, including custom agents. The current chat’s authoritative agent is marked. Choosing another agent resumes its most recently opened exposed conversation, or creates one if none exists and creation is enabled. Each chat keeps its own draft and history. **New chat** opens the same dropdown in creation mode: choosing an agent starts a fresh conversation. Titles can be renamed in session settings. There is no modal dialog or separate creation form.

The dropdown anchors to its button and stays within the visible desktop/mobile viewport. Escape restores focus to the trigger; arrow keys navigate entries. Clicking outside dismisses it. **Refresh agents** reloads Zed’s configured list; failed discovery offers no guessed agents, and History remains available. An uncertain creation retains its request ID, target/instance/epoch and chosen agent in browser storage; **Check / retry creation** reconciles the same request after reconnect or reload. Agent selection never changes the runtime of an existing conversation, transfers its transcript, or changes Zed’s global default. Native model/profile/thinking controls remain native-only; external configuration and authentication remain in Zed.

This picker is the browser/PWA implementation. The iOS and Android sources already expose agent choices during session creation; this web change does not update installed native apps.

## Agent artwork

History, the composer, the agent picker, and replies use locally bundled images keyed by the agent ID Zed reports. The artwork inventory covers every agent in the December 2, 2026 ACP Registry snapshot, plus Zed Agent and Hermes Agent. Each original SVG is recorded in [the artwork inventory](icons/agents/sources.json) with its upstream source and SHA-256 digest. The interface displays the registered name when a custom ID has no matching artwork. A model name or conversation title never determines the icon.

When updating the snapshot, copy each verified asset and update the inventory and Rust route allowlist together. The gateway serves SVGs with a restrictive document policy. Browsers never fetch registry or vendor assets while reading a conversation.

Sent messages use right-aligned plain text and a copy action. The reader still exposes each sent entry as “Your message” for accessibility and search navigation.

## Build

The local build was verified with Bun 1.4.0:

```sh
cd gateway/web
bun install --frozen-lockfile
bun run build
```

`bun run build` type-checks `src/session-list.tsx` and bundles React into `ui.js`. The generated bundle is committed because the Rust gateway embeds it with `include_str!`; rebuild it after changing React source. Then build the gateway with `CARGO_BUILD_JOBS=1 CARGO_INCREMENTAL=0 cargo build --manifest-path gateway/Cargo.toml --offline -j 1` from the repository root.

The session navigator is the first React and TypeScript component. `app.js` remains the native-thread controller and owns pairing, transport, replay, permissions, and transcript behavior. It passes display-only session data and selection/pin callbacks to the React component. Keep network and native operations in that controller until their behavior is covered by the paired-browser fixture. `index.html` loads `ui.js` before `app.js`, and the service worker caches both assets under one shell version.

The Options menu offers All chats, Needs attention, Running, Pinned and browser-local tags. Workspace tools remain available from the composer’s + menu and require an explicitly exposed selected thread. Outside a text field, Ctrl+K (⌘K on macOS) focuses history search; Enter opens the first result, arrow keys move between titles, and Escape returns to search. Filter menus close outside their bounds or with Escape. Pinning and ordering remain browser-local. Unchanged React session rows are memoized; network and native operations remain in `app.js`.

Opening search in a conversation offers jumps to its eight most recent loaded prompts. A submitted search highlights the literal match in each excerpt. Search messages reads the selected or all currently exposed threads on demand through native snapshot and history pages. It displays at most 100 results and keeps no transcript index. A result opens its native thread and loads the needed history page. The reader keeps at most 192 entries in the DOM at a time, with controls to move through older loaded entries and back to the latest. The attention view links to native sessions waiting for approval or input, or reporting a failed turn. Browser-local tags and last-viewed order are scoped to a gateway target; they do not alter Zed projects or thread state.

**Copy reply** below an assistant answer copies the Markdown without the separate Thinking blocks. Fenced code is preserved. The composer’s **+** button opens a searchable, scrollable menu beside the draft, positioned within the visible viewport. Descriptive rows provide project-file browsing and attachment, device uploads, remote clipboard, changes, terminals, agent settings, agent selection, and recovery where the bridge advertises support. Tab or arrow keys navigate actions; Escape returns focus to **+**. Opening the menu does not focus search or summon a phone keyboard.

The menu also groups the selected thread’s advertised Zed commands, external-agent commands, skills, MCP prompts, and local session actions. These come from Zed’s `thread.commands` catalog, not a hardcoded plugin list. Selecting a prompt command preserves the existing draft (replacing a recognized command prefix) and never submits it automatically. Local actions require an empty draft and retain their existing confirmation path when sent. Native model/profile/thinking settings remain native-only; external agents show their configuration ownership. Image uploads are excluded when the selected thread explicitly reports no image support. Folder browsing attaches individual files; it does not imply folder attachment support.

In an empty, idle session, either starter fills an editable draft. Highlight a passage in an assistant answer and choose **Quote selection** above the composer to append it to the draft. **Latest messages** appears as soon as you scroll back and returns to the newest loaded page. Tool rows show their name and status and expand for output. Opening or closing Thinking is respected during subsequent updates to that entry. The composer retains 44px action targets and keyboard-safe positioning.

Code examples up to 40 lines remain fully visible. Longer blocks show a 24-line preview. **Read all** or **Expand** opens the complete snippet as it appeared when opened, with search, line numbers, wrapping and copy. In the search field, Enter and Shift+Enter jump between matching lines. On a phone the reader opens with its title focused so the keyboard stays tucked away until you search. Markdown task lists show their reported completion state.

In Settings → Appearance, **Send shortcut** lets you choose Enter or Ctrl/⌘+Enter. The latter leaves plain Enter available for multiline drafts. The choice is saved in the current browser.

Open Session settings → Conversation details → Context to see native Zed's reported input usage. It offers `/compact` only when the selected idle native Agent advertises that command. Reading width, text size, session density, and code wrapping are browser-local preferences. Workspace belongs to the selected conversation and opens from + → Workspace or attachment actions. Its header identifies that conversation, agent and approved project. Files, Changes, Terminal, Debug and Activity have visible tabs on desktop and phones; Chat returns directly to the conversation. History and Settings close the panel. Wide desktop windows support a resizable side panel or expanded/floating review; phones use a keyboard-safe full-screen view.

The selected tool, folder, terminal selection and unsent terminal draft are saved per gateway/target/instance/epoch/conversation. Switching chats clears file previews, search, Git, terminal and debugger state immediately. Delayed workspace responses are ignored after the conversation or connection generation changes. Opening a Workspace tool fetches its data on demand. Returning re-fetches authoritative data. On phones, the covered chat cannot receive keyboard focus while Workspace is open. These are separate views of the same approved project: files, Git changes and actual terminal processes remain shared among its chats, and the UI does not imply separate per-chat filesystems or broaden access beyond the bridge’s approved root. Unified diff review has hunk navigation when the native diff contains hunk headers.

On the owner's Linux workstation, Bun is at `~/.bun/bin/bun`. Local build rules require dependency files and caches on disk outside this repository and `/tmp`; the local test used an external dependency directory with `gateway/web/node_modules` as an ignored symlink to it. A normal development environment can use Bun's default install location for `node_modules`.

## Verify

From the repository root:

```sh
python3 tools/test_mobile_viewport.py
python3 tools/test_web_layout.py
python3 tools/test_web_agents.py
python3 tools/test_web_workspace.py
python3 tools/test_web_composer.py
python3 tools/test_gateway_transport.py
```

The gateway transport test uses a disposable loopback TLS gateway and paired Firefox profile. It covers the session list, search, pinning, thread selection, approvals, cancellation, reconnect, pairing, and revocation. The mobile viewport fixture uses synthetic content in Chromium. The web layout test checks history-title wrapping, transcript scrolling, empty chat and Settings at desktop and phone widths against the disposable preview. It also verifies zero-RPC return to the current chat, socket/draft/scroll preservation, and unchanged transcript DOM reuse; printed timings measure synchronous synthetic-fixture work, not real model latency or phone paint time. Neither is a physical iPhone/WebKit validation.

## Interactive local mock preview

With the gateway and `ui.js` built, run `python3 tools/preview_gateway_ui.py` from the repository root and open the printed `/preview` URL in a browser on the same workstation. That URL generates a fresh one-time pairing code and opens the current web assets against a disposable local gateway and synthetic probe. The mock supports session search, settings, context, prompt submission, and live WebSocket updates without touching a running Zed instance, real project, or model. It binds to `127.0.0.1` only and stops with Ctrl+C. A browser on another device needs a deliberate private port forward to that loopback listener.

For an explicitly authorized installed-agent integration check, run `xvfb-run -a env -u WAYLAND_DISPLAY python3 tools/test_installed_agent_dropdown.py --hermes-profile /path/to/existing/hermes/profile`. For CheetahClaws, use `--agent-id "Cheetah Claws (GLM Brain)"` without `--hermes-profile`. This opt-in check uses the installed agent command from Zed settings and one real model request. `--switch-only` limits the check to real thread creation/switching without a provider call; `--response-timeout` sets the reply deadline. It creates a disposable project and Zed profile, isolates agent session storage, and for Hermes copies provider configuration and credential files privately without printing them, deleting them afterward. It verifies dropdown creation, a matching desktop/gateway/browser reply, native/external switching, and draft retention. It is separate from the mocked browser checks and is not part of automatic CI.

The idle conversation has no desktop header. Mobile retains a compact Chats control for returning to history. Busy/error status and pending edit review remain visible when applicable. Search conversation and Workspace are labeled actions in the + menu; closing either returns focus to +. The conversation title and model/live details are available in Session settings under Conversation details.
