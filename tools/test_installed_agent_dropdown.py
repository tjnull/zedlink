#!/usr/bin/env python3
"""Opt-in real installed external agent/Cheetah round trip from the web dropdown, isolated project/profile.

Uses an existing agent provider configuration; can incur a model request. No toolchain
installation or existing project access. Credentials are copied privately, never printed,
and removed with the temporary profile. Run under xvfb-run on Linux.
"""
import argparse
from contextlib import ExitStack, contextmanager
import json
import os
import re
from pathlib import Path
import shutil
import signal
import socket
import ssl
import subprocess
import tempfile
import time
import uuid

from selenium import webdriver
from selenium.webdriver.common.by import By
from selenium.webdriver.firefox.options import Options
from selenium.webdriver.firefox.service import Service
from selenium.webdriver.support.ui import WebDriverWait
from test_gateway_transport import BINARY, admin, http
from test_native_fixture import rpc
from test_native_agent_smoke import ROOT, until


def stop_fixture_agents(root):
    """Some ACP launchers detach from Zed's process group. Match only our exact profile."""
    markers={os.fsencode('HERMES_HOME='+str(root/'profiles/dropdown-test')),
             os.fsencode('XDG_STATE_HOME='+str(root/'agent-state'))}
    processes=[]
    for entry in Path('/proc').iterdir():
        if not entry.name.isdigit():
            continue
        try:
            if markers.intersection((entry/'environ').read_bytes().split(b'\0')):
                processes.append(int(entry.name))
        except OSError:
            pass
    for pid in processes:
        try: os.kill(pid,signal.SIGTERM)
        except ProcessLookupError: pass
    if processes:
        time.sleep(1)
    for pid in processes:
        try:
            # Recheck identity before escalation in case the process already exited.
            if markers.intersection(Path(f'/proc/{pid}/environ').read_bytes().split(b'\0')):
                os.kill(pid,signal.SIGKILL)
        except (OSError,ProcessLookupError):
            pass


@contextmanager
def running(command, **kwargs):
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               start_new_session=True, **kwargs)
    try:
        yield process
    finally:
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--hermes-profile', type=Path, help='Required for Hermes; provider config to copy into an isolated profile')
    parser.add_argument('--agent-id', default='Hermes Agent (GLM 5.3)')
    parser.add_argument('--response-timeout', type=int, default=180)
    parser.add_argument('--switch-only', action='store_true', help='Verify real thread creation and switching without a provider prompt')
    args = parser.parse_args()
    owner_settings = json.loads((Path.home()/'.config/zed/settings.json').read_text())
    installed = owner_settings['agent_servers'][args.agent_id]
    assert Path(installed['command']).is_file(), 'Installed agent executable missing'
    is_hermes='hermes' in Path(installed['command']).name and 'acp' in installed.get('args', [])
    assert is_hermes or 'cheetah_zed.acp' in installed.get('args', []), 'Expected an installed external agent or Cheetah ACP agent'
    if is_hermes:
        assert args.hermes_profile and (args.hermes_profile/'config.yaml').is_file(), 'Hermes provider configuration missing'
    with tempfile.TemporaryDirectory(prefix='zedlink-agent-dropdown-') as tmp, ExitStack() as resources:
        root=Path(tmp)
        resources.callback(stop_fixture_agents,root)
        project=root/'project'; project.mkdir()
        (project/'README.md').write_text('# Disposable ZedLink agent dropdown test\n')
        profile=root/'zed-profile'; (profile/'config').mkdir(parents=True)
        # Hermes honors an explicit HERMES_HOME under a profiles directory without
        # following the real user's sticky active profile. No history/memory is copied.
        hermes=root/'profiles'/'dropdown-test'; hermes.mkdir(parents=True, mode=0o700)
        for name in (('config.yaml','.env','auth.json') if is_hermes else ()):
            source=args.hermes_profile/name
            if source.exists():
                shutil.copyfile(source,hermes/name)
                (hermes/name).chmod(0o600)
        probe=root/'probe'; probe.mkdir(mode=0o700)
        state=root/'gateway'
        agent={**installed,'env':{**installed.get('env',{}),'XDG_STATE_HOME':str(root/'agent-state')}}
        if is_hermes:
            agent['args']=['acp']
            agent['env']['HERMES_HOME']=str(hermes)
        (profile/'config/settings.json').write_text(json.dumps({
            'zedlink':{'allow_session_creation':True,'allow_approval_decisions':True},
            'session':{'trust_all_worktrees':True},'agent_servers':{args.agent_id:agent},
            'agent':{key:value for key,value in owner_settings.get('agent',{}).items()
                     if key in ('default_model','default_profile','profiles')},
            'language_models':owner_settings.get('language_models',{}),
        }))
        (profile/'config/settings.json').chmod(0o600)
        cert,key=root/'cert.pem',root/'key.pem'
        subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1','-subj','/CN=localhost',
                        '-addext','subjectAltName=DNS:localhost','-keyout',key,'-out',cert],check=True,
                       stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        key.chmod(0o600)
        context=ssl.create_default_context(cafile=str(cert))
        with socket.socket() as s:
            s.bind(('127.0.0.1',0));port=s.getsockname()[1]
        origin=f'https://localhost:{port}'
        endpoint=str(probe/'zedlink.sock')
        env={**os.environ,'ZEDLINK_PROBE_DIR':str(probe),'ZEDLINK_PROBE_PROJECT_ROOT':str(project)}
        resources.enter_context(running([ROOT/'zed-source/target/debug/zed','--user-data-dir',profile,project],env=env))
        resources.enter_context(running([BINARY,'serve',f'127.0.0.1:{port}',cert,key,endpoint,state]))
        until(lambda:(state/'admin.sock').exists() and Path(endpoint).exists(),timeout=60)
        code=admin(state,'pair-short-code')['code']
        status,device=http(origin,context,'/v1/pair','POST',{'code':code,'device_name':'Disposable installed external agent test'})
        assert status==200
        def paired(method,params=None):
            request={'version':1,'request_id':str(uuid.uuid4()),'method':method,'params':params or {}}
            status,reply=http(origin,context,'/v1/rpc','POST',request,device['token'])
            assert status==200
            if 'error' in reply: raise RuntimeError(method+': '+reply['error']['code'])
            return reply['result']
        def discovery():
            try:return paired('thread.create.options')
            except RuntimeError as e:
                if str(e).endswith('INSTANCE_UNAVAILABLE'):return None
                raise
        advertised=until(discovery,timeout=60)
        assert any(a['id']==args.agent_id and a['kind']=='external_acp' for a in advertised['agents'])
        native_agent=next(a for a in advertised['agents'] if a['kind']=='zed')
        print('PASS: real Zed advertises the installed external agent in the disposable project',flush=True)
        info=paired('instance.info');scope={k:info[k] for k in ('instance_id','epoch')}
        options=Options();options.add_argument('-headless');options.accept_insecure_certs=True
        options.set_preference('network.proxy.type',0)
        browser=webdriver.Firefox(options=options,service=Service('/usr/bin/geckodriver'))
        resources.callback(browser.quit)
        browser.set_window_size(1440,900);browser.get(origin+'/')
        gateway_id=http(origin,context,'/v1/gateway')[1]['gateway_id']
        browser.execute_script('localStorage.setItem(arguments[0],arguments[1])',f'zedlink.token.{gateway_id}',device['token'])
        browser.refresh();wait=WebDriverWait(browser,90)
        wait.until(lambda d:d.find_element(By.ID,'new-session').is_enabled())
        browser.find_element(By.ID,'new-session').click()
        def agent_button(driver,ident):
            return next((b for b in driver.find_elements(By.CSS_SELECTOR,'#agent-picker-options button') if b.get_attribute('data-agent-id')==ident),None)
        wait.until(lambda d:agent_button(d,args.agent_id)).click()
        def selected_thread(driver):
            rows=driver.find_elements(By.CSS_SELECTOR,'.thread-item[aria-current="page"]')
            return rows[0].get_attribute('data-thread-id') if rows else None
        def created(driver):
            help_text=driver.find_element(By.ID,'new-session-help').get_attribute('textContent')
            if help_text.startswith('Could not confirm'):
                logs=''.join(p.read_text(errors='replace') for p in (profile/'logs').glob('*.log'))
                categories=sorted(set(re.findall(r'ModuleNotFoundError|ImportError|ConnectionRefusedError|PermissionError|AuthenticationError|TimeoutError',logs)))
                print('Isolated Zed error categories:',categories,flush=True)
                raise RuntimeError('Agent creation unconfirmed: '+help_text)
            return selected_thread(driver) if driver.find_element(By.ID,'composer-model').get_attribute('textContent')==args.agent_id else None
        thread_id=wait.until(created);scope['thread_id']=thread_id
        assert paired('thread.settings',scope)['configuration_owner']=='external_agent'
        print('PASS: dropdown created the real external-agent thread',flush=True)
        before_switch=paired('thread.snapshot',scope)
        browser.find_element(By.ID,'prompt').send_keys('Keep this external-agent draft')
        browser.find_element(By.ID,'composer-settings').click()
        wait.until(lambda d:agent_button(d,native_agent['id'])).click()
        wait.until(lambda d:d.find_element(By.ID,'composer-model').get_attribute('textContent')==native_agent['name'] and selected_thread(d)!=thread_id)
        native_id=selected_thread(browser);assert native_id and native_id!=thread_id
        browser.set_window_size(500,844)
        browser.find_element(By.ID,'composer-settings').click()
        wait.until(lambda d:agent_button(d,args.agent_id)).click()
        wait.until(lambda d:selected_thread(d)==thread_id)
        assert browser.find_element(By.ID,'prompt').get_attribute('value')=='Keep this external-agent draft'
        assert len(paired('thread.list')['threads'])==2
        assert paired('thread.snapshot',scope)['entries_markdown']==before_switch['entries_markdown']
        assert (project/'README.md').read_text()=='# Disposable ZedLink agent dropdown test\n'
        print('PASS: dropdown toggles native Zed Agent ↔ installed external agent, restores the same thread/draft, creates no duplicate and leaves disposable project unchanged',flush=True)

        if args.switch_only: return
        browser.find_element(By.ID,'prompt').clear()
        marker='ZEDLINK_DROPDOWN_'+uuid.uuid4().hex[:12]
        prompt='Reply exactly '+marker+'. Do not use tools, read files, or modify anything.'
        browser.find_element(By.ID,'prompt').send_keys(prompt)
        browser.find_element(By.ID,'send').click()
        def finished():
            snap=paired('thread.snapshot',scope)
            assert not snap['pending_approvals'],'Unexpected tool permission request in no-tools fixture'
            if snap['status']=='Idle' and snap.get('agent_error'):
                raise RuntimeError('Installed agent returned an error instead of the requested reply (no transcript or credentials printed)')
            return snap if snap['status']=='Idle' and any(e.startswith('## Assistant') and marker in e for e in snap['entries_markdown']) else None
        snapshot=until(finished,timeout=args.response_timeout)
        desktop=rpc(endpoint,'thread.snapshot',scope)
        for key_name in ('instance_id','epoch','thread_id','entries_markdown','last_sequence'):
            assert snapshot[key_name]==desktop[key_name],key_name
        assert sum(e.startswith('## User') and marker in e for e in snapshot['entries_markdown'])==1
        assert sum(e.startswith('## Assistant') and marker in e for e in snapshot['entries_markdown'])==1
        wait.until(lambda d:marker in d.find_element(By.ID,'transcript-entries').text)
        browser.save_screenshot('/tmp/zedlink-installed-hermes-roundtrip.png')
        print('PASS: browser selected the installed agent, submitted one prompt and received its real reply; desktop/gateway thread identity and transcript agree',flush=True)

if __name__=='__main__':main()
