#!/usr/bin/env python3
"""Agent discovery, switching and stale-response checks using disposable gateway data."""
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


    inventory = json.loads((ROOT / "gateway/web/icons/agents/sources.json").read_text())
    js("window.artworkCheck = null; Promise.all(" + json.dumps(list(inventory)) + """.map(async id => {
        const img = new Image();
        const path = window.ZedLinkSessions.agentImage(id);
        if (!path?.startsWith('/icons/agents/')) return id;
        img.src = path;
        try { await img.decode(); return img.naturalWidth ? null : id; } catch { return id; }
    })).then(results => window.artworkCheck = results.filter(Boolean));""")
    broken = until(lambda: js("window.artworkCheck === null ? null : {broken:window.artworkCheck}"))
    assert broken["broken"] == [], broken
    assert js("window.ZedLinkSessions.agentImage('unknown-custom-agent') === null")
    print(f'PASS: all {len(inventory)} original local artwork assets decode, including Codex and Claude')
    until(lambda: js("state.live && state.threadId === 'fixture-thread' && !!state.threadSettings"))
    js("document.getElementById('prompt').value='Keep my native draft';document.getElementById('prompt').dispatchEvent(new Event('input',{bubbles:true}));document.getElementById('composer-settings').click()")
    until(lambda: js("document.querySelectorAll('#agent-picker-options button').length===6"))
    assert js("document.getElementById('agent-picker').tagName==='DIV' && !document.querySelector('dialog[open]') && document.querySelector('#agent-picker-options [aria-current=true]').dataset.agentId==='zed-agent'")
    expected_artwork = {
        "zed-agent": "zed-agent", "codex-acp": "codex-acp", "claude-acp": "claude-acp",
        "Hermes Agent": "hermes-agent", "Hermes Agent (GLM 5.3)": "hermes-agent",
    }
    until(lambda: js("""(() => {
        const expected = """ + json.dumps(expected_artwork) + """;
        return [...document.querySelectorAll('#agent-picker-options button')].filter(row => {
            const image = row.querySelector('img');
            const id = row.dataset.agentId;
            return Object.hasOwn(expected, id) && image.naturalWidth > 0
                && image.getAttribute('src') === '/icons/agents/' + expected[id] + '.svg';
        }).length === Object.keys(expected).length;
    })()"""))
    assert js("""(() => {
        const row = [...document.querySelectorAll('#agent-picker-options button')]
            .find(button => button.dataset.agentId === 'Cheetah Claws (GLM Brain)');
        return row?.querySelector('img').classList.contains('hidden') && row.textContent.includes('Cheetah Claws');
    })()""")
    # Claude and Hermes must show artwork even with only Zed and Codex in history.
    assert js("state.threads.length === 2 && state.threads.every(thread => ['zed-agent', 'codex-acp'].includes(thread.agent.id))")
    print('PASS: Switch agent shows Zed, Codex, Claude and both Hermes icons independent of chat history')
    for width,height in [(1440,844),(390,844),(320,568),(390,400)]:
        viewport(width,height,width<=760)
        time.sleep(.2)
        js("positionAgentPicker()")
        assert js("(()=>{const d=document.getElementById('agent-picker'),r=d.getBoundingClientRect();return r.left>=0&&r.top>=0&&r.right<=innerWidth&&r.bottom<=innerHeight&&d.scrollWidth<=d.clientWidth+1})()"), (width,height)
        if height==844: photo('agents-dropdown-'+str(width))
    js("window.stableAgentRow=document.querySelector('#agent-picker-options button');stableAgentRow.focus();renderAgentPicker();renderAgentPicker()")
    assert js("document.activeElement===stableAgentRow && document.querySelector('#agent-picker-options button')===stableAgentRow")
    call('Input.dispatchKeyEvent',dict(type='keyDown',key='Escape',code='Escape'))
    assert js("document.getElementById('agent-picker').classList.contains('hidden') && document.activeElement.id==='composer-settings'")
    js("document.getElementById('composer-settings').click()")
    until(lambda: js("document.querySelector('#agent-picker-options [data-agent-id=\"codex-acp\"]')!==null"))
    js("document.querySelector('#agent-picker-options [data-agent-id=\"codex-acp\"]').click()")
    until(lambda: js("state.threadId==='fixture-second' && state.threadSettings?.agent?.id==='codex-acp'"))
    assert js("document.getElementById('composer-model').textContent==='Codex' && document.getElementById('prompt').value===''")
    until(lambda: js("Array.from(document.querySelectorAll('.thread-item.active .session-agent-artwork, #composer-agent-artwork, #transcript-entries .assistant .agent-artwork')).length >= 3 && Array.from(document.querySelectorAll('.thread-item.active .session-agent-artwork, #composer-agent-artwork, #transcript-entries .assistant .agent-artwork')).every(image => image.naturalWidth > 0 && image.getAttribute('src')?.endsWith('/codex-acp.svg'))"))
    js("document.getElementById('composer-settings').click()")
    until(lambda: js("document.querySelectorAll('#agent-picker-options button').length===6"))
    assert js("document.querySelector('#agent-picker-options [aria-current=true]').dataset.agentId==='codex-acp'")
    js("window.agentTestRpc=rpc;rpc=async(method,...args)=>method==='thread.create.options'?{instance_id:state.instanceId,epoch:state.epoch,agents:[{id:'zed-agent',name:'Zed Agent',kind:'zed'}]}:agentTestRpc(method,...args);document.getElementById('agent-picker-refresh').click()")
    until(lambda: js("document.querySelectorAll('#agent-picker-options button').length===1"))
    assert js("state.threadId==='fixture-second' && !document.querySelector('#agent-picker-options [aria-current=true]')")
    js("rpc=async(method,...args)=>{if(method==='thread.create.options')throw Error('Fixture unavailable');return agentTestRpc(method,...args)};document.getElementById('agent-picker-refresh').click()")
    until(lambda: js("document.getElementById('new-session-help').textContent==='Fixture unavailable'"))
    assert js("!document.querySelector('#agent-picker-options button') && state.threadId==='fixture-second'")
    js("window.agentTestResolvers=[];rpc=(method,...args)=>method==='thread.create.options'?new Promise(resolve=>agentTestResolvers.push(resolve)):agentTestRpc(method,...args);loadCreateOptions();loadCreateOptions();agentTestResolvers[1]({instance_id:state.instanceId,epoch:state.epoch,agents:[{id:'codex-acp',name:'Codex',kind:'external_acp'}]})")
    until(lambda: js("document.querySelector('#agent-picker-options [data-agent-id=\"codex-acp\"]')!==null"))
    js("agentTestResolvers[0]({instance_id:state.instanceId,epoch:state.epoch,agents:[{id:'old-agent',name:'Obsolete agent',kind:'external_acp'}]})")
    assert js("!document.getElementById('agent-picker-options').textContent.includes('Obsolete')")
    js("loadCreateOptions();window.agentTestEpoch=state.epoch;state.epoch='changed-fixture-epoch';agentTestResolvers[2]({instance_id:state.instanceId,epoch:agentTestEpoch,agents:[{id:'old-agent',name:'Obsolete agent',kind:'external_acp'}]})")
    assert js("!state.createOptions && !document.querySelector('#agent-picker-options button')")
    js("state.epoch=agentTestEpoch;rpc=agentTestRpc;loadCreateOptions()")
    until(lambda: js("document.querySelectorAll('#agent-picker-options button').length===6"))
    js("document.querySelector('#agent-picker-options [data-agent-id=\"zed-agent\"]').click()")
    until(lambda: js("state.threadId==='fixture-thread' && state.threadSettings?.agent?.id==='zed-agent'"))
    assert js("document.getElementById('prompt').value==='Keep my native draft'")
    # New chat always creates; losing its acknowledgement still retries the same request after reload.
    js("document.getElementById('new-session').click()")
    until(lambda: js("document.querySelectorAll('#agent-picker-options button').length===6"))
    assert js("document.getElementById('agent-picker-title').textContent==='New chat with'")
    js("rpc=async(method,...args)=>{const result=await agentTestRpc(method,...args);if(method==='thread.create')throw Error('Fixture lost acknowledgement');return result};document.querySelector('#agent-picker-options [data-agent-id=\"codex-acp\"]').click()")
    until(lambda: js("document.getElementById('new-session-help').textContent.includes('Fixture lost acknowledgement') && !state.creatingThread"))
    pending=js("pendingCreation()")
    assert pending['params']['agent_id']=='codex-acp'
    assert js("!document.getElementById('create-session').disabled")
    call('Page.reload',{})
    until(lambda: js("typeof state!=='undefined' && state.live && !!state.threadSettings"))
    js("document.getElementById('composer-settings').click()")
    assert js("pendingCreation().requestId")==pending['requestId']
    js("window.creationRetryRpc=rpc;rpc=(method,...args)=>{if(method==='thread.create')window.retriedCreationId=args[1];return creationRetryRpc(method,...args)};document.getElementById('create-session').click()")
    until(lambda: js("state.threadId==='fixture-created' && !state.creatingThread && state.threadSettings?.agent?.id==='codex-acp'"))
    assert js("window.retriedCreationId")==pending['requestId']
    assert js("pendingCreation()===null && document.getElementById('composer-model').textContent==='Codex'")
    print('PASS: anchored nonmodal agent dropdown, installed/custom names, current agent, draft-safe switching, fresh chat selection, discovery errors/removal, stale results and idempotent retry across reload')

    # Disconnected presentation fixtures. The paired test uses real Zed in test_acp_project_targets.
    js("""state.polling = true; closeEventStream(); lastOverviewAt = Date.now() + 60000;
        window.demoChoices = {
          ...state.threadSettings, selector_revision: "fixture", selectors: [
            { id:"model", name:"Model", category:"model", editable:true, current:"deep", choices:[
              {id:"quick", name:"Quick", group:"Demo provider", description:"Short answers and small edits"},
              {id:"deep", name:"Deep", group:"Demo provider", description:"Multi-step tasks and code review"},
              {id:"local", name:"Local", group:"On device"}]},
            { id:"effort", name:"Reasoning effort", category:"thought_level", editable:true, current:"high",
              choices:[{id:"low", name:"Low"},{id:"medium", name:"Medium"},{id:"high", name:"High"}]},
            { id:"hidden", category:"mode", name:"Mode", editable:true, choices:[{id:"unsafe",name:"Do not show"}]}]
        };
        state.threadSettings = demoChoices;
        state.threads = [{thread_id: state.threadId, status:"Generating", title:"Demo · Review project navigation",
            agent:demoChoices.agent, running_observed_ms:16000}];
        state.targets = [{target_id:state.targetId,label:"Demo workspace",available:true},
          {target_id:"two",label:"Sample project",available:true, threads:[
            {thread_id:state.threadId,title:"Check the release notes",status:"Generating",approval_count:1,agent:{name:"Claude Code",id:"claude-acp",kind:"external_acp"}},
            {thread_id:"next",title:"Review accessibility changes",status:"Idle"}]},
          {target_id:"three",label:"Offline fixture",available:false}];
        state.threadStatus = 'Idle'; state.readOnly = false;
        rpc = async (method) => {
          if(method==='thread.settings') return demoChoices;
          throw Error("Unexpected fixture request");
        };
        renderThreadSettings();renderThreads();""")
    js("""state.targets[1].instance_id = "other"; state.targets[1].epoch = "now";
        agentPickerMode = "new"; renderAgentPicker()""")
    assert js("""!$("create-workspace-field").hidden && $("create-workspace").options.length === 3 &&
        $("create-workspace").options[2].disabled && $("create-workspace").value === state.targetId""")
    assert js("""(() => {
        const {threads, ...summary} = state.targets[1];
        const [cached] = mergeOverview([summary]);
        const [restarted] = mergeOverview([{...summary, epoch:"next"}]);
        return cached.stale && cached.threads === threads && !restarted.threads &&
            !activityDestination({target:"two", instance:"other", epoch:"old", thread:state.threadId});
    })()""")
    print("PASS: New chat workspace picker and stale session isolation after epoch change")
    for width in (1440, 390, 320):
        viewport(width, 844, width <= 760)
        js("showMobileView('sessions'); document.getElementById(innerWidth>760?'open-monitor':'tab-monitor').click()")
        assert js("document.querySelectorAll('.project-card').length===3 && document.querySelectorAll('.monitor-session').length===3")
        assert js("document.querySelectorAll('.monitor-count')[0].textContent==='1'")
        assert js("document.getElementById('monitor-grid').scrollWidth<=document.getElementById('monitor-grid').clientWidth+1")
        if width != 320: photo("monitor-" + str(width))
        js("document.querySelector('[data-status=attention]').click()")
        assert js("document.querySelectorAll('.monitor-session').length===1 && document.querySelector('.monitor-session').dataset.activity==='attention'")
        js("document.querySelector('#monitor [data-dismiss]').click();showMobileView('settings')")
        until(lambda: js("!state.settingsBusy && document.querySelectorAll('.effort-list button').length===3"))
        assert js("!document.querySelector('[data-choice=unsafe]') && !document.querySelector('#save-zed-settings').offsetWidth")
        if width != 320: photo("reasoning-" + str(width))
        js("document.querySelector('.browse-models').click()")
        assert js("document.activeElement.id==='model-query' && document.querySelectorAll('#model-results h3').length===2")
        assert js("document.getElementById('model-results').scrollWidth<=document.getElementById('model-results').clientWidth+1")
        if width != 320: photo("models-" + str(width))
        js("document.getElementById('model-query').value='on device'; renderModelList()")
        assert js("document.querySelectorAll('#model-results button').length===1 && document.querySelector('#model-results button').dataset.choice==='local'")
        js("state.readOnly=true;renderThreadSettings()")
        assert js("document.querySelector('#model-results button').disabled && !document.querySelector('.effort-list button:enabled')")
        js("document.getElementById('model-picker').close();state.readOnly=false;renderThreadSettings()")
    js("""window.sentSettings = 0;
        rpc = async (method) => {
          if(method==='thread.settings.update'){sentSettings++;throw Error('Uncertain result');}
          return demoChoices;
        };
        document.querySelector('[data-choice=low]').click()""")
    until(lambda: js("!state.settingsBusy && sentSettings===1"))
    assert js("document.getElementById('quick-level').textContent==='High' && document.getElementById('settings-notice').textContent==='Uncertain result'")
    js("""rpc = () => new Promise(resolve=>window.finishSettings=resolve);
        loadThreadSettings(); state.targetId='two'; clearThreadSettings();
        state.threadSettings={...demoChoices,selectors:[]};renderThreadSettings();
        finishSettings(demoChoices)""")
    assert js("!state.settingsBusy && state.threadSettings.selectors.length===0 && !document.querySelector('.browse-models')")
    print('PASS: desktop/mobile overview, attention filtering, grouped model and effort UI, read-only, uncertain write and stale same-ID responses')
