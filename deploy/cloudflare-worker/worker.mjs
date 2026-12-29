// Optional fixed-origin proxy. Cloudflare Access policy is configured separately.
// Never log requests: pairing bodies and WebSocket subprotocols contain secrets.
const MAX_BODY = 2 * 1024 * 1024;

function origin(value) {
  const url = new URL(value);
  if (url.protocol !== "https:" || url.username || url.password ||
      url.pathname !== "/" || url.search || url.hash) throw new Error("Invalid origin");
  return url;
}

function failure(status, message) {
  return new Response(message, { status, headers: { "Cache-Control": "no-store" } });
}

async function boundedBody(request) {
  if (!request.body) return undefined;
  const reader = request.body.getReader();
  const chunks = [];
  let length = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > MAX_BODY) {
        await reader.cancel();
        return null;
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const body = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) { body.set(chunk, offset); offset += chunk.byteLength; }
  return body;
}

export async function proxy(request, env, upstreamFetch = fetch) {
  let destination, publicOrigin;
  try {
    destination = origin(env.ZEDLINK_ORIGIN);
    publicOrigin = origin(env.ZEDLINK_PUBLIC_ORIGIN);
    if (destination.origin === publicOrigin.origin ||
        !env.CF_ACCESS_CLIENT_ID || !env.CF_ACCESS_CLIENT_SECRET) throw new Error("Missing config");
  } catch {
    return failure(503, "Configure fixed HTTPS origins and origin Access credentials.");
  }
  const incoming = new URL(request.url);
  if (incoming.origin !== publicOrigin.origin) return failure(403, "Unconfigured public origin.");
  // Only the challenge watcher runs from the workstation's local QR file.
  const localWatcher = incoming.pathname === "/v1/pairing-events" &&
    request.headers.get("Origin") === "null" &&
    request.headers.get("Upgrade")?.toLowerCase() === "websocket" &&
    request.headers.get("Sec-WebSocket-Protocol")?.split(",").some(value => value.trim() === "zedlink-pairing-v1");
  if (request.headers.has("Origin") && request.headers.get("Origin") !== publicOrigin.origin && !localWatcher) {
    return failure(403, "Unconfigured browser origin.");
  }
  if (incoming.pathname.startsWith("/cdn-cgi/")) return failure(404, "Unavailable.");
  if (!["GET", "HEAD", "POST", "DELETE"].includes(request.method)) return failure(405, "Unsupported method.");
  const upgrade = request.headers.get("Upgrade");
  if (upgrade && (upgrade.toLowerCase() !== "websocket" || request.method !== "GET" ||
      !["/v1/events", "/v1/pairing-events"].includes(incoming.pathname))) {
    return failure(400, "Unsupported upgrade.");
  }
  // Setting pathname cannot turn a //path into a caller-selected host.
  destination.pathname = incoming.pathname;
  destination.search = incoming.search;
  const headers = new Headers(request.headers);
  for (const name of [...headers.keys()]) {
    if (["host", "cookie", "forwarded", "content-length"].includes(name) ||
        name.startsWith("cf-access-") || name.startsWith("x-forwarded-")) headers.delete(name);
  }
  headers.set("CF-Access-Client-Id", env.CF_ACCESS_CLIENT_ID);
  headers.set("CF-Access-Client-Secret", env.CF_ACCESS_CLIENT_SECRET);
  let body;
  try { body = await boundedBody(request); }
  catch { return failure(400, "Request body interrupted."); }
  if (body === null) return failure(413, "Request too large.");
  try {
    const response = await upstreamFetch(destination.href, {
      method: request.method, headers, body, redirect: "manual", cache: "no-store",
    });
    if (response.status >= 300 && response.status < 400) {
      return failure(502, "Origin redirected; check its Access service-token policy.");
    }
    // Return the upgrade untouched so the runtime proxies frames and subprotocol.
    if (response.status === 101) return response;
    const responseHeaders = new Headers(response.headers);
    responseHeaders.set("Cache-Control", "no-store");
    responseHeaders.delete("Set-Cookie");
    return new Response(response.body, { status: response.status, headers: responseHeaders });
  } catch {
    return failure(502, "Origin unavailable; reconnect through the selected profile.");
  }
}

export default { fetch(request, env) { return proxy(request, env); } };
