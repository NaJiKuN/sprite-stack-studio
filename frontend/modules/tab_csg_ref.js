/**
 * VoxelStack Studio v1.5.6 — CSG Builder, Mode Grid-Snap Refine & Look-Round 6-Pass Strip Tab
 */

import { t, applyI18nToContainer } from "../i18n.js?v=287";
import {
  csgBuild,
  plyBuild,
  llmAuthorCheck,
  refRefine,
  refLookRound,
  validateAsset,
  buildFormData,
  toPngDataUrl,
  safeAssetUrl
} from "./api_client.js?v=287";

const BODY_PLANS = [
  { id: "biped_trooper", label: "Biped Trooper (Infantry)" },
  { id: "quadruped_mech", label: "Quadruped Mech (Walker)" },
  { id: "tracked_hull", label: "Tracked Hull (Armor)" },
  { id: "vtol_craft", label: "VTOL Craft (Aircraft)" },
  { id: "turret_bunker", label: "Turret Bunker (Defense)" }
];

const SURFACE_PATTERNS = [
  { id: "panel_seams", label: "Panel Seams" },
  { id: "rivet_trim", label: "Rivet Trim" },
  { id: "bayer_weathering", label: "Bayer Weathering" }
];

const DEFAULT_VSCSG_SNIPPET = JSON.stringify(
  {
    schema: "vscsg/2",
    asset_id: "custom_crate",
    voxel_size: 1.0,
    parts: [
      {
        id: "body",
        ops: [
          { op: "box", center: [0, 0, 8], size: [18, 18, 16], color: "#5e6a75" },
          { op: "box", center: [0, 0, 16.5], size: [14, 14, 2], color: "#38b2ac", team: true }
        ]
      }
    ]
  },
  null,
  2
);

const DEFAULT_VSPLY_SNIPPET = JSON.stringify(
  {
    schema: "vsply/1",
    asset_id: "starter_turret",
    role: "turret",
    canonical_dz: 1.0,
    default_elev_deg: 42.8,
    solid_interior: true,
    legend: {
      ".": null,
      "D": { color: "#232a32", material_id: 5 },
      "A": { color: "#586675", material_id: 0 },
      "M": { color: "#8e9ba8", material_id: 2 },
      "L": { color: "#b8c2cc", material_id: 6 },
      "T": { color: "#3dadea", team: 1.0, material_id: 1 },
      "E": { color: "#45e6ff", emissive: 0.95, material_id: 15 }
    },
    parts: [
      {
        id: "base",
        parent_id: null,
        attach_xyz: [0, 0, 0],
        layers: [
          {
            op: "ascii_grid",
            grid: [
              "..DDDDDD..",
              ".DDDDDDDD.",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              "DDDDDDDDDD",
              ".DDDDDDDD.",
              "..DDDDDD.."
            ],
            extrude: 3
          },
          {
            op: "ascii_grid",
            grid: [
              "...TTTT...",
              "..AATTTT..",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              ".AATTTTAA.",
              "..AATTTT..",
              "...TTTT..."
            ],
            extrude: 3
          }
        ]
      },
      {
        id: "turret",
        parent_id: "base",
        attach_xyz: [0, 0, 5.0],
        layers: [
          {
            op: "ascii_grid",
            grid: [
              "..AAAAA..",
              ".AAAAAAA.",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              "TTAAAAATT",
              ".AAAAAAA.",
              "..AAAAA.."
            ],
            extrude: 3
          },
          {
            op: "ascii_grid",
            grid: [
              ".........",
              "..LLLLL..",
              ".LLLLLLL.",
              ".LLLLLLL.",
              ".LLLLLLL.",
              ".LLEEELL.",
              "..LEEEL..",
              "...EEE...",
              "........."
            ],
            extrude: 2
          }
        ]
      },
      {
        id: "gun",
        parent_id: "turret",
        attach_xyz: [0, 2.0, 2.0],
        layers: [
          {
            op: "ascii_grid",
            grid: ["MM", "MM", "DD", "DD", "DD", "DD", "LL", "LL"],
            extrude: 2,
            offset_xy: [0, 3]
          }
        ]
      }
    ],
    sockets: [
      {
        id: "muzzle_0",
        parent_id: "gun",
        kind: "muzzle",
        local_offset_px: [0.0, 7.0],
        local_z_px: 1.0,
        yaw_deg: 0.0,
        fire_group: "main"
      }
    ]
  },
  null,
  2
);

function esc(val) {
  return String(val ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function fmtNum(v, digits = 3) {
  const n = Number(v);
  return Number.isFinite(n) ? n.toFixed(digits) : "--";
}

function fmtPct(v, digits = 1) {
  const n = Number(v);
  return Number.isFinite(n) ? `${(n * 100).toFixed(digits)}%` : "--";
}

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${esc(ok ? passText : warnText)}</span>`;
}

function severityBadgeHtml(severity) {
  const sev = String(severity || "info").toUpperCase();
  let cls = "v153-badge v153-badge-info";
  if (sev === "ERROR" || sev === "FAIL") cls = "v153-badge v153-badge-error";
  else if (sev === "WARN" || sev === "WARNING") cls = "v153-badge v153-badge-warn";
  else if (sev === "OK" || sev === "PASS") cls = "v153-badge v153-badge-pass";
  return `<span class="${cls}">${esc(sev)}</span>`;
}

function tr(key, fallback, vars = null) {
  if (typeof t !== "function") return fallback;
  const v = t(key, vars);
  return v && v !== key ? v : fallback;
}

function applyI18nSafe(root) {
  if (!root) return;
  root.querySelectorAll("[data-i18n]").forEach((el) => {
    if (el.dataset.i18nFallback === undefined) el.dataset.i18nFallback = el.textContent;
  });
  root.querySelectorAll("[data-i18n-placeholder]").forEach((el) => {
    if (el.dataset.i18nPhFallback === undefined) el.dataset.i18nPhFallback = el.getAttribute("placeholder") || "";
  });
  root.querySelectorAll("[data-i18n-title]").forEach((el) => {
    if (el.dataset.i18nTitleFallback === undefined) el.dataset.i18nTitleFallback = el.getAttribute("title") || "";
  });
  if (typeof applyI18nToContainer === "function") {
    applyI18nToContainer(root);
  }
  root.querySelectorAll("[data-i18n]").forEach((el) => {
    const k = el.getAttribute("data-i18n");
    if (k && el.textContent === k) el.textContent = el.dataset.i18nFallback || "";
  });
  root.querySelectorAll("[data-i18n-placeholder]").forEach((el) => {
    const k = el.getAttribute("data-i18n-placeholder");
    if (k && el.getAttribute("placeholder") === k) el.setAttribute("placeholder", el.dataset.i18nPhFallback || "");
  });
  root.querySelectorAll("[data-i18n-title]").forEach((el) => {
    const k = el.getAttribute("data-i18n-title");
    if (k && el.getAttribute("title") === k) el.setAttribute("title", el.dataset.i18nTitleFallback || "");
  });
}

/**
 * v1.7.2 Non-Destructive Region Recolor Preview (`RegionPreview`) — pure ESM state & Canvas2D helpers.
 * Uses Canvas2D `source-atop` compositing on a scratch buffer so original pixels are never mutated.
 */
export function createRegionPreviewState(width = 64, height = 64, sliceCount = 1) {
  const w = Math.max(1, Math.floor(Number(width) || 64));
  const h = Math.max(1, Math.floor(Number(height) || 64));
  const sc = Math.max(1, Math.floor(Number(sliceCount) || 1));
  const rw = Math.max(1, Math.min(w, Math.floor(w * 0.4)));
  const rh = Math.max(1, Math.min(h, Math.floor(h * 0.4)));
  return {
    width: w,
    height: h,
    sliceCount: sc,
    sliceIndex: 0,
    rect: {
      x: Math.floor((w - rw) / 2),
      y: Math.floor((h - rh) / 2),
      w: rw,
      h: rh
    },
    color: "#38bdf8",
    opacity: 0.55
  };
}

export function clampRegionRect(rect, width, height) {
  const maxW = Math.max(1, Math.floor(Number(width) || 1));
  const maxH = Math.max(1, Math.floor(Number(height) || 1));
  let x = Math.floor(Number(rect?.x) || 0);
  let y = Math.floor(Number(rect?.y) || 0);
  let w = Math.max(1, Math.floor(Number(rect?.w) || 1));
  let h = Math.max(1, Math.floor(Number(rect?.h) || 1));
  w = Math.min(w, maxW);
  h = Math.min(h, maxH);
  x = Math.max(0, Math.min(maxW - w, x));
  y = Math.max(0, Math.min(maxH - h, y));
  return { x, y, w, h };
}

export function stepRegionSelectionKey(state, key, shiftKey = false) {
  if (!state || typeof state !== "object") return state;
  const next = {
    ...state,
    rect: { ...(state.rect || { x: 0, y: 0, w: 1, h: 1 }) }
  };
  const k = String(key || "");
  if (k === "[" || k === "PageUp") {
    next.sliceIndex = (next.sliceIndex - 1 + next.sliceCount) % next.sliceCount;
    return next;
  }
  if (k === "]" || k === "PageDown") {
    next.sliceIndex = (next.sliceIndex + 1) % next.sliceCount;
    return next;
  }
  if (shiftKey) {
    if (k === "ArrowRight") next.rect.w += 1;
    else if (k === "ArrowLeft") next.rect.w = Math.max(1, next.rect.w - 1);
    else if (k === "ArrowDown") next.rect.h += 1;
    else if (k === "ArrowUp") next.rect.h = Math.max(1, next.rect.h - 1);
    else return next;
    // Clamp resize without shifting anchor x,y outside bounds
    next.rect.w = Math.max(1, Math.min(next.width - next.rect.x, next.rect.w));
    next.rect.h = Math.max(1, Math.min(next.height - next.rect.y, next.rect.h));
    return next;
  }
  if (k === "ArrowRight") next.rect.x += 1;
  else if (k === "ArrowLeft") next.rect.x -= 1;
  else if (k === "ArrowDown") next.rect.y += 1;
  else if (k === "ArrowUp") next.rect.y -= 1;
  else return next;
  next.rect = clampRegionRect(next.rect, next.width, next.height);
  return next;
}

export function applyRegionRecolorPreview(ctx, baseSource, rect, colorHex = "#38bdf8", opacity = 0.55) {
  if (!ctx || !baseSource) return { ok: false, composite: null };
  const w = Number(baseSource.width) || 64;
  const h = Number(baseSource.height) || 64;
  const r = clampRegionRect(rect, w, h);
  const alpha = Math.max(0, Math.min(1, Number(opacity) || 0.55));
  ctx.save();
  ctx.clearRect(0, 0, w, h);
  ctx.globalCompositeOperation = "source-over";
  ctx.globalAlpha = 1.0;
  ctx.drawImage(baseSource, 0, 0);
  ctx.beginPath();
  ctx.rect(r.x, r.y, r.w, r.h);
  ctx.clip();
  ctx.globalCompositeOperation = "source-atop";
  ctx.globalAlpha = alpha;
  ctx.fillStyle = String(colorHex || "#38bdf8");
  ctx.fillRect(r.x, r.y, r.w, r.h);
  ctx.restore();
  return { ok: true, composite: "source-atop", rect: r, color: String(colorHex || "#38bdf8"), opacity: alpha };
}

function fmtPatchValue(v) {
  if (v === undefined) return "--";
  if (v === null) return "null";
  if (typeof v === "object") {
    try { return JSON.stringify(v); } catch (_) { return String(v); }
  }
  return String(v);
}

function renderAestheticCardHtml(aes) {
  if (!aes || typeof aes !== "object") return "";
  const score = Math.max(0, Math.min(100, Number(aes.aesthetic_score) || 0));
  const ok = Boolean(aes.ok);
  const g1x = aes.gameplay_1x_legibility || {};
  const vh = aes.value_hierarchy || {};
  const sil = aes.silhouette_complexity || {};
  const bc = aes.biome_contrast_de || {};
  const hints = Array.isArray(aes.repair_hints) ? aes.repair_hints : [];
  const barColor = score >= 80 ? "#10b981" : (score >= 60 ? "#f59e0b" : "#ef4444");
  const silFill = sil.vfill3d_core != null ? fmtNum(sil.vfill3d_core, 3) : fmtNum(sil.bbox_fill_2d_open, 3);
  const silLabel = sil.vfill3d_core != null ? "vfill3d" : "fill2d";

  return `
    <div id="v153-ac-aesthetic-card" class="v153-diag-card" style="margin-top:8px;">
      <div class="v153-res-row" style="justify-content:space-between;">
        <div>
          <strong data-i18n="csg_aqa_title">${esc(tr("csg_aqa_title", "Aesthetic QA (v1.6.9)"))}</strong>
          <span class="v153-badge v153-badge-info">${esc(aes.biome || "temperate")}</span>
        </div>
        ${badgeHtml(ok, tr("csg_aqa_pass", "PASS"), tr("csg_warn", "WARN"))}
      </div>
      <div style="display:flex;align-items:center;gap:8px;margin:6px 0;">
        <div style="flex:1;height:8px;background:rgba(148,163,184,0.18);border-radius:4px;overflow:hidden;">
          <div style="width:${score.toFixed(1)}%;height:100%;background:${barColor};"></div>
        </div>
        <span class="v153-mono" style="min-width:56px;text-align:right;font-weight:600;">${score.toFixed(1)}/100</span>
      </div>
      <div class="v153-gauges-grid">
        <div class="v153-gauge-card">
          <div class="v153-gauge-top"><span data-i18n="csg_aes_1x">${esc(tr("csg_aes_1x", "Readability 1×"))}</span>${badgeHtml(Boolean(g1x.gameplay_1x_ok))}</div>
          <div class="v153-gauge-val">${esc(g1x.fg_1x_px ?? "--")} px · ret ${fmtPct(g1x.mass_retention, 0)}</div>
          <div class="v153-gauge-sub">cc=${fmtPct(g1x.largest_cc_ratio, 0)} · accent=${esc(g1x.accent_px_1x ?? "--")} px</div>
        </div>
        <div class="v153-gauge-card">
          <div class="v153-gauge-top"><span data-i18n="csg_aes_value">${esc(tr("csg_aes_value", "Value Hierarchy"))}</span>${badgeHtml(Boolean(vh.value_hierarchy_ok))}</div>
          <div class="v153-gauge-val">L-span ${fmtNum(vh.l_span, 3)}</div>
          <div class="v153-gauge-sub">D/M/L ${fmtPct(vh.dark_pct, 0)}/${fmtPct(vh.mid_pct, 0)}/${fmtPct(vh.light_pct, 0)} · confetti ${fmtPct(vh.confetti_ratio, 0)}</div>
        </div>
        <div class="v153-gauge-card">
          <div class="v153-gauge-top"><span data-i18n="csg_aes_sil">${esc(tr("csg_aes_sil", "Silhouette"))}</span>${badgeHtml(Boolean(sil.silhouette_ok))}</div>
          <div class="v153-gauge-val">${silLabel} ${silFill}</div>
          <div class="v153-gauge-sub">${sil.brick_flagged ? "Boring Brick flagged" : "Expressive massing"} · sol ${fmtNum(sil.sol_34_op ?? sil.sol_open, 3)}</div>
        </div>
        <div class="v153-gauge-card">
          <div class="v153-gauge-top"><span data-i18n="csg_aes_biome">${esc(tr("csg_aes_biome", "Biome Contrast"))}</span>${badgeHtml(Boolean(bc.biome_contrast_ok))}</div>
          <div class="v153-gauge-val">ΔE ${fmtNum(bc.weighted_de, 3)}</div>
          <div class="v153-gauge-sub">p25 ${fmtNum(bc.p25_de, 3)} · ${esc(bc.c0_hex || "--")}/${esc(bc.c1_hex || "--")}</div>
        </div>
      </div>
      ${
        hints.length
          ? `<div class="v153-repair-hint" style="margin-top:6px;">
              <strong data-i18n="csg_repair_hints">${esc(tr("csg_repair_hints", "Repair Hints"))}:</strong>
              <ul style="margin:4px 0 0;padding-inline-start:18px;">
                ${hints.map((h) => `<li>${esc(h)}</li>`).join("")}
              </ul>
            </div>`
          : ""
      }
    </div>
  `;
}

function renderSelfRepairCardHtml(sr) {
  if (!sr || typeof sr !== "object") return "";
  const applied = Boolean(sr.applied);
  const beforeOk = Boolean(sr.before_ok);
  const afterOk = Boolean(sr.after_ok);
  const patches = Array.isArray(sr.patches) ? sr.patches : [];
  const bScore = sr.before_score != null ? Number(sr.before_score) : NaN;
  const aScore = sr.after_score != null ? Number(sr.after_score) : NaN;
  const hasDelta = Number.isFinite(bScore) && Number.isFinite(aScore);
  const delta = hasDelta ? aScore - bScore : NaN;
  const deltaText = hasDelta
    ? `${bScore.toFixed(1)} → ${aScore.toFixed(1)} (${delta >= 0 ? "+" : ""}${delta.toFixed(1)})`
    : `${Number.isFinite(bScore) ? bScore.toFixed(1) : "--"} → ${Number.isFinite(aScore) ? aScore.toFixed(1) : "--"}`;
  const deltaCls = hasDelta && delta > 0 ? "v153-badge-pass" : (hasDelta && delta < 0 ? "v153-badge-error" : "v153-badge-info");
  const beforeSrc = toPngDataUrl(sr.before_strip_png_b64);
  const afterSrc = toPngDataUrl(sr.after_strip_png_b64);
  const hasSpec = sr.repaired_spec && typeof sr.repaired_spec === "object";

  return `
    <div id="v153-ac-repair-card" class="v153-diag-card" style="margin-top:8px;">
      <div class="v153-res-row" style="justify-content:space-between;flex-wrap:wrap;gap:6px;">
        <div style="display:flex;align-items:center;gap:6px;flex-wrap:wrap;">
          <strong data-i18n="csg_self_repair_title">${esc(tr("csg_self_repair_title", "Self-Repair Before / After"))}</strong>
          ${badgeHtml(applied, tr("csg_applied", "APPLIED"), tr("csg_noop", "NO-OP"))}
          <span class="v153-badge ${afterOk ? "v153-badge-pass" : "v153-badge-warn"}">${beforeOk ? "OK" : "FAIL"} → ${afterOk ? "OK" : "FAIL"}</span>
          <span class="v153-badge ${deltaCls}">${esc(deltaText)}</span>
        </div>
        ${
          hasSpec
            ? `<button id="v153-ac-apply-repair" class="btn btn-xs btn-teal" type="button" data-i18n="csg_apply_repaired">${esc(tr("csg_apply_repaired", "Apply Repaired Spec"))}</button>`
            : ""
        }
      </div>
      ${
        beforeSrc || afterSrc
          ? `<div class="v153-row" style="gap:8px;margin-top:6px;">
              <div style="flex:1;min-width:0;">
                <div class="v153-mini-lbl" data-i18n="csg_aqa_before">${esc(tr("csg_aqa_before", "Before"))}</div>
                ${beforeSrc ? `<img class="v153-strip-img" style="width:100%;" src="${esc(beforeSrc)}" alt="Before Repair Strip" />` : `<div class="v153-empty-hint">--</div>`}
              </div>
              <div style="flex:1;min-width:0;">
                <div class="v153-mini-lbl" data-i18n="csg_aqa_after">${esc(tr("csg_aqa_after", "After"))}</div>
                ${afterSrc ? `<img class="v153-strip-img" style="width:100%;" src="${esc(afterSrc)}" alt="After Repair Strip" />` : `<div class="v153-empty-hint">--</div>`}
              </div>
            </div>`
          : ""
      }
      ${
        patches.length
          ? `<table class="v153-table" style="margin-top:6px;">
              <thead>
                <tr><th>op</th><th>path</th><th>before</th><th>after</th><th>reason</th></tr>
              </thead>
              <tbody>
                ${patches
                  .map(
                    (p) => `<tr>
                      <td class="v153-mono">${esc(p?.op || "--")}</td>
                      <td class="v153-mono">${esc(p?.path || "--")}</td>
                      <td class="v153-mono">${esc(fmtPatchValue(p?.before))}</td>
                      <td class="v153-mono">${esc(fmtPatchValue(p?.after))}</td>
                      <td>${esc(p?.reason || "")}</td>
                    </tr>`
                  )
                  .join("")}
              </tbody>
            </table>`
          : `<div class="v153-empty-hint" data-i18n="csg_no_patches">${esc(tr("csg_no_patches", "No structural patches required."))}</div>`
      }
    </div>
  `;
}

function renderDiagnosticCardsHtml(diagnostics) {
  const list = Array.isArray(diagnostics) ? diagnostics : [];
  if (!list.length) return "";
  return `
    <div class="v153-diag-list">
      ${list
        .map((d) => {
          const item = typeof d === "string" ? { code: "DIAG", severity: "info", message: d } : (d || {});
          const hint = item.repair_hint ? String(item.repair_hint) : "";
          return `
            <div class="v153-diag-card">
              <div class="v153-diag-head">
                ${severityBadgeHtml(item.severity)}
                <code class="v153-diag-code">${esc(item.code || "DIAG")}</code>
              </div>
              <div class="v153-diag-msg">${esc(item.message || "")}</div>
              ${hint ? `<div class="v153-repair-hint"><strong>Repair Hint:</strong> ${esc(hint)}</div>` : ""}
            </div>
          `;
        })
        .join("")}
    </div>
  `;
}

export function initCsgRefTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  const onAssetPath = (p) => {
    if (!p) return;
    const lrPathEl = container.querySelector("#v153-lr-path");
    if (lrPathEl) lrPathEl.value = p;
    ctx.setActiveVsvoxPath?.(p);
  };

  container.innerHTML = `
    <div class="v153-grid-2">
      <!-- LEFT: CSG Builder + Mode Grid-Snap Refine -->
      <div class="v153-col">
        <section class="v153-card">
          <header class="v153-card-head">
            <span class="v153-card-title" data-i18n="csg_title">CSG Builder (BODY_PLANS &amp; vscsg/2)</span>
            <div class="seg-group seg-group-xs" id="v153-csg-mode">
              <button class="seg-btn active" type="button" data-csg-mode="plan" data-i18n="csg_mode_plan">Body Plan</button>
              <button class="seg-btn" type="button" data-csg-mode="raw" data-i18n="csg_mode_raw">Raw vscsg/2</button>
              <button class="seg-btn" type="button" data-csg-mode="ply" data-i18n="csg_mode_ply">vsply/1 Slices</button>
            </div>
          </header>

          <div id="v153-csg-plan-pane" class="v153-stack">
            <div class="v153-row">
              <label class="v153-field">
                <span data-i18n="csg_lbl_plan">Body Plan</span>
                <select id="v153-body-plan" class="cad-select">
                  ${BODY_PLANS.map((p) => `<option value="${p.id}">${esc(p.label)}</option>`).join("")}
                </select>
              </label>
              <label class="v153-field">
                <span data-i18n="csg_lbl_asset_id">Asset ID (optional)</span>
                <input id="v153-csg-asset-id" class="cad-input" type="text" placeholder="auto from plan" data-i18n-placeholder="csg_asset_id_ph" />
              </label>
            </div>

            <div class="v153-row">
              <label class="v153-field">
                <span data-i18n="csg_lbl_scale">Scale</span>
                <input id="v153-csg-scale" class="cad-input" type="number" step="0.1" min="0.25" max="4.0" value="1.0" />
              </label>
              <label class="v153-field">
                <span data-i18n="csg_lbl_seed">Pattern Seed</span>
                <input id="v153-csg-seed" class="cad-input" type="number" step="1" min="0" max="99999" value="1" />
              </label>
            </div>

            <div class="v153-check-row">
              <span class="v153-mini-lbl" data-i18n="csg_surface_patterns">Surface Patterns:</span>
              ${SURFACE_PATTERNS.map(
                (pat) => `
                  <label class="v153-check">
                    <input type="checkbox" class="cad-check" data-surface-pattern="${pat.id}" checked />
                    <span>${esc(pat.label)}</span>
                  </label>
                `
              ).join("")}
            </div>
          </div>

          <div id="v153-csg-raw-pane" class="v153-stack" hidden>
            <label class="v153-field">
              <span data-i18n="csg_raw_json_lbl">Raw vscsg/2 JSON Spec</span>
              <textarea id="v153-csg-raw-json" class="cad-input v153-code-area" rows="8">${esc(DEFAULT_VSCSG_SNIPPET)}</textarea>
            </label>
          </div>

          <div id="v153-csg-ply-pane" class="v153-stack" hidden>
            <label class="v153-field">
              <span data-i18n="csg_ply_json_lbl">Declarative vsply/1 Slice Spec (JSON)</span>
              <textarea id="v153-ply-raw-json" class="cad-input v153-code-area" rows="11">${esc(DEFAULT_VSPLY_SNIPPET)}</textarea>
            </label>
          </div>

          <div class="v153-row" style="margin-top:6px;">
            <label class="v153-field v153-field-md">
              <span data-i18n="csg_lbl_biome">Biome (Aesthetic QA)</span>
              <select id="v153-ac-biome" class="cad-select">
                <option value="">None</option>
                <option value="temperate">temperate</option>
                <option value="desert">desert</option>
                <option value="arctic">arctic</option>
                <option value="urban_ruins">urban_ruins</option>
                <option value="archipelago">archipelago</option>
              </select>
            </label>
            <label class="v153-check v153-check-align">
              <input id="v153-ac-auto-repair" class="cad-check" type="checkbox" />
              <span data-i18n="csg_auto_repair_lbl">Auto-Repair Before/After</span>
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-csg-build" class="btn btn-primary btn-sm" type="button" data-i18n="csg_btn_build">Build CSG (.vsvox)</button>
            <button id="v153-btn-ply-build" class="btn btn-primary btn-sm" type="button" hidden data-i18n="csg_btn_build_ply">Build PLY (.vsvox)</button>
            <button id="v153-btn-author-check" class="btn btn-teal btn-sm" type="button" data-i18n="csg_btn_author_check">Run Author-Check</button>
            <button id="v153-btn-validate-asset" class="btn btn-sm" type="button" data-i18n="csg_btn_validate">Validate Asset</button>
            <select id="v153-validate-role" class="cad-select v153-inline-select" title="Validation role" data-i18n-title="csg_role_tip">
              <option value="any">role: any</option>
              <option value="infantry">infantry</option>
              <option value="vehicle">vehicle</option>
              <option value="aircraft">aircraft</option>
              <option value="turret">turret</option>
              <option value="building">building</option>
            </select>
          </div>

          <div id="v153-csg-result" class="v153-result-box" hidden></div>
          <div id="v153-author-check-result" class="v153-result-box" hidden></div>
        </section>

        <section class="v153-card">
          <header class="v153-card-head">
            <span class="v153-card-title" data-i18n="csg_ref_title">Inverse Ref Refine &amp; Mode Grid-Snap</span>
            <label class="v153-check">
              <input id="v153-ref-grid-snap" class="cad-check" type="checkbox" checked />
              <span data-i18n="csg_ref_grid_snap">Mode Grid-Snap</span>
            </label>
          </header>

          <div class="v153-stack">
            <div class="v153-row">
              <label class="v153-field">
                <span data-i18n="csg_ref_file">Reference Image (PNG/WEBP)</span>
                <input id="v153-ref-file" class="cad-input" type="file" accept="image/png,image/jpeg,image/webp" />
              </label>
              <label class="v153-field">
                <span data-i18n="csg_ref_path">Or Reference Path</span>
                <input id="v153-ref-path" class="cad-input" type="text" placeholder="uploads/ref.png" />
              </label>
            </div>

            <div class="v153-row v153-row-3">
              <label class="v153-field">
                <span data-i18n="csg_ref_scale">Art Scale (0 = auto)</span>
                <input id="v153-ref-scale" class="cad-input" type="number" min="0" max="16" step="1" value="0" />
              </label>
              <label class="v153-field">
                <span data-i18n="csg_ref_yaw">Yaw (°)</span>
                <input id="v153-ref-yaw" class="cad-input" type="number" step="5" value="45" />
              </label>
              <label class="v153-field">
                <span data-i18n="csg_ref_elev">Elev (°)</span>
                <input id="v153-ref-elev" class="cad-input" type="number" step="0.5" value="42.8" />
              </label>
            </div>

            <div class="v153-actions">
              <button id="v153-btn-ref-refine" class="btn btn-teal btn-sm" type="button" data-i18n="csg_btn_ref_refine">Run Refine + Grid-Snap</button>
              <label class="v153-check">
                <input id="v153-ref-mirror-x" class="cad-check" type="checkbox" checked />
                <span data-i18n="csg_ref_mirror_x">Mirror X</span>
              </label>
            </div>
          </div>

          <div id="v153-ref-result" class="v153-result-box" hidden></div>
        </section>
      </div>

      <!-- RIGHT: Look-Round 6-Pass Strip & 5 Automated Audit Gauges -->
      <div class="v153-col">
        <section class="v153-card v153-card-stretch">
          <header class="v153-card-head">
            <span class="v153-card-title" data-i18n="csg_lr_title">Look-Round 6-Pass Strip &amp; 5-Metric Audit</span>
            <span class="v153-pass-legend" data-i18n="csg_lr_legend">Albedo · Normal · Depth · Emissive · AO-Light · Final</span>
          </header>

          <div class="v153-row">
            <label class="v153-field v153-field-grow">
              <span data-i18n="csg_lr_path">.vsvox Path (or leave blank to use Raw CSG JSON)</span>
              <input id="v153-lr-path" class="cad-input" type="text" value="adapters/godot/vertical_slice/assets/grizzly_v2.vsvox" />
            </label>
            <label class="v153-field v153-field-sm">
              <span data-i18n="csg_lr_yaw">Yaw (°)</span>
              <input id="v153-lr-yaw" class="cad-input" type="number" step="5" value="45" />
            </label>
            <label class="v153-field v153-field-sm">
              <span data-i18n="csg_lr_elev">Elev (°)</span>
              <input id="v153-lr-elev" class="cad-input" type="number" step="0.5" value="42.8" />
            </label>
          </div>

          <div class="v153-actions">
            <button id="v153-btn-look-round" class="btn btn-primary btn-sm" type="button" data-i18n="csg_btn_look_round">Render Look-Round 6-Pass Strip</button>
          </div>

          <div class="v153-strip-stage" id="v153-lr-strip-wrap">
            <div class="v153-empty-hint" data-i18n="csg_lr_empty">Run Look-Round to inspect 1× native &amp; 4× NEAREST 6-pass strip</div>
          </div>

          <div class="v153-gauges-grid" id="v153-lr-gauges">
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>1. Baked Shadow Audit</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">Raw albedo vs directional N·L / AO correlation</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>2. Orphan Speckle Ratio</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">1× isolated pixels (Oklab ΔE &gt; 0.08 vs 8-neighbors)</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>3. Oklab L-Span (1× Final)</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">L_p95 − L_p05 readability contrast (warn &lt; 0.18)</div>
            </div>
            <div class="v153-gauge-card">
              <div class="v153-gauge-top"><span>4. Flat Cutout Mass</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">4-connected flat regions &gt; 2.5% silhouette area</div>
            </div>
            <div class="v153-gauge-card v153-gauge-wide">
              <div class="v153-gauge-top"><span>5. Stack Angles Audit (28° &amp; 42.8°)</span><span class="v153-badge">--</span></div>
              <div class="v153-gauge-val">--</div>
              <div class="v153-gauge-sub">Low-angle gap ratio @ 28°, recommended sub-draws &amp; 42.8° silhouette fill</div>
            </div>
          </div>
        </section>

        <section class="v153-card" id="v172-region-preview-card">
          <header class="v153-card-head">
            <span class="v153-card-title" data-i18n="reg_prev_title">Region Recolor Preview (Non-Destructive)</span>
            <span class="v153-pass-legend" id="v172-reg-coords">[0, 0, 24×24]</span>
          </header>
          <div class="v153-row v153-row-3">
            <label class="v153-field">
              <span data-i18n="reg_prev_color">Tint Color</span>
              <input id="v172-reg-color" class="cad-input" type="color" value="#38bdf8" />
            </label>
            <label class="v153-field">
              <span data-i18n="reg_prev_opacity">Opacity</span>
              <input id="v172-reg-opacity" class="cad-input" type="range" min="0.1" max="1" step="0.05" value="0.55" />
            </label>
            <label class="v153-field">
              <span data-i18n="reg_prev_slice">Slice / Frame</span>
              <input id="v172-reg-slice" class="cad-input" type="number" min="0" max="63" step="1" value="0" />
            </label>
          </div>
          <div style="display:flex;align-items:center;gap:10px;margin-top:6px;">
            <canvas id="v172-reg-canvas" width="96" height="96" tabindex="0" style="width:144px;height:144px;image-rendering:pixelated;border:1px solid rgba(148,163,184,0.35);border-radius:4px;cursor:crosshair;background:#0e1116;"></canvas>
            <div class="v153-stack" style="flex:1;">
              <div class="v153-gauge-sub" data-i18n="reg_prev_hint">Drag mouse or Arrow keys (Shift+Arrow resize, [ / ] slice step)</div>
              <button id="v172-reg-reset" class="btn btn-sm" type="button" data-i18n="reg_prev_reset">Reset</button>
            </div>
          </div>
        </section>
      </div>
    </div>
  `;

  applyI18nSafe(container);
  if (container.__csgLangHandler) {
    window.removeEventListener("voxelstack:langchange", container.__csgLangHandler);
  }
  const onLangChange = () => applyI18nSafe(container);
  container.__csgLangHandler = onLangChange;
  window.addEventListener("voxelstack:langchange", onLangChange);

  let csgMode = "plan";
  const modeBtns = container.querySelectorAll("#v153-csg-mode [data-csg-mode]");
  const planPane = container.querySelector("#v153-csg-plan-pane");
  const rawPane = container.querySelector("#v153-csg-raw-pane");
  const plyPane = container.querySelector("#v153-csg-ply-pane");
  const btnBuild = container.querySelector("#v153-btn-csg-build");
  const btnPlyBuild = container.querySelector("#v153-btn-ply-build");

  function setCsgMode(nextMode) {
    csgMode = nextMode || "plan";
    modeBtns.forEach((b) => b.classList.toggle("active", b.dataset.csgMode === csgMode));
    planPane.hidden = csgMode !== "plan";
    rawPane.hidden = csgMode !== "raw";
    plyPane.hidden = csgMode !== "ply";
    btnBuild.hidden = csgMode === "ply";
    btnPlyBuild.hidden = csgMode !== "ply";
  }

  modeBtns.forEach((btn) => {
    btn.addEventListener("click", () => setCsgMode(btn.dataset.csgMode || "plan"));
  });

  // Build CSG
  const csgResult = container.querySelector("#v153-csg-result");
  btnBuild.addEventListener("click", async () => {
    btnBuild.disabled = true;
    try {
      let payload;
      if (csgMode === "plan") {
        const body_plan = container.querySelector("#v153-body-plan").value;
        const assetIdRaw = container.querySelector("#v153-csg-asset-id").value.trim();
        const scale = Number(container.querySelector("#v153-csg-scale").value) || 1.0;
        const seed = Number(container.querySelector("#v153-csg-seed").value) || 1;
        const patterns = Array.from(container.querySelectorAll("[data-surface-pattern]:checked")).map(
          (el) => el.dataset.surfacePattern
        );
        payload = {
          body_plan,
          surface_patterns: patterns,
          overrides: {
            scale,
            surface_patterns: patterns,
            surface_pattern_seed: seed,
            ...(assetIdRaw ? { asset_id: assetIdRaw } : {})
          },
          ...(assetIdRaw ? { asset_id: assetIdRaw } : {})
        };
      } else {
        let spec;
        try {
          spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
        } catch (parseErr) {
          notify(`Invalid vscsg/2 JSON: ${parseErr.message}`, "error");
          return;
        }
        payload = { spec };
      }

      const res = await csgBuild(payload);
      const outPath = res.vsvox_rel_path || res.vsvox_path || "";
      onAssetPath(outPath);

      const dlUrl = safeAssetUrl(res.download_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "BUILT", "ERR")}
          <strong>${esc(res.asset_id || "asset")}</strong>
          <span class="v153-mono">${esc(res.bytes ?? 0)} B · ${fmtNum(res.elapsed_ms, 1)} ms</span>
          ${dlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(dlUrl)}" download>Download .vsvox</a>` : ""}
        </div>
        ${outPath ? `<div class="v153-mono v153-path-line">${esc(outPath)}</div>` : ""}
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-pixel-img" src="${esc(previewSrc)}" alt="CSG Preview" /></div>`
            : ""
        }
      `;
      notify(`Built CSG asset ${res.asset_id || ""}`, "info");
    } catch (err) {
      notify(`CSG build failed: ${err.message}`, "error");
    } finally {
      btnBuild.disabled = false;
    }
  });

  // Build PLY (vsply/1)
  btnPlyBuild.addEventListener("click", async () => {
    let spec;
    try {
      spec = JSON.parse(container.querySelector("#v153-ply-raw-json").value);
    } catch (parseErr) {
      notify(`Invalid vsply/1 JSON: ${parseErr.message}`, "error");
      return;
    }
    btnPlyBuild.disabled = true;
    try {
      const res = await plyBuild({ spec });
      const outPath = res.vsvox_rel_path || res.vsvox_path || "";
      onAssetPath(outPath);
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const diags = Array.isArray(res.diagnostics) ? res.diagnostics : [];

      const dlUrl = safeAssetUrl(res.download_url);
      const previewSrc = toPngDataUrl(res.preview_png_b64);

      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PLY BUILT", "ERR")}
          <strong>${esc(res.asset_id || "ply_asset")}</strong>
          <span class="v153-mono">${esc(res.bytes ?? 0)} B · ${fmtNum(res.elapsed_ms, 1)} ms</span>
          ${dlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(dlUrl)}" download>Download .vsvox</a>` : ""}
        </div>
        ${outPath ? `<div class="v153-mono v153-path-line">${esc(outPath)}</div>` : ""}
        ${
          previewSrc
            ? `<div class="v153-preview-row"><img class="v153-pixel-img" src="${esc(previewSrc)}" alt="PLY Preview" /></div>`
            : ""
        }
        ${renderDiagnosticCardsHtml(diags)}
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
      notify(`Built PLY asset ${res.asset_id || ""}`, "info");
    } catch (err) {
      const valDiags = err.payload?.detail?.validation?.diagnostics;
      if (Array.isArray(valDiags) && valDiags.length) {
        csgResult.hidden = false;
        csgResult.innerHTML = `
          <div class="v153-res-row">
            ${severityBadgeHtml("error")}
            <strong>PLY build rejected</strong>
          </div>
          ${renderDiagnosticCardsHtml(valDiags)}
        `;
      }
      notify(`PLY build failed: ${err.message}`, "error");
    } finally {
      btnPlyBuild.disabled = false;
    }
  });

  // Unified LLM Author-Check
  const btnAuthorCheck = container.querySelector("#v153-btn-author-check");
  const authorCheckResult = container.querySelector("#v153-author-check-result");
  btnAuthorCheck.addEventListener("click", async () => {
    const role = container.querySelector("#v153-validate-role").value;
    const biome = container.querySelector("#v153-ac-biome")?.value.trim() || "";
    const autoRepair = Boolean(container.querySelector("#v153-ac-auto-repair")?.checked);
    let payload = { role };
    if (biome) payload.biome = biome;
    if (autoRepair) payload.auto_repair = true;

    if (csgMode === "ply") {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-ply-raw-json").value);
      } catch (e) {
        notify(`Invalid vsply/1 JSON: ${e.message}`, "error");
        return;
      }
    } else if (csgMode === "raw") {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
      } catch (e) {
        notify(`Invalid vscsg/2 JSON: ${e.message}`, "error");
        return;
      }
    } else {
      const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
      if (!vsvox_path) {
        notify("Enter a .vsvox path or switch to Raw vscsg/2 / vsply/1 Slices.", "warn");
        return;
      }
      payload.vsvox_path = vsvox_path;
    }

    btnAuthorCheck.disabled = true;
    try {
      const res = await llmAuthorCheck(payload);
      const sum = res.audit_summary || {};
      const diags = Array.isArray(res.diagnostics) ? res.diagnostics : [];
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      const hasSummary = Object.keys(sum).length > 0;
      const stripSrc = toPngDataUrl(res.strip_png_b64);

      const bakedOk = sum.baked_warn === undefined ? true : !sum.baked_warn;
      const lSpan = Number(sum.oklab_l_span);
      const lSpanOk = Number.isFinite(lSpan) ? lSpan >= 0.18 : true;
      const speckle = Number(sum.orphan_speckle_ratio);
      const speckleOk = Number.isFinite(speckle) ? speckle <= 0.03 : true;
      const flatCut = Number(sum.flat_cutout_mass_ratio);
      const flatOk = Number.isFinite(flatCut) ? flatCut <= 0.025 : true;
      const gap28 = Number(sum.gap28);
      const gapOk = Number.isFinite(gap28) ? gap28 <= 0.08 : true;

      authorCheckResult.hidden = false;
      authorCheckResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PASS", "WARN")}
          <strong>${esc(res.asset_id || "asset")}</strong>
          <span class="v153-badge v153-badge-info">${esc(res.source_schema || "vsvox")}</span>
          <span class="v153-mono">${fmtNum(res.elapsed_ms, 1)} ms</span>
        </div>
        ${stripSrc ? `<div class="v153-preview-row"><img class="v153-strip-img v153-ac-strip" src="${esc(stripSrc)}" alt="Author-Check 6-Pass Strip" /></div>` : ""}
        ${
          hasSummary
            ? `<div class="v153-metric-strip">
                <span class="v153-metric-pill ${bakedOk ? "is-pass" : "is-warn"}">Baked Shadow: <strong>${bakedOk ? "OK" : "WARN"}</strong>${sum.baked_mode ? ` (${esc(sum.baked_mode)})` : ""}</span>
                <span class="v153-metric-pill ${lSpanOk ? "is-pass" : "is-warn"}">L-Span: <strong>${fmtNum(sum.oklab_l_span, 3)}</strong></span>
                <span class="v153-metric-pill ${speckleOk ? "is-pass" : "is-warn"}">Speckle: <strong>${fmtPct(sum.orphan_speckle_ratio, 2)}</strong></span>
                <span class="v153-metric-pill ${flatOk ? "is-pass" : "is-warn"}">Flat Cutout: <strong>${fmtPct(sum.flat_cutout_mass_ratio, 2)}</strong></span>
                <span class="v153-metric-pill ${gapOk ? "is-pass" : "is-warn"}">28° Gap: <strong>${fmtPct(sum.gap28, 2)}</strong>${sum.sub_draws != null ? ` (sub=${esc(sum.sub_draws)})` : ""}</span>
              </div>`
            : ""
        }
        ${res.aesthetic_audit ? renderAestheticCardHtml(res.aesthetic_audit) : ""}
        ${res.self_repair ? renderSelfRepairCardHtml(res.self_repair) : ""}
        ${diags.length ? renderDiagnosticCardsHtml(diags) : (res.ok ? `<div class="v153-empty-hint" data-i18n="csg_no_diags">${esc(tr("csg_no_diags", "No diagnostic issues reported."))}</div>` : "")}
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
      applyI18nSafe(authorCheckResult);
      const applyBtn = authorCheckResult.querySelector("#v153-ac-apply-repair");
      if (applyBtn && res.self_repair?.repaired_spec) {
        applyBtn.addEventListener("click", () => {
          const repSpec = res.self_repair.repaired_spec;
          const isPly = repSpec.schema === "vsply/1" || csgMode === "ply";
          const targetSel = isPly ? "#v153-ply-raw-json" : "#v153-csg-raw-json";
          const textarea = container.querySelector(targetSel);
          if (textarea) {
            textarea.value = JSON.stringify(repSpec, null, 2);
            setCsgMode(isPly ? "ply" : "raw");
            notify(tr("csg_repaired_applied", "Applied repaired spec to editor."), "info");
          }
        });
      }
      notify(
        `Author-check ${res.ok ? "PASS" : "WARN"} (${res.asset_id || "asset"}).`,
        res.ok ? "info" : "warn"
      );
    } catch (err) {
      authorCheckResult.hidden = false;
      authorCheckResult.innerHTML = `<div class="v153-msg-err">Author-check failed: ${esc(err.message)}</div>`;
      notify(`Author-check failed: ${err.message}`, "error");
    } finally {
      btnAuthorCheck.disabled = false;
    }
  });

  // Validate Asset
  const btnValidate = container.querySelector("#v153-btn-validate-asset");
  btnValidate.addEventListener("click", async () => {
    const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
    const role = container.querySelector("#v153-validate-role").value;
    if (!vsvox_path) {
      notify("Enter a .vsvox path to validate.", "warn");
      return;
    }
    btnValidate.disabled = true;
    try {
      const res = await validateAsset({ vsvox_path, role });
      const errs = Array.isArray(res.errors) ? res.errors : [];
      const warns = Array.isArray(res.warnings) ? res.warnings : [];
      csgResult.hidden = false;
      csgResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok) && errs.length === 0, "VALID", "ISSUES")}
          <span class="v153-mono">role=${esc(res.role || role)} · parts=${esc(res.parts ?? "--")} · team=${fmtPct(res.team_mask_ratio)} · ${esc(res.bytes ?? 0)} B</span>
        </div>
        ${errs.length ? `<div class="v153-msg-err">${errs.map((e) => esc(e)).join(" | ")}</div>` : ""}
        ${warns.length ? `<div class="v153-msg-warn">${warns.map((w) => esc(w)).join(" | ")}</div>` : ""}
      `;
    } catch (err) {
      notify(`Validate failed: ${err.message}`, "error");
    } finally {
      btnValidate.disabled = false;
    }
  });

  // Inverse Ref Refine + Mode Grid-Snap
  const btnRefine = container.querySelector("#v153-btn-ref-refine");
  const refResult = container.querySelector("#v153-ref-result");
  btnRefine.addEventListener("click", async () => {
    const fileInput = container.querySelector("#v153-ref-file");
    const refFile = fileInput.files?.[0] || null;
    const refPath = container.querySelector("#v153-ref-path").value.trim();
    if (!refFile && !refPath) {
      notify("Select a reference PNG or specify a reference path.", "warn");
      return;
    }
    const mode_grid_snap = container.querySelector("#v153-ref-grid-snap").checked;
    const artScaleVal = Number(container.querySelector("#v153-ref-scale").value) || 0;
    const yaw = Number(container.querySelector("#v153-ref-yaw").value) || 45.0;
    const elev = Number(container.querySelector("#v153-ref-elev").value) || 42.8;
    const mirror_x = container.querySelector("#v153-ref-mirror-x").checked;

    btnRefine.disabled = true;
    try {
      let body;
      if (refFile) {
        const fields = {
          mode_grid_snap: mode_grid_snap ? "true" : "false",
          yaw,
          elev,
          mirror_x: mirror_x ? "true" : "false"
        };
        if (artScaleVal > 0) fields.art_scale = artScaleVal;
        body = buildFormData(fields, { ref_file: refFile });
      } else {
        body = {
          ref_path: refPath,
          mode_grid_snap,
          yaw,
          elev,
          mirror_x,
          ...(artScaleVal > 0 ? { art_scale: artScaleVal } : {})
        };
      }
      const res = await refRefine(body);
      const gs = res.grid_snap || {};
      const snappedSrc = toPngDataUrl(res.snapped_png_b64);
      const criticSrc = toPngDataUrl(res.critic_sheet_b64);
      refResult.hidden = false;
      refResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "REFINED", "ERR")}
          <span class="v153-mono">grid_snap=${res.mode_grid_snap ? "ON" : "OFF"} · scale=${esc(gs.scale ?? "--")} · phase=(${esc(gs.phase_x ?? 0)},${esc(gs.phase_y ?? 0)})</span>
        </div>
        <div class="v153-preview-row">
          ${snappedSrc ? `<img class="v153-pixel-img" src="${esc(snappedSrc)}" alt="Snapped Ref" />` : ""}
          ${criticSrc ? `<img class="v153-pixel-img" src="${esc(criticSrc)}" alt="Critic Sheet" />` : ""}
        </div>
      `;
      if (res.vsvox_rel_path || res.vsvox_path) {
        onAssetPath(res.vsvox_rel_path || res.vsvox_path);
      }
      notify("Inverse ref refine complete.", "info");
    } catch (err) {
      notify(`Ref refine failed: ${err.message}`, "error");
    } finally {
      btnRefine.disabled = false;
    }
  });

  // Look-Round 6-Pass Strip
  const btnLookRound = container.querySelector("#v153-btn-look-round");
  const stripWrap = container.querySelector("#v153-lr-strip-wrap");
  const gaugesWrap = container.querySelector("#v153-lr-gauges");

  function renderAuditGauges(audit = {}) {
    const bs = audit.baked_shadow_audit || {};
    const bsOk = !bs.warning_flagged;

    const speckle = Number(audit.orphan_speckle_ratio);
    const speckleOk = Number.isFinite(speckle) ? speckle <= 0.03 : true;

    const lSpan = Number(audit.oklab_l_span);
    const lSpanOk = audit.oklab_l_span_warning !== undefined
      ? !audit.oklab_l_span_warning
      : (Number.isFinite(lSpan) ? lSpan >= 0.18 : true);

    const flatMass = Number(audit.flat_cutout_mass_ratio);
    const flatMax = Number(audit.flat_cutout_max_region_ratio);
    const flatOk = audit.flat_cutout_warning !== undefined
      ? !audit.flat_cutout_warning
      : (Number.isFinite(flatMass) ? flatMass <= 0.025 : true);

    const ang = audit.angle_audit || {};
    const gap28 = Number(ang.low_angle_gap_ratio_28deg);
    const subDraws = ang.recommended_sub_draws ?? "--";
    const fill42 = Number(ang.silhouette_fill_ratio_42deg);
    const angOk = Number.isFinite(gap28) ? gap28 <= 0.08 : true;

    gaugesWrap.innerHTML = `
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>1. Baked Shadow Audit</span>${badgeHtml(bsOk)}</div>
        <div class="v153-gauge-val">corr = ${fmtNum(bs.baked_shadow_corr, 3)}</div>
        <div class="v153-gauge-sub">Source: ${esc(audit.source_kind || "vsvox")}</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>2. Orphan Speckle Ratio</span>${badgeHtml(speckleOk)}</div>
        <div class="v153-gauge-val">${fmtPct(speckle, 2)}</div>
        <div class="v153-gauge-sub">1× Oklab ΔE &gt; 0.08 isolated pixels</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>3. Oklab L-Span (1× Final)</span>${badgeHtml(lSpanOk)}</div>
        <div class="v153-gauge-val">${fmtNum(lSpan, 3)}</div>
        <div class="v153-gauge-sub">Threshold &gt;= 0.18 contrast span</div>
      </div>
      <div class="v153-gauge-card">
        <div class="v153-gauge-top"><span>4. Flat Cutout Mass</span>${badgeHtml(flatOk)}</div>
        <div class="v153-gauge-val">${fmtPct(flatMass, 2)} (max ${fmtPct(flatMax, 2)})</div>
        <div class="v153-gauge-sub">4-connected flat regions &gt; 2.5% area</div>
      </div>
      <div class="v153-gauge-card v153-gauge-wide">
        <div class="v153-gauge-top"><span>5. Stack Angles Audit (28° &amp; 42.8°)</span>${badgeHtml(angOk)}</div>
        <div class="v153-gauge-val">28° gap: ${fmtPct(gap28, 2)} · sub_draws: ${esc(subDraws)} · 42.8° fill: ${fmtPct(fill42, 1)}</div>
        <div class="v153-gauge-sub">Flat-slice projection vs DDA reference</div>
      </div>
    `;
  }

  btnLookRound.addEventListener("click", async () => {
    const vsvox_path = container.querySelector("#v153-lr-path").value.trim();
    const yaw = Number(container.querySelector("#v153-lr-yaw").value) || 45.0;
    const elev = Number(container.querySelector("#v153-lr-elev").value) || 42.8;

    const payload = { yaw, elev };
    if (vsvox_path) {
      payload.vsvox_path = vsvox_path;
    } else {
      try {
        payload.spec = JSON.parse(container.querySelector("#v153-csg-raw-json").value);
      } catch (e) {
        notify("Provide a .vsvox path or valid Raw vscsg/2 JSON.", "warn");
        return;
      }
    }

    btnLookRound.disabled = true;
    try {
      const res = await refLookRound(payload);
      const stripSrc = toPngDataUrl(res.strip_png_b64);
      if (stripSrc) {
        stripWrap.innerHTML = `
          <img class="v153-strip-img" src="${esc(stripSrc)}" alt="Look-Round 6-Pass Strip" />
        `;
        loadRegionPreviewImage(stripSrc);
      }
      renderAuditGauges(res.audit || {});
      notify(`Look-Round strip rendered (${res.asset_id || "asset"}).`, "info");
    } catch (err) {
      notify(`Look-Round failed: ${err.message}`, "error");
    } finally {
      btnLookRound.disabled = false;
    }
  });

  // v1.7.2 Non-Destructive RegionPreview Controller (mouse drag + Arrow/Shift+Arrow + [ / ] slice)
  const regCanvas = container.querySelector("#v172-reg-canvas");
  const regColorEl = container.querySelector("#v172-reg-color");
  const regOpacityEl = container.querySelector("#v172-reg-opacity");
  const regSliceEl = container.querySelector("#v172-reg-slice");
  const regCoordsEl = container.querySelector("#v172-reg-coords");
  const regResetBtn = container.querySelector("#v172-reg-reset");
  let regState = createRegionPreviewState(96, 96, 6);
  let regSourceCanvas = null;
  let regDragOrigin = null;

  function ensureRegSourceCanvas() {
    if (regSourceCanvas) return regSourceCanvas;
    if (typeof document === "undefined") return null;
    const off = document.createElement("canvas");
    off.width = regState.width;
    off.height = regState.height;
    const octx = off.getContext("2d");
    if (octx) {
      octx.fillStyle = "#4b6278";
      octx.fillRect(16, 16, 64, 64);
      octx.fillStyle = "#94a3b8";
      octx.fillRect(28, 24, 40, 28);
    }
    regSourceCanvas = off;
    return regSourceCanvas;
  }

  function renderRegionPreview() {
    if (!regCanvas) return;
    const ctx = regCanvas.getContext("2d");
    const src = ensureRegSourceCanvas();
    if (!ctx || !src) return;
    applyRegionRecolorPreview(ctx, src, regState.rect, regState.color, regState.opacity);
    ctx.save();
    ctx.strokeStyle = "#facc15";
    ctx.lineWidth = 1;
    ctx.strokeRect(regState.rect.x + 0.5, regState.rect.y + 0.5, Math.max(1, regState.rect.w - 1), Math.max(1, regState.rect.h - 1));
    ctx.restore();
    if (regCoordsEl) {
      regCoordsEl.textContent = `[${regState.rect.x}, ${regState.rect.y}, ${regState.rect.w}×${regState.rect.h}] #${regState.sliceIndex}`;
    }
    if (regSliceEl) regSliceEl.value = String(regState.sliceIndex);
  }

  function loadRegionPreviewImage(srcUrl) {
    if (typeof Image === "undefined" || !srcUrl) return;
    const img = new Image();
    img.onload = () => {
      const off = ensureRegSourceCanvas();
      if (!off) return;
      const octx = off.getContext("2d");
      if (!octx) return;
      octx.clearRect(0, 0, off.width, off.height);
      const cellW = Math.max(1, Math.floor(img.width / 6));
      const sx = (regState.sliceIndex % 6) * cellW;
      octx.imageSmoothingEnabled = false;
      octx.drawImage(img, sx, 0, cellW, img.height, 0, 0, off.width, off.height);
      renderRegionPreview();
    };
    img.src = srcUrl;
  }

  if (regCanvas) {
    const toCanvasXY = (ev) => {
      const br = regCanvas.getBoundingClientRect();
      const x = Math.floor(((ev.clientX - br.left) / Math.max(1, br.width)) * regState.width);
      const y = Math.floor(((ev.clientY - br.top) / Math.max(1, br.height)) * regState.height);
      return { x: Math.max(0, Math.min(regState.width - 1, x)), y: Math.max(0, Math.min(regState.height - 1, y)) };
    };
    regCanvas.addEventListener("pointerdown", (ev) => {
      regCanvas.focus();
      regDragOrigin = toCanvasXY(ev);
      regState.rect = clampRegionRect({ x: regDragOrigin.x, y: regDragOrigin.y, w: 1, h: 1 }, regState.width, regState.height);
      renderRegionPreview();
    });
    regCanvas.addEventListener("pointermove", (ev) => {
      if (!regDragOrigin) return;
      const cur = toCanvasXY(ev);
      const x0 = Math.min(regDragOrigin.x, cur.x);
      const y0 = Math.min(regDragOrigin.y, cur.y);
      const w = Math.abs(cur.x - regDragOrigin.x) + 1;
      const h = Math.abs(cur.y - regDragOrigin.y) + 1;
      regState.rect = clampRegionRect({ x: x0, y: y0, w, h }, regState.width, regState.height);
      renderRegionPreview();
    });
    window.addEventListener("pointerup", () => { regDragOrigin = null; });
    regCanvas.addEventListener("keydown", (ev) => {
      if (["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "[", "]", "PageUp", "PageDown"].includes(ev.key)) {
        ev.preventDefault();
        regState = stepRegionSelectionKey(regState, ev.key, Boolean(ev.shiftKey));
        renderRegionPreview();
      }
    });
  }
  regColorEl?.addEventListener("input", () => { regState.color = regColorEl.value; renderRegionPreview(); });
  regOpacityEl?.addEventListener("input", () => { regState.opacity = Number(regOpacityEl.value) || 0.55; renderRegionPreview(); });
  regSliceEl?.addEventListener("change", () => {
    regState.sliceIndex = Math.max(0, Math.min(regState.sliceCount - 1, Math.floor(Number(regSliceEl.value) || 0)));
    renderRegionPreview();
  });
  regResetBtn?.addEventListener("click", () => {
    regState = createRegionPreviewState(regState.width, regState.height, regState.sliceCount);
    renderRegionPreview();
  });
  renderRegionPreview();

  return {
    setAssetPath(p) {
      const el = container.querySelector("#v153-lr-path");
      if (el && p) el.value = p;
    },
    getRegionPreviewState() {
      return { ...regState, rect: { ...regState.rect } };
    }
  };
}
