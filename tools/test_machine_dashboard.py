"""Two paired HTTPS gateway processes with deliberately identical mock identities below the gateway."""
import os
import json
import uuid
from zedlink_manager import write_private_text
import socket
import ssl
import subprocess
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

from test_gateway_transport import (
    BINARY, By, FirefoxOptions, FirefoxService, ProbeFixture, WebDriverWait, admin, http, webdriver,
)


@contextmanager
def machine(root, label):
    host = root / label
    host.mkdir(mode=0o700)
    state = host / "state"
    probe = ProbeFixture(host / "zedlink.sock")
    key, cert = host / "key.pem", host / "cert.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(key),
                    "-out", str(cert), "-days", "1", "-subj", "/CN=localhost", "-addext",
                    "subjectAltName=DNS:localhost"], check=True, capture_output=True)
    key.chmod(0o600)
    with socket.socket() as candidate:
        candidate.bind(("127.0.0.1", 0))
        port = candidate.getsockname()[1]
    origin = f"https://localhost:{port}"
    environment = {k:v for k, v in os.environ.items() if not k.startswith(("ZEDLINK_APNS_", "ZEDLINK_FCM_"))}
    server = subprocess.Popen([str(BINARY), "serve", f"127.0.0.1:{port}", str(cert), str(key),
                               str(probe.path), str(state)], env=environment, stdout=subprocess.DEVNULL)
    try:
        context = ssl.create_default_context(cafile=str(cert))
        for _ in range(100):
            try:
                identity = http(origin, context, "/v1/gateway")[1]["gateway_id"]
                break
            except OSError:
                assert server.poll() is None
                time.sleep(.1)
        else:
            raise AssertionError("Gateway did not start")
        yield origin, identity, state, probe
    finally:
        server.terminate()
        server.wait(timeout=10)
        probe.close()


def main():
    options = FirefoxOptions()
    options.add_argument("-headless")
    options.accept_insecure_certs = True  # Disposable loopback certificates only.
    options.set_preference("network.proxy.type", 0)
    with tempfile.TemporaryDirectory(prefix="zl-systems-") as tmp, machine(Path(tmp),"A") as a, \
            machine(Path(tmp),"B") as b, \
            webdriver.Firefox(service=FirefoxService("/usr/bin/geckodriver"), options=options) as browser:
        wait = WebDriverWait(browser, 22)
        browser.set_window_size(1350, 1000)
        def element(selector):
            return wait.until(lambda d: d.find_element(By.CSS_SELECTOR, selector))
        def js(code, *args):
            return browser.execute_script("return " + code, *args)
        assert a[1] != b[1]
        wake_id = str(uuid.uuid4())
        write_private_text(a[2] / "host.json", json.dumps(dict(metrics=True,
            wake=dict(id=wake_id, name="Lab PC", mac=[2, 3, 4, 5, 6, 7]))))
        for origin, identity, state, _ in (b, a):
            browser.get(origin + "/#gateway=" + identity)
            wait.until(lambda d: element("#gateway-id").text == identity)
            element("#pair-code").send_keys(admin(state, "pair-short-code")["code"])
            element("#pair-button").click()
            element("#home-chat")
            assert js("document.getElementById('gateway-id').textContent") == identity
            assert "Synthetic test thread" in element(".wh-row").text
        print("PASS two independent HTTPS pairings with colliding thread IDs")
        assert "memory used" in element(".wh-resources").text
        def counters():
            return browser.execute_async_script("""
                const done=arguments[0];
                rpc("machine.metrics",{}).then(done,()=>done(null));
            """)
        counter = dict(provider="local", unit="tokens", limit=2048, remaining=1078,
                       observed=int(time.time()), reset=int(time.time()) + 3600)
        stale = {**counter, "observed": counter["observed"] - 1000}
        write_private_text(a[2] / "provider-limits.json", json.dumps([stale, counter]))
        assert counters() == {"enabled": False, "sample": None}
        policy = json.loads((a[2] / "host.json").read_bytes())
        policy["benchmark_metrics"] = True
        write_private_text(a[2] / "host.json", json.dumps(policy))
        first = counters()
        assert first["enabled"] and "wake" not in first["sample"]
        assert first["sample"]["provider_limits"] == [counter]
        write_private_text(a[2] / "provider-limits.json", json.dumps([{**counter, "unexpected": "fixture"}]))
        time.sleep(1.1)
        measured = counters()["sample"]
        assert "provider_limits" not in measured
        print("PASS opt-in provider quota, stale sample exclusion and unexpected-field rejection")
        assert 0 <= measured["cpu_percent"] <= 100 and measured["logical_cpus"] > 0
        assert 0 <= measured["memory_used_mib"] <= measured["memory_total_mib"]
        assert 0 <= measured["swap_used_mib"] <= measured["swap_total_mib"]
        time.sleep(10.1)
        assert "cpu_percent" not in counters()["sample"], "stale interval reached a new run"
        assert "Lab PC" in element("#wake-machine").text
        element("#wake-machine").click()
        browser.switch_to.alert.dismiss()
        # Never broadcast from a test. Revoke before exercising the request.
        write_private_text(a[2] / "host.json", '{"metrics":false}')
        result = browser.execute_async_script("""
            const done=arguments[1];
            rpc("machine.wake",{id:arguments[0]}).then(()=>done("unexpected"),e=>done(e.message));
        """,wake_id)
        assert "WAKE_UNAVAILABLE" in result, result
        assert counters() == {"enabled": False, "sample": None}
        print("PASS sampled CPU, RAM and swap over paired HTTPS with immediate opt-out")
        print("PASS opted-in host counters and revoked Wake-on-LAN target, no broadcast")
        for url in ("http://localhost", a[0], b[0]+"/#pair=invalid", b[0]+"/?secret=test", "https://user@example.org"):
            assert js("window.machineOrigin(arguments[0])", url) is None
        parent = browser.current_window_handle
        element(".wh-machines summary").click()
        element(".wh-machines input").send_keys(b[0])
        element(".wh-machines form button").click()
        wait.until(lambda d: len(d.window_handles) == 2)
        child = next(w for w in browser.window_handles if w != parent)
        browser.switch_to.window(child)
        wait.until(lambda d: js("document.getElementById('machine-share').open"))
        assert element("#machine-recipient").text == a[0]
        assert js("document.getElementById('gateway-id').textContent") == b[1]
        browser.switch_to.window(parent)
        assert "Confirm" in element(".wh-machine").text
        browser.switch_to.window(child)
        element("#machine-allow").click()
        browser.switch_to.window(parent)
        wait.until(lambda d: "1 online" in element(".wh-machine").text)
        assert "Synthetic" not in element(".wh-machine").text
        b[3].active_turn_id = 17
        wait.until(lambda d: "1 running" in element(".wh-machine").text)
        assert js("document.getElementById('gateway-id').textContent") == a[1] and "Synthetic test thread" in element(".wh-row").text
        assert not a[3].active_turn_id
        browser.switch_to.window(child)
        element("#stop-machine-share").click()
        browser.switch_to.window(parent)
        wait.until(lambda d: not d.find_elements(By.CSS_SELECTOR, ".wh-machine"))
        print("PASS explicit consent, live running count, origin isolation, route validation and immediate stop")


if __name__ == "__main__":
    main()
