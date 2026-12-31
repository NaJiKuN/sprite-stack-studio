/* VoxelStack Studio v1.5.7 — Lightweight Network-First PWA Service Worker */
const CACHE_NAME = "voxelstack-shell-v282";
const SHELL_URLS = [
  "/",
  "/manifest.webmanifest",
  "/icons/icon-192.png",
  "/icons/icon-512.png",
  "/icons/icon-maskable-512.png",
  "/styles.css?v=282",
  "/app.js?v=282",
  "/i18n.js?v=282",
  "/viewer3d.js?v=282",
  "/viewer3d_gl.js?v=282",
  "/editor4view.js?v=282",
  "/footprint_module.js?v=282",
  "/kitbash_module.js?v=282",
  "/palette_module.js?v=282",
  "/desktop_ux_module.js?v=282",
  "/atlas_inspector.js?v=282",
  "/slice_editor.js?v=282",
  "/material_module.js?v=282",
  "/modules/api_client.js?v=282",
  "/modules/tab_csg_ref.js?v=282",
  "/modules/tab_map_roster.js?v=282",
  "/modules/tab_universal_export.js?v=282",
  "/modules/track_b_editor_gl.js?v=282",
  "/runtime/sprite_stack_runtime.js?v=282",
  "/runtime/sprite_stack_runtime.js",
  "/runtime/vsvox_loader.js?v=282",
  "/runtime/vsvox_loader.js",
  "/runtime/voxel_gl_runtime.js?v=282",
  "/runtime/voxel_atlas_lru.js",
  "/runtime/shaders/voxel_dda.glsl",
  "/runtime/shaders/voxel_impostor.glsl",
  "/runtime/shaders/voxel_post.glsl"
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) =>
        Promise.all(
          SHELL_URLS.map((u) =>
            cache.add(u).catch((err) => console.warn("[sw] precache miss:", u, err))
          )
        )
      )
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
      .catch(() =>
        caches.match(req).then((hit) => {
          if (hit) return hit;
          if (req.mode === "navigate") {
            return caches.match("/").then((shell) => shell || new Response("Offline", { status: 503, statusText: "Offline" }));
          }
          return new Response("Offline", { status: 503, statusText: "Offline" });
        })
      )
  );
});
