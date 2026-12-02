"""Capture two views of one real demo thread. Invoked by record_readme_demo.py."""
import subprocess
import time

import imageio_ffmpeg
from playwright.sync_api import sync_playwright, expect

from test_gateway_transport import ROOT, admin
from test_native_fixture import rpc


def render(raw, output, start, end, poster_at):
    """Trim the capture to the walkthrough and export a preview frame."""
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    subprocess.run([ffmpeg,'-hide_banner','-loglevel','error','-y','-ss',str(start),'-i',str(raw),
                    '-t',str(end-start),'-an','-c:v','libx264',
                    '-crf','17','-threads','2','-pix_fmt','yuv420p','-movflags','+faststart',str(output)],check=True)
    subprocess.run([ffmpeg,'-loglevel','error','-y','-ss',str(poster_at-start),'-i',str(output),
                    '-frames:v','1',str(output.with_suffix('.png'))],check=True)


def record(root, url, gateway_id, state, socket, thread):
    output = ROOT / 'assets/recordings'
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path='/usr/bin/chromium',args=['--disable-dev-shm-usage'])
        for mobile in (False, True):
            name = 'mobile-browser' if mobile else 'desktop-browser'
            width, height = (390,844) if mobile else (1280,800)
            size = dict(width=width,height=height)
            options = dict(ignore_https_errors=True,viewport=size,is_mobile=mobile,has_touch=mobile)
            pairing = browser.new_context(**options)
            page = pairing.new_page()
            page.goto(url+'/#gateway='+gateway_id)
            page.locator('#pair-code').fill(admin(state,'pair-short-code')['code'])
            page.locator('#pair-button').click()
            expect(page.locator('#prompt')).to_be_enabled(timeout=30000)
            storage = pairing.storage_state()
            pairing.close()
            context = browser.new_context(**options,storage_state=storage,record_video_dir=root,record_video_size=size)
            zero = time.monotonic()
            page = context.new_page()
            page.goto(url)
            expect(page.locator('#prompt')).to_be_enabled(timeout=30000)
            expect(page.locator(f'.thread-item[data-thread-id="{thread}"]')).to_have_count(1)
            def pause(seconds):
                page.wait_for_timeout(seconds*1000)
            def click(selector):
                element = page.locator(selector)
                element.hover()
                pause(.35)
                element.tap() if mobile else element.click()
                pause(.55)
            def send(prompt):
                click('#prompt')
                page.locator('#prompt').press_sequentially(prompt,delay=62)
                pause(.65)
                click('#send')
            entries = page.locator('#transcript-entries')
            if mobile:
                expect(entries).to_contain_text('upper limit')
                start = time.monotonic()-zero
                pause(2.6)
                send('Run the reconnect tests for this project.')
                approval = page.locator('#approvals .primary')
                expect(approval).to_be_visible(timeout=25000)
                approval.scroll_into_view_if_needed()
                pause(3)
                click('#approvals .primary')
                expect(entries).to_contain_text('All three reconnect tests passed',timeout=30000)
                pause(2)
                poster_at = time.monotonic()-zero
                pause(2)
                snapshot = rpc(socket,'thread.snapshot',{'thread_id':thread})
                assert any('Ran 3 tests' in row for row in snapshot['entries_markdown'])
            else:
                start = time.monotonic()-zero
                pause(1.2)
                send('How does Orbit Notes set the retry delay?')
                expect(entries).to_contain_text('upper limit',timeout=30000)
                pause(3)
                click('#show-actions')
                click('#show-context')
                click('#file-list [data-path="src"]')
                click('#file-list [data-path="src/reconnect.py"]')
                expect(page.locator('#file-preview-content')).to_contain_text('def retry_delay')
                pause(2)
                poster_at = time.monotonic()-zero
                pause(3)
            end = time.monotonic()-zero
            video = page.video
            context.close()
            render(video.path(),output/(name+'.mp4'),start,end,poster_at)
        browser.close()
