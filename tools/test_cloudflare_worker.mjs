import assert from "node:assert/strict";
import test from "node:test";
import worker, { proxy } from "../deploy/cloudflare-worker/worker.mjs";

const env = {
  ZEDLINK_PUBLIC_ORIGIN: "https://zedlink.example.com",
  ZEDLINK_ORIGIN: "https://origin.example.com",
  CF_ACCESS_CLIENT_ID: "fixture-id",
  CF_ACCESS_CLIENT_SECRET: "fixture-secret",
};
const request = (path = "/v1/gateway", options = {}) => new Request(env.ZEDLINK_PUBLIC_ORIGIN + path, options);

test("fixed destination preserves pairing, request ID, auth and origin; secrets stay server-side", async () => {
  const body = JSON.stringify({ code: "disposable-pairing-code", request_id: "unchanged-id" });
  let calls = 0;
  const result = await proxy(request("/v1/pair", { method: "POST", body, headers: {
    Authorization: "Bearer fixture-device", Origin: env.ZEDLINK_PUBLIC_ORIGIN,
    Cookie: "CF_Authorization=browser-session", "CF-Access-Client-Secret": "untrusted",
    "CF-Access-Jwt-Assertion": "browser-jwt", "X-Forwarded-Host": "untrusted",
  } }), env, async (url, options) => {
    calls++;
    assert.equal(url, env.ZEDLINK_ORIGIN + "/v1/pair");
    assert.equal(options.redirect, "manual");
    assert.equal(options.cache, "no-store");
    assert.equal(new TextDecoder().decode(options.body), body);
    assert.equal(options.headers.get("Authorization"), "Bearer fixture-device");
    assert.equal(options.headers.get("Origin"), env.ZEDLINK_PUBLIC_ORIGIN);
    assert.equal(options.headers.get("CF-Access-Client-Secret"), env.CF_ACCESS_CLIENT_SECRET);
    for (const header of ["Cookie", "CF-Access-Jwt-Assertion", "X-Forwarded-Host"]) assert.equal(options.headers.get(header), null);
    return new Response("paired", { headers: { "Set-Cookie": "CF_Authorization=origin-session", "Cache-Control": "public" } });
  });
  assert.equal(calls, 1);
  assert.equal(result.headers.get("Cache-Control"), "no-store");
  assert.equal(result.headers.get("Set-Cookie"), null);
  assert.equal(await result.text(), "paired");
});

test("both WebSocket paths preserve subprotocols and return the unaccepted upgrade", async () => {
  for (const path of ["/v1/events", "/v1/pairing-events"]) {
    const watcher = path === "/v1/pairing-events";
    const protocol = watcher ? "zedlink-pairing-v1, zedlink-pairing-token-fixture" : "zedlink-v1, zedlink-token-fixture";
    const upgrade = { status: 101, webSocket: { fixture: true } };
    const result = await proxy(request(path + "?pairing_id=fixture", { headers: {
      Upgrade: "websocket", "Sec-WebSocket-Protocol": protocol, Origin: watcher ? "null" : env.ZEDLINK_PUBLIC_ORIGIN,
    } }), env, async (url, options) => {
      assert.equal(new URL(url).search, "?pairing_id=fixture");
      assert.equal(options.headers.get("Sec-WebSocket-Protocol"), protocol);
      return upgrade;
    });
    assert.equal(result, upgrade);
  }
});

test("redirects and origin failures never retry or disclose origin response", async () => {
  for (const mode of ["redirect", "failure"]) {
    let calls = 0;
    const result = await proxy(request("/v1/rpc", { method: "POST", body: "fixture-prompt" }), env, async () => {
      calls++;
      if (mode === "failure") throw new Error("secret exception");
      return new Response("secret response", { status: 302, headers: { Location: "https://elsewhere.invalid" } });
    });
    assert.equal(calls, 1);
    assert.equal(result.status, 502);
    assert.doesNotMatch(await result.text(), /secret/);
    assert.equal(result.headers.get("Location"), null);
  }
});

test("bad config, unrelated hosts/origins and unsupported upgrades never contact origin", async () => {
  const cases = [
    [request(), { ...env, CF_ACCESS_CLIENT_SECRET: "" }],
    [request(), { ...env, ZEDLINK_ORIGIN: env.ZEDLINK_PUBLIC_ORIGIN }],
    [request(), { ...env, ZEDLINK_ORIGIN: "http://origin.example.com" }],
    [request(), { ...env, ZEDLINK_ORIGIN: "https://origin.example.com/prefix" }],
    [new Request("https://unexpected.workers.dev/v1/gateway"), env],
    [request("/v1/rpc", { method: "POST", headers: { Origin: "https://other.invalid" } }), env],
    [request("/v1/events", { headers: { Origin: "null", Upgrade: "websocket" } }), env],
    [request("/v1/pair", { method: "POST", headers: { Origin: "null" } }), env],
    [request("/cdn-cgi/access/get-identity"), env],
    [request("/v1/rpc", { headers: { Upgrade: "websocket" } }), env],
  ];
  for (const [req, config] of cases) {
    const result = await proxy(req, config, () => assert.fail("Unexpected origin request"));
    assert.ok(result.status >= 400);
  }
});

test("oversized bodies are bounded even without Content-Length", async () => {
  const result = await proxy(request("/v1/rpc", { method: "POST", body: "x".repeat(2 * 1024 * 1024 + 1) }), env,
    () => assert.fail("Oversized request reached origin"));
  assert.equal(result.status, 413);
});

test("protocol-relative path cannot replace fixed origin", async () => {
  await proxy(request("//attacker.invalid/v1/gateway"), env, async (url) => {
    assert.equal(new URL(url).origin, env.ZEDLINK_ORIGIN);
    return new Response("fixture");
  });
});

test("Workers fetch entry ignores execution context as a transport", async () => {
  const original = globalThis.fetch;
  globalThis.fetch = async () => new Response("fixture");
  try {
    const result = await worker.fetch(request(), env, { waitUntil() {} });
    assert.equal(result.status, 200);
  } finally { globalThis.fetch = original; }
});
