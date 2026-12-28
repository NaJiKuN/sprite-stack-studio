/* VoxelStack Studio v1.5.6 — Lightweight Network-First PWA Service Worker */
const CACHE_NAME = "voxelstack-shell-v270";
const SHELL_URLS = [
  "/",
  "/manifest.webmanifest",
  "/icons/icon-192.png",
  "/icons/icon-512.png",
  "/icons/icon-maskable-512.png",
  "/styles.css?v=270",
  "/app.js?v=270",
  "/i18n.js?v=270",
  "/viewer3d.js?v=270",
  "/viewer3d_gl.js?v=270",
  "/editor4view.js?v=270",
  "/footprint_module.js?v=270",
  "/kitbash_module.js?v=270",
  "/palette_module.js?v=270",
  "/desktop_ux_module.js?v=270",
  "/atlas_inspector.js?v=270",
  "/slice_editor.js?v=270",
  "/material_module.js?v=270",
  "/modules/api_client.js?v=270",
  "/modules/tab_csg_ref.js?v=270",
  "/modules/tab_map_roster.js?v=270",
  "/modules/tab_universal_export.js?v=270",
  "/runtime/sprite_stack_runtime.js?v=270"
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(SHELL_URLS).catch(() => {}))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  // Never intercept or cache live API mutations/previews
  if (url.origin !== self.location.origin || url.pathname.startsWith("/api/")) {
    return;
  }

  // Network-first so local code updates always load immediately, with offline shell fallback
  event.respondWith(
    fetch(req)
      .then((res) => {
        if (res && res.status === 200 && res.type === "basic") {
          const copy = res.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(req, copy).catch(() => {}));
        }
        return res;
      })
      .catch(() => caches.match(req).then((hit) => hit || caches.match("/")))
  );
});
