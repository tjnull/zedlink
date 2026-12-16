"use strict";

const SHELL_CACHE = "zedlink-shell-v105";
const SHELL = [
  "/",
  "/style.css",
  "/app.js",
  "/ui.js",
  "/fonts/terminal-icons.woff2",
  "/manifest.webmanifest",
  "/icons/icon-192.png",
  "/icons/icon-512.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(SHELL_CACHE).then((cache) => cache.addAll(SHELL)));
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(caches.keys().then((keys) => Promise.all(
    keys.filter((key) => key !== SHELL_CACHE).map((key) => caches.delete(key)),
  )));
  self.clients.claim();
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin || url.pathname.startsWith("/v1/")) return;
  event.respondWith(fetch(event.request).then((response) => {
    if (response.ok && SHELL.includes(url.pathname)) {
      const copy = response.clone();
      event.waitUntil(caches.open(SHELL_CACHE).then((cache) => cache.put(event.request, copy)));
    }
    return response;
  }).catch(async () => {
    const cached = await caches.match(event.request);
    if (cached) return cached;
    // Only a navigation can use the cached app shell. Returning HTML for a
    // missing script or stylesheet produces a blank page after a route drop.
    if (event.request.mode === "navigate") return await caches.match("/") || Response.error();
    return Response.error();
  }));
});

self.addEventListener("push", (event) => {
  let data = {};
  try { data = event.data?.json() || {}; } catch { /* Show a generic notification. */ }
  const title = typeof data.title === "string" ? data.title : "ZedLink";
  const body = typeof data.body === "string" ? data.body : "A Zed Agent session changed.";
  const thread = typeof data.thread_id === "string" ? data.thread_id : null;
  const target = typeof data.target_id === "string" ? data.target_id : null;
  const parameters = new URLSearchParams();
  if (/^[0-9a-f]{64}$/.test(data.event)) parameters.set("event", data.event);
  if (target) parameters.set("target", target);
  if (thread) parameters.set("thread", thread);
  const url = parameters.size ? `/?${parameters}` : "/";
  event.waitUntil(Promise.all([
    self.registration.showNotification(title, {
      body,
      tag: typeof data.tag === "string" ? data.tag : "zedlink",
      icon: "/icons/icon-192.png",
      badge: "/icons/icon-192.png",
      data: { url },
      ...(["approval", "input"].includes(data.kind) ? {
        requireInteraction: true,
        actions: [{ action: "review", title: "Review request" }],
      } : {}),
    }),
    "setAppBadge" in self.navigator ? self.navigator.setAppBadge(Number.isInteger(data.unread) ? data.unread : 1) : Promise.resolve(),
  ]));
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const requested = new URL(event.notification.data?.url || "/", self.location.origin);
  const target = requested.origin === self.location.origin ? requested.href : `${self.location.origin}/`;
  event.waitUntil(self.clients.matchAll({ type: "window", includeUncontrolled: true }).then(async (clients) => {
    for (const client of clients) {
      if (new URL(client.url).origin === self.location.origin) {
        await client.navigate(target);
        return client.focus();
      }
    }
    return self.clients.openWindow(target);
  }));
});
