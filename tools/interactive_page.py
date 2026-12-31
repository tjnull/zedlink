"""Local-only, opt-in Firefox page controls for a trusted development origin."""
import base64
import json
import secrets
import tempfile
import zipfile
from pathlib import Path
from urllib.parse import urlsplit


def origin(page):
    parts = urlsplit(page)
    return parts.scheme + "://" + parts.netloc


def restrict_navigation(browser, page):
    # Apply before opening the site. Also block form redirects, iframe loads,
    # off-site assets and network requests made by page scripts.
    manifest = {"manifest_version": 2, "name": "ZedLink development origin", "version": "1.0",
                "permissions": ["<all_urls>", "webRequest", "webRequestBlocking"],
                "background": {"scripts": ["origin.js"]}}
    allowed = origin(page)
    script = """const allowed = new Set(%s);
browser.webRequest.onBeforeRequest.addListener(request => {
    const url = new URL(request.url);
    return {cancel: !allowed.has(url.origin) || !!url.username || !!url.password};
}, {urls:["<all_urls>"]}, ["blocking"]);""" % json.dumps([allowed, allowed.replace("http", "ws", 1)])
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "origin.xpi"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("manifest.json", json.dumps(manifest))
            archive.writestr("origin.js", script)
        if not browser.install_addon(str(path), temporary=True):
            raise ValueError("Cannot restrict the preview origin.")


# Return only visible controls. Never accept a selector, script or destination from a phone.
CONTROLS = """
const rows = [];
for (const el of document.querySelectorAll('a[href],button,input,textarea,select')) {
    if (rows.length >= 64) break;
    const r = el.getBoundingClientRect();
    if (!r.width || !r.height || r.top < 0 || r.bottom > innerHeight || r.left < 0 ||
        r.right > innerWidth || el.matches(':disabled,[readonly]') ||
        !el.contains(document.elementFromPoint(r.x+r.width/2, r.y+r.height/2))) continue;
    let kind = 'click', options = [];
    if (el.tagName === 'A') {
        if (el.origin !== location.origin || el.username || el.password ||
            el.hasAttribute('download') || (el.target && el.target !== '_self')) continue;
        kind = 'link';
    } else if (el.tagName === 'SELECT') {
        if (el.multiple || el.options.length > 64) continue;
        options = Array.from(el.options, o => o.text.slice(0,80));
        kind = 'select';
    } else if (['text','email','number','search','url','tel','textarea'].includes(el.type)) kind = 'text';
    else if (!['button','submit','reset','checkbox','radio'].includes(el.type)) continue;
    if (el.form && (new URL(el.formAction && el.hasAttribute('formaction') ? el.formAction : el.form.action, location.href).origin !== location.origin ||
        (el.formTarget && el.formTarget !== '_self') || (el.form.target && el.form.target !== '_self'))) continue;
    const label = (el.getAttribute('aria-label') || el.labels?.[0]?.innerText || el.placeholder ||
        (el.tagName === 'SELECT' ? el.name : el.innerText) ||
        (el.type === 'submit' ? el.value : '') || el.name || el.type || kind).trim().slice(0,96);
    rows.push({element: el, kind, label, options, destination: el.href || el.formAction || '',
               rect:[r.x/innerWidth,r.y/innerHeight,r.width/innerWidth,r.height/innerHeight]});
}
return rows;
"""


class PageSession:
    def __init__(self, browser, page, capture):
        self.browser, self.page, self.capture = browser, page, capture
        self.owner = self.frame = self.url = None
        self.controls = []

    def respond(self, request):
        from selenium.webdriver.support.ui import Select
        browser = self.browser
        owner = request["scope"]
        action = request.get("action")
        if self.owner and owner != self.owner:
            return {"error": "PREVIEW_IN_USE"}
        if origin(browser.current_url) != origin(self.page) or len(browser.window_handles) != 1:
            return {"error": "PREVIEW_ACCESS_DENIED"}
        if action:
            if not self.frame or request.get("frame") != self.frame or self.url != browser.current_url:
                return {"error": "STALE_PREVIEW"}
            self.frame = None  # Consume even if the browser or connection fails.
            if action == "back":
                browser.back()
            elif action == "forward":
                browser.forward()
            elif action == "home":
                browser.get(self.page)
            elif action == "scroll":
                browser.execute_script("window.scrollBy(0, arguments[0]*innerHeight*0.8)", request["direction"])
            else:
                index = request["index"]
                current = browser.execute_script(CONTROLS)
                if index < 0 or index >= len(current) or current != self.controls:
                    return {"error": "STALE_PREVIEW"}
                row = current[index]
                el = row["element"]
                if action == "click" and row["kind"] in ("link", "click"):
                    el.click()
                elif action == "text" and row["kind"] == "text":
                    value = request["value"]
                    if len(value) > 1024 or any(ord(c) < 32 or 0xe000 <= ord(c) <= 0xf8ff for c in value):
                        return {"error": "INVALID_REQUEST"}
                    el.clear()
                    if value:
                        el.send_keys(value)
                elif action == "select" and row["kind"] == "select":
                    Select(el).select_by_index(request["option"])
                else:
                    return {"error": "INVALID_REQUEST"}
        self.url = browser.current_url
        if origin(self.url) != origin(self.page) or len(browser.window_handles) != 1:
            return {"error": "PREVIEW_ACCESS_DENIED"}
        data = self.capture(browser, self.url, resize=False)
        if not data:
            return {"error": "STALE_PREVIEW"}
        self.owner = owner
        self.controls = browser.execute_script(CONTROLS)
        if browser.current_url != self.url:
            return {"error": "STALE_PREVIEW"}
        self.frame = secrets.token_hex(16)
        controls = [{k: row[k] for k in ("label","kind","options","rect")} for row in self.controls]
        return {"interactive": True, "data": base64.b64encode(data).decode("ascii"),
                "mime_type": "image/jpeg", "frame": self.frame, "controls": controls,
                "path": urlsplit(self.url).path[:512]}


def serve_control(connection, session):
    try:
        with connection.makefile("rb") as stream:
            line = stream.readline(8193)
        if len(line) > 8192:
            return
        result = session.respond(json.loads(line))
    except Exception:
        # Never expose page data, field values, or WebDriver diagnostics.
        result = {"error": "STALE_PREVIEW"}
    connection.sendall(json.dumps(result, ensure_ascii=False).encode())
