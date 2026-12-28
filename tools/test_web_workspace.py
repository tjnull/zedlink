#!/usr/bin/env python3
"""Conversation workspace layout and isolation checks with disposable gateway data."""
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
    def js(expr):
        data = call("Runtime.evaluate",dict(expression=expr,returnByValue=True))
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
    call("Page.navigate",dict(url=url))
    until(lambda: js("!!document.querySelector('.reply-copy')"))
    until(lambda: js("!!document.querySelector('#home-chat')"))
    js("document.getElementById('home-chat').click()")
    assert js("!document.getElementById('main').inert")


    until(lambda: js("state.live && state.threadId==='fixture-thread' && !!state.threadSettings"))
    assert js("!document.querySelector('.sidebar #show-context') && !document.querySelector('.mobile-tabs #show-context')")
    js("document.getElementById('show-actions').click();document.getElementById('show-context').click()")
    until(lambda: js("document.querySelector('#file-list [data-path=\"src\"]')!==null"))
    assert js("document.getElementById('context-panel').dataset.threadId==='fixture-thread' && document.getElementById('context-conversation').textContent.includes('Synthetic test thread')")
    assert js("document.getElementById('context-project').textContent==='fixture-project'")
    for width in (1440,1024,390,320):
        viewport(width,844,width<=760)
        assert js("(() => {const p=document.getElementById('context-panel'),r=p.getBoundingClientRect(); return r.left>=0 && r.right<=innerWidth+1 && r.bottom<=innerHeight+1 && p.scrollWidth<=p.clientWidth+1;})()"), ('panel overflow',width)
        assert js("[...document.querySelectorAll('.context-tabs button')].every(b=>{const r=b.getBoundingClientRect();return r.width>=44 && r.height>=44 && r.left>=0 && r.right<=innerWidth+1;})"), ('tool tabs',width)
        js("document.getElementById('close-context').focus(); document.getElementById('prompt').focus()")
        assert js("document.activeElement.id") == ('close-context' if width <= 760 else 'prompt'), ('covered composer focus',width)
        if width in (1440,390): photo('workspace-files-'+str(width))
    # Folder/tool choices are scoped to the conversation, even in the same project.
    js("navigateProjectDirectory('src')")
    until(lambda: js("document.querySelector('#file-list [data-path=\"src/main.rs\"]')!==null"))
    js("document.getElementById('context-terminal-tab').click()")
    until(lambda: js("state.terminalSnapshot!==null"))
    js("document.getElementById('terminal-input').value='native terminal draft';document.getElementById('terminal-input').dispatchEvent(new Event('input',{bubbles:true}))")
    assert js("terminalRecoveryKey().endsWith('.fixture-thread')")
    viewport(390,844,True)
    assert js("document.getElementById('terminal-select').getBoundingClientRect().width>=innerWidth-32"), 'terminal picker squeezed'
    photo('workspace-terminal-390')
    for width,height in [(390,844),(320,568),(390,400)]:
        viewport(width,height,True)
        until(lambda: js("document.getElementById('context-panel').getBoundingClientRect().bottom <= innerHeight+1"))
        geometry = js("Object.fromEntries(['context-panel','terminal-input-form','terminal-output','context-terminal'].map(id=>{const r=document.getElementById(id).getBoundingClientRect();return [id,{top:r.top,bottom:r.bottom,height:r.height}]}))")
        if geometry['terminal-input-form']['bottom']>height+1 or geometry['terminal-output']['height']<40: photo('workspace-keyboard-failure')
        assert geometry['terminal-input-form']['bottom']<=height+1 and geometry['terminal-output']['height']>=40, ('terminal keyboard layout',width,height,geometry)
    viewport(390,844,True)
    until(lambda: js("document.getElementById('context-panel').getBoundingClientRect().height>=840"))
    # Mobile keyboards can leave CSS media-query height at 844 while only 400px is visible.
    js("document.getElementById('workspace-notice').textContent='Session refreshed. No terminal commands were resent.';document.getElementById('workspace-notice').classList.remove('hidden');document.getElementById('terminal-input').focus();syncVisualViewport({height:400,offsetTop:0})")
    assert js("document.getElementById('terminal-input-form').getBoundingClientRect().bottom<=401 && document.getElementById('terminal-output').getBoundingClientRect().height>=32"), js("Object.fromEntries(['context-panel','terminal-input-form','terminal-output'].map(id=>[id,document.getElementById(id).getBoundingClientRect().toJSON()]))")
    assert js("(()=>{const b=document.getElementById('terminal-hide-keyboard'),r=b.getBoundingClientRect();return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)===b})()"), js("Object.fromEntries(['terminal-preview','terminal-hide-keyboard','task-launcher'].map(id=>[id,document.getElementById(id).getBoundingClientRect().toJSON()]))")
    js("document.getElementById('terminal-input').blur();syncVisualViewport()")
    js("document.getElementById('close-context').click()")
    assert js("!document.body.classList.contains('context-open') && document.activeElement.id==='show-actions'")
    js("selectThread('fixture-second')")
    until(lambda: js("state.threadId==='fixture-second' && state.threadSettings?.agent?.id==='codex-acp'"))
    assert js("state.terminalSnapshot===null && state.selectedTerminalId===null && document.getElementById('terminal-output').textContent==='' && state.projectDirectory===''")
    js("document.getElementById('show-actions').click();document.getElementById('show-context').click()")
    assert js("document.getElementById('context-files-tab').getAttribute('aria-selected')==='true' && document.getElementById('context-conversation').textContent.includes('Second synthetic thread')")
    js("document.getElementById('context-terminal-tab').click()")
    until(lambda: js("state.terminalSnapshot!==null"))
    assert js("document.getElementById('terminal-input').value==='' && terminalRecoveryKey().endsWith('.fixture-second')")
    js("document.getElementById('context-changes-tab').click();selectThread('fixture-thread')")
    until(lambda: js("state.threadId==='fixture-thread' && state.threadSettings?.agent?.id==='zed-agent'"))
    assert js("state.projectDirectory==='src'")
    js("document.getElementById('show-actions').click();document.getElementById('show-context').click()")
    assert js("document.getElementById('context-terminal-tab').getAttribute('aria-selected')==='true'")
    until(lambda: js("state.terminalSnapshot!==null"))
    assert js("document.getElementById('terminal-input').value==='native terminal draft'")
    # Delayed terminal data may not leak into a newly selected conversation.
    js("window.workspaceRpc=rpc;window.lateTerminals=null;rpc=(method,...args)=>method==='terminal.list'?new Promise(resolve=>window.lateTerminals=resolve):workspaceRpc(method,...args);loadTerminals()")
    until(lambda: js("window.lateTerminals!==null"))
    js("selectThread('fixture-second')")
    until(lambda: js("state.threadId==='fixture-second' && state.threadSettings?.agent?.id==='codex-acp'"))
    js("lateTerminals({terminals:[{terminal_id:'obsolete-terminal',title:'Obsolete'}]});rpc=workspaceRpc")
    assert js("state.terminals.length===0 && state.selectedTerminalId===null && state.terminalSnapshot===null")
    js("document.getElementById('show-actions').click();document.getElementById('show-context').click()")
    assert js("document.getElementById('context-changes-tab').getAttribute('aria-selected')==='true'")
    # Async project data is also discarded after a same-ID conversation reattachment.
    js("window.lateFiles=null;rpc=(method,...args)=>method==='project.files'?new Promise(resolve=>window.lateFiles=resolve):workspaceRpc(method,...args);loadProjectFiles()")
    until(lambda: js("window.lateFiles!==null"))
    js("state.workspaceGeneration++;lateFiles({entries:[{path:'obsolete.txt',kind:'file'}]});rpc=workspaceRpc")
    assert js("!state.projectFiles.some(file=>file.path==='obsolete.txt')")
    # Mobile history/settings close the workspace instead of leaving an overlay behind.
    js("showMobileView('sessions')")
    assert js("!document.body.classList.contains('context-open') && document.getElementById('context-panel').offsetWidth===0")
    js("document.querySelector('.thread-item.active').click();document.getElementById('show-actions').click();document.getElementById('show-context').click();document.getElementById('open-settings').click()")
    assert js("!document.body.classList.contains('context-open')")
    js("document.getElementById('settings-back').click();document.querySelector('.thread-item.active').click();openContextPanel('files');document.getElementById('context-files-tab').focus()")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='End',code='End'))
    assert js("document.activeElement.id==='context-activity-tab' && document.getElementById('context-activity-tab').getAttribute('aria-selected')==='true'")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='Escape',code='Escape'))
    assert js("!document.body.classList.contains('context-open') && document.activeElement.id==='show-actions'")
    # The image response is a local presentation fixture. The paired test covers real ACP bytes.
    js("""
        window.demoImage = {mime_type:'image/png', data:document.createElement('canvas').toDataURL().split(',')[1]};
        rpc=(method,...args)=>method==='project.image'?Promise.resolve(demoImage):workspaceRpc(method,...args);
        openImage({path:'screen.png',scope:searchIdentity()});
    """)
    until(lambda: js("!document.getElementById('viewer-photo').hidden"))
    for width, height in [(1440, 900), (390, 844), (320, 568)]:
        viewport(width, height, width <= 760)
        assert js("""['viewer-in','viewer-out','viewer-fit','viewer-save'].every(id=>{
            const r=document.getElementById(id).getBoundingClientRect();
            return r.width>=44 && r.height>=44 && r.left>=0 && r.right<=innerWidth+1 && r.bottom<=innerHeight+1;
        })"""), ("viewer overflow", width)
        js("document.getElementById('viewer-in').click()")
        assert js("imageStage.scrollWidth > imageStage.clientWidth && imageStage.scrollHeight > imageStage.clientHeight")
        js("document.getElementById('viewer-fit').click()")
        assert js("imageStage.scrollWidth === imageStage.clientWidth")
    js("document.getElementById('image-viewer').close()")
    until(lambda: js("!document.getElementById('viewer-save').hasAttribute('href')"))
    js("""window.finishImage=null;
        rpc=(method,...args)=>method==='project.image'?new Promise(resolve=>window.finishImage=resolve):workspaceRpc(method,...args);
        openImage({path:'late.png',scope:searchIdentity()});
        rpc=workspaceRpc""")
    # Target reset invalidates a pending debugger request and removes all workspace access.
    js("window.lateDebugger=null;rpc=(method,...args)=>method==='debugger.catalog'?new Promise(resolve=>window.lateDebugger=resolve):workspaceRpc(method,...args);loadDebugger()")
    until(lambda: js("window.lateDebugger!==null"))
    js("resetTargetSession();lateDebugger({scenarios:[{scenario_id:'obsolete-debugger',label:'Obsolete'}]});rpc=workspaceRpc")
    js("finishImage(demoImage)")
    assert js("!activeImage && !document.getElementById('image-viewer').open && !document.getElementById('viewer-photo').hasAttribute('src')")
    print("PASS: Chromium image viewer sizing, zoom, reset and late image rejection")
    assert js("state.debuggerCatalog.length===0 && state.debuggerSessions.length===0 && document.getElementById('show-context').classList.contains('hidden') && document.getElementById('context-panel').classList.contains('hidden')")
    print('PASS: conversation workspace identity, desktop/mobile layout, per-chat tool/folder/drafts, stale-response rejection, history/settings closure, keyboard navigation and return focus')
