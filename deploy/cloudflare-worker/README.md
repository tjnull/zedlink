# Optional Cloudflare Worker frontend

This template puts a Worker between a browser and a Cloudflare Tunnel. A
separate Tunnel hostname gives the Worker a reachable HTTPS origin. The connector
on the workstation connects to ZedLink over verified loopback TLS.

Cloudflare terminates TLS and can read traffic, including credentials and
transcripts. ZedLink pairing and desktop approvals remain required. Use a
browser for interactive Access login. Native apps have no Access login adapter.

## Prepare the route

1. Run `python3 tools/zedlink_manager.py manage-routes` and choose **a** to add
   **Cloudflare Tunnel + Access**. For a new installation, use **configure**.
   Enter the public Worker URL, for example `https://zedlink.example.com`.
   Keep the listener on loopback. Supply the local certificate and its hostname.
2. Run the route manager again and choose **w**. Select this profile and enter
   a different Tunnel hostname such as `zedlink-origin.example.com`. The manager
   prints the path to a new private directory. Use the files from that directory
   together. The **g** option generates a separate direct Tunnel template.
3. Review `cloudflared.yml`. Replace the tunnel UUID and credentials path for
   your named Tunnel. Verify `originServerName` matches the gateway certificate.
   Configure a trusted CA bundle in cloudflared if needed. Keep TLS verification on.
4. Protect the Tunnel hostname with an Access **Service Auth** policy allowing
   only a dedicated service token. Store its ID and secret as Worker secrets
   named `CF_ACCESS_CLIENT_ID` and `CF_ACCESS_CLIENT_SECRET`. Keep the values
   out of source files, URLs, browser code and command arguments.
5. In `wrangler.jsonc`, verify `ZEDLINK_PUBLIC_ORIGIN` matches the Worker custom
   domain and `ZEDLINK_ORIGIN` matches the separate Tunnel origin. Both need
   trusted HTTPS at the root. Protect the public domain with a human Access login
   policy before making it reachable. The Worker relies on this policy for
   public login enforcement. It does not validate Access JWTs.
6. Keep workers.dev, preview URLs and observability disabled. Verify logging
   settings omit sensitive headers, pairing bodies, transcripts and tool arguments.
   If the listener is disabled, use **t** to enable it and restart the gateway.
   ZedLink leaves deployment, DNS and Access policies under your control.

The Worker preserves ZedLink bearer headers, WebSocket subprotocols, paths,
queries and request IDs. It uses a fixed destination, refuses redirects, strips
client Access headers and cookies, and strips Set-Cookie on ordinary responses.
The runtime handles WebSocket upgrades directly. Request bodies are bounded to
2 MiB. The Worker disables caching and never retries a mutation.

Sign in to Access in the phone browser before pairing. The manager keeps the
one-use code out of Cloudflare QR links. Verify the public hostname and gateway
identity, then enter the displayed code manually. The local QR page can request
the challenge status stream, but Access or browser cookie rules may block it.
Check the paired-device list on the workstation if the watcher disconnects.

## Validation

Run these commands from the repository root. The second command needs the
local gateway binary and Python fixture dependencies.

```sh
node tools/test_cloudflare_worker.mjs
python3 tools/test_connection_routes.py
```

Local tests cover proxy decisions, pairing and authenticated requests through
a loopback gateway. The following checks still require real Cloudflare and phone access.

- Verify Access denies anonymous browsers and the origin rejects absent or
  incorrect service credentials. Check workers.dev and preview hostnames too.
- Sign in through Access, compare `/v1/gateway` with the local identity, pair
  a fresh browser and test revocation. A public probe from `check-routes` may
  require login even when the signed-in browser works.
- Check that `/v1/events` and `/v1/pairing-events` upgrade with
  `Sec-WebSocket-Protocol` intact. Interrupt the status watcher and replace a code.
- Send a native prompt, approve a tool, cancel a turn and restart the tunnel.
  Verify reconnect reconciles uncertain delivery without resubmission.

See [Worker WebSockets](https://developers.cloudflare.com/workers/examples/websockets/),
[Access service tokens](https://developers.cloudflare.com/cloudflare-one/access-controls/service-credentials/service-tokens/),
and [workers.dev controls](https://developers.cloudflare.com/workers/configuration/routing/workers-dev/).
