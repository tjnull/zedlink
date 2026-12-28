#!/usr/bin/env python3
"""Rendered history/settings regression checks with disposable gateway data."""
import base64
import shutil
import os
import itertools
import json
import signal
import subprocess
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path
from urllib.request import urlopen
from websockets.sync.client import connect

def stop(proc, sig):
    if proc.poll() is None:
        proc.send_signal(sig)
        proc.wait(timeout=15)

def until(check):
    for _ in range(100):
        value = check()
        if value:
            return value
        time.sleep(.15)
    raise RuntimeError("Preview did not reach expected state")

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
if not shutil.which("chromium"):
    raise SystemExit("NOT RUN: existing Chromium required")

with ExitStack() as resources:
    preview = subprocess.Popen(["python3", "tools/preview_gateway_ui.py"], stdout=subprocess.PIPE, text=True)
    resources.callback(stop, preview, signal.SIGINT)
    url = preview.stdout.readline().strip().removeprefix("MOCK_PREVIEW_URL=")
    assert url.startswith("http://127.0.0.1:")
    profile = Path(resources.enter_context(tempfile.TemporaryDirectory(ignore_cleanup_errors=True)))
    chrome = subprocess.Popen(["chromium", "--headless", "--no-sandbox", "--disable-gpu",
        "--disable-background-networking", "--disable-dev-shm-usage", "--remote-debugging-port=0",
        "--user-data-dir=" + str(profile), "about:blank"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    resources.callback(stop, chrome, signal.SIGTERM)
    portfile = profile / "DevToolsActivePort"
    until(portfile.exists)
    host = "http://127.0.0.1:" + portfile.read_text().splitlines()[0]
    target = next(x for x in json.load(urlopen(host + "/json/list")) if x["type"] == "page")
    ws = resources.enter_context(connect(target["webSocketDebuggerUrl"], max_size=12_000_000))
    ids = itertools.count(1)
    def call(method, params):
        ident = next(ids)
        ws.send(json.dumps(dict(id=ident, method=method, params=params)))
        while True:
            data = json.loads(ws.recv(timeout=8))
            if data.get('id') == ident:
                assert "error" not in data, data["error"] if "error" in data else None
                return data["result"]
    def js(expr, await_promise=False):
        data = call("Runtime.evaluate",dict(expression=expr,returnByValue=True,awaitPromise=await_promise))
        if "exceptionDetails" in data:
            raise RuntimeError(data["exceptionDetails"]["text"])
        return data["result"].get("value")
    def viewport(w,h,mobile):
        call("Emulation.setDeviceMetricsOverride", dict(width=w,height=h,deviceScaleFactor=1,mobile=mobile))
    def photo(name):
        time.sleep(.30)
        output=call("Page.captureScreenshot",dict(format="png"))
        Path("/tmp/zedlink-settings-"+name+".png").write_bytes(base64.b64decode(output["data"]))

    viewport(1440,1000,False)
    call("Page.navigate",dict(url=url.removesuffix("preview")))
    until(lambda: js("document.body?.classList.contains('pairing') && document.getElementById('pair-code')?.offsetWidth > 0"))
    until(lambda: js("typeof loadGateway === 'function' && state.gatewayReachable === true"))
    assert js("document.body.dataset.readingTheme === 'oled'")
    js("document.getElementById('pair-theme').click()")
    assert js("document.body.dataset.readingTheme === 'paper' && getComputedStyle(document.querySelector('#pair-panel')).backgroundColor === 'rgb(255, 255, 255)'")
    if os.environ.get("ZEDLINK_CAPTURE_MOCK") == "1": photo("light-pair")
    js("document.getElementById('pair-theme').click()")
    # Fail a gateway discovery without changing network routes or sending a pairing code.
    js("""(async () => {
        const original = window.fetch;
        window.fetch = (path, ...options) => path === '/v1/gateway'
            ? Promise.reject(new TypeError('Fixture route unavailable')) : original(path, ...options);
        try { await loadGateway(); } finally { window.fetch = original; }
    })()""", await_promise=True)
    assert js("document.getElementById('pair-button').disabled && !document.getElementById('pair-notice').classList.contains('hidden')"), 'discovery failure did not block pairing'
    assert js("document.getElementById('retry-gateway')?.offsetWidth > 0"), 'discovery failure has no in-page retry'
    js("document.getElementById('retry-gateway').click()")
    until(lambda: js("state.gatewayReachable === true && document.getElementById('retry-gateway').classList.contains('hidden')"))
    assert js("document.getElementById('pair-button').disabled && !document.getElementById('verify-gateway').checked"), 'retry bypassed gateway verification'
    # A saved collapsed sidebar or a stale settings panel must not hide pairing or show chat chrome.
    js("document.body.classList.add('sidebar-collapsed'); document.getElementById('settings-panel').classList.remove('hidden')")
    for width in [1440, 390, 320]:
        viewport(width, 844, width <= 760)
        until(lambda: js("innerWidth === " + str(width)))
        assert js("getComputedStyle(document.getElementById('pair-code')).visibility === 'visible' && document.getElementById('pair-button').offsetWidth > 0")
        assert js("document.getElementById('show-sessions').inert && document.getElementById('connection').offsetWidth > 0")
        assert js("Array.from(document.querySelectorAll('.runtime-summary,.workspace,.mobile-tabs,#settings-panel')).every(el => !el.getClientRects().length)")
    viewport(1440,1000,False)
    call("Page.navigate",dict(url=url))
    until(lambda: js("!!document.querySelector('.reply-copy')"))
    until(lambda: js("!!document.querySelector('#home-chat')"))
    for width in [1440, 1024, 931, 821, 820, 760, 390, 320]:
        viewport(width, 960 if width > 760 else 844, width <= 760)
        until(lambda: js("innerWidth === " + str(width)))
        assert js("document.querySelector('#workspace-home').scrollWidth <= innerWidth"), width
        assert js("document.querySelector('.wh-row') && document.getElementById('main').inert")
        if width in [1440,390] and os.environ.get('ZEDLINK_CAPTURE_MOCK') == '1':
            photo('preview-home-' + str(width))
        for mode, canvas in [("paper","rgb(255, 255, 255)"),("oled","rgb(0, 0, 0)")]:
            js("document.getElementById('home-theme').click()")
            assert js("document.body.dataset.readingTheme") == mode
            assert js("JSON.parse(localStorage.getItem('zedlink.readingPreferences')).theme") == mode
            assert js("getComputedStyle(document.getElementById('workspace-home')).backgroundColor") == canvas
            assert js("getComputedStyle(document.querySelector('.wh-row')).borderRadius") == "0px"
            assert js("document.getElementById('workspace-home').scrollWidth <= innerWidth"), (width,mode)
            if mode == "paper" and width in [1440,390] and os.environ.get("ZEDLINK_CAPTURE_MOCK") == "1":
                photo('light-home-' + str(width))
    print("PASS: flat home rows, OLED and light canvases, saved theme and pairing switch")
    viewport(1440,1000,False)
    js("document.querySelector('.wh-tabs button:nth-child(2)').click()")
    assert js("document.querySelector('.wh-empty')?.textContent.includes('No agents running')")
    js("document.querySelector('.wh-tabs button:last-child').click()")
    assert js("document.querySelectorAll('.wh-row').length === 2")
    js("document.querySelector('.wh-alerts').click()")
    assert js("document.getElementById('settings-notifications').offsetWidth > 0")
    js("document.getElementById('settings-back').click()")
    assert js("!!document.querySelector('#home-chat')")
    js("document.querySelector('.wh-tools button').click()")
    until(lambda: js("document.querySelector('#context-terminal').offsetWidth > 0 && state.terminalSnapshot !== null"))
    js("document.getElementById('context-files-tab').click();document.getElementById('close-context').click();document.getElementById('home-open').click()")
    until(lambda: js("!!document.querySelector('#home-chat')"))
    js("document.getElementById('home-chat').click()")
    assert js("!document.getElementById('main').inert")

    assert js("!document.getElementById('show-sessions').inert")
    print('PASS: Connect ZedLink shows pairing only at 1440/390/320px and chat navigation resumes after pairing')

    if os.environ.get("ZEDLINK_CAPTURE_MOCK") == "1":
        until(lambda: js("state.live && document.getElementById('chat-title').textContent.length > 0"))
        js("document.getElementById('messages').scrollTop = 0")
        photo("preview-desktop")
        js("toggleGatewayTheme()")
        photo("light-desktop")
        js("toggleGatewayTheme()")
        js("document.getElementById('open-monitor').click()")
        photo("preview-overview")
        js("document.getElementById('monitor').close();document.getElementById('chat-tools').click()")
        until(lambda: js("document.getElementById('context-panel').offsetWidth > 0"))
        photo("preview-workspace")
        js("document.getElementById('close-context').click();document.getElementById('open-settings').click()")
        photo("preview-settings")
        js("toggleGatewayTheme()")
        photo("light-settings")
        js("toggleGatewayTheme()")
        js("document.getElementById('settings-back').click()")
        viewport(390, 844, True)
        until(lambda: js("innerWidth === 390"))
        js("document.getElementById('tab-chat').click()")
        until(lambda: js("document.getElementById('prompt').offsetWidth > 0"))
        js("document.getElementById('messages').scrollTop = 0")
        photo("preview-narrow")
        js("document.getElementById('back-sessions').click()")
        until(lambda: js("document.getElementById('session-search').offsetWidth > 0"))
        photo("preview-history")
        viewport(1440, 1000, False)

    audit = []
    # Rotate across the layout breakpoint without leaving Settings or changing category.
    js("document.getElementById('open-settings').click(); document.getElementById('settings-tab-appearance').click()")
    viewport(390,844,True)
    until(lambda: js("innerWidth === 390"))
    audit.append((js("document.getElementById('settings-appearance').offsetWidth > 0 && !document.querySelector('.workspace').offsetWidth"), 'Settings disappeared at phone width'))
    viewport(1440,900,False)
    until(lambda: js("innerWidth === 1440"))
    js("document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'k',ctrlKey:true,bubbles:true}))")
    audit.append((js("document.activeElement.id === 'session-search'"), 'Ctrl+K did not reach history search from desktop Settings'))
    js("document.getElementById('show-actions').click(); document.getElementById('show-context').click()")
    assert js("document.getElementById('context-panel').offsetWidth > 0"), 'desktop Workspace hidden after returning to history'
    js("document.getElementById('close-context').click()")
    viewport(390,844,True)
    until(lambda: js("innerWidth === 390"))
    js("document.getElementById('tab-settings').click(); document.getElementById('settings-tab-device').click()")
    viewport(1440,900,False)
    until(lambda: js("innerWidth === 1440"))
    audit.append((js("document.getElementById('settings-device').offsetWidth > 0 && !document.querySelector('.workspace').offsetWidth"), 'Settings disappeared at desktop width'))
    js("document.getElementById('settings-back').click()")

    # Chat loading must not fetch project files or Git state until Workspace opens.
    calls = js("""(async () => {
        const original = rpc;
        const workspaceCalls = [];
        rpc = (method, ...args) => {
            if (method === 'project.files' || method === 'changes.snapshot') workspaceCalls.push(method);
            return original(method, ...args);
        };
        try {
            await selectThread('fixture-second');
            await selectThread('fixture-thread');
            return workspaceCalls;
        } finally { rpc = original; }
    })()""", await_promise=True)
    audit.append((calls == [], ('chat selection requested unopened Workspace data', calls)))

    assert all(ok for ok, _ in audit), [failure for ok, failure in audit if not ok]
    print('PASS: discovery retry requires verification, Settings survives viewport changes, Ctrl+K reaches history and chat selection skips unopened Workspace requests')

    assert js("!document.getElementById('collapse-sidebar')")
    js("document.getElementById('show-sessions').focus()")
    assert js("document.activeElement.id === 'show-sessions'")
    call('Input.dispatchKeyEvent', dict(type='rawKeyDown', key=' ', code='Space', windowsVirtualKeyCode=32))
    call('Input.dispatchKeyEvent', dict(type='keyUp', key=' ', code='Space', windowsVirtualKeyCode=32))
    until(lambda: js("document.body.classList.contains('sidebar-collapsed')"))
    assert js("document.getElementById('show-sessions').getAttribute('aria-expanded') === 'false' && getComputedStyle(document.querySelector('.sidebar')).visibility === 'hidden'")
    js("document.getElementById('show-sessions').click()")
    assert js("document.getElementById('show-sessions').getAttribute('aria-expanded') === 'true' && document.activeElement.id === 'show-sessions'")

    navigation_times = []
    long_title = 'Review cross-platform project configuration and improve conversation history without hiding any words'
    for width in [1440,1024,820,761,760,390,320]:
        viewport(width,900 if width>760 else 844,width<=760)
        until(lambda: js("innerWidth === "+str(width)))
        if width<=760: js("showMobileView('sessions')")
        assert js("!document.getElementById('open-message-search').offsetWidth && !document.getElementById('refresh').offsetWidth"), ('secondary actions visible', width)
        assert js("document.querySelector('.session-search-field').clientWidth === document.querySelector('.session-search-actions').clientWidth"), ('search does not fill rail', width)
        if width in [1440,390,320]:
            js("document.querySelector('.history-options > summary').click()")
            assert js("""(() => {
                const menu = document.querySelector('.history-menu');
                const trigger = document.querySelector('.history-options > summary');
                const panel = menu.getBoundingClientRect();
                const button = trigger.getBoundingClientRect();
                const actions = [...menu.querySelectorAll('.history-actions button')];
                const [search, refresh] = actions.map(action => action.getBoundingClientRect());
                return Math.abs(search.width - refresh.width) <= 1 && refresh.width >= menu.clientWidth - 16
                    && panel.top >= button.bottom && Math.abs(panel.right - button.right) <= 1
                    && panel.left >= 0 && panel.right <= innerWidth && menu.scrollWidth <= menu.clientWidth;
            })()"""), ('Options alignment or overflow', width)
            if width != 320: photo('chat-options-'+str(width))
            js("document.getElementById('open-message-search').click()")
            assert js("document.getElementById('conversation-search').open && document.getElementById('message-search-scope').value === 'all'")
            js("document.getElementById('close-message-search').click()")
            assert js("document.activeElement === document.querySelector('.history-options summary') && !document.querySelector('.history-options').open")
        if width<=760:
            js("document.querySelector('.thread-item.active').click(); document.getElementById('back-sessions').click()")
            assert js("document.getElementById('sessions-panel').offsetWidth > 0 && !document.querySelector('.workspace').offsetWidth")
            js("document.getElementById('show-sessions').click()")
            assert js("document.activeElement.id === 'back-sessions' && document.querySelector('.workspace').offsetWidth > 0")
            js("document.getElementById('back-sessions').click()")
        js("document.querySelector('.thread-item strong').textContent = "+json.dumps(long_title))
        assert js("Array.from(document.querySelectorAll('.thread-item strong')).every(el => el.scrollHeight <= el.clientHeight + 1 && el.scrollWidth <= el.clientWidth + 1)"), ('history title clipped',width)
        assert js("document.documentElement.scrollWidth <= innerWidth"), ('page overflow',width)
        if width>760:
            assert js("document.querySelector('.sidebar').clientWidth >= 296"), ('narrow rail',width)
        # Read the selected chat and verify the last content can be scrolled above the composer.
        js("document.querySelector('.thread-item.active').click()")
        until(lambda: js("document.querySelector('.workspace').offsetWidth > 0"))
        until(lambda: js("!!document.querySelector('#transcript-entries .reply-copy')"))
        assert js("""(() => {
            const prompt = document.querySelector('#transcript-entries .user');
            const assistant = document.querySelector('#transcript-entries .assistant');
            return prompt.getAttribute('aria-label') === 'Your message' && !prompt.querySelector('.message-label')
                && getComputedStyle(prompt).backgroundColor === 'rgba(0, 0, 0, 0)'
                && prompt.querySelector('.prompt-copy').getAttribute('aria-label') === 'Copy your message'
                && Math.abs(prompt.getBoundingClientRect().right - assistant.getBoundingClientRect().right) <= 1;
        })()"""), ('sent prompt layout', width)
        js("document.getElementById('messages').scrollTop = document.getElementById('messages').scrollHeight")
        assert js("document.getElementById('messages').scrollWidth <= document.getElementById('messages').clientWidth + 1"), ('transcript overflow',width)
        assert js("document.querySelector('#transcript-entries > :last-child').getBoundingClientRect().bottom <= document.querySelector('.composer-wrap').getBoundingClientRect().top + 1"), ('last message cut off',width)
        assert js("!document.querySelector('.conversation-toolbar').querySelector('#thread-title,#mobile-session-meta,#thread-search,#show-context')"), ('redundant header',width)
        assert js("""(() => {
            if (document.querySelector('.composer-caption')) return false;
            return ['dictate-prompt', 'send'].every(id => {
                const button = document.getElementById(id);
                const box = button.getBoundingClientRect();
                const icon = [...button.querySelectorAll('svg')].find(svg => svg.getClientRects().length).getBoundingClientRect();
                return box.width >= 44 && box.height >= 44 && icon.width === 15 && icon.height === 15
                    && Math.abs(2 * (icon.left - box.left) + icon.width - box.width) <= 1
                    && Math.abs(2 * (icon.top - box.top) + icon.height - box.height) <= 1;
            });
        })()"""), ('composer icon size or centering', width)
        assert js("!document.getElementById('thread-state').offsetWidth"), ('idle status visible',width)
        assert js("""(() => {
            const header = document.querySelector('.conversation-toolbar').getBoundingClientRect();
            const tools = document.getElementById('chat-tools').getBoundingClientRect();
            const title = document.getElementById('chat-title').getBoundingClientRect();
            const search = document.getElementById('chat-find').getBoundingClientRect();
            return header.height >= 44 && header.height <= (innerWidth <= 760 ? 52 : 64)
                && title.width > 0 && tools.width >= 44 && tools.height >= 44 && tools.right <= innerWidth
                && (innerWidth <= 760 ? title.right <= tools.left : search.width >= 44 && title.right <= search.left);
        })()"""), ('chat header height, controls or overlap',width)
        js("document.getElementById('show-actions').click()")
        for action in ['thread-search','show-context']:
            assert js("document.getElementById('"+action+"').getBoundingClientRect().height >= 44"), ('missing menu action',action,width)
        js("document.getElementById('thread-search').click()")
        assert js("document.getElementById('conversation-search').open && document.getElementById('message-search-scope').value === 'current'")
        js("document.getElementById('close-message-search').click()")
        assert js("document.activeElement.id === 'show-actions'"), ('search focus return',width)
        js("document.getElementById('prompt').value = 'Unsent layout fixture draft'")
        until(lambda: js("state.live && state.renderedThreadId === state.threadId"))
        result = js("""(() => {
          const root = document.getElementById('transcript-entries');
          const entry = root.firstElementChild;
          const socket = state.eventSocket;
          const scroll = document.getElementById('messages').scrollTop;
          const originalRpc = rpc;
          let calls = 0;
          rpc = (...args) => { calls++; return originalRpc(...args); };
          const start = performance.now();
          try {
            showMobileView('sessions');
            document.querySelector('.thread-item.active').click();
            return {ms: performance.now() - start, calls,
              sameEntry: entry === root.firstElementChild, sameSocket: socket === state.eventSocket,
              sameScroll: Math.abs(document.getElementById('messages').scrollTop - scroll) <= 1,
              draft: document.getElementById('prompt').value};
          } finally { rpc = originalRpc; }
        })()""")
        assert result['calls'] == 0 and result['sameEntry'] and result['sameSocket'] and result['sameScroll'], (width,result)
        assert result['draft'] == 'Unsent layout fixture draft'
        navigation_times.append(result['ms'])
        js("document.getElementById('composer-settings').click()")
        until(lambda: js("!document.getElementById('agent-picker').classList.contains('hidden') && document.querySelector('#agent-picker-options button')!==null"))
        assert js("(() => {const d=document.getElementById('agent-picker'),r=d.getBoundingClientRect(); return r.left >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && d.scrollWidth <= d.clientWidth + 1})()"), ('agent picker overflow',width)
        js("document.getElementById('agent-picker-settings').click()")
        assert js("document.getElementById('settings-session').offsetWidth > 0")
        js("document.getElementById('settings-back').click()")
        assert js("document.querySelector('.workspace').offsetWidth > 0 && document.activeElement.id === 'composer-settings'")

        if width<=760: js("showMobileView('settings')")
        else: js("document.getElementById('open-settings').click()")
        until(lambda: js("document.querySelector('.browse-models')?.innerText.includes('Local GLM')"))
        assert js("document.querySelector('.workspace').offsetWidth === 0"), ('chat squeezed beside settings',width)
        if width>760:
            assert js("document.querySelector('.settings-content').clientWidth >= 450"), ('settings squeezed',width)
        js("document.querySelector('#thread-details > summary').click();document.getElementById('context-budget').click()")
        assert js("(() => {const info=document.querySelector('#settings-session .thread-info'); const r=info.getBoundingClientRect(); return r.width>0 && r.left>=0 && r.right<=innerWidth && document.getElementById('context-budget-detail').offsetWidth>0 && info.scrollWidth<=info.clientWidth+1})()"), ('conversation details inaccessible',width)
        js("document.getElementById('context-budget').click();document.querySelector('#thread-details > summary').click()")
        # Native controls retain drafts across categories, and category navigation is keyboard-accessible.
        js("document.getElementById('session-title-input').value = 'Unsubmitted title'")
        js("document.getElementById('settings-tab-session').focus(); document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'End',bubbles:true}))")
        assert js("document.activeElement.id === 'settings-tab-device'")
        for name in ['session','appearance','notifications','connection','device']:
            js("document.getElementById('settings-tab-"+name+"').click()")
            assert js("document.getElementById('settings-"+name+"').offsetWidth > 0")
            assert js("document.documentElement.scrollWidth <= innerWidth"), ('settings overflow',width,name)
            if width in [1440,390] and name=='session': photo(name+'-'+str(width))
        js("document.getElementById('settings-tab-session').click(); renderSelectedAgent()")
        assert js("document.getElementById('session-title-input').value === 'Unsubmitted title'")
        js("notice('Disposable settings feedback')")
        assert js("document.getElementById('settings-notice').offsetWidth > 0 && document.getElementById('settings-notice').textContent === 'Disposable settings feedback'")
        js("notice(''); document.getElementById('settings-back').click()")
        assert js("document.getElementById('prompt').value === 'Unsent layout fixture draft'"), ('lost draft',width)
        if width<=760: js("document.querySelector('.thread-item.active').click()")
        assert js("document.querySelector('.workspace').offsetWidth > 0"), ('chat did not return',width)
        if width>760: assert js("document.activeElement.id === 'open-settings'"), ('focus not restored',width)
        if width in [1440,390]:
            js("document.getElementById('messages').scrollTop = 0")
            photo('chat-'+str(width))
            if width<=760: js("showMobileView('sessions')")
            photo('history-'+str(width))
    print('PASS: ZedLink sidebar collapse/expand, mobile history round trip, full-width title search and Options focus return')
    rendering = js("""(() => {
      state.renderedEntries = Array.from({length:1000}, (_,i) => '## Assistant\\n\\nSynthetic response '+i);
      state.renderedEntryStart = 0; state.followTranscript = true; state.transcriptWindowStart = null;
      const root = document.getElementById('transcript-entries');
      let start = performance.now(); renderTranscript();
      const initialMs = performance.now() - start;
      const nodes = [...root.children];
      const observer = new MutationObserver(() => {}); observer.observe(root, {childList:true,subtree:true});
      start = performance.now(); renderTranscript();
      const unchangedMs = performance.now() - start;
      const unchangedMutations = observer.takeRecords().length;
      state.renderedEntries[999] += ' streamed update'; renderTranscript();
      const reused = nodes.filter((node,i) => node === root.children[i]).length;
      observer.disconnect();
      return {initialMs,unchangedMs,unchangedMutations,reused,count:root.childElementCount};
    })()""")
    assert rendering['count'] <= 192 and rendering['unchangedMutations'] == 0
    assert rendering['reused'] == rendering['count'] - 1
    print('PERF (local synthetic fixture):', json.dumps({'history_return_ms':navigation_times, '1000_entry_transcript':rendering}))
    stop(preview, signal.SIGINT)
    preview = subprocess.Popen(['python3','tools/preview_gateway_ui.py','--empty'], stdout=subprocess.PIPE, text=True)
    resources.callback(stop, preview, signal.SIGINT)
    url = preview.stdout.readline().strip().removeprefix('MOCK_PREVIEW_URL=')
    viewport(1440,900,False)
    call('Page.navigate',dict(url=url))
    until(lambda: js("document.getElementById('first-message').offsetWidth > 0 && !document.body.classList.contains('pairing')"))
    for width in [1440,390,320]:
        viewport(width,900 if width>760 else 844,width<=760)
        assert js("document.documentElement.scrollWidth <= innerWidth")
        assert js("document.getElementById('first-message').getBoundingClientRect().bottom <= document.getElementById('composer-form').getBoundingClientRect().top")
        if width <= 1100: assert js("document.getElementById('prompt').getBoundingClientRect().bottom <= document.getElementById('send').getBoundingClientRect().top")
        assert js("getComputedStyle(document.querySelector('.workspace')).backgroundColor === 'rgb(0, 0, 0)'")
        if width != 320: photo('welcome-'+str(width))
    print('PASS: instant history return, unchanged DOM reuse, empty chat, composer settings, unclipped history, reachable last message, dedicated Settings, category keyboard navigation, feedback and draft preservation at 1440/1024/820/761/760/390/320px (Chromium fixture)')
