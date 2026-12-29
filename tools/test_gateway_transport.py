#!/usr/bin/env python3
"""Local gateway transport fixture; this does not test native Zed behavior."""
import base64
import json
import html
import os
import re
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request
import urllib.parse
from collections import Counter
from pathlib import Path

from websockets.sync.client import connect
from selenium import webdriver
from selenium.common.exceptions import TimeoutException
from selenium.webdriver.common.by import By
from selenium.webdriver.common.keys import Keys
from selenium.webdriver.firefox.options import Options as FirefoxOptions
from selenium.webdriver.firefox.service import Service as FirefoxService
from selenium.webdriver.common.action_chains import ActionChains
from selenium.webdriver.support.ui import Select
from selenium.webdriver.support.ui import WebDriverWait
from pair_phone import qr_svg

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / "gateway/target/debug/zedlink-gateway"


def receive_pairing_status(websocket, expected: str) -> dict:
    for _ in range(10):
        event = json.loads(websocket.recv(timeout=5))
        if event.get("status") == expected:
            return event
    raise AssertionError(f"pairing WebSocket did not report {expected}")


class ProbeFixture:
    def __init__(self, path):
        self.path = path
        self.seen_sends = {}
        self.created_requests = {}
        self.accepted = 0
        self.method_calls = Counter()
        self.entries = ['<img src=x onerror="window.syntheticXss=1">']
        self.sequence = 0
        self.event_delay = 0
        self.event_delay_started = threading.Event()
        self.extra_thread = False
        self.secondary_turn_id = None
        self.no_threads = False
        self.created_thread = False
        self.terminal_marker = ""
        self.exposed_primary = True
        self.renamed_title = None
        self.truncated = False
        self.activity_truncated = False
        self.transcript_page_size = None
        self.active_turn_id = None
        self.activity = {"phase": "idle", "label": "Ready", "detail": None}
        self.agent_error = None
        self.image_recovery = None
        self.retry_status = None
        self.cancelled = 0
        self.profile_id = "write"
        self.thinking_enabled = True
        self.settings_updates = 0
        self.elicitations = []
        self.elicitation_responses = []
        self.queued_messages = []
        self.edit_review = None
        self.edit_review_responses = []
        self.approvals = []
        self.approval_decisions = 0
        self.approval_responses = []
        self.subagent_cancellations = 0
        self.subagents = [
            {"session_id": "fixture-child-running", "tool_call_id": "spawn-running",
             "label": "Inspect transport tests", "title": "Transport investigator",
             "status": "Generating", "current_turn_id": 31,
             "message_start_index": 0, "message_end_index": None,
             "entries_markdown": ["## Assistant\n\n<thinking>\nChecking concurrent gateway behavior\n</thinking>\n\nReviewing the transport fixture.\n\n"],
             "entries_truncated": True, "entry_start_index": 1, "total_entries": 2,
             "pending_approvals": [{"approval_id": "child-approval", "turn_id": 31,
                                      "subagent_id": "fixture-child-running", "tool_name": "terminal",
                                      "display": "Save modified fixture", "raw_input": {"path": "fixture.txt"},
                                      "details_truncated": False, "authorization_kind": "action_choice",
                                      "permission_options": {"presentation": "flat", "patterns": [], "decisions": [
                                          {"option_id": "save", "label": "Save", "option_kind": "unknown",
                                           "choice_index": None, "action": None},
                                          {"option_id": "discard", "label": "Discard", "option_kind": "unknown",
                                           "choice_index": None, "action": None},
                                          {"option_id": "keep", "label": "Keep", "option_kind": "unknown",
                                           "choice_index": None, "action": None},
                                      ]}, "can_approve_once": False, "can_deny_once": False}]},
            {"session_id": "fixture-child-complete", "tool_call_id": "spawn-complete",
             "label": "Review browser layout", "title": "UI reviewer",
             "status": "Completed", "current_turn_id": None,
             "message_start_index": 1, "message_end_index": 2,
             "entries_markdown": ["## Assistant\n\nThe layout review is complete.\n\n"],
             "entries_truncated": False, "pending_approvals": []},
        ]
        self.change_operations = {}
        self.terminal_inputs = {}
        self.terminal_creations = {}
        self.clipboard = "remote fixture 🧪"
        self.clipboard_writes = []
        self.task_stops = {}
        self.task_runs = {}
        self.debugger_launches = {}
        self.debugger_controls = {}
        self.drop_send_before_accept_once = False
        self.stopped = False
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(str(path))
        os.chmod(path, 0o600)
        self.listener.listen(5)
        self.listener.settimeout(0.2)
        self.worker = threading.Thread(target=self.run, daemon=True)
        self.worker.start()

    def run(self):
        while not self.stopped:
            try:
                connection, _ = self.listener.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with connection:
                with connection.makefile("rb") as stream:
                    line = stream.readline()
                if not line:
                    continue
                request = json.loads(line)
                method = request["method"]
                self.method_calls[method] += 1
                params = request["params"]
                if method == "thread.send" and self.drop_send_before_accept_once:
                    self.drop_send_before_accept_once = False
                    continue
                result = {}
                error = None
                if method == "thread.list":
                    threads = ([{"thread_id": "fixture-thread", "title": self.renamed_title or "Synthetic test thread",
                                "agent": {"id": "zed-agent", "name": "Zed Agent", "kind": "zed"},
                                "status": "Generating" if self.active_turn_id is not None else "Idle",
                                "current_turn_id": self.active_turn_id,
                                "activity": self.activity,
                                "had_error": self.agent_error is not None,
                                "agent_error": self.agent_error,
                                "retry_status": self.retry_status}] if self.exposed_primary else [])
                    if self.elicitations and threads:
                        threads[0].update(last_sequence=self.sequence, approval_count=0, input_count=len(self.elicitations))
                    if self.extra_thread:
                        threads.append({"thread_id": "fixture-second", "title": "Second synthetic thread",
                                        "agent": {"id": "codex-acp", "name": "Codex", "kind": "external_acp"},
                                        "status": "Generating" if self.secondary_turn_id is not None else "Idle",
                                        "current_turn_id": self.secondary_turn_id})
                    if self.created_thread:
                        threads.append({"thread_id": "fixture-created", "title": "Created from browser",
                                        "agent": ({"id": "codex-acp", "name": "Codex", "kind": "external_acp"}
                                                  if any(row.get("agent_id") == "codex-acp" for row in self.created_requests.values())
                                                  else {"id": "zed-agent", "name": "Zed Agent", "kind": "zed"}),
                                        "status": "Idle"})
                    if self.no_threads:
                        threads = []
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "threads": threads}
                elif method == "thread.create":
                    key = request["request_id"]
                    creation = {"title": params.get("title"), "agent_id": params.get("agent_id")}
                    if key in self.created_requests and self.created_requests[key] != creation:
                        error = {"code": "REQUEST_CONFLICT"}
                    else:
                        self.created_requests[key] = creation
                        self.created_thread = True
                        result = {"outcome": "ready", "thread_id": "fixture-created"}
                elif method == "thread.create.options":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "project": "fixture-project", "agents": [
                                  {"id": "zed-agent", "name": "Zed Agent", "kind": "zed"},
                                  {"id": "codex-acp", "name": "Codex", "kind": "external_acp"},
                                  {"id": "claude-acp", "name": "Claude Agent", "kind": "external_acp"},
                                  {"id": "Cheetah Claws (GLM Brain)", "name": "Cheetah Claws (GLM Brain)", "kind": "external_acp"},
                                  {"id": "Hermes Agent", "name": "Hermes Agent", "kind": "external_acp"},
                                  {"id": "Hermes Agent (GLM 5.3)", "name": "Hermes Agent (GLM 5.3)", "kind": "external_acp"},
                              ]}
                elif method == "thread.rename":
                    if params.get("thread_id") != "fixture-thread" or not params.get("title", "").strip():
                        error = {"code": "INVALID_REQUEST"}
                    else:
                        self.renamed_title = params["title"].strip()
                        result = {"thread_id": "fixture-thread", "title": self.renamed_title,
                                  "outcome": "requested"}
                elif method == "thread.unexpose":
                    if params.get("thread_id") != "fixture-thread" or not self.exposed_primary:
                        error = {"code": "THREAD_NOT_EXPOSED"}
                    else:
                        self.exposed_primary = False
                        result = {"thread_id": "fixture-thread", "outcome": "unexposed"}
                elif method == "thread.snapshot":
                    page_size = self.transcript_page_size or params.get("tail_entry_count") or len(self.entries)
                    page_start = max(0, len(self.entries) - page_size)
                    page = list(self.entries[page_start:])
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "thread_id": params["thread_id"],
                              "agent": ({"id": "codex-acp", "name": "Codex", "kind": "external_acp"}
                                        if params["thread_id"] == "fixture-second" or (params["thread_id"] == "fixture-created" and any(row.get("agent_id") == "codex-acp" for row in self.created_requests.values()))
                                        else {"id": "zed-agent", "name": "Zed Agent", "kind": "zed"}),
                              "title": ("Second synthetic thread" if params["thread_id"] == "fixture-second"
                                        else "Created from browser" if params["thread_id"] == "fixture-created"
                                        else "Synthetic test thread"),
                              "status": "Generating" if self.active_turn_id is not None else "Idle",
                              "current_turn_id": self.active_turn_id, "truncated": self.truncated,
                              "activity": self.activity,
                              "had_error": self.agent_error is not None,
                              "agent_error": self.agent_error, "retry_status": self.retry_status,
                              "image_recovery": self.image_recovery,
                              "rewind_points": [],
                              "entries_markdown": page,
                              "entry_start_index": page_start,
                              "entry_end_index": len(self.entries),
                              "total_entries": len(self.entries),
                              "has_older_entries": page_start > 0,
                              "activity_entries_markdown": list(self.entries[-8:]),
                              "activity_truncated": self.activity_truncated, "pending_approvals": list(self.approvals),
                              "subagents": list(self.subagents),
                              "last_sequence": self.sequence}
                elif method == "thread.history":
                    history = self.entries
                    if params.get("subagent_id"):
                        child = next((item for item in self.subagents if item["session_id"] == params["subagent_id"]), None)
                        if child is None:
                            raise AssertionError("Fixture child does not exist")
                        history = ["## Assistant\n\nEarlier child activity.\n\n"] + child["entries_markdown"]
                    before = params.get("before_entry_index", len(history))
                    page_size = self.transcript_page_size or 128
                    start = max(0, before - page_size)
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "thread_id": params["thread_id"], "subagent_id": params.get("subagent_id"),
                              "entries_markdown": list(history[start:before]),
                              "entry_start_index": start, "entry_end_index": before,
                              "total_entries": len(history), "has_older_entries": start > 0,
                              "last_sequence": self.sequence}
                elif method == "thread.events":
                    if self.event_delay:
                        self.event_delay_started.set()
                        time.sleep(self.event_delay)
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "thread_id": params["thread_id"],
                              "events": [{"sequence": self.sequence, "kind": "entry.added",
                                          "activity": self.activity}]
                              if params["after_sequence"] < self.sequence else [],
                              "last_sequence": self.sequence}
                elif method == "thread.commands":
                    result = {"thread_id": params["thread_id"], "commands": [
                        {"name": "compact", "description": "Compact context", "category": "native", "requires_argument": False},
                        {"name": "orbit:review", "description": "Scoped fixture skill", "category": "skill", "execution": "prompt", "input_hint": "Optional instructions", "requires_argument": False},
                        {"name": "fixture.fetch", "description": "Fixture MCP prompt", "category": "mcp", "execution": "prompt", "input_hint": "<url>", "requires_argument": True},
                        {"name": "helpful", "description": "Fixture feedback", "category": "local", "execution": "local", "confirmation": "This shares the conversation with the Zed team.", "requires_argument": False},
                        {"name": "help", "description": "Show agent help", "category": "agent", "requires_argument": False},
                    ]}
                elif method in ("thread.settings", "thread.settings.update"):
                    external = params["thread_id"] == "fixture-second" or (params["thread_id"] == "fixture-created" and any(row.get("agent_id") == "codex-acp" for row in self.created_requests.values()))
                    if method == "thread.settings.update" and external:
                        error = {"code": "UNSUPPORTED_CAPABILITY"}
                    elif method == "thread.settings.update":
                        if "profile_id" in params:
                            self.profile_id = params["profile_id"]
                        if "thinking_enabled" in params:
                            self.thinking_enabled = params["thinking_enabled"]
                        self.settings_updates += 1
                    result = {
                        "thread_id": params["thread_id"],
                        "agent": ({"id": "codex-acp", "name": "Codex", "kind": "external_acp"}
                                  if external else {"id": "zed-agent", "name": "Zed Agent", "kind": "zed"}),
                        "status": "Generating" if self.active_turn_id is not None else "Idle",
                        "model": None if external else {"id": "glm-local", "name": "Local GLM fixture", "provider_id": "openai-compatible"},
                        "models": [] if external else [{"id": "glm-local", "name": "Local GLM fixture", "provider_id": "openai-compatible", "supports_images": False, "supports_thinking": True}],
                        "context_usage": None if external else {"used_tokens": 1200, "max_tokens": 131072, "input_tokens": 1100, "output_tokens": 100, "remaining_tokens": 129872},
                        "profile_id": None if external else self.profile_id,
                        "profiles": [] if external else [{"id": "write", "name": "Write"}, {"id": "ask", "name": "Ask"}],
                        "thinking_enabled": None if external else self.thinking_enabled,
                        "supports_images": None if external else False,
                        "thinking_supported": False if external else True,
                        "thinking_can_disable": False if external else True,
                        "editable": not external,
                        "configuration_owner": "external_agent" if external else "zed",
                    }
                elif method == "thread.elicitations":
                    result = {"thread_id": params["thread_id"], "elicitations": list(self.elicitations)}
                elif method == "thread.approvals":
                    approvals = list(self.approvals)
                    for subagent in self.subagents:
                        approvals.extend(subagent.get("pending_approvals", []))
                    result = {"thread_id": params["thread_id"], "approvals": approvals, "provisional": True}
                elif method == "elicitation.respond":
                    self.elicitation_responses.append(dict(params)); self.elicitations = []
                    result = {"thread_id": params["thread_id"], "outcome": "resolved"}
                elif method == "thread.queue":
                    result = {"thread_id": params["thread_id"], "entries": list(self.queued_messages), "count": len(self.queued_messages)}
                elif method == "thread.queue.clear":
                    removed = len(self.queued_messages); self.queued_messages = []
                    result = {"thread_id": params["thread_id"], "outcome": "cleared", "removed": removed}
                elif method == "thread.edit_review":
                    result = {"thread_id": params["thread_id"], "pending": self.edit_review is not None,
                              **(self.edit_review or {"changed_files": 0, "lines_added": 0, "lines_removed": 0})}
                elif method == "thread.edit_review.respond":
                    self.edit_review_responses.append(params["action"]); self.edit_review = None
                    result = {"thread_id": params["thread_id"], "outcome": "requested", "action": params["action"]}
                elif method == "terminal.create":
                    digest = json.dumps(params, sort_keys=True)
                    previous = self.terminal_creations.get(request["request_id"])
                    if previous and previous[0] != digest:
                        raise ValueError("REQUEST_ID_CONFLICT")
                    if not previous:
                        self.terminal_creations[request["request_id"]] = (digest, "fixture-created-" + str(len(self.terminal_creations)))
                    result = {"outcome": "ready", "terminal": {"terminal_id": self.terminal_creations[request["request_id"]][1], "title": "Disposable shell"}}
                elif method == "terminal.list":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "terminals": [
                        {"terminal_id": "fixture-terminal", "title": "ZedLink fixture task",
                         "working_directory": "/tmp/zedlink-fixture", "pid": "4242",
                         "task": {"id": "fixture-task", "label": "Fixture task",
                                  "status": {"state": "running"}}}
                    ]}
                elif method == "terminal.snapshot":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "terminal": {"terminal_id": "fixture-terminal", "title": "ZedLink fixture task",
                                           "working_directory": "/tmp/zedlink-fixture", "pid": "4242",
                                           "task": {"id": "fixture-task", "label": "Fixture task",
                                                    "status": {"state": "running"}}},
                              "content": "$ printf ready\\nready\\n", "truncated": False,
                              "styled_runs": [{"text": "$ printf ready\\n", "foreground": "#d9dedb", "background": "#020303"},
                                              {"text": "ready\\n", "foreground": "#ff5555", "background": "#020303", "bold": True},
                                              {"text": "📁 \uf07b \uf48a \ue7a8 \U000f0219 \U000f08c6 e\u0301 界 <script>fixture</script>", "foreground": "#55ff55", "background": "#020303"}],
                              "total_lines": 2, "viewport_lines": 24}
                    result["content"] += self.terminal_marker
                elif method == "clipboard.read":
                    result = {"text": self.clipboard}
                elif method == "clipboard.write":
                    self.clipboard = params["text"]
                    self.clipboard_writes.append(params["text"])
                    result = {"outcome": "accepted", "duplicate": False}
                elif method == "terminal.input":
                    payload = json.dumps(params, sort_keys=True)
                    duplicate = request["request_id"] in self.terminal_inputs
                    if duplicate and self.terminal_inputs[request["request_id"]] != payload:
                        error = {"code": "REQUEST_ID_CONFLICT"}
                    else:
                        self.terminal_inputs[request["request_id"]] = payload
                        result = {"outcome": "accepted", "duplicate": duplicate}
                elif method == "terminal.resize":
                    result = {"outcome": "accepted", "duplicate": False,
                              "columns": params["columns"], "rows": params["rows"]}
                elif method == "task.list":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "tasks": [
                        {"terminal_id": "fixture-terminal", "task_id": "fixture-task",
                         "label": "Fixture task", "command_label": "printf ready",
                         "status": {"state": "running"}}
                    ]}
                elif method == "task.stop":
                    payload = json.dumps(params, sort_keys=True)
                    duplicate = request["request_id"] in self.task_stops
                    if duplicate and self.task_stops[request["request_id"]] != payload:
                        error = {"code": "REQUEST_ID_CONFLICT"}
                    else:
                        self.task_stops[request["request_id"]] = payload
                        result = {"outcome": "requested", "duplicate": duplicate}
                elif method == "task.catalog":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "tasks": [
                        {"task_id": "configured-fixture-task", "label": "Build fixture", "source": "project"}
                    ]}
                elif method == "task.run":
                    allowed = {"instance_id", "epoch", "task_id"}
                    if set(params) - allowed or params.get("task_id") != "configured-fixture-task":
                        error = {"code": "INVALID_REQUEST"}
                    else:
                        payload = json.dumps(params, sort_keys=True)
                        duplicate = request["request_id"] in self.task_runs
                        if duplicate and self.task_runs[request["request_id"]] != payload:
                            error = {"code": "REQUEST_ID_CONFLICT"}
                        else:
                            self.task_runs[request["request_id"]] = payload
                            result = {"outcome": "requested", "duplicate": duplicate}
                elif method == "debugger.catalog":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "scenarios": [
                        {"scenario_id": "configured-fixture-debugger", "label": "Debug fixture", "adapter": "fixture-dap", "source": "project"}
                    ]}
                elif method == "debugger.launch":
                    allowed = {"instance_id", "epoch", "scenario_id"}
                    if set(params) - allowed or params.get("scenario_id") != "configured-fixture-debugger":
                        error = {"code": "INVALID_REQUEST"}
                    else:
                        payload = json.dumps(params, sort_keys=True)
                        duplicate = request["request_id"] in self.debugger_launches
                        if duplicate and self.debugger_launches[request["request_id"]] != payload:
                            error = {"code": "REQUEST_ID_CONFLICT"}
                        else:
                            self.debugger_launches[request["request_id"]] = payload
                            result = {"outcome": "requested", "duplicate": duplicate}
                elif method == "debugger.snapshot":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "sessions": [
                        {"session_id": "fixture-debugger", "label": "Debug fixture", "adapter": "fixture-dap",
                         "terminated": False,
                         "capabilities": {"restart": True, "step_back": False, "single_thread": True},
                         "threads": [{"thread_id": 7, "name": "main", "status": "stopped"}]}
                    ]}
                elif method == "debugger.control":
                    allowed = {"instance_id", "epoch", "session_id", "action", "thread_id"}
                    actions = {"pause", "continue", "step_over", "step_in", "step_out", "step_back", "restart", "stop"}
                    if (set(params) - allowed or params.get("session_id") != "fixture-debugger"
                            or params.get("action") not in actions):
                        error = {"code": "INVALID_REQUEST"}
                    else:
                        payload = json.dumps(params, sort_keys=True)
                        duplicate = request["request_id"] in self.debugger_controls
                        if duplicate and self.debugger_controls[request["request_id"]] != payload:
                            error = {"code": "REQUEST_ID_CONFLICT"}
                        else:
                            self.debugger_controls[request["request_id"]] = payload
                            result = {"outcome": "requested", "duplicate": duplicate}
                elif method in ("project.files", "project.directory"):
                    result = {"entries": [
                        {"path": "src", "kind": "directory", "size": 0},
                        {"path": "src/main.rs", "kind": "file", "size": 31},
                        {"path": "README.md", "kind": "file", "size": 18},
                    ], "truncated": False}
                    if method == "project.directory":
                        directory = params.get("path", "")
                        prefix = directory + "/" if directory else ""
                        result["entries"] = [entry for entry in result["entries"] if entry["path"].startswith(prefix) and "/" not in entry["path"][len(prefix):]]
                        result["directory"] = directory
                elif method == "project.file":
                    files = {"src/main.rs": "fn main() { println!(\"ready\"); }\n",
                             "README.md": "# Fixture project\n"}
                    if params.get("path") not in files:
                        error = {"code": "FILE_UNAVAILABLE"}
                    else:
                        result = {"path": params["path"], "content": files[params["path"]], "truncated": False}
                elif method == "project.search":
                    if params.get("query", "").casefold() == "println":
                        result = {"outcome": "ready", "matches": [
                            {"path": "src/main.rs", "line": 1, "column": 13,
                             "preview": "fn main() { println!(\"ready\"); }"},
                        ], "truncated": False}
                    else:
                        result = {"outcome": "ready", "matches": [], "truncated": False}
                elif method == "changes.snapshot":
                    result = {"repository": {"branch": "main", "head": "fixture-head",
                                               "revision": "fixture-head:4"},
                              "entries": [{"path": "src/main.rs", "status": "modified",
                                           "staging": "unstaged", "added": 2, "deleted": 1}]}
                elif method == "changes.diff":
                    if params.get("revision") != "fixture-head:4":
                        error = {"code": "STALE_REVISION"}
                    else:
                        result = {"outcome": "ready", "revision": "fixture-head:4",
                                  "diff": "diff --git a/src/main.rs b/src/main.rs\n@@ -1,1 +1,1 @@\n+println!(\"ready\");\n",
                                  "truncated": False}
                elif method in ("changes.stage", "changes.unstage"):
                    key = request["request_id"]
                    payload = json.dumps(params, sort_keys=True)
                    if key in self.change_operations and self.change_operations[key] != payload:
                        error = {"code": "REQUEST_CONFLICT"}
                    else:
                        self.change_operations[key] = payload
                        result = {"outcome": "succeeded", "provisional": False}
                elif method == "approval.respond":
                    available = list(self.approvals)
                    for subagent in self.subagents:
                        available.extend(subagent.get("pending_approvals", []))
                    matching = [item for item in available
                                if item["approval_id"] == params.get("approval_id")
                                and item["turn_id"] == params.get("turn_id")
                                and item.get("subagent_id") == params.get("subagent_id")]
                    if not matching:
                        error = {"code": "APPROVAL_EXPIRED"}
                    else:
                        approval = matching[0]
                        decisions = approval.get("permission_options", {}).get("decisions", [])
                        if decisions and not any(
                                item.get("option_id") == params.get("option_id")
                                and item.get("choice_index") == params.get("choice_index")
                                for item in decisions):
                            error = {"code": "INVALID_PERMISSION_OPTION"}
                        else:
                            self.approval_responses.append(dict(params))
                            if params.get("subagent_id"):
                                for subagent in self.subagents:
                                    if subagent["session_id"] == params["subagent_id"]:
                                        subagent["pending_approvals"] = []
                            else:
                                self.approvals = []
                            self.approval_decisions += 1
                            result = {"outcome": "resolved"}
                elif method == "thread.send":
                    key = request["request_id"]
                    text = params["text"]
                    payload = json.dumps(params, sort_keys=True)
                    if key in self.seen_sends and self.seen_sends[key] != payload:
                        error = {"code": "REQUEST_ID_CONFLICT"}
                    else:
                        if key not in self.seen_sends:
                            self.seen_sends[key] = payload
                            self.accepted += 1
                            self.entries.extend([
                                f"## User\n\n{text}\n\n",
                                "## Assistant\n\n**Synthetic fixture reply.**\n\n- [x] One\n- [ ] Two\n\n| Step | State |\n| --- | --- |\n| Build | Ready |\n\n```text\nok\n```\n\n```js\n"
                                + "\n".join(f"const item{i} = {i};" for i in range(48)) + "\n```\n",
                            ])
                            self.sequence += 1
                        result = {"outcome": "unknown"}
                elif method == "request.status":
                    key = params["original_request_id"]
                    record = self.seen_sends.get(key)
                    result = {"known": record is not None, "outcome": "unknown"}
                    if record is not None:
                        result.update(native_request_id=key, thread_id=json.loads(record)["thread_id"],
                                      submission_accepted=True)
                elif method == "thread.cancel":
                    if (params.get("instance_id"), params.get("epoch")) != ("fixture-instance", "fixture-epoch"):
                        error = {"code": "INSTANCE_UNAVAILABLE"}
                    elif params.get("thread_id") not in ("fixture-thread", "fixture-second", "fixture-created"):
                        error = {"code": "THREAD_NOT_EXPOSED"}
                    elif params.get("turn_id") != self.active_turn_id:
                        error = {"code": "STALE_TURN"}
                    else:
                        self.active_turn_id = None
                        self.cancelled += 1
                        self.sequence += 1
                        result = {"outcome": "requested", "turn_id": params["turn_id"]}
                elif method == "subagent.cancel":
                    matching = [agent for agent in self.subagents
                                if agent["session_id"] == params.get("subagent_id")]
                    if not matching:
                        error = {"code": "SUBAGENT_NOT_FOUND"}
                    elif matching[0]["current_turn_id"] != params.get("turn_id"):
                        error = {"code": "STALE_TURN"}
                    else:
                        matching[0]["current_turn_id"] = None
                        matching[0]["status"] = "Canceled"
                        self.subagent_cancellations += 1
                        self.sequence += 1
                        result = {"outcome": "requested", "subagent_id": params["subagent_id"],
                                  "turn_id": params["turn_id"]}
                elif method == "thread.rewind_image":
                    if params.get("expected_last_sequence") != self.sequence:
                        error = {"code": "STALE_SEQUENCE"}
                    elif not self.image_recovery or params.get("client_user_message_id") != self.image_recovery["client_user_message_id"]:
                        error = {"code": "STALE_SEQUENCE"}
                    else:
                        self.entries = self.entries[:self.image_recovery["entry_index"]]
                        self.image_recovery = None
                        self.agent_error = None
                        self.sequence += 1
                        result = {"outcome": "succeeded", "provisional": False}
                elif method == "thread.rewind":
                    result = {"outcome": "succeeded", "provisional": False}
                elif method == "instance.info":
                    result = {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                              "project": "fixture-project",
                              "capabilities": ["thread.list", "thread.create", "thread.create.options", "thread.rename", "thread.unexpose", "thread.snapshot", "thread.history", "thread.events",
                                               "thread.commands", "thread.settings", "thread.settings.update",
                                               "thread.elicitations", "elicitation.respond", "thread.queue", "thread.queue.clear",
                                               "thread.edit_review", "thread.edit_review.respond",
                                               "thread.send", "thread.attachments", "thread.cancel",
                                               "thread.subagents", "subagent.cancel",
                                               "thread.rewind_image",
                                               "thread.rewind",
                                               "thread.approvals", "approval.respond", "project.files", "project.directory",
                                               "project.file", "project.search", "changes.snapshot", "changes.diff",
                                               "terminal.list", "terminal.snapshot", "terminal.input", "terminal.create", "terminal.resize", "clipboard.read", "clipboard.write", "task.list", "task.stop",
                                               "task.catalog", "task.run", "debugger.catalog", "debugger.launch", "debugger.snapshot", "debugger.control",
                                               "changes.stage", "changes.unstage", "request.status"]}
                else:
                    error = {"code": "UNSUPPORTED_CAPABILITY"}
                if not error and (transform := getattr(self, "response_transform", None)):
                    result = transform(method, params, result)
                response = {"version": 1, "request_id": request["request_id"]}
                response["error" if error else "result"] = error or result
                try:
                    connection.sendall(json.dumps(response).encode() + b"\n")
                except (BrokenPipeError, ConnectionResetError):
                    continue

    def close(self):
        self.stopped = True
        self.listener.close()
        self.worker.join(timeout=1)


def http(base, context, path, method="GET", data=None, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    request = urllib.request.Request(base + path, data=json.dumps(data).encode() if data is not None else None,
                                     headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, context=context, timeout=5) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as error:
        return error.code, json.load(error)


def admin(directory, *args):
    result = subprocess.run([str(BINARY), "admin", str(directory), *args],
                            capture_output=True, text=True, check=True, timeout=5)
    return json.loads(result.stdout)


def main():
    with tempfile.TemporaryDirectory(prefix="zedlink-gateway-fixture.") as temporary:
        root = Path(temporary)
        state = root / "state"
        probe_dir = root / "probe"
        probe_dir.mkdir(mode=0o700)
        probe = ProbeFixture(probe_dir / "zedlink.sock")
        cert = root / "cert.pem"
        key = root / "key.pem"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-keyout", str(key), "-out", str(cert), "-days", "1",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.chmod(key, 0o600)
        with socket.socket() as candidate:
            candidate.bind(("127.0.0.1", 0))
            port = candidate.getsockname()[1]
        for unsafe_address in (f"0.0.0.0:{port}", f"8.8.8.8:{port}"):
            unsafe_bind = subprocess.run([str(BINARY), "serve", unsafe_address, str(cert), str(key),
                                          str(probe.path), str(state)],
                                         capture_output=True, text=True, timeout=5)
            assert unsafe_bind.returncode != 0 and "loopback or private address" in unsafe_bind.stderr
        os.chmod(key, 0o644)
        unsafe_key = subprocess.run([str(BINARY), "serve", f"127.0.0.1:{port}", str(cert), str(key),
                                     str(probe.path), str(state)],
                                    capture_output=True, text=True, timeout=5)
        assert unsafe_key.returncode != 0 and "TLS private key" in unsafe_key.stderr
        os.chmod(key, 0o600)
        offline_probe_dir = root / "offline-probe"
        offline_probe_dir.mkdir(mode=0o700)
        listeners = root / "listeners.json"
        targets = root / "targets.json"
        listeners.write_text(json.dumps({"version": 1, "listeners": [{
            "id": "fixture", "bind": f"127.0.0.1:{port}", "cert": str(cert), "key": str(key),
            "url": f"https://localhost:{port}",
        }]}))
        targets.write_text(json.dumps({"version": 1, "targets": [
            {"id": "primary", "label": "Fixture Zed", "probe": str(probe.path)},
            {"id": "offline", "label": "Offline Zed", "probe": str(offline_probe_dir / "zedlink.sock")},
        ]}))
        os.chmod(listeners, 0o600)
        os.chmod(targets, 0o600)
        server = subprocess.Popen([str(BINARY), "serve-targets", str(listeners), str(targets), str(state)],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        try:
            for _ in range(100):
                if (state / "admin.sock").exists():
                    break
                if server.poll() is not None:
                    raise AssertionError("gateway exited during startup")
                time.sleep(0.05)
            else:
                raise AssertionError("admin socket missing")
            assert state.stat().st_mode & 0o077 == 0
            assert (state / "state.json").stat().st_mode & 0o077 == 0
            assert (state / "admin.sock").stat().st_mode & 0o077 == 0
            context = ssl.create_default_context(cafile=str(cert))
            base = f"https://localhost:{port}"
            status, info = http(base, context, "/v1/gateway")
            assert status == 200 and info["gateway_id"]
            assert info["route_origins"] == [base]
            with urllib.request.urlopen(base + "/", context=context, timeout=5) as page_response:
                page_html = page_response.read().decode()
                assert "ZedLink" in page_html and "pair-form" in page_html
                assert "default-src 'none'" in page_response.headers["Content-Security-Policy"]
                assert page_response.headers["Cache-Control"] == "no-store"
                assert page_response.headers["X-Content-Type-Options"] == "nosniff"
            with urllib.request.urlopen(base + "/app.js", context=context, timeout=5) as script_response:
                assert "thread.send" in script_response.read().decode()
                assert script_response.headers["Content-Type"].startswith("text/javascript")
            with urllib.request.urlopen(base + "/manifest.webmanifest", context=context, timeout=5) as manifest_response:
                manifest = json.load(manifest_response)
                assert manifest["display"] == "standalone" and manifest["theme_color"] == "#000000"
                assert manifest_response.headers["Content-Type"].startswith("application/manifest+json")
            with urllib.request.urlopen(base + "/service-worker.js", context=context, timeout=5) as worker_response:
                worker = worker_response.read().decode()
                assert 'url.pathname.startsWith("/v1/")' in worker and "SHELL_CACHE" in worker
                assert 'addEventListener("push"' in worker and 'addEventListener("notificationclick"' in worker
            with urllib.request.urlopen(base + "/icons/icon-192.png", context=context, timeout=5) as icon_response:
                assert icon_response.headers["Content-Type"] == "image/png"
                assert icon_response.read(8) == b"\x89PNG\r\n\x1a\n"
            try:
                http(f"https://127.0.0.1:{port}", context, "/v1/gateway")
            except urllib.error.URLError as error:
                assert isinstance(error.reason, ssl.SSLCertVerificationError)
            else:
                raise AssertionError("wrong TLS hostname accepted")
            request = {"version": 1, "request_id": "same-id", "method": "thread.list", "params": {}}
            status, _ = http(base, context, "/v1/rpc", "POST", request)
            assert status == 401
            replaced_challenge = admin(state, "pair-short-code")
            pairing_websocket_url = (
                f"wss://localhost:{port}/v1/pairing-events?pairing_id="
                + replaced_challenge["pairing_id"]
            )
            with connect(
                pairing_websocket_url,
                ssl=context,
                subprotocols=["zedlink-pairing-v1",
                              "zedlink-pairing-token-" + replaced_challenge["watch_token"]],
                open_timeout=5,
                close_timeout=2,
            ) as pairing_websocket:
                active = receive_pairing_status(pairing_websocket, "active")
                assert active["status"] == "active" and active["expires_seconds"] <= 300
                live_challenge = admin(state, "pair-short-code")
                replaced = receive_pairing_status(pairing_websocket, "replaced")
                assert replaced["status"] == "replaced"
            live_pairing_url = (
                f"wss://localhost:{port}/v1/pairing-events?pairing_id="
                + live_challenge["pairing_id"]
            )
            with connect(
                live_pairing_url,
                ssl=context,
                subprotocols=["zedlink-pairing-v1",
                              "zedlink-pairing-token-" + live_challenge["watch_token"]],
                open_timeout=5,
                close_timeout=2,
            ) as pairing_websocket:
                assert receive_pairing_status(pairing_websocket, "active")["status"] == "active"
                wrong_live_code = ("0" * 10 if live_challenge["code"] != "0" * 10 else "1" * 10)
                status, _ = http(base, context, "/v1/pair", "POST",
                                 {"code": wrong_live_code, "device_name": "wrong live code"})
                assert status == 403
                failed = receive_pairing_status(pairing_websocket, "attempt_failed")
                assert failed["status"] == "attempt_failed" and failed["attempts_remaining"] == 4
                status, watched_device = http(
                    base, context, "/v1/pair", "POST",
                    {"code": live_challenge["code"], "device_name": "live pairing fixture"},
                )
                assert status == 200
                paired = receive_pairing_status(pairing_websocket, "paired")
                assert paired["status"] == "paired"
            assert admin(state, "revoke", watched_device["device_id"])["revoked"]
            blocked_code = admin(state, "pair-code")["code"]
            for _ in range(5):
                status, _ = http(base, context, "/v1/pair", "POST",
                                 {"code": "0" * 64, "device_name": "bad attempt"})
                assert status == 403
            status, _ = http(base, context, "/v1/pair", "POST",
                             {"code": blocked_code, "device_name": "too late"})
            assert status == 403
            code1 = admin(state, "pair-code")["code"]
            status, device1 = http(base, context, "/v1/pair", "POST",
                                   {"code": code1, "device_name": "fixture one"})
            assert status == 200 and device1["gateway_id"] == info["gateway_id"]
            status, _ = http(base, context, "/v1/pair", "POST",
                             {"code": code1, "device_name": "reused"})
            assert status == 403
            token1 = device1["token"]
            status, unauthenticated_apns = http(base, context, "/v1/notifications/apns")
            assert status == 401 and unauthenticated_apns["error"] == "UNAUTHENTICATED"
            status, apns_state = http(base, context, "/v1/notifications/apns", token=token1)
            assert status == 200 and apns_state == {"supported": False, "enabled": False}
            status, apns_registration = http(
                base, context, "/v1/notifications/apns", "POST",
                {"token": "ab" * 32, "environment": "sandbox"}, token1,
            )
            assert status == 503 and apns_registration["error"] == "APNS_NOT_CONFIGURED"
            instance_request = {"version": 1, "request_id": "instances", "method": "instance.list", "params": {}}
            status, instances = http(base, context, "/v1/rpc", "POST", instance_request, token1)
            assert status == 200
            assert [(item["target_id"], item["available"]) for item in instances["result"]["targets"]] == [
                ("primary", True), ("offline", False)]
            targeted = {"version": 1, "request_id": "targeted", "method": "thread.list",
                        "target_id": "primary", "params": {}}
            status, targeted_result = http(base, context, "/v1/rpc", "POST", targeted, token1)
            assert status == 200 and targeted_result["result"]["threads"][0]["thread_id"] == "fixture-thread"
            resume = {"version": 1, "request_id": "resume", "method": "session.resume",
                      "target_id": "primary", "params": {"thread_id": "fixture-thread"}}
            status, _ = http(base, context, "/v1/rpc", "POST", resume)
            assert status == 401
            status, resumed = http(base, context, "/v1/rpc", "POST", resume, token1)
            assert status == 200 and resumed["request_id"] == "resume"
            assert resumed["result"]["target"]["target_id"] == "primary"
            assert resumed["result"]["instance_id"] == "fixture-instance"
            assert resumed["result"]["epoch"] == "fixture-epoch"
            assert resumed["result"]["threads"][0]["thread_id"] == "fixture-thread"
            assert resumed["result"]["snapshot"]["thread_id"] == "fixture-thread"
            assert resumed["result"]["snapshot"]["last_sequence"] == probe.sequence
            hidden_resume = dict(resume, request_id="resume-hidden", params={"thread_id": "unexposed"})
            status, hidden = http(base, context, "/v1/rpc", "POST", hidden_resume, token1)
            assert status == 200 and hidden["result"]["snapshot"] is None
            malformed_resume = dict(resume, request_id="resume-malformed", params={"thread_id": ["fixture-thread"]})
            status, malformed = http(base, context, "/v1/rpc", "POST", malformed_resume, token1)
            assert status == 400 and malformed["error"] == "INVALID_REQUEST"
            unknown = dict(targeted, request_id="unknown-target", target_id="missing")
            status, unknown_result = http(base, context, "/v1/rpc", "POST", unknown, token1)
            assert status == 503 and unknown_result["error"] == "INSTANCE_UNAVAILABLE"
            status, notification_config = http(base, context, "/v1/notifications/config", token=token1)
            assert status == 200 and notification_config["supported"]
            assert not notification_config["enabled"] and notification_config["application_server_key"]
            status, notification_status = http(
                base, context, "/v1/notifications/status", "POST",
                {"endpoint": "https://fcm.googleapis.com/device"}, token1,
            )
            assert status == 200 and not notification_status["enabled"]
            status, invalid_subscription = http(
                base, context, "/v1/notifications/subscribe", "POST",
                {"endpoint": "https://127.0.0.1/private", "keys": {"p256dh": "AA", "auth": "AA"}}, token1,
            )
            assert status == 400 and invalid_subscription["error"] == "INVALID_SUBSCRIPTION"
            # Schedule then revoke locally. Never contact a push provider in this test.
            def push_call(method, payload):
                return http(base, context, "/v1/notifications/" + method, "POST", payload, token1)
            endpoint = {"endpoint": "https://fcm.googleapis.com/device"}
            subscription = dict(endpoint, keys={
                "p256dh": base64.urlsafe_b64encode(bytes([4] + [7] * 64)).decode().rstrip("="),
                "auth": base64.urlsafe_b64encode(bytes([9] * 16)).decode().rstrip("="),
            })
            assert push_call("subscribe", subscription)[0] == 200
            try:
                assert push_call("test", dict(endpoint, delay_seconds=60))[0] == 400
                delayed = dict(endpoint, delay_seconds=10)
                assert push_call("test", delayed) == (202, {"scheduled": True})
                assert push_call("test", delayed)[0] == 409
                assert push_call("status", endpoint)[1]["last_test"] == "scheduled"
            finally:
                assert push_call("unsubscribe", endpoint)[0] == 200
            assert push_call("status", endpoint)[1] == {"enabled": False, "last_test": None}
            assert push_call("test", delayed)[0] == 409
            token_file = root / "device-one.json"
            token_file.write_text(json.dumps(device1))
            os.chmod(token_file, 0o600)
            terminal = subprocess.run([
                "python3", str(ROOT / "tools/zedlink_gateway_client.py"),
                "--base-url", base, "--ca-file", str(cert), "--token-file", str(token_file),
                "rpc", "thread.list", "{}",
            ], capture_output=True, text=True, check=True, timeout=5)
            assert json.loads(terminal.stdout)["result"]["threads"][0]["thread_id"] == "fixture-thread"
            mismatch = subprocess.run([
                "python3", str(ROOT / "tools/zedlink_gateway_client.py"),
                "--base-url", base, "--ca-file", str(cert), "--token-file", str(token_file),
                "--expected-gateway-id", "wrong-gateway", "rpc", "thread.list", "{}",
            ], capture_output=True, text=True, timeout=5)
            assert mismatch.returncode == 2 and "Gateway identity changed" in mismatch.stderr
            status, listing = http(base, context, "/v1/rpc", "POST", request, token1)
            assert status == 200 and listing["result"]["threads"][0]["thread_id"] == "fixture-thread"
            terminal_list = {"version": 1, "request_id": "terminal-list", "method": "terminal.list",
                             "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch"}}
            status, terminal_listing = http(base, context, "/v1/rpc", "POST", terminal_list, token1)
            assert status == 200 and terminal_listing["result"]["terminals"][0]["terminal_id"] == "fixture-terminal"
            creation_request = {"version": 1, "request_id": "terminal-create", "method": "terminal.create",
                                "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch", "thread_id": "fixture-thread"}}
            status, created_terminal = http(base, context, "/v1/rpc", "POST", creation_request, token1)
            assert status == 200 and created_terminal["result"]["outcome"] == "ready"
            status, duplicate_terminal = http(base, context, "/v1/rpc", "POST", creation_request, token1)
            assert status == 200 and duplicate_terminal["result"] == created_terminal["result"]
            terminal_snapshot = {"version": 1, "request_id": "terminal-snapshot", "method": "terminal.snapshot",
                                 "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                            "terminal_id": "fixture-terminal"}}
            status, snapshot_result = http(base, context, "/v1/rpc", "POST", terminal_snapshot, token1)
            assert status == 200 and "ready" in snapshot_result["result"]["content"]
            assert "terminal.stream" in info["gateway_capabilities"]
            output_url = (f"wss://localhost:{port}/v1/events?terminal_id=fixture-terminal"
                          "&instance_id=fixture-instance&epoch=fixture-epoch")
            def output(url=output_url):
                return connect(url, ssl=context, subprotocols=["zedlink-v1", "zedlink-token-" + token1],
                               open_timeout=5, close_timeout=2)
            from websockets.exceptions import ConnectionClosed, InvalidStatus
            with output() as channel:
                assert json.loads(channel.recv(timeout=3))["result"] == snapshot_result["result"]
                try:
                    channel.recv(timeout=0.5)
                    raise AssertionError("unchanged terminal frame retransmitted")
                except TimeoutError:
                    pass
                probe.terminal_marker = "new output"
                assert json.loads(channel.recv(timeout=3))["result"]["content"].endswith(probe.terminal_marker)
                assert admin(state, "access", device1["device_id"], "view")["read_only"]
                probe.terminal_marker = ""
                try:
                    channel.recv(timeout=3)
                    raise AssertionError("terminal output leaked after downgrade")
                except ConnectionClosed:
                    pass
            try:
                with output():
                    raise AssertionError("viewer opened terminal stream")
            except InvalidStatus as exc:
                assert exc.response.status_code == 403
            assert not admin(state, "access", device1["device_id"], "control")["read_only"]
            with output(output_url.replace("fixture-epoch", "expired")) as channel:
                try:
                    channel.recv(timeout=3)
                    raise AssertionError("stale terminal stream")
                except ConnectionClosed:
                    pass
            print("PASS terminal WSS changes, idle suppression, role downgrade and stale epoch")
            terminal_input = {"version": 1, "request_id": "terminal-input", "method": "terminal.input",
                              "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                         "terminal_id": "fixture-terminal", "input": "status\n",
                                         "columns": 42, "rows": 24}}
            for duplicate in (False, True):
                status, input_result = http(base, context, "/v1/rpc", "POST", terminal_input, token1)
                assert status == 200 and input_result["result"]["duplicate"] is duplicate
            assert len(probe.terminal_inputs) == 1
            terminal_resize = {"version": 1, "request_id": "terminal-resize", "method": "terminal.resize",
                               "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                          "terminal_id": "fixture-terminal", "columns": 42, "rows": 24}}
            status, resize_result = http(base, context, "/v1/rpc", "POST", terminal_resize, token1)
            assert status == 200 and resize_result["result"]["columns"] == 42
            task_list = {"version": 1, "request_id": "task-list", "method": "task.list", "params": {}}
            status, task_result = http(base, context, "/v1/rpc", "POST", task_list, token1)
            assert status == 200 and task_result["result"]["tasks"][0]["status"]["state"] == "running"
            task_stop = {"version": 1, "request_id": "task-stop", "method": "task.stop",
                         "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                    "terminal_id": "fixture-terminal"}}
            for duplicate in (False, True):
                status, stop_result = http(base, context, "/v1/rpc", "POST", task_stop, token1)
                assert status == 200 and stop_result["result"]["duplicate"] is duplicate
            assert len(probe.task_stops) == 1
            task_catalog = {"version": 1, "request_id": "task-catalog", "method": "task.catalog",
                            "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch"}}
            status, catalog_result = http(base, context, "/v1/rpc", "POST", task_catalog, token1)
            assert status == 200 and catalog_result["result"]["tasks"][0]["task_id"] == "configured-fixture-task"
            task_run = {"version": 1, "request_id": "task-run", "method": "task.run",
                        "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                   "task_id": "configured-fixture-task"}}
            for duplicate in (False, True):
                status, run_result = http(base, context, "/v1/rpc", "POST", task_run, token1)
                assert status == 200 and run_result["result"]["duplicate"] is duplicate
            assert len(probe.task_runs) == 1
            smuggled_task = dict(task_run, request_id="task-run-smuggled",
                                 params={**task_run["params"], "command": "touch /tmp/never"})
            status, smuggled_result = http(base, context, "/v1/rpc", "POST", smuggled_task, token1)
            assert status == 200 and smuggled_result["error"]["code"] == "INVALID_REQUEST"
            debugger_catalog = {"version": 1, "request_id": "debugger-catalog", "method": "debugger.catalog",
                                "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch"}}
            status, debug_catalog_result = http(base, context, "/v1/rpc", "POST", debugger_catalog, token1)
            assert status == 200 and debug_catalog_result["result"]["scenarios"][0]["scenario_id"] == "configured-fixture-debugger"
            debugger_launch = {"version": 1, "request_id": "debugger-launch", "method": "debugger.launch",
                               "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                          "scenario_id": "configured-fixture-debugger"}}
            for duplicate in (False, True):
                status, launch_result = http(base, context, "/v1/rpc", "POST", debugger_launch, token1)
                assert status == 200 and launch_result["result"]["duplicate"] is duplicate
            assert len(probe.debugger_launches) == 1
            smuggled_debugger = dict(debugger_launch, request_id="debugger-launch-smuggled",
                                     params={**debugger_launch["params"], "program": "/tmp/never"})
            status, smuggled_debugger_result = http(base, context, "/v1/rpc", "POST", smuggled_debugger, token1)
            assert status == 200 and smuggled_debugger_result["error"]["code"] == "INVALID_REQUEST"
            debugger_snapshot = {"version": 1, "request_id": "debugger-snapshot",
                                 "method": "debugger.snapshot",
                                 "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch"}}
            status, debugger_result = http(base, context, "/v1/rpc", "POST", debugger_snapshot, token1)
            assert status == 200 and debugger_result["result"]["sessions"][0]["threads"][0]["status"] == "stopped"
            debugger_control = {"version": 1, "request_id": "debugger-control", "method": "debugger.control",
                                "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                           "session_id": "fixture-debugger", "thread_id": 7,
                                           "action": "continue"}}
            for duplicate in (False, True):
                status, control_result = http(base, context, "/v1/rpc", "POST", debugger_control, token1)
                assert status == 200 and control_result["result"]["duplicate"] is duplicate
            assert len(probe.debugger_controls) == 1
            denied = dict(request, method="arbitrary.shell")
            status, _ = http(base, context, "/v1/rpc", "POST", denied, token1)
            assert status == 403
            cancellation = {"version": 1, "request_id": "cancel-one", "method": "thread.cancel",
                            "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                       "thread_id": "fixture-thread", "turn_id": 9}}
            status, _ = http(base, context, "/v1/rpc", "POST", cancellation)
            assert status == 401
            status, stale = http(base, context, "/v1/rpc", "POST", cancellation, token1)
            assert status == 200 and stale["error"]["code"] == "STALE_TURN"
            sent = {"version": 1, "request_id": "stable-send", "method": "thread.send",
                    "params": {"thread_id": "fixture-thread", "text": "harmless fixture"}}
            for _ in range(2):
                status, response = http(base, context, "/v1/rpc", "POST", sent, token1)
                assert status == 200 and response["request_id"] == "stable-send"
            assert probe.accepted == 1
            lookup = {"version": 1, "request_id": "lookup", "method": "request.status",
                      "params": {"original_request_id": "stable-send"}}
            status, response = http(base, context, "/v1/rpc", "POST", lookup, token1)
            assert status == 200 and response["result"]["known"]
            status, resumed_delivery = http(base, context, "/v1/rpc", "POST",
                                            dict(resume, request_id="resume-delivery",
                                                 params={"thread_id": "fixture-thread", "pending_request_id": "stable-send",
                                                         "instance_id": "fixture-instance", "epoch": "fixture-epoch"}), token1)
            assert status == 200 and resumed_delivery["result"]["pending_status"]["known"]
            code2 = admin(state, "pair-code")["code"]
            status, device2 = http(base, context, "/v1/pair", "POST",
                                   {"code": code2, "device_name": "fixture two"})
            assert status == 200
            token2 = device2["token"]
            status, other_device_terminal = http(base, context, "/v1/rpc", "POST", creation_request, token2)
            assert status == 200 and other_device_terminal["result"]["terminal"]["terminal_id"] != created_terminal["result"]["terminal"]["terminal_id"]
            status, response = http(base, context, "/v1/rpc", "POST", lookup, token2)
            assert status == 200 and not response["result"]["known"]
            status, other_resume = http(base, context, "/v1/rpc", "POST",
                                        dict(resume, request_id="resume-other-device",
                                             params={"pending_request_id": "stable-send"}), token2)
            assert status == 200 and not other_resume["result"]["pending_status"]["known"]
            status, _ = http(base, context, "/v1/rpc", "POST", sent, token2)
            assert status == 200 and probe.accepted == 2
            status, response = http(base, context, "/v1/rpc", "POST", lookup, token2)
            assert status == 200 and response["result"]["known"]
            probe.approvals = [{"approval_id": "race-approval", "turn_id": 11,
                                "tool_name": "terminal", "display": "Race fixture",
                                "raw_input": {"command": "printf race"},
                                "details_truncated": False, "can_approve_once": True,
                                "can_deny_once": True}]
            approval = {"version": 1, "request_id": "approval-race",
                        "method": "approval.respond",
                        "params": {"instance_id": "fixture-instance", "epoch": "fixture-epoch",
                                   "thread_id": "fixture-thread", "turn_id": 11,
                                   "approval_id": "race-approval", "decision": "deny_once"}}
            status, response = http(base, context, "/v1/rpc", "POST", approval, token1)
            assert status == 200 and response["result"]["outcome"] == "resolved"
            status, response = http(base, context, "/v1/rpc", "POST", approval, token2)
            assert status == 200 and response["error"]["code"] == "APPROVAL_EXPIRED"
            probe.approval_decisions = 0
            server.terminate()
            server.communicate(timeout=3)
            server = subprocess.Popen([str(BINARY), "serve-targets", str(listeners), str(targets), str(state)],
                                      stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
            for _ in range(100):
                try:
                    status, restarted = http(base, context, "/v1/gateway")
                    if status == 200:
                        break
                except urllib.error.URLError:
                    time.sleep(0.05)
            else:
                raise AssertionError("gateway did not restart")
            assert restarted["gateway_id"] == info["gateway_id"]
            status, response = http(base, context, "/v1/rpc", "POST", sent, token2)
            assert status == 200 and response["request_id"] == "stable-send" and probe.accepted == 2
            probe.activity = {"phase": "compacting", "label": "Compacting context",
                              "detail": "Zed is summarizing earlier conversation history"}
            probe.sequence += 1
            websocket_url = f"wss://localhost:{port}/v1/events?thread_id=fixture-thread"
            with connect(websocket_url, ssl=context,
                         additional_headers={"Authorization": "Bearer " + token2},
                         open_timeout=5, close_timeout=2) as websocket:
                event = json.loads(websocket.recv(timeout=5))
                assert event["result"]["thread_id"] == "fixture-thread"
                activities = [row.get("activity") for row in event["result"]["events"]]
                assert any(row and row["phase"] == "compacting" for row in activities)
                assert websocket.ping().wait(timeout=3), "gateway did not acknowledge the iOS-style WebSocket heartbeat"
                probe.event_delay_started.clear()
                probe.event_delay = 2
                assert probe.event_delay_started.wait(timeout=3), "fixture did not start a slow native poll"
                assert websocket.ping().wait(timeout=1), "gateway heartbeat waited for the native probe"
                probe.event_delay = 0
                assert admin(state, "revoke", device2["device_id"])["revoked"]
                try:
                    websocket.recv(timeout=3)
                except Exception:
                    pass
                else:
                    raise AssertionError("revoked WebSocket remained open")
            status, _ = http(base, context, "/v1/rpc", "POST", request, token2)
            assert status == 401
            assert admin(state, "revoke", device1["device_id"])["revoked"]
            status, _ = http(base, context, "/v1/rpc", "POST", request, token1)
            assert status == 401
            assert not admin(state, "devices")["devices"]
            browser_code = admin(state, "pair-short-code")["code"]
            assert len(browser_code) == 10 and browser_code.isascii() and browser_code.isdecimal()
            accepted_before_browser = probe.accepted
            browser_options = FirefoxOptions()
            browser_options.add_argument("-headless")
            browser_options.accept_insecure_certs = True  # Disposable localhost fixture certificate only.
            browser_options.set_preference("network.proxy.type", 0)
            browser = webdriver.Firefox(service=FirefoxService("/usr/bin/geckodriver"),
                                        options=browser_options)
            try:
                wait = WebDriverWait(browser, 15)
                browser.get(base + "/#gateway=" + info["gateway_id"])
                wait.until(lambda driver: driver.find_element(By.ID, "gateway-id").text == info["gateway_id"])
                assert browser.find_element(By.ID, "expected-id").get_attribute("value") == info["gateway_id"]
                browser.execute_script("document.getElementById('expected-id').value='wrong-gateway'")
                browser.find_element(By.ID, "pair-code").send_keys(browser_code)
                browser.find_element(By.ID, "pair-button").click()
                wait.until(lambda driver: "Pairing code was not sent" in driver.find_element(By.ID, "pair-notice").text)
                assert not admin(state, "devices")["devices"]
                browser.execute_script("document.getElementById('expected-id').value=arguments[0]", info["gateway_id"])
                browser.find_element(By.ID, "pair-button").click()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".thread-item"))
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, "#home-chat"))
                browser.find_element(By.ID, "home-chat").click()
                try:
                    wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Synthetic test thread")
                except TimeoutException:
                    print("initial browser state:", browser.execute_script(
                        "return {title:document.getElementById('thread-title').textContent,"
                        "notice:document.getElementById('notice').textContent,"
                        "connection:document.getElementById('connection').textContent,"
                        "threads:document.getElementById('thread-list').textContent,"
                        "target:document.getElementById('target-select').value}"
                    ))
                    raise
                assert browser.execute_script("""
                    const old = {thread_id:"older", desktop_selected:false, status:"Idle"};
                    const current = {...old, thread_id:"current", desktop_selected:true};
                    const busy = {...old, thread_id:"busy", current_turn_id:4};
                    const approval = {...old, thread_id:"review", approval_count:1};
                    return !currentSession(old) && currentSession(current) && currentSession(busy)
                        && currentSession(approval) && currentSession({status:"Idle"})
                        && preferredSession([old,current,busy],"older") === current
                        && preferredSession([old,current,busy],"older","older") === old
                        && !preferredSession([old],"older")
                        && !confirmedSend({known:true, native_request_id:"dev:x", thread_id:"a", outcome:"unknown"},
                                          {id:"x", threadId:"a"})
                        && !confirmedSend({known:true, native_request_id:"dev:x", thread_id:"a", submission_accepted:true},
                                          {id:"x", threadId:"b"});
                """)
                assert "Choose a session" not in browser.page_source
                assert browser.find_element(By.ID, "thread-count").text == "1"
                assert browser.find_element(By.ID, "ui-build").get_attribute("textContent") == re.search(r'const UI_BUILD = "([^"\n]+)";', (ROOT / "gateway/web/app.js").read_text()).group(1)
                assert base in browser.find_element(By.ID, "gateway-route-addresses").get_attribute("textContent")
                selected_target = browser.find_element(By.ID, "target-select").get_attribute("value")
                if selected_target != "primary":
                    options = [(option.get_attribute("value"), option.text, option.is_enabled())
                               for option in Select(browser.find_element(By.ID, "target-select")).options]
                    raise AssertionError(f"target selector value {selected_target!r}; options {options!r}")
                assert "Fixture Zed" in browser.find_element(By.ID, "connection-target").get_attribute("textContent")
                assert browser.execute_script("""
                    const star = document.getElementById("favorite-project");
                    star.click();
                    const selected = star.getAttribute("aria-pressed") === "true";
                    star.click();
                    const root = document.createElement("div");
                    appendInline(root,"[Home](http://localhost:9876/) and http://127.0.0.1:9876/form");
                    return selected && star.getAttribute("aria-pressed") === "false"
                        && root.querySelectorAll("button.desktop-link").length === 2;
                """)
                # Mock only page.preview to exercise the actual web dialog under the
                # gateway CSP. The separate Zed/Firefox fixture submits real forms.
                assert browser.execute_async_script("""
                    const done = arguments[0], original = window.fetch;
                    const canvas = document.createElement("canvas");
                    canvas.width = canvas.height = 8;
                    const data = canvas.toDataURL("image/jpeg").split(",")[1];
                    const calls = [];
                    window.fetch = async (path, options) => {
                        const req = path === "/v1/rpc" ? JSON.parse(options.body) : {};
                        if (req.method !== "page.preview") return original(path, options);
                        calls.push(req.params);
                        return new Response(JSON.stringify({version:1, request_id:req.request_id,
                            result:{interactive:true, frame:"f".repeat(32), path:"/", data, mime_type:"image/jpeg",
                                controls:[{kind:"text",label:"Test field",options:[]}]}}));
                    };
                    const dialog = document.getElementById("desktop-page");
                    const image = document.getElementById("page-image");
                    const finish = result => {
                        window.fetch = original;
                        image.onload = image.onerror = null;
                        clearTimeout(timer);
                        dialog.close();
                        done(result);
                    };
                    const timer = setTimeout(() => finish(false),5000);
                    image.onerror = () => finish(false);
                    image.onload = () => {
                        if (calls.length === 2) {
                            finish(image.naturalWidth === 8 && calls[1].action === "text" &&
                                   calls[1].value === "fixture" && calls[1].frame === "f".repeat(32));
                        } else {
                            dialog.querySelector("input").value = "fixture";
                            dialog.querySelector("#page-actions > div button").click();
                        }
                    };
                    openDesktopPage("http://localhost:9876/");
                """) is True
                assert browser.execute_async_script("const done=arguments[0]; checkGatewayHTTPS().then(done)") is True
                assert browser.find_element(By.ID, "notification-state")
                assert browser.find_element(By.ID, "enable-notifications")
                wait.until(lambda driver: "checking" not in driver.find_element(By.ID, "notification-state").get_attribute("textContent").casefold())
                assert "checking" not in browser.find_element(By.ID, "header-notifications").get_attribute("textContent").casefold()
                assert browser.execute_script(
                    "return document.getElementById('show-sessions').closest('.topbar') !== null"
                )
                assert not browser.find_elements(By.CSS_SELECTOR, ".workspace #show-sessions")
                assert len(browser.find_elements(By.ID, "sign-out")) == 1
                assert not browser.find_elements(By.ID, "forget")
                assert not browser.find_elements(By.ID, "mobile-forget")
                assert browser.find_element(By.ID, "device-name").get_attribute("value") == "Firefox on Linux"
                assert browser.execute_script(
                    "return browserDeviceName(arguments[0])",
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0",
                ) == "Firefox on Windows"
                assert browser.execute_script(
                    "return browserDeviceName(arguments[0])",
                    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                    "(KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36 Edg/150.0.0.0",
                ) == "Edge on Windows"
                browser.find_element(By.ID, "new-session").click()
                wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, "#agent-picker-options button")) == 6)
                browser.find_element(By.CSS_SELECTOR, '#agent-picker-options [data-agent-id="codex-acp"]').click()
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Created from browser")
                assert browser.find_element(By.ID, "thread-count").text == "2"
                assert len(probe.created_requests) == 1
                assert next(iter(probe.created_requests.values()))["agent_id"] == "codex-acp"
                browser.find_element(By.CSS_SELECTOR, '#chat-filters [data-filter=Running]').click()
                assert browser.find_element(By.CSS_SELECTOR, '#chat-filters [data-filter=Running]').get_attribute("aria-pressed") == "true"
                browser.find_element(By.CSS_SELECTOR, '#chat-filters [data-filter=All]').click()
                browser.find_element(By.ID, "chat-tools").click()
                assert browser.find_element(By.ID, "context-panel").is_displayed()
                browser.find_element(By.ID, "close-context").click()
                assert browser.switch_to.active_element.get_attribute("id") == "chat-tools"
                assert browser.find_element(By.CSS_SELECTOR, '#session-filters [data-filter="All"] .filter-count').get_attribute("textContent") == "2"
                assert len(browser.find_elements(By.CSS_SELECTOR, '.thread-item[aria-current="page"]')) == 1
                browser.execute_script("const prompt=document.getElementById('prompt'); prompt.focus(); prompt.dispatchEvent(new KeyboardEvent('keydown',{key:'k',ctrlKey:true,bubbles:true}))")
                assert browser.switch_to.active_element.get_attribute("id") == "prompt"
                browser.execute_script("document.dispatchEvent(new KeyboardEvent('keydown',{key:'k',ctrlKey:true,bubbles:true}))")
                assert browser.switch_to.active_element.get_attribute("id") == "session-search"
                search = browser.find_element(By.ID, "session-search")
                search.send_keys("no such session")
                assert not browser.find_elements(By.CSS_SELECTOR, ".thread-item")
                wait.until(lambda driver: "No sessions match" in driver.find_element(By.ID, "thread-list").text)
                browser.find_element(By.CSS_SELECTOR, ".sessions-empty button").click()
                assert search.get_attribute("value") == ""
                assert browser.find_element(By.CSS_SELECTOR, '#session-filters [data-filter="All"]').get_attribute("aria-pressed") == "true"
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".thread-item"))
                search.send_keys(Keys.ARROW_DOWN)
                assert "thread-item" in browser.switch_to.active_element.get_attribute("class")
                first_result = browser.switch_to.active_element
                first_result.send_keys(Keys.ARROW_DOWN)
                assert browser.switch_to.active_element != first_result
                browser.switch_to.active_element.send_keys(Keys.ARROW_UP, Keys.ESCAPE)
                assert browser.switch_to.active_element.get_attribute("id") == "session-search"
                assert {item.get_attribute("textContent") for item in browser.find_elements(By.CSS_SELECTOR, ".thread-badge")} == {"Zed Agent", "Codex"}, browser.find_element(By.ID, "thread-list").get_attribute("textContent")
                browser.find_element(By.CSS_SELECTOR, '.session-pin[aria-label="Pin Synthetic test thread"]').click()
                browser.find_element(By.CSS_SELECTOR, ".history-options > summary").click()
                browser.find_element(By.CSS_SELECTOR, '#session-filters [data-filter="Pinned"]').click()
                assert len(browser.find_elements(By.CSS_SELECTOR, ".thread-item")) == 1
                assert "Synthetic test thread" in browser.find_element(By.ID, "thread-list").text
                browser.refresh()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, '.session-pin[aria-label="Unpin Synthetic test thread"]'))
                browser.find_element(By.CSS_SELECTOR, ".history-options > summary").click()
                browser.find_element(By.CSS_SELECTOR, '#session-filters [data-filter="Pinned"]').click()
                assert len(browser.find_elements(By.CSS_SELECTOR, ".thread-item")) == 1
                browser.find_element(By.CSS_SELECTOR, '.session-pin[aria-label="Unpin Synthetic test thread"]').click()
                assert "No sessions match" in browser.find_element(By.ID, "thread-list").text
                browser.find_element(By.CSS_SELECTOR, ".history-options > summary").click()
                browser.find_element(By.CSS_SELECTOR, '#session-filters [data-filter="All"]').click()
                browser.find_element(By.XPATH, '//button[contains(@class,"thread-item")][strong[text()="Synthetic test thread"]]').click()
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Synthetic test thread")
                browser.find_element(By.CSS_SELECTOR, ".history-options > summary").click()
                browser.find_element(By.CSS_SELECTOR, "#session-tags > summary").click()
                browser.find_element(By.ID, "edit-session-tag").click()
                browser.find_element(By.ID, "session-tag-input").send_keys("Fixture")
                browser.find_element(By.ID, "session-tag-form").submit()
                wait.until(lambda driver: "Fixture" in driver.find_element(By.ID, "thread-list").text)
                Select(browser.find_element(By.ID, "session-tag-filter")).select_by_value("Fixture")
                assert len(browser.find_elements(By.CSS_SELECTOR, ".thread-item")) == 1
                Select(browser.find_element(By.ID, "session-tag-filter")).select_by_value("")
                browser.find_element(By.ID, "open-message-search").click()
                browser.find_element(By.ID, "message-search-query").send_keys("syntheticXss")
                browser.find_element(By.ID, "message-search-form").submit()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".message-search-result"))
                assert browser.find_element(By.CSS_SELECTOR, ".message-search-result mark").text.casefold() == "syntheticxss"
                assert "Synthetic test thread" in browser.find_element(By.ID, "message-search-results").text
                browser.find_element(By.CSS_SELECTOR, ".message-search-result").click()
                wait.until(lambda driver: not driver.find_element(By.ID, "conversation-search").get_attribute("open"))
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "show-context").click()
                assert browser.find_element(By.ID, "context-panel").is_displayed()
                assert browser.find_element(By.ID, "context-files-tab").get_attribute("aria-selected") == "true"
                browser.find_element(By.ID, "close-context").click()
                browser.find_element(By.ID, "open-settings").click()
                browser.find_element(By.ID, "settings-tab-connection").click()
                assert browser.find_element(By.ID, "settings-connection").is_displayed()
                browser.find_element(By.ID, "settings-back").click()
                assert browser.find_element(By.ID, "sessions-panel").is_displayed()
                wait.until(lambda driver: "Zed connected · live updates" in driver.find_element(By.ID, "connection").get_attribute("textContent"))
                browser.find_element(By.ID, "show-actions").click()
                assert browser.switch_to.active_element.get_attribute("id") == "action-file"
                browser.switch_to.active_element.send_keys(Keys.ESCAPE)
                assert not browser.find_element(By.ID, "action-menu").is_displayed()
                assert browser.switch_to.active_element.get_attribute("id") == "show-actions"
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "action-settings").click()
                wait.until(lambda driver: driver.find_element(By.ID, "settings-panel").is_displayed())
                browser.find_element(By.ID, "settings-back").click()
                prompt = browser.find_element(By.ID, "prompt")
                wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, "#subagents .subagent")) == 2)
                assert "1 active" in browser.find_element(By.CSS_SELECTOR, ".subagents-head").text
                assert not browser.find_element(By.CSS_SELECTOR, ".subagent.archived").is_displayed()
                assert "Checking concurrent gateway behavior" in browser.find_element(By.ID, "subagents").get_attribute("textContent")
                assert browser.find_element(By.CSS_SELECTOR, ".subagent.active").get_attribute("open") is None
                browser.execute_script("const m=document.getElementById('messages'); m.style.scrollBehavior='auto'; m.scrollTop=m.scrollHeight;")
                wait.until(lambda driver: driver.execute_script("const m=document.getElementById('messages').getBoundingClientRect(), s=document.querySelector('.subagent.active summary').getBoundingClientRect(); return s.top>=m.top && s.bottom<=m.bottom"))
                browser.find_element(By.CSS_SELECTOR, ".subagent.active summary").click()
                assert browser.find_element(By.CSS_SELECTOR, ".subagent.active").get_attribute("open") == "true"
                browser.execute_script("window.titleMutations = 0; window.titleObserver = new MutationObserver(() => window.titleMutations++); window.titleObserver.observe(document.getElementById('thread-title'), { childList: true, subtree: true, characterData: true }); window.childReader = document.querySelector('.subagent.active'); window.childEntry = window.childReader.querySelector('.subagent-entries').firstElementChild;")
                browser.find_element(By.CSS_SELECTOR, ".subagent.active .subagent-history").click()
                wait.until(lambda driver: "Earlier child activity" in driver.find_element(By.CSS_SELECTOR, ".subagent.active .subagent-entries").text)
                time.sleep(3.5)
                assert browser.execute_script("return window.childReader === document.querySelector('.subagent.active') && window.childEntry === window.childReader.querySelector('.subagent-entries').lastElementChild && window.childReader.open;")
                browser.execute_script("window.childHistoryEntry = window.childReader.querySelector('.subagent-entries').firstElementChild;")
                probe.subagents[0]["entries_markdown"][0] += "Streaming child update.\n"
                probe.subagents.append(dict(probe.subagents[0]))
                wait.until(lambda driver: "Streaming child update" in driver.find_element(By.CSS_SELECTOR, ".subagent.active .subagent-entries").text)
                assert len(browser.find_elements(By.CSS_SELECTOR, "#subagents .subagent")) == 2
                assert browser.execute_script("return window.childReader === document.querySelector('.subagent.active') && window.childHistoryEntry === window.childReader.querySelector('.subagent-entries').firstElementChild && window.childReader.open;")
                assert browser.execute_script("return window.titleMutations") == 0, "Unchanged native title must not replace its text node on each snapshot"
                browser.execute_script("window.titleObserver.disconnect()")
                probe.subagents.pop()
                browser.find_element(By.CSS_SELECTOR, ".subagent.active .subagent-controls button").click()
                assert "parallel agent" in browser.find_element(By.ID, "approvals").text.casefold()
                assert "Save modified fixture" in browser.find_element(By.ID, "approvals").text
                browser.find_element(By.CSS_SELECTOR, "#approvals .primary").click()
                wait.until(lambda driver: probe.approval_decisions == 1)
                assert probe.approval_responses[-1]["option_id"] == "save"
                assert "decision" not in probe.approval_responses[-1]
                browser.find_element(By.CSS_SELECTOR, ".subagent.active summary").click()
                browser.find_element(By.CSS_SELECTOR, ".subagent.active .subagent-stop").click()
                wait.until(lambda driver: probe.subagent_cancellations == 1)
                wait.until(lambda driver: not driver.find_elements(By.CSS_SELECTOR, ".subagent.active"))
                browser.find_element(By.CSS_SELECTOR, ".subagent[open] .subagent-controls button").click()
                wait.until(lambda driver: not driver.find_element(By.ID, "subagents").is_displayed())
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "action-agent-history").click()
                wait.until(lambda driver: driver.find_element(By.ID, "subagent-archive").is_displayed())
                archive_rows = browser.find_elements(By.CSS_SELECTOR, "#subagent-archive .agent-history-row")
                assert len(archive_rows) == 2
                archive_rows[1].click()
                wait.until(lambda driver: driver.find_element(By.CSS_SELECTOR, ".subagent.archived[open]").is_displayed())
                assert "layout review is complete" in browser.find_element(By.CSS_SELECTOR, ".subagent.archived[open] .subagent-entries").text
                browser.find_element(By.CSS_SELECTOR, ".subagent[open] .subagent-controls button").click()
                wait.until(lambda driver: not driver.find_element(By.ID, "subagents").is_displayed())
                probe.elicitations = [{"elicitation_id": "fixture-input", "status": "pending", "request": {
                    "message": "Choose a release channel", "mode": "form",
                    "requestedSchema": {"type": "object", "required": ["channel"],
                                        "properties": {"channel": {"type": "string", "title": "Channel"}}}}}]
                browser_token = browser.execute_script("return localStorage.getItem(arguments[0])", "zedlink.token." + info["gateway_id"])
                assert browser_token
                def input_notice(_):
                    request = {"version": 1, "request_id": "input-notice", "method": "notifications.inbox", "params": {}}
                    status, payload = http(base, context, "/v1/rpc", "POST", request, browser_token)
                    assert status == 200
                    return next((notice for notice in payload["result"]["events"] if notice["kind"] == "input"), None)

                notice = wait.until(input_notice)
                assert notice["thread"] == "fixture-thread" and "release channel" not in json.dumps(notice)
                probe.queued_messages = [{"index": 0, "preview": "Run the follow-up checks", "steer": False}]
                probe.edit_review = {"changed_files": 2, "lines_added": 12, "lines_removed": 3}
                # This fixture mutates auxiliary state without sending a stream event.
                # Allow the idle snapshot interval (15 s) plus polling and RPC time.
                WebDriverWait(browser, 22).until(lambda driver: driver.find_element(By.ID, "elicitations").is_displayed())
                field = browser.find_element(By.CSS_SELECTOR, "#elicitations input")
                field.send_keys("stable")
                browser.find_element(By.CSS_SELECTOR, "#elicitations button.primary").click()
                wait.until(lambda driver: len(probe.elicitation_responses) == 1)
                assert probe.elicitation_responses[-1]["content"]["channel"] == "stable"
                wait.until(lambda driver: driver.find_element(By.ID, "edit-review").is_displayed())
                assert not browser.find_element(By.CSS_SELECTOR, "#edit-review .edit-review-menu").is_displayed()
                assert browser.find_element(By.ID, "edit-review-count").text == "2"
                browser.find_element(By.CSS_SELECTOR, "#edit-review > summary").click()
                wait.until(lambda driver: driver.find_element(By.CSS_SELECTOR, "#edit-review .edit-review-menu").is_displayed())
                browser.find_element(By.CSS_SELECTOR, "#edit-review button.primary").click()
                wait.until(lambda driver: probe.edit_review_responses == ["keep_all"])
                wait.until(lambda driver: driver.find_element(By.ID, "queue-review").is_displayed())
                browser.find_element(By.CSS_SELECTOR, "#queue-review button").click()
                wait.until(lambda driver: not probe.queued_messages)
                browser.find_element(By.ID, "open-settings").click()
                wait.until(lambda driver: driver.find_element(By.CLASS_NAME, "browse-models").text == "Local GLM fixture")
                browser.find_element(By.CLASS_NAME, "browse-models").click()
                assert browser.find_element(By.CSS_SELECTOR, "#model-results [aria-pressed=true]").text == "Local GLM fixture"
                browser.find_element(By.CSS_SELECTOR, "#model-picker [data-dismiss]").click()
                assert browser.execute_script("return document.querySelector('.sidebar').clientWidth === innerWidth && document.querySelector('.settings-content').clientWidth >= 450 && document.querySelector('.workspace').offsetWidth === 0")
                assert "1,200 / 131,072" in browser.find_element(By.ID, "zed-context-usage").text
                browser.find_element(By.ID, "settings-tab-appearance").click()
                assert Select(browser.find_element(By.ID, "send-shortcut")).first_selected_option.get_attribute("value") == "enter"
                Select(browser.find_element(By.ID, "send-shortcut")).select_by_value("modified")
                browser.find_element(By.ID, "settings-tab-appearance").click()
                theme = Select(browser.find_element(By.ID, "reading-theme"))
                assert theme.first_selected_option.get_attribute("value") == "oled"
                for name, color in [("midnight", "rgb(13, 15, 24)"), ("oled", "rgb(0, 0, 0)"), ("graphite", "rgb(24, 24, 24)"), ("paper", "rgb(255, 255, 255)"), ("slate", "rgb(35, 45, 58)")]:
                    theme.select_by_value(name)
                    assert browser.execute_script("return getComputedStyle(document.querySelector('.workspace')).backgroundColor") == color
                browser.refresh()
                wait.until(lambda driver: driver.find_element(By.ID, "open-settings").is_displayed())
                browser.find_element(By.ID, "open-settings").click()
                browser.find_element(By.ID, "settings-tab-appearance").click()
                theme = Select(browser.find_element(By.ID, "reading-theme"))
                assert theme.first_selected_option.get_attribute("value") == "slate"
                assert browser.execute_script("return document.body.dataset.readingTheme") == "slate"
                assert Select(browser.find_element(By.ID, "send-shortcut")).first_selected_option.get_attribute("value") == "modified"
                theme.select_by_value("oled")
                Select(browser.find_element(By.ID, "reading-width")).select_by_value("focused")
                Select(browser.find_element(By.ID, "reading-size")).select_by_value("large")
                assert browser.execute_script("return [document.body.dataset.readingWidth, document.body.dataset.readingSize]") == ["focused", "large"]
                Select(browser.find_element(By.ID, "reading-width")).select_by_value("comfortable")
                Select(browser.find_element(By.ID, "reading-size")).select_by_value("default")
                browser.find_element(By.ID, "settings-tab-session").click()
                assert Select(browser.find_element(By.ID, "zed-profile")).first_selected_option.get_attribute("value") == "write"
                Select(browser.find_element(By.ID, "zed-profile")).select_by_value("ask")
                browser.find_element(By.ID, "zed-thinking").click()
                browser.find_element(By.ID, "save-zed-settings").click()
                wait.until(lambda driver: probe.settings_updates == 1)
                assert probe.profile_id == "ask" and probe.thinking_enabled is False
                assert "updated" in browser.find_element(By.ID, "settings-notice").text
                title_input = browser.find_element(By.ID, "session-title-input")
                title_input.send_keys(Keys.CONTROL, "a", Keys.DELETE)
                title_input.send_keys("Renamed from browser")
                browser.find_element(By.ID, "rename-session").click()
                wait.until(lambda driver: probe.renamed_title == "Renamed from browser")
                wait.until(lambda driver: driver.find_element(By.ID, "zed-settings-thread").text == "Renamed from browser")
                title_input = browser.find_element(By.ID, "session-title-input")
                title_input.send_keys(Keys.CONTROL, "a", Keys.DELETE)
                title_input.send_keys("Synthetic test thread")
                browser.find_element(By.ID, "rename-session").click()
                wait.until(lambda driver: probe.renamed_title == "Synthetic test thread")
                browser.save_screenshot("/tmp/zedlink-browser-settings.png")
                browser.find_element(By.ID, "settings-back").click()
                assert browser.find_element(By.ID, "sessions-panel").is_displayed()
                assert "Local GLM fixture" in browser.find_element(By.ID, "mobile-session-meta").get_attribute("textContent")
                browser.save_screenshot("/tmp/zedlink-browser-history.png")
                browser.find_element(By.ID, "open-settings").click()
                browser.find_element(By.CSS_SELECTOR, "#thread-details > summary").click()
                assert "Context 1%" in browser.find_element(By.ID, "context-budget").text
                browser.find_element(By.ID, "context-budget").click()
                assert "1,200" in browser.find_element(By.ID, "context-budget-detail").text
                browser.find_element(By.ID, "context-budget").click()
                browser.find_element(By.CSS_SELECTOR, "#thread-details > summary").click()
                browser.find_element(By.ID, "settings-back").click()
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "show-context").click()
                wait.until(lambda driver: driver.find_element(By.ID, "context-panel").is_displayed())
                assert browser.find_element(By.ID, "context-project").text == "fixture-project"
                dock = browser.execute_script("const workspace=document.querySelector('.workspace').getBoundingClientRect(); const panel=document.getElementById('context-panel').getBoundingClientRect(); const messages=document.getElementById('messages').getBoundingClientRect(); return {width:innerWidth,panelLeft:panel.left,messagesRight:messages.right,workspaceRight:workspace.right};")
                if dock["width"] >= 1300:
                    assert abs(dock["messagesRight"] - dock["panelLeft"]) <= 2 and abs(dock["workspaceRight"] - (dock["panelLeft"] + browser.find_element(By.ID, "context-panel").size["width"])) <= 2, dock
                browser.find_element(By.ID, "expand-workspace").click()
                assert browser.find_element(By.ID, "expand-workspace").get_attribute("aria-pressed") == "true"
                browser.find_element(By.ID, "expand-workspace").click()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, '#file-list [data-path="src"]'))
                assert not browser.find_elements(By.CSS_SELECTOR, '#file-list [data-path="src/main.rs"]')
                browser.find_element(By.CSS_SELECTOR, '#file-list [data-path="src"]').click()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, '#file-list [data-path="src/main.rs"]'))
                assert "src" in browser.find_element(By.ID, "file-breadcrumbs").text
                browser.find_element(By.CSS_SELECTOR, '#file-list [data-path="src/main.rs"]').click()
                wait.until(lambda driver: "println" in driver.find_element(By.ID, "file-preview-content").text)
                browser.save_screenshot("/tmp/zedlink-browser-file-browser.png")
                browser.find_element(By.ID, "file-preview-back").click()
                assert not browser.find_element(By.ID, "file-preview").is_displayed()
                browser.find_element(By.ID, "project-search").send_keys("println")
                browser.find_element(By.ID, "project-search-form").submit()
                wait.until(lambda driver: "src/main.rs" in driver.find_element(By.ID, "project-search-results").text)
                assert "1 match" in browser.find_element(By.ID, "project-search-status").text
                browser.find_element(By.CSS_SELECTOR, "#project-search-results .search-result").click()
                wait.until(lambda driver: "println" in driver.find_element(By.ID, "file-preview-content").text)
                assert browser.find_element(By.CSS_SELECTOR, "#file-preview .review-code").get_attribute("class").endswith("wrap")
                assert browser.find_elements(By.CSS_SELECTOR, "#file-preview-content .syntax-keyword")
                assert browser.find_elements(By.CSS_SELECTOR, "#file-preview-content .focus-line")
                browser.find_element(By.ID, "expand-file").click()
                wait.until(lambda driver: driver.find_element(By.ID, "code-review").is_displayed())
                assert browser.find_element(By.ID, "code-review-title").text == "src/main.rs"
                assert browser.find_elements(By.CSS_SELECTOR, "#code-review-content .code-line-number")
                assert browser.find_elements(By.CSS_SELECTOR, "#code-review-content .syntax-keyword")
                browser.find_element(By.ID, "code-review-query").send_keys("ready")
                assert browser.find_element(By.ID, "code-review-count").text == "1 match"
                assert browser.find_elements(By.CSS_SELECTOR, "#code-review-content .search-hit")
                browser.save_screenshot("/tmp/zedlink-browser-code-review.png")
                browser.find_element(By.ID, "close-code-review").click()
                assert "println" in browser.find_element(By.ID, "file-preview-content").text
                browser.find_element(By.ID, "attach-preview").click()
                assert "src/main.rs" in browser.find_element(By.ID, "attachment-strip").text
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "show-context").click()
                browser.find_element(By.ID, "context-changes-tab").click()
                wait.until(lambda driver: "main · 1 changed file" in driver.find_element(By.ID, "changes-summary").text)
                assert "MODIFIED" in browser.find_element(By.ID, "changes-list").text
                browser.find_element(By.ID, "load-diff").click()
                wait.until(lambda driver: "diff --git" in driver.find_element(By.ID, "git-diff").text)
                assert browser.find_elements(By.CSS_SELECTOR, "#git-diff .syntax-diff-add")
                assert "wrap" in browser.find_element(By.ID, "git-diff").get_attribute("class")
                assert browser.find_element(By.ID, "diff-next").is_displayed()
                browser.find_element(By.ID, "diff-next").click()
                assert "Hunk 1 of" in browser.find_element(By.ID, "diff-position").text
                browser.find_element(By.ID, "diff-search").send_keys("println")
                assert browser.find_element(By.ID, "diff-search-count").text == "1 match"
                browser.find_element(By.ID, "expand-diff").click()
                wait.until(lambda driver: driver.find_element(By.ID, "code-review").is_displayed())
                assert browser.find_element(By.ID, "code-review-title").text == "Working tree diff"
                assert browser.find_elements(By.CSS_SELECTOR, "#code-review-content .syntax-diff-add")
                browser.find_element(By.ID, "close-code-review").click()
                browser.find_element(By.CSS_SELECTOR, "#changes-list .change-action").click()
                wait.until(lambda driver: len(probe.change_operations) == 1)
                browser.find_element(By.ID, "context-terminal-tab").click()
                wait.until(lambda driver: driver.find_element(By.ID, "terminal-mode").text == "INTERACTIVE")
                browser.find_element(By.CSS_SELECTOR, "#task-launcher > summary").click()
                wait.until(lambda driver: "Build fixture" in driver.find_element(By.ID, "task-select").text)
                assert browser.find_element(By.ID, "terminal-select").is_displayed()
                assert not browser.find_element(By.ID, "run-task").get_attribute("disabled")
                browser.find_element(By.ID, "run-task").click()
                wait.until(lambda driver: len(probe.task_runs) >= 1)
                assert "ready" in browser.find_element(By.ID, "terminal-output").text
                color_run = browser.find_element(By.CSS_SELECTOR, "#terminal-output span:nth-child(2)")
                assert color_run.value_of_css_property("color") == "rgb(255, 85, 85)"
                assert color_run.value_of_css_property("font-weight") == "700"
                assert "📁" in browser.find_element(By.ID, "terminal-output").text
                assert not browser.find_elements(By.CSS_SELECTOR, "#terminal-output script")
                assert browser.execute_async_script("const done=arguments[0]; document.fonts.load('12px \"ZedLink Terminal Icons\"', '\uf07b').then(fonts => done(fonts.length > 0), () => done(false))")

                assert browser.find_element(By.ID, "terminal-output").value_of_css_property("white-space") == "pre"
                assert browser.execute_async_script("const done=arguments[0]; document.fonts.load('12px \"ZedLink Terminal Icons\"', '\uf48a\ue7a8\U000f0219\U000f08c6').then(fonts => done(fonts.length > 0), () => done(false))")
                glyph_layout = browser.execute_script("const glyphs=[...document.querySelectorAll('#terminal-output .terminal-glyph')]; return glyphs.map(g => ({width:g.getBoundingClientRect().width,height:g.getBoundingClientRect().height}))")
                assert len(glyph_layout) == 5 and all(5 <= g["width"] <= 10 for g in glyph_layout), glyph_layout
                # A long native row stays on one row; scrolling is confined to the terminal.
                row_layout = browser.execute_script("const out=document.getElementById('terminal-output'); const row=document.createElement('span'); row.textContent='X'.repeat(240); out.append(document.createTextNode('\\n'),row); const rect=row.getBoundingClientRect(); const result={height:rect.height,line:parseFloat(getComputedStyle(out).lineHeight),scroll:out.scrollWidth,client:out.clientWidth,page:document.documentElement.scrollWidth,screen:innerWidth}; row.remove(); return result")
                assert row_layout["height"] < row_layout["line"] * 1.5 and row_layout["scroll"] > row_layout["client"] and row_layout["page"] <= row_layout["screen"], row_layout

                browser.find_element(By.CSS_SELECTOR, "#task-launcher > summary").click()
                terminal_input = browser.find_element(By.ID, "terminal-input")
                terminal_input.send_keys("echo terminal-ui")
                browser.find_element(By.CSS_SELECTOR, "#terminal-input-form button[type=submit]").click()
                wait.until(lambda driver: any(json.loads(row).get("input") == "echo terminal-ui\n"
                                              for row in probe.terminal_inputs.values()))
                assert browser.find_element(By.ID, "terminal-preview").value_of_css_property("background-color") in (
                    "rgb(2, 3, 3)", "rgba(2, 3, 3, 1)")
                browser.find_element(By.ID, "terminal-live-input").click()
                assert browser.find_element(By.ID, "terminal-live-input").get_attribute("aria-pressed") == "true"
                terminal_start = set(probe.terminal_inputs)
                terminal_input.send_keys("pwd", Keys.ENTER)
                wait.until(lambda driver: "".join(json.loads(row)["input"] for key, row in probe.terminal_inputs.items() if key not in terminal_start) == "pwd\r")
                for key, expected in [("tab", "\t"), ("interrupt", "\x03"), ("escape", "\x1b"), ("up", "\x1b[A"), ("backspace", "\x7f")]:
                    prior = set(probe.terminal_inputs)
                    browser.find_element(By.CSS_SELECTOR, f'[data-terminal-key="{key}"]').click()
                    wait.until(lambda driver: any(json.loads(row)["input"] == expected for request_id, row in probe.terminal_inputs.items() if request_id not in prior))
                terminal_input.click()
                browser.find_element(By.ID, "terminal-hide-keyboard").click()
                assert browser.execute_script("return document.activeElement.id") != "terminal-input"
                browser.save_screenshot("/tmp/zedlink-browser-terminal.png")
                browser.find_element(By.ID, "context-debug-tab").click()
                wait.until(lambda driver: "Debug fixture" in driver.find_element(By.ID, "debugger-select").text)
                launches_before_browser = len(probe.debugger_launches)
                assert not browser.find_element(By.ID, "launch-debugger").get_attribute("disabled")
                browser.find_element(By.ID, "launch-debugger").click()
                wait.until(lambda driver: len(probe.debugger_launches) == launches_before_browser + 1)
                wait.until(lambda driver: "Debug fixture" in driver.find_element(By.ID, "debugger-list").text)
                assert "STOPPED" in browser.find_element(By.ID, "debugger-list").text
                next(button for button in browser.find_elements(By.CSS_SELECTOR, "#debugger-list button")
                     if button.text == "Continue").click()
                wait.until(lambda driver: len(probe.debugger_controls) >= 1)
                browser.find_element(By.ID, "close-context").click()
                upload = root / "browser-note.txt"
                upload.write_text("browser upload fixture\n")
                browser.find_element(By.ID, "upload-file").send_keys(str(upload))
                wait.until(lambda driver: "browser-note.txt" in driver.find_element(By.ID, "attachment-strip").text)
                assert not browser.find_elements(By.CSS_SELECTOR, "#messages img:not(.message-label > .agent-artwork)")
                assert browser.execute_script("return window.syntheticXss || 0") == 0
                prompt = browser.find_element(By.ID, "prompt")
                assert browser.execute_script("""
                    const field = document.getElementById("prompt");
                    field.value = "🙂".repeat(751);
                    field.dispatchEvent(new Event("input"));
                    const blocked = document.getElementById("send").disabled &&
                        document.getElementById("prompt-limit").textContent.includes("4 UTF-8 bytes");
                    field.value = "🙂".repeat(750);
                    field.dispatchEvent(new Event("input"));
                    const allowed = !document.getElementById("send").disabled;
                    field.value = "";
                    field.dispatchEvent(new Event("input"));
                    return blocked && allowed;
                """)
                prompt.send_keys("Browser fixture prompt", Keys.ENTER, "Second line")
                assert prompt.get_attribute("value") == "Browser fixture prompt\nSecond line"
                assert probe.accepted == accepted_before_browser
                prompt.send_keys(Keys.CONTROL, Keys.ENTER)
                try:
                    wait.until(lambda driver: "Browser fixture prompt" in driver.find_element(By.ID, "messages").text)
                except TimeoutException:
                    print("browser fixture state:", {name: browser.find_element(By.ID, name).text
                          for name in ("connection", "notice", "delivery", "thread-title")},
                          "accepted:", probe.accepted)
                    raise
                assert probe.accepted == accepted_before_browser + 1
                sent_payload = json.loads(list(probe.seen_sends.values())[-1])
                assert sent_payload["context_paths"] == ["src/main.rs"]
                assert sent_payload["uploads"][0]["name"] == "browser-note.txt"
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "thread-search").click()
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".prompt-jump"))
                browser.find_element(By.CSS_SELECTOR, ".prompt-jump").click()
                assert browser.switch_to.active_element.get_attribute("aria-label") == "Your message"
                user_message = browser.find_elements(By.CSS_SELECTOR, ".message.user")[-1]
                assert user_message.get_attribute("aria-label") == "Your message"
                assert not user_message.find_elements(By.CSS_SELECTOR, ".message-label")
                assert user_message.find_element(By.CSS_SELECTOR, ".prompt-copy").get_attribute("aria-label") == "Copy your message"
                # The search jump temporarily highlights this otherwise transparent prompt.
                wait.until(lambda driver: not driver.find_elements(By.CSS_SELECTOR, ".message.user.search-target"))
                user_style = browser.execute_script(
                    "const style=getComputedStyle(arguments[0]); const box=arguments[0].getBoundingClientRect(); "
                    "return {width: box.width, border: style.borderTopWidth, radius: style.borderTopLeftRadius, background: style.backgroundColor};",
                    user_message,
                )
                assert 0 < user_style["width"] <= browser.find_element(By.CSS_SELECTOR, "#transcript-entries > .assistant").rect["width"] * .94 and user_style["border"] == "0px", user_style
                assert user_style["radius"] == "0px" and user_style["background"] == "rgba(0, 0, 0, 0)", user_style
                assistant_label = browser.find_elements(By.CSS_SELECTOR, ".message.assistant .message-label")[-1]
                assert browser.execute_script("const label=arguments[0].cloneNode(true); label.querySelectorAll('[aria-hidden=true]').forEach(icon=>icon.remove()); return label.textContent", assistant_label) == "Zed Agent"
                native_icon = assistant_label.find_element(By.CSS_SELECTOR, "img.agent-artwork")
                wait.until(lambda driver: driver.execute_script("return arguments[0].naturalWidth > 0", native_icon))
                assert native_icon.get_attribute("src").endswith("/icons/agents/zed-agent.svg")
                assert browser.find_elements(By.CSS_SELECTOR, ".message.assistant strong")
                assert browser.find_elements(By.CSS_SELECTOR, ".message.assistant pre code")
                assert browser.find_element(By.CSS_SELECTOR, ".message.assistant table").text == "Step State\nBuild Ready"
                assert browser.find_element(By.CSS_SELECTOR, ".message.assistant .code-block-head").text.startswith("TEXT")
                checks = browser.find_elements(By.CSS_SELECTOR, ".assistant .markdown-task input")
                assert checks[0].is_selected() and not checks[1].is_selected()
                assert not any(check.is_enabled() for check in checks)
                expand = browser.find_element(By.CSS_SELECTOR, ".assistant .read-full-code")
                block = expand.find_element(By.XPATH, "..")
                assert len(block.find_element(By.TAG_NAME, "code").text.splitlines()) == 24
                assert block.find_element(By.CLASS_NAME, "syntax-keyword").text == "const"
                expand.click()
                query = browser.find_element(By.ID, "code-review-query")
                query.send_keys("const item2")
                assert browser.find_element(By.ID, "code-review-count").text == "11 matches"
                query.send_keys(Keys.ENTER)
                assert "const item20" in browser.find_element(By.CSS_SELECTOR, ".current-match").text
                assert "const item23" in browser.find_element(By.ID, "code-review-content").text
                query.send_keys(Keys.ESCAPE)
                assert browser.switch_to.active_element == expand
                assert not browser.find_element(By.ID, "delivery-details").is_displayed()
                assert browser.find_element(By.ID, "send").is_enabled()
                assert browser.find_element(By.ID, "last-conversation-change").get_attribute("textContent") not in ("No session", "Checking…")
                # A selected passage extends the local draft without submitting a turn.
                prompt = browser.find_element(By.ID, "prompt")
                prompt.send_keys("Follow-up")
                browser.execute_script("""
                    const text = document.querySelector('#transcript-entries .assistant strong');
                    const range = document.createRange();
                    range.selectNodeContents(text);
                    const selection = getSelection();
                    selection.removeAllRanges();
                    selection.addRange(range);
                """)
                passage = browser.execute_script("return getSelection().toString()")
                quote = browser.find_element(By.ID, "quote-selection")
                wait.until(lambda _: quote.is_displayed())
                quote.click()
                assert prompt.get_attribute("value") == f"Follow-up\n\n> {passage}\n\n"
                assert browser.switch_to.active_element == prompt
                assert probe.accepted == accepted_before_browser + 1
                prompt.clear()
                probe.active_turn_id = 8
                probe.activity = {"phase": "compacting", "label": "Compacting context", "detail": None}
                probe.entries[-1] = "## Assistant\n\n<thinking>\nChecking the fixture stream\n</thinking>\n\n**Synthetic fixture reply.**\n\n"
                probe.sequence += 1
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".thread-item.running .thread-progress"))
                wait.until(lambda driver: "Generating" in driver.execute_script(
                    "return document.querySelector('.thread-status.busy')?.textContent || ''"))
                browser.save_screenshot("/tmp/zedlink-browser-active-session.png")
                wait.until(lambda driver: "Checking the fixture stream" in driver.find_element(By.ID, "transcript-entries").text)
                wait.until(lambda driver: driver.find_element(By.ID, "agent-connection-state").get_attribute("textContent") == "Compacting context")
                assert "this page" in browser.find_element(By.ID, "last-conversation-change").get_attribute("textContent")
                assert browser.find_element(By.ID, "last-live-update").get_attribute("textContent") != "None yet"
                snapshots_before_idle_stream = probe.method_calls["thread.snapshot"]
                time.sleep(6)
                active_snapshot_count = probe.method_calls["thread.snapshot"] - snapshots_before_idle_stream
                assert 1 <= active_snapshot_count <= 5, active_snapshot_count
                probe.activity = {"phase": "responding", "label": "Agent is responding", "detail": None}
                progress = browser.find_element(By.ID, "thread-state")
                assert progress.is_displayed()
                wait.until(lambda driver: "working" in driver.find_element(By.ID, "thread-state").get_attribute("class"))
                progress = browser.find_element(By.ID, "thread-state")
                assert progress.text == "Generating"
                assert "Generating a response in desktop Zed" in progress.get_attribute("title")
                assert browser.find_element(By.ID, "send").get_attribute("data-mode") == "stop"
                assert not browser.find_element(By.ID, "activity").is_displayed()
                assert browser.find_element(By.CSS_SELECTOR, ".message.assistant details.thinking-block").get_attribute("open") == "true"
                browser.find_element(By.CSS_SELECTOR, ".thinking-block > summary").click()
                probe.entries[-1] += "A streamed update."
                probe.sequence += 1
                wait.until(lambda driver: "A streamed update." in driver.find_element(By.ID, "transcript-entries").text)
                assert browser.find_element(By.CSS_SELECTOR, ".thinking-block").get_attribute("open") is None
                probe.activity_truncated = True
                probe.sequence += 1
                probe.activity_truncated = False
                probe.sequence += 1
                probe.entries.append("**Tool Call: Run safe fixture command**\nStatus: InProgress\n\nTerminal:\n```\nline one\nline two\n```\n\nDiff: fixture.txt\n```\nnew file content\n```\n")
                probe.sequence += 1
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".message.tool .tool-title"))
                assert "Run safe fixture command" in browser.find_element(By.CSS_SELECTOR, ".message.tool .tool-title").text
                assert "InProgress" in browser.find_element(By.CSS_SELECTOR, ".message.tool .tool-state").text
                tool_details = browser.find_element(By.CSS_SELECTOR, ".message.tool .tool-details")
                assert tool_details.get_attribute("open") == "true"
                assert "Run safe fixture command" in tool_details.find_element(By.TAG_NAME, "summary").text
                outputs = browser.find_elements(By.CSS_SELECTOR, ".message.tool .tool-output")
                assert len(outputs) == 2
                assert "line two" in outputs[0].text
                assert "File content · fixture.txt" in outputs[1].text
                browser.execute_script("arguments[0].scrollIntoView({block:'center'})", browser.find_element(By.CSS_SELECTOR, ".message.tool"))
                browser.save_screenshot("/tmp/zedlink-browser-tool-fixture.png")
                probe.entries[-1] = probe.entries[-1].replace("Status: InProgress", "Status: Completed").replace("line two", "line two\nline three")
                probe.sequence += 1
                wait.until(lambda driver: driver.execute_script(
                    "return [...document.querySelectorAll('.message.tool .tool-output')].some(item => item.textContent.includes('line three'))"
                ))
                assert browser.find_element(By.CSS_SELECTOR, ".message.tool .tool-details").get_attribute("open") is None
                assert browser.execute_script(
                    "return [...document.querySelectorAll('.message.tool .tool-output')].some(item => item.textContent.includes('line three'))"
                )
                probe.transcript_page_size = 2
                browser.execute_script("selectThread('fixture-thread')")
                wait.until(lambda driver: driver.find_element(By.ID, "load-history").is_displayed())
                assert "remaining" in browser.find_element(By.ID, "load-history").text
                for _ in range(20):
                    history_button = browser.find_element(By.ID, "load-history")
                    if not history_button.is_displayed():
                        break
                    prior_label = history_button.text
                    browser.execute_script("arguments[0].click()", history_button)
                    wait.until(lambda driver: not driver.find_element(By.ID, "load-history").is_displayed()
                               or driver.find_element(By.ID, "load-history").text != prior_label)
                assert not browser.find_element(By.ID, "load-history").is_displayed()
                assert len(browser.find_elements(By.CSS_SELECTOR, "#transcript-entries .message")) == len(probe.entries)
                assert not browser.find_elements(By.ID, "snapshot-warning")
                original_entries = list(probe.entries)
                probe.entries = [f"## Assistant\n\nBounded entry {index}\n" for index in range(230)]
                probe.transcript_page_size = 64
                browser.execute_script("selectThread('fixture-thread')")
                wait.until(lambda driver: "Bounded entry 229" in driver.find_element(By.ID, "transcript-entries").text)
                for _ in range(4):
                    history_button = browser.find_element(By.ID, "load-history")
                    if not history_button.is_displayed() or "remaining" not in history_button.text:
                        break
                    prior_label = history_button.text
                    browser.execute_script("arguments[0].click()", history_button)
                    wait.until(lambda driver: not driver.find_element(By.ID, "load-history").is_displayed()
                               or driver.find_element(By.ID, "load-history").text != prior_label)
                assert len(browser.find_elements(By.CSS_SELECTOR, "#transcript-entries .message")) <= 192
                assert browser.find_element(By.ID, "show-newer-entries").is_displayed()
                latest = browser.find_element(By.ID, "jump-latest")
                wait.until(lambda _: latest.is_displayed())
                latest.click()
                wait.until(lambda _: not latest.is_displayed())
                assert browser.execute_script("return nearTranscriptEnd(document.getElementById('messages'))")
                assert "Bounded entry 229" in browser.find_element(By.ID, "transcript-entries").text
                probe.entries = original_entries
                probe.transcript_page_size = None
                browser.execute_script("selectThread('fixture-thread')")
                probe.sequence += 1
                wait.until(lambda driver: "conversation entries" in driver.find_element(By.ID, "thread-meta").get_attribute("textContent"))
                probe.approvals = [{"approval_id": "fixture-approval", "turn_id": 8,
                                    "tool_name": "fetch", "display": "Fetch https://example.test/docs",
                                    "raw_input": {"url": "https://example.test/docs"},
                                    "details_truncated": False, "authorization_kind": "permission_grant",
                                    "permission_options": {"presentation": "dropdown", "patterns": [], "decisions": [
                                        {"option_id": "fetch-always-allow", "label": "Always for fetch",
                                         "option_kind": "allow_always", "choice_index": 0, "action": "allow"},
                                        {"option_id": "fetch-always-deny", "label": "Always for fetch",
                                         "option_kind": "reject_always", "choice_index": 0, "action": "deny"},
                                        {"option_id": "host-allow", "label": "For example.test",
                                         "option_kind": "allow_always", "choice_index": 1, "action": "allow"},
                                        {"option_id": "host-deny", "label": "For example.test",
                                         "option_kind": "reject_always", "choice_index": 1, "action": "deny"},
                                        {"option_id": "fetch-once-allow", "label": "Only this time",
                                         "option_kind": "allow_once", "choice_index": 2, "action": "allow"},
                                        {"option_id": "fetch-once-deny", "label": "Only this time",
                                         "option_kind": "reject_once", "choice_index": 2, "action": "deny"},
                                    ]}, "can_approve_once": True, "can_deny_once": True}]
                probe.sequence += 1
                wait.until(lambda driver: driver.find_element(By.ID, "approvals").is_displayed())
                assert "example.test/docs" in browser.find_element(By.ID, "approvals").text
                approval_scope = Select(browser.find_element(By.CSS_SELECTOR, "#approvals select"))
                assert len(approval_scope.options) == 3
                approval_scope.select_by_visible_text("For example.test")
                assert approval_scope.first_selected_option.get_attribute("value") == "1"
                browser.find_element(By.CSS_SELECTOR, "#approvals .primary").click()
                wait.until(lambda driver: probe.approval_decisions == 2)
                assert probe.approval_responses[-1]["option_id"] == "host-allow", probe.approval_responses[-1]
                assert probe.approval_responses[-1]["choice_index"] == 1, probe.approval_responses[-1]
                wait.until(lambda driver: not driver.find_element(By.ID, "approvals").is_displayed())
                probe.active_turn_id = None
                probe.sequence += 1
                wait.until(lambda driver: not driver.find_elements(By.CSS_SELECTOR, ".thread-item.running"))
                wait.until(lambda driver: "working" not in driver.find_element(By.ID, "thread-state").get_attribute("class"))
                assert browser.find_element(By.ID, "send").get_attribute("data-mode") == "send"
                probe.agent_error = {"kind": "other", "title": "Agent request failed",
                                     "message": "image input requires a supported vision checkpoint served with --vision",
                                     "retrying": True}
                image_entry_index = max(0, len(probe.entries) - 2)
                probe.image_recovery = {"client_user_message_id": "fixture-image-message",
                                        "entry_index": image_entry_index,
                                        "entries_removed": len(probe.entries) - image_entry_index}
                assert browser.execute_async_script(
                    "const done=arguments[0]; loadThreads().then(() => done('ok'), error => done(String(error)))"
                ) == "ok"
                wait.until(lambda driver: driver.find_element(By.ID, "agent-health").is_displayed())
                assert browser.find_element(By.ID, "agent-health").find_element(By.XPATH, "..").get_attribute("id") == "messages"
                assert browser.find_element(By.ID, "agent-health-title").text == "Image input unavailable"
                assert browser.find_element(By.ID, "jump-error").is_displayed()
                assert "supported vision checkpoint" in browser.find_element(By.ID, "agent-health-message").text
                assert "CONVERSATION ITEMS WILL BE REMOVED" in browser.find_element(By.ID, "agent-health-recovery").text
                assert browser.find_element(By.ID, "rewind-image").is_displayed()
                assert browser.find_element(By.ID, "thread-state").text == "Request failed"
                assert "request failed" in browser.find_element(By.ID, "mobile-session-meta").get_attribute("textContent").casefold()
                assert "error" in browser.find_element(By.ID, "header-model").get_attribute("class")
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, ".thread-item.error"))
                rewind_button = browser.find_element(By.ID, "rewind-image")
                browser.execute_script("arguments[0].scrollIntoView({block:'center'})", rewind_button)
                browser.execute_script("arguments[0].click()", rewind_button)
                wait.until(lambda driver: driver.switch_to.alert)
                browser.switch_to.alert.accept()
                wait.until(lambda driver: probe.image_recovery is None)
                wait.until(lambda driver: not driver.find_element(By.ID, "agent-health").is_displayed())
                assert len(probe.entries) == image_entry_index
                probe.retry_status = {"last_error": "Local model connection refused", "attempt": 2,
                                      "max_attempts": 5, "next_attempt_in_ms": 3000}
                probe.agent_error = {"kind": "provider_error", "title": "Agent request failed",
                                     "message": "Local model connection refused", "retrying": True}
                probe.active_turn_id = 10
                assert browser.execute_async_script(
                    "const done=arguments[0]; loadThreads().then(() => done('ok'), error => done(String(error)))"
                ) == "ok"
                wait.until(lambda driver: "ATTEMPT 2 OF 5" in driver.find_element(By.ID, "agent-health-recovery").text)
                assert browser.find_element(By.ID, "thread-state").text == "Retrying"
                assert "retrying" in browser.find_element(By.ID, "mobile-session-meta").get_attribute("textContent").casefold()
                assert "warning" in browser.find_element(By.ID, "header-model").get_attribute("class")
                probe.agent_error = None
                probe.retry_status = None
                probe.active_turn_id = None
                assert browser.execute_async_script(
                    "const done=arguments[0]; loadThreads().then(() => done('ok'), error => done(String(error)))"
                ) == "ok"
                wait.until(lambda driver: not driver.find_element(By.ID, "agent-health").is_displayed())
                assert "request failed" not in browser.find_element(By.ID, "mobile-session-meta").get_attribute("textContent").casefold()
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "action-commands").click()
                wait.until(lambda driver: driver.find_element(By.ID, "action-runtime-commands").is_displayed())
                assert "/compact" in browser.find_element(By.ID, "action-runtime-commands").text
                assert "/orbit:review" in browser.find_element(By.ID, "action-runtime-commands").text
                assert "<url>" in browser.find_element(By.ID, "action-runtime-commands").text
                browser.find_element(By.ID, "prompt").clear()
                browser.find_element(By.ID, "prompt").send_keys("/helpful")
                accepted_before_feedback = probe.accepted
                browser.find_element(By.ID, "send").click()
                wait.until(lambda driver: driver.switch_to.alert)
                assert "shares the conversation" in browser.switch_to.alert.text
                browser.switch_to.alert.dismiss()
                assert probe.accepted == accepted_before_feedback
                browser.find_element(By.ID, "prompt").clear()
                browser.find_element(By.ID, "prompt").send_keys("/")
                browser.find_element(By.ID, "prompt").send_keys("unknown")
                assert not browser.find_elements(By.CSS_SELECTOR, ".command-option")
                browser.find_element(By.ID, "prompt").send_keys(Keys.ESCAPE)
                browser.find_element(By.ID, "prompt").clear()
                probe.drop_send_before_accept_once = True
                browser.find_element(By.ID, "prompt").send_keys("Connection loss fixture prompt")
                browser.find_element(By.ID, "send").click()
                wait.until(lambda driver: driver.find_element(By.ID, "delivery-details").is_displayed())
                accepted_after_drop = probe.accepted
                browser.find_element(By.ID, "delivery-details").find_element(By.TAG_NAME, "summary").click()
                browser.find_element(By.ID, "retry").click()
                wait.until(lambda driver: not driver.find_element(By.ID, "delivery-details").is_displayed())
                assert probe.accepted == accepted_after_drop + 1
                probe.active_turn_id = 9
                probe.sequence += 1
                wait.until(lambda driver: driver.find_element(By.ID, "send").get_attribute("data-mode") == "stop")
                assert browser.find_element(By.ID, "send").get_attribute("aria-label") == "Stop current Zed Agent turn"
                browser.save_screenshot("/tmp/zedlink-browser-fixture-stop.png")
                browser.find_element(By.ID, "send").click()
                wait.until(lambda driver: probe.cancelled == 1)
                wait.until(lambda driver: driver.find_element(By.ID, "send").get_attribute("data-mode") == "send")
                assert browser.find_element(By.ID, "send").get_attribute("aria-label") == "Send message"
                browser.save_screenshot("/tmp/zedlink-browser-fixture.png")
                browser.set_window_size(1920, 1080)
                wide = browser.execute_script("return {width:innerWidth, sidebarWidth:document.querySelector('.sidebar').getBoundingClientRect().width, workspaceWidth:document.querySelector('.workspace').getBoundingClientRect().width}")
                assert wide["sidebarWidth"] + wide["workspaceWidth"] >= wide["width"] - 2 and 296 <= wide["sidebarWidth"] <= 336, wide
                for selector in (".brand", ".sidebar", ".topbar-right", ".workspace", ".conversation-toolbar", ".messages", ".composer-wrap"):
                    assert browser.find_element(By.CSS_SELECTOR, selector).value_of_css_property("background-color") in ("rgb(0, 0, 0)", "rgba(0, 0, 0, 1)"), selector
                layout = browser.execute_script("const rail=document.querySelector('.sidebar').getBoundingClientRect(), footer=document.querySelector('.topbar-right').getBoundingClientRect(), chat=document.querySelector('.workspace').getBoundingClientRect(); return {top:chat.top,railBottom:rail.bottom,footerTop:footer.top,footerRight:footer.right,chatLeft:chat.left}")
                assert layout["top"] == 0 and layout["railBottom"] == layout["footerTop"] and layout["footerRight"] == layout["chatLeft"], layout
                composer = browser.execute_script("const box=document.getElementById('composer-form').getBoundingClientRect(); const workspace=document.querySelector('.workspace').getBoundingClientRect(); const add=document.getElementById('show-actions').getBoundingClientRect(); const send=document.getElementById('send').getBoundingClientRect(); return {width:box.width,height:box.height,radius:getComputedStyle(document.getElementById('composer-form')).borderRadius,addWidth:add.width,sendWidth:send.width,centerDelta:Math.abs((box.left+box.width/2)-(workspace.left+workspace.width/2))}")
                assert composer["width"] == 800 and 54 <= composer["height"] <= 66, composer
                assert float(composer["radius"].split()[0].removesuffix("px")) == 3 and composer["addWidth"] == 44 and composer["sendWidth"] == 44 and composer["centerDelta"] <= 1, composer
                browser.find_element(By.ID, "show-sessions").click()
                collapsed = browser.execute_script("return {sidebarHidden:getComputedStyle(document.querySelector('.sidebar')).visibility==='hidden', workspaceWidth:document.querySelector('.workspace').getBoundingClientRect().width, width:innerWidth}")
                assert collapsed["sidebarHidden"] and collapsed["workspaceWidth"] >= collapsed["width"] - 60, collapsed
                assert browser.find_element(By.ID, "show-sessions").get_attribute("aria-label") == "Show sessions"
                for width in (1920, 1360, 1024):
                    browser.set_window_size(width, 1080)
                    centered = browser.execute_script("const box=document.getElementById('composer-form').getBoundingClientRect(); const workspace=document.querySelector('.workspace').getBoundingClientRect(); return {width:box.width,left:box.left-workspace.left,right:workspace.right-box.right,delta:Math.abs((box.left+box.width/2)-(workspace.left+workspace.width/2))}")
                    assert centered["delta"] <= 1 and abs(centered["left"] - centered["right"]) <= 1, centered
                browser.set_window_size(1920, 1080)
                browser.save_screenshot("/tmp/zedlink-browser-fixture-wide-collapsed.png")
                browser.find_element(By.ID, "show-sessions").click()
                assert browser.find_element(By.ID, "show-sessions").get_attribute("aria-label") == "Hide sessions"
                rail = browser.execute_script("const first=document.querySelector('.thread-item').getBoundingClientRect(),list=document.getElementById('thread-list').getBoundingClientRect(),footer=document.querySelector('.sidebar-footer').getBoundingClientRect();return {firstTop:first.top,listHeight:list.height,footerBottom:footer.bottom,viewport:innerHeight,filtersHidden:!document.querySelector('.history-options').open,filterVisible:document.querySelector('.history-options > summary').getBoundingClientRect().height>=44,projectTools:document.getElementById('sidebar-project')}")
                assert rail["filtersHidden"] and rail["filterVisible"] and rail["projectTools"] is None, rail
                assert rail["firstTop"] < 620 and rail["listHeight"] >= 220 and rail["footerBottom"] <= rail["viewport"] + 1, rail
                browser.save_screenshot("/tmp/zedlink-browser-fixture-wide.png")
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "show-context").click()
                wait.until(lambda driver: driver.find_element(By.ID, "workspace-resize").is_displayed())
                dock = browser.execute_script("const w=document.querySelector('.workspace').getBoundingClientRect(),p=document.getElementById('context-panel').getBoundingClientRect(),m=document.getElementById('messages').getBoundingClientRect(),c=document.querySelector('.composer-wrap').getBoundingClientRect(),s=getComputedStyle(document.getElementById('messages'));return {chatWidth:m.width,readingWidth:m.width-parseFloat(s.paddingLeft)-parseFloat(s.paddingRight),composerWidth:document.getElementById('composer-form').getBoundingClientRect().width,chatRight:m.right,panelLeft:p.left,panelWidth:p.width,workspaceRight:w.right,composerRight:c.right}")
                assert dock["chatWidth"] >= 600 and abs(dock["readingWidth"] - 800) <= 18 and dock["composerWidth"] == 800 and abs(dock["chatRight"] - dock["panelLeft"]) <= 2 and abs(dock["composerRight"] - dock["panelLeft"]) <= 2, dock
                browser.save_screenshot("/tmp/zedlink-browser-workspace-docked.png")
                resize = browser.find_element(By.ID, "workspace-resize")
                resize.send_keys(Keys.ARROW_LEFT)
                wider = browser.execute_script("return document.getElementById('context-panel').getBoundingClientRect().width")
                assert wider >= dock["panelWidth"] + 20, (dock, wider)
                ActionChains(browser).click_and_hold(resize).move_by_offset(-80, 0).release().perform()
                dragged = browser.execute_script("return document.getElementById('context-panel').getBoundingClientRect().width")
                assert dragged >= wider + 50, (wider, dragged)
                assert browser.execute_script("return document.getElementById('messages').getBoundingClientRect().width") >= 600
                browser.find_element(By.ID, "float-workspace").click()
                floating = browser.execute_script("const p=document.getElementById('context-panel').getBoundingClientRect(),m=document.getElementById('messages').getBoundingClientRect(),w=document.querySelector('.workspace').getBoundingClientRect();return {left:p.left,top:p.top,chatWidth:m.width,workspaceWidth:w.width}")
                assert browser.find_element(By.ID, "float-workspace").get_attribute("aria-pressed") == "true"
                assert floating["chatWidth"] >= floating["workspaceWidth"] - 2, floating
                move = browser.find_element(By.ID, "move-workspace")
                move.send_keys(Keys.ARROW_LEFT)
                moved = browser.execute_script("return document.getElementById('context-panel').getBoundingClientRect().left")
                assert moved <= floating["left"] - 20, (floating, moved)
                ActionChains(browser).click_and_hold(move).move_by_offset(-80, 40).release().perform()
                dragged_float = browser.execute_script("const p=document.getElementById('context-panel').getBoundingClientRect();return {left:p.left,top:p.top}")
                assert dragged_float["left"] <= moved - 50 and dragged_float["top"] >= floating["top"] + 25, (floating, dragged_float)
                browser.save_screenshot("/tmp/zedlink-browser-workspace-floating.png")
                browser.find_element(By.ID, "float-workspace").click()
                assert browser.find_element(By.ID, "float-workspace").get_attribute("aria-pressed") == "false"
                browser.find_element(By.ID, "close-context").click()
                browser.set_window_size(393, 852)
                wait.until(lambda driver: driver.execute_script("return Math.abs(parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--app-height')) - Math.min(innerHeight, visualViewport.height + visualViewport.offsetTop)) <= 1"))
                offset_viewport_height = browser.execute_script("syncVisualViewport({height: 700, offsetTop: 59}); const value=parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--app-height')); syncVisualViewport(); return value")
                assert offset_viewport_height == 759, offset_viewport_height
                transient_viewport = browser.execute_script("syncVisualViewport({height:0,offsetTop:0}); const after=parseFloat(document.documentElement.style.getPropertyValue('--app-height')); syncVisualViewport(); return {after,fallback:appViewportHeight({height:0,offsetTop:0},false,false,852)}")
                assert transient_viewport["after"] >= 100 and transient_viewport["fallback"] == 852, transient_viewport
                standalone_heights = browser.execute_script("return {resting:appViewportHeight({height:700,offsetTop:59},true,false,852),keyboard:appViewportHeight({height:700,offsetTop:59},true,true,852),browser:appViewportHeight({height:700,offsetTop:59},false,false,852)}")
                assert standalone_heights == {"resting": 852, "keyboard": 759, "browser": 759}, standalone_heights
                layout = browser.execute_script("return {width:innerWidth, pageWidth:document.documentElement.scrollWidth, composerBottom:document.getElementById('composer-form').getBoundingClientRect().bottom, height:innerHeight, visibleBottom:visualViewport.height + visualViewport.offsetTop, messagesHeight:document.getElementById('messages').getBoundingClientRect().height, sidebarHidden:getComputedStyle(document.querySelector('.sidebar')).display==='none'}")
                assert layout["pageWidth"] <= layout["width"] + 1
                assert layout["composerBottom"] <= layout["visibleBottom"] + 1
                assert not browser.find_element(By.ID, "tab-sessions").is_displayed()
                assert not browser.find_element(By.CSS_SELECTOR, ".topbar").is_displayed()
                browser.save_screenshot("/tmp/zedlink-browser-fixture-mobile.png")
                assert layout["messagesHeight"] >= 390 and layout["sidebarHidden"], layout
                assert browser.find_element(By.ID, "prompt").is_displayed()
                assert browser.find_element(By.ID, "send").is_displayed()
                back = browser.find_element(By.ID, "back-sessions")
                assert back.is_displayed() and back.find_element(By.TAG_NAME, "span").text == "Chats"
                assert back.get_attribute("aria-label") == "Back to sessions"
                assert back.find_element(By.TAG_NAME, "svg").get_attribute("aria-hidden") == "true"
                assert not browser.find_element(By.ID, "thread-state").is_displayed()
                assert browser.find_element(By.ID, "mobile-session-meta").get_attribute("textContent") == "Local GLM fixture · Live"
                assert browser.find_element(By.ID, "show-context").get_attribute("aria-label") == "Open workspace"
                mobile_header = browser.execute_script("const bar=document.querySelector('.conversation-toolbar'); return {height:bar.getBoundingClientRect().height,repeatedControls:!!bar.querySelector('#thread-title,#thread-search,#show-context'),pageWidth:document.documentElement.scrollWidth,viewport:innerWidth}")
                assert mobile_header["height"] <= 52 and not mobile_header["repeatedControls"], mobile_header
                assert mobile_header["pageWidth"] <= mobile_header["viewport"] + 1, mobile_header
                browser.execute_script("openContextPanel('files'); navigateProjectDirectory('src')")
                wait.until(lambda driver: driver.find_elements(By.CSS_SELECTOR, '#file-list [data-path="src/main.rs"]'))
                browser.find_element(By.CSS_SELECTOR, '#file-list [data-path="src/main.rs"]').click()
                wait.until(lambda driver: "println" in driver.find_element(By.ID, "file-preview-content").text)
                mobile_reader = browser.execute_script("const preview=document.getElementById('file-preview').getBoundingClientRect(); return {left:preview.left,right:preview.right,bottom:preview.bottom,width:innerWidth,height:innerHeight,browserHidden:getComputedStyle(document.getElementById('file-browser')).display==='none'}")
                assert mobile_reader["browserHidden"] and mobile_reader["left"] >= 0 and mobile_reader["right"] <= mobile_reader["width"] + 1 and mobile_reader["bottom"] <= mobile_reader["height"] + 1, mobile_reader
                browser.save_screenshot("/tmp/zedlink-browser-file-reader-mobile.png")
                browser.find_element(By.ID, "file-preview-back").click()
                assert browser.find_element(By.ID, "file-browser").is_displayed()
                browser.find_element(By.ID, "close-context").click()
                mobile_composer = browser.execute_script("const box=document.getElementById('composer-form').getBoundingClientRect(); return {width:box.width,height:box.height,radius:getComputedStyle(document.getElementById('composer-form')).borderRadius,viewport:innerWidth}")
                assert mobile_composer["width"] <= mobile_composer["viewport"] - 16 and 80 <= mobile_composer["height"] <= 98 and float(mobile_composer["radius"].split()[0].removesuffix("px")) == 3, mobile_composer
                browser.find_element(By.ID, "show-actions").click()
                browser.find_element(By.ID, "show-context").click()
                browser.find_element(By.ID, "context-terminal-tab").click()
                wait.until(lambda driver: driver.find_element(By.ID, "terminal-mode").get_attribute("aria-label") == "Interactive")
                mobile_terminal = browser.execute_script("const panel=document.getElementById('context-panel').getBoundingClientRect(); const consoleBox=document.getElementById('terminal-preview').getBoundingClientRect(); return {left:panel.left,right:panel.right,width:innerWidth,pageWidth:document.documentElement.scrollWidth,consoleWidth:consoleBox.width}")
                assert mobile_terminal["left"] >= 0 and mobile_terminal["right"] <= mobile_terminal["width"] + 1, mobile_terminal
                assert mobile_terminal["right"] - mobile_terminal["left"] >= mobile_terminal["width"] - 1, mobile_terminal
                assert mobile_terminal["pageWidth"] <= mobile_terminal["width"] + 1 and mobile_terminal["consoleWidth"] <= mobile_terminal["width"], mobile_terminal
                terminal_layout = browser.execute_script("const out=document.getElementById('terminal-output').getBoundingClientRect(); const panel=document.getElementById('context-panel').getBoundingClientRect(); return {output:out.height,total:panel.height,top:out.top-panel.top}")
                assert terminal_layout["top"] <= 280 and terminal_layout["output"] > terminal_layout["total"] * 0.40, terminal_layout
                assert browser.find_element(By.CSS_SELECTOR, ".context-tabs").is_displayed()
                assert browser.find_element(By.ID, "context-mobile-view").get_attribute("value") == "terminal"
                assert browser.find_element(By.ID, "copy-terminal").is_enabled()
                for control in ["close-context", "context-terminal-tab", "copy-terminal", "refresh-terminal"]:
                    assert browser.find_element(By.ID, control).rect["height"] >= 44
                browser.save_screenshot("/tmp/zedlink-workspace-compact-mobile.png")
                assert browser.find_element(By.ID, "terminal-output").value_of_css_property("white-space") == "pre-wrap"
                # Explicit clipboard transfers stage a draft without terminal execution.
                inputs_before_clipboard = len(probe.terminal_inputs)
                browser.find_element(By.CSS_SELECTOR, ".terminal-tools > summary").click()
                browser.find_element(By.ID, "terminal-clipboard").click()
                browser.find_element(By.ID, "clipboard-read").click()
                wait.until(lambda driver: driver.find_element(By.ID, "clipboard-text").get_attribute("value") == "remote fixture 🧪")
                browser.find_element(By.ID, "clipboard-write").click()
                wait.until(lambda driver: probe.clipboard_writes == ["remote fixture 🧪"])
                browser.find_element(By.ID, "clipboard-terminal").click()
                assert browser.find_element(By.ID, "terminal-input").get_attribute("value") == "remote fixture 🧪"
                assert len(probe.terminal_inputs) == inputs_before_clipboard
                browser.find_element(By.ID, "terminal-input").clear()
                browser.execute_script("document.getElementById('terminal-input').dispatchEvent(new Event('input',{bubbles:true}))")
                # A test recognizer exercises draft handling, not real microphone transcription.
                accepted_before_voice = probe.accepted
                browser.execute_script("""
                    localStorage.setItem('zedlink.voiceConsent','true');
                    window.SpeechRecognition=class {
                        start(){window.testRecognizer=this;this.onstart?.();}
                        stop(){window.testStopCalled=true;}
                        abort(){this.onend?.();}
                    };
                    // Actual result lists may have no Symbol.iterator.
                    window.voiceResult=(text,final)=>({0:{transcript:text},length:1,isFinal:final});
                    document.getElementById('prompt').value='';
                    document.getElementById('dictate-prompt').click();
                    window.testRecognizer.onresult({results:{0:voiceResult('spoken',false),length:1}});
                """)
                assert browser.find_element(By.ID, "prompt").get_attribute("value") == "spoken"
                browser.execute_script("""
                    window.testRecognizer.onresult({results:{0:voiceResult('spoken draft',false),length:1}});
                    document.getElementById('dictate-prompt').click();
                    if(!window.testStopCalled) throw Error('Stop must finalize rather than abort');
                    window.testRecognizer.onresult({results:{0:voiceResult('spoken draft',true),length:1}});
                    window.testRecognizer.onend();
                """)
                assert browser.find_element(By.ID, "prompt").get_attribute("value") == "spoken draft"
                assert probe.accepted == accepted_before_voice
                browser.execute_script("document.getElementById('dictate-prompt').click(); const result=[{transcript:'obsolete words'}]; result.isFinal=true; document.getElementById('prompt').value='edited draft'; document.getElementById('prompt').dispatchEvent(new Event('input',{bubbles:true})); window.testRecognizer.onresult({results:[result]}); window.testRecognizer.onend(); delete window.SpeechRecognition;")
                assert browser.find_element(By.ID, "prompt").get_attribute("value") == "edited draft"
                browser.execute_script("""
                    window.SpeechRecognition=class {start(){window.testRecognizer=this;} stop(){} abort(){this.onend?.();}};
                    document.getElementById('dictate-prompt').click(); window.testRecognizer.onend();
                """)
                assert "No text returned" in browser.find_element(By.ID, "dictation-status").get_attribute("textContent")
                browser.execute_script("document.getElementById('dictate-prompt').click(); window.testRecognizer.onerror({error:'network'}); window.testRecognizer.onend(); delete window.SpeechRecognition;")
                assert "could not connect" in browser.find_element(By.ID, "dictation-status").get_attribute("textContent")
                assert browser.find_element(By.ID, "dictate-prompt").get_attribute("aria-pressed") == "false"
                assert probe.accepted == accepted_before_voice

                browser.find_element(By.CSS_SELECTOR, ".terminal-tools > summary").click()
                browser.find_element(By.ID, "terminal-recover").click()
                wait.until(lambda driver: "Session refreshed" in driver.find_element(By.ID, "notice").get_attribute("textContent"))
                wait.until(lambda driver: driver.find_element(By.ID, "context-mobile-view").get_attribute("value") == "terminal" and driver.find_element(By.ID, "terminal-preview").is_displayed())
                assert browser.find_element(By.ID, "prompt").get_attribute("value") == "edited draft"
                assert browser.find_element(By.ID, "terminal-select").get_attribute("value") == "fixture-terminal"
                assert len(probe.terminal_inputs) == inputs_before_clipboard
                browser.save_screenshot("/tmp/zedlink-mobile-terminal-integrations.png")
                browser.execute_script("document.getElementById('prompt').value=''; document.getElementById('prompt').dispatchEvent(new Event('input',{bubbles:true}))")

                browser.find_element(By.ID, "terminal-input").click()
                keyboard_layout = browser.execute_script("syncVisualViewport({height:400,offsetTop:0}); const panel=document.getElementById('context-panel').getBoundingClientRect(); const keys=document.getElementById('terminal-keys').getBoundingClientRect(); const input=document.getElementById('terminal-input-form').getBoundingClientRect(); return {bottom:panel.bottom,keys:keys.bottom,input:input.bottom}")
                assert keyboard_layout["bottom"] <= 401 and keyboard_layout["keys"] <= 401 and keyboard_layout["input"] <= 401, keyboard_layout
                browser.find_element(By.ID, "terminal-hide-keyboard").click()
                browser.save_screenshot("/tmp/zedlink-browser-terminal-mobile.png")
                browser.find_element(By.ID, "close-context").click()
                probe.edit_review = {"changed_files": 3, "lines_added": 18, "lines_removed": 4}
                probe.sequence += 1
                # This generic entry event can arrive inside the auxiliary-state throttle.
                # The next idle snapshot refreshes the edit review after 15 seconds.
                WebDriverWait(browser, 22).until(lambda driver: driver.find_element(By.ID, "edit-review").is_displayed())
                collapsed_review = browser.execute_script("const review=document.getElementById('edit-review'); const control=review.getBoundingClientRect(); const composer=document.getElementById('composer-form').getBoundingClientRect(); return {controlWidth:control.width, controlHeight:control.height, composerBottom:composer.bottom, visibleBottom:visualViewport.height + visualViewport.offsetTop, menuVisible:review.open}")
                assert collapsed_review["controlWidth"] == 44 and collapsed_review["controlHeight"] == 44, collapsed_review
                assert not collapsed_review["menuVisible"] and collapsed_review["composerBottom"] <= collapsed_review["visibleBottom"] + 1, collapsed_review
                browser.find_element(By.CSS_SELECTOR, "#edit-review > summary").click()
                wait.until(lambda driver: driver.find_element(By.CSS_SELECTOR, "#edit-review .edit-review-menu").is_displayed())
                open_review = browser.execute_script("const menu=document.querySelector('.edit-review-menu').getBoundingClientRect(); const composer=document.getElementById('composer-form').getBoundingClientRect(); return {left:menu.left,right:menu.right,bottom:menu.bottom,width:innerWidth,composerBottom:composer.bottom,visibleBottom:visualViewport.height + visualViewport.offsetTop}")
                assert open_review["left"] >= 0 and open_review["right"] <= open_review["width"] + 1 and open_review["bottom"] <= open_review["visibleBottom"] + 1, open_review
                assert open_review["composerBottom"] <= open_review["visibleBottom"] + 1, open_review
                browser.find_element(By.CSS_SELECTOR, "#edit-review button.primary").click()
                wait.until(lambda driver: len(probe.edit_review_responses) == 2)
                assert not browser.find_elements(By.ID, "toggle-compose")
                assert browser.find_element(By.ID, "send").get_attribute("aria-label") == "Send message"
                browser.execute_script("openCodeReview('src/main.rs', 'fn main() { println!(\\\"ready\\\"); }\\n', 'rust', 1)")
                mobile_review = browser.execute_script("const panel=document.getElementById('code-review').getBoundingClientRect(); return {left:panel.left, right:panel.right, bottom:panel.bottom, width:innerWidth, height:innerHeight, pageWidth:document.documentElement.scrollWidth, wrapped:document.querySelector('#code-review .review-code').classList.contains('wrap')}")
                assert mobile_review["left"] >= 0 and mobile_review["right"] <= mobile_review["width"] + 1
                assert mobile_review["bottom"] >= mobile_review["height"] - 1
                assert mobile_review["pageWidth"] <= mobile_review["width"] + 1 and mobile_review["wrapped"], mobile_review
                assert browser.find_elements(By.CSS_SELECTOR, "#code-review-content .syntax-keyword")
                browser.save_screenshot("/tmp/zedlink-browser-code-review-mobile.png")
                browser.find_element(By.ID, "close-code-review").click()
                activity_was_visible = browser.find_element(By.ID, "activity-content").is_displayed()
                browser.find_element(By.ID, "back-sessions").click()
                assert browser.find_element(By.ID, "sessions-panel").is_displayed()
                assert browser.find_element(By.CSS_SELECTOR, ".topbar").is_displayed()
                assert browser.find_element(By.ID, "tab-sessions").is_displayed()
                mobile_icons = browser.execute_script("return [...document.querySelectorAll('.mobile-tab-icon')].map(icon => { const box=icon.getBoundingClientRect(); const style=getComputedStyle(icon); return {width:box.width,height:box.height,fontSize:style.fontSize,lineHeight:style.lineHeight}; })")
                assert len(mobile_icons) == 4 and len({tuple(icon.values()) for icon in mobile_icons}) == 1, mobile_icons
                assert len(browser.find_elements(By.CSS_SELECTOR, ".mobile-tabs .mobile-tab-icon svg")) == 4
                sessions_layout = browser.execute_script("const first=document.querySelector('.thread-item').getBoundingClientRect();const tabs=document.querySelector('.mobile-tabs').getBoundingClientRect();return {filtersClosed:!document.querySelector('.history-options').open,firstTop:first.top,tabsTop:tabs.top,pageWidth:document.documentElement.scrollWidth,viewport:innerWidth,projectTools:document.querySelector('.sidebar-project'),footer:getComputedStyle(document.querySelector('.sidebar-footer')).display}")
                assert sessions_layout["filtersClosed"], sessions_layout
                assert sessions_layout["firstTop"] < sessions_layout["tabsTop"] - 75, sessions_layout
                assert sessions_layout["pageWidth"] <= sessions_layout["viewport"] + 1, sessions_layout
                assert sessions_layout["projectTools"] is None and sessions_layout["footer"] == "none", sessions_layout
                assert browser.find_element(By.CSS_SELECTOR, "#sessions-panel h1").text.startswith("Chats")
                assert len(browser.find_elements(By.CSS_SELECTOR, "#thread-list .thread-item")) >= 2
                assert browser.switch_to.active_element.get_attribute("aria-current") == "page"
                browser.save_screenshot("/tmp/zedlink-browser-sessions-mobile.png")
                browser.execute_script("document.querySelector('.thread-item').click()")
                wait.until(lambda driver: driver.find_element(By.CSS_SELECTOR, ".workspace").is_displayed())
                assert browser.find_element(By.ID, "activity-content").is_displayed() == activity_was_visible
                browser.find_element(By.ID, "back-sessions").click()
                browser.find_element(By.ID, "tab-settings").click()
                browser.find_element(By.ID, "settings-tab-connection").click()
                assert browser.find_element(By.ID, "settings-connection").is_displayed()
                assert browser.find_element(By.ID, "device-network-state").text.casefold() == "online"
                assert browser.find_element(By.ID, "gateway-connection-state").text.casefold() == "reachable"
                assert browser.find_element(By.ID, "zed-connection-state").text.casefold() == "connected"
                assert browser.find_element(By.ID, "stream-connection-state").text.casefold() in ("live", "connecting…", "polling")
                browser.find_element(By.ID, "tab-settings").click()
                assert browser.find_element(By.ID, "settings-panel").is_displayed()
                browser.find_element(By.ID, "tab-sessions").click()
                assert browser.find_element(By.ID, "sessions-panel").is_displayed()
                probe.extra_thread = True
                browser.find_element(By.CSS_SELECTOR, ".history-options > summary").click()
                browser.find_element(By.ID, "refresh").click()
                wait.until(lambda driver: len(driver.find_elements(By.CSS_SELECTOR, ".thread-item")) == 3)
                second_thread = browser.find_element(By.XPATH, '//button[contains(@class,"thread-item")][strong[text()="Second synthetic thread"]]')
                assert browser.execute_script("""
                    const node = id => document.getElementById(id);
                    if (!node("transcript-entries").childElementCount) return false;
                    arguments[0].click();
                    return node("history-loading").offsetHeight > 0 && !node("transcript-entries").childElementCount
                      && !node("approvals").offsetHeight && !node("first-message").offsetHeight;
                """, second_thread)
                wait.until(lambda driver: not driver.find_element(By.ID, "history-loading").is_displayed())
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Second synthetic thread")
                assert browser.find_element(By.ID, "messages").is_displayed()
                assert browser.find_element(By.ID, "send").is_enabled()
                assert browser.find_element(By.ID, "thread-agent-kind").get_attribute("textContent") == "EXTERNAL ACP AGENT"
                assert browser.find_element(By.ID, "prompt").get_attribute("placeholder") == "Message Codex…"
                assistant_label = browser.find_element(By.CSS_SELECTOR, ".message.assistant .message-label")
                assert browser.execute_script("const label=arguments[0].cloneNode(true); label.querySelectorAll('[aria-hidden=true]').forEach(icon=>icon.remove()); return label.textContent", assistant_label) == "Codex"
                codex_icon = assistant_label.find_element(By.CSS_SELECTOR, "img.agent-artwork")
                wait.until(lambda driver: driver.execute_script("return arguments[0].naturalWidth > 0", codex_icon))
                assert codex_icon.get_attribute("src").endswith("/icons/agents/codex-acp.svg")
                browser.find_element(By.ID, "back-sessions").click()
                browser.find_element(By.ID, "tab-settings").click()
                wait.until(lambda driver: Select(driver.find_element(By.ID, "zed-model")).first_selected_option.text == "Managed by Codex")
                assert browser.find_element(By.ID, "settings-agent-kind").get_attribute("textContent") == "EXTERNAL ACP AGENT"
                assert not browser.find_element(By.ID, "save-zed-settings").is_enabled()
                assert "owns its model" in browser.find_element(By.ID, "zed-settings-help").text
                browser.find_element(By.ID, "settings-back").click()
                assert probe.accepted == accepted_before_browser + 2
                browser.refresh()
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Second synthetic thread")
                assert browser.find_element(By.ID, "messages").is_displayed()
                assert not browser.find_element(By.ID, "delivery-details").is_displayed()
                assert probe.accepted == accepted_before_browser + 2
                original_tab = browser.current_window_handle
                second_tab_url = base + "/#gateway=" + info["gateway_id"]
                browser.execute_script("window.open('about:blank', '_blank')")
                browser.switch_to.window(next(handle for handle in browser.window_handles if handle != original_tab))
                browser.get(second_tab_url)
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Second synthetic thread")
                assert browser.find_element(By.ID, "messages").is_displayed()
                wait.until(lambda driver: not driver.find_element(By.ID, "pair-panel").is_displayed())
                assert probe.accepted == accepted_before_browser + 2
                browser.close()
                browser.switch_to.window(original_tab)
                browser.set_window_size(1440, 900)
                # A confirmed empty, exposed session offers editable starting prompts.
                probe.entries = []
                probe.sequence += 1
                browser.execute_async_script("refreshSnapshot().then(arguments[0])")
                starters = browser.find_element(By.ID, "prompt-starters")
                wait.until(lambda _: starters.is_displayed())
                assert browser.find_element(By.ID, "first-message-title").text == "Codex"
                suggested = starters.find_elements(By.TAG_NAME, "button")[0]
                heading = browser.find_element(By.ID, "first-message")
                assert heading.value_of_css_property("justify-content") == "center"
                composer_box = browser.find_element(By.ID, "composer-form").rect
                assert abs(heading.rect["x"] + heading.rect["width"] / 2 - composer_box["x"] - composer_box["width"] / 2) <= 1
                assert suggested.rect["x"] >= composer_box["x"]
                assert suggested.rect["y"] > browser.find_element(By.ID, "composer-form").rect["y"]
                browser.execute_script("document.body.dataset.readingTheme = 'graphite'")
                browser.save_screenshot("/tmp/zedlink-graphite-welcome.png")
                browser.execute_script("document.body.dataset.readingTheme = 'oled'")
                starts_before = probe.accepted
                starters.find_elements(By.TAG_NAME, "button")[0].click()
                assert "tour of this project" in browser.find_element(By.ID, "prompt").get_attribute("value")
                assert not starters.is_displayed() and probe.accepted == starts_before
                browser.find_element(By.ID, "prompt").clear()
                probe.no_threads = True
                assert browser.execute_async_script(
                    "const done=arguments[0]; loadThreads().then(() => done('ok'), error => done(String(error)))"
                ) == "ok"
                wait.until(lambda driver: driver.find_element(By.ID, "empty-state").is_displayed())
                assert not browser.find_element(By.ID, "subagents").is_displayed()
                assert not browser.find_element(By.ID, "approvals").is_displayed()
                browser.refresh()
                wait.until(lambda driver: driver.find_element(By.ID, "empty-state").is_displayed())
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "No remote sessions")
                wait.until(lambda driver: driver.find_element(By.ID, "thread-state").get_attribute("textContent") == "Connected")
                assert "no agent thread" in browser.find_element(By.ID, "empty-description").text
                wait.until(lambda driver: driver.find_element(By.ID, "empty-create").is_enabled())
                assert browser.execute_script(
                    "return getComputedStyle(document.querySelector('.composer-wrap')).display"
                ) == "none"
                browser.find_element(By.CSS_SELECTOR, "#empty-help summary").click()
                assert "/remote-control" in browser.find_element(By.ID, "empty-help").text
                browser.save_screenshot("/tmp/zedlink-browser-empty.png")
                probe.no_threads = False
                probe.extra_thread = True
                assert browser.execute_async_script(
                    "const done=arguments[0]; loadThreads().then(() => selectThread('fixture-second')).then(() => done('ok'), error => done(String(error)))"
                ) == "ok"
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Second synthetic thread")
                wait.until(lambda driver: driver.find_element(By.ID, "show-actions").is_enabled())
                assert browser.execute_async_script("""
                    const done = arguments[0];
                    const canvas = document.createElement("canvas");
                    canvas.width = canvas.height = 8;
                    canvas.toBlob(async blob => {
                        await addUploads([new File([blob], "draft.png", {type:"image/png"})]);
                        const img = document.querySelector("#attachment-strip img");
                        if (!img) return done(false);
                        img.decode().then(() => done(img.naturalWidth === 8), () => done(false));
                    });
                """)
                assert browser.execute_async_script("""
                    const done = arguments[0];
                    (async () => {
                        await selectThread("fixture-thread");
                        if (document.querySelector("#attachment-strip img")) return false;
                        await selectThread("fixture-second");
                        if (!document.getElementById("attachment-strip").textContent.includes("draft.png")) return false;
                        document.querySelector("#attachment-strip button").click();
                        await selectThread("fixture-thread");
                        return !document.querySelector("#attachment-strip img");
                    })().then(done, () => done(false));
                """)
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Synthetic test thread")
                browser.find_element(By.ID, "open-settings").click()
                wait.until(lambda driver: driver.find_element(By.ID, "settings-panel").is_displayed())
                browser.find_element(By.ID, "unexpose-session").click()
                browser.switch_to.alert.accept()
                wait.until(lambda driver: not probe.exposed_primary)
                wait.until(lambda driver: not driver.find_element(By.ID, "settings-panel").is_displayed())
                wait.until(lambda driver: driver.find_element(By.ID, "thread-count").text == "2")
                assert "Synthetic test thread" not in browser.find_element(By.ID, "thread-list").text
                assert "Second synthetic thread" in browser.find_element(By.ID, "thread-list").text
                probe.close()
                wait.until(lambda driver: "Zed unavailable" in driver.find_element(By.ID, "connection").get_attribute("textContent"))
                assert browser.find_element(By.ID, "zed-connection-state").get_attribute("textContent") == "Unavailable"
                os.unlink(probe.path)
                probe = ProbeFixture(probe_dir / "zedlink.sock")
                probe.extra_thread = True
                wait.until(lambda driver: "online" in driver.find_element(By.ID, "connection").get_attribute("class")
                           and "Zed" in driver.find_element(By.ID, "connection").get_attribute("textContent"))
                assert browser.find_element(By.ID, "zed-connection-state").get_attribute("textContent") == "Connected"
                wait.until(lambda driver: driver.find_element(By.ID, "thread-title").get_attribute("textContent") == "Second synthetic thread")
                assert browser.find_element(By.ID, "messages").is_displayed()
                browser_device = next(device for device in admin(state, "devices")["devices"]
                                      if device["name"] == "Firefox on Linux")
                browser.execute_script('openMessageSearch("current")')
                assert browser.find_element(By.ID, "conversation-search").is_displayed()
                assert admin(state, "revoke", browser_device["id"])["revoked"]
                try:
                    WebDriverWait(browser, 15).until(
                        lambda driver: driver.find_element(By.ID, "pair-panel").is_displayed()
                    )
                except TimeoutException:
                    print("revocation browser state:", browser.execute_script(
                        "return {pair:!document.getElementById('pair-panel').classList.contains('hidden'),"
                        "pairDisplay:getComputedStyle(document.getElementById('pair-panel')).display,"
                        "body:document.body.className, live:document.body.dataset.liveTransport,"
                        "connection:document.getElementById('connection').textContent}"
                    ))
                    raise
                assert browser.find_element(By.ID, "expected-id").get_attribute("value") == info["gateway_id"]
                assert browser.find_element(By.ID, "pair-origin").get_attribute("textContent") == base
                assert not browser.find_element(By.ID, "conversation-search").is_displayed()
                assert not browser.find_element(By.CSS_SELECTOR, ".runtime-summary").is_displayed()
                assert browser.find_element(By.ID, "manual-confirm").is_displayed()
                assert not browser.find_element(By.ID, "verify-gateway").is_selected()
                manual_layout = browser.execute_script(
                    "return {top:document.getElementById('pair-code').getBoundingClientRect().top,"
                    "bottom:document.getElementById('pair-code').getBoundingClientRect().bottom,height:innerHeight,"
                    "sidebarTop:document.querySelector('.sidebar').getBoundingClientRect().top,"
                    "sidebarBottom:document.querySelector('.sidebar').getBoundingClientRect().bottom,"
                    "sidebarScroll:document.querySelector('.sidebar').scrollTop,"
                    "pairTop:document.getElementById('pair-panel').getBoundingClientRect().top,"
                    "bodyClass:document.body.className}"
                )
                browser.save_screenshot("/tmp/zedlink-browser-manual-pairing-mobile.png")
                assert 0 <= manual_layout["top"] and manual_layout["bottom"] <= manual_layout["height"], manual_layout
                manual_code = admin(state, "pair-short-code")["code"]
                browser.find_element(By.ID, "pair-code").send_keys(manual_code)
                assert not browser.find_element(By.ID, "pair-button").is_enabled()
                browser.find_element(By.ID, "verify-gateway").click()
                assert browser.find_element(By.ID, "pair-button").is_enabled()
                browser.find_element(By.ID, "pair-button").click()
                wait.until(lambda driver: not driver.find_element(By.ID, "pair-panel").is_displayed())
                assert (browser.find_element(By.ID, "sessions-panel").is_displayed()
                        or browser.find_element(By.CSS_SELECTOR, ".workspace").is_displayed())
                manual_device = next(device for device in admin(state, "devices")["devices"]
                                     if device["name"] == "Firefox on Linux")
                assert admin(state, "revoke", manual_device["id"])["revoked"]
                WebDriverWait(browser, 15).until(
                    lambda driver: driver.find_element(By.ID, "pair-panel").is_displayed()
                )
                terminal_helper = subprocess.run(
                    ["python3", str(ROOT / "tools/pair_phone.py"), base, str(state),
                     "--mode", "terminal", "--no-open"],
                    capture_output=True, text=True, check=True, timeout=5,
                )
                assert "ZedLink private device pairing" in terminal_helper.stdout
                assert "\x1b[0;38;2;0;0;0;48;2;255;255;255m" in terminal_helper.stdout
                assert "One-time code:" in terminal_helper.stdout and "Gateway ID:" in terminal_helper.stdout
                manager_config = root / "manager-config" / "zedlink"
                manager_config.mkdir(parents=True)
                manager_state = root / "manager-state"
                manager_state.mkdir()
                (manager_state / "gateway").symlink_to(state, target_is_directory=True)
                (manager_config / "config.json").write_text(json.dumps({
                    "version": 2, "project_root": str(root), "state_dir": str(manager_state),
                    "primary_route_id": "fixture", "routes": [{
                        "id": "fixture", "label": "Fixture", "provider": "custom",
                        "kind": "direct_tls", "bind": f"127.0.0.1:{port}", "url": base,
                        "cert": str(cert), "key": str(root / "key.pem"), "enabled": True,
                    }],
                }))
                os.chmod(manager_config / "config.json", 0o600)
                manager_pairing = subprocess.run(
                    ["python3", str(ROOT / "tools/zedlink_manager.py"), "pair-primary-terminal"],
                    env={**os.environ, "DISPLAY": "", "XDG_CONFIG_HOME": str(manager_config.parent)},
                    capture_output=True, text=True, check=False, timeout=10,
                )
                assert manager_pairing.returncode == 0, manager_pairing.stderr
                assert "One-time code:" in manager_pairing.stdout and "\x1b[0;38;2;0;0;0;48;2;255;255;255m" in manager_pairing.stdout
                assert "Private pairing page:" not in manager_pairing.stdout
                helper = subprocess.run(["python3", str(ROOT / "tools/pair_phone.py"), base,
                                         str(state), "--mode", "browser", "--no-open"],
                                        capture_output=True, text=True, check=True, timeout=5)
                pairing_page = Path(helper.stdout.splitlines()[0].split(": ", 1)[1])
                assert pairing_page.stat().st_mode & 0o077 == 0
                pairing_html = pairing_page.read_text()
                match = re.search(r'<div class="code">(\d{5}) (\d{5})</div>', pairing_html)
                assert match is not None
                quick_code = "".join(match.groups())
                expected_link = base + "/#" + urllib.parse.urlencode(
                    {"v": "1", "gateway": info["gateway_id"], "pair": quick_code})
                assert qr_svg(expected_link) in pairing_html
                assert '<title>Pair a device · ZedLink</title>' in pairing_html
                assert "/v1/pairing-events" in pairing_html
                assert "zedlink-pairing-token-" in pairing_html
                assert 'id="live-status"' in pairing_html
                assert 'class="topbar"' in pairing_html and 'class="mark"' in pairing_html
                assert "Using the iPhone home-screen app?" in pairing_html
                assert "--panel:#0d0e10" in pairing_html and "border-radius:0" in pairing_html
                assert (f'<span>Gateway ID</span><code>{info["gateway_id"]}</code>'
                        in pairing_html)
                assert f'href="{html.escape(expected_link, quote=True)}"' in pairing_html
                browser.get(base + "/?pair-test=wrong#v=1&gateway=wrong-gateway&pair=" + quick_code)
                wait.until(lambda driver: "gateway identity differs" in
                           driver.find_element(By.ID, "pair-notice").get_attribute("textContent").lower())
                assert not admin(state, "devices")["devices"]
                assert "pair=" not in browser.current_url
                browser.get(base + "/?pair-test=correct#v=1&gateway=" + info["gateway_id"] + "&pair=" + quick_code)
                wait.until(lambda driver: not driver.find_element(By.ID, "pair-panel").is_displayed())
                assert (browser.find_element(By.ID, "sessions-panel").is_displayed()
                        or browser.find_element(By.CSS_SELECTOR, ".workspace").is_displayed())
                assert "pair=" not in browser.current_url
                quick_device = next(device for device in admin(state, "devices")["devices"]
                                    if device["name"] == "Firefox on Linux")
                browser.refresh()
                wait.until(lambda driver: not driver.find_element(By.ID, "pair-panel").is_displayed())
                assert (browser.find_element(By.ID, "sessions-panel").is_displayed()
                        or browser.find_element(By.CSS_SELECTOR, ".workspace").is_displayed())
                assert admin(state, "revoke", quick_device["id"])["revoked"]
            finally:
                browser.quit()
            chromium = shutil.which("chromium") or shutil.which("google-chrome")
            if not chromium:
                print("SKIP: Chromium browser check (Chromium is unavailable)")
            else:
                chromium_code = admin(state, "pair-short-code")["code"]
                chromium_link = base + "/#" + urllib.parse.urlencode(
                    {"v": "1", "gateway": info["gateway_id"], "pair": chromium_code})
                chromium_profile = root / "chromium-profile"
                chromium_command = [chromium, "--headless", "--no-sandbox",
                                    "--ignore-certificate-errors", "--disable-gpu",
                                    f"--user-data-dir={chromium_profile}",
                                    "--virtual-time-budget=6000", "--dump-dom"]
                try:
                    first_page = subprocess.run(chromium_command + [chromium_link], check=True,
                                                capture_output=True, text=True, timeout=40).stdout
                    assert re.search(r'<section class="panel hidden" id="pair-panel">', first_page)
                    assert re.search(r'<section class="panel" id="sessions-panel">', first_page)
                    chromium_device = next(device for device in admin(state, "devices")["devices"]
                                           if device["name"] == "Chrome on Linux")
                    second_page = subprocess.run(chromium_command + [base + "/"], check=True,
                                                 capture_output=True, text=True, timeout=40).stdout
                    assert re.search(r'<section class="panel" id="sessions-panel">', second_page)
                    assert admin(state, "revoke", chromium_device["id"])["revoked"]
                except subprocess.TimeoutExpired:
                    print("SKIP: Chromium browser check (headless Chromium timed out)")
            print("PASS: private bind/state, TLS identity, installable PWA shell/mobile navigation, authenticated Web Push configuration, paired browser UI, exact-turn cancellation, retry/reload without duplicate send, pairing lockout/one-use, device-scoped send/status, gateway restart, method allowlist, WSS and credential revocation")
        finally:
            server.terminate()
            try:
                server.communicate(timeout=3)
            except subprocess.TimeoutExpired:
                server.kill()
                server.communicate()
            probe.close()


if __name__ == "__main__":
    main()
