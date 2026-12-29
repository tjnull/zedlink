// Invoked by test_connection_routes.py with a disposable, trusted local gateway.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import worker from "../deploy/cloudflare-worker/worker.mjs";

const { origin, gateway, code } = JSON.parse(readFileSync(0, "utf8"));
assert.match(origin, /^https:\/\/localhost:\d+$/);
const env = {
  ZEDLINK_PUBLIC_ORIGIN: "https://zedlink.example.test",
  ZEDLINK_ORIGIN: origin,
  CF_ACCESS_CLIENT_ID: "fixture",
  CF_ACCESS_CLIENT_SECRET: "fixture",
};
async function call(path, payload, token) {
  const headers = { Origin: env.ZEDLINK_PUBLIC_ORIGIN };
  if (payload) headers["Content-Type"] = "application/json";
  if (token) headers.Authorization = "Bearer " + token;
  const response = await worker.fetch(new Request(env.ZEDLINK_PUBLIC_ORIGIN + path, {
    method: payload ? "POST" : "GET", headers, body: JSON.stringify(payload),
  }), env);
  assert.equal(response.headers.get("cache-control"), "no-store");
  return response;
}

const discovery = await (await call("/v1/gateway")).json();
assert.ok(discovery.version === 1 && discovery.gateway_id === gateway);
const rpc = { version: 1, request_id: crypto.randomUUID(), method: "instance.list", params: {} };
assert.equal((await call("/v1/rpc", rpc)).status, 401);
const pair = { code, device_name: "Disposable Worker fixture" };
const paired = await (await call("/v1/pair", pair)).json();
assert.ok(paired.gateway_id === gateway && paired.token);
assert.ok((await call("/v1/pair", pair)).status >= 400);
const reply = await (await call("/v1/rpc", rpc, paired.token)).json();
assert.ok(reply.request_id === rpc.request_id && reply.result && !reply.error);
console.log("PASS Worker handler through loopback TLS, discovery, one-use pairing and authenticated RPC");
