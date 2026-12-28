#!/usr/bin/env python3
"""Compact composer and capability-aware add menu using disposable gateway data."""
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


    until(lambda: js("state.live && state.threadSettings?.agent?.id==='zed-agent' && state.commands.length>0"))
    assert js("document.getElementById('composer-form').getBoundingClientRect().height<=66"), 'desktop composer still spacious'
    js("window.composerRpc=rpc;window.composerSends=0;rpc=(method,...args)=>{if(method==='thread.send')composerSends++;return composerRpc(method,...args)};document.getElementById('prompt').value='Explain this change';document.getElementById('prompt').dispatchEvent(new Event('input',{bubbles:true}));document.getElementById('show-actions').click()")
    assert js("document.activeElement.id==='action-file'")
    assert js("document.getElementById('action-runtime-commands').textContent.includes('Skills') && document.getElementById('action-runtime-commands').textContent.includes('MCP prompts')")
    assert js("!document.getElementById('action-delegate') && !document.getElementById('upload-file').accept.includes('image/')")
    for width,height in [(1440,900),(390,844),(320,568),(390,400)]:
        viewport(width,height,width<=760)
        until(lambda: js("document.getElementById('composer-form').getBoundingClientRect().bottom<=innerHeight+1"))
        js("positionComposerActions()")
        geometry=js("(() => {const m=document.getElementById('action-menu'),r=m.getBoundingClientRect(),c=document.getElementById('composer-form').getBoundingClientRect();return {left:r.left,right:r.right,top:r.top,bottom:r.bottom,overflow:m.scrollWidth>m.clientWidth+1,composerHeight:c.height}})()")
        assert geometry['left']>=0 and geometry['right']<=width+1 and geometry['top']>=0 and geometry['bottom']<=height+1 and not geometry['overflow'], (width,height,geometry)
        assert geometry['composerHeight'] <= (66 if width>1100 else 98), geometry
        if width in (1440,390) and height>=800: photo('composer-menu-'+str(width))
    # Selecting a skill preserves the message and does not execute it.
    js("document.getElementById('action-search').value='orbit';document.getElementById('action-search').dispatchEvent(new Event('input'));document.querySelector('#action-runtime-commands [data-command=\"orbit:review\"]').click()")
    assert js("document.getElementById('prompt').value==='/orbit:review Explain this change' && composerSends===0")
    # Enter while searching chooses an action, never submits the outer composer form.
    js("document.getElementById('show-actions').click();document.getElementById('action-search').value='fixture.fetch';document.getElementById('action-search').dispatchEvent(new Event('input'));document.getElementById('action-search').focus()")
    call('Input.dispatchKeyEvent', dict(type='keyDown',key='Enter',code='Enter'))
    assert js("document.getElementById('prompt').value==='/fixture.fetch Explain this change' && composerSends===0")
    # Indentation and trailing whitespace in a plain draft survive command selection.
    js("document.getElementById('prompt').value='    indented code  ';stageAgentCommand(state.commands.find(c=>c.name==='fixture.fetch'))")
    assert js("document.getElementById('prompt').value==='/fixture.fetch     indented code  ' && composerSends===0")
    js("document.getElementById('prompt').value='/fixture.fetch Explain this change'")
    # Local actions cannot silently discard a draft.
    js("document.getElementById('show-actions').click();document.querySelector('#action-runtime-commands [data-command=\"helpful\"]').click()")
    assert js("document.getElementById('action-menu-status').textContent.includes('Save or clear') && document.getElementById('prompt').value==='/fixture.fetch Explain this change' && composerSends===0")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='Escape',code='Escape'))
    assert js("document.getElementById('action-menu').classList.contains('hidden') && document.activeElement.id==='show-actions'")
    # External commands are advertised by that agent, not inherited from the native catalog.
    js("rpc=(method,params,...args)=>method==='thread.commands' && params.thread_id==='fixture-second' ? Promise.resolve({thread_id:'fixture-second',commands:[{name:'plan',description:'Plan the next task',category:'agent',execution:'prompt',requires_argument:true}]}) : composerRpc(method,params,...args);selectThread('fixture-second')")
    until(lambda: js("state.threadSettings?.agent?.id==='codex-acp' && state.commands.length===1 && state.commands[0].name==='plan'"))
    js("document.getElementById('show-actions').click()")
    assert js("document.getElementById('action-settings').textContent.includes('Agent information') && document.getElementById('action-agent-history').classList.contains('hidden')")
    assert js("document.querySelector('#action-runtime-commands [data-command=plan]') && !document.querySelector('#action-runtime-commands [data-command=\"orbit:review\"]')")
    # Missing native/project capabilities do not offer nonfunctional shortcuts.
    js("window.composerCaps=state.capabilities;state.capabilities=state.capabilities.filter(c=>!['project.files','thread.attachments','terminal.list','clipboard.read','clipboard.write'].includes(c));renderComposerActions()")
    assert js("['action-file','action-upload','action-terminal','action-clipboard'].every(id=>document.getElementById(id).classList.contains('hidden'))")
    js("state.capabilities=composerCaps;renderComposerActions();document.getElementById('action-search').value='not-a-real-tool';document.getElementById('action-search').dispatchEvent(new Event('input'))")
    assert js("composerActionButtons().length===0 && document.getElementById('action-menu-status').textContent.includes('No matching')")
    js("document.getElementById('action-search').value='';document.getElementById('action-search').dispatchEvent(new Event('input'));document.getElementById('action-search').focus()")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='ArrowDown',code='ArrowDown'))
    assert js("document.activeElement.id==='action-file'")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='End',code='End'))
    assert js("document.activeElement.dataset.command==='plan'")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='Escape',code='Escape'))
    js("document.getElementById('prompt').value=Array(12).fill('Long draft line').join(String.fromCharCode(10));document.getElementById('prompt').dispatchEvent(new Event('input',{bubbles:true}))")
    assert js("document.getElementById('composer-form').getBoundingClientRect().bottom<=innerHeight+1 && document.getElementById('prompt').scrollHeight>document.getElementById('prompt').clientHeight")
    print('PASS: compact desktop/mobile composer, menu/keyboard bounds, draft-preserving command selection, no implicit sends, actual external catalog, capability gating, search and keyboard navigation')
