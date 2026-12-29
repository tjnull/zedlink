"use strict";

const $ = (id) => document.getElementById(id);
const UI_BUILD = "2026.12.27.4";
const state = {
  gatewayId: null,
  token: null,
  targets: [],
  targetId: null,
  instanceId: null,
  epoch: null,
  capabilities: [],
  commands: [],
  threads: [],
  threadId: null,
  turnId: null,
  threadStatus: null,
  threadActivity: null,
  sequence: 0,
  polling: false,
  live: false,
  pending: null,
  lastCommandsAt: 0,
  activitySignature: null,
  activityCollapsed: false,
  activityBusy: false,
  renderedEntries: [],
  renderedThreadId: null,
  renderedEntryStart: 0,
  transcriptWindowStart: null,
  followTranscript: true,
  totalEntries: 0,
  historyLoading: false,
  creatingThread: false,
  createOptions: null,
  eventSocket: null,
  eventThreadId: null,
  eventReconnectTimer: null,
  eventConnectTimer: null,
  streamState: "idle",
  streamReconnectAttempt: 0,
  lastLiveEventAt: 0,
  lastTranscriptChangeAt: 0,
  transcriptObservedAt: 0,
  gatewayReachable: null,
  desktopReachable: null,
  connectionMessage: "Checking gateway…",
  connectionStatus: "",
  threadError: null,
  retryStatus: null,
  imageRecovery: null,
  rewindingImage: false,
  errorSignature: null,
  snapshotPromise: null,
  snapshotQueued: false,
  lastSnapshotAt: 0,
  lastAuxiliaryAt: 0,
  lastAuxiliaryScope: "",
  lastThreadsAt: 0,
  gatewayVerified: false,
  stoppingTurn: false,
  threadSettings: null,
  lastSettingsAt: 0,
  settingsBusy: false,
  pendingRename: null,
  notificationConfig: null,
  projectFolderEntries: null,
  fileListLimit: 250,
  directoryRequest: 0,
  projectDirectory: "",
  projectLabel: "",
  workspaceGeneration: 0,
  previewRequest: 0,
  projectFiles: [],
  projectFilesTruncated: false,
  projectSearchMatches: [],
  projectSearchTruncated: false,
  changes: null,
  terminals: [],
  selectedTerminalId: null,
  terminalSnapshot: null,
  lastTerminalSnapshotAt: 0,
  taskCatalog: [],
  debuggerCatalog: [],
  debuggerSessions: [],
  lastDebuggerSnapshotAt: 0,
  contextPaths: [],
  uploads: [],
  previewPath: null,
  previewContent: "",
  previewFocusLine: null,
  diffContent: "",
  diffHunks: [],
  diffHunkIndex: -1,
  reviewSource: "",
  reviewLanguage: "text",
  approvals: [],
  approvalsSignature: null,
  subagents: [],
  subagentsSignature: null,
  stoppingSubagent: null,
  elicitations: [],
  editReview: null,
  queue: null,
  rewindPoints: [],
};
let quoteRange = null;
function resetTranscriptObservation() {
  $("thread-details").open = false;
  $("context-budget-panel").classList.add("hidden");
  $("history-loading").classList.add("hidden");
  closeCodeReview();
  quoteRange = null;
  $("quote-selection").classList.add("hidden");
  state.threadActivity = null;
  state.transcriptObservedAt = 0;
  state.lastTranscriptChangeAt = 0;
}
const safeStore = {
  read(key) {
    try {
      const saved = localStorage.getItem(key);
      if (saved !== null) return saved;
    } catch { /* persistent storage unavailable */ }
    try {
      const prior = sessionStorage.getItem(key);
      if (prior !== null) this.write(key, prior);
      return prior;
    } catch { return null; }
  },
  write(key, value) {
    try { localStorage.setItem(key, value); sessionStorage.removeItem(key); return true; }
    catch {
      try { sessionStorage.setItem(key, value); } catch { /* storage unavailable */ }
      return false;
    }
  },
  remove(key) {
    try { localStorage.removeItem(key); } catch { /* storage unavailable */ }
    try { sessionStorage.removeItem(key); } catch { /* storage unavailable */ }
  },
};

function connection(message, status = "") {
  const wasLive = state.live;
  state.live = status === "online";
  state.desktopReachable = status === "online" ? true : status === "offline" ? false : null;
  state.connectionMessage = message;
  state.connectionStatus = status;
  renderConnectionHealth();
  updateComposerAction();
  showCreateAvailability();
  renderEmptyWorkspace();
  if (wasLive !== state.live) {
    renderThreads();
    renderThreadSettings();
  }
}
function setHealthText(id, text, status = "") {
  const element = $(id);
  element.textContent = text;
  element.className = status;
}
function relativeTime(at) {
  const seconds = Math.max(0, Math.round((Date.now() - at) / 1000));
  if (seconds < 2) return "Just now";
  if (seconds < 60) return `${seconds}s ago`;
  return `${Math.floor(seconds / 60)}m ago`;
}
function selectedActivityLabel() {
  if (state.threadStatus === "Idle") return "Idle";
  const phase = state.threadActivity?.phase;
  return ({
    compacting: "Compacting context",
    waiting_for_approval: "Waiting for approval",
    preparing_tool: "Preparing a tool",
    running_tool: "Running a tool",
    responding: "Responding",
  })[phase] || "Working";
}
function compactConnectionMessage(message) {
  if (!matchMedia("(max-width: 760px)").matches) return message;
  const compact = {
    "Zed connected · live updates": "Zed · Live",
    "Zed connected · polling": "Zed · Polling",
    "Zed connected · restoring live updates": "Zed · Reconnecting",
    "Zed connected · live updates timed out": "Zed · Polling",
    "Checking gateway…": "Checking…",
    "Gateway unavailable": "Gateway offline",
    "Device offline": "Device offline",
  };
  return compact[message] || message;
}
function renderConnectionHealth() {
  const deviceOnline = navigator.onLine !== false;
  let message = state.connectionMessage;
  let status = state.connectionStatus;
  if (!deviceOnline) {
    message = "Device offline";
    status = "offline";
  } else if (state.live && state.threadId && state.streamState === "reconnecting") {
    message = "Zed connected · restoring live updates";
    status = "warning";
  } else if (state.live && state.threadId && state.streamState === "timed_out") {
    message = "Zed connected · live updates timed out";
    status = "warning";
  }
  const element = $("connection");
  element.textContent = compactConnectionMessage(message);
  element.className = `connection ${status}`;
  element.title = "Browser, gateway, and desktop Zed connection. Model availability is shown separately.";
  $("mobile-connection-state").textContent = message;
  setHealthText("device-network-state", deviceOnline ? "Online" : "Offline", deviceOnline ? "online" : "offline");
  const routeOK = deviceOnline && state.gatewayReachable === true;
  setHealthText("route-health", routeOK ? "Gateway reachable" : !deviceOnline || state.gatewayReachable === false ? "Check network or VPN" : "Checking…", routeOK ? "online" : "warning");
  $("jump-changes").classList.toggle("hidden", !state.threadId || !state.capabilities.includes("changes.snapshot"));
  $("jump-approval").classList.toggle("hidden", !state.threadId || !$("approvals").querySelector("article") || $("approvals").classList.contains("hidden"));
  setHealthText("gateway-connection-state", state.gatewayReachable === true ? "Reachable" : state.gatewayReachable === false ? "Unavailable" : "Checking…", state.gatewayReachable === true ? "online" : state.gatewayReachable === false ? "offline" : "");
  setHealthText("zed-connection-state", state.desktopReachable === true ? "Connected" : state.desktopReachable === false ? "Unavailable" : "Checking…", state.desktopReachable === true ? "online" : state.desktopReachable === false ? "offline" : "");
  const stream = state.streamState === "live" ? ["Live", "online"]
    : state.streamState === "connecting" ? ["Connecting…", "warning"]
      : state.streamState === "reconnecting" ? [`Reconnecting · attempt ${state.streamReconnectAttempt}`, "warning"]
        : state.streamState === "timed_out" ? ["Timed out · polling", "offline"]
          : state.streamState === "paused" ? ["Paused while app is hidden", "warning"]
            : state.threadId ? ["Polling", "warning"] : ["No session", ""];
  setHealthText("stream-connection-state", stream[0], stream[1]);
  const linked = routeOK && state.desktopReachable === true && state.streamState === "live";
  const badge = $("chat-link");
  badge.classList.toggle("hidden", !state.threadId);
  badge.dataset.linked = String(linked);
  badge.firstElementChild.textContent = linked ? "Live" : !deviceOnline || state.gatewayReachable === false ? "Offline"
    : state.desktopReachable === false ? "Zed offline" : state.streamState === "connecting" ? "Connecting" : "Check link";
  badge.title = message + " · Open diagnostics";
  badge.setAttribute("aria-label", badge.firstElementChild.textContent + " · Connection diagnostics");
  renderChatIdentity();
  const agent = state.retryStatus ? ["Retrying model request", "warning"]
    : state.threadError ? ["Last request failed", "error"]
      : state.threadId && state.threadStatus && state.threadStatus !== "Idle" ? [selectedActivityLabel(), "online"]
        : state.threadId ? ["Idle · model not probed", ""] : ["No session", ""];
  setHealthText("agent-connection-state", agent[0], agent[1]);
  $("last-live-update").textContent = state.lastLiveEventAt ? relativeTime(state.lastLiveEventAt) : "None yet";
  $("last-conversation-change").textContent = !state.threadId ? "No session"
    : state.lastTranscriptChangeAt ? `${relativeTime(state.lastTranscriptChangeAt)} · this page`
      : state.transcriptObservedAt ? "No change since opening" : "Checking…";
  renderMobileSessionMeta();
}
function pairingStatus() {
  return matchMedia("(display-mode: standalone)").matches ? "Pair this app" : "Pair this browser";
}
function showCreateAvailability() {
  const available = state.live && state.capabilities.includes("thread.create") && !state.creatingThread;
  $("new-session").disabled = !available;
  $("empty-create").disabled = !available;
  $("empty-create").classList.toggle("hidden", !state.capabilities.includes("thread.create"));
  $("new-session").title = available
    ? "Choose an agent and start a new chat"
    : "Start patched Zed to create a session";
  if (!$("agent-picker").classList.contains("hidden")) renderAgentPicker();
}

function renderEmptyWorkspace() {
  renderWorkspaceIdentity();
  const noSession = !state.threadId;
  document.body.classList.toggle("no-session", noSession && !!state.token);
  $("empty-state").classList.toggle("hidden", !noSession);
  if (!noSession) return;
  const connected = state.desktopReachable === true;
  $("empty-state").querySelector("h3").textContent = state.threads.length ? "Choose a conversation" : "Connect your first Agent thread";
  $("empty-state").querySelector(".eyebrow").textContent = state.threads.length ? "SHARED SESSIONS" : "NO REMOTE SESSIONS";
  $("empty-description").textContent = connected
    ? state.threads.length
      ? "Choose Shared to browse all exposed conversations, or start a new chat."
      : "Desktop Zed is connected, but no agent thread is currently exposed. Start a chat here or expose an existing Zed or ACP conversation."
    : "Start the patched Zed Dev window, then refresh this page when the desktop bridge is online.";
  $("thread-title").textContent = state.threads.length ? "Choose a session" : "No remote sessions";
  $("thread-meta").textContent = connected
    ? "Remote control is ready when an agent thread is exposed."
    : "Waiting for the patched desktop Zed bridge.";
  $("thread-state").textContent = connected ? "Connected" : "Zed unavailable";
  $("thread-state").className = `state-pill ${connected ? "online" : "offline"}`;
  $("show-context").disabled = true;
  showCreateAvailability();
}
function notice(message) {
  if (document.body.classList.contains("context-open")) workspaceNotice(message);
  for (const id of ["notice", "pair-notice", "settings-notice"]) {
    $(id).textContent = message;
    $(id).classList.toggle("hidden", !message);
  }
}
function delivery(message, uncertain = false) {
  $("delivery").textContent = message;
  $("delivery").classList.toggle("hidden", !message);
  $("delivery-details").classList.toggle("hidden", !uncertain);
  const retryable = uncertain && typeof state.pending?.text === "string"
    && state.pending.threadId === state.threadId && state.pending.instanceId === state.instanceId && state.pending.epoch === state.epoch;
  $("retry").classList.toggle("hidden", !retryable);
  $("clear-pending").classList.toggle("hidden", !uncertain);
  updateComposerAction();
}
function targetKey() { return `zedlink.target.${state.gatewayId}`; }
function targetScope() { return `${state.gatewayId}.${state.targetId || "default"}`; }
function pendingKey() { return `zedlink.pending.${targetScope()}`; }
function tokenKey() { return `zedlink.token.${state.gatewayId}`; }
function selectedThreadKey() { return `zedlink.selectedThread.${targetScope()}`; }

function normalizeAgent(agent) {
  if (!agent || typeof agent !== "object") return { id: "zed-agent", name: "Zed Agent", kind: "zed" };
  return {
    id: typeof agent.id === "string" && agent.id ? agent.id : "unknown-agent",
    name: typeof agent.name === "string" && agent.name ? agent.name : "Agent",
    kind: agent.kind === "external_acp" ? "external_acp" : "zed",
  };
}

function agentImage(agent) {
  if (agent.kind === "zed") return window.ZedLinkSessions.agentImage("zed-agent");
  const id = agent.id.toLowerCase();
  const hermes = id === "hermes agent" || id === "hermes agent (glm 5.3)";
  return window.ZedLinkSessions.agentImage(hermes ? "hermes-agent" : id);
}

function updateAgentImage(image, url) {
  image.classList.toggle("hidden", !url);
  if (url && image.getAttribute("src") !== url) image.src = url;
  if (!url) image.removeAttribute("src");
}

function agentImageElement(agent) {
  const image = document.createElement("img");
  image.className = "agent-artwork";
  image.alt = "";
  image.decoding = "async";
  updateAgentImage(image, agentImage(agent));
  return image;
}

function selectedAgent() {
  const thread = state.threads.find((item) => item.thread_id === state.threadId);
  return normalizeAgent(state.threadSettings?.agent || thread?.agent);
}

function renderSelectedAgent() {
  const agent = selectedAgent();
  const artwork = agentImage(agent);
  updateAgentImage($("composer-agent-artwork"), artwork);
  updateAgentImage($("welcome-agent-artwork"), artwork);
  const transcript = $("transcript-entries");
  const identity = JSON.stringify([state.threadId, agent.name, artwork]);
  if (state.threadId && state.renderedThreadId === state.threadId && transcript.dataset.agentIdentity !== identity) {
    transcript.dataset.agentIdentity = identity;
    for (const label of transcript.querySelectorAll(".assistant > .message-heading > .message-label")) {
      updateAgentImage(label.querySelector(".agent-artwork"), artwork);
      label.querySelector(".message-agent-name").textContent = agent.name;
    }
  }
  renderWorkspaceIdentity();
  const selected = state.threads.find((item) => item.thread_id === state.threadId);
  const external = agent.kind === "external_acp";
  const canManageSession = !!state.threadId
    && (state.capabilities.includes("thread.rename") || state.capabilities.includes("thread.unexpose"));
  $("session-management").classList.toggle("hidden", !canManageSession);
  const titleInput = $("session-title-input");
  const titleScope = JSON.stringify([targetScope(), state.instanceId, state.epoch, state.threadId]);
  if (selected && (titleInput.dataset.scope !== titleScope || titleInput.value === titleInput.dataset.sourceTitle || titleInput.value === selected.title)) {
    // Background refreshes must not discard an edit when focus moves to another category.
    titleInput.value = selected.title || "";
    titleInput.dataset.sourceTitle = titleInput.value;
  }
  titleInput.dataset.scope = selected ? titleScope : "";
  $("rename-session").disabled = !state.capabilities.includes("thread.rename") || !state.threadId;
  $("unexpose-session").disabled = !state.capabilities.includes("thread.unexpose") || !state.threadId;
  $("thread-agent-kind").textContent = external ? "EXTERNAL ACP AGENT" : "NATIVE ZED AGENT";
  $("settings-agent-kind").textContent = external ? "EXTERNAL ACP AGENT" : "NATIVE ZED AGENT";
  $("composer-model").textContent = agent.name;
  $("composer-settings").setAttribute("aria-label", `Choose agent. Current agent: ${agent.name}`);
  $("prompt").placeholder = `Message ${agent.name}…`;
  $("prompt-label").textContent = `Message ${agent.name}`;
  return agent;
}

async function renameSelectedSession() {
  const title = $("session-title-input").value.trim();
  if (!state.threadId || !title || !state.capabilities.includes("thread.rename")) return;
  const threadId = state.threadId;
  const result = await rpc("thread.rename", { ...baseThreadParams(), title });
  if (result.outcome !== "requested") throw new Error("Zed did not accept the title change.");
  state.pendingRename = { threadId, title, scope: targetScope(), expiresAt: Date.now() + 30000 };
  $("thread-title").textContent = title;
  $("thread-title").title = title;
  await loadThreads();
  renderThreadSettings();
  notice("Session renamed in desktop Zed.");
}

function selectedThreadTitle(threadId, fallback = "Untitled Agent thread") {
  const listed = state.threads.find((thread) => thread.thread_id === threadId)?.title;
  const pending = state.pendingRename;
  if (pending && pending.threadId === threadId && pending.scope === targetScope()) {
    if (listed === pending.title || Date.now() >= pending.expiresAt) state.pendingRename = null;
    else return pending.title;
  }
  return listed || fallback;
}

async function unexposeSelectedSession() {
  if (!state.threadId || !state.capabilities.includes("thread.unexpose")) return;
  const selected = state.threads.find((thread) => thread.thread_id === state.threadId);
  if (!confirm(`Stop exposing “${selected?.title || "this session"}” to ZedLink?\n\nThe Agent thread stays open in desktop Zed.`)) return;
  const result = await rpc("thread.unexpose", baseThreadParams());
  if (result.outcome !== "unexposed") throw new Error("Zed did not stop exposure.");
  const retainedTarget = state.targetId;
  closeEventStream();
  safeStore.remove(selectedThreadKey());
  resetTargetSession();
  state.targetId = retainedTarget;
  await connect();
  settingsReturnToChat = false;
  $("settings-back").click();
  notice("Remote exposure stopped. The Agent thread remains in desktop Zed.");
}

function pushSupported() {
  return "serviceWorker" in navigator && "PushManager" in window && "Notification" in window;
}

function setHeaderRuntime(id, text, status = "", title = text) {
  const element = $(id);
  element.textContent = text;
  element.className = `runtime-item ${status}`.trim();
  element.title = title;
}

function renderHeaderModel() {
  const supported = state.capabilities.includes("thread.settings");
  const agent = selectedAgent();
  if (!state.threadId) {
    setHeaderRuntime("header-model", "No session", "", "Select an exposed agent session.");
  } else if (agent.kind === "external_acp") {
    const suffix = state.retryStatus ? " · retrying" : state.threadError ? " · request failed" : "";
    const status = state.retryStatus ? "warning" : state.threadError ? "error" : "";
    setHeaderRuntime("header-model", `Agent · ${agent.name}${suffix}`, status,
      `${agent.name} owns its model, authentication, and runtime configuration. The session is hosted in desktop Zed.`);
  } else if (!supported) {
    setHeaderRuntime("header-model", "Model · update Zed", "warning", "Restart the updated patched Zed build to report this session's model.");
  } else if (state.settingsBusy && !state.threadSettings?.model?.name) {
    setHeaderRuntime("header-model", "Model · loading…");
  } else if (state.threadSettings?.model?.name) {
    const model = state.threadSettings.model;
    const suffix = state.retryStatus ? " · retrying" : state.threadError ? " · request failed" : "";
    const status = state.retryStatus ? "warning" : state.threadError ? "error" : "";
    const detail = state.retryStatus ? "Zed is retrying this native model request."
      : state.threadError ? "The selected native model request failed. Open the conversation for details."
        : `${model.name} · ${model.provider_id || "provider unavailable"}`;
    setHeaderRuntime("header-model", `Model · ${model.name}${suffix}`, status, detail);
  } else {
    setHeaderRuntime("header-model", "Model unavailable", "error", "Desktop Zed did not return model identity for this session.");
  }
  $("composer-model").textContent = agent.name;
  $("composer-settings").setAttribute("aria-label", `Choose agent. Current agent: ${agent.name}`);
  $("composer-settings").title = `Agent: ${agent.name}${agent.kind === "zed" && state.threadSettings?.model?.name ? ` · ${state.threadSettings.model.name}` : ""}`;
  $("composer-settings").disabled = !state.threadId;
  const selectors = sessionSelectors(state.threadSettings);
  const name = selectedValue(selectors.find(row => row.category === "model")) || state.threadSettings?.model?.name;
  const effort = state.threadSettings?.thinking_enabled === false ? "" : selectedValue(selectors.find(row => row.category === "thought_level"));
  $("quick-settings").classList.toggle("hidden", !state.threadId || !supported);
  $("quick-model").textContent = name || "Agent settings";
  $("quick-level").textContent = effort || "";
  $("quick-settings").title = [agent.name, name, effort].filter(Boolean).join(" · ");
  $("quick-settings").setAttribute("aria-label", "Open agent settings, " + $("quick-settings").title);
  if (!$("action-menu").classList.contains("hidden")) renderComposerActions();
  renderMobileSessionMeta();
}

function renderMobileSessionMeta() {
  if (!$("mobile-session-meta")) return;
  const agent = selectedAgent();
  const model = agent.kind === "external_acp"
    ? agent.name
    : state.threadSettings?.model?.name || "Local model";
  $("first-message-title").textContent = state.threadSettings?.model?.name && agent.kind !== "external_acp" ? state.threadSettings.model.name : agent.name;
  const activity = state.retryStatus ? "Retrying"
    : state.threadError ? "Request failed"
      : state.threadStatus && state.threadStatus !== "Idle"
        ? selectedActivityLabel()
        : state.desktopReachable === false ? "Zed unavailable"
          : state.live ? "Live" : "Reconnecting";
  const text = `${model} · ${activity}`;
  if ($("mobile-session-meta").textContent !== text) $("mobile-session-meta").textContent = text;
}

function renderNotificationState(status) {
  if (!$("workspace-home").hidden) queueMicrotask(renderMonitor);
  const label = $("notification-state");
  const enable = $("enable-notifications");
  const test = $("test-notifications");
  label.className = "";
  test.classList.add("hidden");
  enable.disabled = true;
  if (!window.isSecureContext) {
    label.textContent = "Secure URL required";
    label.classList.add("blocked");
    enable.textContent = "Use trusted HTTPS";
    $("notification-help").textContent = "Open ZedLink at its trusted HTTPS hostname. Push notifications cannot run from an untrusted IP address.";
    setHeaderRuntime("header-notifications", "Notifications · secure URL", "error", "Notifications require the gateway's trusted HTTPS hostname.");
    return;
  }
  if (!pushSupported()) {
    label.textContent = "Not supported";
    $("notification-help").textContent = /iPhone|iPad/i.test(navigator.userAgent || "")
      ? "Add ZedLink to the Home Screen, open that app, and enable notifications there."
      : "This browser does not expose standards-based Web Push.";
    setHeaderRuntime("header-notifications", "Notifications unavailable", "warning", label.textContent);
    return;
  }
  if (Notification.permission === "denied") {
    label.textContent = "Blocked";
    label.classList.add("blocked");
    enable.textContent = "Blocked by browser";
    $("notification-help").textContent = "Allow notifications for this site in the browser or system settings, then return here.";
    setHeaderRuntime("header-notifications", "Notifications blocked", "error", "Notifications are blocked by this browser.");
    return;
  }
  if (status === "enabled") {
    const lastTest = state.notificationConfig?.last_test;
    label.textContent = lastTest === "expired" ? "Subscription expired" : "Enabled";
    const results = {
      scheduled:"Lock your phone now. The gateway will send a test in 10 seconds.",
      accepted:"Push service accepted your test. If it did not appear, check Lock Screen alerts and Focus.",
      expired:"Disable notifications and enable them again to replace this subscription.",
      failed:"Test failed. Check the gateway’s internet connection and try again."
    };
    $("notification-help").textContent = results[lastTest] || "Test background delivery by locking your phone after starting the test.";
    label.classList.add(lastTest === "expired" ? "blocked" : "enabled");
    enable.textContent = "Disable notifications";
    enable.disabled = false;
    test.classList.remove("hidden");
    if (lastTest === "expired" || lastTest === "failed") {
      setHeaderRuntime("header-notifications", "Notifications · Check delivery", "warning", results[lastTest]);
    } else {
      setHeaderRuntime("header-notifications", "Notifications · On", "enabled", "Notifications are enabled for this browser app.");
    }
  } else if (status === "loading") {
    label.textContent = "Checking…";
    enable.textContent = "Enable notifications";
    setHeaderRuntime("header-notifications", "Notifications · checking…");
  } else if (status === "unavailable") {
    label.textContent = "Gateway unavailable";
    enable.textContent = "Enable notifications";
    setHeaderRuntime("header-notifications", "Notifications unavailable", "warning", "Notification status could not be checked.");
  } else {
    label.textContent = "Off";
    enable.textContent = "Enable notifications";
    enable.disabled = !state.token;
    setHeaderRuntime("header-notifications", "Notifications · Off", "", "Notifications are off for this browser app.");
  }
}

async function notificationRequest(path, options = {}) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8000);
  let response;
  try {
    response = await fetch(path, {
      method: options.method || "GET",
      cache: "no-store",
      redirect: "error",
      signal: controller.signal,
      headers: {
        Authorization: `Bearer ${state.token}`,
        ...(options.body ? { "Content-Type": "application/json" } : {}),
      },
      body: options.body ? JSON.stringify(options.body) : undefined,
    });
  } catch (error) {
    throw new Error(error?.name === "AbortError" ? "Notification status timed out." : "Notification service is unavailable.");
  } finally {
    clearTimeout(timeout);
  }
  const result = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(apiError(result.error || "INTERNAL_ERROR"));
  return result;
}

async function readyServiceWorker() {
  if (!window.isSecureContext) throw new Error("Use the gateway's trusted HTTPS hostname.");
  await navigator.serviceWorker.register("/service-worker.js");
  let timeout;
  try {
    return await Promise.race([
      navigator.serviceWorker.ready,
      new Promise((_, reject) => {
        timeout = setTimeout(() => reject(new Error("The browser app did not finish starting notifications.")), 8000);
      }),
    ]);
  } finally {
    if (timeout) clearTimeout(timeout);
  }
}

function applicationServerKey(encoded) {
  const padding = "=".repeat((4 - encoded.length % 4) % 4);
  const binary = atob((encoded + padding).replaceAll("-", "+").replaceAll("_", "/"));
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

function sameApplicationServerKey(subscription, expected) {
  const actual = subscription?.options?.applicationServerKey;
  if (!actual) return false;
  const left = new Uint8Array(actual);
  const right = applicationServerKey(expected);
  return left.length === right.length && left.every((byte, index) => byte === right[index]);
}

async function refreshNotifications() {
  renderNotificationState("loading");
  if (!state.token || !pushSupported()) {
    renderNotificationState("off");
    return;
  }
  state.notificationConfig = await notificationRequest("/v1/notifications/config");
  const registration = await readyServiceWorker();
  const subscription = await registration.pushManager.getSubscription();
  if (subscription) {
    const status = await notificationRequest("/v1/notifications/status", {
      method: "POST",
      body: { endpoint: subscription.endpoint },
    });
    state.notificationConfig.enabled = status.enabled === true;
    state.notificationConfig.last_test = status.last_test;
  } else {
    state.notificationConfig.enabled = false;
  }
  renderNotificationState(state.notificationConfig.enabled ? "enabled" : "off");
}

async function enableNotifications() {
  if (!state.token || !pushSupported()) return;
  if (state.notificationConfig?.enabled) {
    await disableNotifications(true);
    return;
  }
  $("enable-notifications").disabled = true;
  try {
    const permission = await Notification.requestPermission();
    if (permission !== "granted") {
      renderNotificationState("off");
      return;
    }
    const config = await notificationRequest("/v1/notifications/config");
    const registration = await readyServiceWorker();
    let subscription = await registration.pushManager.getSubscription();
    if (subscription && !sameApplicationServerKey(subscription, config.application_server_key)) {
      try {
        await notificationRequest("/v1/notifications/unsubscribe", {
          method: "POST",
          body: { endpoint: subscription.endpoint },
        });
      } catch { /* The old endpoint may not exist in current gateway state. */ }
      await subscription.unsubscribe();
      subscription = null;
    }
    if (!subscription) {
      subscription = await registration.pushManager.subscribe({
        userVisibleOnly: true,
        applicationServerKey: applicationServerKey(config.application_server_key),
      });
    }
    await notificationRequest("/v1/notifications/subscribe", {
      method: "POST",
      body: subscription.toJSON(),
    });
    state.notificationConfig = { ...config, enabled: true };
    renderNotificationState("enabled");
    notice("Notifications enabled for this paired device.");
  } catch (error) {
    renderNotificationState("off");
    notice(`Could not enable notifications: ${error.message}`);
  }
}

async function disableNotifications(showNotice = true) {
  if (!pushSupported()) return;
  const registration = await readyServiceWorker();
  const subscription = await registration.pushManager.getSubscription();
  if (subscription && state.token) {
    await notificationRequest("/v1/notifications/unsubscribe", {
      method: "POST",
      body: { endpoint: subscription.endpoint },
    });
  }
  if (subscription) await subscription.unsubscribe();
  state.notificationConfig = state.notificationConfig
    ? { ...state.notificationConfig, enabled: false }
    : null;
  renderNotificationState("off");
  if (showNotice) notice("Notifications disabled on this device.");
}

async function testNotifications() {
  $("test-notifications").disabled = true;
  try {
    const registration = await readyServiceWorker();
    const subscription = await registration.pushManager.getSubscription();
    if (!subscription) throw new Error("This browser no longer has a push subscription.");
    const token = state.token;
    const result = await notificationRequest("/v1/notifications/test", {
      method: "POST",
      body: { endpoint: subscription.endpoint, delay_seconds: 10 },
    });
    if (state.token !== token) return;
    if (result.scheduled) {
      state.notificationConfig.last_test = "scheduled";
      renderNotificationState("enabled");
      notice("Lock your phone now. Test scheduled in 10 seconds.");
      setTimeout(() => {
        if (state.token === token) refreshNotifications().catch(() => renderNotificationState("unavailable"));
      }, 15000);
    } else notice("Push service accepted your test.");
  } catch (error) {
    notice(`Test notification failed: ${error.message}`);
  } finally {
    $("test-notifications").disabled = false;
  }
}
function sidebarKey() { return `zedlink.sidebarCollapsed.${state.gatewayId}`; }
function updateSidebarToggle() {
  const mobile = matchMedia("(max-width: 760px)").matches;
  const collapsed = document.body.classList.contains("sidebar-collapsed");
  const mobileOpen = document.body.classList.contains("mobile-sessions");
  const button = $("show-sessions");
  if (document.body.classList.contains("mobile-settings") || !$("settings-panel").classList.contains("hidden")) {
    button.setAttribute("aria-label", "Return to sessions");
    button.title = "Return to sessions";
    button.setAttribute("aria-expanded", "true");
    return;
  }
  const sessionsVisible = mobile ? mobileOpen || !state.threadId : !collapsed;
  const label = sessionsVisible && mobile && state.threadId ? "Return to conversation"
    : sessionsVisible ? "Hide sessions" : "Show sessions";
  button.setAttribute("aria-label", label);
  button.title = label;
  button.setAttribute("aria-expanded", String(mobile ? mobileOpen : !collapsed));
}
function requireManualGatewayVerification() {
  state.gatewayVerified = false;
  if (state.gatewayId) $("expected-id").value = state.gatewayId;
  $("verify-gateway").checked = false;
  $("manual-confirm").classList.remove("hidden");
  $("pair-button").disabled = true;
  requestAnimationFrame(() => {
    window.scrollTo(0, 0);
    $("main").scrollTop = 0;
    $("pair-panel").scrollTop = 0;
  });
}
function acceptLinkedGateway() {
  state.gatewayVerified = true;
  $("verify-gateway").checked = true;
  $("manual-confirm").classList.add("hidden");
  $("pair-button").disabled = false;
}
function savePending() {
  if (state.pending) {
    const { id, instanceId, epoch, threadId } = state.pending;
    safeStore.write(pendingKey(), JSON.stringify({ id, instanceId, epoch, threadId }));
  } else {
    safeStore.remove(pendingKey());
  }
}
function clearPending() {
  state.pending = null;
  savePending();
  delivery("");
}
function settledDelivery(message) {
  clearPending();
  delivery(message);
  setTimeout(() => {
    if (!state.pending && $("delivery").textContent === message) delivery("");
  }, 4500);
}
function identity(result) {
  if (result.instance_id !== state.instanceId || result.epoch !== state.epoch) {
    const error = new Error("Zed instance or event epoch changed. Reconnect before sending.");
    error.code = "IDENTITY_CHANGED";
    throw error;
  }
}

async function refreshCapabilities() {
  const info = await rpc("instance.info");
  identity(info);
  state.readOnly = !!info.read_only;
  state.capabilities = Array.isArray(info.capabilities) ? info.capabilities : [];
}
function canStopTurn() {
  return state.live && !state.readOnly && !!state.threadId && Number.isInteger(state.turnId)
    && state.capabilities.includes("thread.cancel");
}
function workingStatusLabel(status) {
  const value = typeof status === "string" ? status.trim() : "";
  if (!value || value === "Idle") return "Waiting for native activity…";
  if (/generat/i.test(value)) return "Generating a response in desktop Zed";
  if (/tool|execut|run/i.test(value)) return "Running native tools in desktop Zed";
  if (/wait|pending|queue/i.test(value)) return "Waiting in desktop Zed";
  return `${value} in desktop Zed`;
}
function renderTurnProgress() {
  const busy = !!state.threadId && !!state.threadStatus && state.threadStatus !== "Idle";
  const status = $("thread-state");
  status.classList.toggle("working", busy);
  status.disabled = !busy;
  if (!busy) {
    status.removeAttribute("title");
    status.setAttribute("aria-label", state.threadId ? (state.threadStatus || status.textContent) : "No selected agent session");
    renderMobileSessionMeta();
    return;
  }
  const detail = state.retryStatus ? "Retrying the model request in desktop Zed" : workingStatusLabel(state.threadStatus);
  status.textContent = state.retryStatus ? "Retrying" : /tool|execut|run/i.test(state.threadStatus) ? "Running tools" : /wait|pending|queue/i.test(state.threadStatus) ? "Waiting" : "Generating";
  status.title = `${detail}. Select to view live activity.`;
  status.setAttribute("aria-label", `${selectedAgent().name} is working. ${detail}. View live activity.`);
  renderMobileSessionMeta();
}
function updatePromptStarters() {
  const ready = state.threadId && state.threadId === state.renderedThreadId && state.totalEntries === 0
    && state.threadStatus === "Idle" && state.live && !state.pending && !state.threadError && !state.retryStatus
    && !state.threads.find(thread => thread.thread_id === state.threadId)?.had_error;
  workspace.classList.toggle("first-turn", !!ready);
  $("first-message").classList.toggle("hidden", !ready);
  $("prompt-starters").classList.toggle("hidden", !ready || !!$("prompt").value);
}
function updatePromptLimit() {
  const remaining = 3000 - new TextEncoder().encode($("prompt").value.trim()).length;
  const hint = $("prompt-limit");
  const message = remaining < 0 ? `Shorten your message by ${-remaining} UTF-8 bytes.` :
    remaining < 300 ? `${remaining} UTF-8 bytes remaining` : "";
  if (hint.textContent !== message) hint.textContent = message;
  hint.classList.toggle("hidden", !message);
  hint.classList.toggle("over-limit", remaining < 0);
  return remaining >= 0;
}
function updateComposerAction() {
  updatePromptStarters();
  const withinLimit = updatePromptLimit();
  const button = $("send");
  const stopping = canStopTurn();
  const agent = selectedAgent();
  button.dataset.mode = stopping ? "stop" : "send";
  button.classList.toggle("stop-mode", stopping);
  button.setAttribute("aria-label", stopping ? `Stop current ${agent.name} turn` : "Send message");
  button.title = stopping ? `Stop current ${agent.name} turn` : "Send message";
  button.disabled = stopping
    ? state.stoppingTurn
    : !withinLimit || state.settingsBusy === "saving" || state.readOnly || !state.threadId || !!state.pending || !state.token || !state.live
      || navigator.onLine === false || state.gatewayReachable === false;
  $("show-actions").disabled = !state.threadId || !state.token || !state.live;
  if ($("show-actions").disabled) closeComposerTools();
  renderTurnProgress();
  renderContextBudget();
}

function focusLiveActivity() {
  state.followTranscript = true;
  renderTranscript();
  const entries = $("transcript-entries");
  const targets = entries.querySelectorAll(".message.assistant, .message.native, .message.tool");
  const target = targets[targets.length - 1];
  (target || entries).scrollIntoView({ behavior: "smooth", block: "end" });
  target?.querySelector("details.thinking-block, .tool-details")?.setAttribute("open", "");
}
function apiError(code) {
  if (code === "UNAUTHENTICATED") return "Browser credential expired, revoked or missing. Check pairing on the workstation.";
  if (code === "DEVICE_TARGET_DENIED") return "This device cannot access that project. Choose an authorized project.";
  if (code === "DEVICE_ACCESS_CHANGED" || code === "DEVICE_READ_ONLY") return "Device access changed. Refresh before continuing.";
  if (code === "THREAD_NOT_EXPOSED") return "This thread is no longer exposed in desktop Zed.";
  if (code === "INSTANCE_UNAVAILABLE") return "Desktop Zed is unavailable. Check that it is running.";
  if (code === "RESYNC_REQUIRED") return "Event history changed. Reloading the native snapshot.";
  if (code === "UNSUPPORTED_CAPABILITY") return "This command is unavailable in this Zed thread.";
  if (code === "REQUEST_CONFLICT") return "That request ID was already used for different content.";
  if (code === "THREAD_BUSY") return "Wait for the current Zed turn to finish before changing its settings.";
  if (code === "STALE_SETTINGS") return "The model or level changed in Zed. Check the new choices before selecting again.";
  if (code === "AGENT_SETTINGS_FAILED") return "The agent could not confirm the change. Check its current selection.";
  if (code === "STALE_SEQUENCE") return "The native thread changed. Refresh it before trying this action again.";
  if (code === "FILE_UNAVAILABLE") return "That file is unavailable or excluded from remote project access.";
  if (code === "UNSUPPORTED_FILE") return "That file type cannot be previewed or attached.";
  if (code === "FILE_TOO_LARGE") return "That file is too large to attach. The limit is 256 KiB for text files.";
  if (code === "PAYLOAD_TOO_LARGE") return "The selected upload is too large. The limit is 1 MiB per file.";
  if (code === "STALE_REVISION") return "The repository changed. Refresh Changes before applying this action.";
  if (code === "DIFF_UNAVAILABLE" || code === "REPOSITORY_UNAVAILABLE") return "The repository diff is unavailable in desktop Zed.";
  if (code === "OPERATION_FAILED") return "Desktop Zed could not complete that Git operation.";
  if (code === "TASK_UNAVAILABLE") return "That configured Zed task is no longer available. Refresh the task list.";
  if (code === "DEBUGGER_UNAVAILABLE") return "That debugger session is no longer available in desktop Zed.";
  if (code === "DEBUGGER_STATE_CONFLICT") return "The debugger changed state before that control could be applied. Refresh and try again.";
  if (code === "APPROVAL_EXPIRED" || code === "APPROVAL_ALREADY_RESOLVED" || code === "STALE_TURN") return "That approval is no longer pending. Refreshing the native thread.";
  if (code === "PAIRING_UNAVAILABLE") return "No active pairing request. Create a fresh pairing link in desktop Zed.";
  if (code === "PAIRING_EXPIRED") return "That pairing link expired. Create a fresh one in desktop Zed.";
  if (code === "PAIRING_INVALID") return "That pairing code is incorrect. Check the code or create a fresh pairing link.";
  if (code === "RATE_LIMITED") return "The gateway cannot add another device. Revoke an old device in desktop Zed first.";
  if (code === "INVALID_SUBSCRIPTION") return "This browser returned an unsupported push subscription.";
  if (code === "PUSH_TEST_PENDING") return "A background test is already scheduled.";
  if (code === "NOTIFICATIONS_DISABLED") return "Enable notifications on this device first.";
  if (code === "SUBSCRIPTION_EXPIRED") return "This browser subscription expired. Disable notifications, then enable them again.";
  if (code === "PUSH_DELIVERY_FAILED") return "The gateway could not reach this browser's push service.";
  return code || "Gateway request failed.";
}

function browserDeviceName(agent = navigator.userAgent || "") {
  const browser = /Edg\//.test(agent) ? "Edge"
    : /Firefox\//.test(agent) ? "Firefox"
      : /(?:Chrome|CriOS)\//.test(agent) ? "Chrome"
        : /Safari\//.test(agent) ? "Safari" : "Browser";
  const platform = /Windows/i.test(agent) ? "Windows"
    : /Android/i.test(agent) ? "Android"
      : /iPhone/i.test(agent) ? "iPhone"
        : /iPad/i.test(agent) ? "iPad"
          : /Macintosh|Mac OS X/i.test(agent) ? "macOS"
            : /Linux/i.test(agent) ? "Linux" : "this device";
  return `${browser} on ${platform}`;
}

async function keepPairingStorage() {
  if (!navigator.storage?.persist) return;
  try { await navigator.storage.persist(); } catch { /* Browser storage remains usable without persistence. */ }
}
async function rpc(method, params = {}, requestId = crypto.randomUUID()) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 20000);
  let response;
  let data;
  try {
    response = await fetch("/v1/rpc", {
      method: "POST", cache: "no-store", redirect: "error", signal: controller.signal,
      headers: { "Content-Type": "application/json", "Authorization": `Bearer ${state.token}` },
      body: JSON.stringify({ version: 1, request_id: requestId, method, params,
        ...(method !== "instance.list" && method !== "machine.metrics" && !method.startsWith("notifications.") && state.targetId ? { target_id: state.targetId } : {}) }),
    });
    data = await response.json();
    const recovered = state.gatewayReachable === false;
    state.gatewayReachable = true;
    if (recovered && state.token && response.ok) {
      renderThreadSettings();
      renderMonitor();
    }
    renderConnectionHealth();
  } catch (cause) {
    if (cause?.name !== "AbortError" && response) {
      state.gatewayReachable = true;
      renderConnectionHealth();
      throw new Error("The gateway returned an unreadable response.");
    }
    const reachable = await checkGatewayHTTPS();
    state.gatewayReachable = reachable;
    renderConnectionHealth();
    const timedOut = cause?.name === "AbortError";
    const error = new Error(reachable
      ? `Zed request ${method} ${timedOut ? "timed out" : "was interrupted"}; gateway HTTPS still responds.`
      : `Gateway HTTPS ${timedOut ? "timed out" : "was interrupted"} during ${method}. Check this device's private route.`);
    error.code = reachable ? "NATIVE_REQUEST_TIMEOUT" : "TRANSPORT_UNAVAILABLE";
    throw error;
  } finally { clearTimeout(timeout); }
  if (response.status === 401) {
    closeEventStream();
    state.token = null; disconnectMachines(); $("workspace-editor").close();
    clearAttachmentDrafts();
    resetActivity();
    resetImages();
    $("monitor").close();
    clearThreadSettings();
    state.instanceId = null;
    state.epoch = null;
    state.threadId = null;
    state.commands = [];
    state.turnId = null;
    state.threadStatus = null;
    resetTranscriptObservation();
    state.threadError = null;
    state.retryStatus = null;
    state.imageRecovery = null;
    state.rewindingImage = false;
    state.errorSignature = null;
    renderAgentHealth();
    safeStore.remove(tokenKey());
    requireManualGatewayVerification();
    document.body.classList.remove("thread-open", "mobile-sessions", "mobile-connections", "mobile-settings");
    $("pair-panel").classList.remove("hidden");
    $("sessions-panel").classList.add("hidden");
    $("settings-panel").classList.add("hidden");
    hideWorkspaceHome();
    document.body.classList.add("pairing");
    $("show-sessions").inert = true;
    closeAgentPicker();
    $("conversation-search").close();
    closeClipboard();
    $("subagent-archive")?.close();
    document.querySelector(".sidebar").scrollTop = 0;
    connection(pairingStatus(), "offline");
  }
  if (!response.ok) {
    const error = new Error(apiError(data.error));
    error.code = data.error;
    error.httpStatus = response.status;
    throw error;
  }
  if (data.version !== 1 || data.request_id !== requestId || (!!data.result === !!data.error)) {
    throw new Error("Gateway response did not match this request.");
  }
  if (data.error) {
    const error = new Error(apiError(data.error.code));
    error.code = data.error.code;
    error.probeRejection = true;
    throw error;
  }
  return data.result;
}

async function checkGatewayHTTPS() {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 5000);
  try {
    const response = await fetch("/v1/gateway", { cache: "no-store", redirect: "error", signal: controller.signal });
    const result = await response.json();
    return response.ok && result.version === 1 && result.gateway_id === state.gatewayId;
  } catch { return false; }
  finally { clearTimeout(timeout); }
}

function closeEventStream(nextState = "idle") {
  if (state.eventReconnectTimer) clearTimeout(state.eventReconnectTimer);
  if (state.eventConnectTimer) clearTimeout(state.eventConnectTimer);
  state.eventReconnectTimer = null;
  state.eventConnectTimer = null;
  const socket = state.eventSocket;
  state.eventSocket = null;
  state.eventThreadId = null;
  state.streamState = nextState;
  document.body.dataset.liveTransport = "polling";
  if (socket && socket.readyState < WebSocket.CLOSING) socket.close(1000, "Client view changed");
  renderConnectionHealth();
}

function startEventStream() {
  if (!state.token || !state.threadId || document.visibilityState === "hidden") return;
  if (state.eventReconnectTimer) return;
  if (state.eventSocket && state.eventThreadId === state.threadId
      && state.eventSocket.readyState <= WebSocket.OPEN) return;
  closeEventStream("connecting");
  const threadId = state.threadId;
  const targetId = state.targetId;
  const url = new URL("/v1/events", location.href);
  url.protocol = location.protocol === "https:" ? "wss:" : "ws:";
  url.searchParams.set("thread_id", threadId);
  url.searchParams.set("after_sequence", String(state.sequence));
  if (targetId) url.searchParams.set("target_id", targetId);
  const socket = new WebSocket(url, ["zedlink-v1", `zedlink-token-${state.token}`]);
  let receivedFirstFrame = false;
  state.streamState = state.streamReconnectAttempt ? "reconnecting" : "connecting";
  document.body.dataset.liveTransport = "connecting";
  state.eventSocket = socket;
  state.eventThreadId = threadId;
  renderConnectionHealth();
  state.eventConnectTimer = setTimeout(() => {
    if (state.eventSocket === socket && !receivedFirstFrame) {
      state.streamState = "timed_out";
      renderConnectionHealth();
      socket.close(4000, "Live update did not deliver an event");
    }
  }, 12000);
  socket.addEventListener("open", () => {
    if (state.eventSocket === socket) {
      state.streamState = "connecting";
      renderConnectionHealth();
    }
  });
  socket.addEventListener("message", (event) => {
    if (state.eventSocket !== socket || state.threadId !== threadId || state.targetId !== targetId) return;
    try {
      const data = JSON.parse(event.data);
      if (data.error) throw Object.assign(new Error(apiError(data.error.code)), { code: data.error.code });
      const result = data.result;
      identity(result);
      if (result.thread_id !== threadId || !Array.isArray(result.events)) throw new Error("Invalid live event response.");
      receivedFirstFrame = true;
      if (state.eventConnectTimer) clearTimeout(state.eventConnectTimer);
      state.eventConnectTimer = null;
      state.streamState = "live";
      state.streamReconnectAttempt = 0;
      state.lastLiveEventAt = Date.now();
      document.body.dataset.liveTransport = "websocket";
      connection("Zed connected · live updates", "online");
      if (Number.isInteger(result.last_sequence)) state.sequence = Math.max(state.sequence, result.last_sequence);
      if (result.events.some((item) => item?.kind === "entry.removed")) {
        resetImages();
        state.renderedEntries = [];
        state.renderedEntryStart = 0;
        state.totalEntries = 0;
        $("transcript-entries").replaceChildren();
      }
      if (result.events.length || (state.threadStatus && state.threadStatus !== "Idle"
          && Date.now() - state.lastSnapshotAt >= 2500)) {
        refreshSnapshot().catch((error) => notice(error.message));
      }
    } catch (error) {
      if (error.code === "UNAUTHENTICATED") {
        state.token = null; disconnectMachines(); $("workspace-editor").close();
        clearAttachmentDrafts();
        resetActivity();
        resetImages();
        $("monitor").close();
        clearThreadSettings();
        renderThreadSettings();
        safeStore.remove(tokenKey());
      }
      if (error.code === "INSTANCE_UNAVAILABLE") connection("Zed unavailable", "offline");
      else {
        state.streamState = "reconnecting";
        renderConnectionHealth();
      }
      socket.close();
    }
  });
  socket.addEventListener("close", () => {
    if (state.eventSocket !== socket) return;
    if (state.eventConnectTimer) clearTimeout(state.eventConnectTimer);
    state.eventConnectTimer = null;
    state.eventSocket = null;
    state.eventThreadId = null;
    document.body.dataset.liveTransport = "polling";
    if (state.token && state.threadId === threadId && document.visibilityState !== "hidden") {
      state.streamReconnectAttempt += 1;
      if (state.streamState !== "timed_out") state.streamState = "reconnecting";
      const delay = Math.min(10000, 800 * (2 ** Math.min(state.streamReconnectAttempt, 4)));
      state.eventReconnectTimer = setTimeout(() => {
        state.eventReconnectTimer = null;
        startEventStream();
      }, delay);
    } else {
      state.streamState = document.visibilityState === "hidden" ? "paused" : "idle";
    }
    renderConnectionHealth();
  });
  socket.addEventListener("error", () => { /* Close triggers bounded polling and reconnect. */ });
}

async function loadGateway() {
  $("monitor").close();
  $("model-picker").close();
  const retry = $("retry-gateway");
  const retryHadFocus = document.activeElement === retry;
  retry.disabled = true;
  $("verify-gateway").disabled = true;
  state.gatewayVerified = false;
  $("pair-button").disabled = true;
  let discovered = false;
  const pairingLink = new URLSearchParams(location.hash.slice(1));
  const oneScanCode = pairingLink.get("pair");
  const expectedFromLink = pairingLink.get("gateway");
  if (oneScanCode) history.replaceState(null, "", location.pathname + location.search);
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 20000);
  try {
    const response = await fetch("/v1/gateway", { cache: "no-store", redirect: "error", signal: controller.signal });
    const result = await response.json();
    if (!response.ok || result.version !== 1 || typeof result.gateway_id !== "string") {
      throw new Error("Unsupported gateway identity response.");
    }
    discovered = true;
    state.gatewayReachable = true;
    state.gatewayId = result.gateway_id;
    state.hasInbox = result.gateway_capabilities?.includes("notifications.inbox") === true;
    $("gateway-id").textContent = result.gateway_id;
    $("mobile-gateway-id").textContent = result.gateway_id;
    $("pair-origin").textContent = location.origin;
    $("expected-id").value = result.gateway_id;
    const routeOrigins = Array.isArray(result.route_origins)
      ? result.route_origins.filter((origin) => typeof origin === "string" && origin.startsWith("https://")) : [];
    const routeElement = $("gateway-route-addresses");
    if (routeElement) {
      routeElement.replaceChildren(...(routeOrigins.length ? routeOrigins : [location.origin]).map((origin, index) => {
        const link = document.createElement("a");
        link.href = origin;
        link.textContent = origin === location.origin ? `${origin} (current)` : origin;
        link.rel = "noreferrer";
        if (index) link.className = "route-address-next";
        return link;
      }));
    }
    requireManualGatewayVerification();
    document.body.classList.toggle("sidebar-collapsed", safeStore.read(sidebarKey()) === "true");
    updateSidebarToggle();
    if (expectedFromLink) {
      $("expected-id").value = expectedFromLink;
      if (expectedFromLink !== result.gateway_id) {
        throw new Error("The gateway identity differs from the desktop pairing link. Do not enter a code.");
      }
      acceptLinkedGateway();
    }
    retry.classList.add("hidden");
    $("verify-gateway").disabled = false;
    if (retryHadFocus && [retry, document.body].includes(document.activeElement)) {
      $("verify-gateway").focus({ preventScroll: true });
    }
    notice("");
    const token = safeStore.read(tokenKey());
    if (token) {
      state.token = token;
      await connect();
    } else if (oneScanCode) {
      if (pairingLink.get("v") !== "1" || !expectedFromLink || !/^[0-9]{10}$/.test(oneScanCode)) {
        throw new Error("Invalid one-scan pairing link. Use the manual 10-digit code instead.");
      }
      connection("Pairing this browser…");
      $("pair-button").disabled = true;
      try {
        await pairBrowser(oneScanCode, browserDeviceName());
      } catch (error) {
        connection(pairingStatus());
        notice(`Automatic pairing failed: ${error.message} Enter a fresh code from the workstation.`);
      } finally { $("pair-button").disabled = !state.gatewayVerified; }
    } else {
      connection(pairingStatus());
    }
  } catch (error) {
    state.gatewayReachable = discovered;
    retry.classList.toggle("hidden", discovered);
    connection(error.message.includes("gateway identity differs") ? "Gateway identity mismatch"
      : error.message.includes("pairing link") ? "Pairing link invalid" : "Gateway unavailable", "offline");
    notice(error?.name === "AbortError"
      ? "Gateway discovery timed out. Check this device's private route and retry."
      : error instanceof TypeError ? "Could not reach the gateway. Check your private connection, then retry."
        : error.message);
  } finally {
    clearTimeout(timeout);
    retry.disabled = false;
  }
}

async function pairBrowser(code, deviceName) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 20000);
  let response;
  let result;
  try {
    response = await fetch("/v1/pair", {
      method: "POST", cache: "no-store", redirect: "error", signal: controller.signal,
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code, device_name: deviceName }),
    });
    result = await response.json();
    state.gatewayReachable = true;
  } catch (cause) {
    state.gatewayReachable = false;
    renderConnectionHealth();
    throw new Error(cause?.name === "AbortError"
      ? "Pairing timed out. Check the private route, then use a fresh one-time code if this code was consumed."
      : "The gateway connection was interrupted while pairing.");
  } finally { clearTimeout(timeout); }
  renderConnectionHealth();
  if (!response.ok) throw new Error(apiError(result.error));
  if (result.gateway_id !== state.gatewayId || !/^[0-9a-f]{64}$/.test(result.token)) {
    throw new Error("Pairing identity or token was invalid.");
  }
  state.token = result.token;
  const remembered = safeStore.write(tokenKey(), result.token);
  await keepPairingStorage();
  $("pair-code").value = "";
  notice(remembered ? "" : "This browser did not allow persistent storage; pairing may be needed after this tab closes.");
  await connect();
}

function workspaceList(name) {
  try {
    const stored = JSON.parse(safeStore.read(targetKey() + "." + name));
    if (Array.isArray(stored)) return stored.filter(id => typeof id === "string");
  } catch { /* Ignore invalid device-local preferences. */ }
  return [];
}
function rankedWorkspaces() {
  const stars = workspaceList("favorites"), recent = workspaceList("recent");
  return state.targets.map(target => {
    const id = target.target_id, favorite = stars.includes(id), index = recent.indexOf(id);
    const prefix = favorite ? "★ " : index >= 0 ? "↺ " : "";
    return { ...target, display: prefix + target.label, favorite, recent: index >= 0,
      rank: (target.available && !target.stale ? 0 : 100) + (favorite ? 0 : 20) + (index < 0 ? 10 : index) };
  }).sort((a,b) => a.rank - b.rank || a.label.localeCompare(b.label));
}
$("favorite-project").onclick = () => {
  const id = state.targetId, stars = workspaceList("favorites");
  if (!id) return;
  safeStore.write(targetKey() + ".favorites", JSON.stringify(stars.includes(id) ? stars.filter(k => k !== id) : [...stars,id]));
  renderTargets();
};
function renderTargets() {
  const select = $("target-select");
  select.replaceChildren();
  const projects = rankedWorkspaces();
  const star = $("favorite-project");
  const favorite = workspaceList("favorites").includes(state.targetId);
  star.setAttribute("aria-pressed", String(favorite));
  star.textContent = favorite ? "★" : "☆";
  star.disabled = !state.targetId;
  const shortcuts = $("project-shortcuts");
  shortcuts.replaceChildren();
  for (const target of projects) {
    const option = new Option(target.display + (target.available ? "" : " · unavailable"), target.target_id);
    option.disabled = !target.available || !!target.stale;
    select.append(option);
    if (option.disabled || !(target.favorite || target.recent) || target.target_id === state.targetId || shortcuts.childElementCount >= 3) continue;
    const button = document.createElement("button");
    button.textContent = target.display;
    button.title = (target.favorite ? "Favorite" : "Recent") + " · " + target.label;
    button.onclick = () => {
      select.value = target.target_id;
      select.dispatchEvent(new Event("change"));
    };
    shortcuts.append(button);
  }
  select.value = state.targetId || "";
  $("target-field").classList.toggle("hidden", state.targets.length < 2 && state.targets.some(t => t.target_id === state.targetId));
  const selected = state.targets.find((target) => target.target_id === state.targetId);
  $("target-help").textContent = selected?.available
    ? state.readOnly ? "View-only device" : ""
    : "This Zed instance is currently unavailable.";
  $("connection-target").textContent = selected?.label || "Not selected";
}

function resetTargetSession() {
  clearAttachmentDrafts();
  saveWorkspaceView();
  closeEventStream();
  state.instanceId = null;
  state.epoch = null;
  state.capabilities = [];
  state.commands = [];
  state.threads = [];
  state.threadId = null;
  state.projectLabel = "";
  resetConversationWorkspace();
  state.turnId = null;
  state.threadStatus = null;
  resetTranscriptObservation();
  state.threadError = null;
  state.retryStatus = null;
  clearThreadSettings();
  state.createOptions = null;
  agentOptionsRequest += 1;
  closeAgentPicker();
  state.pending = null;
  $("prompt").value = "";
  state.sequence = 0;
  resetImages();
  state.renderedEntries = [];
  state.renderedThreadId = null;
  state.renderedEntryStart = 0;
  state.transcriptWindowStart = null;
  state.followTranscript = true;
  state.totalEntries = 0;
  state.subagents = [];
  state.approvals = [];
  state.terminals = [];
  state.selectedTerminalId = null;
  state.terminalSnapshot = null;
  state.taskCatalog = [];
  state.debuggerCatalog = [];
  state.debuggerSessions = [];
  $("transcript-entries").replaceChildren();
  renderThreads();
  renderCommands();
  renderSubagents([]);
  renderApprovals([]);
  renderTaskCatalog();
  renderDebugger();
  renderAgentHealth();
  renderThreadSettings();
  renderEmptyWorkspace();
  updateComposerAction();
  document.body.classList.remove("thread-open", "mobile-sessions");
}

let connectGeneration = 0;
let lastOverviewAt = 0;
let overviewRevision = 0;
const syncTimes = new Map();

function mergeOverview(targets) {
  const now = Date.now();
  return targets.map(target => {
    const previous = state.targets.find(row => row.target_id === target.target_id);
    if (target.available && Array.isArray(target.threads)) {
      syncTimes.set(target.target_id, now);
    } else if (target.available && previous?.instance_id && previous.instance_id === target.instance_id &&
               previous.epoch === target.epoch && Array.isArray(previous.threads)) {
      return {...target, threads: previous.threads, stale: true};
    }
    return target;
  });
}

async function refreshOverview() {
  if (Date.now() - lastOverviewAt < 5000) return;
  lastOverviewAt = Date.now();
  const generation = connectGeneration;
  const gateway = state.gatewayId;
  const revision = ++overviewRevision;
  if (state.hasInbox || $("monitor").open) void refreshActivity();
  try {
    const registry = await rpc("instance.list", { include_sessions: true });
    if (generation !== connectGeneration || gateway !== state.gatewayId || !state.token || !Array.isArray(registry.targets)) return;
    if (revision !== overviewRevision) return;
    const offline = registry.targets.filter(row => !row.available &&
      state.targets.some(old => old.target_id === row.target_id && old.available));
    state.targets = mergeOverview(registry.targets);
    if (offline.length && !$("notice").textContent) {
      notice(offline.map(row => row.label).join(", ") + " went offline. Check the desktop Zed window.");
    }
    const previousRole = state.readOnly;
    state.host = {...registry.host, catalog: registry.desktop_projects, providers: registry.push_providers};
    state.readOnly = !!registry.read_only;
    if (previousRole !== state.readOnly) {
      renderThreadSettings();
      updateComposerAction();
    }
    renderTargets();
    renderThreads();
    renderInboxEvents();
  } catch {
    if (generation !== connectGeneration || gateway !== state.gatewayId) return;
    if (revision !== overviewRevision) return;
    state.targets = state.targets.map(target => ({...target, stale: true}));
    renderThreads();
  }
}

async function connect(destination = null) {
  const generation = ++connectGeneration;
  if (!state.token) return;
  connection("Connecting…");
  document.body.classList.remove("pairing");
  $("show-sessions").inert = false;
  $("pair-panel").classList.add("hidden");
  $("sessions-panel").classList.toggle("hidden", !$("settings-panel").classList.contains("hidden"));
  refreshNotifications().catch(() => renderNotificationState("unavailable"));
  try {
    const registry = await rpc("instance.list", { include_sessions: true });
    if (generation !== connectGeneration) return;
    lastOverviewAt = Date.now();
    if (!Array.isArray(registry.targets) || !registry.targets.length) {
      throw new Error("This gateway has no configured Zed targets.");
    }
    state.host = {...registry.host, catalog: registry.desktop_projects, providers: registry.push_providers};
    state.readOnly = !!registry.read_only;
    state.targets = mergeOverview(registry.targets.filter(target => typeof target.target_id === "string" && typeof target.label === "string"));
    const eventID = new URLSearchParams(location.search).get("event");
    if (eventID) {
      history.replaceState(null, "", location.pathname);
      const feed = await refreshActivity();
      if (generation !== connectGeneration) return;
      const event = feed?.events.find(row => row.id === eventID);
      if (event) destination = activityDestination(event);
      if (!destination) {
        resetTargetSession();
        renderTargets();
        renderThreads();
        connection("Select a shared session");
        notice("This alert has expired or its session is no longer shared.");
        return;
      }
    } else if (state.hasInbox) {
      void refreshActivity();
    }
    const requestedTarget = new URLSearchParams(location.search).get("target");
    const savedTarget = safeStore.read(targetKey());
    const preferred = destination?.target_id || requestedTarget || state.targetId || savedTarget || registry.default_target_id;
    const selected = preferred ? state.targets.find((target) => target.target_id === preferred) : state.targets[0];
    if (!selected) {
      resetTargetSession();
      state.targetId = preferred;
      renderTargets();
      renderThreads();
      throw new Error("Saved workspace removed. Choose a workspace in Connections.");
    }
    if (state.targetId && state.targetId !== selected.target_id) resetTargetSession();
    state.targetId = selected.target_id;
    safeStore.write(targetKey(), state.targetId);
    renderTargets();
    renderThreads();
    if (firstLanding && !destination && !state.readOnly && state.host.catalog?.length &&
        !state.targets.some(target => target.available) && !state.pending && !pendingCreation() &&
        !document.body.classList.contains("mobile-settings") && !document.querySelector("dialog[open]")) {
      firstLanding = false;
      showWorkspaceHome();
    }
    const info = await rpc("instance.info");
    if (generation !== connectGeneration) return;
    if (destination && (destination.target_id !== selected.target_id || destination.instance_id !== info.instance_id || destination.epoch !== info.epoch)) {
      throw new Error("Workspace changed. Refresh and choose the session again.");
    }
    if (typeof info.instance_id !== "string" || typeof info.epoch !== "string") {
      throw new Error("Invalid Zed instance identity.");
    }
    const changed = state.instanceId && (state.instanceId !== info.instance_id || state.epoch !== info.epoch);
    state.instanceId = info.instance_id;
    state.epoch = info.epoch;
    state.readOnly = !!info.read_only;
    const recent = workspaceList("recent");
    if (recent[0] !== state.targetId) {
      safeStore.write(targetKey() + ".recent", JSON.stringify([state.targetId,...recent.filter(id => id !== state.targetId)].slice(0,8)));
      renderTargets();
    }
    state.capabilities = Array.isArray(info.capabilities) ? info.capabilities : [];
    showCreateAvailability();
    if (changed) {
      clearAttachmentDrafts();
      closeEventStream();
      resetImages();
      state.threadId = null;
      resetConversationWorkspace();
      state.commands = [];
      renderCommands();
      state.turnId = null;
      state.threadStatus = null;
      resetTranscriptObservation();
      state.threadError = null;
      state.retryStatus = null;
      state.imageRecovery = null;
      state.rewindingImage = false;
      renderAgentHealth();
      clearThreadSettings();
      updateComposerAction();
      renderThreadSettings();
      document.body.classList.remove("thread-open", "mobile-sessions");
      state.sequence = 0;
      notice("Desktop Zed restarted. Select an exposed thread again; uncertain sends were not repeated.");
    }
    $("host-label").textContent = `${info.project ? `Project · ${info.project} · ` : ""}Zed instance ${info.instance_id.slice(0, 8)}…`;
    state.projectLabel = info.project ? String(info.project).split(/[\\/]/).filter(Boolean).pop() : "Approved project";
    renderWorkspaceIdentity();
    const prior = safeStore.read(pendingKey());
    if (prior && !state.pending) {
      try { state.pending = { ...JSON.parse(prior), text: null }; } catch { safeStore.remove(pendingKey()); }
      if (state.pending) delivery("A previous message may have reached Zed. Check the conversation before continuing.", true);
    }
    await loadThreads();
    if (generation !== connectGeneration) return;
    const requestedThread = destination?.thread_id || new URLSearchParams(location.search).get("thread");
    if (requestedThread && !state.threads.some(thread => thread.thread_id === requestedThread)) {
      throw new Error("Session is no longer exposed. Choose another session.");
    }
    if (requestedThread && state.threads.some((thread) => thread.thread_id === requestedThread)) {
      await selectThread(requestedThread, destination);
      if (generation !== connectGeneration) return;
      history.replaceState(null, "", location.pathname);
    }
    if (generation !== connectGeneration) return;
    if (!state.threadId) {
      const selected = preferredSession(state.threads, safeStore.read(selectedThreadKey()), state.pending?.threadId);
      if (selected) await selectThread(selected.thread_id);
    }
    if (state.threadId) startEventStream();
    connection(state.eventSocket?.readyState === WebSocket.OPEN ? "Zed connected · live updates" : "Zed connected · polling", "online");
    offerMachineCounts();
    if (firstLanding) {
      firstLanding = false;
      if (!destination && !requestedThread && !state.pending && !pendingCreation() && !state.creatingThread &&
          !document.body.classList.contains("mobile-settings") && !document.querySelector("dialog[open]")) showWorkspaceHome();
    }
  } catch (error) {
    if (generation !== connectGeneration) return;
    connection("Zed unavailable", "offline");
    notice(`Pairing is saved. ${error.message} Refresh when desktop Zed is ready.`);
  }
}

async function loadThreads() {
  void refreshOverview();
  const scope = JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch]);
  const result = await rpc("thread.list");
  if (scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
  identity(result);
  if (!Array.isArray(result.threads)) throw new Error("Invalid thread list.");
  const priorSelected = state.threads.find((thread) => thread.thread_id === state.threadId);
  const nextSelected = result.threads.find((thread) => thread.thread_id === state.threadId);
  const priorHealth = priorSelected ? JSON.stringify([
    priorSelected.status, priorSelected.current_turn_id, priorSelected.had_error,
    priorSelected.agent_error, priorSelected.retry_status,
  ]) : null;
  const nextHealth = nextSelected ? JSON.stringify([
    nextSelected.status, nextSelected.current_turn_id, nextSelected.had_error,
    nextSelected.agent_error, nextSelected.retry_status,
  ]) : null;
  for (const thread of result.threads) {
    if (scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
    const key = sessionKey(thread);
    const cached = sessionSummaryCache.get(key);
    if (Number.isInteger(thread.approval_count) && Number.isInteger(thread.input_count)) {
      sessionSummaryCache.delete(key);
    } else if (cached && Date.now() - cached.at < 5000 && cached.turn === thread.current_turn_id && cached.status === thread.status && cached.epoch === state.epoch) {
      thread.approval_count = cached.approvals; thread.input_count = cached.inputs;
    } else {
      const params = { ...baseInstanceParams(), thread_id: thread.thread_id };
      if (state.capabilities.includes("thread.approvals")) {
        const result = await rpc("thread.approvals", params);
        if (scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
        thread.approval_count = Array.isArray(result.approvals) ? result.approvals.length : null;
      }
      if (state.capabilities.includes("thread.elicitations")) {
        const result = await rpc("thread.elicitations", params);
        if (scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
        thread.input_count = Array.isArray(result.elicitations) ? result.elicitations.filter((row) => row.status === "pending").length : null;
      }
      sessionSummaryCache.set(key, { at: Date.now(), epoch: state.epoch, turn: thread.current_turn_id, status: thread.status, approvals: thread.approval_count, inputs: thread.input_count });
    }
    const signature = sessionStamp(thread, state.epoch);
    if (sessionObserved.has(key) && sessionObserved.get(key) !== signature && state.threadId !== thread.thread_id) sessionUpdated.add(key);
    sessionObserved.set(key, signature);
  }
  state.threads = result.threads;
  for (const id of attachmentDrafts.keys()) {
    if (!state.threads.some(t => t.thread_id === id)) attachmentDrafts.delete(id);
  }
  state.lastThreadsAt = Date.now();
  if (state.threadId && nextSelected) {
    const title = selectedThreadTitle(state.threadId);
    if ($("thread-title").textContent !== title) $("thread-title").textContent = title;
    $("thread-title").title = title;
  }
  renderThreads();
  if (state.threadId && !state.threads.some((thread) => thread.thread_id === state.threadId)) {
    closeEventStream();
    clearCurrentFiles();
    state.threadId = null;
    resetConversationWorkspace();
    safeStore.remove(selectedThreadKey());
    state.commands = [];
    renderCommands();
    state.turnId = null;
    state.threadStatus = null;
    resetTranscriptObservation();
    state.threadError = null;
    state.retryStatus = null;
    state.imageRecovery = null;
    state.rewindingImage = false;
    renderAgentHealth();
    clearThreadSettings();
    updateComposerAction();
    renderThreadSettings();
    document.body.classList.remove("thread-open", "mobile-sessions");
    state.sequence = 0;
    resetImages();
    state.renderedEntries = [];
    state.renderedThreadId = null;
    state.renderedEntryStart = 0;
    state.totalEntries = 0;
    state.activitySignature = null;
    state.activityBusy = false;
    state.subagents = [];
    state.subagentsSignature = null;
    state.stoppingSubagent = null;
    state.approvals = [];
    $("transcript-entries").replaceChildren();
    $("activity").classList.add("hidden");
    renderSubagents([]);
    renderApprovals([]);
    $("prompt").disabled = true;
    $("thread-title").textContent = "Agent session";
    renderSelectedAgent();
    $("thread-state").textContent = "No session";
    $("thread-state").className = "state-pill";
    renderEmptyWorkspace();
    notice("The selected thread is no longer exposed in desktop Zed.");
  } else if (state.threadId && priorHealth !== null && priorHealth !== nextHealth) {
    await refreshSnapshot();
  }
}

const pendingCreations = new Map();
function pendingCreation() {
  try {
    const key = `zedlink.pendingCreation.${targetScope()}`;
    const saved = pendingCreations.get(key) || JSON.parse(safeStore.read(key));
    return saved?.scope === agentPickerScope() && typeof saved.requestId === "string"
      && typeof saved.params?.agent_id === "string" ? saved : null;
  } catch { return null; }
}
async function createSession(agentId) {
  if (state.creatingThread || !state.capabilities.includes("thread.create")) return;
  const pending = pendingCreation();
  const requestId = pending?.requestId || crypto.randomUUID();
  const scope = agentPickerScope();
  if (!state.live || (!pending && (state.createOptions?.scope !== scope || !state.createOptions.agents.some(agent => agent.id === agentId)))) return;
  const params = pending?.params || { instance_id: state.instanceId, epoch: state.epoch, title: null, agent_id: agentId };
  const agentName = pending?.agentName || state.createOptions.agents.find(agent => agent.id === agentId).name;
  const creationKey = `zedlink.pendingCreation.${targetScope()}`;
  const creation = { scope, requestId, params, agentName };
  pendingCreations.set(creationKey, creation);
  safeStore.write(creationKey, JSON.stringify(creation));
  state.creatingThread = true;
  $("create-session").disabled = true;
  showCreateAvailability();
  renderAgentPicker();
  $("new-session-help").textContent = `Starting ${agentName} in Zed…`;
  try {
    for (let attempt = 0; attempt < 120; attempt += 1) {
      if (scope !== agentPickerScope()) return;
      const result = await rpc("thread.create", params, requestId);
      if (scope !== agentPickerScope()) return;
      if (result.outcome === "ready" && typeof result.thread_id === "string") {
        pendingCreations.delete(creationKey);
        safeStore.remove(creationKey);
        closeAgentPicker();
        await loadThreads();
        if (scope !== agentPickerScope()) return;
        await selectThread(result.thread_id);
        notice("");
        return;
      }
      if (result.outcome !== "creating") throw new Error("Zed returned an invalid creation state.");
      await new Promise((resolve) => setTimeout(resolve, 500));
    }
    throw new Error("Zed is still connecting. Retry to check the same chat without starting another.");
  } catch (error) {
    if (["INVALID_REQUEST", "UNSUPPORTED_CAPABILITY", "INSTANCE_UNAVAILABLE", "RATE_LIMITED", "REQUEST_CONFLICT"].includes(error.code)) {
      pendingCreations.delete(creationKey);
      safeStore.remove(creationKey);
    }
    if (scope === agentPickerScope()) $("new-session-help").textContent = `Could not confirm the chat: ${error.message}`;
  } finally {
    state.creatingThread = false;
    renderAgentPicker();
    showCreateAvailability();
  }
}

function agentPickerScope() {
  return JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch]);
}
let agentOptionsRequest = 0;
let agentPickerAnchor = null;
let agentPickerMode = "switch";
function agentDestination(agentId) {
  if (state.threadId && selectedAgent().id === agentId) return state.threadId;
  const seen = sessionSeen();
  return state.threads.filter(thread => normalizeAgent(thread.agent).id === agentId)
    .sort((a, b) => (Number(seen[b.thread_id]) || 0) - (Number(seen[a.thread_id]) || 0))[0]?.thread_id || null;
}
function renderAgentPicker() {
  const pending = pendingCreation();
  const available = state.createOptions?.scope === agentPickerScope();
  const agents = available ? state.createOptions.agents : [];
  const list = $("agent-picker-options");
  const workspace = $("create-workspace");
  $("create-workspace-field").hidden = agentPickerMode !== "new" || state.targets.length < 2;
  workspace.disabled = state.creatingThread || !!pending;
  const choices = rankedWorkspaces().map(row => [row.target_id, row.display, !!row.available && !row.stale]);
  const key = JSON.stringify(choices);
  if (workspace.dataset.choices !== key) {
    workspace.dataset.choices = key;
    workspace.replaceChildren(...choices.map(([id, label, available]) => {
      const option = new Option(label + (available ? "" : " · unavailable"), id);
      option.disabled = !available;
      return option;
    }));
  }
  workspace.value = state.targetId || "";
  $("agent-picker-title").textContent = agentPickerMode === "new" ? "New chat with" : "Switch agent";
  $("create-session").classList.toggle("hidden", !pending);
  $("create-session").disabled = !pending || state.creatingThread || !state.live || !state.capabilities.includes("thread.create");
  $("create-session").textContent = state.creatingThread ? "Starting…" : "Check / retry creation";
  $("agent-picker-refresh").disabled = state.creatingThread || !!pending;
  $("agent-picker-settings").disabled = !state.threadId || state.creatingThread;
  const signature = JSON.stringify([agentPickerScope(), agents, state.threadId, selectedAgent(), agentPickerMode,
    state.live, state.creatingThread, pending, state.capabilities.includes("thread.create"),
    sessionSeen(), state.threads.map(t => [t.thread_id, t.title, t.agent])]);
  if (list.dataset.signature !== signature) {
    list.dataset.signature = signature;
    list.replaceChildren();
    for (const [kind, label] of [["zed", "Built in"], ["external_acp", "External agents"]]) {
      const matches = agents.filter(agent => agent.kind === kind);
      if (!matches.length) continue;
      const group = document.createElement("div"); group.setAttribute("role", "group"); group.setAttribute("aria-label", label);
      const heading = document.createElement("div"); heading.className = "agent-picker-group"; heading.textContent = label; group.append(heading);
      for (const agent of matches) {
        const destination = agentPickerMode === "switch" ? agentDestination(agent.id) : null;
        const current = destination === state.threadId && !!state.threadId;
        const button = document.createElement("button"); button.type = "button"; button.dataset.agentId = agent.id;
        button.setAttribute("role", "menuitem");
        if (current) button.setAttribute("aria-current", "true");
        button.disabled = state.creatingThread || !state.live || (!destination && (!!pending || !state.capabilities.includes("thread.create")));
        const name = document.createElement("strong"); name.textContent = agent.name;
        const detail = document.createElement("small"); detail.textContent = current ? "Current conversation"
          : destination ? `Continue · ${state.threads.find(t => t.thread_id === destination)?.title || "Untitled chat"}` : "Start a new conversation";
        const copy = document.createElement("span");
        copy.className = "agent-picker-copy";
        copy.append(name, detail);
        button.append(agentImageElement(agent), copy);
        button.addEventListener("click", () => {
          if (button.disabled || signature !== list.dataset.signature) return;
          if (destination) { closeAgentPicker(); openSessionFromHistory(destination); }
          else createSession(agent.id);
        });
        group.append(button);
      }
      list.append(group);
    }
  }
  positionAgentPicker();
}
async function loadCreateOptions() {
  const request = ++agentOptionsRequest;
  const scope = agentPickerScope();
  state.createOptions = null;
  $("new-session-help").textContent = "Loading agents from Zed…";
  renderAgentPicker();
  try {
    if (!state.live) throw new Error("Reconnect to Zed to discover its agents.");
    if (!state.capabilities.includes("thread.create.options")) throw new Error("Update patched Zed to discover agents. Existing chats remain in History.");
    const result = await rpc("thread.create.options", { instance_id: state.instanceId, epoch: state.epoch });
    if (request !== agentOptionsRequest || scope !== agentPickerScope()) return;
    identity(result);
    if (!Array.isArray(result.agents)) throw new Error("Zed did not return its configured agents.");
    const seen = new Set();
    const agents = result.agents.filter(agent => {
      if (!agent || typeof agent.id !== "string" || !agent.id || typeof agent.name !== "string" || !agent.name || !["zed", "external_acp"].includes(agent.kind) || seen.has(agent.id)) return false;
      seen.add(agent.id); return true;
    }).sort((a, b) => a.name.localeCompare(b.name));
    if (!agents.length) throw new Error("No agents were reported by Zed.");
    state.createOptions = { ...result, agents, scope };
    $("new-session-help").textContent = state.capabilities.includes("thread.create")
      ? "Each agent keeps its own conversations."
      : "Enable session creation in Zed to start new chats.";
  } catch (error) {
    if (request !== agentOptionsRequest || scope !== agentPickerScope()) return;
    $("new-session-help").textContent = error.message;
  }
  if (request === agentOptionsRequest && scope === agentPickerScope()) {
    renderAgentPicker();
    if (!$("agent-picker").classList.contains("hidden") && [agentPickerAnchor, $("agent-picker")].includes(document.activeElement)) $("agent-picker").querySelector("button:not(:disabled):not(.hidden)")?.focus({ preventScroll: true });
  }
}
function closeAgentPicker(restoreFocus = false) {
  $("agent-picker").classList.add("hidden");
  agentPickerAnchor?.setAttribute("aria-expanded", "false");
  if (restoreFocus && agentPickerAnchor?.isConnected) agentPickerAnchor.focus({ preventScroll: true });
}
function positionAgentPicker() {
  const menu = $("agent-picker");
  if (menu.classList.contains("hidden") || !agentPickerAnchor) return;
  const anchor = agentPickerAnchor.getBoundingClientRect();
  const top = window.visualViewport?.offsetTop || 0;
  const bottom = top + (window.visualViewport?.height || innerHeight);
  const above = Math.max(0, anchor.top - top - 16), below = Math.max(0, bottom - anchor.bottom - 16);
  const width = Math.min(360, innerWidth - 24);
  menu.style.width = `${width}px`;
  menu.style.maxHeight = `${Math.min(520, Math.max(above, below))}px`;
  menu.style.left = `${Math.max(12, Math.min(anchor.right - width, innerWidth - width - 12))}px`;
  menu.style.top = below >= above ? `${anchor.bottom + 8}px` : `${Math.max(top + 8, anchor.top - menu.getBoundingClientRect().height - 8)}px`;
}
function openAgentPicker(event) {
  const source = event?.currentTarget;
  const anchor = source && ["new-session", "empty-create", "composer-settings"].includes(source.id) ? source : $("composer-settings");
  if (!$("agent-picker").classList.contains("hidden") && anchor === agentPickerAnchor) { closeAgentPicker(true); return; }
  closeAgentPicker();
  agentPickerAnchor = anchor;
  agentPickerMode = ["new-session", "empty-create"].includes(anchor.id) ? "new" : "switch";
  $("thread-details").open = false;
  closeComposerTools();
  $("agent-picker").classList.remove("hidden");
  anchor.setAttribute("aria-expanded", "true");
  $("agent-picker").focus({ preventScroll: true });
  const pending = pendingCreation();
  if (pending) {
    $("new-session-help").textContent = `Awaiting ${pending.agentName}. Retry checks the same chat without creating another.`;
    renderAgentPicker();
  } else if (state.creatingThread) renderAgentPicker();
  else loadCreateOptions();
  positionAgentPicker();
}
$("create-workspace").addEventListener("change", async event => {
  const target = state.targets.find(row => row.target_id === event.target.value);
  if (!target?.available || target.stale || !target.instance_id || !target.epoch ||
      target.target_id === state.targetId || state.creatingThread || pendingCreation()) return;
  if (!canSwitchWorkspace()) {
    event.target.value = state.targetId;
    return;
  }
  resetTargetSession();
  history.replaceState(null, "", location.pathname);
  const next = connect({target_id: target.target_id, instance_id: target.instance_id, epoch: target.epoch});
  const generation = connectGeneration;
  await next;
  if (generation !== connectGeneration || !state.live || state.targetId !== target.target_id) return;
  if ($("new-session").disabled) return notice("Enable session creation for this workspace in desktop Zed.");
  openAgentPicker({currentTarget: $("new-session")});
});
$("agent-picker").addEventListener("keydown", event => {
  if (event.target === $("create-workspace")) return;
  if (event.key === "Escape") { event.preventDefault(); closeAgentPicker(true); return; }
  if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
  event.preventDefault();
  const buttons = [...$("agent-picker").querySelectorAll("button:not(:disabled)")].filter(b => !b.classList.contains("hidden"));
  const index = buttons.indexOf(document.activeElement);
  const next = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1
    : index < 0 ? 0 : (index + (event.key === "ArrowUp" ? -1 : 1) + buttons.length) % buttons.length;
  buttons[next]?.focus();
});
$("agent-picker").addEventListener("focusout", event => {
  if (event.relatedTarget && !$("agent-picker").contains(event.relatedTarget) && event.relatedTarget !== agentPickerAnchor) closeAgentPicker();
});
document.addEventListener("pointerdown", event => {
  if (!$("agent-picker").contains(event.target) && !agentPickerAnchor?.contains(event.target)) closeAgentPicker();
});
window.addEventListener("resize", positionAgentPicker);
window.visualViewport?.addEventListener("resize", positionAgentPicker);

function validAgentError(error) {
  if (!error || typeof error !== "object") return null;
  if (typeof error.title !== "string" || typeof error.message !== "string") return null;
  const unsupportedImage = /image input/i.test(error.message) && /vision/i.test(error.message);
  return {
    kind: unsupportedImage ? "unsupported_image_input" : typeof error.kind === "string" ? error.kind : "agent_error",
    title: unsupportedImage ? "Image input unavailable" : error.title,
    message: error.message,
    retrying: unsupportedImage ? false : error.retrying === true,
  };
}

function validRetryStatus(retry) {
  if (!retry || typeof retry !== "object") return null;
  if (!Number.isInteger(retry.attempt) || !Number.isInteger(retry.max_attempts)) return null;
  return {
    lastError: typeof retry.last_error === "string" ? retry.last_error : "The model request failed.",
    attempt: retry.attempt,
    maxAttempts: retry.max_attempts,
    nextAttemptMs: Number.isFinite(retry.next_attempt_in_ms) ? Math.max(0, retry.next_attempt_in_ms) : 0,
  };
}

function validImageRecovery(recovery) {
  if (!recovery || typeof recovery !== "object") return null;
  if (typeof recovery.client_user_message_id !== "string" || !recovery.client_user_message_id) return null;
  if (!Number.isInteger(recovery.entry_index) || !Number.isInteger(recovery.entries_removed)) return null;
  return {
    clientUserMessageId: recovery.client_user_message_id,
    entryIndex: recovery.entry_index,
    entriesRemoved: recovery.entries_removed,
  };
}

function renderAgentHealth() {
  const panel = $("agent-health");
  const retry = state.retryStatus;
  const error = state.threadError;
  const signature = retry
    ? `retry:${retry.lastError}:${retry.attempt}:${retry.maxAttempts}`
    : error ? `error:${error.kind}:${error.message}` : null;
  const newlyVisible = signature && signature !== state.errorSignature;
  state.errorSignature = signature;
  panel.classList.toggle("hidden", !retry && !error);
  panel.classList.toggle("retrying", !!retry);
  updateErrorShortcut();
  const rewind = $("rewind-image");
  const canRewind = error?.kind === "unsupported_image_input" && !!state.imageRecovery
    && state.capabilities.includes("thread.rewind_image") && state.threadStatus === "Idle";
  rewind.classList.toggle("hidden", !canRewind);
  rewind.disabled = state.rewindingImage;
  rewind.textContent = state.rewindingImage ? "Rewinding…" : "Rewind before image";
  renderHeaderModel();
  if (!retry && !error) return;
  if (retry) {
    const seconds = Math.max(1, Math.ceil(retry.nextAttemptMs / 1000));
    $("agent-health-title").textContent = "Zed is retrying the model request";
    $("agent-health-message").textContent = retry.lastError;
    $("agent-health-recovery").textContent = `Attempt ${retry.attempt} of ${retry.maxAttempts} · ${seconds}s`;
  } else {
    $("agent-health-title").textContent = error.title;
    $("agent-health-message").textContent = error.message;
    if (error.kind === "unsupported_image_input") {
      $("agent-health-message").textContent = state.imageRecovery
        ? `${error.message} This thread still contains that image, so another message will repeat the failure.`
        : error.message;
      $("agent-health-recovery").textContent = canRewind
        ? `${state.imageRecovery.entriesRemoved} conversation item${state.imageRecovery.entriesRemoved === 1 ? "" : "s"} will be removed`
        : state.imageRecovery ? "Wait until the current turn is idle" : "Use a vision model or a new text-only thread";
    } else {
      $("agent-health-recovery").textContent = error.retrying
        ? "Zed may retry · restore the model endpoint"
        : "Check desktop Zed";
    }
  }
  renderConnectionHealth();
  if (newlyVisible) requestAnimationFrame(() => panel.scrollIntoView({
    block: "nearest",
    behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth",
  }));
}

let sessionFilter = "All";
let choseSessionFilter = false;
function preferredSession(threads, saved, pending) {
  const current = threads.filter(currentSession);
  return threads.find(t => t.thread_id === pending) || current.find(t => t.thread_id === saved) ||
    current.find(t => t.desktop_selected) || current.find(t => sessionActivity(t).attention) || current[0];
}
function currentSession(thread) {
  // Older bridges omit the desktop selection flag. Keep their exposed sessions reachable.
  return thread.desktop_selected !== false || thread.approval_count > 0 || thread.input_count > 0 ||
    thread.current_turn_id != null || sessionActivity(thread).running === true;
}
const sessionSummaryCache = new Map();
const sessionObserved = new Map();
const sessionUpdated = new Set();
function sessionStamp(thread, epoch) {
  return JSON.stringify([epoch, thread.last_sequence, thread.status, thread.current_turn_id, !!thread.had_error,
    !!(thread.retrying || validRetryStatus(thread.retry_status)), thread.approval_count, thread.input_count]);
}
function sessionKey(thread) { return JSON.stringify([state.gatewayId, state.targetId, thread.thread_id]); }
function sessionPins(scope = targetScope()) {
  try { const saved = JSON.parse(safeStore.read(`zedlink.sessionPins.${scope}`) || "[]"); return new Set(Array.isArray(saved) ? saved.filter((id) => typeof id === "string") : []); }
  catch { return new Set(); }
}
function sessionTags() {
  try {
    const saved = JSON.parse(safeStore.read(`zedlink.sessionTags.${targetScope()}`) || "{}");
    return saved && typeof saved === "object" && !Array.isArray(saved) ? saved : {};
  } catch { return {}; }
}
function sessionSeen() {
  try {
    const saved = JSON.parse(safeStore.read(`zedlink.sessionSeen.${targetScope()}`) || "{}");
    return saved && typeof saved === "object" && !Array.isArray(saved) ? saved : {};
  } catch { return {}; }
}
function renderAttentionInbox() {
  const panel = $("attention-inbox");
  panel.replaceChildren();
  panel.classList.toggle("hidden", sessionFilter !== "Needs attention");
  if (sessionFilter !== "Needs attention") return;
  const pending = state.threads.filter((thread) => sessionActivity(thread).attention);
  const heading = document.createElement("strong");
  heading.textContent = pending.length ? `${pending.length} session${pending.length === 1 ? "" : "s"} need you` : "All caught up";
  panel.append(heading);
  if (!pending.length) {
    const note = document.createElement("p"); note.textContent = "No exposed session is waiting for a decision or reporting a failed turn.";
    panel.append(note);
  }
  for (const thread of pending) {
    const row = document.createElement("button"); row.type = "button";
    row.textContent = `${thread.title || "Untitled Agent thread"} · ${sessionActivity(thread).label}`;
    row.addEventListener("click", () => selectThread(thread.thread_id));
    panel.append(row);
  }
}
function sessionActivity(thread) {
  if (thread.approval_count > 0) return { label: `Approval needed (${thread.approval_count})`, attention: true };
  if (thread.input_count > 0) return { label: `Input needed (${thread.input_count})`, attention: true };
  if (thread.retrying || validRetryStatus(thread.retry_status)) return { label: "Retrying", running: true };
  if (thread.status === "Idle" && (thread.had_error || validAgentError(thread.agent_error))) return { label: "Request failed", attention: true };
  if (thread.status === "Generating" || thread.current_turn_id != null) return { label: "Generating", running: true };
  return { label: thread.status === "Idle" ? "Ready" : "Unknown" };
}
let threadsRenderSignature = "";
function setSessionFilter(filter) {
  choseSessionFilter = true;
  sessionFilter = filter;
  $("desktop-session-filter").value = filter;
  for (const button of $("session-filters").querySelectorAll("button[data-filter]")) {
    button.setAttribute("aria-pressed", String(button.dataset.filter === filter));
  }
  renderThreads();
}
function clearSessionSearch() {
  $("session-tag-filter").value = "";
  $("session-search").value = "";
  setSessionFilter("All");
  $("session-search").focus();
}
function openSessionFromHistory(id, destination = null) {
  const thread = state.threads.find((item) => item.thread_id === id);
  if (!thread) return;
  document.querySelector(".history-options").open = false;
  sessionUpdated.delete(sessionKey(thread));
  // Returning from History is navigation, not a new attachment to this live thread.
  if (state.live && state.threadId === id && state.renderedThreadId === id
      && $("history-loading").classList.contains("hidden")) {
    closeComposerTools();
    document.activeElement?.blur();
    document.body.classList.remove("mobile-sessions", "mobile-settings");
    document.body.classList.add("thread-open");
    updateSidebarToggle();
    renderThreads();
    markOpenedAlert(destination);
    return;
  }
  selectThread(id, destination);
}
function toggleSessionPin(id) {
  const saved = sessionPins();
  if (saved.has(id)) saved.delete(id); else saved.add(id);
  safeStore.write(`zedlink.sessionPins.${targetScope()}`, JSON.stringify([...saved]));
  renderThreads();
}

function activityTime(thread) {
  if (thread.status === "Generating" && Number.isFinite(thread.running_observed_ms)) return " · " + Math.floor(thread.running_observed_ms / 1000) + "s observed";
  if (thread.last_activity_ms) return " · " + new Date(thread.last_activity_ms).toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"});
  return "";
}

function canSwitchWorkspace() {
  if (!state.pending && !state.creatingThread && !pendingCreation() && !state.uploads.length &&
      !state.contextPaths.length && !attachmentDrafts.size) return true;
  notice("Finish pending work or remove draft attachments before switching workspaces.");
  return false;
}
function switchProjectSession(destination) {
  if (destination.target_id === state.targetId && state.threads.some(t => t.thread_id === destination.thread_id)) {
    return openSessionFromHistory(destination.thread_id, destination);
  }
  if (!canSwitchWorkspace()) return;
  resetTargetSession();
  history.replaceState(null, "", location.pathname);
  state.targetId = destination.target_id;
  sessionUpdated.delete(JSON.stringify([state.gatewayId, destination.target_id, destination.thread_id]));
  connect(destination);
}

let activityFeed = null;
let activityRevision = 0;
let savingActivity = false;
const eventLabels = {
  approval: "Approval needed", input: "Input needed", completed: "Turn completed", cancelled: "Turn cancelled",
  request_limit: "Request limit reached", output_limit: "Output limit reached", stopped: "Turn stopped",
  failed: "Request failed", refused: "Request refused",
};

function toggleActivity(open) {
  $("activity-panel").hidden = !open;
  $("monitor-grid").hidden = open;
  $("activity-open").setAttribute("aria-expanded", String(open));
  if (open) {
    renderInboxEvents();
    void refreshActivity();
  }
}

function resetActivity() {
  activityRevision++;
  activityFeed = null;
  syncTimes.clear();
  $("activity-options").open = false;
  $("activity-options").hidden = true;
  $("activity-mutes").replaceChildren();
  $("activity-events").replaceChildren();
  $("activity-search").value = "";
  $("activity-open").textContent = "Activity inbox";
  $("activity-status").textContent = "";
  navigator.clearAppBadge?.().catch(() => {});
}

function activityDestination(event) {
  const target = state.targets.find(row => row.target_id === event.target);
  if (!target?.available || target.stale || target.instance_id !== event.instance || target.epoch !== event.epoch) return null;
  if (target.threads && !target.threads.some(row => row.thread_id === event.thread)) return null;
  return {target_id: event.target, instance_id: event.instance, epoch: event.epoch, thread_id: event.thread, eventID: event.id};
}

async function refreshActivity() {
  if (!state.token || savingActivity) return;
  const revision = ++activityRevision;
  const gateway = state.gatewayId;
  try {
    const feed = await rpc("notifications.inbox");
    if (revision !== activityRevision || gateway !== state.gatewayId || !state.token) return;
    if (feed.gateway_id !== gateway || !Array.isArray(feed.events)) throw new Error("Invalid inbox");
    activityFeed = {...feed, read: new Set(feed.read || [])};
    state.hasInbox = true;
    $("activity-status").textContent = feed.push_failures ? "Failed push attempts since gateway start: " + feed.push_failures : "";
    $("activity-options").hidden = !feed.preferences;
    const unread = feed.events.filter(event => !activityFeed.read.has(event.id)).length;
    $("activity-open").textContent = unread ? "Activity inbox · " + unread + " unread" : "Activity inbox";
    $("activity-read").disabled = !feed.preferences || !unread;
    if (unread) navigator.setAppBadge?.(unread).catch(() => {});
    else navigator.clearAppBadge?.().catch(() => {});
    renderInboxEvents();
    return feed;
  } catch (error) {
    if (revision !== activityRevision || !state.token) return;
    activityFeed = null;
    $("activity-events").replaceChildren();
    $("activity-options").hidden = true;
    $("activity-read").disabled = true;
    $("activity-status").textContent = error.code === "UNSUPPORTED_CAPABILITY"
      ? "Update the gateway to enable the activity inbox." : "Activity unavailable. Reopen the inbox to retry.";
  }
}

async function saveActivity(params) {
  if (savingActivity || !state.token || !activityFeed?.preferences) return;
  const revision = ++activityRevision;
  savingActivity = true;
  try {
    await rpc("notifications.update", params);
    if (revision !== activityRevision) return;
    if (params.preferences) $("activity-options").open = false;
  } catch {
    if (revision === activityRevision) $("activity-status").textContent = "Could not save changes. Try again.";
    return;
  } finally { savingActivity = false; }
  await refreshActivity();
}

function renderInboxEvents() {
  if (!activityFeed || $("activity-panel").hidden) return;
  const query = $("activity-search").value.trim().toLocaleLowerCase();
  const list = $("activity-events");
  const active = document.activeElement?.dataset.event;
  const rows = [];
  for (const event of activityFeed.events) {
    const destination = activityDestination(event);
    const target = state.targets.find(row => row.target_id === event.target);
    const thread = destination && target.threads?.find(row => row.thread_id === event.thread);
    const title = eventLabels[event.kind] || "Session activity";
    const meta = [target?.label, thread?.agent?.name, thread?.title].filter(Boolean).join(" · ");
    if (!(title + " " + meta).toLocaleLowerCase().includes(query)) continue;
    const button = controlElement("button", "activity-event");
    button.type = "button";
    button.dataset.event = event.id;
    button.dataset.unread = String(!activityFeed.read.has(event.id));
    button.disabled = !destination;
    button.append(controlElement("strong", "", title), controlElement("span", "", meta),
      controlElement("small", "", (button.dataset.unread === "true" ? "Unread · " : "") +
        new Date(event.created * 1000).toLocaleString() + (destination ? "" : " · Session unavailable")));
    button.addEventListener("click", () => {
      const current = activityDestination(event);
      if (!current) return;
      $("monitor").close();
      showMobileView("sessions");
      switchProjectSession(current);
    });
    rows.push(button);
  }
  if (!rows.length) rows.push(controlElement("p", "muted", query ? "No matching alerts" : "No recent alerts"));
  list.replaceChildren(...rows);
  if (active) rows.find(row => row.dataset.event === active)?.focus({preventScroll: true});
}

for (const id of ["quiet-start", "quiet-end"]) {
  for (let hour = 0; hour < 24; hour++) $(id).add(new Option(String(hour).padStart(2, "0") + ":00", hour));
}
$("activity-open").addEventListener("click", () => toggleActivity($("activity-panel").hidden));
$("activity-search").addEventListener("input", renderInboxEvents);
$("activity-read").addEventListener("click", () => {
  if (activityFeed) void saveActivity({read: activityFeed.events.map(event => event.id)});
});
$("activity-options").addEventListener("toggle", () => {
  if (!$("activity-options").open || !activityFeed?.preferences) return;
  const prefs = activityFeed.preferences;
  $("activity-important").checked = prefs.attention_only;
  $("quiet-start").value = prefs.quiet_start;
  $("quiet-end").value = prefs.quiet_end;
  const choices = new Map();
  for (const target of state.targets) {
    const key = target.target_id;
    choices.set(JSON.stringify([key, "workspace", ""]), target.label);
    for (const thread of target.threads || []) {
      const agent = normalizeAgent(thread.agent);
      choices.set(JSON.stringify([key, "agent", agent.name]), target.label + " · " + agent.name);
      choices.set(JSON.stringify([key, "thread", thread.thread_id]), target.label + " · " + thread.title);
    }
  }
  const muted = new Set(prefs.muted.map(key => JSON.stringify(key)));
  for (const key of muted) if (!choices.has(key)) choices.set(key, "Unavailable session or workspace");
  const list = $("activity-mutes");
  list.replaceChildren();
  for (const [key, name] of choices) {
    const label = document.createElement("label");
    const input = document.createElement("input");
    input.type = "checkbox";
    input.checked = muted.has(key);
    input.value = key;
    label.append(input, "Mute " + name);
    list.append(label);
  }
});
$("activity-form").addEventListener("submit", event => {
  event.preventDefault();
  const muted = [...$("activity-mutes").querySelectorAll("input:checked")].map(input => JSON.parse(input.value));
  void saveActivity({preferences: {...activityFeed?.preferences, muted, attention_only: $("activity-important").checked,
    quiet_start: Number($("quiet-start").value), quiet_end: Number($("quiet-end").value)}});
});

let monitorFilter = "all";
function renderMonitor() {
  const dialog = $("monitor");
  $("tab-chat").disabled = !state.threadId;
  if (!state.token) {
    dialog.close();
    return;
  }
  const projects = state.targets.map(target => {
    const current = target.target_id === state.targetId;
    const sameInstance = current && (!target.instance_id || target.instance_id === state.instanceId)
      && (!target.epoch || target.epoch === state.epoch);
    const available = !target.stale && navigator.onLine !== false && state.gatewayReachable !== false && target.available && (!current || (sameInstance && state.live));
    const threads = sameInstance ? state.threads : target.threads;
    const sessions = available && Array.isArray(threads) ? threads.map(thread => ({thread, activity: sessionActivity(thread)})) : [];
    return { target, current, available, sessions, known: Array.isArray(threads) };
  });
  const all = projects.flatMap(project => project.sessions);
  const counts = { all: all.length, running: 0, attention: 0 };
  for (const {activity} of all) {
    if (activity.running) counts.running++;
    if (activity.attention) counts.attention++;
  }
  for (const badge of document.querySelectorAll(".monitor-count")) {
    badge.textContent = counts.attention ? String(counts.attention) : "";
    badge.setAttribute("aria-label", counts.attention + " need attention");
  }
  if (!$("workspace-home").hidden) renderWorkspaceHome(projects);
  if (!dialog.open) return;
  const connected = projects.filter(project => project.available).length;
  $("monitor-summary").textContent = connected + " of " + projects.length + " projects online · " +
    (state.readOnly ? "View only" : connected ? "Refreshes automatically" : "Waiting for Zed");
  for (const button of dialog.querySelectorAll("[data-status]")) {
    button.setAttribute("aria-pressed", String(button.dataset.status === monitorFilter));
    button.querySelector("span").textContent = counts[button.dataset.status];
  }
  const grid = $("monitor-grid");
  const focused = document.activeElement?.dataset.session;
  const cards = [];
  for (const {target, current, available, sessions, known} of projects) {
    const rows = sessions.filter(({activity}) => monitorFilter === "all" || activity[monitorFilter])
      .sort((a, b) => Number(!!b.activity.attention) - Number(!!a.activity.attention) ||
        Number(!!b.activity.running) - Number(!!a.activity.running) ||
        (b.thread.last_activity_ms || 0) - (a.thread.last_activity_ms || 0));
    if (monitorFilter !== "all" && !rows.length) continue;
    const card = controlElement("section", "project-card");
    const label = state.targets.some(t => t !== target && t.label === target.label) ? target.label + " · " + target.target_id : target.label;
    const heading = controlElement("h3", "", label);
    heading.append(controlElement("span", "", target.stale ? "Out of date" : available ? String(rows.length) : "Offline"));
    card.append(heading);
    const desktop = desktopIdentity(target);
    if (desktop) card.append(controlElement("p", "muted", desktop));
    const synced = syncTimes.get(target.target_id);
    if (synced) card.append(controlElement("small", "muted", "Last sync " + new Date(synced).toLocaleTimeString()));
    if (!rows.length) card.append(controlElement("p", "muted", target.stale ? "Refresh failed. Waiting for Zed to reconnect." : !available ? "Project unavailable" :
      !known ? "Session list unavailable" : "Share a chat with /remote-control in Zed."));
    for (const {thread, activity} of rows) {
      const button = controlElement("button", "monitor-session");
      button.type = "button";
      button.dataset.session = JSON.stringify([target.target_id, thread.thread_id]);
      button.dataset.activity = activity.attention ? "attention" : activity.running ? "running" : "ready";
      if (current && thread.thread_id === state.threadId) button.setAttribute("aria-current", "true");
      const agent = normalizeAgent(thread.agent);
      const meta = controlElement("span", "monitor-agent");
      meta.append(agentImageElement(agent), agent.name);
      if (button.hasAttribute("aria-current")) meta.append(controlElement("small", "", "Open"));
      const status = controlElement("span", "monitor-status", activity.label);
      status.append(controlElement("small", "", activityTime(thread).replace(/^ · /, "")));
      button.append(meta, controlElement("strong", "", thread.title || "Untitled Agent thread"), status);
      button.addEventListener("click", () => {
        dialog.close();
        showMobileView("sessions");
        if (current) openSessionFromHistory(thread.thread_id);
        else switchProjectSession({ ...target, thread_id: thread.thread_id });
      });
      card.append(button);
    }
    cards.push(card);
  }
  if (!cards.length) cards.push(controlElement("p", "muted", monitorFilter === "attention"
    ? "No sessions need attention." : monitorFilter === "running" ? "No sessions running." : "No projects available."));
  grid.replaceChildren(...cards);
  if (focused) {
    const next = [...grid.querySelectorAll("button")].find(button => button.dataset.session === focused);
    (next || dialog.querySelector('[aria-pressed="true"]')).focus({preventScroll: true});
  }
}

for (const dialog of document.querySelectorAll(".control-dialog")) {
  dialog.querySelector("[data-dismiss]").addEventListener("click", () => dialog.close());
}
for (const button of $("monitor").querySelectorAll("[data-status]")) {
  button.addEventListener("click", () => { toggleActivity(false); monitorFilter = button.dataset.status; renderMonitor(); });
}
for (const id of ["open-monitor", "tab-monitor"]) {
  $(id).addEventListener("click", () => {
    if (!state.token) return;
    monitorFilter = "all";
    toggleActivity(false);
    $("monitor").showModal();
    void refreshActivity();
    renderMonitor();
    void refreshOverview();
  });
}
$("monitor").addEventListener("close", () => $("monitor-grid").replaceChildren());
$("tab-chat").addEventListener("click", () => {
  if (!state.threadId) return;
  showMobileView("sessions");
  openSessionFromHistory(state.threadId);
});

function renderChatIdentity() {
  $("chat-identity").classList.toggle("hidden", !state.threadId);
  $("chat-find").classList.toggle("hidden", !state.threadId);
  $("chat-tools").classList.toggle("hidden", !state.threadId);
  $("chat-tools").disabled = !state.live;
  $("chat-terminal").classList.toggle("hidden", !state.threadId || !state.capabilities.includes("terminal.list"));
  $("chat-terminal").disabled = !state.live;
  const title = state.threadId ? selectedThreadTitle(state.threadId) : "";
  const project = state.threadId ? state.targets.find(t => t.target_id === state.targetId)?.label || "" : "";
  if ($("chat-title").textContent !== title) $("chat-title").textContent = title;
  if ($("chat-project").textContent !== project) $("chat-project").textContent = project;
}
function renderThreads() {
  renderChatIdentity();
  if (!choseSessionFilter) {
    sessionFilter = state.threads.some(thread => typeof thread.desktop_selected === "boolean") ? "Current" : "All";
  }
  for (const button of document.querySelectorAll("#chat-filters button, #session-filters button[data-filter]")) {
    button.setAttribute("aria-pressed", String(button.dataset.filter === sessionFilter));
  }
  $("desktop-session-filter").value = sessionFilter;
  if ($("desktop-page").open && $("desktop-page").dataset.scope !== searchIdentity()) $("desktop-page").close();
  if ($("conversation-search").open && $("conversation-search").dataset.scope !== searchIdentity()) $("conversation-search").close();
  const signature = JSON.stringify([state.readOnly, state.targetId, state.targets, state.threads.map((thread) => [thread.thread_id, attachmentDrafts.has(thread.thread_id), thread.desktop_selected, thread.last_activity_ms, thread.running_observed_ms, thread.title, thread.agent, thread.status, thread.current_turn_id, thread.had_error, thread.agent_error, thread.retry_status, thread.approval_count, thread.input_count]), state.threadId, state.live, sessionFilter, $("session-search").value, $("session-tag-filter").value, [...sessionPins()], sessionTags(), sessionSeen(), [...sessionUpdated]]);
  if (signature === threadsRenderSignature) return;
  threadsRenderSignature = signature;
  renderMonitor();
  const list = $("thread-list"); const scrollTop = list.scrollTop;
  const pins = sessionPins();
  const tags = sessionTags();
  const seen = sessionSeen();
  const query = $("session-search").value.trim().toLocaleLowerCase();
  const tagFilter = $("session-tag-filter").value;
  const tagOptions = [...new Set(Object.values(tags).filter((tag) => typeof tag === "string" && tag))].sort();
  const tagSelect = $("session-tag-filter");
  if (tagSelect.options.length !== tagOptions.length + 1 || tagOptions.some((tag, index) => tagSelect.options[index + 1]?.value !== tag)) {
    tagSelect.replaceChildren(new Option("All tags", ""), ...tagOptions.map((tag) => new Option(tag, tag)));
    tagSelect.value = tagOptions.includes(tagFilter) ? tagFilter : "";
  }
  $("edit-session-tag").disabled = !state.threadId;
  const searched = state.threads.filter((thread) =>
    `${thread.title || ""} ${normalizeAgent(thread.agent).name} ${thread.thread_id} ${tags[thread.thread_id] || ""}`.toLocaleLowerCase().includes(query)
    && (!tagSelect.value || tags[thread.thread_id] === tagSelect.value));
  const counts = { Current: searched.filter(currentSession).length, All: searched.length, "Needs attention": 0, Running: 0, Pinned: 0 };
  for (const thread of searched) {
    const activity = sessionActivity(thread);
    if (activity.attention) counts["Needs attention"]++;
    if (activity.running) counts.Running++;
    if (pins.has(thread.thread_id)) counts.Pinned++;
  }
  const destinations = new Map();
  const workspaces = [];
  for (const target of state.targets) {
    if (target.target_id === state.targetId || !target.available || !Array.isArray(target.threads) || tagSelect.value) continue;
    const scope = `${state.gatewayId}.${target.target_id}`;
    const saved = sessionPins(scope);
    const sessions = [];
    for (const thread of target.threads) {
      const agent = normalizeAgent(thread.agent);
      const activity = sessionActivity(thread);
      const pinned = saved.has(thread.thread_id);
      const id = JSON.stringify([state.gatewayId, target.target_id, thread.thread_id]);
      const stamp = sessionStamp(thread, target.epoch);
      if (sessionObserved.has(id) && sessionObserved.get(id) !== stamp) sessionUpdated.add(id);
      sessionObserved.set(id, stamp);
      if (!`${target.label} ${thread.title || ""} ${agent.name} ${thread.thread_id}`.toLocaleLowerCase().includes(query)) continue;
      if (target.stale && ["Needs attention", "Running"].includes(sessionFilter)) continue;
      counts.All++;
      if (!target.stale && currentSession(thread)) counts.Current++;
      if (sessionFilter === "Current" && (target.stale || (!query && !currentSession(thread)))) continue;
      if (!target.stale && activity.attention) counts["Needs attention"]++;
      if (!target.stale && activity.running) counts.Running++;
      if (pinned) counts.Pinned++;
      if (sessionFilter === "Pinned" && !pinned || sessionFilter === "Running" && !activity.running ||
          sessionFilter === "Needs attention" && !activity.attention) continue;
      let rowId = "workspace:" + id;
      while (state.threads.some(item => item.thread_id === rowId) || destinations.has(rowId)) rowId = "_" + rowId;
      destinations.set(rowId, { ...target, thread_id: thread.thread_id, scope, id });
      sessions.push({ id: rowId, title: thread.title || "Untitled Agent thread", agent: agent.name, agentImage: agentImage(agent),
        status: target.stale ? "Last known · refresh pending" : activity.label + activityTime(thread), active: false, pinned, running: !target.stale && !!activity.running, attention: !target.stale && !!activity.attention,
        updated: sessionUpdated.has(id), tag: "", seenAt: thread.last_activity_ms || 0 });
    }
    if (sessions.length) workspaces.push({ label: target.label + (state.targets.filter(t => t.label === target.label).length > 1 ? " · " + target.target_id : ""), sessions: sessions.sort((a,b) =>
      Number(b.attention) - Number(a.attention) || Number(b.pinned) - Number(a.pinned) || b.seenAt - a.seenAt) });
  }
  for (const button of $("session-filters").querySelectorAll("button[data-filter]")) {
    const count = counts[button.dataset.filter];
    const badge = button.querySelector(".filter-count");
    badge.textContent = String(count);
    badge.hidden = count === 0;
    button.setAttribute("aria-label", `${button.dataset.filter}, ${count} session${count === 1 ? "" : "s"}`);
  }
  for (const option of $("desktop-session-filter").options) {
    const label = option.value === "All" ? "All chats" : option.value;
    option.textContent = counts[option.value] ? `${label} (${counts[option.value]})` : label;
  }
  const visible = searched.filter((thread) => {
    const activity = sessionActivity(thread);
    if (sessionFilter === "Current") return !!query || currentSession(thread) || attachmentDrafts.has(thread.thread_id) || thread.thread_id === state.threadId;
    return sessionFilter === "All" || sessionFilter === "Needs attention" && activity.attention ||
      sessionFilter === "Running" && activity.running || sessionFilter === "Pinned" && pins.has(thread.thread_id);
  }).sort((a, b) => Number(pins.has(b.thread_id)) - Number(pins.has(a.thread_id)) || (Number(seen[b.thread_id]) || 0) - (Number(seen[a.thread_id]) || 0) || (a.title || "").localeCompare(b.title || ""));
  $("thread-count").textContent = String(visible.length + destinations.size);
  const groups = ["Needs attention", "Running", "Pinned", "Recently opened", "Other sessions"]
    .map(label => ({ label, sessions: [] }));
  for (const thread of visible) {
    const activity = sessionActivity(thread);
    const id = thread.thread_id;
    const pinned = pins.has(id);
    const seenAt = Number(seen[id]) || 0;
    const group = activity.attention ? 0 : activity.running ? 1 : pinned ? 2 : seenAt ? 3 : 4;
    const files = attachmentDrafts.get(id);
    const agent = normalizeAgent(thread.agent);
    groups[group].sessions.push({
      id, title: thread.title || "Untitled Agent thread", agent: agent.name, agentImage: agentImage(agent),
      status: `${state.live ? "" : "Last known: "}${activity.label}${activityTime(thread)}`,
      running: !!(activity.running && state.live), attention: !!activity.attention,
      active: id === state.threadId, pinned, updated: sessionUpdated.has(sessionKey(thread)),
      tag: [files ? "Attachment draft" : "", tags[id]].filter(Boolean).join(" · "), seenAt,
    });
  }
  const filtered = !!tagSelect.value || ["Needs attention", "Pinned"].includes(sessionFilter);
  const filterLabel = $("history-filter-label");
  filterLabel.closest("summary").classList.toggle("has-filter", filtered);
  filterLabel.textContent = filtered ? "(filters active)" : "";
  window.ZedLinkSessions.render({
    groups: [...groups.filter(group => group.sessions.length), ...workspaces],
    emptyMessage: sessionFilter === "Current" && !query && !tagSelect.value && counts.All ? "No current sessions. Choose Shared to browse exposed chats." : state.threads.length ? "No sessions match this search or filter." : state.live ? "No exposed sessions. Choose /remote-control in desktop Zed or choose New chat." : "Sessions unavailable. Reconnect to refresh the list.",
    canClear: !!(query || tagSelect.value || sessionFilter !== "All"),
    onSelect: id => {
      const destination = destinations.get(id);
      if (!destination) return openSessionFromHistory(id);
      if (destination.stale) return notice("Wait for the workspace to sync before opening this session.");
      switchProjectSession(destination);
    },
    onPin: id => {
      const destination = destinations.get(id);
      if (!destination) return toggleSessionPin(id);
      const saved = sessionPins(destination.scope);
      if (!saved.delete(destination.thread_id)) saved.add(destination.thread_id);
      safeStore.write(`zedlink.sessionPins.${destination.scope}`, JSON.stringify([...saved]));
      threadsRenderSignature = "";
      renderThreads();
    },
    onClear: clearSessionSearch,
  });
  list.scrollTop = scrollTop;
  renderAttentionInbox();
  renderEmptyWorkspace();
}
$("chat-filters").addEventListener("click", event => {
  const button = event.target.closest("button[data-filter]");
  if (button) setSessionFilter(button.dataset.filter);
});
$("session-filters").addEventListener("click", (event) => {
  const button = event.target.closest("button[data-filter]"); if (!button) return;
  setSessionFilter(button.dataset.filter);
  closeHistoryOptions();
});
document.addEventListener("pointerdown", (event) => {
  const filters = document.querySelector(".history-options");
  if (filters.open && !filters.contains(event.target)) filters.open = false;
});
document.addEventListener("keydown", (event) => {
  const filters = document.querySelector(".history-options");
  if (event.key === "Escape" && filters.open && filters.contains(document.activeElement)) {
    closeHistoryOptions();
  }
});
$("desktop-session-filter").addEventListener("change", (event) => setSessionFilter(event.target.value));
$("session-tag-filter").addEventListener("change", renderThreads);
$("edit-session-tag").addEventListener("click", () => {
  if (!state.threadId) return;
  $("session-tag-input").value = sessionTags()[state.threadId] || "";
  $("session-tag-form").classList.toggle("hidden");
  if (!$("session-tag-form").classList.contains("hidden")) $("session-tag-input").focus();
});
$("session-tag-form").addEventListener("submit", (event) => {
  event.preventDefault();
  if (!state.threadId) return;
  const tags = sessionTags();
  const value = $("session-tag-input").value.trim();
  if (value) tags[state.threadId] = value;
  else delete tags[state.threadId];
  safeStore.write(`zedlink.sessionTags.${targetScope()}`, JSON.stringify(tags));
  $("session-tag-form").classList.add("hidden");
  renderThreads();
});
$("clear-session-tag").addEventListener("click", () => {
  $("session-tag-input").value = "";
  $("session-tag-form").requestSubmit();
});
function markOpenedAlert(destination) {
  if (!destination?.eventID || destination.target_id !== state.targetId ||
      destination.instance_id !== state.instanceId || destination.epoch !== state.epoch ||
      destination.thread_id !== state.threadId || destination.thread_id !== state.renderedThreadId) return;
  void saveActivity({read: [destination.eventID]});
}

async function selectThread(threadId, destination = null) {
  if (state.threadId && (state.uploads.length || state.contextPaths.length)) {
    attachmentDrafts.set(state.threadId, {scope: searchIdentity(), uploads: state.uploads, paths: state.contextPaths});
  }
  saveWorkspaceView();
  closeComposerTools();
  stopDictation();
  if ($("clipboard-dialog").open) closeClipboard();
  closeEventStream("connecting");
  state.errorSignature = null;
  state.threadId = threadId;
  sessionUpdated.delete(sessionKey({thread_id:threadId}));
  resetConversationWorkspace();
  const seen = sessionSeen();
  seen[threadId] = Date.now();
  for (const id of Object.keys(seen)) if (!state.threads.some((thread) => thread.thread_id === id)) delete seen[id];
  safeStore.write(`zedlink.sessionSeen.${targetScope()}`, JSON.stringify(seen));
  $("session-tag-form").classList.add("hidden");
  document.body.classList.remove("no-session");
  $("empty-state").classList.add("hidden");
  $("show-context").disabled = false;
  safeStore.write(selectedThreadKey(), threadId);
  state.commands = [];
  renderCommands();
  state.turnId = null;
  state.threadStatus = null;
  resetTranscriptObservation();
  state.threadError = null;
  state.retryStatus = null;
  state.imageRecovery = null;
  state.rewindingImage = false;
  renderAgentHealth();
  clearThreadSettings();
  state.projectFolderEntries = null;
  state.directoryRequest += 1;

  state.previewRequest += 1;
  $("context-files").classList.remove("file-reading");
  state.projectFiles = [];
  state.projectSearchMatches = [];
  state.projectSearchTruncated = false;
  state.changes = null;
  state.previewPath = null;
  state.previewContent = "";
  state.diffContent = "";
  const files = attachmentDrafts.get(threadId);
  attachmentDrafts.delete(threadId);
  const restore = files && files.scope === searchIdentity() && !state.readOnly;
  state.contextPaths = restore ? files.paths : [];
  state.uploads = restore ? files.uploads : [];
  renderAttachmentStrip();
  closeContextPanel();
  updateComposerAction();
  renderThreadSettings();
  document.body.classList.add("thread-open");
  document.body.classList.remove("mobile-sessions");
  updateSidebarToggle();
  state.sequence = 0;
  resetImages();
  state.renderedEntries = [];
  state.renderedThreadId = null;
  state.renderedEntryStart = 0;
  state.totalEntries = 0;
  state.transcriptWindowStart = null;
  state.lastAuxiliaryScope = null;
  renderTranscript();
  renderApprovals([]);
  renderElicitations([]);
  renderEditReview(null);
  renderQueue(null);
  $("history-loading").classList.remove("hidden");
  $("thread-state").textContent = "Loading";
  $("thread-state").classList.remove("online", "offline", "working");
  $("thread-meta").textContent = "";
  state.activitySignature = null;
  state.activityCollapsed = true;
  state.activityBusy = false;
  $("activity").classList.add("hidden");
  state.subagents = [];
  state.subagentsSignature = null;
  state.stoppingSubagent = null;
  renderSubagents([]);
  $("prompt").disabled = false;
  $("jump-latest").classList.add("hidden");
  updateComposerAction();
  $("thread-title").textContent = selectedThreadTitle(threadId);
  renderSelectedAgent();
  $("prompt").value = safeStore.read(promptDraftKey()) || "";
  $("prompt").dispatchEvent(new Event("input", { bubbles: true }));
  const scope = searchIdentity();
  try {
    await loadThreads();
    if (scope !== searchIdentity()) return;
    await refreshSnapshot();
    if (scope !== searchIdentity()) return;
    markOpenedAlert(destination);
    await loadCommands();
    await loadThreadSettings();
    if (scope !== searchIdentity()) return;
    startEventStream();
    notice("");
  } catch (error) {
    if (scope === searchIdentity()) {
      $("history-loading").classList.add("hidden");
      if (state.renderedThreadId !== threadId) $("thread-state").textContent = "Unavailable";
      notice(error.message);
    }
  }
}

async function loadCommands() {
  if (!state.capabilities.includes("thread.commands") || !state.threadId) return;
  const threadId = state.threadId;
  const scope = [targetScope(), state.instanceId, state.epoch, threadId].join("|");
  const result = await rpc("thread.commands", {
    instance_id: state.instanceId, epoch: state.epoch, thread_id: threadId,
  });
  if (result.thread_id !== threadId || !Array.isArray(result.commands)) throw new Error("Invalid command list.");
  if (scope === [targetScope(), state.instanceId, state.epoch, state.threadId].join("|")) {
    state.lastCommandsAt = Date.now();
    state.commands = result.commands.filter((command) =>
      typeof command.name === "string" && typeof command.description === "string");
    renderCommands();
    renderContextBudget();
  }
}

function baseThreadParams() {
  return { instance_id: state.instanceId, epoch: state.epoch, thread_id: state.threadId };
}

function baseInstanceParams() {
  return { instance_id: state.instanceId, epoch: state.epoch };
}

// Keep files only in this tab, bounded and scoped to an exposed session.
const attachmentDrafts = new Map();
function clearCurrentFiles() {
  state.contextPaths = [];
  state.uploads = [];
  renderAttachmentStrip();
}
function clearAttachmentDrafts() {
  attachmentDrafts.clear();
  clearCurrentFiles();
}
function renderAttachmentStrip() {
  const strip = $("attachment-strip");
  for (const img of strip.querySelectorAll("img")) URL.revokeObjectURL(img.src);
  strip.replaceChildren();
  const attachments = [
    ...state.contextPaths.map((path) => ({ type: "context", label: path, key: path })),
    ...state.uploads.map((upload, index) => ({ type: "upload", label: upload.name, key: index })),
  ];
  strip.classList.toggle("hidden", attachments.length === 0);
  for (const attachment of attachments) {
    const chip = document.createElement("span");
    chip.className = "attachment-chip";
    const label = document.createElement("span");
    label.textContent = attachment.label;
    const remove = document.createElement("button");
    remove.type = "button";
    remove.textContent = "×";
    remove.setAttribute("aria-label", `Remove ${attachment.label}`);
    remove.addEventListener("click", () => {
      if (attachment.type === "context") state.contextPaths = state.contextPaths.filter((path) => path !== attachment.key);
      else state.uploads.splice(attachment.key, 1);
      renderAttachmentStrip();
    });
    const photo = attachment.type === "upload" && state.uploads[attachment.key];
    if (photo && photo.mime_type.startsWith("image/")) {
      const image = document.createElement("img");
      image.alt = "";
      const bytes = Uint8Array.from(atob(photo.data), c => c.charCodeAt(0));
      image.src = URL.createObjectURL(new Blob([bytes], {type: photo.mime_type}));
      chip.append(image);
    }
    chip.append(label, remove);
    strip.append(chip);
  }
}

const LANGUAGE_KEYWORDS = {
  rust: new Set("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while".split(" ")),
  javascript: new Set("async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while with yield".split(" ")),
  typescript: new Set("abstract any as async await boolean break case catch class const constructor continue declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface keyof let namespace never new null number object of private protected public readonly return set static string super switch symbol this throw true try type typeof undefined unknown var void while with yield".split(" ")),
  python: new Set("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield".split(" ")),
  shell: new Set("case do done elif else esac fi for function if in select then time until while".split(" ")),
  swift: new Set("actor any as associatedtype async await break case catch class continue convenience default defer deinit do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is isolated let mutating nil nonisolated open operator override private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias var weak where while".split(" ")),
  go: new Set("break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var".split(" ")),
  java: new Set("abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for goto if implements import instanceof int interface long native new null package private protected public return short static strictfp super switch synchronized this throw throws transient true try void volatile while".split(" ")),
  c: new Set("auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while".split(" ")),
};

function languageFromPath(path) {
  const name = String(path || "").toLocaleLowerCase();
  if (name.endsWith(".diff") || name.endsWith(".patch")) return "diff";
  const extension = name.includes(".") ? name.split(".").pop() : "";
  const extensions = {
    rs: "rust", js: "javascript", mjs: "javascript", cjs: "javascript", jsx: "javascript",
    ts: "typescript", tsx: "typescript", py: "python", sh: "shell", bash: "shell", zsh: "shell",
    json: "json", toml: "toml", yaml: "yaml", yml: "yaml", html: "html", htm: "html",
    xml: "html", css: "css", scss: "css", c: "c", h: "c", cc: "c", cpp: "c", hpp: "c",
    java: "java", go: "go", swift: "swift", kt: "java", kts: "java", md: "markdown",
  };
  return Object.hasOwn(extensions, extension) ? extensions[extension] : "text";
}

function appendSyntaxLine(target, line, language) {
  if (language === "diff" || language === "text") {
    target.textContent = line;
    return;
  }
  const keywords = LANGUAGE_KEYWORDS[language] || new Set();
  const tokenPattern = /("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|\/\/.*$|#.*$|\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b|\b[A-Za-z_$][\w$]*\b)/g;
  let offset = 0;
  for (const match of line.matchAll(tokenPattern)) {
    if (match.index > offset) target.append(document.createTextNode(line.slice(offset, match.index)));
    const token = match[0];
    const span = document.createElement("span");
    if (token.startsWith("//") || token.startsWith("#")) span.className = "syntax-comment";
    else if (/^["'`]/.test(token)) span.className = "syntax-string";
    else if (/^(?:0x[\da-f]+|\d)/i.test(token)) span.className = "syntax-number";
    else if (keywords.has(token)) span.className = "syntax-keyword";
    else if (/^[A-Z][A-Za-z0-9_]*$/.test(token)) span.className = "syntax-type";
    span.textContent = token;
    target.append(span);
    offset = match.index + token.length;
  }
  if (offset < line.length) target.append(document.createTextNode(line.slice(offset)));
}

function renderReviewCode(target, source, language = "text", focusLine = null, query = "") {
  target.replaceChildren();
  const normalizedQuery = query.toLocaleLowerCase();
  let hits = 0;
  let focused = null;
  String(source).split("\n").forEach((line, index) => {
    const row = document.createElement("span");
    row.className = "code-line";
    if (language === "diff") {
      if (line.startsWith("+") && !line.startsWith("+++")) row.classList.add("syntax-diff-add");
      else if (line.startsWith("-") && !line.startsWith("---")) row.classList.add("syntax-diff-remove");
      else if (line.startsWith("@@") || line.startsWith("diff --git") || line.startsWith("index ")) row.classList.add("syntax-diff-hunk");
    }
    const lineNumber = document.createElement("span");
    lineNumber.className = "code-line-number";
    lineNumber.textContent = String(index + 1);
    lineNumber.setAttribute("aria-hidden", "true");
    const text = document.createElement("span");
    text.className = "code-line-text";
    appendSyntaxLine(text, line, language);
    if (focusLine === index + 1) {
      row.classList.add("focus-line");
      focused = row;
    }
    if (normalizedQuery) {
      const haystack = line.toLocaleLowerCase();
      let position = 0;
      let lineHits = 0;
      while ((position = haystack.indexOf(normalizedQuery, position)) !== -1) {
        lineHits += 1;
        position += Math.max(1, normalizedQuery.length);
      }
      if (lineHits) row.classList.add("search-hit");
      hits += lineHits;
    }
    row.append(lineNumber, text);
    target.append(row);
  });
  if (focused) requestAnimationFrame(() => focused.scrollIntoView({ block: "center" }));
  return hits;
}

function setWrap(pre, button, wrapped) {
  pre.classList.toggle("wrap", wrapped);
  button.setAttribute("aria-pressed", String(wrapped));
  button.textContent = wrapped ? "Unwrap" : "Wrap";
}

function openCodeReview(title, source, language, focusLine = null) {
  state.reviewSource = source;
  state.reviewLanguage = language;
  state.reviewFocusLine = focusLine;
  $("copy-review-source").textContent = "Copy";
  $("review-match-nav").classList.add("hidden");
  $("code-review-title").textContent = title;
  $("code-review-query").value = "";
  $("code-review-count").textContent = "";
  const panel = $("code-review");
  panel.classList.remove("hidden");
  if (!panel.open) panel.showModal();
  document.body.classList.add("review-open");
  setWrap(panel.querySelector(".review-code"), $("code-review-wrap"), true);
  renderReviewCode($("code-review-content"), source, language, focusLine);
  const focusTarget = matchMedia("(max-width: 760px)").matches ? $("code-review-title") : $("code-review-query");
  focusTarget.focus();
}

function closeCodeReview() {
  const panel = $("code-review");
  if (!panel.open) return;
  panel.close();
  panel.classList.add("hidden");
  $("code-review-content").replaceChildren();
  document.body.classList.remove("review-open");
  state.reviewSource = "";
  $("code-review-query").value = "";
  $("code-review-count").textContent = "";
}

async function loadProjectFiles() {
  if (!state.threadId || !state.capabilities.includes("project.files")) {
    state.projectFolderEntries = null;
    state.directoryRequest += 1;
    state.projectDirectory = "";
    state.previewRequest += 1;
    $("context-files").classList.remove("file-reading");
    state.projectFiles = [];
    state.projectFilesTruncated = false;
    renderProjectFiles();
    return;
  }
  const scope = workspaceScope();
  const result = await rpc("project.files", baseThreadParams());
  if (scope !== workspaceScope() || !Array.isArray(result.entries)) return;
  state.projectFiles = result.entries.filter((entry) => typeof entry.path === "string");
  state.projectFilesTruncated = result.truncated === true;
  await navigateProjectDirectory(state.projectDirectory);
}

async function navigateProjectDirectory(path) {
  state.projectDirectory = path;
  saveWorkspaceView();
  state.fileListLimit = 250;
  $("file-search").value = "";
  const request = ++state.directoryRequest;
  const scope = workspaceScope();
  state.projectFolderEntries = null;
  renderProjectFiles();
  if (!state.capabilities.includes("project.directory")) return;
  try {
    const result = await rpc("project.directory", { ...baseThreadParams(), path });
    if (request !== state.directoryRequest || scope !== workspaceScope()) return;
    if (result.directory !== path || !Array.isArray(result.entries)) throw new Error("Invalid directory listing.");
    state.projectFolderEntries = result.entries.filter((entry) => typeof entry.path === "string");
    state.projectFolderTruncated = result.truncated === true;
    renderProjectFiles();
  } catch (error) {
    if (request === state.directoryRequest && scope === workspaceScope()) workspaceNotice(error.message);
  }
}

function renderProjectFiles() {
  const list = $("file-list");
  if (!state.capabilities.includes("project.files")) {
    list.replaceChildren();
    state.fileRenderSignature = null;
    const empty = document.createElement("p");
    empty.className = "muted";
    empty.textContent = "Restart the updated patched Zed build to browse project files.";
    list.append(empty);
    return;
  }
  const query = $("file-search").value.trim().toLocaleLowerCase();
  const prefix = state.projectDirectory ? `${state.projectDirectory}/` : "";
  const entries = (query ? state.projectFiles : state.projectFolderEntries || state.projectFiles).filter((entry) => query
    ? entry.path.toLocaleLowerCase().includes(query)
    : entry.path.startsWith(prefix) && !entry.path.slice(prefix.length).includes("/"));
  entries.sort((a, b) => Number(b.kind === "directory") - Number(a.kind === "directory") || a.path.localeCompare(b.path));
  const truncated = query ? state.projectFilesTruncated : state.projectFolderEntries ? state.projectFolderTruncated : state.projectFilesTruncated;
  const signature = JSON.stringify([baseThreadParams(), state.projectDirectory, query, state.fileListLimit, truncated, entries]);
  if (signature === state.fileRenderSignature) return;
  state.fileRenderSignature = signature;
  list.replaceChildren();
  const breadcrumbs = $("file-breadcrumbs");
  breadcrumbs.replaceChildren();
  const parts = state.projectDirectory.split("/").filter(Boolean);
  for (let index = 0; index <= parts.length; index++) {
    const path = parts.slice(0, index).join("/");
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = index ? parts[index - 1] : "Project";
    button.setAttribute("aria-current", index === parts.length ? "location" : "false");
    button.addEventListener("click", () => navigateProjectDirectory(path));
    breadcrumbs.append(button);
  }
  for (const entry of entries.slice(0, state.fileListLimit)) {
    const row = document.createElement("button");
    row.type = "button";
    row.className = `context-row ${entry.kind === "directory" ? "directory" : ""}`;
    row.dataset.path = entry.path;
    row.setAttribute("aria-label", `${entry.kind === "directory" ? "Open folder" : "Read file"} ${entry.path}`);
    const icon = document.createElement("span");
    icon.className = "file-entry-icon";
    icon.textContent = entry.kind === "directory" ? "▸" : "≡";
    icon.setAttribute("aria-hidden", "true");
    const name = document.createElement("span");
    name.textContent = query ? entry.path : entry.path.slice(prefix.length);
    const detail = document.createElement("small");
    detail.textContent = entry.kind === "directory" ? "Folder" : Number.isFinite(entry.size) ? `${entry.size} B` : "File";
    row.append(icon, name, detail);
    row.addEventListener("click", () => {
      if (entry.kind === "directory") navigateProjectDirectory(entry.path);
      else previewProjectFile(entry.path);
    });
    list.append(row);
  }
  if (!entries.length) {
    const empty = document.createElement("p");
    empty.className = "muted";
    empty.textContent = query ? "No project files match this search." : "No remotely readable project files.";
    list.append(empty);
  }
  if (entries.length > state.fileListLimit) {
    const more = document.createElement("button");
    more.type = "button"; more.className = "quiet"; more.textContent = "Show more files";
    more.addEventListener("click", () => { state.fileListLimit += 250; renderProjectFiles(); });
    list.append(more);
  }
  if (query ? state.projectFilesTruncated : state.projectFolderEntries ? state.projectFolderTruncated : state.projectFilesTruncated) {
    const note = document.createElement("p");
    note.className = "muted";
    note.textContent = "Listing limited to 1,000 entries. Browse a folder to read its contents. Hidden, ignored and private files are excluded.";
    list.append(note);
  }
}

async function previewProjectFile(path, focusLine = null) {
  $("file-search").blur();
  $("project-search").blur();
  const request = ++state.previewRequest;
  if (state.capabilities.includes("project.image") && /\.(png|jpe?g|webp)$/i.test(path)) {
    return openImage({path, scope: searchIdentity()});
  }
  const scope = workspaceScope();
  $("file-preview-name").textContent = path;
  $("edit-file").hidden = true;
  $("file-preview-content").textContent = "Loading file…";
  $("file-preview-note").textContent = "";
  $("attach-preview").disabled = true;
  $("expand-file").disabled = true;
  $("file-preview").classList.remove("hidden");
  $("context-files").classList.add("file-reading");
  try {
    const result = await rpc("project.file", { ...baseThreadParams(), path });
    if (request !== state.previewRequest || scope !== workspaceScope()) return;
    if (result.path !== path || typeof result.content !== "string") throw new Error("Zed returned an invalid file preview.");
    $("expand-file").disabled = false;
    state.previewPath = path;
    state.previewContent = result.content;
    if (state.live && !state.readOnly && state.capabilities.includes("project.save") && result.revision && !result.truncated) {
      $("edit-file").hidden = false;
      $("edit-file").onclick = () => {
        if (request !== state.previewRequest || scope !== workspaceScope()) return;
        workspaceEditor("project.save", {path, revision:result.revision}, path, "Changes save to the desktop project. Conflicting edits are rejected.",
                        result.content, "Save to Zed", "content");
      };
    }
    state.previewFocusLine = focusLine;
    const language = languageFromPath(path);
    $("file-preview-name").textContent = path;
    renderReviewCode($("file-preview-content"), result.content, language, focusLine);
    setWrap($("file-preview").querySelector(".review-code"), $("wrap-file"), true);
    const lineCount = result.content.split("\n").length;
    $("file-preview-note").textContent = result.truncated
      ? `${language.toUpperCase()} · ${lineCount} lines · Preview truncated at 256 KiB. Truncated files cannot be attached.`
      : `${language.toUpperCase()} · ${lineCount} lines · Preview from the exposed Zed project.`;
    $("attach-preview").disabled = result.truncated === true || state.contextPaths.includes(path);
    $("file-preview").classList.remove("hidden");
  } catch (error) {
    if (request !== state.previewRequest || scope !== workspaceScope()) return;
    $("file-preview-content").textContent = "File unavailable.";
    $("file-preview-note").textContent = error.message;
  }
}

function renderProjectSearchResults() {
  const list = $("project-search-results");
  const status = $("project-search-status");
  list.replaceChildren();
  list.classList.toggle("hidden", state.projectSearchMatches.length === 0);
  if (!state.projectSearchMatches.length) return;
  for (const match of state.projectSearchMatches) {
    const row = document.createElement("button");
    row.type = "button";
    row.className = "search-result";
    const path = document.createElement("strong");
    path.textContent = match.path;
    const location = document.createElement("small");
    location.textContent = `${match.line}:${match.column}`;
    const preview = document.createElement("span");
    preview.textContent = match.preview;
    row.append(path, location, preview);
    row.addEventListener("click", () => previewProjectFile(match.path, match.line));
    list.append(row);
  }
  status.classList.remove("hidden");
  status.textContent = `${state.projectSearchMatches.length} match${state.projectSearchMatches.length === 1 ? "" : "es"}${state.projectSearchTruncated ? " · results limited" : ""}`;
}

async function searchProject(event) {
  event.preventDefault();
  const scope = workspaceScope();
  const threadParams = baseThreadParams();
  const query = $("project-search").value.trim();
  const status = $("project-search-status");
  state.projectSearchMatches = [];
  state.projectSearchTruncated = false;
  $("project-search-results").replaceChildren();
  $("project-search-results").classList.add("hidden");
  if (query.length < 2) {
    status.textContent = "Enter at least two characters.";
    status.classList.remove("hidden");
    return;
  }
  if (!state.capabilities.includes("project.search")) {
    status.textContent = "Restart the updated patched Zed build to search inside project files.";
    status.classList.remove("hidden");
    return;
  }

  const button = $("project-search-form").querySelector("button");
  button.disabled = true;
  button.textContent = "Searching…";
  status.textContent = "Searching the exposed project in desktop Zed…";
  status.classList.remove("hidden");
  try {
    for (let attempt = 0; attempt < 40; attempt += 1) {
      if (scope !== workspaceScope()) return;
      const result = await rpc("project.search", { ...threadParams, query, case_sensitive: false });
      if (scope !== workspaceScope()) return;
      if (scope !== workspaceScope()) return;
      if (result.outcome === "ready") {
        if (!Array.isArray(result.matches)) throw new Error("Zed returned invalid search results.");
        state.projectSearchMatches = result.matches.filter((match) =>
          typeof match.path === "string" && Number.isInteger(match.line) && Number.isInteger(match.column) && typeof match.preview === "string");
        state.projectSearchTruncated = result.truncated === true;
        if (!state.projectSearchMatches.length) status.textContent = `No project text matches “${query}”.`;
        renderProjectSearchResults();
        return;
      }
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
    throw new Error("Project search timed out. Try again.");
  } catch (error) {
    if (scope !== workspaceScope()) return;
    status.textContent = error.message;
    status.classList.remove("hidden");
  } finally {
    if (scope !== workspaceScope()) return;
    button.disabled = false;
    button.textContent = "Search";
  }
}

function attachPreview() {
  if (!state.previewPath || state.contextPaths.includes(state.previewPath)) return;
  if (state.contextPaths.length + state.uploads.length >= 8) {
    notice("A prompt can include at most eight attachments.");
    return;
  }
  state.contextPaths.push(state.previewPath);
  $("attach-preview").disabled = true;
  renderAttachmentStrip();
  closeContextPanel();
  $("prompt").focus();
}

async function loadChanges() {
  if (!state.threadId || !state.capabilities.includes("changes.snapshot")) {
    state.changes = null;
    renderChanges();
    return;
  }
  const scope = workspaceScope();
  const result = await rpc("changes.snapshot", baseThreadParams());
  if (scope !== workspaceScope() || !Array.isArray(result.entries)) return;
  state.changes = result;
  renderChanges();
}

function workspaceEditor(method, params, title, detail, initial, buttonLabel, mode) {
  const scope = workspaceScope();
  const dialog = $("workspace-editor"), input = $("workspace-input"), submit = $("workspace-submit");
  $("workspace-operation-title").textContent = title;
  $("workspace-operation-detail").textContent = detail;
  $("workspace-operation-issue").textContent = "";
  input.hidden = !mode;
  input.value = initial;
  input.readOnly = false;
  input.rows = mode === "content" ? 18 : 3;
  input.setAttribute("aria-label", mode === "content" ? "File content" : title);
  dialog.classList.toggle("editing", mode === "content");
  submit.disabled = false;
  submit.textContent = buttonLabel;
  $("workspace-cancel").disabled = false;
  const cancel = () => {
    if (!submit.disabled && (input.value === initial || confirm("Discard unsaved edits?"))) dialog.close();
  };
  dialog.oncancel = event => { event.preventDefault(); cancel(); };
  $("workspace-cancel").onclick = cancel;
  dialog.onclose = () => { input.value = ""; submit.onclick = null; };
  submit.onclick = async () => {
    if (scope !== workspaceScope() || !state.token || state.readOnly || !state.live) {
      $("workspace-operation-issue").textContent = "Workspace changed. Close and review the current session.";
      return;
    }
    const data = {...baseThreadParams(), ...params};
    if (mode) data[mode] = input.value;
    if (mode === "content" && new TextEncoder().encode(input.value).length > 262144) {
      $("workspace-operation-issue").textContent = "File exceeds 256 KiB.";
      return;
    }
    if (mode === "value" && !input.value.trim()) {
      $("workspace-operation-issue").textContent = "Enter a value first.";
      return;
    }
    submit.disabled = true;
    $("workspace-cancel").disabled = true;
    input.readOnly = true;
    submit.textContent = "Waiting for Zed…";
    const request = crypto.randomUUID();
    try {
      for (let i=0; i<45; i++) {
        if (scope !== workspaceScope() || !state.token) throw new Error("Connection changed.");
        const result = await rpc(method, data, request);
        if (scope !== workspaceScope()) throw new Error("Workspace changed.");
        if (result.outcome === "succeeded") {
          dialog.close();
          if (mode === "content") await previewProjectFile(params.path);
          else await loadChanges();
          return;
        }
        if (result.outcome !== "running") break;
        await new Promise(resolve=>setTimeout(resolve,450));
      }
      throw new Error("No final acknowledgement.");
    } catch (error) {
      $("workspace-operation-issue").textContent = error.message + " Check the file or repository before trying again.";
      submit.textContent = "Review in Zed";
      $("workspace-cancel").disabled = false;
      $("workspace-cancel").onclick = () => dialog.close();
    }
  };
  dialog.showModal();
  (mode ? input : $("workspace-cancel")).focus();
}

function renderGitActions(repository) {
  const controls = $("git-actions");
  controls.replaceChildren();
  controls.hidden = true;
  if (!repository || state.readOnly || !state.live) return;
  for (const [action, label, message, prompt] of [
    ["commit","Commit staged","Commit staged changes and run repository hooks.","Commit message"],
    ["branch","Create branch","Create a branch from HEAD and switch to it.","New branch name"],
    ["switch","Switch branch","Switch the active branch in desktop Zed.","Existing branch name"],
    ["stash","Stash tracked","Stash changes to tracked files, including staged modifications."],
    ["apply","Apply stash","Apply the newest stash without deleting it. Conflicts are possible."],
    ["pull","Pull","Fetch and merge this branch from origin. Conflicts are possible."],
    ["push","Push","Publish this branch and its commits to origin."]
  ]) {
    const sync = action === "push" || action === "pull";
    const method = sync ? "changes.sync" : "changes.git";
    if (!state.capabilities.includes(method)) continue;
    controls.hidden = false;
    const button = document.createElement("button");
    button.textContent = label;
    button.className = "quiet";
    button.onclick = () => workspaceEditor(method, {
      action, revision:repository.revision, branch:repository.branch || "", value:sync ? "origin" : ""
    }, prompt || label, [state.projectLabel, repository.branch || "Detached HEAD", message].filter(Boolean).join(" · "),
       "", label, prompt ? "value" : "");
    controls.append(button);
  }
}
function renderChanges() {
  renderGitActions(state.changes?.repository);
  const summary = $("changes-summary");
  const list = $("changes-list");
  list.replaceChildren();
  $("git-diff").classList.add("hidden");
  $("diff-search").classList.add("hidden");
  $("wrap-diff").classList.add("hidden");
  $("expand-diff").classList.add("hidden");
  $("diff-search-count").textContent = "";
  state.diffContent = "";
  state.diffHunks = [];
  state.diffHunkIndex = -1;
  for (const id of ["diff-prev", "diff-next", "diff-position"]) $(id).classList.add("hidden");
  $("load-diff").disabled = true;
  if (!state.capabilities.includes("changes.snapshot")) {
    summary.textContent = "Restart the updated patched Zed build to inspect repository changes.";
    return;
  }
  if (!state.changes?.repository) {
    summary.textContent = "No active Git repository is available for this exposed project.";
    return;
  }
  const repository = state.changes.repository;
  $("load-diff").disabled = !state.capabilities.includes("changes.diff");
  summary.textContent = `${repository.branch || "Detached HEAD"} · ${state.changes.entries.length} changed file${state.changes.entries.length === 1 ? "" : "s"}`;
  for (const entry of state.changes.entries) {
    const item = document.createElement("div");
    item.className = "change-item";
    const row = document.createElement("button");
    row.type = "button";
    row.className = "context-row";
    const path = document.createElement("span");
    path.textContent = entry.path;
    const status = document.createElement("small");
    status.textContent = `${String(entry.status || "changed").toUpperCase()} · ${String(entry.staging || "unstaged").toUpperCase()}`;
    row.append(path, status);
    row.addEventListener("click", () => {
      const projectPath = state.projectFiles.find((file) => file.kind === "file" && (file.path === entry.path || entry.path.endsWith(`/${file.path}`)))?.path;
      if (projectPath) previewProjectFile(projectPath);
      switchContextTab("files");
    });
    item.append(row);
    const operation = document.createElement("button");
    operation.type = "button";
    operation.className = "quiet change-action";
    const unstage = entry.staging === "staged";
    operation.textContent = unstage ? "Unstage" : "Stage";
    operation.disabled = !state.capabilities.includes(unstage ? "changes.unstage" : "changes.stage");
    operation.addEventListener("click", () => mutateChanges(entry.path, unstage ? "changes.unstage" : "changes.stage", operation));
    item.append(operation);
    list.append(item);
  }
  if (!state.changes.entries.length) {
    const clean = document.createElement("p");
    clean.className = "muted";
    clean.textContent = "Working tree clean.";
    list.append(clean);
  }
}

async function mutateChanges(path, method, button) {
  const scope = workspaceScope();
  const threadParams = baseThreadParams();
  const revision = state.changes?.repository?.revision;
  if (!revision) return;
  const requestId = crypto.randomUUID();
  button.disabled = true;
  const original = button.textContent;
  button.textContent = `${original}…`;
  try {
    for (let attempt = 0; attempt < 40; attempt += 1) {
      if (scope !== workspaceScope()) return;
      const result = await rpc(method, { ...threadParams, revision, paths: [path] }, requestId);
      if (scope !== workspaceScope()) return;
      if (result.outcome === "succeeded") {
        notice(`${original}d ${path} in desktop Zed.`);
        await loadChanges();
        return;
      }
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
    throw new Error(`Zed did not finish ${original.toLocaleLowerCase()}ing ${path}.`);
  } catch (error) { if (scope === workspaceScope()) workspaceNotice(error.message); }
  finally {
    button.textContent = original;
    button.disabled = false;
  }
}

async function loadGitDiff() {
  const scope = workspaceScope();
  const threadParams = baseThreadParams();
  const revision = state.changes?.repository?.revision;
  if (!revision || !state.capabilities.includes("changes.diff")) return;
  const button = $("load-diff");
  button.disabled = true;
  button.textContent = "Loading diff…";
  try {
    for (let attempt = 0; attempt < 40; attempt += 1) {
      if (scope !== workspaceScope()) return;
      const result = await rpc("changes.diff", { ...threadParams, revision });
      if (scope !== workspaceScope()) return;
      if (result.revision !== revision) throw new Error("Zed returned a diff for another repository revision.");
      if (result.outcome === "ready") {
        state.diffContent = result.diff || "No textual diff.";
        renderReviewCode($("git-diff").querySelector("code"), state.diffContent, "diff", null, $("diff-search").value);
        state.diffHunks = state.diffContent.split("\n").flatMap((line, index) => line.startsWith("@@") ? [index] : []);
        state.diffHunkIndex = -1;
        for (const id of ["diff-prev", "diff-next", "diff-position"]) $(id).classList.toggle("hidden", !state.diffHunks.length);
        $("diff-position").textContent = `${state.diffHunks.length} hunk${state.diffHunks.length === 1 ? "" : "s"}`;
        $("diff-prev").disabled = true;
        $("diff-next").disabled = !state.diffHunks.length;
        setWrap($("git-diff"), $("wrap-diff"), true);
        for (const id of ["git-diff", "diff-search", "wrap-diff", "expand-diff"]) $(id).classList.remove("hidden");
        button.textContent = result.truncated ? "Diff truncated" : "Refresh unified diff";
        return;
      }
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
    throw new Error("The native Git diff timed out. Try again.");
  } catch (error) {
    if (scope !== workspaceScope()) return;
    workspaceNotice(error.message);
    button.textContent = "View unified diff";
  } finally {
    if (scope !== workspaceScope()) return;
    button.disabled = false;
  }
}

async function loadTerminals() {
  if (!state.threadId) return;
  const scope = workspaceScope();
  await refreshCapabilities();
  if (scope !== workspaceScope()) return;
  await loadTaskCatalog();
  if (scope !== workspaceScope()) return;
  if (!state.capabilities.includes("terminal.list")) {
    state.terminals = [];
    state.selectedTerminalId = null;
    state.terminalSnapshot = null;
    renderTerminals();
    return;
  }
  const result = await rpc("terminal.list", baseInstanceParams());
  if (scope !== workspaceScope()) return;
  state.terminals = Array.isArray(result.terminals) ? result.terminals : [];
  if (!state.terminals.some((terminal) => terminal.terminal_id === state.selectedTerminalId)) {
    const remembered = safeStore.read(terminalRecoveryKey());
    state.selectedTerminalId = state.terminals.find((terminal) => terminal.terminal_id === remembered)?.terminal_id || state.terminals[0]?.terminal_id || null;
  }
  renderTerminals();
  if (state.selectedTerminalId) {
    safeStore.write(terminalRecoveryKey(), state.selectedTerminalId);
    await loadTerminalSnapshot();
    if (scope !== workspaceScope()) return;
  }
}

async function loadTaskCatalog() {
  if (!state.threadId) return;
  const scope = workspaceScope();
  if (!state.capabilities.includes("task.catalog")) {
    state.taskCatalog = [];
    renderTaskCatalog();
    return;
  }
  const result = await rpc("task.catalog", baseInstanceParams());
  if (scope !== workspaceScope()) return;
  state.taskCatalog = Array.isArray(result.tasks) ? result.tasks : [];
  renderTaskCatalog();
}

function renderTaskCatalog() {
  const select = $("task-select");
  const supported = state.capabilities.includes("task.catalog");
  $("task-launcher").classList.toggle("hidden", !supported);
  const prior = select.value;
  select.replaceChildren();
  for (const task of state.taskCatalog) {
    const option = document.createElement("option");
    option.value = task.task_id;
    option.textContent = task.source ? `${task.label} · ${task.source}` : task.label;
    select.append(option);
  }
  if (!state.taskCatalog.length) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = supported ? "No configured tasks" : "Task launching unavailable";
    select.append(option);
  }
  if (state.taskCatalog.some((task) => task.task_id === prior)) select.value = prior;
  const enabled = state.capabilities.includes("task.run") && state.taskCatalog.length > 0;
  select.disabled = !enabled;
  $("run-task").disabled = !enabled;
  $("task-help").textContent = supported
    ? "Runs the selected task through Zed's configured task inventory."
    : "Enable Start Configured Tasks in ZedLink settings.";
}

async function runConfiguredTask(event) {
  const scope = workspaceScope();
  event.preventDefault();
  const taskId = $("task-select").value;
  if (!taskId || !state.capabilities.includes("task.run")) return;
  $("run-task").disabled = true;
  try {
    await rpc("task.run", { ...baseInstanceParams(), task_id: taskId }, crypto.randomUUID());
    if (scope !== workspaceScope()) return;
    notice("Zed started the configured task.");
    await new Promise((resolve) => setTimeout(resolve, 250));
    if (scope !== workspaceScope()) return;
    await loadTerminals();
    if (scope !== workspaceScope()) return;
  } catch (error) { if (scope === workspaceScope()) workspaceNotice(error.message); }
  finally { if (scope === workspaceScope()) $("run-task").disabled = false; }
}

async function loadDebugger() {
  if (!state.threadId) return;
  const scope = workspaceScope();
  if (state.capabilities.includes("debugger.catalog")) {
    const catalog = await rpc("debugger.catalog", baseInstanceParams());
    if (scope !== workspaceScope()) return;
    state.debuggerCatalog = Array.isArray(catalog.scenarios) ? catalog.scenarios : [];
  } else {
    state.debuggerCatalog = [];
  }
  if (!state.capabilities.includes("debugger.snapshot")) {
    state.debuggerSessions = [];
    renderDebugger();
    return;
  }
  const result = await rpc("debugger.snapshot", baseInstanceParams());
  if (scope !== workspaceScope()) return;
  state.debuggerSessions = Array.isArray(result.sessions) ? result.sessions : [];
  state.lastDebuggerSnapshotAt = Date.now();
  renderDebugger();
}

function debuggerButton(label, action, session, thread = null) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = action === "stop" ? "danger" : "quiet";
  button.textContent = label;
  button.disabled = !state.capabilities.includes("debugger.control");
  button.addEventListener("click", () => controlDebugger(session.session_id, action, thread?.thread_id));
  return button;
}

function renderDebugger() {
  const select = $("debugger-select");
  const prior = select.value;
  select.replaceChildren();
  for (const scenario of state.debuggerCatalog) {
    const option = document.createElement("option");
    option.value = scenario.scenario_id;
    option.textContent = `${scenario.label} · ${scenario.adapter}`;
    select.append(option);
  }
  if (!state.debuggerCatalog.length) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = state.capabilities.includes("debugger.catalog") ? "No configured debuggers" : "Debugger launching disabled";
    select.append(option);
  }
  if (state.debuggerCatalog.some((scenario) => scenario.scenario_id === prior)) select.value = prior;
  const launchEnabled = state.capabilities.includes("debugger.launch") && state.debuggerCatalog.length > 0;
  select.disabled = !launchEnabled;
  $("launch-debugger").disabled = !launchEnabled;
  $("debugger-launch-help").textContent = state.capabilities.includes("debugger.catalog")
    ? "Starts only a debugger configuration already saved in Zed for this project."
    : "Enable Start Configured Debuggers in desktop ZedLink settings, then restart patched Zed.";
  const list = $("debugger-list");
  list.replaceChildren();
  const supported = state.capabilities.includes("debugger.snapshot");
  $("debug-help").textContent = supported
    ? "Controls use the same native DAP session shown in desktop Zed."
    : "Enable View Debugger Sessions in desktop ZedLink settings, then restart patched Zed.";
  for (const session of state.debuggerSessions) {
    const article = document.createElement("article");
    article.className = "debug-session";
    const header = document.createElement("header");
    const identity = document.createElement("div");
    const label = document.createElement("strong");
    label.textContent = session.label || "Debugger";
    const adapter = document.createElement("small");
    adapter.textContent = `${session.adapter || "DAP"}${session.terminated ? " · stopped" : ""}`;
    identity.append(label, adapter);
    const sessionActions = document.createElement("div");
    sessionActions.className = "debug-actions";
    if (!session.terminated) {
      if (session.capabilities?.restart) sessionActions.append(debuggerButton("Restart", "restart", session));
      sessionActions.append(debuggerButton("Stop", "stop", session));
    }
    header.append(identity, sessionActions);
    article.append(header);
    for (const thread of session.threads || []) {
      const row = document.createElement("div");
      row.className = "debug-thread";
      const info = document.createElement("div");
      const name = document.createElement("span");
      name.textContent = thread.name || `Thread ${thread.thread_id}`;
      const status = document.createElement("small");
      status.textContent = String(thread.status || "unknown").toUpperCase();
      info.append(name, status);
      const actions = document.createElement("div");
      actions.className = "debug-actions";
      if (thread.status === "running") actions.append(debuggerButton("Pause", "pause", session, thread));
      if (thread.status === "stopped") {
        actions.append(
          debuggerButton("Continue", "continue", session, thread),
          debuggerButton("Over", "step_over", session, thread),
          debuggerButton("Into", "step_in", session, thread),
          debuggerButton("Out", "step_out", session, thread),
        );
        if (session.capabilities?.step_back) actions.append(debuggerButton("Back", "step_back", session, thread));
      }
      row.append(info, actions);
      article.append(row);
    }
    list.append(article);
  }
  if (!state.debuggerSessions.length) {
    const empty = document.createElement("p");
    empty.className = "muted";
    empty.textContent = supported ? "No debugger session is running in this Zed project." : "Debugger access is unavailable.";
    list.append(empty);
  }
}

async function launchConfiguredDebugger(event) {
  const scope = workspaceScope();
  event.preventDefault();
  const scenarioId = $("debugger-select").value;
  if (!scenarioId || !state.capabilities.includes("debugger.launch")) return;
  $("launch-debugger").disabled = true;
  try {
    await rpc("debugger.launch", { ...baseInstanceParams(), scenario_id: scenarioId }, crypto.randomUUID());
    if (scope !== workspaceScope()) return;
    notice("Zed started the configured debugger.");
    await new Promise((resolve) => setTimeout(resolve, 350));
    if (scope !== workspaceScope()) return;
    await loadDebugger();
    if (scope !== workspaceScope()) return;
  } catch (error) { if (scope === workspaceScope()) workspaceNotice(error.message); }
  finally { if (scope === workspaceScope()) $("launch-debugger").disabled = false; }
}

async function controlDebugger(sessionId, action, threadId) {
  const scope = workspaceScope();
  const params = { ...baseInstanceParams(), session_id: sessionId, action };
  if (threadId !== undefined && threadId !== null) params.thread_id = threadId;
  try {
    await rpc("debugger.control", params, crypto.randomUUID());
    if (scope !== workspaceScope()) return;
    await new Promise((resolve) => setTimeout(resolve, 180));
    if (scope !== workspaceScope()) return;
    await loadDebugger();
    if (scope !== workspaceScope()) return;
  } catch (error) { if (scope === workspaceScope()) workspaceNotice(error.message); }
}

async function loadTerminalSnapshot() {
  if (!state.threadId) return;
  const scope = workspaceScope();
  if (!state.selectedTerminalId || !state.capabilities.includes("terminal.snapshot")) return;
  const terminalId = state.selectedTerminalId;
  const result = await rpc("terminal.snapshot", { ...baseInstanceParams(), terminal_id: terminalId });
  if (scope !== workspaceScope()) return;
  if (state.selectedTerminalId !== terminalId) return;
  state.terminalSnapshot = result;
  state.lastTerminalSnapshotAt = Date.now();
  renderTerminalSnapshot();
}

function renderTerminals() {
  const select = $("terminal-select");
  const prior = state.selectedTerminalId;
  select.replaceChildren();
  const supported = state.capabilities.includes("terminal.list");
  const canInput = state.capabilities.includes("terminal.input");
  $("terminal-mode").textContent = supported ? (canInput ? "Interactive" : "Read only") : "Access off";
  $("terminal-mode").title = $("terminal-mode").textContent;
  $("terminal-mode").setAttribute("aria-label", $("terminal-mode").textContent);
  $("copy-terminal").disabled = !state.terminalSnapshot;
  $("terminal-mode").dataset.state = supported ? (canInput ? "interactive" : "readonly") : "off";
  $("terminal-help").textContent = supported
    ? (canInput ? "Live output and input from the selected terminal in desktop Zed." : "Terminal output is available. Enable Send Terminal Input in ZedLink settings to type here.")
    : "Enable View Project Terminals in ZedLink settings. Changes now apply without restarting Zed.";
  for (const terminal of state.terminals) {
    const option = document.createElement("option");
    option.value = terminal.terminal_id;
    const status = terminal.task?.status?.state;
    option.textContent = `${terminal.title || "Terminal"}${status ? ` · ${status}` : ""}`;
    select.append(option);
  }
  if (!state.terminals.length) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = supported ? "No terminal open in Zed" : "Terminal access unavailable";
    select.append(option);
  }
  select.disabled = !supported || !state.terminals.length;
  if (state.terminals.some((terminal) => terminal.terminal_id === prior)) select.value = prior;
  $("terminal-preview").classList.toggle("hidden", !state.selectedTerminalId);
}

function appendTerminalText(container, text) {
  // Private-use shell icons must not expand a native one-cell column into a tofu box.
  for (const segment of text.split(/([\uE000-\uF8FF\u{F0000}-\u{FFFFD}\u{100000}-\u{10FFFD}])/u)) {
    if (!segment) continue;
    const code = segment.codePointAt(0);
    if ((code >= 0xe000 && code <= 0xf8ff) || code >= 0xf0000) {
      const glyph = document.createElement("span");
      glyph.className = "terminal-glyph";
      glyph.textContent = segment;
      container.append(glyph);
    } else container.append(document.createTextNode(segment));
  }
}

function renderTerminalSnapshot() {
  $("copy-terminal").disabled = !state.terminalSnapshot;
  const snapshot = state.terminalSnapshot;
  if (!snapshot || snapshot.terminal?.terminal_id !== state.selectedTerminalId) return;
  const draftKey = `${terminalRecoveryKey()}.${state.selectedTerminalId}.draft`;
  if ($("terminal-input").dataset.draftKey !== draftKey) {
    setTerminalInputMode(false);
    $("terminal-input").dataset.draftKey = draftKey;
    $("terminal-input").value = safeStore.read(draftKey) || "";
  }
  $("terminal-title").textContent = snapshot.terminal.title || "Terminal";
  const output = $("terminal-output");
  const followOutput = !output.textContent || output.scrollHeight - output.scrollTop - output.clientHeight < 36;
  const runs = snapshot.styled_runs;
  if (Array.isArray(runs) && runs.length > 0 && runs.length <= 2048 && runs.every(run => typeof run.text === "string")) {
    const fragment = document.createDocumentFragment();
    for (const run of runs) {
      const span = document.createElement("span");
      appendTerminalText(span, run.text);
      if (/^#[0-9a-f]{6}$/i.test(run.foreground)) span.style.color = run.foreground;
      if (/^#[0-9a-f]{6}$/i.test(run.background)) span.style.backgroundColor = run.background;
      if (run.bold) span.style.fontWeight = "700";
      if (run.italic) span.style.fontStyle = "italic";
      if (run.underline) span.style.textDecoration = "underline";
      if (run.dim) span.style.opacity = "0.7";
      fragment.append(span);
    }
    output.replaceChildren(fragment);
  } else {
    output.replaceChildren();
    appendTerminalText(output, snapshot.content || "");
  }
  if (followOutput) output.scrollTop = output.scrollHeight;
  const canInput = state.capabilities.includes("terminal.input");
  $("terminal-input-form").classList.toggle("hidden", !canInput);
  $("terminal-read-only").classList.toggle("hidden", canInput);
  $("terminal-input").disabled = !canInput;
  $("terminal-keys").classList.toggle("hidden", !canInput);
  $("terminal-hide-keyboard").classList.toggle("hidden", !canInput);
  $("terminal-help").classList.toggle("hidden", canInput);
  const running = snapshot.terminal.task?.status?.state === "running";
  $("terminal-stop").classList.toggle("hidden", !running || !state.capabilities.includes("task.stop"));
}

let terminalLiveInput = false;
let terminalInputQueue = Promise.resolve();
let terminalInputGeneration = 0;
let terminalPendingBytes = 0;
const terminalKeys = { escape: "\x1b", tab: "\t", interrupt: "\x03", up: "\x1b[A", down: "\x1b[B", left: "\x1b[D", right: "\x1b[C", backspace: "\x7f", enter: "\r" };

function queueTerminalInput(input) {
  if (!input || !state.selectedTerminalId || !state.capabilities.includes("terminal.input")) return;
  const bytes = new TextEncoder().encode(input).length;
  if (bytes > 16384 || terminalPendingBytes + bytes > 16384) { notice("Terminal input is too large. Wait for pending input to finish."); return; }
  const params = { ...baseInstanceParams(), terminal_id: state.selectedTerminalId, input };
  const target = state.targetId;
  const generation = terminalInputGeneration;
  const requestId = crypto.randomUUID();
  terminalPendingBytes += bytes;
  terminalInputQueue = terminalInputQueue.then(async () => {
    if (generation !== terminalInputGeneration || params.terminal_id !== state.selectedTerminalId || target !== state.targetId || params.instance_id !== baseInstanceParams().instance_id || params.epoch !== baseInstanceParams().epoch) return;
    try {
      await rpc("terminal.input", params, requestId);
    } catch (error) {
      // Do not replay keystrokes whose delivery is unknown, or send queued input after an error.
      terminalInputGeneration += 1;
      notice(`Terminal input stopped: ${error.message}. Check the terminal before typing again.`);
    }
  }).finally(() => { terminalPendingBytes -= bytes; });
  return terminalInputQueue;
}

async function sendTerminalInput(event) {
  event.preventDefault();
  const input = $("terminal-input");
  const pending = queueTerminalInput(terminalLiveInput || !input.value ? "\r" : `${input.value}\n`);
  if (!pending) return;
  input.value = terminalLiveInput ? "\u200b" : "";
  if (input.dataset.draftKey) safeStore.remove(input.dataset.draftKey);
  await pending;
  await loadTerminalSnapshot();
}

function setTerminalInputMode(live) {
  terminalLiveInput = live;
  $("terminal-live-hint").classList.toggle("hidden", !live);
  const input = $("terminal-input");
  input.value = live ? "\u200b" : "";
  input.placeholder = live ? "Type directly in terminal" : "Type a command";
  $("terminal-live-input").textContent = live ? "Keyboard" : "Command";
  $("terminal-live-input").setAttribute("aria-pressed", String(live));
}

function terminalTypedInput(event) {
  if (!terminalLiveInput || event.isComposing) return;
  const input = $("terminal-input");
  const text = input.value.replaceAll("\u200b", "");
  if (text) queueTerminalInput(text);
  input.value = "\u200b";
}

async function stopSelectedTask() {
  const scope = workspaceScope();
  if (!state.selectedTerminalId || !state.capabilities.includes("task.stop")) return;
  try {
    await rpc("task.stop", { ...baseInstanceParams(), terminal_id: state.selectedTerminalId }, crypto.randomUUID());
    if (scope !== workspaceScope()) return;
    await new Promise((resolve) => setTimeout(resolve, 150));
    if (scope !== workspaceScope()) return;
    await loadTerminals();
    if (scope !== workspaceScope()) return;
  } catch (error) { if (scope === workspaceScope()) workspaceNotice(error.message); }
}

function renderActivityIndex() {
  const list = $("activity-index");
  list.replaceChildren();
  const items = $("transcript-entries").querySelectorAll(".message.tool, details.thinking-block");
  items.forEach((item, index) => {
    const row = document.createElement("button");
    row.type = "button";
    row.className = "context-row";
    const label = document.createElement("span");
    label.textContent = item.matches(".message.tool")
      ? item.querySelector(".tool-title")?.textContent || `Tool ${index + 1}`
      : `Thinking ${index + 1}`;
    const kind = document.createElement("small");
    kind.textContent = item.matches(".message.tool") ? "TOOL" : "THINKING";
    row.append(label, kind);
    row.addEventListener("click", () => {
      closeContextPanel();
      item.scrollIntoView({ behavior: "smooth", block: "center" });
      if (item.tagName === "DETAILS") item.open = true;
    });
    list.append(row);
  });
  if (!items.length) {
    const empty = document.createElement("p");
    empty.className = "muted";
    empty.textContent = "No thinking or tool activity is present in the loaded transcript.";
    list.append(empty);
  }
}

const workspaceTabs = ["files", "changes", "terminal", "debug", "activity"];
function workspaceViewKey() {
  return `zedlink.workspace.${targetScope()}.${state.instanceId}.${state.epoch}.${state.threadId}`;
}
function workspaceScope() { return `${workspaceViewKey()}.${state.workspaceGeneration}`; }
function savedWorkspaceView() {
  try { return JSON.parse(safeStore.read(workspaceViewKey()) || "{}") || {}; }
  catch { return {}; }
}
function saveWorkspaceView() {
  if (!state.threadId) return;
  safeStore.write(workspaceViewKey(), JSON.stringify({
    tab: $("context-mobile-view").value || "files", directory: state.projectDirectory,
  }));
}
function renderWorkspaceIdentity() {
  const thread = state.threads.find(item => item.thread_id === state.threadId);
  $("show-context").classList.toggle("hidden", !thread);
  $("show-context").disabled = !thread;
  $("context-project").textContent = state.projectLabel || "Approved project";
  $("context-project").title = "Files and tools belong to this approved project and are shared by its conversations.";
  $("context-conversation").textContent = thread ? `${thread.title || "Untitled chat"} · ${normalizeAgent(thread.agent).name}` : "";
  $("context-panel").dataset.threadId = state.threadId || "";
}
function workspaceNotice(message) {
  $("workspace-notice").textContent = message;
  $("workspace-notice").classList.toggle("hidden", !message);
}
function resetConversationWorkspace() {
  state.workspaceGeneration += 1;
  closeContextPanel();
  document.body.classList.remove("context-wide", "context-floating");
  $("expand-workspace").setAttribute("aria-pressed", "false");
  $("float-workspace").setAttribute("aria-pressed", "false");
  $("float-workspace").setAttribute("aria-label", "Float workspace");
  state.terminals = []; state.selectedTerminalId = null; state.terminalSnapshot = null;
  state.taskCatalog = []; state.debuggerCatalog = []; state.debuggerSessions = [];
  state.projectFiles = []; state.projectFolderEntries = null; state.projectSearchMatches = [];
  state.fileRenderSignature = null;
  state.projectSearchTruncated = false; state.projectFilesTruncated = false;
  state.directoryRequest += 1; state.previewRequest += 1;
  state.changes = null; state.previewPath = null; state.previewContent = "";
  $("context-files").classList.remove("file-reading");
  $("file-preview").classList.add("hidden");
  for (const id of ["file-list", "file-preview-content", "file-preview-name", "file-preview-note", "project-search-results", "terminal-output", "terminal-title"]) $(id).replaceChildren();
  for (const id of ["file-search", "project-search", "terminal-input"]) $(id).value = "";
  delete $("terminal-input").dataset.draftKey;
  setTerminalInputMode(false);
  $("project-search-status").classList.add("hidden");
  $("project-search-results").classList.add("hidden");
  const search = $("project-search-form").querySelector("button"); search.disabled = false; search.textContent = "Search";
  renderTerminals(); renderTaskCatalog(); renderDebugger(); renderChanges();
  workspaceNotice("");
  const view = savedWorkspaceView();
  state.projectDirectory = typeof view.directory === "string" ? view.directory : "";
  $("context-mobile-view").value = workspaceTabs.includes(view.tab) ? view.tab : "files";
  renderWorkspaceIdentity();
}

$("context-mobile-view").addEventListener("change", (event) => switchContextTab(event.target.value));

function switchContextTab(tab) {
  if (!state.threadId || !workspaceTabs.includes(tab)) return;
  const scope = workspaceScope();
  const failed = error => { if (scope === workspaceScope()) workspaceNotice(error.message); };
  workspaceNotice("");
  if (tab === "terminal" && safeStore.read("zedlink.terminalWrap") === null) {
    terminalWrap = matchMedia("(max-width: 760px)").matches;
    renderTerminalWrap();
  }
  document.querySelector(".terminal-tools").open = false;
  $("context-mobile-view").value = tab;
  $("context-panel").classList.toggle("terminal-context", tab === "terminal");
  $("context-panel").classList.toggle("files-context", tab === "files");
  for (const name of ["files", "changes", "terminal", "debug", "activity"]) {
    $(`context-${name}-tab`).setAttribute("aria-selected", String(name === tab));
    $(`context-${name}-tab`).tabIndex = name === tab ? 0 : -1;
    $(name === "activity" ? "context-activity-view" : `context-${name}`).classList.toggle("hidden", name !== tab);
  }
  if (tab === "files") loadProjectFiles().catch(failed);
  if (tab === "changes") loadChanges().catch(failed);
  if (tab === "terminal") loadTerminals().catch(failed);
  if (tab === "debug") loadDebugger().catch(failed);
  if (tab === "activity") renderActivityIndex();
  saveWorkspaceView();
}

let workspaceTrigger = "show-actions";
function openContextPanel(tab = null, trigger = "show-actions") {
  if (!state.threadId || !state.threads.some(thread => thread.thread_id === state.threadId)) return;
  workspaceTrigger = trigger;
  const remembered = savedWorkspaceView().tab;
  tab = tab || (workspaceTabs.includes(remembered) ? remembered : "files");
  renderWorkspaceIdentity();
  document.body.classList.add("context-open");
  $("context-panel").classList.remove("hidden");
  syncWorkspaceInteractivity();
  if (matchMedia("(min-width: 1300px)").matches) setWorkspaceWidth(workspaceWidth ?? Math.min(480, Math.max(360, workspace.getBoundingClientRect().width * .28)));
  $("chat-tools").setAttribute("aria-expanded", "true");
  $("show-context").setAttribute("aria-expanded", "true");
  $("show-context").setAttribute("aria-label", "Close workspace");
  $("show-context").title = "Close workspace";
  switchContextTab(tab);
  $("close-context").focus({ preventScroll: true });
}

function closeContextPanel() {
  $("terminal-input").blur();
  terminalInputGeneration += 1;
  document.body.classList.remove("context-open");
  $("context-panel").classList.add("hidden");
  syncWorkspaceInteractivity();
  $("chat-tools").setAttribute("aria-expanded", "false");
  $("show-context").setAttribute("aria-expanded", "false");
  $("show-context").setAttribute("aria-label", "Open workspace");
  $("show-context").title = "Open workspace";
}

function readingPreferences() {
  let saved = {};
  try { saved = JSON.parse(safeStore.read("zedlink.readingPreferences") || "{}"); } catch { /* use defaults */ }
  if (!saved || typeof saved !== "object") saved = {};
  const choice = (key, values, fallback) => values.includes(saved[key]) ? saved[key] : fallback;
  return {
    theme: choice("theme", ["midnight", "oled", "graphite", "slate", "paper"], "oled"),
    width: choice("width", ["comfortable", "wide", "focused"], "comfortable"),
    size: choice("size", ["default", "large"], "default"),
    density: choice("density", ["comfortable", "compact"], "comfortable"),
    codeWrap: saved.codeWrap === true,
    sendShortcut: choice("sendShortcut", ["enter", "modified"], "enter"),
  };
}
function applyReadingPreferences(preferences) {
  document.body.dataset.readingTheme = preferences.theme;
  document.documentElement.style.colorScheme = preferences.theme === "paper" ? "light" : "dark";
  const themeLabel = preferences.theme === "paper" ? "Switch to OLED black" : "Switch to light theme";
  $("pair-theme").textContent = preferences.theme === "paper" ? "OLED black" : "Light theme";
  $("pair-theme").title = themeLabel;
  document.querySelector('meta[name="theme-color"]').content = getComputedStyle(document.body).getPropertyValue("--page").trim();
  $("reading-theme").value = preferences.theme;
  document.body.dataset.readingWidth = preferences.width;
  document.body.dataset.readingSize = preferences.size;
  document.body.dataset.readingDensity = preferences.density;
  document.body.dataset.readingCodeWrap = String(preferences.codeWrap);
  $("send-shortcut").value = preferences.sendShortcut;
  const hint = preferences.sendShortcut === "modified"
    ? "Ctrl or ⌘ + Enter to send, Enter for a new line"
    : "Enter to send, Shift Enter for a new line";
  $("composer-hint").textContent = hint + ". Type slash to browse commands. The Send button becomes Stop while Zed is running.";
  $("reading-width").value = preferences.width;
  $("reading-size").value = preferences.size;
  $("reading-density").value = preferences.density;
  $("reading-code-wrap").checked = preferences.codeWrap;
}
function toggleGatewayTheme() {
  const picker = $("reading-theme");
  picker.value = picker.value === "paper" ? "oled" : "paper";
  picker.dispatchEvent(new Event("change"));
  redrawMachines();
}
$("pair-theme").addEventListener("click", toggleGatewayTheme);
applyReadingPreferences(readingPreferences());
for (const id of ["reading-theme", "reading-width", "reading-size", "reading-density", "reading-code-wrap", "send-shortcut"]) {
  $(id).addEventListener("change", () => {
    const preferences = {
      theme: $("reading-theme").value,
      width: $("reading-width").value,
      size: $("reading-size").value,
      density: $("reading-density").value,
      codeWrap: $("reading-code-wrap").checked,
      sendShortcut: $("send-shortcut").value,
    };
    safeStore.write("zedlink.readingPreferences", JSON.stringify(preferences));
    applyReadingPreferences(preferences);
  });
}

function readUpload(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onerror = () => reject(new Error(`Could not read ${file.name}.`));
    reader.onload = () => {
      const value = String(reader.result || "");
      const comma = value.indexOf(",");
      if (comma < 0) reject(new Error(`Could not encode ${file.name}.`));
      else resolve({ name: file.name, mime_type: file.type || "text/plain", data: value.slice(comma + 1) });
    };
    reader.readAsDataURL(file);
  });
}

async function addUploads(files) {
  const scope = searchIdentity();
  if (!state.live || !state.token || state.readOnly || !state.threadId || !state.capabilities.includes("thread.attachments")) return;
  const selected = Array.from(files);
  $("upload-file").value = "";
  for (const file of selected) {
    if (state.contextPaths.length + state.uploads.length >= 8) {
      notice("A prompt can include at most eight attachments.");
      break;
    }
    if (file.size > 1024 * 1024) {
      notice(`${file.name} is larger than the 1 MiB upload limit.`);
      continue;
    }
    const allowed = file.type.startsWith("text/") || ["application/json", "application/xml", "image/png", "image/jpeg", "image/webp"].includes(file.type);
    if (!allowed) {
      notice(`${file.name} is not a supported text or image file.`);
      continue;
    }
    if (file.type.startsWith("image/") && state.threadSettings?.supports_images === false) {
      notice("The selected Zed model does not support images. Switch to a vision-capable model in desktop Zed, or attach text instead.");
      continue;
    }
    if (!file.type.startsWith("image/") && file.size > 256 * 1024) {
      notice("Text attachments must be 256 KiB or smaller.");
      continue;
    }
    const upload = await readUpload(file);
    if (!state.live || scope !== searchIdentity() || state.readOnly || !state.token) return;
    const size = list => list.reduce((sum, item) => sum + item.data.length, 0);
    if (state.contextPaths.length + state.uploads.length >= 8 || size(state.uploads) + upload.data.length > 1900000) {
      notice("These files exceed the gateway message limit. Send them in separate messages.");
      break;
    }
    const inactive = [...attachmentDrafts.values()].reduce((sum, files) => sum + size(files.uploads), 0);
    if (inactive + size(state.uploads) + upload.data.length > 16 * 1024 * 1024 || attachmentDrafts.size >= 16) {
      notice("Remove files from another draft to free up browser memory.");
      break;
    }
    state.uploads.push(upload);
    renderAttachmentStrip();
  }
}

function renderApprovals(approvals) {
  const next = Array.isArray(approvals) ? approvals : [];
  const signature = JSON.stringify(next);
  state.approvals = next;
  if (signature === state.approvalsSignature) return;
  state.approvalsSignature = signature;
  const panel = $("approvals");
  panel.replaceChildren();
  panel.classList.toggle("hidden", state.approvals.length === 0 || !state.capabilities.includes("approval.respond"));
  $("jump-approval").classList.toggle("hidden", panel.classList.contains("hidden"));
  $("jump-approval").textContent = "Approvals " + next.length;
  for (const approval of state.approvals) {
    const card = document.createElement("article");
    card.className = "approval-card";
    const details = document.createElement("div");
    const title = document.createElement("strong");
    title.textContent = approval.display || approval.tool_name || "Zed tool approval";
    const kind = document.createElement("span");
    kind.className = "approval-kind";
    kind.textContent = approval.authorization_kind === "action_choice" ? "Choose an action" : "Permission requested";
    if (approval.subagent_id) {
      const origin = document.createElement("span");
      origin.className = "approval-origin";
      const agent = state.subagents.find((item) => item.session_id === approval.subagent_id);
      origin.textContent = `Parallel agent · ${agent?.title || agent?.label || String(approval.subagent_id).slice(0, 10)}`;
      details.append(origin);
    }
    const input = document.createElement("small");
    input.textContent = approval.raw_input
      ? (typeof approval.raw_input === "string" ? approval.raw_input : JSON.stringify(approval.raw_input))
      : "Details unavailable. Actions that can make changes are disabled.";
    details.append(kind, title, input);
    const actions = document.createElement("div");
    actions.className = "approval-actions";
    const permissionOptions = approval.permission_options;
    const decisions = Array.isArray(permissionOptions?.decisions) ? permissionOptions.decisions : [];
    if (permissionOptions?.presentation === "dropdown" || permissionOptions?.presentation === "dropdown_with_patterns") {
      const choices = [...new Map(decisions.filter((decision) => Number.isInteger(decision.choice_index)
          && !Array.isArray(decision.selected_pattern_indices))
        .map((decision) => [decision.choice_index, decision.label])).entries()];
      const selector = document.createElement("select");
      selector.setAttribute("aria-label", "Permission scope");
      for (const [index, label] of choices) selector.add(new Option(label || `Choice ${index + 1}`, String(index)));
      if (permissionOptions.presentation === "dropdown_with_patterns" && Array.isArray(permissionOptions.patterns)
          && permissionOptions.patterns.length) selector.add(new Option("Selected command patterns", "patterns"));
      selector.value = String(choices.at(-1)?.[0] ?? 0);
      const patternList = document.createElement("div");
      patternList.className = "approval-patterns hidden";
      for (const pattern of permissionOptions.patterns || []) {
        const label = document.createElement("label");
        const checkbox = document.createElement("input");
        checkbox.type = "checkbox";
        checkbox.value = String(pattern.index);
        checkbox.checked = true;
        label.append(checkbox, document.createTextNode(pattern.display_name || `Pattern ${pattern.index + 1}`));
        patternList.append(label);
      }
      selector.addEventListener("change", () => patternList.classList.toggle("hidden", selector.value !== "patterns"));
      const choose = (action) => {
        const patternMode = selector.value === "patterns";
        const choiceIndex = patternMode ? 0 : Number(selector.value);
        const decision = decisions.find((item) => item.choice_index === choiceIndex && item.action === action);
        if (!decision) return;
        const selectedPatternIndices = patternMode
          ? [...patternList.querySelectorAll("input:checked")].map((item) => Number(item.value)) : [];
        respondApproval(approval, decision, selectedPatternIndices);
      };
      const deny = document.createElement("button");
      deny.type = "button"; deny.className = "quiet"; deny.textContent = "Deny";
      deny.addEventListener("click", () => choose("deny"));
      const allow = document.createElement("button");
      allow.type = "button"; allow.className = "primary"; allow.textContent = "Allow";
      allow.disabled = approval.details_truncated;
      allow.addEventListener("click", () => choose("allow"));
      actions.append(selector, patternList, deny, allow);
    } else if (decisions.length) {
      for (const decision of decisions) {
        const button = document.createElement("button");
        button.type = "button";
        button.textContent = decision.label || "Choose";
        const rejecting = String(decision.option_kind || "").startsWith("reject");
        button.className = rejecting ? "quiet" : "primary";
        button.disabled = approval.details_truncated && (!rejecting || approval.authorization_kind === "action_choice");
        button.addEventListener("click", () => respondApproval(approval, decision));
        actions.append(button);
      }
    } else {
      const deny = document.createElement("button");
      deny.type = "button"; deny.className = "quiet"; deny.textContent = "Deny";
      deny.disabled = !approval.can_deny_once;
      deny.addEventListener("click", () => respondApproval(approval, { legacyDecision: "deny_once" }));
      const approve = document.createElement("button");
      approve.type = "button"; approve.className = "primary"; approve.textContent = "Approve once";
      approve.disabled = !approval.can_approve_once;
      approve.addEventListener("click", () => respondApproval(approval, { legacyDecision: "approve_once" }));
      actions.append(deny, approve);
    }
    card.append(details, actions);
    panel.append(card);
  }
}

async function respondApproval(approval, decision, selectedPatternIndices = []) {
  const patternIndices = selectedPatternIndices.length
    ? selectedPatternIndices : (Array.isArray(decision.selected_pattern_indices) ? decision.selected_pattern_indices : []);
  try {
    await rpc("approval.respond", {
      ...baseThreadParams(), approval_id: approval.approval_id,
      turn_id: approval.turn_id,
      ...(decision.legacyDecision ? { decision: decision.legacyDecision } : {
        option_id: decision.option_id,
        ...(Number.isInteger(decision.choice_index) ? { choice_index: decision.choice_index } : {}),
        ...(patternIndices.length ? { selected_pattern_indices: patternIndices } : {}),
      }),
      ...(approval.subagent_id ? { subagent_id: approval.subagent_id } : {}),
    });
    notice(`Sent “${decision.label || (decision.legacyDecision === "approve_once" ? "Approve once" : "Deny")}” to Zed.`);
  } catch (error) { notice(error.message); }
  await refreshSnapshot().catch((error) => notice(error.message));
}

function renderElicitations(items) {
  state.elicitations = Array.isArray(items) ? items : [];
  const panel = $("elicitations");
  panel.replaceChildren();
  const pending = state.elicitations.filter((item) => item.status === "pending");
  panel.classList.toggle("hidden", !pending.length || !state.capabilities.includes("elicitation.respond"));
  for (const item of pending) {
    const card = document.createElement("article");
    card.className = "approval-card";
    const form = document.createElement("form");
    const title = document.createElement("strong");
    title.textContent = item.request?.message || "Agent needs more information";
    form.append(title);
    const schema = item.request?.requestedSchema;
    const values = {};
    if (schema?.properties && typeof schema.properties === "object") {
      for (const [name, field] of Object.entries(schema.properties)) {
        const label = document.createElement("label");
        label.className = "setting-field";
        const caption = document.createElement("span");
        caption.textContent = field.title || name;
        let input;
        const choices = Array.isArray(field.enum) ? field.enum
          : Array.isArray(field.oneOf) ? field.oneOf.map((option) => option.const)
          : Array.isArray(field.items?.enum) ? field.items.enum
          : Array.isArray(field.items?.oneOf) ? field.items.oneOf.map((option) => option.const) : [];
        if (field.type === "array") {
          input = document.createElement("fieldset");
          values[name] = [];
          for (const option of choices) {
            const row = document.createElement("label");
            const checkbox = document.createElement("input"); checkbox.type = "checkbox"; checkbox.value = String(option);
            checkbox.addEventListener("change", () => { values[name] = [...input.querySelectorAll("input:checked")].map((item) => item.value); });
            row.append(checkbox, document.createTextNode(String(option))); input.append(row);
          }
        } else if (choices.length) {
          input = document.createElement("select");
          for (const option of choices) input.add(new Option(String(option), String(option)));
        } else {
          input = document.createElement("input");
          input.type = field.type === "boolean" ? "checkbox" : field.type === "number" || field.type === "integer" ? "number" : "text";
        }
        if (Array.isArray(schema.required) && schema.required.includes(name)) input.required = true;
        if (field.type !== "array") {
          input.addEventListener("input", () => {
            values[name] = input.type === "checkbox" ? input.checked
              : field.type === "integer" ? Number.parseInt(input.value, 10)
              : field.type === "number" ? Number(input.value) : input.value;
          });
          input.dispatchEvent(new Event("input"));
        }
        label.append(caption, input);
        form.append(label);
      }
    } else if (typeof item.request?.url === "string") {
      const link = document.createElement("a");
      link.href = item.request.url;
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      link.textContent = "Open secure input page";
      form.append(link);
    }
    const actions = document.createElement("div");
    actions.className = "approval-actions";
    const decline = document.createElement("button");
    decline.type = "button"; decline.className = "quiet"; decline.textContent = "Decline";
    decline.addEventListener("click", () => respondElicitation(item, "decline"));
    const accept = document.createElement("button");
    accept.type = "submit"; accept.className = "primary"; accept.textContent = schema ? "Submit" : "Continue";
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      respondElicitation(item, "accept", values);
    });
    actions.append(decline, accept);
    form.append(actions);
    card.append(form);
    panel.append(card);
  }
}

async function respondElicitation(item, action, content = {}) {
  try {
    await rpc("elicitation.respond", { ...baseThreadParams(), elicitation_id: item.elicitation_id, action, content });
    notice(action === "accept" ? "Input sent to the Agent." : "Input request declined.");
    await refreshAuxiliaryState();
  } catch (error) { notice(error.message); }
}

function renderEditReview(review) {
  state.editReview = review;
  const control = $("edit-review");
  const panel = control.querySelector(".edit-review-menu");
  panel.replaceChildren();
  const visible = !!(review?.pending || review?.undo_token) && state.capabilities.includes("thread.edit_review.respond");
  control.classList.toggle("hidden", !visible);
  if (!visible) {
    control.open = false;
    return;
  }
  $("edit-review-count").textContent = review.pending ? String(review.changed_files) : "Undo";
  control.querySelector("summary").setAttribute("aria-label", `Review edits in ${review.changed_files} file${review.changed_files === 1 ? "" : "s"}`);
  const card = document.createElement("article");
  card.className = "approval-card";
  const summary = document.createElement("div");
  const title = document.createElement("strong"); title.textContent = "Review Agent edits";
  const detail = document.createElement("small");
  detail.textContent = `${review.changed_files} file${review.changed_files === 1 ? "" : "s"} · +${review.lines_added} −${review.lines_removed}`;
  summary.append(title, detail);
  const actions = document.createElement("div"); actions.className = "approval-actions";
  const choices = review.pending ? [["reject_all", "Reject all", "quiet"], ["keep_all", "Keep all", "primary"]] : [];
  if (review.undo_token) {
    choices.push(["undo_reject", "Undo rejection", "quiet"]);
    if (!review.pending) {
      title.textContent = "Rejected edits";
      detail.textContent = "Restore the last rejected edits in open buffers.";
      control.querySelector("summary").setAttribute("aria-label", "Undo rejected edits");
    }
  }
  const scope = searchIdentity();
  const params = {...baseThreadParams(), expected_last_sequence:state.sequence};
  for (const [action, label, className] of choices) {
    const button = document.createElement("button"); button.type = "button"; button.textContent = label; button.className = className;
    button.addEventListener("click", async () => {
      if (action === "reject_all" && !confirm("Reject every unreviewed Agent edit in this session?")) return;
      if (scope !== searchIdentity() || button.disabled) return;
      button.disabled = true;
      try {
        await rpc("thread.edit_review.respond", { ...params, action, ...(action === "undo_reject" ? {undo_token:review.undo_token} : {}) });
        if (scope === searchIdentity()) { control.open = false; await refreshAuxiliaryState(); }
      }
      catch (error) { notice(error.message); }
    });
    actions.append(button);
  }
  card.append(summary, actions); panel.append(card);
}

function renderQueue(queue) {
  state.queue = queue;
  const panel = $("queue-review");
  panel.replaceChildren();
  panel.classList.toggle("hidden", !queue?.count);
  if (!queue?.count) return;
  const card = document.createElement("article"); card.className = "approval-card";
  const body = document.createElement("div");
  const title = document.createElement("strong"); title.textContent = `${queue.count} queued message${queue.count === 1 ? "" : "s"}`;
  body.append(title);
  for (const entry of queue.entries || []) { const text = document.createElement("small"); text.textContent = entry.preview || "Attachment"; body.append(text); }
  const clear = document.createElement("button"); clear.type = "button"; clear.className = "quiet"; clear.textContent = "Clear queue";
  clear.disabled = !state.capabilities.includes("thread.queue.clear");
  clear.addEventListener("click", async () => { try { await rpc("thread.queue.clear", baseThreadParams()); await refreshAuxiliaryState(); } catch (error) { notice(error.message); } });
  card.append(body, clear); panel.append(card);
}

async function refreshAuxiliaryState() {
  if (!state.threadId) return;
  const scope = [targetScope(), state.instanceId, state.epoch, state.threadId].join("|");
  const params = baseThreadParams();
  const requests = [
    state.capabilities.includes("thread.elicitations") ? rpc("thread.elicitations", params) : Promise.resolve({ elicitations: [] }),
    state.capabilities.includes("thread.edit_review") ? rpc("thread.edit_review", params) : Promise.resolve(null),
    state.capabilities.includes("thread.queue") ? rpc("thread.queue", params) : Promise.resolve(null),
  ];
  const [elicitations, edits, queue] = await Promise.all(requests);
  if (scope !== [targetScope(), state.instanceId, state.epoch, state.threadId].join("|")) return;
  renderElicitations(elicitations?.elicitations);
  renderEditReview(edits);
  renderQueue(queue);
}

function validSubagents(value) {
  if (!Array.isArray(value)) return [];
  const unique = new Map();
  for (const agent of value.filter((agent) => agent && typeof agent.session_id === "string"
    && typeof agent.status === "string" && Array.isArray(agent.entries_markdown)
    && agent.entries_markdown.every((entry) => typeof entry === "string"))) unique.set(agent.session_id, agent);
  return [...unique.values()];
}

function subagentIsActive(agent) {
  return /Pending|Running|InProgress|In Progress|Waiting|Generating/i.test(agent.status)
    || Number.isInteger(agent.current_turn_id);
}

function renderSubagents(subagents) {
  const next = validSubagents(subagents);
  state.subagents = next;
  const panel = $("subagents");
  panel.classList.toggle("hidden", !next.some((agent) => subagentIsActive(agent) || agent.pending_approvals?.length) && !panel.querySelector(".subagent[open]"));
  if (!next.length) { panel.replaceChildren(); return; }
  let head = panel.querySelector(".subagents-head");
  if (!head) {
    head = document.createElement("div"); head.className = "subagents-head";
    const title = document.createElement("strong"); title.textContent = "Parallel agents";
    head.append(title, document.createElement("span")); panel.append(head);
    const grid = document.createElement("div"); grid.className = "subagent-grid"; panel.append(grid);
  }
  const activeCount = next.filter(subagentIsActive).length;
  head.lastChild.textContent = `${activeCount} active`;
  const grid = panel.querySelector(".subagent-grid");
  const existing = new Map([...grid.children].map((row) => [row.dataset.sessionId, row]));
  for (const agent of next) {
    let details = existing.get(agent.session_id);
    if (!details) {
      details = document.createElement("details"); details.dataset.sessionId = agent.session_id;
      const summary = document.createElement("summary");
      const indicator = document.createElement("span"); indicator.className = "subagent-indicator";
      const names = document.createElement("span"); names.className = "subagent-names";
      names.append(document.createElement("strong"), document.createElement("small"));
      const status = document.createElement("span"); status.className = "subagent-status";
      summary.append(indicator, names, status);
      const body = document.createElement("div"); body.className = "subagent-body";
      const controls = document.createElement("div"); controls.className = "subagent-controls";
      const close = document.createElement("button"); close.className = "quiet"; close.textContent = "Back to conversation";
      close.onclick = () => { details.open = false; summary.focus(); };
      const older = document.createElement("button"); older.className = "quiet subagent-history"; older.textContent = "Load earlier activity";
      older.onclick = () => loadSubagentHistory(agent.session_id, details);
      const followUp = document.createElement("button"); followUp.className = "quiet subagent-follow-up"; followUp.textContent = "Continue this agent";
      followUp.onclick = () => {
        details.open = false;
        $("prompt").value = `Use the native spawn_agent tool with session_id "${agent.session_id}" to continue this existing child agent. Return its result in this conversation:\n\nTask: `;
        $("prompt").dispatchEvent(new Event("input", { bubbles: true })); $("prompt").focus();
      };
      const stop = document.createElement("button"); stop.className = "quiet subagent-stop"; stop.textContent = "Stop agent";
      stop.onclick = () => { const current = state.subagents.find((item) => item.session_id === agent.session_id); if (current) cancelSubagent(current); };
      const approvals = document.createElement("button"); approvals.className = "quiet subagent-approvals"; approvals.textContent = "Review approval";
      approvals.onclick = () => { details.open = false; $("approvals").scrollIntoView({ block: "nearest" }); $("approvals").querySelector("button")?.focus(); };
      controls.append(close, older, approvals, followUp, stop); body.append(controls);
      const entries = document.createElement("div"); entries.className = "subagent-entries"; body.append(entries);
      const note = document.createElement("p"); note.className = "subagent-note"; body.append(note);
      const latest = document.createElement("button"); latest.className = "quiet subagent-latest"; latest.textContent = "Latest ↓";
      latest.onclick = () => { body.scrollTop = body.scrollHeight; latest.hidden = true; };
      body.addEventListener("scroll", () => { latest.hidden = body.scrollHeight - body.scrollTop - body.clientHeight < 80; });
      details.addEventListener("toggle", () => {
        panel.classList.toggle("hidden", !state.subagents.some((item) => subagentIsActive(item) || item.pending_approvals?.length) && !panel.querySelector(".subagent[open]"));
        if (details.open && !details.readerOpened) { details.readerOpened = true; body.scrollTop = body.scrollHeight; }
      });
      details.append(summary, body, latest); grid.append(details);
    }
    existing.delete(agent.session_id);
    details.className = `subagent ${subagentIsActive(agent) ? "active" : ""} ${!subagentIsActive(agent) && !agent.pending_approvals?.length ? "archived" : ""}`;
    details.querySelector(".subagent-names strong").textContent = agent.title || agent.label || "Zed subagent";
    const latest = agent.entries_markdown.at(-1) || "";
    details.querySelector(".subagent-names small").textContent = agent.pending_approvals?.length ? "Approval needed" : latest.replace(/[#*`<>]/g, "").replace(/\s+/g, " ").slice(0, 160) || "Waiting for activity…";
    details.querySelector(".subagent-status").textContent = `${agent.status} · ${agent.total_entries ?? agent.entries_markdown.length} entries`;
    details.querySelector(".subagent-approvals").hidden = !agent.pending_approvals?.length;
    const stop = details.querySelector(".subagent-stop");
    stop.hidden = !subagentIsActive(agent) || !Number.isInteger(agent.current_turn_id) || !state.capabilities.includes("subagent.cancel");
    stop.disabled = state.stoppingSubagent !== null;
    stop.textContent = state.stoppingSubagent === agent.session_id ? "Stopping…" : "Stop agent";
    updateSubagentEntries(agent, details);
  }
  for (const stale of existing.values()) stale.remove();
}

function updateSubagentEntries(agent, details) {
  const body = details.querySelector(".subagent-body");
  const entries = details.querySelector(".subagent-entries");
  const following = body.scrollHeight - body.scrollTop - body.clientHeight < 80;
  const start = agent.entry_start_index ?? 0;
  const loaded = details.loadedEntries || new Map();
  if (details.totalEntries > (agent.total_entries ?? Infinity)) loaded.clear();
  agent.entries_markdown.forEach((text, index) => loaded.set(start + index, text));
  details.loadedEntries = loaded; details.totalEntries = agent.total_entries;
  const nodes = new Map([...entries.children].map((node) => [Number(node.dataset.entryIndex), node]));
  for (const [index, markdown] of [...loaded].sort((a, b) => a[0] - b[0])) {
    let node = nodes.get(index);
    if (!node || node.entryMarkdown !== markdown) {
      const replacement = makeEntry(markdown, index); replacement.dataset.entryIndex = index; replacement.entryMarkdown = markdown;
      if (node) node.replaceWith(replacement); else entries.append(replacement);
    }
    nodes.delete(index);
  }
  for (const stale of nodes.values()) stale.remove();
  // Prepending history must preserve order without moving unchanged nodes on live updates.
  const ordered = [...entries.children].sort((a, b) => Number(a.dataset.entryIndex) - Number(b.dataset.entryIndex));
  ordered.forEach((node, index) => { if (entries.children[index] !== node) entries.insertBefore(node, entries.children[index] || null); });
  details.querySelector(".subagent-history").hidden = !state.capabilities.includes("thread.history") || !(Math.min(...loaded.keys()) > 0);
  details.querySelector(".subagent-note").textContent = agent.entries_truncated && agent.entry_start_index == null ? "Earlier activity requires an updated desktop bridge." : !loaded.size ? "Waiting for this agent’s first update…" : "";
  if (following && details.open) body.scrollTop = body.scrollHeight;
}

async function loadSubagentHistory(id, details) {
  const scope = [targetScope(), state.instanceId, state.epoch, state.threadId].join("|");
  const button = details.querySelector(".subagent-history"); if (button.disabled) return; button.disabled = true;
  const before = Math.min(...details.loadedEntries.keys());
  const body = details.querySelector(".subagent-body"); const height = body.scrollHeight; const top = body.scrollTop;
  try {
    const result = await rpc("thread.history", { ...baseThreadParams(), subagent_id: id, before_entry_index: before });
    if (scope !== [targetScope(), state.instanceId, state.epoch, state.threadId].join("|") || !details.isConnected) return;
    if (result.subagent_id !== id || result.thread_id !== state.threadId || !Array.isArray(result.entries_markdown) || !result.entries_markdown.every((entry) => typeof entry === "string") || !Number.isInteger(result.entry_start_index) || result.entry_start_index < 0 || result.entry_end_index !== before || result.entry_start_index + result.entries_markdown.length !== before) throw new Error("Child history belongs to another agent.");
    updateSubagentEntries(result, details); body.scrollTop = top + body.scrollHeight - height;
  } catch (error) { if (details.isConnected) notice(error.message); }
  finally { button.disabled = false; }
}

async function cancelSubagent(agent) {
  if (!Number.isInteger(agent.current_turn_id) || state.stoppingSubagent) return;
  state.stoppingSubagent = agent.session_id;
  renderSubagents(state.subagents);
  try {
    const result = await rpc("subagent.cancel", {
      ...baseThreadParams(), subagent_id: agent.session_id, turn_id: agent.current_turn_id,
    });
    if (result.outcome !== "requested" || result.subagent_id !== agent.session_id) {
      throw new Error("Zed did not confirm the child-agent stop request.");
    }
    notice(`Stop requested for ${agent.title || agent.label || "parallel agent"}.`);
  } catch (error) { notice(error.message); }
  finally {
    state.stoppingSubagent = null;
    await refreshSnapshot().catch((error) => notice(error.message));
  }
}

function controlElement(tag, className, text) {
  const element = document.createElement(tag);
  element.className = className;
  if (text != null) element.textContent = text;
  return element;
}

function sessionSelectors(settings) {
  if (!settings) return [];
  const rows = Array.isArray(settings.selectors) ? settings.selectors : [];
  const selectors = rows.filter(row => row && ["model", "thought_level"].includes(row.category)
    && typeof row.id === "string" && row.id && typeof row.name === "string"
    && rows.filter(item => item?.id === row.id).length === 1
    && Array.isArray(row.choices) && row.choices.every(choice => typeof choice?.id === "string" && choice.id && typeof choice.name === "string")
    && new Set(row.choices.map(choice => choice.id)).size === row.choices.length)
    .map(row => ({ id: row.id, category: row.category, name: row.name, current: row.current,
      choices: row.choices, revision: settings.selector_revision,
      editable: row.editable === true && !!settings.selector_revision && row.choices.length > 0 }));
  if (settings.configuration_owner === "zed" && settings.models?.length) {
    const key = model => JSON.stringify([model.provider_id, model.id]);
    selectors.unshift({ category: "model", name: "Model", native: true, editable: settings.editable === true,
      current: settings.model && key(settings.model),
      choices: settings.models.map(item => ({ id: key(item), group: item.provider_id, name: item.name || item.id,
        model_id: item.id, provider_id: item.provider_id })) });
  }
  return selectors;
}

function selectedValue(selector) {
  return selector?.choices.find(item => item.id === selector.current)?.name || (selector?.native ? state.threadSettings?.model?.name : selector?.current);
}

function settingsLocked() {
  return !state.live || !state.token || !state.threadId || state.threadStatus !== "Idle" || state.readOnly
    || state.gatewayReachable === false || navigator.onLine === false || !!state.settingsBusy
    || !state.capabilities.includes("thread.settings.update");
}

let settingsRequest = 0;
function clearThreadSettings() {
  settingsRequest++;
  state.settingsBusy = false;
  state.threadSettings = null;
  state.lastSettingsAt = 0;
  $("model-picker").close();
  $("tab-chat").disabled = !state.threadId;
}

// A thread ID can be reused across workspaces and editor lifetimes.
async function requestSettings(changes) {
  if (!state.threadId || !state.capabilities.includes("thread.settings")) {
    clearThreadSettings();
    renderThreadSettings();
    return;
  }
  if (state.settingsBusy === "saving" || (changes && settingsLocked())) return;
  const scope = searchIdentity();
  const request = ++settingsRequest;
  const current = () => request === settingsRequest && scope === searchIdentity();
  state.settingsBusy = changes ? "saving" : "loading";
  renderThreadSettings();
  updateComposerAction();
  try {
    const result = await rpc(changes ? "thread.settings.update" : "thread.settings", { ...baseThreadParams(), ...changes });
    if (!current()) return;
    if (result.thread_id !== state.threadId || !Array.isArray(result.profiles)) throw new Error("Zed returned invalid thread settings.");
    state.threadSettings = result;
    state.lastSettingsAt = Date.now();
    if (changes) {
      const message = "Session settings updated in Zed.";
      notice(message);
      setTimeout(() => { if (scope === searchIdentity() && $("notice").textContent === message) notice(""); }, 4000);
    }
  } catch (error) {
    if (!current()) return;
    if (!changes) throw error;
    notice(error.message);
    // Reconcile a failed or ambiguous write without ever replaying it.
    state.settingsBusy = false;
    state.threadSettings = null;
    await loadThreadSettings().catch(() => {
      if (scope === searchIdentity()) notice(error.message + " Refresh choices to check the current selection.");
    });
  } finally {
    if (current()) {
      state.settingsBusy = false;
      renderThreadSettings();
      updateComposerAction();
    }
  }
}
function loadThreadSettings() { return requestSettings(); }

function chooseSetting(selector, choice) {
  if (settingsLocked() || !selector.editable || choice.id === selector.current || !selector.choices.includes(choice)) return;
  if (selector.native) {
    return requestSettings({ provider_id: choice.provider_id, model_id: choice.model_id });
  }
  if (selector.revision !== state.threadSettings?.selector_revision) return;
  return requestSettings({ selector_id: selector.id, value_id: choice.id, selector_revision: selector.revision });
}

function choiceButton(selector, choice, select) {
  const button = controlElement("button", "setting-choice");
  button.type = "button";
  button.dataset.choice = choice.id;
  button.setAttribute("aria-pressed", String(selector.current === choice.id));
  button.disabled = !selector.editable || settingsLocked();
  const copy = controlElement("span", "choice-copy");
  copy.append(controlElement("strong", "", choice.name));
  if (choice.description) copy.append(controlElement("small", "", choice.description));
  button.append(copy);
  button.addEventListener("click", select);
  return button;
}

let modelMenu = null;
function showModelList(selector) {
  const dialog = $("model-picker");
  modelMenu = { selector, scope: searchIdentity() };
  $("model-context").textContent = [selectedAgent().name, selectedValue(selector)].filter(Boolean).join(" · ");
  $("model-query").value = "";
  renderModelList();
  dialog.showModal();
  $("model-query").focus();
}

function renderModelList() {
  if (!modelMenu) return;
  const {selector, scope} = modelMenu;
  const query = $("model-query").value.trim().toLocaleLowerCase();
  const groups = new Map();
  for (const choice of selector.choices) {
    if (![choice.name, choice.group, choice.description, choice.id].some(field => String(field || "").toLocaleLowerCase().includes(query))) continue;
    const group = choice.group || "";
    if (!groups.has(group)) groups.set(group, []);
    groups.get(group).push(choice);
  }
  const list = $("model-results");
  list.replaceChildren();
  for (const [group, items] of groups) {
    if (group) list.append(controlElement("h3", "", group));
    for (const choice of items) {
      list.append(choiceButton(selector, choice, () => {
        $("model-picker").close();
        if (scope === searchIdentity()) chooseSetting(selector, choice);
      }));
    }
  }
  if (!groups.size) list.append(controlElement("p", "muted", "No models match this search."));
}
$("model-query").addEventListener("input", renderModelList);
$("model-picker").addEventListener("close", () => { modelMenu = null; $("model-results").replaceChildren(); });
$("refresh-options").addEventListener("click", () => loadThreadSettings().catch(error => notice(error.message)));

function renderAgentOptions(selectors) {
  if ($("model-picker").open) {
    const active = selectors.find(item => item.category === "model" && item.id === modelMenu?.selector.id);
    if (!active || modelMenu.scope !== searchIdentity() || JSON.stringify(active) !== JSON.stringify(modelMenu.selector)) {
      $("model-picker").close();
      if (state.threadId) notice("The model list changed. Check the current choices.");
    } else {
      for (const button of $("model-results").querySelectorAll("button")) button.disabled = settingsLocked() || !active.editable;
    }
  }
  const options = $("agent-options");
  const signature = JSON.stringify([searchIdentity(), selectors]);
  if (signature !== options.dataset.signature) {
    const restore = options.contains(document.activeElement) ? document.activeElement : null;
    options.dataset.signature = signature;
    options.replaceChildren();
    for (const selector of selectors) {
      const section = controlElement("fieldset", "agent-option");
      section.append(controlElement("legend", "", selector.name));
      if (selector.category === "model" && selector.choices.length) {
        const button = controlElement("button", "browse-models", selectedValue(selector) || "Choose model");
        button.type = "button";
        button.setAttribute("aria-haspopup", "dialog");
        button.addEventListener("click", () => showModelList(selector));
        section.append(button);
      } else if (selector.choices.length) {
        const levels = controlElement("div", "effort-list");
        for (const choice of selector.choices) {
          levels.append(choiceButton(selector, choice, () => chooseSetting(selector, choice)));
        }
        section.append(levels);
      } else section.append(controlElement("span", "", selectedValue(selector) || "Managed in Zed"));
      if (!selector.editable) section.append(controlElement("small", "", state.threadSettings?.thinking_enabled === false && selector.category === "thought_level"
        ? "Enable thinking below to change the level." : "Read-only for this session"));
      options.append(section);
    }
    if (restore) {
      const replacement = [...options.querySelectorAll("button")].find(button => button.dataset.choice === restore.dataset.choice);
      (replacement || $("refresh-options")).focus({preventScroll:true});
    }
  }
  [...options.children].forEach((section, index) => {
    for (const button of section.querySelectorAll(".setting-choice")) button.disabled = settingsLocked() || !selectors[index].editable;
  });
}

function renderThreadSettings() {
  const settings = state.threadSettings;
  const selected = state.threads.find((thread) => thread.thread_id === state.threadId);
  const supported = state.capabilities.includes("thread.settings")
    && state.capabilities.includes("thread.settings.update");
  const busy = state.threadStatus !== "Idle";
  const agent = normalizeAgent(settings?.agent || selected?.agent);
  const external = agent.kind === "external_acp";
  renderSelectedAgent();
  $("zed-model-label").textContent = external ? "Agent configuration" : "Current model";
  $("zed-profile-field").classList.toggle("hidden", external);
  $("zed-thinking-row").classList.toggle("hidden", external);
  $("save-zed-settings").classList.toggle("hidden", external);
  renderHeaderModel();
  const stateLabel = $("zed-settings-state");
  $("zed-settings-thread").textContent = selected?.title || "Select an exposed session to manage its native Zed options.";
  const selectors = sessionSelectors(settings);
  const hasModelPicker = selectors.some(row => row.category === "model");
  $("native-settings-heading").textContent = state.threadId ? agent.name : "Session";
  $("refresh-options").disabled = !state.threadId || !state.live || !!state.settingsBusy || !state.capabilities.includes("thread.settings");
  renderAgentOptions(selectors);
  const features = [
    ["Image upload", "thread.attachments"], ["Image viewing", "thread.image"],
    ["Approvals", "approval.respond"], ["Input requests", "elicitation.respond"], ["Subagents", "thread.subagents"],
  ].map(([name, capability]) => [name, state.capabilities.includes(capability) ? "Available" : "Unavailable"]);
  if (settings?.supports_images === false) features[0][1] = "Unsupported by model";
  else if (state.capabilities.includes("thread.attachments") && settings?.supports_images == null) features[0][1] = "Model support unknown";
  features.push(["Commands", state.commands.map(command => "/" + command.name).join(", ") || "None reported"],
    ["Activity history", state.hasInbox ? "Available" : "Check gateway version"]);
  $("feature-list").replaceChildren(...features.map(([name, value]) => {
    const row = controlElement("div", "settings-row");
    row.append(controlElement("span", "", name), controlElement("strong", "", value));
    return row;
  }));
  const model = $("zed-model");
  model.closest(".setting-field").classList.toggle("hidden", hasModelPicker);
  $("zed-context-usage").closest(".settings-row").classList.toggle("hidden", external && !settings?.context_usage);
  model.replaceChildren();
  for (const item of hasModelPicker ? [] : settings?.models || []) {
    if (typeof item.id !== "string" || typeof item.provider_id !== "string") continue;
    const option = new Option(`${item.name || item.id} · ${item.provider_id}`, `${item.provider_id}\n${item.id}`);
    option.selected = item.id === settings?.model?.id && item.provider_id === settings?.model?.provider_id;
    model.add(option);
  }
  if (!model.options.length) model.add(new Option(external ? `Managed by ${agent.name}` : state.threadId ? "Model identity unavailable" : "No session selected", ""));
  const usage = settings?.context_usage;
  $("zed-context-usage").textContent = usage
    ? `${Number(usage.used_tokens).toLocaleString()} / ${Number(usage.max_tokens).toLocaleString()} tokens`
    : "Unavailable";
  renderContextBudget();
  const profile = $("zed-profile");
  const original = JSON.stringify([searchIdentity(), settings?.profile_id]);
  const draft = profile.dataset.source === original ? profile.value : null;
  profile.dataset.source = original;
  profile.replaceChildren();
  for (const item of settings?.profiles || []) {
    if (typeof item.id !== "string" || typeof item.name !== "string") continue;
    const option = document.createElement("option");
    option.value = item.id;
    option.textContent = item.name;
    option.selected = item.id === settings.profile_id;
    profile.append(option);
  }
  if (draft && [...profile.options].some(item => item.value === draft)) profile.value = draft;
  if (!profile.options.length) {
    const option = document.createElement("option");
    option.textContent = state.threadId ? "Unavailable" : "Select a session";
    profile.append(option);
  }
  const thinking = $("zed-thinking");
  const thinkingSource = JSON.stringify([searchIdentity(), settings?.model, settings?.thinking_enabled, settings?.thinking_can_disable]);
  if (thinking.dataset.source !== thinkingSource) thinking.checked = settings?.thinking_enabled === true;
  thinking.dataset.source = thinkingSource;
  const thinkingEditable = !!settings?.thinking_supported && !!settings?.thinking_can_disable;
  const editable = supported && !!settings && settings.editable !== false && !external && !settingsLocked();
  model.disabled = hasModelPicker || !editable || !settings?.models?.length;
  profile.disabled = !editable || !settings?.profiles?.length;
  thinking.disabled = !editable || !thinkingEditable;
  $("save-zed-settings").disabled = !editable || (profile.disabled && thinking.disabled && model.disabled);
  $("save-zed-settings").textContent = hasModelPicker ? "Apply profile and thinking" : "Apply to Zed";
  const writable = editable || (!settingsLocked() && selectors.some(row => row.editable));
  stateLabel.className = writable ? "ready" : "";
  stateLabel.textContent = !state.threadId ? "No session" : !state.live || navigator.onLine === false ? "Offline"
    : state.settingsBusy === "saving" ? "Updating…" : state.settingsBusy ? "Loading…" : state.readOnly ? "View only"
    : busy ? "Agent running" : writable ? "Ready" : "Read only";
  $("zed-settings-help").textContent = !state.threadId ? "Select a shared session to see its settings."
    : !state.live || navigator.onLine === false ? "Reconnect to change this session."
    : state.readOnly ? "This device has view-only access."
    : external && !selectors.length ? agent.name + " owns its model and configuration. Check the agent’s controls in desktop Zed."
    : !supported ? "Check the desktop version and enable zedlink.allow_agent_settings in Zed."
    : busy ? "Wait for this turn to finish before changing settings."
    : !settings ? "Refresh choices to check this session’s settings."
    : !writable && !state.settingsBusy ? "This session’s choices are managed in desktop Zed."
    : !selectors.length ? "Use Apply to Zed to update this conversation."
    : "Model and reasoning choices apply immediately to this conversation." +
      (external && !selectors.some(row => row.category === "thought_level") ? " This model offers no separate reasoning level." : "");
}

function renderContextBudget() {
  const usage = state.threadSettings?.context_usage;
  const used = Number(usage?.used_tokens);
  const max = Number(usage?.max_tokens);
  const valid = Number.isFinite(used) && Number.isFinite(max) && max > 0 && used >= 0;
  const percent = valid ? Math.min(100, Math.round(100 * used / max)) : 0;
  $("context-budget").textContent = valid ? `Context ${percent}%` : "Context unknown";
  $("context-budget").title = valid ? `${used.toLocaleString()} of ${max.toLocaleString()} input tokens reported by Zed` : "Context usage unavailable from this Agent";
  $("context-budget").classList.toggle("budget-warning", valid && percent >= 80);
  $("context-budget-panel").classList.toggle("budget-warning", valid && percent >= 80);
  $("context-budget-detail").textContent = valid
    ? `${used.toLocaleString()} / ${max.toLocaleString()} input tokens · ${percent}%`
    : "Context usage unavailable";
  $("context-budget-fill").style.width = `${percent}%`;
  $("compact-native").disabled = !state.threadId || !!state.pending || state.threadStatus !== "Idle"
    || !state.live || !state.commands.some((command) => command.name === "compact");
}

function saveThreadSettings(event) {
  event.preventDefault();
  if (settingsLocked() || !state.threadSettings?.editable || selectedAgent().kind === "external_acp") return;
  const params = {};
  const profileId = $("zed-profile").value;
  if (!$("zed-profile").disabled && profileId && profileId !== state.threadSettings.profile_id) params.profile_id = profileId;
  const thinking = $("zed-thinking");
  if (!thinking.disabled && thinking.checked !== state.threadSettings.thinking_enabled) params.thinking_enabled = thinking.checked;
  const model = $("zed-model");
  if (!model.disabled) {
    const [provider, id] = model.value.split("\n", 2);
    if (provider && id) Object.assign(params, { provider_id: provider, model_id: id });
  }
  if (Object.keys(params).length) return requestSettings(params);
}

function resolveSlashCommand(commands, text) {
  const input = text.trimStart().slice(1);
  const matches = (name) => typeof name === "string" && input.startsWith(name) &&
    (input.length === name.length || /\s/.test(input[name.length]));
  return commands.filter((command) => matches(command.name)).sort((left, right) => right.name.length - left.name.length)[0]
    || commands.find((command) => matches(command.bare_name));
}

function renderCommands() {
  renderComposerActions();
  const menu = $("command-menu");
  const query = $("prompt").value.trimStart();
  const searching = query.startsWith("/") && !query.slice(1).includes(" ") && !query.includes("\n");
  const visible = state.commands.filter((command) =>
    !searching || command.name.toLocaleLowerCase().includes(query.slice(1).toLocaleLowerCase()));
  menu.replaceChildren();
  for (const command of visible) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "command-option";
    button.setAttribute("role", "option");
    const name = document.createElement("strong");
    name.textContent = `/${command.name}`;
    const description = document.createElement("span");
    description.textContent = [command.description, command.input_hint, command.warning].filter(Boolean).join(" · ");
    const category = document.createElement("small");
    category.textContent = ({ native: "Zed", mcp: "MCP", skill: "Skill", local: "Action" })[command.category] || "Agent";
    button.append(name, description, category);
    button.addEventListener("click", () => stageAgentCommand(command));
    menu.append(button);
  }
  if (searching && !visible.length) {
    const empty = document.createElement("p");
    empty.textContent = state.commands.length ? "No matching command in this thread." : "This Zed build has not provided a command list.";
    menu.append(empty);
  } else if (searching && query === "/") {
    const hint = document.createElement("p");
    hint.className = "command-hint";
    hint.textContent = "Shows commands available in this Agent thread. Desktop controls stay in Zed.";
    menu.append(hint);
  }
  menu.classList.toggle("hidden", !searching || (!state.threadId && !visible.length));
}

function entryPresentation(markdown, index) {
  const agentName = selectedAgent().name;
  const headings = [
    [/^## User(?: \(checkpoint\))?\n\n/, "user", "You"],
    [/^## Assistant\n\n/, "assistant", agentName],
    [/^## Input Requested\n\n/, "tool", "Input requested in Zed"],
    [/^## Plan\n\n/, "tool", "Plan"],
    [/^## Context Compaction[^\n]*\n\n/, "tool", "Context summary"],
  ];
  for (const [pattern, kind, label] of headings) {
    const match = markdown.match(pattern);
    if (match) return { kind, label, body: markdown.slice(match[0].length) };
  }
  const tool = markdown.match(/^\*\*Tool Call: ([^\n]*?)\*\*\nStatus: ([^\n]*)\n\n/);
  if (tool) return { kind: "tool", label: tool[1], status: tool[2], body: markdown.slice(tool[0].length) };
  return { kind: "native", label: `Native entry ${index + 1}`, body: markdown };
}

function appendInline(target, value) {
  const pattern = /((?<![\w./@:-])(?:https?:\/\/)?(?:localhost|127\.0\.0\.1|\[::1\]):\d{1,5}(?![\w:-])(?:[/?#][^\s)<>\x60]*)?|!?\[[^\]\n]+\]\([^\s)]+\)|`[^`\n]+`|\*\*[^*\n]+\*\*|~~[^~\n]+~~)/g;
  let cursor = 0;
  for (const match of value.matchAll(pattern)) {
    if (match.index > cursor) target.append(document.createTextNode(value.slice(cursor, match.index)));
    if (match[0].startsWith("`")) {
      const code = document.createElement("code");
      code.textContent = match[0].slice(1, -1);
      target.append(code);
    } else if (match[0].startsWith("**") || match[0].startsWith("~~")) {
      const formatted = document.createElement(match[0].startsWith("**") ? "strong" : "del");
      formatted.textContent = match[0].slice(2, -2);
      target.append(formatted);
    } else {
      const parsed = match[0].match(/^(!?)\[([^\]]+)\]\(([^)]+)\)$/);
      const raw = parsed?.[3] || match[0].replace(/[.,;!]+$/, "");
      const url = /^(?:localhost|127\.0\.0\.1|\[::1\]):\d/.test(raw) ? "http://" + raw : raw;
      let safe = null;
      try {
        const candidate = new URL(url, location.href);
        if (["https:", "http:"].includes(candidate.protocol)) safe = candidate.href;
      } catch { /* Render invalid or local links as plain text. */ }
      if (safe && /^(?:localhost|127\.0\.0\.1|\[::1\])$/.test(new URL(safe).hostname) && new URL(safe).port) {
        const preview = document.createElement("button");
        preview.type = "button";
        preview.className = "desktop-link";
        preview.textContent = (parsed?.[2] || url) + " · Preview";
        preview.onclick = () => openDesktopPage(safe);
        target.append(preview);
      } else if (safe && parsed) {
        const link = document.createElement("a");
        link.href = safe;
        link.target = "_blank";
        link.rel = "noopener noreferrer";
        link.textContent = parsed[1] ? `Image: ${parsed[2]}` : parsed[2];
        target.append(link);
      } else {
        target.append(document.createTextNode(parsed ? parsed[2] : match[0]));
      }
    }
    cursor = match.index + match[0].length;
  }
  if (cursor < value.length) target.append(document.createTextNode(value.slice(cursor)));
}

function appendCodeBlock(target, value, language = "") {
  const lines = value.split("\n");
  const folded = lines.length > 40;
  const shown = folded ? lines.slice(0, 24) : lines;
  const name = language.toLowerCase();
  const syntax = Object.hasOwn(LANGUAGE_KEYWORDS, name) || name === "diff" ? name : languageFromPath("." + name);
  const wrapper = document.createElement("section");
  wrapper.className = "code-block";
  const heading = document.createElement("div");
  heading.className = "code-block-head";
  const label = document.createElement("span");
  label.className = "code-language";
  label.textContent = language || "Code";
  const copy = document.createElement("button");
  copy.type = "button";
  copy.className = "message-copy";
  copy.textContent = "Copy code";
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(value);
      copy.textContent = "Copied";
      clearTimeout(copy.feedbackTimer);
      copy.feedbackTimer = setTimeout(() => { copy.textContent = "Copy code"; }, 1800);
    } catch { notice("Clipboard access is unavailable in this browser."); }
  });
  const review = document.createElement("button");
  review.type = "button";
  review.className = folded ? "read-full-code" : "message-copy";
  review.textContent = folded ? `Read all ${lines.length} lines` : "Expand";
  review.setAttribute("aria-label", `Read ${language || "code"} snippet, ${lines.length} lines`);
  review.addEventListener("click", () => openCodeReview(language ? `${language} snippet` : "Code snippet", value, syntax));
  heading.append(label);
  if (!folded) heading.append(review);
  heading.append(copy);
  const pre = document.createElement("pre");
  const code = document.createElement("code");
  if (language) code.className = `language-${language.replace(/[^a-z0-9_-]/gi, "")}`;
  for (const [index, line] of shown.entries()) {
    if (index) code.append("\n");
    // Keep unusually long generated lines cheap during streaming updates.
    if (line.length > 2000 || syntax === "text" || syntax === "diff") code.append(line);
    else {
      const span = document.createElement("span");
      appendSyntaxLine(span, line, syntax);
      code.append(span);
    }
  }
  pre.append(code);
  wrapper.append(heading, pre);
  if (folded) wrapper.append(review);
  target.append(wrapper);
}

function tableCells(line) {
  return line.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((cell) => cell.trim());
}

function renderBody(target, source, thinkingRanges) {
  const lines = source.trim().split(/\r?\n/);
  for (let i = 0; i < lines.length;) {
    const line = lines[i];
    if (!line.trim()) { i += 1; continue; }
    if (line.startsWith("```")) {
      const language = line.slice(3).trim().split(/\s+/, 1)[0];
      const block = [];
      i += 1;
      while (i < lines.length && !lines[i].startsWith("```")) block.push(lines[i++]);
      if (i < lines.length) i += 1;
      appendCodeBlock(target, block.join("\n"), language);
      continue;
    }
    if (line === "<thinking>") {
      const start = i;
      const block = [];
      i += 1;
      while (i < lines.length && lines[i] !== "</thinking>") block.push(lines[i++]);
      if (i < lines.length) i += 1;
      thinkingRanges?.push([start, i]);
      const details = document.createElement("details");
      details.className = "thinking-block";
      const summary = document.createElement("summary");
      summary.textContent = "Thinking";
      summary.addEventListener("click", () => { details.dataset.userToggled = "true"; });
      const content = document.createElement("div");
      renderBody(content, block.join("\n"));
      details.append(summary, content);
      target.append(details);
      continue;
    }
    if (line.includes("|") && i + 1 < lines.length
        && /^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
      const headers = tableCells(line);
      i += 2;
      const wrapper = document.createElement("div");
      wrapper.className = "table-scroll";
      const table = document.createElement("table");
      const thead = document.createElement("thead");
      const headerRow = document.createElement("tr");
      for (const value of headers) {
        const cell = document.createElement("th");
        appendInline(cell, value);
        headerRow.append(cell);
      }
      thead.append(headerRow);
      const tbody = document.createElement("tbody");
      while (i < lines.length && lines[i].includes("|") && lines[i].trim()) {
        const row = document.createElement("tr");
        for (const value of tableCells(lines[i])) {
          const cell = document.createElement("td");
          appendInline(cell, value);
          row.append(cell);
        }
        tbody.append(row);
        i += 1;
      }
      table.append(thead, tbody);
      wrapper.append(table);
      target.append(wrapper);
      continue;
    }
    const heading = line.match(/^(#{1,6}) (.+)$/);
    if (heading) {
      const element = document.createElement(`h${Math.min(6, heading[1].length + 2)}`);
      appendInline(element, heading[2]);
      target.append(element);
      i += 1;
      continue;
    }
    const bullet = line.match(/^([-*] |\d+\. )/);
    if (bullet) {
      const ordered = /^\d/.test(bullet[0]);
      const list = document.createElement(ordered ? "ol" : "ul");
      while (i < lines.length && (ordered ? /^\d+\. / : /^[-*] /).test(lines[i])) {
        const item = document.createElement("li");
        const text = lines[i].replace(ordered ? /^\d+\. / : /^[-*] /, "");
        const task = text.match(/^\[([ xX])\] (.*)$/);
        if (task) {
          item.className = "markdown-task";
          const check = document.createElement("input");
          check.type = "checkbox";
          check.checked = task[1] !== " ";
          check.disabled = true;
          check.setAttribute("aria-label", task[2]);
          item.append(check);
        }
        appendInline(item, task ? task[2] : text);
        list.append(item);
        i += 1;
      }
      target.append(list);
      continue;
    }
    if (line.startsWith("> ")) {
      const quote = document.createElement("blockquote");
      while (i < lines.length && lines[i].startsWith("> ")) {
        if (quote.childNodes.length) quote.append(document.createElement("br"));
        appendInline(quote, lines[i].slice(2));
        i += 1;
      }
      target.append(quote);
      continue;
    }
    const paragraph = document.createElement("p");
    while (i < lines.length && lines[i].trim() && !/^(?:```|#{1,6} |[-*] |\d+\. |> |<thinking>)/.test(lines[i])) {
      if (paragraph.childNodes.length) paragraph.append(document.createElement("br"));
      appendInline(paragraph, lines[i]);
      i += 1;
    }
    if (paragraph.childNodes.length) target.append(paragraph);
    else i += 1;
  }
}

function renderToolBody(target, body) {
  const pattern = /^(Terminal:|Diff: ([^\n]+))\r?\n```([^\n]*)\r?\n([\s\S]*?)\r?\n```(?=\r?\n|$)/gm;
  let cursor = 0;
  let matched = false;
  for (const match of body.matchAll(pattern)) {
    matched = true;
    if (match.index > cursor) {
      const before = document.createElement("div");
      before.className = "message-body";
      renderBody(before, body.slice(cursor, match.index));
      target.append(before);
    }
    const section = document.createElement("section");
    section.className = "tool-output";
    const heading = document.createElement("div");
    heading.className = "tool-output-heading";
    const label = document.createElement("strong");
    label.textContent = match[1] === "Terminal:" ? "Terminal output" : `File content · ${match[2]}`;
    const copy = document.createElement("button");
    copy.type = "button";
    copy.className = "message-copy";
    copy.textContent = "Copy output";
    copy.setAttribute("aria-label", `Copy ${match[1] === "Terminal:" ? "terminal output" : "file content"}`);
    copy.addEventListener("click", async () => {
      try { await navigator.clipboard.writeText(match[4]); copy.textContent = "Copied"; }
      catch { notice("Clipboard access is unavailable in this browser."); }
    });
    heading.append(label, copy);
    const pre = document.createElement("pre");
    const code = document.createElement("code");
    code.textContent = match[4];
    pre.append(code);
    section.append(heading, pre);
    target.append(section);
    cursor = match.index + match[0].length;
  }
  if (!matched || cursor < body.length) {
    const remaining = document.createElement("div");
    remaining.className = "message-body";
    renderBody(remaining, body.slice(cursor));
    target.append(remaining);
  }
}

function makeEntry(markdown, index) {
  const presentation = entryPresentation(markdown, index);
  let copyText = presentation.body;
  const article = document.createElement("article");
  article.className = `message ${presentation.kind}`;
  article.dataset.entryIndex = String(index);
  const heading = document.createElement("div");
  heading.className = "message-heading";
  const label = document.createElement("div");
  label.className = "message-label";
  label.textContent = presentation.kind === "tool" ? "Zed tool" : presentation.label;
  if (presentation.kind === "assistant") {
    const name = document.createElement("span");
    name.className = "message-agent-name";
    name.textContent = presentation.label;
    label.replaceChildren(agentImageElement(selectedAgent()), name);
  }
  const copy = document.createElement("button");
  copy.type = "button";
  copy.className = "message-copy";
  copy.textContent = "Copy";
  copy.setAttribute("aria-label", `Copy ${presentation.label} content`);
  copy.addEventListener("click", async () => {
    const previous = copy.dataset.label || copy.textContent;
    copy.dataset.label = previous;
    try {
      await navigator.clipboard.writeText(copyText);
      copy.textContent = "Copied";
      clearTimeout(copy.feedbackTimer);
      copy.feedbackTimer = setTimeout(() => { copy.textContent = previous; }, 1800);
    }
    catch { notice("Clipboard access is unavailable in this browser."); }
  });
  if (presentation.kind === "user") {
    article.setAttribute("aria-label", "Your message");
    copy.classList.add("prompt-copy");
    copy.setAttribute("aria-label", "Copy your message");
  } else if (presentation.kind === "assistant") heading.append(label);
  else if (presentation.kind !== "tool") heading.append(label, copy);
  if (presentation.kind === "tool") {
    const title = document.createElement("span");
    title.className = "tool-title";
    title.textContent = presentation.label;
    const status = document.createElement("span");
    status.className = `tool-state ${/Failed|Rejected|Canceled/i.test(presentation.status) ? "failed" : /Pending|InProgress|Waiting/i.test(presentation.status) ? "working" : ""}`;
    status.textContent = presentation.status;
    const details = document.createElement("details");
    details.className = "tool-details";
    const active = /Pending|InProgress|In Progress|Waiting/i.test(presentation.status);
    details.open = active;
    details.dataset.autoOpen = String(active);
    details.dataset.userToggled = "false";
    const summary = document.createElement("summary");
    summary.append(title);
    if (presentation.status) summary.append(status);
    summary.addEventListener("click", () => { details.dataset.userToggled = "true"; });
    const content = document.createElement("div");
    content.className = "tool-content";
    content.append(copy);
    renderToolBody(content, presentation.body);
    details.append(summary, content);
    article.append(details);
  } else {
    const content = document.createElement("div");
    content.className = "message-body";
    const thinkingRanges = [];
    renderBody(content, presentation.body, thinkingRanges);
    if (presentation.kind === "user") article.append(content, copy);
    else article.append(heading, content);
    if (presentation.kind === "assistant") {
      if (thinkingRanges.length) {
        const lines = presentation.body.trim().split(/\r?\n/);
        for (const [start, end] of thinkingRanges) lines.fill(null, start, end);
        copyText = lines.filter((line) => line !== null).join("\n").trim();
      }
      if (copyText.trim()) {
        copy.textContent = "Copy reply";
        copy.setAttribute("aria-label", "Copy reply");
        copy.classList.add("reply-copy");
        article.append(copy);
      }
    }
  }
  return article;
}

function renderActivity(entries, status, activityTruncated = false) {
  const panel = $("activity");
  const busy = status !== "Idle";
  if (busy !== state.activityBusy) {
    state.activityCollapsed = !busy;
    state.activityBusy = busy;
  }
  panel.classList.toggle("busy", busy);
  $("activity-state").textContent = busy ? "Live" : "Complete";
  const lastUser = entries.findLastIndex((entry) => /^## User(?: \(checkpoint\))?\n\n/.test(entry));
  const recent = entries.slice(Math.max(0, lastUser + 1));
  const updates = [];
  for (const markdown of recent) {
    if (markdown.startsWith("## Assistant\n\n")) {
      for (const match of markdown.matchAll(/<thinking>\n([\s\S]*?)(?:\n<\/thinking>|$)/g)) {
        const value = match[1].trim();
        if (value) updates.push({ kind: "reasoning", label: "Thinking", body: value });
      }
    } else {
      const tool = markdown.match(/^\*\*Tool Call: ([^\n]*?)\*\*\nStatus: ([^\n]*)\n\n/);
      if (tool) updates.push({ kind: "tool", label: tool[1], status: tool[2], body: markdown.slice(tool[0].length) });
      else if (markdown.startsWith("## Plan\n\n")) updates.push({ kind: "plan", label: "Plan", body: markdown.slice(9).trim() });
      else if (markdown.startsWith("## Context Compaction")) updates.push({ kind: "context", label: "Context compaction", body: markdown.replace(/^## Context Compaction[^\n]*\n\n/, "").trim() });
      else if (markdown.startsWith("## Input Requested")) updates.push({ kind: "approval", label: "Approval", body: "Input requested in desktop Zed" });
    }
  }
  $("activity-title").textContent = busy ? `${selectedAgent().name} is working` : `Turn activity${updates.length ? ` · ${updates.length}` : ""}`;
  panel.classList.toggle("hidden", !busy && !updates.length);
  panel.classList.toggle("collapsed", state.activityCollapsed);
  $("activity-toggle").textContent = state.activityCollapsed ? "View" : "Close";
  $("activity-toggle").setAttribute("aria-expanded", String(!state.activityCollapsed));
  const content = $("activity-content");
  const signature = JSON.stringify([status, updates, activityTruncated]);
  if (state.activitySignature === signature) return;
  state.activitySignature = signature;
  content.replaceChildren();
  if (!updates.length) {
    const empty = document.createElement("div");
    empty.className = "activity-item";
    empty.textContent = `Waiting for reasoning or tool activity shared by ${selectedAgent().name} through Zed…`;
    content.append(empty);
  }
  for (const update of updates) {
    const item = document.createElement("section");
    item.className = "activity-item";
    const heading = document.createElement("strong");
    heading.textContent = update.kind === "tool" ? `Tool · ${update.label}` : update.label;
    item.append(heading);
    if (update.kind === "tool") {
      const status = document.createElement("span");
      status.className = `tool-state ${/Failed|Rejected|Canceled/i.test(update.status) ? "failed" : /Pending|InProgress|In Progress|Waiting/i.test(update.status) ? "working" : ""}`;
      status.textContent = update.status;
      const output = document.createElement("div");
      output.className = "tool-content";
      renderToolBody(output, update.body);
      item.append(status, output);
    } else {
      const body = document.createElement("div");
      body.className = "message-body";
      renderBody(body, update.body);
      item.append(body);
    }
    content.append(item);
  }
  if (activityTruncated) {
    const note = document.createElement("p");
    note.className = "activity-note";
    note.textContent = "Earlier activity is omitted from this live window.";
    content.prepend(note);
  }
}

async function refreshSnapshot() {
  state.snapshotQueued = true;
  if (!state.snapshotPromise) {
    state.snapshotPromise = (async () => {
      while (state.snapshotQueued && state.threadId) {
        state.snapshotQueued = false;
        await snapshot();
      }
    })();
    try { await state.snapshotPromise; }
    finally { state.snapshotPromise = null; }
  } else {
    await state.snapshotPromise;
  }
}

const failedTools = new Set();
let lastIssue;
function updateErrorShortcut() {
  const count = failedTools.size + Number(!$("agent-health").classList.contains("hidden"));
  $("jump-error").classList.toggle("hidden", !state.threadId || count === 0);
  $("jump-error").textContent = count > 1 ? "Errors " + count : "Error";
}
const outputEntries = new Map();
const imageEntries = new Map();
const visibleThumbnails = new Set();
let thumbnailWorkers = 0;
let activeImage = null;

function mergeImages(page, start, prepend = false) {
  if (!prepend) {
    for (const index of outputEntries.keys()) {
      if (index >= start || index < state.renderedEntryStart) outputEntries.delete(index);
    }
    for (const index of imageEntries.keys()) {
      if (index >= start || index < state.renderedEntryStart) imageEntries.delete(index);
    }
  }
  if (!prepend) {
    for (const index of failedTools) {
      if (index >= start || index < state.renderedEntryStart) failedTools.delete(index);
    }
  }
  if (Array.isArray(page.entries_meta) && page.entries_meta.length === page.entries_markdown.length) {
    page.entries_meta.forEach((meta, offset) => {
      if (meta?.output_available && meta.call_id && state.capabilities.includes("thread.tool_output")) {
        outputEntries.set(start + offset, meta.call_id);
      }
      if (meta?.kind === "tool" && meta.status === "failed") failedTools.add(start + offset);
      if (!state.capabilities.includes("thread.image") || !Array.isArray(meta?.image_ids)) return;
      const ids = [...new Set(meta.image_ids.filter(id => typeof id === "string" && /^\d{1,20}$/.test(id)))];
      if (ids.length) imageEntries.set(start + offset, ids);
    });
  }
  updateErrorShortcut();
  if (activeImage?.image_id && !imageEntries.get(activeImage.entry_index)?.includes(activeImage.image_id)) {
    $("image-viewer").close();
  }
  if ($("image-gallery").open) renderImageGallery();
}

async function fetchRemoteImage(source, thumbnail) {
  const {scope, ...params} = source;
  if (scope !== searchIdentity()) throw new Error();
  const result = await rpc(params.path ? "project.image" : "thread.image", {...baseThreadParams(), ...params, thumbnail});
  if (scope !== searchIdentity() || !["image/png", "image/jpeg", "image/webp"].includes(result.mime_type)
      || typeof result.data !== "string" || result.data.length > 2796204) throw new Error();
  const bytes = Uint8Array.from(atob(result.data), ch => ch.charCodeAt(0));
  if (!bytes.length || bytes.length > 2097152) throw new Error();
  return new Blob([bytes], {type: result.mime_type});
}

function releaseThumbnail(button) {
  visibleThumbnails.delete(button);
  if (button.previewURL) {
    URL.revokeObjectURL(button.previewURL);
    button.previewURL = null;
    button.textContent = "Loading image…";
  }
}

async function loadThumbnail(button) {
  button.loadingPreview = true;
  thumbnailWorkers++;
  try {
    const blob = await fetchRemoteImage(button.source, true);
    if (!button.isConnected || !visibleThumbnails.has(button)) return;
    const image = document.createElement("img");
    image.alt = button.getAttribute("aria-label");
    image.src = button.previewURL = URL.createObjectURL(blob);
    button.replaceChildren(image);
  } catch {
    visibleThumbnails.delete(button);
    button.textContent = "Preview unavailable · Open image";
  } finally {
    button.loadingPreview = false;
    thumbnailWorkers--;
    pumpThumbnails();
  }
}

function pumpThumbnails() {
  for (const button of visibleThumbnails) {
    if (thumbnailWorkers >= 2) return;
    if (!button.loadingPreview && !button.previewURL && button.isConnected) void loadThumbnail(button);
  }
}

const imageObserver = new IntersectionObserver(entries => {
  for (const {target, isIntersecting} of entries) {
    if (isIntersecting && target.isConnected) visibleThumbnails.add(target);
    else releaseThumbnail(target);
  }
  pumpThumbnails();
}, {rootMargin: "160px"});

function imageTile(entry_index, image_id) {
  const button = controlElement("button", "image-tile", "Loading image…");
  button.type = "button";
  button.source = {entry_index, image_id, scope: searchIdentity()};
  button.setAttribute("aria-label", "Open image from message " + (entry_index + 1));
  button.addEventListener("click", () => openImage(button.source));
  imageObserver.observe(button);
  return button;
}

function discardTiles(root) {
  root.querySelectorAll(".image-tile").forEach(button => {
    imageObserver.unobserve(button);
    releaseThumbnail(button);
  });
}

function resetImages() {
  if ($("desktop-page").open) $("desktop-page").close();
  lastIssue = null;
  failedTools.clear();
  updateErrorShortcut();
  outputEntries.clear();
  imageEntries.clear();
  delete $("gallery-grid").dataset.key;
  clearViewer();
  discardTiles($("transcript-entries"));
  $("image-viewer").close();
  $("image-gallery").close();
  discardTiles($("gallery-grid"));
}

function renderImageGallery() {
  const grid = $("gallery-grid");
  const key = JSON.stringify([...imageEntries]);
  if (grid.dataset.key !== key) {
    discardTiles(grid);
    grid.dataset.key = key;
    const tiles = [...imageEntries].sort(([a], [b]) => b - a)
      .flatMap(([index, ids]) => ids.map(id => imageTile(index, id)));
    grid.replaceChildren(...tiles);
    $("gallery-summary").textContent = tiles.length ? tiles.length + " in loaded messages" : "No images in loaded messages";
  }
  $("gallery-earlier").hidden = !state.renderedEntryStart;
  $("gallery-earlier").disabled = state.historyLoading;
}

$("action-images").addEventListener("click", () => {
  closeComposerTools();
  $("show-actions").focus();
  $("image-gallery").showModal();
  renderImageGallery();
});
$("image-gallery").addEventListener("close", () => {
  if ($("image-gallery").open) return;
  const grid = $("gallery-grid");
  discardTiles(grid);
  grid.replaceChildren();
  delete grid.dataset.key;
});
$("gallery-earlier").addEventListener("click", async () => {
  $("gallery-earlier").disabled = true;
  await loadEarlierConversation();
  if ($("image-gallery").open) renderImageGallery();
});

function clearViewer() {
  activeImage = null;
  const image = $("viewer-photo");
  if (image.src) URL.revokeObjectURL(image.src);
  image.removeAttribute("src");
  image.hidden = true;
  $("viewer-save").removeAttribute("href");
  $("viewer-share").onclick = null;
  $("viewer-share").hidden = true;
  $("viewer-actions").hidden = true;
  imagePointers.clear();
}

async function openImage(source) {
  if (source.scope !== searchIdentity()) return;
  clearViewer();
  activeImage = source;
  const dialog = $("image-viewer");
  const status = $("viewer-status");
  $("viewer-title").textContent = source.path?.split("/").pop() || "Message " + (source.entry_index + 1);
  status.textContent = "Loading image…";
  dialog.showModal();
  try {
    const blob = await fetchRemoteImage(source, false);
    if (activeImage !== source || !dialog.open) return;
    const image = $("viewer-photo");
    image.src = URL.createObjectURL(blob);
    await image.decode();
    if (activeImage !== source || !dialog.open) return;
    image.hidden = false;
    status.textContent = image.naturalWidth + " × " + image.naturalHeight;
    const name = "zedlink-image." + blob.type.split("/")[1];
    $("viewer-save").href = image.src;
    $("viewer-save").download = name;
    $("viewer-actions").hidden = false;
    setImageZoom(1);
    const files = [new File([blob], name, {type: blob.type})];
    if (navigator.canShare?.({files})) {
      $("viewer-share").hidden = false;
      $("viewer-share").onclick = () => navigator.share({files}).catch(error => {
        if (error.name !== "AbortError") status.textContent = "Sharing unavailable. Use Save.";
      });
    }
  } catch {
    if (activeImage !== source) return;
    clearViewer();
    status.textContent = "Image unavailable. Check the connection and exposure. Supported formats are PNG, JPEG and WebP up to 2 MiB and 16 megapixels.";
  }
}

$("image-viewer").addEventListener("close", () => {
  if (!$("image-viewer").open) clearViewer();
});
const imageStage = $("viewer-stage");
let imageZoom = 1;
function setImageZoom(value, x = imageStage.clientWidth / 2, y = imageStage.clientHeight / 2) {
  const before = imageZoom;
  imageZoom = Math.max(1, Math.min(8, value));
  const left = (imageStage.scrollLeft + x) * imageZoom / before - x;
  const top = (imageStage.scrollTop + y) * imageZoom / before - y;
  $("viewer-photo").style.width = $("viewer-photo").style.height = (100 * imageZoom) + "%";
  imageStage.scrollTo(left, top);
  $("viewer-fit").textContent = Math.round(imageZoom * 100) + "%";
}
$("viewer-in").onclick = () => setImageZoom(imageZoom * 2);
$("viewer-out").onclick = () => setImageZoom(imageZoom / 2);
$("viewer-fit").onclick = () => setImageZoom(1);
imageStage.ondblclick = () => setImageZoom(imageZoom === 1 ? 2 : 1);
const imagePointers = new Map();
function pinchDistance() {
  const [a, b] = [...imagePointers.values()];
  return Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY);
}
imageStage.onpointerdown = event => {
  imageStage.setPointerCapture(event.pointerId);
  imagePointers.set(event.pointerId, event);
};
imageStage.onlostpointercapture = event => imagePointers.delete(event.pointerId);
imageStage.onpointermove = event => {
  const previous = imagePointers.get(event.pointerId);
  if (!previous) return;
  const distance = imagePointers.size === 2 && pinchDistance();
  imagePointers.set(event.pointerId, event);
  if (distance) {
    const rect = imageStage.getBoundingClientRect();
    setImageZoom(imageZoom * pinchDistance() / distance, event.clientX - rect.left, event.clientY - rect.top);
  } else imageStage.scrollBy(previous.clientX - event.clientX, previous.clientY - event.clientY);
};

const TRANSCRIPT_WINDOW_SIZE = 192;
const TRANSCRIPT_WINDOW_STEP = 96;
function renderTranscript() {
  const container = $("transcript-entries");
  const loadedStart = state.renderedEntryStart;
  const loadedEnd = loadedStart + state.renderedEntries.length;
  const latestStart = Math.max(loadedStart, loadedEnd - TRANSCRIPT_WINDOW_SIZE);
  if (state.followTranscript || state.transcriptWindowStart === null) state.transcriptWindowStart = latestStart;
  state.transcriptWindowStart = Math.max(loadedStart, Math.min(state.transcriptWindowStart, latestStart));
  const windowEnd = Math.min(loadedEnd, state.transcriptWindowStart + TRANSCRIPT_WINDOW_SIZE);
  const visible = state.renderedEntries.slice(state.transcriptWindowStart - loadedStart, windowEnd - loadedStart);
  for (const [offset, markdown] of visible.entries()) {
    const absoluteIndex = state.transcriptWindowStart + offset;
    const previous = container.children[offset];
    const images = imageEntries.get(absoluteIndex) || [];
    if (previous?.dataset.entryIndex === String(absoluteIndex)
        && previous.dataset.output === (outputEntries.get(absoluteIndex) || "") && previous._zedlinkMarkdown === markdown && previous.dataset.images === images.join(",")) continue;
    const article = makeEntry(markdown, absoluteIndex);
    const call = outputEntries.get(absoluteIndex);
    article.dataset.output = call || "";
    if (call) {
      const parent = article.querySelector(".tool-content") || article;
      const load = document.createElement("button");
      load.className = "quiet";
      load.textContent = "Load tool output";
      const scope = searchIdentity();
      load.onclick = async () => {
        if (scope !== searchIdentity() || load.disabled) return;
        load.disabled = true;
        load.textContent = "Loading…";
        try {
          const data = await rpc("thread.tool_output", {...baseThreadParams(), call_id:call});
          if (!article.isConnected || scope !== searchIdentity() || call !== data.call_id) return;
          const output = document.createElement("pre");
          output.textContent = (data.text || "No text output") + (data.truncated ? "\n… More output in Zed" : "");
          load.replaceWith(output);
        } catch {
          load.textContent = "Retry loading output";
          load.disabled = false;
        }
      };
      parent.append(load);
    }
    const rewind = state.rewindPoints.find((item) => item.entry_index === absoluteIndex);
    if (rewind && state.capabilities.includes("thread.rewind") && state.threadStatus === "Idle") {
      const button = document.createElement("button");
      button.type = "button"; button.className = "message-copy"; button.textContent = "Rewind here";
      button.addEventListener("click", () => rewindConversation(rewind));
      article.prepend(button);
    }
    article.dataset.images = images.join(",");
    if (images.length) {
      const grid = controlElement("div", "entry-images");
      grid.append(...images.map(id => imageTile(absoluteIndex, id)));
      article.append(grid);
    }
    article._zedlinkMarkdown = markdown;
    if (previous) {
      if (previous.dataset.entryIndex === String(absoluteIndex)) {
        const oldBlocks = previous.querySelectorAll("details");
        article.querySelectorAll("details").forEach((block, index) => {
          const old = oldBlocks[index];
          if (old?.dataset.userToggled === "true" && block.className === old.className) {
            block.open = old.open;
            block.dataset.userToggled = "true";
          }
        });
      }
      discardTiles(previous);
      previous.replaceWith(article);
    } else container.append(article);
  }
  while (container.children.length > visible.length) {
    discardTiles(container.lastElementChild);
    container.lastElementChild.remove();
  }
  const olderLoaded = state.transcriptWindowStart > loadedStart;
  const canLoad = olderLoaded || loadedStart > 0 && state.capabilities.includes("thread.history");
  $("load-history").classList.toggle("hidden", !canLoad);
  $("load-history").disabled = state.historyLoading;
  $("load-history").textContent = state.historyLoading
    ? "Loading earlier conversation…"
    : olderLoaded ? `Show earlier loaded entries · ${state.transcriptWindowStart - loadedStart} before this page`
      : `Load earlier conversation · ${loadedStart} remaining`;
  $("show-newer-entries").classList.toggle("hidden", windowEnd >= loadedEnd);
}

function showEarlierConversation() {
  if (state.transcriptWindowStart > state.renderedEntryStart) {
    state.followTranscript = false;
    state.transcriptWindowStart = Math.max(state.renderedEntryStart, state.transcriptWindowStart - TRANSCRIPT_WINDOW_STEP);
    renderTranscript();
    $("messages").scrollTop = 0;
  } else loadEarlierConversation();
}
function showNewerConversation() {
  const latestStart = Math.max(state.renderedEntryStart, state.renderedEntryStart + state.renderedEntries.length - TRANSCRIPT_WINDOW_SIZE);
  state.transcriptWindowStart = Math.min(latestStart, state.transcriptWindowStart + TRANSCRIPT_WINDOW_STEP);
  state.followTranscript = state.transcriptWindowStart === latestStart;
  renderTranscript();
  $("messages").scrollTop = 0;
}

let messageSearchGeneration = 0;
function searchIdentity() {
  return JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch, state.threadId]);
}
function openMessageSearch(scope = "current") {
  if (!state.token) return;
  const dialog = $("conversation-search");
  dialog.dataset.scope = searchIdentity();
  $("message-search-scope").value = scope;
  $("message-search-query").value = "";
  resetMessageSearch();
  if (!dialog.open) dialog.showModal();
  $("message-search-query").focus();
}
function searchResultButton(thread, entryIndex) {
  const scope = searchIdentity();
  const row = document.createElement("button");
  row.type = "button";
  row.className = "message-search-result";
  row.addEventListener("click", () => {
    if (scope === searchIdentity() && state.threads.some((t) => t.thread_id === thread.thread_id)) {
      jumpToSearchEntry(thread.thread_id, entryIndex).catch((error) => notice(error.message));
    }
  });
  return row;
}
function resetMessageSearch() {
  messageSearchGeneration++;
  const list = $("message-search-results");
  list.replaceChildren();
  $("message-search-form").querySelector("button[type=submit]").disabled = false;
  const status = $("message-search-status");
  status.textContent = "Enter two or more characters to search exposed messages.";
  if ($("message-search-scope").value !== "current" || $("message-search-query").value.trim()) return;
  const thread = state.threads.find((t) => t.thread_id === state.threadId);
  if (!thread || state.renderedThreadId !== state.threadId) return;
  for (let i = state.renderedEntries.length - 1; i >= 0 && list.childElementCount < 8; i--) {
    const entry = entryPresentation(state.renderedEntries[i], state.renderedEntryStart + i);
    if (entry.kind !== "user" || !entry.body.trim()) continue;
    const row = searchResultButton(thread, state.renderedEntryStart + i);
    row.classList.add("prompt-jump");
    row.textContent = entry.body.trim().slice(0, 160);
    list.append(row);
  }
  if (list.childElementCount) status.textContent = "Jump to a recent prompt in the loaded conversation";
}
function appendMessageSearchResult(thread, entryIndex, markdown, pattern) {
  const list = $("message-search-results");
  if (list.children.length >= 100) return;
  const match = pattern.exec(markdown);
  if (!match) return;
  const row = searchResultButton(thread, entryIndex);
  const title = document.createElement("strong"); title.textContent = thread.title || "Untitled Agent thread";
  const kind = document.createElement("small"); kind.textContent = `Entry ${entryIndex + 1} · ${normalizeAgent(thread.agent).name}`;
  const excerpt = document.createElement("span");
  const mark = document.createElement("mark"); mark.textContent = match[0];
  excerpt.append(markdown.slice(Math.max(0, match.index - 45), match.index), mark,
    markdown.slice(match.index + match[0].length, match.index + match[0].length + 90));
  row.append(title, kind, excerpt);
  list.append(row);
}
async function runMessageSearch(event) {
  event.preventDefault();
  const query = $("message-search-query").value.trim();
  if (query.length < 2) return;
  const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "iu");
  const generation = ++messageSearchGeneration;
  const scope = JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch]);
  const threads = $("message-search-scope").value === "all" ? [...state.threads]
    : state.threads.filter((thread) => thread.thread_id === state.threadId);
  const list = $("message-search-results"); list.replaceChildren();
  const status = $("message-search-status");
  const submit = $("message-search-form").querySelector("button[type=submit]");
  submit.disabled = true;
  let capped = false;
  let recentOnly = false;
  try {
    for (const [threadNumber, thread] of threads.entries()) {
      if (generation !== messageSearchGeneration || scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
      status.textContent = `Searching exposed session ${threadNumber + 1} of ${threads.length}…`;
      let page = await rpc("thread.snapshot", { ...baseInstanceParams(), thread_id: thread.thread_id, tail_entry_count: 64 });
      for (;;) {
        if (generation !== messageSearchGeneration || scope !== JSON.stringify([state.gatewayId, state.targetId, state.instanceId, state.epoch])) return;
        identity(page);
        if (page.thread_id !== thread.thread_id || !Number.isInteger(page.entry_start_index)
            || !Array.isArray(page.entries_markdown) || !page.entries_markdown.every((entry) => typeof entry === "string"))
          throw new Error("Desktop Zed returned an invalid search page.");
        page.entries_markdown.forEach((entry, offset) => appendMessageSearchResult(thread, page.entry_start_index + offset, entry, pattern));
        if (list.children.length >= 100) { capped = true; break; }
        const before = page.entry_start_index;
        if (before <= 0) break;
        if (!state.capabilities.includes("thread.history")) { recentOnly = true; break; }
        page = await rpc("thread.history", { ...baseInstanceParams(), thread_id: thread.thread_id, before_entry_index: before });
        if (page.entry_end_index !== before || page.entry_start_index >= before) throw new Error("Conversation history changed during search.");
        await new Promise((resolve) => setTimeout(resolve, 0));
      }
      if (capped) break;
    }
    status.textContent = `${list.children.length}${capped ? "+" : ""} match${list.children.length === 1 ? "" : "es"} in exposed sessions${capped ? " · Narrow your search for more" : recentOnly ? " · Recent entries only; this Zed build has no history access" : ""}.`;
  } catch (error) {
    if (generation === messageSearchGeneration) status.textContent = `Search stopped: ${error.message}`;
  } finally { if (generation === messageSearchGeneration) submit.disabled = false; }
}
async function jumpToSearchEntry(threadId, entryIndex) {
  messageSearchGeneration++;
  $("conversation-search").close();
  if (state.threadId !== threadId) await selectThread(threadId);
  if (state.threadId !== threadId) return;
  if (document.body.classList.contains("mobile-sessions")) {
    document.body.classList.remove("mobile-sessions");
    document.body.classList.add("thread-open");
    updateSidebarToggle();
  }
  const scope = searchIdentity();
  while (state.renderedEntryStart > entryIndex && state.capabilities.includes("thread.history")) {
    const before = state.renderedEntryStart;
    await loadEarlierConversation();
    if (scope !== searchIdentity()) return;
    if (state.renderedEntryStart >= before) break;
  }
  const loadedEnd = state.renderedEntryStart + state.renderedEntries.length;
  if (entryIndex < state.renderedEntryStart || entryIndex >= loadedEnd) {
    notice("That result is no longer in the exposed conversation. Refresh and search again.");
    return;
  }
  state.followTranscript = false;
  state.transcriptWindowStart = Math.max(state.renderedEntryStart, Math.min(entryIndex - 24, loadedEnd - TRANSCRIPT_WINDOW_SIZE));
  renderTranscript();
  const row = $("transcript-entries").querySelector(`[data-entry-index="${entryIndex}"]`);
  if (row) { row.tabIndex = -1; row.focus({ preventScroll: true }); }
  row?.scrollIntoView({ block: "center" });
  row?.classList.add("search-target");
  setTimeout(() => row?.classList.remove("search-target"), 3200);
}

async function loadEarlierConversation() {
  if (!state.threadId || state.renderedEntryStart <= 0 || state.historyLoading
      || !state.capabilities.includes("thread.history")) return;
  const threadId = state.threadId;
  const before = state.renderedEntryStart;
  const historyScope = searchIdentity();
  const scroller = $("messages");
  const priorHeight = scroller.scrollHeight;
  state.historyLoading = true;
  renderTranscript();
  try {
    const result = await rpc("thread.history", { ...baseThreadParams(), ...(state.capabilities.includes("thread.tool_output") ? {compact_tools:true} : {}), before_entry_index: before });
    if (searchIdentity() !== historyScope || state.renderedEntryStart !== before) return;
    identity(result);
    if (result.thread_id !== threadId || result.entry_end_index !== before
        || !Number.isInteger(result.entry_start_index)
        || !Array.isArray(result.entries_markdown)
        || !result.entries_markdown.every((entry) => typeof entry === "string")) {
      throw new Error("Conversation history changed. Refresh the session and try again.");
    }
    mergeImages(result, result.entry_start_index, true);
    state.renderedEntries = [...result.entries_markdown, ...state.renderedEntries];
    state.renderedEntryStart = result.entry_start_index;
    state.totalEntries = Math.max(state.totalEntries, Number(result.total_entries) || 0);
    state.transcriptWindowStart = result.entry_start_index;
    state.followTranscript = false;
    renderTranscript();
    scroller.scrollTop += scroller.scrollHeight - priorHeight;
  } catch (error) {
    notice(error.message);
  } finally {
    state.historyLoading = false;
    renderTranscript();
  }
}

async function snapshot() {
  if (!state.threadId) return;
  const threadId = state.threadId;
  const snapshotScope = [targetScope(), state.instanceId, state.epoch, threadId].join("|");
  const params = { thread_id: threadId };
  if (state.capabilities.includes("thread.tool_output")) params.compact_tools = true;
  if (state.renderedThreadId === threadId && state.renderedEntries.length) params.tail_entry_count = 16;
  const result = await rpc("thread.snapshot", params);
  if (snapshotScope !== [targetScope(), state.instanceId, state.epoch, state.threadId].join("|")) return;
  identity(result);
  if (result.thread_id !== state.threadId || !Array.isArray(result.entries_markdown)
      || !result.entries_markdown.every((entry) => typeof entry === "string")) {
    throw new Error("Snapshot belongs to another thread.");
  }
  state.sequence = Math.max(state.sequence, result.last_sequence);
  state.rewindPoints = Array.isArray(result.rewind_points) ? result.rewind_points : [];
  state.lastSnapshotAt = Date.now();
  const scroller = $("messages");
  const container = $("transcript-entries");
  const follow = state.renderedThreadId !== result.thread_id ||
    (atLatestWindow() && nearTranscriptEnd(scroller));
  if (!follow) state.followTranscript = false;
  const pageStart = Number.isInteger(result.entry_start_index) ? result.entry_start_index : 0;
  const pageEnd = Number.isInteger(result.entry_end_index)
    ? result.entry_end_index : pageStart + result.entries_markdown.length;
  const totalEntries = Number.isInteger(result.total_entries) ? result.total_entries : pageEnd;
  if (pageEnd !== pageStart + result.entries_markdown.length || totalEntries < pageEnd) {
    throw new Error("Invalid transcript page from desktop Zed.");
  }
  const observingThread = state.renderedThreadId === result.thread_id && state.transcriptObservedAt > 0;
  const priorStart = state.renderedEntryStart;
  const priorEnd = priorStart + state.renderedEntries.length;
  const overlappingEntries = result.entries_markdown.filter((_, offset) =>
    pageStart + offset >= priorStart && pageStart + offset < priorEnd);
  const transcriptChanged = observingThread && (totalEntries !== state.totalEntries
    || (state.renderedEntries.length > 0 && result.entries_markdown.length > 0 && !overlappingEntries.length)
    || result.entries_markdown.some((entry, offset) => {
      const priorIndex = pageStart + offset - priorStart;
      return priorIndex >= 0 && priorIndex < state.renderedEntries.length
        && entry !== state.renderedEntries[priorIndex];
    }));
  if (transcriptChanged) state.lastTranscriptChangeAt = Date.now();
  state.transcriptObservedAt = Date.now();
  if (state.renderedThreadId !== result.thread_id) {
    container.replaceChildren();
    resetImages();
    state.renderedEntries = [];
    state.renderedThreadId = result.thread_id;
    state.renderedEntryStart = pageStart;
    state.transcriptWindowStart = null;
    state.followTranscript = true;
  }
  const loadedEnd = state.renderedEntryStart + state.renderedEntries.length;
  if (pageStart >= state.renderedEntryStart && pageStart <= loadedEnd) {
    state.renderedEntries = [
      ...state.renderedEntries.slice(0, pageStart - state.renderedEntryStart),
      ...result.entries_markdown,
    ];
  } else {
    state.renderedEntryStart = pageStart;
    state.renderedEntries = [...result.entries_markdown];
    state.transcriptWindowStart = null;
    state.followTranscript = true;
  }
  mergeImages(result, pageStart);
  state.totalEntries = totalEntries;
  $("history-loading").classList.add("hidden");
  renderTranscript();
  const busy = result.status !== "Idle";
  state.threadStatus = result.status;
  state.threadActivity = result.activity && typeof result.activity.phase === "string" ? result.activity : null;
  renderConnectionHealth();
  const summary = state.threads.find((thread) => thread.thread_id === result.thread_id);
  if (summary && result.agent) summary.agent = result.agent;
  renderSelectedAgent();
  state.threadError = validAgentError(result.agent_error);
  state.retryStatus = validRetryStatus(result.retry_status);
  state.imageRecovery = validImageRecovery(result.image_recovery);
  renderAgentHealth();
  const lastAssistant = container.querySelector(".message.assistant:last-child");
  for (const block of container.querySelectorAll("details.thinking-block")) {
    if (!block.dataset.userToggled) block.open = busy && !!lastAssistant?.contains(block);
  }
  const title = selectedThreadTitle(result.thread_id,
    typeof result.title === "string" && result.title.trim() ? result.title : $("thread-title").textContent);
  if ($("thread-title").textContent !== title) $("thread-title").textContent = title;
  if ($("thread-title").title !== title) $("thread-title").title = title;
  $("thread-meta").textContent = state.renderedEntryStart > 0
    ? `Showing ${state.renderedEntries.length} of ${state.totalEntries} entries · Earlier history available`
    : `${state.totalEntries} conversation ${state.totalEntries === 1 ? "entry" : "entries"}`;
  const failed = !busy && !state.retryStatus && (result.had_error === true || !!state.threadError);
  $("thread-state").textContent = state.retryStatus ? "Retrying" : failed ? "Request failed" : result.status;
  $("thread-state").classList.toggle("online", result.status === "Idle" && !failed);
  $("thread-state").classList.toggle("offline", failed);
  $("thread-state").classList.toggle("working", busy);
  // Thinking and tool output are rendered in their exact transcript positions.
  // Keep the former aggregate activity surface hidden to avoid duplicate or reordered content.
  $("activity").classList.add("hidden");
  state.activitySignature = null;
  renderSubagents(result.subagents);
  const childApprovals = state.subagents.flatMap((agent) => Array.isArray(agent.pending_approvals) ? agent.pending_approvals : []);
  renderApprovals([...(Array.isArray(result.pending_approvals) ? result.pending_approvals : []), ...childApprovals]);
  if (state.lastAuxiliaryScope !== snapshotScope || Date.now() - state.lastAuxiliaryAt >= 5000) {
    state.lastAuxiliaryScope = snapshotScope;
    state.lastAuxiliaryAt = Date.now();
    refreshAuxiliaryState().catch((error) => {
      if (state.lastAuxiliaryScope === snapshotScope) state.lastAuxiliaryAt = 0;
      notice(`Agent controls could not refresh: ${error.message}`);
    });
  }
  if (document.body.classList.contains("context-open")) renderActivityIndex();
  if (follow) scroller.scrollTop = scroller.scrollHeight;
  updateLatestAction();
  state.turnId = Number.isInteger(result.current_turn_id) ? result.current_turn_id : null;
  if (summary && (summary.status !== result.status || summary.current_turn_id !== state.turnId
      || summary.had_error !== result.had_error || summary.agent_error !== result.agent_error
      || summary.retry_status !== result.retry_status)) {
    summary.status = result.status;
    summary.current_turn_id = state.turnId;
    summary.had_error = result.had_error === true;
    summary.agent_error = result.agent_error || null;
    summary.retry_status = result.retry_status || null;
    renderThreads();
  }
  if (state.threadSettings && state.threadSettings.status !== result.status) {
    state.threadSettings.status = result.status;
    renderThreadSettings();
  }
  updateComposerAction();
  if (result.status === "Idle" && state.lastSettingsAt && state.capabilities.includes("thread.settings")
      && !state.settingsBusy && Date.now() - state.lastSettingsAt > 20000) {
    loadThreadSettings().catch(() => { /* Keep last reported usage visible. */ });
  }
}

async function rewindConversation(point) {
  if (!confirm(`Rewind this conversation and remove ${point.entries_removed} entries after this message? Agent edits after this point may also be rejected.`)) return;
  try {
    await rpc("thread.rewind", { ...baseThreadParams(), client_user_message_id: point.client_user_message_id, expected_last_sequence: state.sequence });
    resetImages();
    state.renderedEntries = []; state.renderedEntryStart = 0; state.totalEntries = 0;
    await refreshSnapshot();
  } catch (error) { notice(error.message); }
}

async function rewindImage() {
  const recovery = state.imageRecovery;
  if (!state.threadId || !recovery || state.rewindingImage || state.threadStatus !== "Idle") return;
  const count = recovery.entriesRemoved;
  const confirmed = confirm(`Rewind this native Zed thread before the first image?\n\nThis removes the image message and ${count - 1} later conversation item${count - 1 === 1 ? "" : "s"} from this thread. Zed may also reject edits made by the Agent after that point. This cannot be undone from ZedLink.`);
  if (!confirmed) return;
  state.rewindingImage = true;
  renderAgentHealth();
  const requestId = crypto.randomUUID();
  try {
    for (let attempt = 0; attempt < 40; attempt += 1) {
      const result = await rpc("thread.rewind_image", {
        ...baseThreadParams(),
        client_user_message_id: recovery.clientUserMessageId,
        expected_last_sequence: state.sequence,
      }, requestId);
      if (result.outcome === "succeeded") break;
      if (result.outcome !== "running") throw new Error("Desktop Zed returned an invalid rewind result.");
      await new Promise((resolve) => setTimeout(resolve, 100));
      if (attempt === 39) throw new Error("Desktop Zed is still rewinding the thread. Refresh to check its state.");
    }
    state.threadError = null;
    state.retryStatus = null;
    state.imageRecovery = null;
    state.errorSignature = null;
    notice("Image turn removed. Describe what you need in text, or switch Zed to a vision-capable model before attaching another image.");
    await refreshSnapshot();
    await loadThreads();
  } catch (error) {
    notice(error.message);
    await refreshSnapshot().catch(() => {});
  } finally {
    state.rewindingImage = false;
    renderAgentHealth();
  }
}

function confirmedSend(result, pending) {
  if (!result.known || result.thread_id !== pending.threadId ||
      typeof result.native_request_id !== "string" || !result.native_request_id.endsWith(`:${pending.id}`)) return false;
  return result.submission_accepted === true ||
    ["removed", "local_completed", "desktop_review_required"].includes(result.outcome) ||
    (result.outcome === "queued" && Number.isInteger(result.queue_entry_id) && result.queue_entry_id >= 0);
}
function removeSentDraft(pending) {
  // On reload only the receipt survived. Never erase a draft on a text guess.
  if (typeof pending.text !== "string") return;
  const active = state.threadId === pending.threadId;
  const key = promptDraftKey(pending.threadId);
  if (active && $("prompt").value.trim() === pending.text) {
    $("prompt").value = "";
    $("prompt").style.height = "auto";
    safeStore.remove(key);
  } else if (!active && safeStore.read(key)?.trim() === pending.text) safeStore.remove(key);
  const files = active ? {paths: state.contextPaths, uploads: state.uploads} : attachmentDrafts.get(pending.threadId);
  if (!files) return;
  files.paths = files.paths.filter(path => !pending.contextPaths.includes(path));
  files.uploads = files.uploads.filter(upload => !pending.uploads.includes(upload));
  if (active) {
    state.contextPaths = files.paths;
    state.uploads = files.uploads;
    renderAttachmentStrip();
  } else if (!files.paths.length && !files.uploads.length) {
    attachmentDrafts.delete(pending.threadId);
    renderThreads();
  }
}
async function reconcilePending() {
  if (!state.pending || !state.token) return;
  const pending = state.pending;
  if (pending.instanceId !== state.instanceId || pending.epoch !== state.epoch) {
    delivery("Zed restarted while a message was pending. Check the desktop conversation before continuing.", true);
    return;
  }
  const result = await rpc("request.status", {
    instance_id: pending.instanceId, epoch: pending.epoch, original_request_id: pending.id,
  });
  if (state.pending !== pending) return;
  if (confirmedSend(result, pending)) {
    removeSentDraft(pending);
    settledDelivery("Zed recorded the original request. The conversation will show its progress.");
    if (state.threadId === pending.threadId) await refreshSnapshot();
  } else {
    delivery("The previous send is still unconfirmed. It has not been sent again.", true);
  }
}

async function poll() {
  if (!state.token || state.polling) return;
  state.polling = true;
  try {
    if (!state.instanceId) { await connect(); return; }
    if (state.threadId) {
      if (state.streamState === "live" && state.eventSocket?.readyState === WebSocket.OPEN
          && Date.now() - state.lastLiveEventAt > 15000) {
        state.streamState = "timed_out";
        state.eventSocket.close(4000, "Live updates stopped");
      }
      const streamLive = state.eventSocket?.readyState === WebSocket.OPEN
        && state.eventThreadId === state.threadId;
      if (!streamLive) {
        const result = await rpc("thread.events", { thread_id: state.threadId, after_sequence: state.sequence });
        identity(result);
        if (result.thread_id !== state.threadId) throw new Error("Event feed changed threads.");
        if (result.events?.length) await refreshSnapshot();
        else state.sequence = result.last_sequence;
        startEventStream();
      }
      const snapshotInterval = state.threadStatus && state.threadStatus !== "Idle" ? 2500 : 15000;
      if (Date.now() - state.lastSnapshotAt >= snapshotInterval) {
        await refreshSnapshot();
      }
    }
    if (!state.threadId || Date.now() - state.lastThreadsAt > 5000) await loadThreads();
    if (state.selectedTerminalId && $("context-terminal-tab").getAttribute("aria-selected") === "true"
        && !$("context-panel").classList.contains("hidden") && Date.now() - state.lastTerminalSnapshotAt > 1500) {
      await loadTerminalSnapshot();
    }
    if ($("context-debug-tab").getAttribute("aria-selected") === "true"
        && !$("context-panel").classList.contains("hidden") && Date.now() - state.lastDebuggerSnapshotAt > 1500) {
      await loadDebugger();
    }
    if (state.threadId && Date.now() - state.lastCommandsAt >= 5000) await loadCommands();
    if (state.pending) await reconcilePending();
    connection(state.eventSocket?.readyState === WebSocket.OPEN ? "Zed connected · live updates" : "Zed connected · polling", "online");
  } catch (error) {
    if (error.code === "RESYNC_REQUIRED") {
      resetImages();
      state.renderedEntries = [];
      state.renderedEntryStart = 0;
      state.totalEntries = 0;
      $("transcript-entries").replaceChildren();
      try { await refreshSnapshot(); return; } catch (snapshotError) { notice(snapshotError.message); }
    } else if (error.code === "THREAD_NOT_EXPOSED" || error.code === "IDENTITY_CHANGED") {
      await connect();
      return;
    } else {
      notice(error.message);
    }
    connection(error.code === "UNAUTHENTICATED" ? pairingStatus()
      : error.code === "INSTANCE_UNAVAILABLE" ? "Zed unavailable"
        : error.code === "NATIVE_REQUEST_TIMEOUT" ? "Zed request timed out"
          : error.message.includes("timed out") ? "Gateway request timed out"
          : navigator.onLine === false ? "Device offline" : "Gateway disconnected", "offline");
  } finally { state.polling = false; }
}

async function sendPrompt(event) {
  event.preventDefault();
  if (state.settingsBusy === "saving" || state.readOnly || !state.threadId || !state.token || state.pending) return;
  const text = $("prompt").value.trim();
  if (!updatePromptLimit()) return;
  if (!text) {
    if (state.contextPaths.length || !state.uploads.length || !state.uploads.every(file => file.mime_type.startsWith("image/"))) {
      if (state.uploads.length || state.contextPaths.length) notice("Add a message to send these files.");
      return;
    }
    if (!state.capabilities.includes("thread.attachments.image_only")) {
      notice("Add a caption or update desktop Zed to send photos on their own.");
      return;
    }
  }
  if (state.uploads.some(file => file.mime_type.startsWith("image/")) && state.threadSettings?.supports_images === false) {
    notice("Choose a model that accepts images before sending this photo.");
    return;
  }
  let localConfirmed = false;
  if (text.startsWith("/")) {
    const name = text.slice(1).split(/\s/, 1)[0];
    const command = resolveSlashCommand(state.commands, text);
    if ((command?.category === "native" || command?.execution === "local") && (state.contextPaths.length || state.uploads.length)) {
      notice("Send attachments with a normal prompt, then run the slash command separately.");
      return;
    }
    if (!state.capabilities.includes("thread.commands")) {
      notice("This running Zed build cannot execute slash commands remotely yet. Restart the updated build and re-expose the thread.");
      return;
    }
    if (!command) {
      notice(`/${name} is not available in this native Agent thread. Choose a command from the list.`);
      renderCommands();
      return;
    }
    if (command.execution === "local") {
      if (text !== `/${command.name}`) { notice("Run local commands without arguments."); return; }
      if (!window.confirm(command.confirmation || "Confirm this desktop action.")) return;
      localConfirmed = true;
    }
  }
  $("command-menu").classList.add("hidden");
  const pending = { id: crypto.randomUUID(), instanceId: state.instanceId,
    epoch: state.epoch, threadId: state.threadId, text, localConfirmed,
    contextPaths: [...state.contextPaths], uploads: [...state.uploads] };
  state.pending = pending;
  savePending();
  delivery("Sending to Zed…");
  await sendPending();
}
async function sendPending() {
  const pending = state.pending;
  if (state.readOnly || typeof pending?.text !== "string" || pending.threadId !== state.threadId || pending.instanceId !== state.instanceId || pending.epoch !== state.epoch) return;
  try {
    const result = await rpc("thread.send", {
      instance_id: pending.instanceId, epoch: pending.epoch,
      thread_id: pending.threadId, text: pending.text,
      ...(pending.localConfirmed ? { local_confirmed: true } : {}),
      ...(pending.contextPaths?.length ? { context_paths: pending.contextPaths } : {}),
      ...(pending.uploads?.length ? { uploads: pending.uploads } : {}),
    }, pending.id);
    if (state.pending !== pending) return;
    if (!["queued", "removed", "local_completed", "desktop_review_required"].includes(result.outcome)) {
      delivery("Checking whether desktop Zed accepted this message…");
      try { await reconcilePending(); }
      catch {
        if (state.pending === pending) delivery("Delivery unconfirmed. Check the conversation before continuing.", true);
      }
      return;
    }
    removeSentDraft(pending);
    if (result.outcome === "local_completed" || result.outcome === "desktop_review_required") {
      settledDelivery(result.outcome === "desktop_review_required" ? "Complete the feedback form in desktop Zed." : "Desktop action completed.");
      if (pending.text === "/remote-control") { closeEventStream(); await loadThreads(); showMobileView("sessions"); return; }
    } else settledDelivery(result.outcome === "queued"
      ? "Queued in desktop Zed."
      : "Request reached Zed. Watch the native conversation for execution.");
  } catch (error) {
    if (state.pending !== pending) return;
    if (error.probeRejection || (error.httpStatus >= 400 && error.httpStatus < 500)) {
      clearPending();
      notice(`Zed rejected the message: ${error.message}`);
    } else {
      delivery(`Could not confirm delivery. ${error.message} Check the conversation before continuing.`, true);
    }
    return;
  }
  try {
    if (state.threadId === pending.threadId) await refreshSnapshot();
    $("messages").scrollTop = $("messages").scrollHeight;
  } catch (error) { notice(`Request reached Zed; conversation refresh failed: ${error.message}`); }
}

async function cancelCurrentTurn() {
  const { instanceId, epoch, threadId, turnId } = state;
  if (!canStopTurn()) return;
  state.stoppingTurn = true;
  updateComposerAction();
  try {
    const result = await rpc("thread.cancel", {
      instance_id: instanceId, epoch, thread_id: threadId, turn_id: turnId,
    });
    if (result.outcome !== "requested" || result.turn_id !== turnId) {
      throw new Error("Zed did not confirm the stop request for this turn.");
    }
    notice("Stop requested for this turn.");
    setTimeout(() => {
      if ($("notice").textContent === "Stop requested for this turn.") notice("");
    }, 5000);
  } catch (error) {
    notice(error.message);
  } finally {
    try { await refreshSnapshot(); } catch (error) { notice(error.message); }
    state.stoppingTurn = false;
    updateComposerAction();
  }
}

$("retry-gateway").addEventListener("click", loadGateway);
$("pair-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!state.gatewayId) return;
  if (!state.gatewayVerified) {
    notice("Compare the HTTPS address and Gateway ID with the workstation pairing page, then check the confirmation box.");
    return;
  }
  if ($("expected-id").value.trim() !== state.gatewayId) {
    notice("Gateway ID differs from the workstation value. Pairing code was not sent.");
    return;
  }
  const code = $("pair-code").value.trim().replace(/[\s-]/g, "");
  if (!/^([0-9]{10}|[0-9a-fA-F]{64})$/.test(code)) { notice("Enter the 10-digit pairing code from the workstation."); return; }
  $("pair-button").disabled = true;
  try {
    await pairBrowser(code, $("device-name").value.trim());
  } catch (error) { notice(error.message); }
  finally { $("pair-button").disabled = !state.gatewayVerified; }
});
$("verify-gateway").addEventListener("change", () => {
  state.gatewayVerified = $("verify-gateway").checked;
  $("pair-button").disabled = !state.gatewayVerified;
});
function closeHistoryOptions() {
  const options = document.querySelector(".history-options");
  options.open = false;
  options.querySelector("summary").focus({ preventScroll: true });
}
$("refresh").addEventListener("click", () => {
  closeHistoryOptions();
  connect();
});
$("target-select").addEventListener("change", () => {
  const targetId = $("target-select").value;
  if (!targetId || targetId === state.targetId) return;
  if (!canSwitchWorkspace()) {
    $("target-select").value = state.targetId;
    return;
  }
  resetTargetSession();
  history.replaceState(null, "", location.pathname);
  state.targetId = targetId;
  safeStore.write(targetKey(), targetId);
  renderTargets();
  connect();
});
$("empty-refresh").addEventListener("click", () => connect());
$("empty-create").addEventListener("click", openAgentPicker);
$("new-session").addEventListener("click", openAgentPicker);
$("agent-picker-refresh").addEventListener("click", loadCreateOptions);
$("create-session").addEventListener("click", () => createSession());
$("session-search").addEventListener("input", renderThreads);
$("session-search").addEventListener("keydown", (event) => {
  if (event.isComposing) return;
  if (event.key === "ArrowDown" || event.key === "Enter") {
    const first = $("thread-list").querySelector(".thread-item");
    if (first) { event.preventDefault(); if (event.key === "Enter") first.click(); else first.focus(); }
  } else if (event.key === "Escape") {
    event.preventDefault();
    if ($("session-search").value) { $("session-search").value = ""; renderThreads(); }
    else $("session-search").blur();
  }
});
$("thread-list").addEventListener("keydown", (event) => {
  if (!["ArrowUp", "ArrowDown", "Escape"].includes(event.key) || !event.target.matches(".thread-item")) return;
  event.preventDefault();
  const rows = [...$("thread-list").querySelectorAll(".thread-item")];
  const index = rows.indexOf(event.target);
  if (event.key === "Escape" || (event.key === "ArrowUp" && index === 0)) $("session-search").focus();
  else rows[Math.min(index + (event.key === "ArrowUp" ? -1 : 1), rows.length - 1)].focus();
});
document.addEventListener("keydown", (event) => {
  if (!$("workspace-home").hidden) return;
  if (event.key.toLowerCase() !== "k" || !(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey ||
      document.body.classList.contains("pairing") || document.querySelector("dialog[open]") ||
      !$("code-review").classList.contains("hidden")) return;
  if (event.target instanceof Element && event.target.matches("input, textarea, select, [contenteditable='true']") &&
      event.target !== $("session-search")) return;
  event.preventDefault();
  const mobile = matchMedia("(max-width: 760px)").matches;
  if (mobile || !$("settings-panel").classList.contains("hidden")) showMobileView("sessions");
  if (!mobile && document.body.classList.contains("sidebar-collapsed")) {
    document.body.classList.remove("sidebar-collapsed");
    safeStore.write(sidebarKey(), "false");
    updateSidebarToggle();
  }
  $("session-search").focus();
  $("session-search").select();
});
$("session-search").closest(".session-search-field").querySelector("kbd").textContent =
  /Mac|iPhone|iPad/.test(navigator.platform) ? "⌘ K" : "Ctrl K";
$("open-message-search").addEventListener("click", () => {
  closeHistoryOptions();
  openMessageSearch("all");
});
$("thread-search").addEventListener("click", () => {
  closeComposerTools();
  $("show-actions").focus();
  openMessageSearch("current");
});
$("close-message-search").addEventListener("click", () => $("conversation-search").close());
$("conversation-search").addEventListener("close", () => {
  if ($("conversation-search").open) return;
  messageSearchGeneration++;
  $("message-search-results").replaceChildren();
  $("message-search-query").value = "";
});
$("message-search-form").addEventListener("submit", runMessageSearch);
$("message-search-query").addEventListener("input", resetMessageSearch);
$("message-search-scope").addEventListener("change", resetMessageSearch);
function atLatestWindow() {
  return state.transcriptWindowStart === null ||
    state.transcriptWindowStart + TRANSCRIPT_WINDOW_SIZE >= state.renderedEntryStart + state.renderedEntries.length;
}

function nearTranscriptEnd(container) {
  return container.scrollHeight - container.scrollTop - container.clientHeight < 48;
}

// Keep the range in the rendered reply so switching threads or replacing a
// streaming entry invalidates it before any text can reach the composer.
function selectedReplyRange() {
  if (!state.threadId || state.threadId !== state.renderedThreadId || $("prompt").disabled) return null;
  const selection = document.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0);
  const node = range.commonAncestorContainer;
  const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
  const body = element?.closest("#transcript-entries > .assistant > .message-body");
  if (!body || element.closest("details, button, .code-block-head")) return null;
  for (const excluded of body.querySelectorAll("details, button, .code-block-head")) {
    if (range.intersectsNode(excluded)) return null;
  }
  const text = selection.toString().trim();
  return text ? { range: range.cloneRange(), body, text, scope: searchIdentity() } : null;
}

document.addEventListener("selectionchange", () => {
  const button = $("quote-selection");
  if (button === document.activeElement && quoteRange) return;
  quoteRange = selectedReplyRange();
  button.classList.toggle("hidden", !quoteRange);
});
$("quote-selection").addEventListener("pointerdown", (event) => event.preventDefault());
$("quote-selection").addEventListener("click", () => {
  const quote = quoteRange;
  const prompt = $("prompt");
  if (!quote || quote.scope !== searchIdentity() || !quote.body?.isConnected ||
      !quote.body.contains(quote.range.commonAncestorContainer) || prompt.disabled) {
    $("quote-selection").classList.add("hidden");
    quoteRange = null;
    return;
  }
  const addition = (prompt.value ? "\n\n" : "") + quote.text.split(/\r?\n/).map(line => "> " + line).join("\n") + "\n\n";
  if (prompt.value.length + addition.length > prompt.maxLength) {
    notice("That passage exceeds the draft limit. Select a shorter passage to quote.");
    return;
  }
  prompt.setRangeText(addition, prompt.value.length, prompt.value.length, "end");
  document.getSelection().removeAllRanges();
  quoteRange = null;
  $("quote-selection").classList.add("hidden");
  prompt.focus();
  prompt.dispatchEvent(new Event("input", { bubbles: true }));
});

function updateLatestAction() {
  if (!$("messages").clientHeight) return;
  const latest = atLatestWindow() && nearTranscriptEnd($("messages"));
  $("jump-latest").classList.toggle("hidden", !state.renderedEntries.length || latest);
  state.followTranscript = latest;
}

$("messages").addEventListener("scroll", updateLatestAction, { passive: true });
$("jump-latest").addEventListener("click", () => {
  state.followTranscript = true;
  renderTranscript();
  const container = $("messages");
  container.scrollTop = container.scrollHeight;
  $("jump-latest").classList.add("hidden");
});
$("load-history").addEventListener("click", showEarlierConversation);
$("show-newer-entries").addEventListener("click", showNewerConversation);
$("send").addEventListener("click", () => {
  if (canStopTurn()) cancelCurrentTurn();
  else $("composer-form").requestSubmit();
});
$("show-sessions").addEventListener("click", () => {
  document.querySelector(".history-options").open = false;
  if (document.body.classList.contains("mobile-settings") || !$("settings-panel").classList.contains("hidden")) {
    $("settings-back").click();
    return;
  }
  if (matchMedia("(max-width: 760px)").matches) {
    document.body.classList.remove("mobile-connections", "mobile-settings");
    if (state.threadId) {
      const historyOpen = document.body.classList.toggle("mobile-sessions");
      if (!historyOpen) $("back-sessions").focus({ preventScroll: true });
    } else document.body.classList.add("mobile-sessions");
  } else {
    document.body.classList.toggle("sidebar-collapsed");
    safeStore.write(sidebarKey(), String(document.body.classList.contains("sidebar-collapsed")));
  }
  updateSidebarToggle();
});
$("prompt-starters").addEventListener("click", event => {
  const starter = event.target.closest("button[data-prompt]");
  const prompt = $("prompt");
  if (!starter || $("first-message").classList.contains("hidden") || prompt.value || prompt.disabled) return;
  prompt.value = starter.dataset.prompt;
  prompt.focus();
  prompt.dispatchEvent(new Event("input", { bubbles: true }));
});
function resizePrompt() {
  const prompt = $("prompt");
  prompt.style.height = "auto";
  prompt.style.height = `${Math.min(prompt.scrollHeight, 132)}px`;
}
window.addEventListener("resize", resizePrompt);
$("prompt").addEventListener("input", () => {
  updateComposerAction();
  if (state.threadId) safeStore.write(promptDraftKey(), $("prompt").value);
  resizePrompt();
  closeComposerTools();
  renderCommands();
});
function stageAgentCommand(command) {
  const prompt = $("prompt");
  let draft = prompt.value;
  const prior = draft.trimStart().startsWith("/") ? resolveSlashCommand(state.commands, draft) : null;
  if (prior) {
    draft = draft.trimStart();
    const name = draft.slice(1).startsWith(prior.name) ? prior.name : prior.bare_name;
    draft = draft.slice(name.length + 1).trimStart();
  }
  if (command.execution === "local" && draft.trim()) {
    $("action-menu-status").textContent = "This action does not take a message. Save or clear your draft first.";
    if ($("action-menu").classList.contains("hidden")) notice("Save or clear your draft before selecting this action.");
    return;
  }
  if (command.execution === "local") draft = "";
  const next = `/${command.name}${draft || command.requires_argument ? " " : ""}${draft}`;
  if (next.length > prompt.maxLength) {
    notice("Shorten the draft before adding this command.");
    return;
  }
  prompt.value = next;
  prompt.dispatchEvent(new Event("input", { bubbles: true }));
  closeComposerTools();
  $("command-menu").classList.add("hidden");
  prompt.focus();
  prompt.setSelectionRange(next.length, next.length);
}
function composerActionButtons() {
  return [...$("action-menu").querySelectorAll("button:not(:disabled)")].filter(button => !button.closest(".hidden"));
}
function filterComposerActions() {
  const query = $("action-search").value.trim().toLocaleLowerCase();
  for (const button of $("action-menu").querySelectorAll("button")) {
    button.classList.toggle("hidden", button.dataset.available === "false" || !button.textContent.toLocaleLowerCase().includes(query));
  }
  for (const group of $("action-menu").querySelectorAll(".action-group")) {
    group.classList.toggle("hidden", !group.querySelector("button:not(.hidden)"));
  }
  $("action-menu-status").textContent = !composerActionButtons().length ? "No matching actions for this agent."
    : !state.capabilities.includes("thread.commands") ? "This Zed bridge does not advertise agent commands."
      : "Commands fill your draft. Review it, then send.";
}
function renderComposerActions() {
  const agent = selectedAgent();
  const cap = name => state.capabilities.includes(name);
  $("action-menu-agent").textContent = `Add to ${agent.name}`;
  const available = {
    images: !!state.threadId && cap("thread.image"),
    file: cap("project.files") && cap("project.file"), upload: cap("thread.attachments"),
    clipboard: cap("clipboard.read") || cap("clipboard.write"), changes: cap("changes.snapshot"),
    terminal: cap("terminal.list"), settings: !!state.threadId, agent: !!state.threadId,
    commands: cap("thread.commands"), "agent-history": agent.kind === "zed" && state.subagents.length > 0,
    recover: !!state.threadId,
  };
  for (const id of ["show-context", "thread-search"]) $(id).dataset.available = String(!!state.threadId);
  for (const [id, enabled] of Object.entries(available)) $("action-" + id).dataset.available = String(enabled);
  $("action-settings").querySelector("strong").textContent = agent.kind === "zed" ? "Model & agent profile" : sessionSelectors(state.threadSettings).length ? "Model & reasoning" : "Agent information";
  $("action-settings").querySelector("small").textContent = agent.kind === "zed"
    ? "Configured model, profile and thinking controls" : `Review the choices offered by ${agent.name}`;
  const textTypes = "text/*,application/json,application/xml";
  $("upload-file").accept = state.threadSettings?.supports_images === false ? textTypes : `${textTypes},image/png,image/jpeg,image/webp`;
  $("action-upload").querySelector("small").textContent = state.threadSettings?.supports_images === false
    ? "Text files · up to 1 MiB each" : "Files and agent-supported images · up to 1 MiB each";
  const list = $("action-runtime-commands");
  const catalog = cap("thread.commands") ? state.commands : [];
  const signature = JSON.stringify([targetScope(), state.instanceId, state.epoch, state.threadId, catalog]);
  if (list.dataset.signature !== signature) {
    list.dataset.signature = signature;
    list.replaceChildren();
    const categories = [["native", "Zed commands"], ["agent", "Agent commands"], ["skill", "Skills"], ["mcp", "MCP prompts"], ["local", "Session actions"]];
    for (const [category, label] of categories) {
      const commands = catalog.filter(command => (categories.some(([known]) => known === command.category) ? command.category : "agent") === category);
      if (!commands.length) continue;
      const section = document.createElement("section"); section.className = "action-group";
      const heading = document.createElement("h3"); heading.textContent = label; section.append(heading);
      for (const command of commands) {
        const button = document.createElement("button"); button.type = "button"; button.dataset.command = command.name;
        const icon = document.createElement("span"); icon.className = "action-command-icon"; icon.textContent = category === "skill" ? "✧" : "/"; icon.setAttribute("aria-hidden", "true");
        const copy = document.createElement("span");
        const title = document.createElement("strong"); title.textContent = `/${command.name}`;
        const description = document.createElement("small"); description.textContent = [command.description, command.input_hint, command.warning, command.confirmation].filter(Boolean).join(" · ");
        copy.append(title, description); button.append(icon, copy);
        button.addEventListener("click", () => {
          if (signature !== list.dataset.signature || !state.commands.some(item => item.name === command.name)) return;
          stageAgentCommand(command);
        });
        section.append(button);
      }
      list.append(section);
    }
  }
  filterComposerActions();
  positionComposerActions();
}
function positionComposerActions() {
  if ($("action-menu").classList.contains("hidden")) return;
  const anchor = $("composer-form").getBoundingClientRect();
  const top = window.visualViewport?.offsetTop || 0;
  const bottom = top + (window.visualViewport?.height || innerHeight);
  const above = Math.max(0, anchor.top - top - 16), below = Math.max(0, bottom - anchor.bottom - 16);
  const height = Math.min(460, Math.max(above, below));
  const width = Math.min(480, innerWidth - 24);
  const menu = $("action-menu");
  menu.style.width = `${width}px`; menu.style.maxHeight = `${height}px`;
  menu.style.left = `${Math.max(12, Math.min(anchor.left, innerWidth - width - 12))}px`;
  menu.style.top = above >= below ? `${Math.max(top + 8, anchor.top - menu.getBoundingClientRect().height - 8)}px` : `${anchor.bottom + 8}px`;
}

function closeComposerTools() {
  if ($("action-menu").classList.contains("hidden")) return;
  $("action-menu").classList.add("hidden");
  $("show-actions").setAttribute("aria-expanded", "false");
}
$("show-actions").addEventListener("click", () => {
  if (!$("action-menu").classList.contains("hidden")) { closeComposerTools(); return; }
  if ($("show-actions").disabled) return;
  $("action-search").value = "";
  renderComposerActions();
  $("command-menu").classList.add("hidden");
  $("action-menu").classList.remove("hidden");
  positionComposerActions();
  $("show-actions").setAttribute("aria-expanded", "true");
  composerActionButtons()[0]?.focus();
  const scope = [targetScope(), state.instanceId, state.epoch, state.threadId].join("|");
  loadCommands().catch(() => {
    if (scope === [targetScope(), state.instanceId, state.epoch, state.threadId].join("|") && !$("action-menu").classList.contains("hidden"))
      $("action-menu-status").textContent = "Could not refresh commands. Close and reopen to retry.";
  });
});
document.addEventListener("pointerdown", (event) => {
  if (!event.target.closest("#action-menu, #show-actions")) closeComposerTools();
});
$("action-menu").addEventListener("focusout", (event) => {
  if (event.relatedTarget && !event.relatedTarget.closest("#action-menu, #show-actions")) closeComposerTools();
});
$("action-search").addEventListener("input", () => { filterComposerActions(); positionComposerActions(); });
$("action-menu").addEventListener("keydown", event => {
  const buttons = composerActionButtons();
  if (event.key === "Escape") {
    event.preventDefault(); event.stopPropagation(); closeComposerTools(); $("show-actions").focus();
  } else if (event.target === $("action-search") && event.key === "Enter") {
    event.preventDefault(); buttons[0]?.click();
  } else if (["ArrowDown", "ArrowUp"].includes(event.key) || (event.target !== $("action-search") && ["Home", "End"].includes(event.key))) {
    event.preventDefault();
    const index = buttons.indexOf(document.activeElement);
    const next = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1
      : index < 0 ? 0 : (index + (event.key === "ArrowUp" ? -1 : 1) + buttons.length) % buttons.length;
    buttons[next]?.focus();
  }
});
window.addEventListener("resize", positionComposerActions);
window.visualViewport?.addEventListener("resize", positionComposerActions);
$("action-commands").addEventListener("click", () => {
  $("action-search").value = "/"; filterComposerActions(); $("action-search").focus(); positionComposerActions();
});
$("jump-changes").onclick = () => openContextPanel("changes");
let lastApproval;
$("jump-approval").onclick = () => {
  const rows = [...$("approvals").querySelectorAll("article")];
  lastApproval = rows[(rows.indexOf(lastApproval)+1) % rows.length];
  if (lastApproval) focusIssue(lastApproval);
};
$("jump-error").onclick = () => {
  const rows = [...failedTools].sort((a,b) => b-a);
  if (!$("agent-health").classList.contains("hidden")) rows.unshift("agent");
  if (!rows.length) return;
  lastIssue = rows[(rows.indexOf(lastIssue)+1) % rows.length];
  if (lastIssue === "agent") focusIssue($("agent-health"));
  else jumpToSearchEntry(state.threadId,lastIssue);
};
function focusIssue(node) {
  node.tabIndex = -1;
  node.focus({ preventScroll:true });
  node.scrollIntoView({ block:"center" });
}
$("action-changes").addEventListener("click", () => { closeComposerTools(); openContextPanel("changes"); });
$("action-terminal").addEventListener("click", () => { closeComposerTools(); openContextPanel("terminal"); });
$("action-settings").addEventListener("click", () => { closeComposerTools(); $("agent-picker-settings").click(); });
$("action-agent").addEventListener("click", () => { closeComposerTools(); openAgentPicker(); });
$("action-file").addEventListener("click", () => {
  closeComposerTools();
  openContextPanel("files");
});
$("action-upload").addEventListener("click", () => {
  closeComposerTools();
  if (!state.capabilities.includes("thread.attachments")) {
    notice("Restart the updated patched Zed build to upload prompt attachments.");
    return;
  }
  $("upload-file").click();
});
$("prompt").addEventListener("paste", event => {
  if (!state.capabilities.includes("thread.attachments") || state.readOnly || !state.live) return;
  const photos = Array.from(event.clipboardData?.files || []).filter(file => file.type.startsWith("image/"));
  if (!photos.length) return;
  event.preventDefault();
  addUploads(photos).catch(error => notice(error.message));
});
$("upload-file").addEventListener("change", (event) => addUploads(event.target.files).catch((error) => notice(error.message)));
$("show-context").addEventListener("click", () => {
  closeComposerTools();
  document.body.classList.contains("context-open") ? closeContextPanel() : openContextPanel();
});
const threadDetails = $("thread-details");
document.addEventListener("pointerdown", event => {
  if (threadDetails.open && !threadDetails.contains(event.target)) threadDetails.open = false;
});
threadDetails.addEventListener("focusout", event => {
  if (event.relatedTarget && !threadDetails.contains(event.relatedTarget)) threadDetails.open = false;
});
threadDetails.addEventListener("keydown", event => {
  if (event.key === "Escape" && threadDetails.open) {
    event.preventDefault();
    threadDetails.open = false;
    threadDetails.querySelector("summary").focus();
  }
});
$("context-budget").addEventListener("click", () => $("context-budget-panel").classList.toggle("hidden"));
$("compact-native").addEventListener("click", () => {
  if ($("compact-native").disabled) return;
  if ($("prompt").value.trim()) { notice("Send or clear your draft before compacting this thread."); return; }
  $("context-budget-panel").classList.add("hidden");
  $("prompt").value = "/compact";
  $("composer-form").requestSubmit();
});
$("expand-workspace").addEventListener("click", () => {
  if (document.body.classList.contains("context-floating")) setWorkspaceFloating(false);
  const expanded = document.body.classList.toggle("context-wide");
  $("expand-workspace").setAttribute("aria-pressed", String(expanded));
  $("expand-workspace").title = expanded ? "Use compact workspace" : "Expand workspace";
});
const workspace = document.querySelector(".workspace");
const mobileWorkspaceViewport = matchMedia("(max-width: 760px)");
function syncWorkspaceInteractivity() {
  const covered = mobileWorkspaceViewport.matches && document.body.classList.contains("context-open");
  // Keep the transcript's layout and scroll position while the phone panel covers it.
  for (const content of workspace.querySelectorAll(":scope > :not(#context-panel, #code-review)")) {
    content.inert = covered;
  }
}
mobileWorkspaceViewport.addEventListener("change", syncWorkspaceInteractivity);
const workspacePanel = $("context-panel");
const workspaceResize = $("workspace-resize");
const workspaceMove = $("move-workspace");
const savedWorkspaceWidth = Number(safeStore.read("zedlink.workspaceWidth"));
let workspaceWidth = Number.isFinite(savedWorkspaceWidth) && savedWorkspaceWidth >= 340 ? savedWorkspaceWidth : null;
let floatingPosition = null;

function dockWidthBounds() {
  return { min: 340, max: Math.max(340, Math.min(900, Math.floor(workspace.getBoundingClientRect().width - 600))) };
}

function setWorkspaceWidth(width, persist = false) {
  const bounds = dockWidthBounds();
  const resolved = Math.min(bounds.max, Math.max(bounds.min, Math.round(width)));
  workspace.style.setProperty("--context-dock-width", `${resolved}px`);
  workspaceResize.setAttribute("aria-valuenow", String(resolved));
  workspaceResize.setAttribute("aria-valuemax", String(bounds.max));
  workspaceResize.setAttribute("aria-valuetext", `${resolved} pixels wide`);
  if (persist) {
    workspaceWidth = resolved;
    safeStore.write("zedlink.workspaceWidth", String(resolved));
  }
}

function positionFloatingWorkspace(left, top) {
  const width = workspacePanel.getBoundingClientRect().width;
  const height = workspacePanel.getBoundingClientRect().height;
  const x = Math.max(12, Math.min(Math.round(left), Math.max(12, innerWidth - width - 12)));
  const y = Math.max(12, Math.min(Math.round(top), Math.max(12, innerHeight - height - 12)));
  workspacePanel.style.setProperty("--floating-left", `${x}px`);
  workspacePanel.style.setProperty("--floating-top", `${y}px`);
  floatingPosition = { left: x, top: y };
}

function setWorkspaceFloating(floating) {
  document.body.classList.toggle("context-floating", floating);
  $("float-workspace").setAttribute("aria-pressed", String(floating));
  $("float-workspace").setAttribute("aria-label", floating ? "Dock workspace" : "Float workspace");
  $("float-workspace").title = floating ? "Dock workspace beside chat" : "Float workspace over chat";
  if (floating) {
    document.body.classList.remove("context-wide");
    $("expand-workspace").setAttribute("aria-pressed", "false");
    $("expand-workspace").title = "Expand workspace";
    positionFloatingWorkspace(innerWidth - workspacePanel.getBoundingClientRect().width - 24, 88);
  }
}

setWorkspaceWidth(workspaceWidth ?? Math.min(480, Math.max(360, workspace.getBoundingClientRect().width * .28)));
workspaceResize.addEventListener("pointerdown", (event) => {
  if (event.button !== 0 || !matchMedia("(min-width: 1300px)").matches || document.body.classList.contains("context-wide")) return;
  event.preventDefault();
  workspaceResize.setPointerCapture(event.pointerId);
});
workspaceResize.addEventListener("pointermove", (event) => {
  if (workspaceResize.hasPointerCapture(event.pointerId)) setWorkspaceWidth(workspace.getBoundingClientRect().right - event.clientX);
});
workspaceResize.addEventListener("pointerup", () => {
  if (document.body.classList.contains("context-open") && matchMedia("(min-width: 1300px)").matches) setWorkspaceWidth(workspacePanel.getBoundingClientRect().width, true);
});
workspaceResize.addEventListener("keydown", (event) => {
  if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
  event.preventDefault();
  const bounds = dockWidthBounds();
  const current = workspacePanel.getBoundingClientRect().width;
  setWorkspaceWidth(event.key === "Home" ? bounds.min : event.key === "End" ? bounds.max : current + (event.key === "ArrowLeft" ? 24 : -24), true);
});
$("float-workspace").addEventListener("click", () => setWorkspaceFloating(!document.body.classList.contains("context-floating")));
workspaceMove.addEventListener("pointerdown", (event) => {
  if (event.button !== 0 || !document.body.classList.contains("context-floating")) return;
  event.preventDefault();
  workspaceMove.dataset.startX = String(event.clientX - workspacePanel.getBoundingClientRect().left);
  workspaceMove.dataset.startY = String(event.clientY - workspacePanel.getBoundingClientRect().top);
  workspaceMove.setPointerCapture(event.pointerId);
});
workspaceMove.addEventListener("pointermove", (event) => {
  if (workspaceMove.hasPointerCapture(event.pointerId)) positionFloatingWorkspace(event.clientX - Number(workspaceMove.dataset.startX), event.clientY - Number(workspaceMove.dataset.startY));
});
workspaceMove.addEventListener("keydown", (event) => {
  const delta = { ArrowLeft: [-24, 0], ArrowRight: [24, 0], ArrowUp: [0, -24], ArrowDown: [0, 24] }[event.key];
  if (!delta || !document.body.classList.contains("context-floating")) return;
  event.preventDefault();
  const rect = workspacePanel.getBoundingClientRect();
  positionFloatingWorkspace(rect.left + delta[0], rect.top + delta[1]);
});
window.addEventListener("resize", () => {
  if (workspaceWidth !== null) setWorkspaceWidth(workspaceWidth);
  if (floatingPosition) positionFloatingWorkspace(floatingPosition.left, floatingPosition.top);
});
$("back-sessions").addEventListener("click", () => {
  showMobileView("sessions");
  const current = $("thread-list").querySelector('[aria-current="page"]');
  (current || $("session-search")).focus({ preventScroll: true });
  current?.scrollIntoView({ block: "nearest" });
});
$("close-context").addEventListener("click", () => {
  closeContextPanel();
  const trigger = $(workspaceTrigger);
  (trigger.offsetWidth && !trigger.disabled ? trigger : $("show-actions")).focus({ preventScroll: true });
});
document.querySelector(".context-tabs").addEventListener("keydown", event => {
  const index = workspaceTabs.findIndex(tab => event.target.id === `context-${tab}-tab`);
  if (index < 0 || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
  event.preventDefault();
  const next = event.key === "Home" ? 0 : event.key === "End" ? workspaceTabs.length - 1
    : (index + (event.key === "ArrowLeft" ? -1 : 1) + workspaceTabs.length) % workspaceTabs.length;
  switchContextTab(workspaceTabs[next]);
  $(`context-${workspaceTabs[next]}-tab`).focus();
});
$("context-panel").addEventListener("keydown", event => {
  if (event.key === "Escape" && !event.target.closest("input,textarea,select")) {
    event.preventDefault(); $("close-context").click();
  }
});
$("context-files-tab").addEventListener("click", () => switchContextTab("files"));
$("context-changes-tab").addEventListener("click", () => switchContextTab("changes"));
$("context-terminal-tab").addEventListener("click", () => switchContextTab("terminal"));
$("context-debug-tab").addEventListener("click", () => switchContextTab("debug"));
$("context-activity-tab").addEventListener("click", () => switchContextTab("activity"));
$("terminal-select").addEventListener("change", async (event) => {
  terminalInputGeneration += 1;
  setTerminalInputMode(false);
  state.selectedTerminalId = event.target.value || null;
  if (state.selectedTerminalId) safeStore.write(terminalRecoveryKey(), state.selectedTerminalId);
  state.terminalSnapshot = null;
  renderTerminals();
  if (state.selectedTerminalId) await loadTerminalSnapshot().catch((error) => notice(error.message));
});
$("refresh-terminal").addEventListener("click", () => loadTerminals().catch((error) => notice(error.message)));
$("terminal-stop").addEventListener("click", stopSelectedTask);
$("copy-terminal").addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText($("terminal-output").textContent || "");
    notice("Terminal output copied.");
  } catch { notice("Terminal output could not be copied."); }
});
$("terminal-input-form").addEventListener("submit", sendTerminalInput);
$("terminal-live-input").addEventListener("click", () => {
  if (!terminalLiveInput && $("terminal-input").value) queueTerminalInput($("terminal-input").value);
  setTerminalInputMode(!terminalLiveInput); $("terminal-input").focus();
});
$("terminal-hide-keyboard").addEventListener("click", (event) => { $("terminal-input").blur(); event.currentTarget.blur(); syncVisualViewport(); });
$("terminal-keys").addEventListener("pointerdown", (event) => { if (event.target.closest("button")) event.preventDefault(); });
$("terminal-keys").addEventListener("click", async (event) => {
  const key = event.target.closest("[data-terminal-key]")?.dataset.terminalKey;
  if (!key) return;
  // Flush a partial command before completion or cursor movement.
  const input = $("terminal-input");
  if (!terminalLiveInput && input.value) { queueTerminalInput(input.value); input.value = ""; setTerminalInputMode(true); }
  await queueTerminalInput(terminalKeys[key]);
  await loadTerminalSnapshot();
});
$("terminal-input").addEventListener("input", terminalTypedInput);
$("terminal-input").addEventListener("compositionstart", () => $("terminal-live-hint").classList.add("hidden"));
$("terminal-input").addEventListener("compositionend", (event) => { terminalTypedInput(event); $("terminal-live-hint").classList.toggle("hidden", !terminalLiveInput); });
$("terminal-input").addEventListener("beforeinput", (event) => {
  if (terminalLiveInput && event.inputType === "deleteContentBackward") { event.preventDefault(); queueTerminalInput("\x7f"); }
});
$("terminal-input").addEventListener("keydown", (event) => {
  if (!terminalLiveInput || event.isComposing) return;
  const key = { Escape: "escape", Tab: "tab", ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right", Backspace: "backspace" }[event.key];
  let bytes = key ? terminalKeys[key] : null;
  if (event.ctrlKey && !event.altKey && event.key.length === 1 && /^[a-z@\[\]\\^_]$/i.test(event.key)) bytes = String.fromCharCode(event.key.toUpperCase().charCodeAt(0) & 31);
  if (bytes !== null) { event.preventDefault(); queueTerminalInput(bytes); }
});
$("task-run-form").addEventListener("submit", runConfiguredTask);
$("debugger-launch-form").addEventListener("submit", launchConfiguredDebugger);
$("file-search").addEventListener("input", renderProjectFiles);
$("project-search-form").addEventListener("submit", searchProject);
$("project-search").addEventListener("input", () => {
  if (!$("project-search").value) {
    state.projectSearchMatches = [];
    state.projectSearchTruncated = false;
    $("project-search-results").replaceChildren();
    $("project-search-results").classList.add("hidden");
    $("project-search-status").classList.add("hidden");
  }
});
$("attach-preview").addEventListener("click", attachPreview);
$("wrap-file").addEventListener("click", () => {
  const pre = $("file-preview").querySelector(".review-code");
  setWrap(pre, $("wrap-file"), !pre.classList.contains("wrap"));
});
$("expand-file").addEventListener("click", () => {
  if (state.previewPath) openCodeReview(state.previewPath, state.previewContent, languageFromPath(state.previewPath), state.previewFocusLine);
});
$("load-diff").addEventListener("click", loadGitDiff);
$("diff-search").addEventListener("input", () => {
  const hits = renderReviewCode($("git-diff").querySelector("code"), state.diffContent, "diff", null, $("diff-search").value);
  $("diff-search-count").textContent = $("diff-search").value ? `${hits} match${hits === 1 ? "" : "es"}` : "";
});
function navigateDiffHunk(direction) {
  if (!state.diffHunks.length) return;
  state.diffHunkIndex = Math.max(0, Math.min(state.diffHunks.length - 1, state.diffHunkIndex + direction));
  const row = $("git-diff").querySelector("code")?.children[state.diffHunks[state.diffHunkIndex]];
  row?.scrollIntoView({ block: "center" });
  $("diff-position").textContent = `Hunk ${state.diffHunkIndex + 1} of ${state.diffHunks.length}`;
  $("diff-prev").disabled = state.diffHunkIndex === 0;
  $("diff-next").disabled = state.diffHunkIndex === state.diffHunks.length - 1;
}
$("diff-prev").addEventListener("click", () => navigateDiffHunk(-1));
$("diff-next").addEventListener("click", () => navigateDiffHunk(1));
$("wrap-diff").addEventListener("click", () => setWrap($("git-diff"), $("wrap-diff"), !$("git-diff").classList.contains("wrap")));
$("expand-diff").addEventListener("click", () => {
  if (state.diffContent) openCodeReview("Working tree diff", state.diffContent, "diff");
});
$("close-code-review").addEventListener("click", closeCodeReview);
$("copy-review-source").addEventListener("click", async () => {
  const source = state.reviewSource;
  try {
    await navigator.clipboard.writeText(source);
    if ($("code-review").open && state.reviewSource === source) $("copy-review-source").textContent = "Copied";
  } catch { $("copy-review-source").textContent = "Copy failed"; }
});
$("code-review-wrap").addEventListener("click", () => {
  const pre = $("code-review").querySelector(".review-code");
  setWrap(pre, $("code-review-wrap"), !pre.classList.contains("wrap"));
});
$("code-review-query").addEventListener("input", () => {
  const query = $("code-review-query").value;
  const hits = renderReviewCode($("code-review-content"), state.reviewSource, state.reviewLanguage, query ? null : state.reviewFocusLine, query);
  $("review-match-nav").classList.toggle("hidden", hits === 0);
  if (hits) moveReviewMatch(1);
  $("code-review-count").textContent = query ? `${hits} match${hits === 1 ? "" : "es"}` : "";
});
function moveReviewMatch(step) {
  const rows = Array.from($("code-review-content").querySelectorAll(".search-hit"));
  if (!rows.length) return;
  const current = rows.findIndex(row => row.classList.contains("current-match"));
  const index = current < 0 ? 0 : (current + step + rows.length) % rows.length;
  if (current >= 0) rows[current].classList.remove("current-match");
  rows[index].classList.add("current-match");
  rows[index].scrollIntoView({ block: "nearest" });
}
$("review-prev").addEventListener("click", () => moveReviewMatch(-1));
$("review-next").addEventListener("click", () => moveReviewMatch(1));
$("code-review-query").addEventListener("keydown", event => {
  if (event.key === "Enter" && !event.isComposing) {
    event.preventDefault();
    moveReviewMatch(event.shiftKey ? -1 : 1);
  }
});
$("code-review").addEventListener("cancel", event => {
  event.preventDefault();
  closeCodeReview();
});
$("prompt").addEventListener("keydown", (event) => {
  if (event.key === "Escape") {
    $("command-menu").classList.add("hidden");
    $("action-menu").classList.add("hidden");
    $("show-actions").setAttribute("aria-expanded", "false");
  }
  if (event.key === "ArrowDown" && !$("command-menu").classList.contains("hidden")) {
    const first = $("command-menu").querySelector(".command-option");
    if (first) { event.preventDefault(); first.focus(); }
  }
  if (event.key === "Enter" && !event.shiftKey && !event.altKey && !event.isComposing && event.keyCode !== 229
      && ($("send-shortcut").value === "enter" || event.ctrlKey || event.metaKey)) {
    event.preventDefault();
    $("composer-form").requestSubmit();
  }
});
async function signOut() {
  choseSessionFilter = false;
  clearAttachmentDrafts();
  try { await disableNotifications(false); } catch { /* Revoking the paired device remains authoritative. */ }
  closeEventStream();
  safeStore.remove(tokenKey());
  safeStore.remove(pendingKey());
  safeStore.remove(selectedThreadKey());
  state.token = null; disconnectMachines(); $("workspace-editor").close();
  resetActivity();
  $("monitor").close();
  state.pending = null;
  state.threadId = null;
  state.threadStatus = null;
  resetTranscriptObservation();
  state.threadError = null;
  state.retryStatus = null;
  state.imageRecovery = null;
  state.rewindingImage = false;
  state.desktopReachable = null;
  clearThreadSettings();
  state.contextPaths = [];
  state.uploads = [];
  state.projectFolderEntries = null;
  state.directoryRequest += 1;
  state.projectDirectory = "";
  state.previewRequest += 1;
  $("context-files").classList.remove("file-reading");
  state.projectFiles = [];
  state.projectSearchMatches = [];
  state.projectSearchTruncated = false;
  state.changes = null;
  state.previewPath = null;
  state.previewContent = "";
  state.diffContent = "";
  renderAttachmentStrip();
  closeCodeReview();
  closeContextPanel();
  requireManualGatewayVerification();
  document.body.classList.remove("thread-open", "mobile-sessions", "mobile-connections", "mobile-settings", "no-session");
  hideWorkspaceHome();
  document.body.classList.add("pairing");
  $("show-sessions").inert = true;
  closeAgentPicker();
  $("pair-panel").classList.remove("hidden");
  $("sessions-panel").classList.add("hidden");
  $("settings-panel").classList.add("hidden");
  resetImages();
  $("transcript-entries").replaceChildren();
  $("activity").classList.add("hidden");
  renderAgentHealth();
  $("prompt").disabled = true;
  delivery("");
  renderThreadSettings();
  connection("Signed out");
  notice("Signed out on this device. Revoke its paired-device record from desktop Zed if this device should not connect again.");
}
$("sign-out").addEventListener("click", signOut);
$("enable-notifications").addEventListener("click", enableNotifications);
$("test-notifications").addEventListener("click", testNotifications);
$("native-settings-form").addEventListener("submit", saveThreadSettings);
$("rename-session").addEventListener("click", () => renameSelectedSession().catch((error) => notice(error.message)));
$("unexpose-session").addEventListener("click", () => unexposeSelectedSession().catch((error) => notice(error.message)));
function selectSettingsCategory(name, focus = false) {
  for (const tab of document.querySelectorAll("[data-settings-tab]")) {
    const active = tab.dataset.settingsTab === name;
    tab.setAttribute("aria-selected", String(active));
    tab.tabIndex = active ? 0 : -1;
    $(tab.getAttribute("aria-controls")).classList.toggle("hidden", !active);
    if (active && focus) tab.focus();
  }
  document.querySelector(".settings-content").scrollTop = 0;
}
const settingsNavigation = document.querySelector(".settings-navigation");
settingsNavigation.addEventListener("click", event => {
  const tab = event.target.closest("[data-settings-tab]");
  if (tab) selectSettingsCategory(tab.dataset.settingsTab);
});
settingsNavigation.addEventListener("keydown", event => {
  const keys = ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End"];
  if (!keys.includes(event.key)) return;
  const tabs = [...settingsNavigation.querySelectorAll("[data-settings-tab]")];
  const index = tabs.indexOf(document.activeElement);
  if (index < 0) return;
  event.preventDefault();
  const step = event.key === "ArrowLeft" || event.key === "ArrowUp" ? -1 : 1;
  const next = event.key === "Home" ? 0 : event.key === "End" ? tabs.length - 1 : (index + step + tabs.length) % tabs.length;
  selectSettingsCategory(tabs[next].dataset.settingsTab, true);
});
let settingsReturnToChat = false;
let settingsTrigger = "composer-settings";
$("chat-find").onclick = () => {
  $("chat-find").focus({ preventScroll: true });
  openMessageSearch();
};
$("chat-terminal").onclick = () => openContextPanel("terminal", "chat-terminal");
$("chat-tools").onclick = () => {
  if ($("context-panel").classList.contains("hidden")) openContextPanel("files", "chat-tools");
  else closeContextPanel();
};
$("chat-link").onclick = () => {
  closeComposerTools();
  showMobileView("settings");
  settingsReturnToChat = true;
  settingsTrigger = "chat-link";
  $("settings-back").textContent = "Back to chat";
  selectSettingsCategory("connection",true);
};
$("quick-settings").addEventListener("click", () => {
  closeComposerTools();
  showMobileView("settings");
  settingsReturnToChat = true;
  settingsTrigger = "quick-settings";
  $("settings-back").textContent = "Back to chat";
  $("settings-back").focus({preventScroll: true});
});
$("composer-settings").addEventListener("click", openAgentPicker);
$("agent-picker-settings").addEventListener("click", () => {
  closeAgentPicker();
  $("open-settings").click();
  settingsReturnToChat = true;
  $("settings-back").textContent = "Back to chat";
});
$("open-settings").addEventListener("click", () => {
  showMobileView("settings");
  $("settings-tab-session").focus({ preventScroll: true });
});
$("settings-back").addEventListener("click", () => {
  if (settingsTrigger === "home-open") {
    showMobileView("sessions");
    showWorkspaceHome();
    return;
  }
  const returnToChat = settingsReturnToChat && state.threadId;
  const trigger = settingsTrigger;
  showMobileView("sessions");
  if (returnToChat) {
    document.body.classList.remove("mobile-sessions");
    updateSidebarToggle();
    $(trigger).focus({ preventScroll: true });
  } else if (!matchMedia("(max-width: 760px)").matches) {
    $("open-settings").focus({ preventScroll: true });
  } else {
    $("tab-sessions").focus({ preventScroll: true });
  }
});
$("composer-form").addEventListener("submit", sendPrompt);
$("thread-state").addEventListener("click", () => {
  if (state.threadStatus && state.threadStatus !== "Idle") focusLiveActivity();
});
$("rewind-image").addEventListener("click", rewindImage);
$("activity-toggle").addEventListener("click", () => {
  state.activityCollapsed = !state.activityCollapsed;
  $("activity").classList.toggle("collapsed", state.activityCollapsed);
  $("activity-toggle").textContent = state.activityCollapsed ? "View" : "Close";
  $("activity-toggle").setAttribute("aria-expanded", String(!state.activityCollapsed));
});
$("retry").addEventListener("click", sendPending);
$("clear-pending").addEventListener("click", () => {
  clearPending();
  notice("You can send again. If the previous message appears in Zed, avoid sending it a second time.");
});
setInterval(poll, 750);
window.addEventListener("hashchange", () => loadGateway());
function resumeLiveUpdates() {
  if (!state.token || document.visibilityState === "hidden") return;
  if (!state.instanceId) {
    connect();
    return;
  }
  if (state.threadId) {
    startEventStream();
    refreshSnapshot().catch((error) => notice(error.message));
  }
  poll();
}
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "hidden") closeEventStream("paused");
  else {
    resumeLiveUpdates();
    if (state.token && state.notificationConfig?.last_test === "scheduled") {
      refreshNotifications().catch(() => renderNotificationState("unavailable"));
    }
  }
});
window.addEventListener("pageshow", resumeLiveUpdates);
window.addEventListener("focus", resumeLiveUpdates);
window.addEventListener("online", () => {
  renderConnectionHealth();
  resumeLiveUpdates();
});
window.addEventListener("offline", () => {
  state.gatewayReachable = false;
  renderThreadSettings();
  renderMonitor();
  if (state.threadId) state.streamState = "reconnecting";
  renderConnectionHealth();
  updateComposerAction();
});

function showMobileView(view) {
  closeContextPanel();
  settingsReturnToChat = false;
  settingsTrigger = "composer-settings";
  $("settings-back").textContent = "Back to chats";
  const settings = view === "settings";
  document.body.classList.remove("mobile-connections");
  document.body.classList.toggle("mobile-settings", settings);
  document.body.classList.toggle("mobile-sessions", !settings);
  $("settings-panel").classList.toggle("hidden", !settings);
  $("sessions-panel").classList.toggle("hidden", settings);
  for (const button of document.querySelectorAll("[data-mobile-view]")) {
    if (button.dataset.mobileView === view) button.setAttribute("aria-current", "page");
    else button.removeAttribute("aria-current");
  }
  if (settings) {
    selectSettingsCategory("session");
    loadThreadSettings().catch((error) => notice(error.message));
  }
  updateSidebarToggle();
}
for (const button of document.querySelectorAll("[data-mobile-view]")) {
  button.addEventListener("click", () => showMobileView(button.dataset.mobileView));
}

let installPrompt = null;
window.addEventListener("beforeinstallprompt", (event) => {
  event.preventDefault();
  installPrompt = event;
  $("install-app").classList.remove("hidden");
  $("install-help").textContent = "Install ZedLink as a standalone home-screen app.";
});
$("install-app").addEventListener("click", async () => {
  if (!installPrompt) return;
  await installPrompt.prompt();
  installPrompt = null;
  $("install-app").classList.add("hidden");
});
window.addEventListener("appinstalled", () => {
  $("install-app").classList.add("hidden");
  $("install-help").textContent = "ZedLink is installed on this device.";
});
function showInstallHelp() {
  const agent = navigator.userAgent || "";
  if (/Firefox\//.test(agent) && !/Android/i.test(agent)) {
    $("install-help").textContent = "Firefox desktop does not install this PWA. Bookmark or pin this secure page; all ZedLink features still work.";
  } else if (/iPhone|iPad/i.test(agent)) {
    $("install-help").textContent = "In Safari, open Share and choose Add to Home Screen.";
  } else if (/Android/i.test(agent)) {
    $("install-help").textContent = "Open the browser menu and choose Install app or Add to Home screen.";
  } else {
    $("install-help").textContent = "Chrome and Edge can install ZedLink from the address bar. You can also bookmark this page.";
  }
}
if ("serviceWorker" in navigator) {
  window.addEventListener("load", () => navigator.serviceWorker.register("/service-worker.js")
    .catch(() => { /* HTTPS app remains usable without offline shell caching. */ }));
}

function linkEmblem() {
  const emblem = $("show-sessions").querySelector("svg").cloneNode(true);
  emblem.classList.add("turn-emblem");
  return emblem;
}
document.querySelector(".empty-session .empty-icon").replaceWith(linkEmblem());
$("ui-build").textContent = UI_BUILD;
$("device-name").value = browserDeviceName();
showInstallHelp();
window.addEventListener("resize", () => {
  updateSidebarToggle();
  renderConnectionHealth();
});
function appViewportHeight(viewport, standalone, keyboardOpen, fullHeight) {
  const visibleBottom = viewport?.height > 0
    ? viewport.height + Math.max(0, viewport.offsetTop || 0) : fullHeight;
  if (standalone && !keyboardOpen) return fullHeight;
  return Math.min(fullHeight, visibleBottom);
}
function syncVisualViewport(viewport = window.visualViewport) {
  document.documentElement.classList.toggle("ios-home-screen", navigator.standalone === true);
  // screen.height includes space the OS may not allocate to the web app.
  // Measure CSS's dynamic viewport independently of body sizing: installed Safari
  // can report an innerHeight shorter than its allocated viewport.
  const standalone = matchMedia("(display-mode: standalone)").matches || navigator.standalone === true;
  let viewportProbe = document.getElementById("app-viewport-probe");
  if (!viewportProbe) {
    viewportProbe = document.createElement("div");
    viewportProbe.id = "app-viewport-probe";
    viewportProbe.setAttribute("aria-hidden", "true");
    viewportProbe.style.cssText = "position:fixed;top:0;left:0;width:0;height:100dvh;visibility:hidden;pointer-events:none";
    document.documentElement.append(viewportProbe);
  }
  const fullHeight = viewportProbe.getBoundingClientRect().height || window.innerHeight || document.documentElement.clientHeight;
  const active = document.activeElement;
  const acceptsKeyboard = active?.matches?.("input:not([type=button]):not([type=checkbox]):not([type=radio]), textarea, [contenteditable=true]") === true;
  const keyboardOpen = acceptsKeyboard && viewport && viewport.height < fullHeight - 120;
  const height = appViewportHeight(viewport, standalone, keyboardOpen, fullHeight);
  // WebKit can briefly report a zero viewport during a tab/PWA transition.
  // Keep the last usable height instead of collapsing the entire mobile app.
  if (Number.isFinite(height) && height >= 100) {
    document.documentElement.style.setProperty("--app-height", `${Math.round(height)}px`);
    document.documentElement.classList.toggle("compact-viewport", height <= 480);
  }
}
syncVisualViewport();
window.addEventListener("pageshow", () => requestAnimationFrame(() => syncVisualViewport()));
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") requestAnimationFrame(() => syncVisualViewport());
});
window.visualViewport?.addEventListener("resize", () => syncVisualViewport());
window.visualViewport?.addEventListener("scroll", () => syncVisualViewport());
window.addEventListener("orientationchange", () => syncVisualViewport());
window.addEventListener("resize", () => syncVisualViewport());
function layoutReport() {
  const round = value => Math.round(value * 100) / 100;
  const rect = selector => {
    const element = document.querySelector(selector);
    if (!element || !element.getClientRects().length) return null;
    const bounds = element.getBoundingClientRect();
    return { top: round(bounds.top), bottom: round(bounds.bottom), height: round(bounds.height),
      width: round(bounds.width), scrollHeight: element.scrollHeight, scrollTop: round(element.scrollTop) };
  };
  const insetProbe = document.createElement("div");
  insetProbe.style.cssText = "position:fixed;visibility:hidden;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)";
  document.body.append(insetProbe);
  const style = getComputedStyle(insetProbe);
  const safeArea = { top: style.paddingTop, right: style.paddingRight, bottom: style.paddingBottom, left: style.paddingLeft };
  insetProbe.remove();
  const viewport = window.visualViewport;
  // Deliberate allowlist: no URLs, storage, credentials, session text or identity.
  return JSON.stringify({ build: UI_BUILD,
    standalone: matchMedia("(display-mode: standalone)").matches || navigator.standalone === true,
    viewportFit: document.querySelector('meta[name="viewport"]').content,
    statusBar: document.querySelector('meta[name="apple-mobile-web-app-status-bar-style"]').content,
    screen: { width: screen.width, height: screen.height },
    inner: { width: innerWidth, height: innerHeight },
    client: { width: document.documentElement.clientWidth, height: document.documentElement.clientHeight },
    visual: viewport ? { height: round(viewport.height), width: round(viewport.width), offsetTop: round(viewport.offsetTop), scale: viewport.scale } : null,
    appHeight: document.documentElement.style.getPropertyValue("--app-height"), safeArea,
    headerPaddingTop: getComputedStyle(document.querySelector(".topbar")).paddingTop,
    bounds: { body: rect("body"), header: rect(".topbar"), brand: rect(".brand"), layout: rect(".layout"),
      sidebar: rect(".sidebar"), tabs: rect(".mobile-tabs"), conversationHeader: rect(".conversation-toolbar"),
      pairButton: rect("#pair-button"), viewportProbe: rect("#app-viewport-probe") }
  }, null, 2);
}
document.querySelectorAll(".layout-report").forEach(button => button.addEventListener("click", () => {
  const output = button.parentElement.querySelector(".layout-report-output");
  output.value = layoutReport();
  output.classList.remove("hidden");
  output.focus();
  output.select();
}));
window.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && !$("code-review").classList.contains("hidden")) closeCodeReview();
});
updateSidebarToggle();
// Each tab authenticates its own gateway. The port carries counts only, never
// bearer credentials, project names, session IDs or instructions to act.
const machineTabs = new Map();
let sharingCounts = null;
const requestedMonitor = new URLSearchParams(location.search).get("monitor");
function machineOrigin(input) {
  try {
    const url = new URL(input);
    if (url.protocol !== "https:" || url.username || url.password || url.pathname !== "/" ||
        url.search || url.hash || url.origin === location.origin) return null;
    return url.origin;
  } catch { return null; }
}
function redrawMachines() {
  if (state.token && !$("workspace-home").hidden) renderMonitor();
}
function removeMachine(origin) {
  const entry = machineTabs.get(origin);
  entry?.port?.postMessage("stop");
  entry?.port?.close();
  machineTabs.delete(origin);
  redrawMachines();
}
function stopSharingCounts() {
  if (!sharingCounts) return;
  clearInterval(sharingCounts.timer);
  sharingCounts.port.postMessage("stop");
  sharingCounts.port.close();
  sharingCounts = null;
  $("stop-machine-share").hidden = true;
}
function disconnectMachines() {
  state.host = null;
  stopSharingCounts();
  for (const origin of [...machineTabs.keys()]) removeMachine(origin);
}
function addMachine(input) {
  const origin = machineOrigin(input);
  if (!origin) return "Enter another gateway’s trusted HTTPS origin without a path or pairing code.";
  if (machineTabs.size >= 12 && !machineTabs.has(origin)) return "Remove a machine first.";
  const tab = window.open(origin + "/?monitor=" + encodeURIComponent(location.origin), "_blank");
  if (!tab) return "Allow this gateway to open the second tab.";
  removeMachine(origin);
  machineTabs.set(origin, {tab, status:"Confirm in the other tab"});
  redrawMachines();
  return "";
}
window.addEventListener("message", event => {
  if (event.data !== "zedlink-counts-offer" || !state.token || event.ports.length !== 1) return;
  const entry = machineTabs.get(event.origin);
  if (!entry || event.source !== entry.tab || entry.port) return;
  const port = entry.port = event.ports[0];
  port.onmessage = ({data}) => {
    if (data === "stop") { removeMachine(event.origin); return; }
    if (data === "offline") entry.status = "Unavailable";
    else if (Array.isArray(data) && data.length === 3 && data.every(n=>Number.isSafeInteger(n) && n>=0 && n<=100000)) {
      entry.status = data[0] + " online · " + data[1] + " running · " + data[2] + " need attention";
    } else return;
    entry.checked = Date.now();
    redrawMachines();
  };
  port.postMessage("accepted");
});
setInterval(() => {
  for (const [origin, entry] of machineTabs) {
    if (entry.tab.closed) removeMachine(origin);
    else if (entry.checked && Date.now()-entry.checked > 30000) {
      entry.checked = 0;
      entry.status = "Stale · Open tab to refresh";
      redrawMachines();
    }
  }
}, 5000);
window.addEventListener("pagehide", disconnectMachines);
let offeredMonitor = false;
function offerMachineCounts() {
  if (offeredMonitor || !window.opener || !state.token || !requestedMonitor ||
      machineOrigin(requestedMonitor) !== requestedMonitor || location.protocol !== "https:") return;
  offeredMonitor = true;
  const recipient = window.opener;
  window.opener = null;
  const dialog = $("machine-share");
  $("machine-recipient").textContent = requestedMonitor;
  $("machine-decline").onclick = () => dialog.close("deny");
  $("machine-allow").onclick = () => dialog.close("allow");
  dialog.onclose = () => {
    if (dialog.returnValue !== "allow" || recipient.closed || !state.token) return;
    const {port1:port, port2} = new MessageChannel();
    const share = {port, busy:false, token:state.token, timer:null};
    sharingCounts = share;
    const publish = async () => {
      if (sharingCounts !== share) return;
      if (recipient.closed || share.token !== state.token) { stopSharingCounts(); return; }
      if (share.busy) return;
      share.busy = true;
      try {
        const registry = await rpc("instance.list", {include_sessions:true});
        if (sharingCounts !== share || share.token !== state.token) return;
        const live = registry.targets.filter(t=>t.available && !t.stale);
        if (live.some(t=>!Array.isArray(t.threads))) throw new Error("Incomplete overview");
        const sessions = live.flatMap(t=>t.threads.map(sessionActivity));
        port.postMessage([live.length, sessions.filter(s=>s.running).length, sessions.filter(s=>s.attention).length]);
      } catch { if (sharingCounts === share) port.postMessage("offline"); }
      finally { share.busy = false; }
    };
    port.onmessage = ({data}) => {
      if (sharingCounts !== share) return;
      if (data === "stop") stopSharingCounts();
      else if (data === "accepted" && !share.timer) {
        share.timer = setInterval(publish, 10000);
        void publish();
      }
    };
    $("stop-machine-share").hidden = false;
    $("stop-machine-share").onclick = stopSharingCounts;
    recipient.postMessage("zedlink-counts-offer", requestedMonitor, [port2]);
  };
  dialog.showModal();
}
const landingParameters = new URLSearchParams(location.search);
let firstLanding = !["thread","event","target"].some(key=>landingParameters.has(key))
  && landingParameters.get("view") !== "chat";
try { if (sessionStorage.getItem("zedlink.openChat") === "1") firstLanding = false; } catch {}

function hideWorkspaceHome() {
  if ($("workspace-home").hidden) return;
  $("workspace-home").hidden = true;
  for (const node of document.querySelectorAll("body > .topbar,body > main,body > .mobile-tabs,body > .skip")) node.inert = false;
  window.ZedLinkHome?.render(null);
}
function showWorkspaceHome() {
  if (!state.token || !window.ZedLinkHome || document.body.classList.contains("pairing")) return;
  closeContextPanel();
  closeComposerTools();
  closeAgentPicker();
  for (const node of document.querySelectorAll("body > .topbar,body > main,body > .mobile-tabs,body > .skip")) node.inert = true;
  const home = $("workspace-home");
  home.hidden = false;
  renderMonitor();
  home.scrollTop = 0;
  home.focus({preventScroll:true});
  try { sessionStorage.removeItem("zedlink.openChat"); } catch {}
}
function enterChats() {
  hideWorkspaceHome();
  showMobileView("sessions");
  try { sessionStorage.setItem("zedlink.openChat","1"); } catch {}
}
function openHomeAction(action) {
  enterChats();
  if (["settings","connection","alerts"].includes(action)) {
    showMobileView("settings");
    settingsTrigger = "home-open";
    $("settings-back").textContent = "Back home";
    selectSettingsCategory(action === "alerts" ? "notifications" : action === "settings" ? "session" : "connection", true);
  } else if (action === "inbox") {
    $("open-monitor").click();
    if (!$("activity-open").hidden) toggleActivity(true);
  } else if (action === "new") {
    if (document.body.classList.contains("sidebar-collapsed")) $("show-sessions").click();
    $("new-session").click();
  } else if (state.threadId) {
    openSessionFromHistory(state.threadId);
    if (["files","changes","terminal"].includes(action)) openContextPanel(action);
  }
}
function desktopIdentity(target) {
  if (!target?.available || target.stale) return "";
  const system = new Map([["linux", "Linux"], ["windows", "Windows"], ["macos", "macOS"], ["freebsd", "FreeBSD"]]).get(target.desktop_os);
  const name = typeof target.desktop_name === "string" ? target.desktop_name.slice(0, 64) : "";
  if (!system && !name) return "";
  return [name, system, target.remote_workspace ? "Remote project" : ""].filter(Boolean).join(" · ");
}
function renderWorkspaceHome(projects) {
  const rows = [];
  const ordered = rankedWorkspaces().map(target => {
    const {current, available, sessions} = projects.find(item=>item.target.target_id===target.target_id);
    for (const {thread,activity} of sessions) {
      const agent = normalizeAgent(thread.agent);
      rows.push({
        id:thread.thread_id, project:target.target_id, workspace:target.label,
        title: thread.title || "Untitled Agent thread", agent:agent.name, image:agentImage(agent),
        label:activity.label, current:currentSession(thread), running:!!activity.running, attention:!!activity.attention,
        open:()=>{
          enterChats();
          if (current) openSessionFromHistory(thread.thread_id);
          else switchProjectSession({...target,thread_id:thread.thread_id});
        }
      });
    }
    return {id:target.target_id, name:target.label, online:!!available, favorite:target.favorite, selected:current,
      choose:()=>{
        enterChats();
        $("target-select").value = target.target_id;
        $("target-select").dispatchEvent(new Event("change"));
      }};
  });
  const score = row => row.attention ? 0 : row.running ? 1 : row.current ? 2 : 3;
  const selected = ordered.find(item=>item.selected);
  const host = state.host;
  const wake = host?.wake;
  window.ZedLinkHome.render({
    light:document.body.dataset.readingTheme === "paper", toggleTheme:toggleGatewayTheme,
    resources:[desktopIdentity(state.targets.find(target => target.target_id === selected?.id)),
      Number.isFinite(host?.memory_percent) ? host.memory_percent + "% memory used" : "",
      Number.isFinite(host?.load_1m) ? "1 min load " + host.load_1m : ""].filter(Boolean).join(" · "),
    catalog:state.readOnly ? [] : (host?.catalog || []).map(item => ({...item, open:async () => {
      if (host !== state.host || !confirm("Open " + item.name + " on the desktop? Complete any sign-in or trust prompt there.")) return;
      try {
        const result = await rpc("desktop.open", {id:item.id});
        if (state.host?.catalog?.some(entry => entry.id === item.id)) {
          alert(result.outcome === "requested" ? "Open requested. Share a conversation from Zed when the workspace is ready." : "Open not confirmed. Check Zed before retrying.");
          await refreshOverview();
        }
      } catch (error) { alert(error.message); }
    }})),
    wake:wake && !state.readOnly ? {name:wake.name, send:async () => {
      if (!confirm("Send a Wake-on-LAN packet for " + wake.name + " from this gateway?")) return;
      try {
        await rpc("machine.wake", {id:wake.id});
        alert("Packet sent. Check the other machine to confirm startup.");
      } catch { alert("Wake unconfirmed. Check the machine before trying again. Requests are limited to one per minute."); }
    }} : undefined,
    machines:Array.from(machineTabs, ([origin, item])=>({
      origin, status:item.status, focus:()=>item.tab.focus(), remove:()=>removeMachine(origin)
    })), addMachine,
    projects:ordered, rows:rows.sort((a,b)=>score(a)-score(b)), name:selected?.name || state.projectLabel || "Projects",
    ready:!!selected?.online, readOnly:state.readOnly, canCreate:!$("new-session").disabled,
    canUseTools:!!selected?.online && !!state.threadId, terminal:state.capabilities.includes("terminal.list"),
    files:state.capabilities.includes("project.files"), changes:state.capabilities.includes("changes.snapshot"),
    webPush:!!state.notificationConfig?.enabled && !["failed","expired"].includes(state.notificationConfig.last_test), demo:document.title.includes("Mock Preview"), action:openHomeAction
  });
}
$("home-open").onclick = showWorkspaceHome;
$("workspace-home").onkeydown = event => {
  if (event.key === "Escape" && !event.target.matches("input")) openHomeAction("chat");
};
loadGateway();

$("file-preview-back").addEventListener("click", () => {
  state.previewRequest += 1;
  $("context-files").classList.remove("file-reading");
  $("file-preview").classList.add("hidden");
  $("file-search").focus();
});

function terminalRecoveryKey() { return `zedlink.terminal.${state.gatewayId}.${state.targetId}.${state.instanceId}.${state.epoch}.${state.threadId}`; }
function promptDraftKey(id = state.threadId) { return `zedlink.draft.${state.gatewayId}.${state.targetId}.${id}`; }
let terminalWrap = safeStore.read("zedlink.terminalWrap") === null ? matchMedia("(max-width: 760px)").matches : safeStore.read("zedlink.terminalWrap") === "true";
function renderTerminalWrap() {
  $("terminal-output").classList.toggle("wrap-output", terminalWrap);
  $("terminal-wrap").setAttribute("aria-pressed", String(terminalWrap));
  $("terminal-wrap").textContent = terminalWrap ? "Keep original columns" : "Wrap output";
}
renderTerminalWrap();
$("terminal-wrap").addEventListener("click", () => {
  terminalWrap = !terminalWrap;
  safeStore.write("zedlink.terminalWrap", String(terminalWrap));
  renderTerminalWrap();
  document.querySelector(".terminal-tools").open = false;
});
$("terminal-recover").addEventListener("click", async () => {
  document.querySelector(".terminal-tools").open = false;
  const scope = [state.gatewayId, state.targetId, state.threadId];
  await connect();
  if (scope.every((value, index) => value === [state.gatewayId, state.targetId, state.threadId][index])) {
    openContextPanel("terminal");
    notice("Session refreshed. No terminal commands were resent.");
  }
});
let clipboardScope = null;
$("terminal-clipboard").addEventListener("click", () => {
  document.querySelector(".terminal-tools").open = false;
  clipboardScope = JSON.stringify(baseThreadParams());
  $("clipboard-text").value = "";
  $("clipboard-status").textContent = state.capabilities.includes("clipboard.read") ? "" : "Enable Remote Clipboard in desktop ZedLink settings for desktop transfers.";
  $("clipboard-dialog").showModal();
});
function closeClipboard() { $("clipboard-dialog").close(); $("clipboard-text").value = ""; clipboardScope = null; }
$("clipboard-close").addEventListener("click", closeClipboard);
$("clipboard-dialog").addEventListener("cancel", closeClipboard);
async function clipboardAction(action) {
  if (action === "read" || action === "write") await refreshCapabilities();
  if (clipboardScope !== JSON.stringify(baseThreadParams())) throw new Error("Session changed. Close and reopen the clipboard.");
  const input = $("clipboard-text");
  if (action === "read") {
    if (!state.capabilities.includes("clipboard.read")) throw new Error("Enable Remote Clipboard in desktop ZedLink settings.");
    const result = await rpc("clipboard.read", baseThreadParams());
    if (clipboardScope !== JSON.stringify(baseThreadParams())) return;
    if (typeof result.text !== "string" || new TextEncoder().encode(result.text).length > 65536) throw new Error("Invalid clipboard response.");
    input.value = result.text;
  } else if (action === "write") {
    if (!state.capabilities.includes("clipboard.write")) throw new Error("Enable Remote Clipboard in desktop ZedLink settings.");
    await rpc("clipboard.write", { ...baseThreadParams(), text: input.value }, crypto.randomUUID());
  } else if (action === "phone-paste") {
    const text = await navigator.clipboard.readText();
    if (clipboardScope !== JSON.stringify(baseThreadParams())) return;
    if (new TextEncoder().encode(text).length > 65536) throw new Error("Clipboard exceeds 64 KiB.");
    input.value = text;
  } else if (action === "phone-copy") {
    await navigator.clipboard.writeText(input.value);
  } else if (action === "prompt") {
    if (!state.threadId || input.value.length > 3000) throw new Error("Select a session and use up to 3000 characters for the prompt.");
    $("prompt").value = input.value;
    $("prompt").dispatchEvent(new Event("input", { bubbles: true }));
    closeClipboard();
    $("prompt").focus();
    return;
  } else {
    if (!state.capabilities.includes("terminal.input")) throw new Error("Terminal input is disabled.");
    if (new TextEncoder().encode(input.value).length > 16384 || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(input.value)) throw new Error("Paste plain text up to 16 KiB without terminal control characters.");
    setTerminalInputMode(false);
    $("terminal-input").value = input.value;
    $("terminal-input").dispatchEvent(new Event("input", { bubbles: true }));
    closeClipboard();
    $("terminal-input").focus();
    return;
  }
  $("clipboard-status").textContent = action === "write" ? "Desktop clipboard updated." : "Ready. Review the text before transferring.";
}
for (const action of ["read", "write", "phone-paste", "phone-copy", "terminal", "prompt"]) {
  $(`clipboard-${action}`).addEventListener("click", () => clipboardAction(action).catch((error) => $("clipboard-status").textContent = error.message));
}
let speech = null;
function dictationStatus(message) {
  $("dictation-status").textContent = message;
  $("dictation-status").classList.toggle("hidden", !message);
  notice(message);
}
function renderDictationState(listening) {
  $("dictate-prompt").setAttribute("aria-pressed", String(listening));
  $("dictate-prompt").setAttribute("aria-label", listening ? "Stop dictation" : "Dictate message");
  $("dictate-prompt").title = listening ? "Stop dictation" : "Dictate message";
  $("terminal-dictate").textContent = listening ? "Stop dictation" : "Dictate input";
  document.querySelector(".terminal-tools").classList.toggle("listening", listening);
}
// Cancellation is reserved for leaving a session. User Stop must allow final results.
function stopDictation() {
  if (speech) { const active = speech; speech = null; active.abort(); }
  renderDictationState(false);
  $("dictation-status").classList.add("hidden");
}
function dictateInto(id) {
  if (speech) {
    try { speech.stop(); dictationStatus("Finishing dictation…"); }
    catch (error) { stopDictation(); dictationStatus(error.message); }
    return;
  }
  const input = $(id);
  if (input.disabled || (id === "terminal-input" && !state.capabilities.includes("terminal.input"))) return;
  const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
  if (!Recognition) {
    input.focus();
    dictationStatus("Use the microphone on your phone keyboard. This browser does not support speech recognition.");
    return;
  }
  if (safeStore.read("zedlink.voiceConsent") !== "true") {
    if (!confirm("Your browser’s speech service may process audio online. Start dictation? Text stays in the draft until you send it.")) return;
    safeStore.write("zedlink.voiceConsent", "true");
  }
  if (id === "terminal-input" && terminalLiveInput) setTerminalInputMode(false);
  const scope = JSON.stringify(baseThreadParams());
  const initial = input.value;
  let lastApplied = initial;
  let receivedText = false;
  let failed = false;
  const recognizer = new Recognition();
  speech = recognizer;
  recognizer.lang = navigator.language || "en-US";
  recognizer.interimResults = true;
  recognizer.continuous = false;
  renderDictationState(true);
  recognizer.onresult = (event) => {
    if (speech !== recognizer) return;
    if (scope !== JSON.stringify(baseThreadParams()) || input.value !== lastApplied) {
      stopDictation();
      dictationStatus("Dictation stopped because the draft or session changed. Your edits were kept.");
      return;
    }
    // Safari result lists are array-like; do not assume they support iteration.
    const parts = [];
    let interim = false;
    for (let i = 0; i < event.results.length; i++) {
      const result = event.results[i];
      if (result[0]?.transcript) parts.push(result[0].transcript);
      if (!result.isFinal) interim = true;
    }
    const text = parts.join(" ").trim();
    if (!text) return;
    receivedText = true;
    lastApplied = `${initial}${initial ? " " : ""}${text}`.slice(0, input.maxLength > 0 ? input.maxLength : 16384);
    input.value = lastApplied;
    input.dispatchEvent(new Event("input", { bubbles: true }));
    dictationStatus(interim ? "Listening… Text is appearing in your draft." : "Text added. Review your draft before sending.");
  };
  recognizer.onerror = (event) => {
    if (speech !== recognizer) return;
    failed = true;
    const reasons = {
      "not-allowed": "Microphone or speech permission was denied.",
      "service-not-allowed": "Your browser’s speech service is unavailable.",
      "audio-capture": "The microphone could not be accessed.",
      "network": "Your browser’s speech service could not connect.",
      "no-speech": "No speech was detected.",
      "language-not-supported": "Your browser cannot transcribe this language."
    };
    dictationStatus(`${reasons[event.error] || "Speech recognition stopped."} Use your phone keyboard’s microphone instead. Any draft text was kept.`);
  };
  recognizer.onend = () => {
    if (speech !== recognizer) return;
    speech = null;
    renderDictationState(false);
    if (!failed) dictationStatus(receivedText ? "Dictation added to the draft. Review it before sending." : "No text returned. Try again or use your phone keyboard’s microphone.");
  };
  recognizer.onstart = () => { if (speech === recognizer) dictationStatus("Listening… Speak, then tap the microphone to finish."); };
  try { dictationStatus("Starting microphone…"); recognizer.start(); }
  catch (error) { stopDictation(); dictationStatus(error.message); }
}
$("dictate-prompt").addEventListener("click", () => dictateInto("prompt"));
$("terminal-dictate").addEventListener("click", () => { document.querySelector(".terminal-tools").open = false; dictateInto("terminal-input"); });
document.addEventListener("visibilitychange", () => { if (document.hidden) stopDictation(); });

$("terminal-input").addEventListener("input", () => {
  const input = $("terminal-input");
  if (!terminalLiveInput && input.dataset.draftKey) safeStore.write(input.dataset.draftKey, input.value);
});

$("action-recover").addEventListener("click", async () => { closeComposerTools(); await connect(); notice("Session refreshed. No commands or prompts were resent."); });
$("action-clipboard").addEventListener("click", () => { closeComposerTools(); $("terminal-clipboard").click(); });

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") document.querySelectorAll(".subagent[open]").forEach((reader) => { reader.open = false; reader.querySelector("summary").focus(); });
});

$("action-agent-history").addEventListener("click", () => {
  closeComposerTools();
  let dialog = $("subagent-archive");
  if (!dialog) { dialog = document.createElement("dialog"); dialog.id = "subagent-archive"; dialog.className = "clipboard-dialog"; document.body.append(dialog); }
  dialog.replaceChildren(); dialog.setAttribute("aria-label", "Agent history");
  const header = document.createElement("header"); const title = document.createElement("h2"); title.textContent = "Agent history";
  const close = document.createElement("button"); close.textContent = "×"; close.setAttribute("aria-label", "Close agent history"); close.onclick = () => dialog.close(); header.append(title, close); dialog.append(header);
  const scope = [targetScope(), state.instanceId, state.epoch, state.threadId].join("|");
  for (const agent of state.subagents) {
    const button = document.createElement("button"); button.className = "agent-history-row";
    button.textContent = `${agent.title || agent.label || "Agent"} · ${agent.status}`;
    button.onclick = () => {
      dialog.close();
      if (scope !== [targetScope(), state.instanceId, state.epoch, state.threadId].join("|")) return;
      const reader = [...$("subagents").querySelectorAll(".subagent")].find((row) => row.dataset.sessionId === agent.session_id);
      if (reader) { $("subagents").classList.remove("hidden"); reader.open = true; reader.querySelector("summary").focus(); }
    }; dialog.append(button);
  }
  if (!state.subagents.length) { const empty = document.createElement("p"); empty.textContent = "No parallel agents in this conversation yet."; dialog.append(empty); }
  dialog.showModal();
});

// Each page frame is single-use. A lost reply never triggers another form submission.
function openDesktopPage(url) {
  const dialog = $("desktop-page"), image = $("page-image"), actions = $("page-actions");
  const scope = searchIdentity();
  let objectURL;
  const current = () => dialog.open && scope === searchIdentity() && dialog.onclose === clear;
  function clear() {
    actions.replaceChildren();
    image.hidden = true;
    image.removeAttribute("src");
    if (objectURL) URL.revokeObjectURL(objectURL);
    $("page-status").textContent = "";
    $("page-refresh").onclick = dialog.onclose = null;
    delete dialog.dataset.scope;
  }
  dialog.dataset.scope = scope;
  dialog.onclose = clear;
  $("page-close").onclick = () => dialog.close();
  $("page-refresh").onclick = () => load();
  dialog.showModal();
  async function load(command = {}) {
    if (!current() || $("page-refresh").disabled) return;
    $("page-refresh").disabled = true;
    actions.replaceChildren();
    $("page-status").textContent = "Checking desktop…";
    try {
      const result = await rpc("page.preview", { ...baseThreadParams(), url, interactive:true, ...command });
      if (!current()) return;
      if (result.mime_type !== "image/jpeg" || !result.data || result.data.length > 1000000) throw new Error();
      const bytes = Uint8Array.from(atob(result.data), c => c.charCodeAt(0));
      if (objectURL) URL.revokeObjectURL(objectURL);
      objectURL = URL.createObjectURL(new Blob([bytes], {type:"image/jpeg"}));
      image.src = objectURL;
      image.hidden = false;
      $("page-status").textContent = result.interactive
        ? new URL(url).host + result.path + " · Actions run on the desktop. Use test data only."
        : "Read-only · " + url;
      if (!result.interactive) return;
      const send = params => load({ frame:result.frame, ...params });
      function button(container, label, handler) {
        const b = document.createElement("button");
        b.type = "button";
        b.textContent = label;
        b.onclick = handler;
        container.append(b);
      }
      const nav = document.createElement("nav");
      actions.append(nav);
      for (const [label,action] of [["Back","back"],["Home","home"]]) button(nav,label,() => send({action}));
      for (const direction of [-1,1]) button(nav,direction < 0 ? "Up" : "Down",() => send({action:"scroll",direction}));
      result.controls.forEach(({kind,label,options},index) => {
        if (kind === "text" || kind === "select") {
          const row = document.createElement("div");
          const input = document.createElement(kind === "text" ? "input" : "select");
          input.setAttribute("aria-label",label);
          input.autocomplete = "off";
          if (kind === "text") { input.placeholder = label; input.maxLength = 1024; }
          else options.forEach(option => input.add(new Option(option)));
          row.append(input);
          button(row,"Set " + label,() => send(kind === "text" ? {action:kind,index,value:input.value} : {action:kind,index,option:input.selectedIndex}));
          actions.append(row);
        } else button(actions, label + (kind === "link" ? " →" : ""),() => send({action:"click",index}));
      });
    } catch (error) {
      if (current()) {
        image.hidden = true;
        $("page-status").textContent = command.action
          ? "Action unconfirmed. Refresh to check the page before trying again."
          : error.code === "PREVIEW_IN_USE" ? "Another device or session is using this preview."
          : "Share this exact address from the desktop using tools/share_localhost.py, then refresh.";
      }
    } finally {
      if (current()) $("page-refresh").disabled = false;
    }
  }
  $("page-refresh").disabled = false;
  load();
}
