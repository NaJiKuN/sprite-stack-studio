/**
 * VoxelStack Studio Pro v2.7 — Duplicate, Mirror X & Persistent Kitbash Module
 *
 * Standalone ES module managing:
 * - Layer duplication & axis-aware Mirror X (flips Y/Z motion direction, keeps X)
 * - Mirroring attached sockets (X offset, yaw_deg, next fire_order in fire_group)
 * - Layer editor action bar (.layer-kitbash-bar + #layer-mirror-x-check)
 * - Persistent Kitbash library CRUD (/api/kitbash) & 1-click stamping
 */

let _kitbashItems = [];
let _idCounter = 0;

function deepClone(obj) {
  if (obj === null || obj === undefined) return obj;
  if (typeof structuredClone === "function") return structuredClone(obj);
  return JSON.parse(JSON.stringify(obj));
}

function clamp01(v, def = 0.5) {
  const n = Number(v);
  if (!Number.isFinite(n)) return def;
  return Math.max(0, Math.min(1, n));
}

function makeUniqueId(base, existingIds, suffixTag = "") {
  const cleaned = String(base || "item")
    .replace(/_(?:copy|mir|kb)(?:_[a-z0-9]+)*$/i, "")
    .replace(/[^a-zA-Z0-9_-]+/g, "_")
    .slice(0, 24) || "item";
  const stamp = Date.now().toString(36).slice(-4);
  const tag = suffixTag ? `_${suffixTag}` : "";
  let candidate = `${cleaned}${tag}_${stamp}`;
  while (existingIds.has(candidate)) {
    _idCounter = (_idCounter + 1) % 10000;
    candidate = `${cleaned}${tag}_${stamp}_${_idCounter}`;
  }
  return candidate;
}

function nextFireOrderForGroup(sockets, fireGroup) {
  const fg = String(fireGroup || "main");
  let maxOrder = -1;
  for (const s of sockets) {
    if (!s) continue;
    if (String(s.fire_group || "main") !== fg) continue;
    const fo = Number(s.fire_order);
    if (Number.isFinite(fo) && fo > maxOrder) maxOrder = fo;
  }
  return maxOrder + 1;
}

function defaultT(ctx) {
  return typeof ctx?.t === "function" ? ctx.t : (k) => k;
}

/**
 * Duplicate a layer (optionally mirrored across X) together with its child sockets and recoil.
 * Axis-aware rotation rule on mirrorX:
 * - Y or Z axis -> flip motion.direction
 * - X axis -> keep motion.direction unchanged
 */
export function duplicateLayerEntry(ctx, layerId, { mirrorX = false } = {}) {
  const overrides = ctx?.getOverrides?.();
  if (!overrides || !Array.isArray(overrides.layers)) return null;
  const srcIdx = overrides.layers.findIndex((l) => l && l.id === layerId);
  if (srcIdx < 0) return null;

  const src = overrides.layers[srcIdx];
  const t = defaultT(ctx);
  const existingLayerIds = new Set(overrides.layers.map((l) => l?.id).filter(Boolean));
  const newLayerId = makeUniqueId(src.id || "layer", existingLayerIds, mirrorX ? "mir" : "copy");

  const cloned = deepClone(src);
  cloned.id = newLayerId;
  const srcName = String(src.name || src.id || "Layer");
  cloned.name = mirrorX ? `${srcName} (Mirror X)` : `${srcName} (Copy)`;
  cloned.visible = src.visible !== false;

  const tx = cloned.transform && typeof cloned.transform === "object" ? cloned.transform : {};
  const srcPivot = Array.isArray(src.transform?.pivot) ? src.transform.pivot : [0.5, 0.5];
  cloned.transform = {
    x: Number(tx.x || 0),
    y: Number(tx.y || 0),
    z: Number(tx.z || 0),
    scale: Number(tx.scale || 1.0),
    yaw_deg: Number(tx.yaw_deg || 0),
    pivot: [clamp01(srcPivot[0], 0.5), clamp01(srcPivot[1], 0.5)],
    pivot_z: clamp01(tx.pivot_z ?? src.transform?.pivot_z, 0.5)
  };

  if (mirrorX) {
    cloned.mirror_x = !Boolean(src.mirror_x);
    cloned.transform.x = -Number(src.transform?.x || 0);
    cloned.transform.yaw_deg = -Number(src.transform?.yaw_deg || 0);
    const px = Math.round(clamp01(1.0 - Number(srcPivot[0] ?? 0.5), 0.5) * 10000) / 10000;
    const py = Math.round(clamp01(Number(srcPivot[1] ?? 0.5), 0.5) * 10000) / 10000;
    cloned.transform.pivot = [px, py];

    if (cloned.motion && typeof cloned.motion === "object") {
      const axis = String(cloned.motion.axis || "z").toLowerCase();
      if (axis === "y" || axis === "z") {
        cloned.motion.direction = Number(src.motion?.direction) < 0 ? 1 : -1;
      }
      // If axis === "x", preserve motion.direction unchanged!
    }
  } else {
    cloned.mirror_x = Boolean(src.mirror_x);
  }

  const newLayer = ctx?.normalizeLayer ? ctx.normalizeLayer(cloned, overrides.layers.length) : cloned;
  overrides.layers.splice(srcIdx + 1, 0, newLayer);

  if (!Array.isArray(overrides.sockets)) overrides.sockets = [];
  const existingSockIds = new Set(overrides.sockets.map((s) => s?.id).filter(Boolean));
  const childSockets = overrides.sockets.filter((s) => s && s.parent_id === src.id);
  for (const s of childSockets) {
    const cs = deepClone(s);
    const newSockId = makeUniqueId(s.id || "sock", existingSockIds, mirrorX ? "mir" : "copy");
    existingSockIds.add(newSockId);
    cs.id = newSockId;
    cs.parent_id = newLayer.id;
    if (mirrorX) {
      const off = Array.isArray(s.offset_1x_px) ? s.offset_1x_px : [0, 0];
      cs.offset_1x_px = [-Number(off[0] || 0), Number(off[1] || 0)];
      cs.yaw_deg = -Number(s.yaw_deg || 0);
    }
    const fg = String(cs.fire_group || "main");
    cs.fire_order = nextFireOrderForGroup(overrides.sockets, fg);
    const normSock = ctx?.normalizeSocket ? ctx.normalizeSocket(cs, overrides.sockets.length) : cs;
    overrides.sockets.push(normSock);
  }

  if (!overrides.recoil_by_part || typeof overrides.recoil_by_part !== "object") {
    overrides.recoil_by_part = {};
  }
  if (overrides.recoil_by_part[src.id]) {
    const cr = deepClone(overrides.recoil_by_part[src.id]);
    overrides.recoil_by_part[newLayer.id] = ctx?.normalizeRecoil ? ctx.normalizeRecoil(cr) : cr;
  }

  ctx?.setSelectedPartId?.(newLayer.id);
  ctx?.markDirty?.(true);
  ctx?.pushHistory?.();
  ctx?.renderPartsList?.();
  ctx?.renderSelectedPartEditor?.();
  ctx?.syncSocketsToViewport?.();
  ctx?.syncLayerXyDragButton?.();
  ctx?.syncArticulationControlsState?.();
  ctx?.schedulePreviewBuild?.("draft");
  ctx?.showToast?.(t(mirrorX ? "toast_layer_mirrored" : "toast_layer_duplicated", { name: newLayer.name }));
  return newLayer;
}

/**
 * Render Duplicate / Mirror X / Save Kitbash action bar + inline mirror_x checkbox for external layer editor.
 */
export function renderLayerKitbashControls(ctx, layer) {
  const t = defaultT(ctx);
  const wrap = document.createElement("div");

  const bar = document.createElement("div");
  bar.className = "layer-kitbash-bar";

  const dupBtn = document.createElement("button");
  dupBtn.id = "btn-layer-duplicate";
  dupBtn.type = "button";
  dupBtn.className = "btn btn-xs";
  dupBtn.textContent = t("btn_dup_layer");
  dupBtn.addEventListener("click", () => duplicateLayerEntry(ctx, layer.id, { mirrorX: false }));

  const mirBtn = document.createElement("button");
  mirBtn.id = "btn-layer-mirror-x";
  mirBtn.type = "button";
  mirBtn.className = "btn btn-xs btn-teal";
  mirBtn.textContent = t("btn_mirror_x_layer");
  mirBtn.addEventListener("click", () => duplicateLayerEntry(ctx, layer.id, { mirrorX: true }));

  const saveBtn = document.createElement("button");
  saveBtn.id = "btn-layer-save-kitbash";
  saveBtn.type = "button";
  saveBtn.className = "btn btn-xs";
  saveBtn.textContent = t("btn_save_kitbash");
  saveBtn.addEventListener("click", () => {
    saveLayerAsKitbash(ctx, layer).catch((err) => {
      ctx?.showToast?.(t("toast_error", { msg: err.message }), "error");
    });
  });

  bar.appendChild(dupBtn);
  bar.appendChild(mirBtn);
  bar.appendChild(saveBtn);
  wrap.appendChild(bar);

  const mirLabel = document.createElement("label");
  mirLabel.className = "param-inline-check";
  mirLabel.style.marginTop = "6px";
  const mirCheck = document.createElement("input");
  mirCheck.id = "layer-mirror-x-check";
  mirCheck.className = "cad-check";
  mirCheck.type = "checkbox";
  mirCheck.checked = Boolean(layer.mirror_x);
  mirCheck.addEventListener("change", () => {
    layer.mirror_x = Boolean(mirCheck.checked);
    ctx?.markDirty?.(true);
    ctx?.pushHistory?.();
    ctx?.renderPartsList?.();
    ctx?.renderSelectedPartEditor?.();
    ctx?.schedulePreviewBuild?.("draft");
  });
  const mirSpan = document.createElement("span");
  mirSpan.textContent = t("lbl_mirror_x");
  mirLabel.appendChild(mirCheck);
  mirLabel.appendChild(mirSpan);
  wrap.appendChild(mirLabel);

  return wrap;
}

async function requestJson(ctx, url, opts) {
  if (typeof ctx?.apiJson === "function") return ctx.apiJson(url, opts);
  const res = await fetch(url, opts);
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body?.detail || `HTTP ${res.status}`);
  return body;
}

/**
 * Fetch persistent Kitbash items from GET /api/kitbash and update local cache.
 */
export async function fetchKitbashItems(ctx) {
  const data = await requestJson(ctx, "/api/kitbash");
  _kitbashItems = Array.isArray(data?.items) ? data.items : [];
  return _kitbashItems;
}

/**
 * Save an external layer (+ attached sockets + recoil) to POST /api/kitbash.
 */
export async function saveLayerAsKitbash(ctx, layer) {
  if (!layer) return null;
  const t = defaultT(ctx);
  const defaultName = layer.name || layer.id || t("kitbash_default_name");
  const prompted = (typeof window !== "undefined" && typeof window.prompt === "function")
    ? window.prompt(t("kitbash_prompt_name"), defaultName)
    : defaultName;
  if (prompted === null) return null;
  const name = String(prompted).trim() || defaultName;

  const overrides = ctx?.getOverrides?.() || {};
  const sockets = (overrides.sockets || [])
    .filter((s) => s && s.parent_id === layer.id)
    .map((s) => deepClone(s));
  const recoil = overrides.recoil_by_part?.[layer.id]
    ? deepClone(overrides.recoil_by_part[layer.id])
    : null;

  const res = await requestJson(ctx, "/api/kitbash", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      name,
      layer: deepClone(layer),
      sockets,
      recoil
    })
  });
  if (Array.isArray(res?.items)) {
    _kitbashItems = res.items;
  } else {
    await fetchKitbashItems(ctx).catch(() => {});
  }
  ctx?.showToast?.(t("toast_kitbash_saved", { name }));
  return res?.item || null;
}

/**
 * Render Kitbash library items inside #add-layer-kitbash-list.
 */
export function renderKitbashList(ctx, containerEl, selectedItemId, onSelect, onDelete) {
  if (!containerEl) return;
  const t = defaultT(ctx);
  containerEl.innerHTML = "";

  if (!Array.isArray(_kitbashItems) || _kitbashItems.length === 0) {
    const empty = document.createElement("div");
    empty.className = "kitbash-empty";
    empty.textContent = t("kitbash_empty");
    containerEl.appendChild(empty);
    return;
  }

  for (const item of _kitbashItems) {
    const row = document.createElement("div");
    row.className = `kitbash-item-row${item.id === selectedItemId ? " active" : ""}`;

    const main = document.createElement("div");
    main.className = "kitbash-item-main";

    const title = document.createElement("div");
    title.className = "kitbash-item-title";
    title.textContent = item.name || item.layer?.name || item.id;
    title.title = title.textContent;

    const sockCount = Array.isArray(item.sockets) ? item.sockets.length : 0;
    const recoilPart = item.recoil?.enabled ? " · R" : "";
    const mirrorPart = item.layer?.mirror_x ? " · ⇄X" : "";
    const meta = document.createElement("span");
    meta.className = "kitbash-item-meta";
    meta.textContent = t("kitbash_meta_badge", {
      sockets: sockCount,
      recoil: recoilPart,
      mirror: mirrorPart
    });

    main.appendChild(title);
    main.appendChild(meta);

    const delBtn = document.createElement("button");
    delBtn.type = "button";
    delBtn.className = "btn btn-xs btn-danger kitbash-item-delete";
    delBtn.textContent = "✕";
    delBtn.setAttribute("aria-label", "Delete");
    delBtn.addEventListener("click", async (e) => {
      e.stopPropagation();
      const confirmed = typeof window !== "undefined" && typeof window.confirm === "function"
        ? window.confirm(t("confirm_delete_kitbash", { name: item.name || item.id }))
        : true;
      if (!confirmed) return;
      try {
        const res = await requestJson(ctx, `/api/kitbash/${encodeURIComponent(item.id)}`, {
          method: "DELETE"
        });
        _kitbashItems = Array.isArray(res?.items)
          ? res.items
          : _kitbashItems.filter((x) => x.id !== item.id);
        ctx?.showToast?.(t("toast_kitbash_deleted", { name: item.name || item.id }));
        onDelete?.(item);
      } catch (err) {
        ctx?.showToast?.(t("toast_error", { msg: err.message }), "error");
      }
    });

    row.appendChild(main);
    row.appendChild(delBtn);
    row.addEventListener("click", () => onSelect?.(item));
    containerEl.appendChild(row);
  }
}

/**
 * Stamp a Kitbash item onto the current asset with fresh unique IDs, sockets, recoil, and optional Auto Snap Z.
 */
export function stampKitbashItem(ctx, item, { parentId = "base_hull", autoSnap = true } = {}) {
  if (!item || !item.layer) return null;
  const overrides = ctx?.getOverrides?.();
  if (!overrides) return null;
  if (!Array.isArray(overrides.layers)) overrides.layers = [];
  if (!Array.isArray(overrides.sockets)) overrides.sockets = [];
  if (!overrides.recoil_by_part || typeof overrides.recoil_by_part !== "object") {
    overrides.recoil_by_part = {};
  }

  const t = defaultT(ctx);
  const existingLayerIds = new Set(overrides.layers.map((l) => l?.id).filter(Boolean));
  const newLayerId = makeUniqueId(item.layer.id || item.name || "kitbash", existingLayerIds, "kb");

  const rawLayer = deepClone(item.layer);
  rawLayer.id = newLayerId;
  rawLayer.name = item.name || rawLayer.name || newLayerId;
  rawLayer.parent_id = parentId || "base_hull";
  rawLayer.visible = true;
  if (!rawLayer.transform || typeof rawLayer.transform !== "object") {
    rawLayer.transform = { x: 0, y: 0, z: 0, scale: 1.0, yaw_deg: 0, pivot: [0.5, 0.5], pivot_z: 0.5 };
  } else {
    rawLayer.transform.pivot_z = clamp01(rawLayer.transform.pivot_z, 0.5);
  }
  if (autoSnap) {
    const vp = ctx?.getViewport?.();
    const preset = ctx?.getPipelinePreset?.();
    const bounds = vp?.getPartBoundsInfo?.(rawLayer.parent_id);
    const zTop = bounds?.z_top ?? preset?.slice_count ?? 36;
    rawLayer.transform.z = Math.round(zTop);
  }

  const newLayer = ctx?.normalizeLayer ? ctx.normalizeLayer(rawLayer, overrides.layers.length) : rawLayer;
  overrides.layers.push(newLayer);

  const existingSockIds = new Set(overrides.sockets.map((s) => s?.id).filter(Boolean));
  for (const s of (item.sockets || [])) {
    if (!s) continue;
    const cs = deepClone(s);
    const newSockId = makeUniqueId(s.id || "sock", existingSockIds, "kb");
    existingSockIds.add(newSockId);
    cs.id = newSockId;
    cs.parent_id = newLayerId;
    cs.fire_order = nextFireOrderForGroup(overrides.sockets, String(cs.fire_group || "main"));
    const normSock = ctx?.normalizeSocket ? ctx.normalizeSocket(cs, overrides.sockets.length) : cs;
    overrides.sockets.push(normSock);
  }

  if (item.recoil && typeof item.recoil === "object") {
    const cr = deepClone(item.recoil);
    overrides.recoil_by_part[newLayerId] = ctx?.normalizeRecoil ? ctx.normalizeRecoil(cr) : cr;
  }

  ctx?.setSelectedPartId?.(newLayerId);
  ctx?.markDirty?.(true);
  ctx?.pushHistory?.();
  ctx?.switchParamTab?.("parts");
  ctx?.renderPartsList?.();
  ctx?.renderSelectedPartEditor?.();
  ctx?.syncSocketsToViewport?.();
  ctx?.syncLayerXyDragButton?.();
  ctx?.syncArticulationControlsState?.();
  if (newLayer.motion && newLayer.motion.mode !== "static") {
    ctx?.enableAutoAnimIfNeeded?.();
  }
  ctx?.showToast?.(t("toast_kitbash_stamped", { name: newLayer.name }));
  ctx?.schedulePreviewBuild?.("draft");
  return newLayer;
}
