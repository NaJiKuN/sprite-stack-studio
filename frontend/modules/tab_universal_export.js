/**
 * VoxelStack Studio v1.5.6 — Universal Exporter Tab
 * Supports:
 * 1. Spritesheet (+ normal/emissive/depth maps, --godot-res-dir, Loop-Seam Audit badge table)
 * 2. Path A (Tight Rect + Articulated)
 * 3. Aseprite (.aseprite)
 * 4. Single-File HTML with interactive sandboxed iframe controlling `window.VoxelViewer`
 * 5. 2D Voxel Tileset (Wang-16 / Blob-47 multi-map atlas + Godot 4.4 TileSet ZIP)
 */

import { t, applyI18nToContainer } from "../i18n.js?v=287";
import {
  exportSpritesheet,
  exportPathA,
  exportAseprite,
  exportSingleHtml,
  exportTileset,
  toPngDataUrl,
  safeAssetUrl
} from "./api_client.js?v=287";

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

function badgeHtml(ok, passText = "PASS", warnText = "WARN") {
  const cls = ok ? "v153-badge v153-badge-pass" : "v153-badge v153-badge-warn";
  return `<span class="${cls}">${esc(ok ? passText : warnText)}</span>`;
}

export function initUniversalExportTab(container, ctx = {}) {
  if (!container) return null;

  const notify = (msg, kind = "info") => ctx.showToast?.(msg, kind);
  let activeSubTab = "spritesheet";
  let reqSeq = 1;

  container.innerHTML = `
    <div class="v153-export-shell">
      <div class="v153-export-top">
        <label class="v153-field v153-field-grow">
          <span data-i18n="exp_lbl_asset_path">Source .vsvox Asset Path</span>
          <input id="v153-exp-path" class="cad-input" type="text" value="adapters/godot/vertical_slice/assets/trooper.vsvox" />
        </label>
        <label class="v153-field v153-field-md">
          <span data-i18n="exp_asset_id">Asset ID (optional)</span>
          <input id="v153-exp-asset-id" class="cad-input" type="text" placeholder="auto from filename" data-i18n-placeholder="exp_asset_id_ph" />
        </label>
      </div>

      <div class="seg-group" id="v153-exp-subtabs" role="tablist">
        <button class="seg-btn active" type="button" data-exp-tab="spritesheet" data-i18n="exp_tab_spritesheet">Spritesheet + Loop-Seam</button>
        <button class="seg-btn" type="button" data-exp-tab="path_a" data-i18n="exp_tab_path_a">Path A (Tight Rect + Articulated)</button>
        <button class="seg-btn" type="button" data-exp-tab="aseprite" data-i18n="exp_tab_aseprite">Aseprite (.aseprite)</button>
        <button class="seg-btn" type="button" data-exp-tab="single_html" data-i18n="exp_tab_single_html">Single-File HTML</button>
        <button class="seg-btn" type="button" data-exp-tab="tileset_2d" data-i18n="exp_tab_tileset_2d">2D Voxel Tileset</button>
      </div>

      <!-- SUBTAB 1: SPRITESHEET -->
      <section class="v153-card" id="v153-exp-pane-spritesheet">
        <div class="v153-row v153-row-4">
          <label class="v153-field">
            <span data-i18n="exp_directions">Directions</span>
            <select id="v153-ss-dirs" class="cad-select">
              <option value="8">8 dirs</option>
              <option value="16" selected>16 dirs</option>
              <option value="32">32 dirs</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_shadow">Shadow</span>
            <select id="v153-ss-shadow" class="cad-select">
              <option value="projected" selected>projected</option>
              <option value="oval">oval</option>
              <option value="none">none</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_outline">Outline (px)</span>
            <input id="v153-ss-outline" class="cad-input" type="number" min="0" max="2" step="1" value="1" />
          </label>
          <label class="v153-field">
            <span>--godot-res-dir</span>
            <input id="v153-ss-godot-dir" class="cad-input" type="text" placeholder="assets/units/trooper" />
          </label>
        </div>

        <div class="v153-check-row">
          <span class="v153-mini-lbl" data-i18n="exp_maps_channels">--maps Channels:</span>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="normal" checked /><span>normal</span></label>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="emissive" checked /><span>emissive</span></label>
          <label class="v153-check"><input type="checkbox" class="cad-check" data-ss-map="depth" checked /><span>depth</span></label>
          <label class="v153-check"><input id="v153-ss-hd2x" type="checkbox" class="cad-check" /><span data-i18n="exp_hd_subpixel_2x">HD Sub-Pixel 2x</span></label>
        </div>

        <div class="v153-actions">
          <button id="v153-btn-exp-ss" class="btn btn-primary btn-sm" type="button" data-i18n="exp_btn_ss">Export Spritesheet + Audit</button>
        </div>

        <div id="v153-ss-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 2: PATH A -->
      <section class="v153-card" id="v153-exp-pane-path_a" hidden>
        <div class="v153-row">
          <label class="v153-field v153-field-sm">
            <span data-i18n="exp_lbl_scales">Export Scale</span>
            <input id="v153-pa-scale" class="cad-input" type="number" step="0.25" min="0.25" max="4.0" value="1.0" />
          </label>
          <label class="v153-field v153-field-md">
            <span>Scale2x Sizes (--scale2x-sizes)</span>
            <input id="v153-pa-scale2x" class="cad-input" type="text" placeholder="e.g. 1.5,2 (optional)" />
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-pa-dedup" class="cad-check" type="checkbox" checked />
            <span data-i18n="exp_dedup">4-Map Dedup (z_remap_lut)</span>
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-pa-hd2x" class="cad-check" type="checkbox" />
            <span data-i18n="exp_hd_subpixel_2x">HD Sub-Pixel 2x</span>
          </label>
          <label class="v153-check v153-check-align">
            <input id="v153-pa-godot" class="cad-check" type="checkbox" />
            <span data-i18n="exp_include_godot">Include Godot Adapter (SpriteStack2D + Batch2D + AngleCache2D)</span>
          </label>
        </div>
        <div class="v153-actions">
          <button id="v153-btn-exp-pa" class="btn btn-primary btn-sm" type="button" data-i18n="exp_btn_pa">Export Articulated Path A</button>
        </div>
        <div id="v153-pa-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 3: ASEPRITE -->
      <section class="v153-card" id="v153-exp-pane-aseprite" hidden>
        <p class="v153-hint-p" data-i18n="exp_ase_hint">Exports every voxel part and Z-slice into a native layered .aseprite file with animation clips preserved.</p>
        <div class="v153-actions">
          <button id="v153-btn-exp-ase" class="btn btn-primary btn-sm" type="button" data-i18n="exp_btn_ase">Export .aseprite</button>
        </div>
        <div id="v153-ase-result" class="v153-result-box" hidden></div>
      </section>

      <!-- SUBTAB 4: SINGLE-FILE HTML -->
      <section class="v153-card" id="v153-exp-pane-single_html" hidden>
        <div class="v153-row">
          <label class="v153-field v153-field-grow">
            <span data-i18n="exp_lbl_title">Viewer Title (optional)</span>
            <input id="v153-html-title" class="cad-input" type="text" placeholder="VoxelStack Standalone Viewer" data-i18n-placeholder="exp_html_title_ph" />
          </label>
          <label class="v153-field v153-field-md">
            <span data-i18n="exp_mode">Mode</span>
            <select id="v153-html-mode" class="cad-select">
              <option value="webgl2" selected>WebGL2 (Full DDA + Shaders)</option>
              <option value="canvas2d">Canvas2D (Zero-WebGL Span-RLE)</option>
            </select>
          </label>
          <label class="v153-field v153-field-md">
            <span data-i18n="exp_presenter_mode">Presenter</span>
            <select id="v153-html-presenter" class="cad-select">
              <option value="nearest" selected>nearest</option>
              <option value="sharp_bilinear">sharp_bilinear</option>
              <option value="integer">integer</option>
              <option value="crt_subtle">crt_subtle</option>
            </select>
          </label>
          <label class="v153-field v153-field-sm" id="v153-html-steps-wrap" hidden>
            <span data-i18n="exp_yaw_steps">Yaw Steps</span>
            <select id="v153-html-steps" class="cad-select">
              <option value="32">32</option>
              <option value="48" selected>48</option>
              <option value="72">72</option>
            </select>
          </label>
          <div class="v153-actions v153-actions-bottom">
            <button id="v153-btn-exp-html" class="btn btn-primary btn-sm" type="button" data-i18n="exp_btn_html">Export &amp; Preview Single HTML</button>
            <a id="v153-html-dl" class="btn btn-teal btn-sm" hidden download data-i18n="exp_dl_html">Download .html</a>
          </div>
        </div>

        <div class="v153-viewer-ctrl-bar" id="v153-html-controls" hidden>
          <label class="v153-inline-ctrl">
            <span data-i18n="exp_vv_clip">Clip</span>
            <select id="v153-vv-clip" class="cad-select"></select>
          </label>
          <label class="v153-inline-ctrl">
            <span data-i18n="exp_vv_seek">Seek (s)</span>
            <input id="v153-vv-seek" type="range" min="0" max="2" step="0.05" value="0" />
            <span id="v153-vv-seek-val" class="v153-mono">0.00s</span>
          </label>
          <label class="v153-inline-ctrl">
            <span data-i18n="exp_presenter_mode">Presenter</span>
            <select id="v153-vv-presenter" class="cad-select">
              <option value="nearest" selected>nearest</option>
              <option value="sharp_bilinear">sharp_bilinear</option>
              <option value="integer">integer</option>
              <option value="crt_subtle">crt_subtle</option>
            </select>
          </label>
          <div class="seg-group seg-group-xs" id="v153-vv-moods">
            <button class="seg-btn active" type="button" data-vv-mood="noon">Noon</button>
            <button class="seg-btn" type="button" data-vv-mood="dusk">Dusk</button>
            <button class="seg-btn" type="button" data-vv-mood="cyber-night">Cyber-Night</button>
          </div>
          <label class="v153-check">
            <input id="v153-vv-cursor-light" class="cad-check" type="checkbox" checked />
            <span data-i18n="exp_vv_cursor_light">Cursor Light</span>
          </label>
          <button id="v153-vv-metrics-btn" class="btn btn-xs" type="button" data-i18n="exp_btn_refresh_metrics">Refresh Metrics</button>
        </div>

        <div class="v153-iframe-wrap" id="v153-html-frame-wrap">
          <div class="v153-empty-hint" data-i18n="exp_html_empty">Export a Single-File HTML bundle to launch the interactive sandboxed VoxelViewer preview</div>
        </div>
        <div class="v153-mono v153-metrics-bar" id="v153-vv-metrics" hidden>Metrics: --</div>
      </section>

      <!-- SUBTAB 5: 2D VOXEL TILESET -->
      <section class="v153-card" id="v153-exp-pane-tileset_2d" hidden>
        <div class="v153-row v153-row-4">
          <label class="v153-field">
            <span data-i18n="exp_ts_biome">Biome</span>
            <select id="v153-ts2d-biome" class="cad-select">
              <option value="temperate" selected>temperate</option>
              <option value="desert">desert</option>
              <option value="arctic">arctic</option>
              <option value="archipelago">archipelago</option>
              <option value="urban_ruins">urban_ruins</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_mode">Mode</span>
            <select id="v153-ts2d-mode" class="cad-select">
              <option value="wang16" selected>Wang 16</option>
              <option value="blob47">Blob 47</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_ts_tile_vox">Tile Voxel Size (8–32)</span>
            <input id="v153-ts2d-tile-vox" class="cad-input" type="number" min="8" max="32" step="1" value="16" />
          </label>
          <label class="v153-field">
            <span data-i18n="exp_ts_floors">Floors (1–3)</span>
            <input id="v153-ts2d-floors" class="cad-input" type="number" min="1" max="3" step="1" value="2" />
          </label>
        </div>

        <div class="v153-row v153-row-4">
          <label class="v153-field">
            <span data-i18n="exp_ts_elev_preset">Elevation Preset</span>
            <select id="v153-ts2d-elev-preset" class="cad-select">
              <option value="42.8" selected>42.8° (SpriteStack2D)</option>
              <option value="48.59">48.59° (4:3 16×12)</option>
              <option value="90">90° (Top-Down)</option>
              <option value="custom">Custom</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_ts_elev">Elevation Angle (°)</span>
            <input id="v153-ts2d-elev" class="cad-input" type="number" min="15" max="90" step="0.01" value="42.8" />
          </label>
          <label class="v153-field">
            <span data-i18n="exp_ts_angles">Angles</span>
            <select id="v153-ts2d-angles" class="cad-select">
              <option value="1" selected>1</option>
              <option value="4">4</option>
            </select>
          </label>
          <label class="v153-field">
            <span data-i18n="exp_ts_seed">Seed</span>
            <input id="v153-ts2d-seed" class="cad-input" type="number" step="1" value="42" />
          </label>
        </div>

        <div class="v153-row">
          <label class="v153-field v153-field-grow">
            <span data-i18n="exp_ts_godot_dir">Godot res:// Dir (optional)</span>
            <input id="v153-ts2d-godot-dir" class="cad-input" type="text" placeholder="res://assets/tilesets/temperate" />
          </label>
          <div class="v153-check-row v153-check-align">
            <span class="v153-mini-lbl" data-i18n="exp_ts_maps">Companion Maps:</span>
            <label class="v153-check"><input type="checkbox" class="cad-check" data-ts2d-map="normal" checked /><span>normal</span></label>
            <label class="v153-check"><input type="checkbox" class="cad-check" data-ts2d-map="depth" checked /><span>depth</span></label>
            <label class="v153-check"><input type="checkbox" class="cad-check" data-ts2d-map="ao" checked /><span>ao</span></label>
          </div>
        </div>

        <div class="v153-actions">
          <button id="v153-btn-exp-ts2d" class="btn btn-primary btn-sm" type="button" data-i18n="exp_btn_ts2d">Generate 2D Voxel Tileset</button>
          <span id="v153-ts2d-status" class="v153-mono"></span>
        </div>

        <div id="v153-ts2d-result" class="v153-result-box" hidden></div>
      </section>
    </div>
  `;

  applyI18nSafe(container);
  if (container.__expLangHandler) {
    window.removeEventListener("voxelstack:langchange", container.__expLangHandler);
  }
  const onLangChange = () => applyI18nSafe(container);
  container.__expLangHandler = onLangChange;
  window.addEventListener("voxelstack:langchange", onLangChange);

  // Sub-tab switching
  const subBtns = container.querySelectorAll("#v153-exp-subtabs [data-exp-tab]");
  const panes = {
    spritesheet: container.querySelector("#v153-exp-pane-spritesheet"),
    path_a: container.querySelector("#v153-exp-pane-path_a"),
    aseprite: container.querySelector("#v153-exp-pane-aseprite"),
    single_html: container.querySelector("#v153-exp-pane-single_html"),
    tileset_2d: container.querySelector("#v153-exp-pane-tileset_2d")
  };

  subBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      activeSubTab = btn.dataset.expTab || "spritesheet";
      subBtns.forEach((b) => b.classList.toggle("active", b === btn));
      for (const [k, el] of Object.entries(panes)) {
        if (el) el.hidden = k !== activeSubTab;
      }
    });
  });

  function getCommonSource() {
    const vsvox_path = container.querySelector("#v153-exp-path").value.trim();
    const asset_id = container.querySelector("#v153-exp-asset-id").value.trim();
    return { vsvox_path, ...(asset_id ? { asset_id } : {}) };
  }

  // 1. Export Spritesheet
  const btnSs = container.querySelector("#v153-btn-exp-ss");
  const ssResult = container.querySelector("#v153-ss-result");
  btnSs.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const dirs = Number(container.querySelector("#v153-ss-dirs").value) || 16;
    const shadow = container.querySelector("#v153-ss-shadow").value;
    const outline = Number(container.querySelector("#v153-ss-outline").value) || 0;
    const godot_res_dir = container.querySelector("#v153-ss-godot-dir").value.trim();
    const hd_subpixel_2x = Boolean(container.querySelector("#v153-ss-hd2x")?.checked);
    const maps = Array.from(container.querySelectorAll("[data-ss-map]:checked")).map(
      (el) => el.dataset.ssMap
    );

    btnSs.disabled = true;
    try {
      const res = await exportSpritesheet({
        ...src,
        dirs,
        shadow,
        outline,
        maps,
        godot_res_dir,
        hd_subpixel_2x
      });

      const audit = res.loop_seam_audit || res.metadata?.loop_seam_audit || {};
      const auditEntries = Object.entries(audit);
      const ssZipUrl = safeAssetUrl(res.zip_url);
      const sheetSrc = toPngDataUrl(res.sheet_png_b64);
      const isHd2x = Boolean(res.metadata?.hd_subpixel_2x ?? hd_subpixel_2x);
      ssResult.hidden = false;
      ssResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "EXPORTED", "ERR")}
          <strong>${esc(res.asset_id || "sheet")}</strong>
          ${isHd2x ? `<span class="v153-badge v153-badge-pass">HD 2×</span>` : ""}
          <span class="v153-mono">${esc(res.out_dir || "")}</span>
          ${ssZipUrl ? `<a class="btn btn-xs btn-teal" href="${esc(ssZipUrl)}" download>Download ZIP</a>` : ""}
        </div>
        ${
          auditEntries.length
            ? `<table class="v153-table">
                <thead>
                  <tr><th>Clip</th><th>COM Δ (px)</th><th>Boundary IoU</th><th>Seam Ratio</th><th>Loop-Seam</th></tr>
                </thead>
                <tbody>
                  ${auditEntries
                    .map(([clipName, st]) => {
                      const ok = Boolean(st?.seam_ok ?? true);
                      return `<tr>
                        <td class="v153-mono">${esc(clipName)}</td>
                        <td class="v153-mono">${fmtNum(st?.com_delta_px, 2)}</td>
                        <td class="v153-mono">${fmtNum(st?.boundary_iou, 3)}</td>
                        <td class="v153-mono">${fmtNum(st?.seam_ratio, 2)}</td>
                        <td>${badgeHtml(ok)}</td>
                      </tr>`;
                    })
                    .join("")}
                </tbody>
              </table>`
            : `<div class="v153-mono v153-path-line">No looping clips to audit.</div>`
        }
        ${
          sheetSrc
            ? `<div class="v153-preview-row"><img class="v153-pixel-img v153-sheet-img" src="${esc(sheetSrc)}" alt="Spritesheet Preview" /></div>`
            : ""
        }
      `;
      notify(`Spritesheet exported (${res.asset_id || ""}).`, "info");
    } catch (err) {
      notify(`Spritesheet export failed: ${err.message}`, "error");
    } finally {
      btnSs.disabled = false;
    }
  });

  // 2. Export Path A
  const btnPa = container.querySelector("#v153-btn-exp-pa");
  const paResult = container.querySelector("#v153-pa-result");
  btnPa.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const scale = Number(container.querySelector("#v153-pa-scale").value) || 1.0;
    const scale2x_sizes = container.querySelector("#v153-pa-scale2x").value.trim();
    const dedup_slices = container.querySelector("#v153-pa-dedup").checked;
    const hd_subpixel_2x = Boolean(container.querySelector("#v153-pa-hd2x")?.checked);
    const include_godot_adapter = container.querySelector("#v153-pa-godot").checked;

    btnPa.disabled = true;
    try {
      const res = await exportPathA({
        ...src,
        scale,
        dedup_slices,
        hd_subpixel_2x,
        include_godot_adapter,
        ...(scale2x_sizes ? { scale2x_sizes } : {})
      });
      const isHd2x = Boolean(res.metadata?.hd_subpixel_2x ?? hd_subpixel_2x);
      const parts = Array.isArray(res.metadata?.parts) ? res.metadata.parts : [];
      const variants = Array.isArray(res.size_variants) ? res.size_variants : [];
      const varTags = variants.map((v) => esc(v.tag || `${v.scale}x`)).join(", ");
      const dedup = res.dedup_summary || res.metadata?.dedup_summary || null;
      const dedupByPart = new Map();
      if (Array.isArray(dedup?.per_part)) {
        dedup.per_part.forEach((dp) => {
          const k = dp?.id || dp?.part_id;
          if (k) dedupByPart.set(k, dp);
        });
      }
      const hasDedupTotals =
        dedup &&
        Number.isFinite(Number(dedup.unique_slices)) &&
        Number.isFinite(Number(dedup.total_slices));
      const dedupUnique = hasDedupTotals ? Number(dedup.unique_slices) : 0;
      const dedupTotal = hasDedupTotals ? Number(dedup.total_slices) : 0;
      const dedupPct = hasDedupTotals
        ? Number.isFinite(Number(dedup.saved_pct))
          ? Number(dedup.saved_pct)
          : (dedupTotal > 0 ? ((dedupTotal - dedupUnique) / dedupTotal) * 100 : 0)
        : 0;
      const dedupBadgeHtml = hasDedupTotals
        ? `<span class="v153-badge ${dedupPct > 0 ? "v153-badge-pass" : "v153-badge-info"}">Dedup: ${dedupUnique}/${dedupTotal} unique slices (${dedupPct > 0 ? `-${dedupPct.toFixed(1)}%` : "0.0%"})</span>`
        : "";

      const paZipUrl = safeAssetUrl(res.zip_url);
      paResult.hidden = false;
      paResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "PATH A READY", "ERR")}
          <strong>${esc(res.asset_id || "")}</strong>
          ${isHd2x ? `<span class="v153-badge v153-badge-pass">HD 2×</span>` : ""}
          ${dedupBadgeHtml}
          <span class="v153-mono">parts=${esc(res.parts_count ?? parts.length)}${varTags ? ` · scale2x=[${varTags}]` : ""} · out=${esc(res.out_dir || "")}</span>
          ${paZipUrl ? `<a class="btn btn-xs btn-teal" href="${esc(paZipUrl)}" download>Download ZIP</a>` : ""}
        </div>
        ${
          parts.length
            ? `<table class="v153-table">
                <thead><tr><th>Part</th><th>Parent</th><th>Z Offset</th><th>Tight Rects</th><th>Unique/Total Slices</th></tr></thead>
                <tbody>
                  ${parts
                    .map((p, idx) => {
                      const dp = dedupByPart.get(p.id) || (Array.isArray(dedup?.per_part) ? dedup.per_part[idx] : null);
                      let sliceText = "--";
                      if (dp && dp.unique_slices != null && dp.total_slices != null) {
                        const pu = Number(dp.unique_slices);
                        const pt = Number(dp.total_slices);
                        const ps = Number.isFinite(Number(dp.saved_pct))
                          ? Number(dp.saved_pct)
                          : (pt > 0 ? ((pt - pu) / pt) * 100 : 0);
                        sliceText = `${pu}/${pt}${ps > 0 ? ` (-${ps.toFixed(1)}%)` : ""}`;
                      } else if (p.atlas?.unique_slices != null && p.atlas?.total_slices != null) {
                        sliceText = `${p.atlas.unique_slices}/${p.atlas.total_slices}`;
                      } else if (p.atlas?.tight_rects?.length != null) {
                        sliceText = String(p.atlas.tight_rects.length);
                      }
                      return `<tr>
                        <td class="v153-mono">${esc(p.id || "--")}</td>
                        <td class="v153-mono">${esc(p.parent_id || "root")}</td>
                        <td class="v153-mono">${esc(p.z_offset ?? 0)}</td>
                        <td class="v153-mono">${esc(p.atlas?.tight_rects?.length ?? "--")}</td>
                        <td class="v153-mono">${esc(sliceText)}</td>
                      </tr>`;
                    })
                    .join("")}
                </tbody>
              </table>`
            : ""
        }
      `;
      notify(`Path A exported (${res.parts_count ?? parts.length} parts).`, "info");
    } catch (err) {
      notify(`Path A export failed: ${err.message}`, "error");
    } finally {
      btnPa.disabled = false;
    }
  });

  // 3. Export Aseprite
  const btnAse = container.querySelector("#v153-btn-exp-ase");
  const aseResult = container.querySelector("#v153-ase-result");
  btnAse.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    btnAse.disabled = true;
    try {
      const res = await exportAseprite(src);
      const aseDlUrl = safeAssetUrl(res.download_url);
      aseResult.hidden = false;
      aseResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "ASEPRITE OK", "ERR")}
          <span class="v153-mono">${esc(res.file || "")} · ${esc(res.bytes ?? 0)} B · frames=${esc(res.frames ?? "--")} · parts=${esc(res.parts ?? "--")}</span>
          ${aseDlUrl ? `<a class="btn btn-xs btn-teal" href="${esc(aseDlUrl)}" download>Download .aseprite</a>` : ""}
        </div>
      `;
      notify("Aseprite file exported.", "info");
    } catch (err) {
      notify(`Aseprite export failed: ${err.message}`, "error");
    } finally {
      btnAse.disabled = false;
    }
  });

  // 4. Single-File HTML + Interactive Sandboxed iframe controlling window.VoxelViewer
  const btnHtml = container.querySelector("#v153-btn-exp-html");
  const htmlDl = container.querySelector("#v153-html-dl");
  const htmlModeSel = container.querySelector("#v153-html-mode");
  const htmlPresenterSel = container.querySelector("#v153-html-presenter");
  const htmlStepsWrap = container.querySelector("#v153-html-steps-wrap");
  const htmlStepsSel = container.querySelector("#v153-html-steps");
  const htmlCtrls = container.querySelector("#v153-html-controls");
  const frameWrap = container.querySelector("#v153-html-frame-wrap");
  const clipSelect = container.querySelector("#v153-vv-clip");
  const seekSlider = container.querySelector("#v153-vv-seek");
  const seekVal = container.querySelector("#v153-vv-seek-val");
  const vvPresenterSel = container.querySelector("#v153-vv-presenter");
  const moodBtns = container.querySelectorAll("#v153-vv-moods [data-vv-mood]");
  const cursorLightChk = container.querySelector("#v153-vv-cursor-light");
  const metricsBar = container.querySelector("#v153-vv-metrics");
  const btnMetrics = container.querySelector("#v153-vv-metrics-btn");

  htmlModeSel.addEventListener("change", () => {
    htmlStepsWrap.hidden = htmlModeSel.value !== "canvas2d";
  });

  let activeIframe = null;

  function applyMetrics(m) {
    if (!m || typeof m !== "object") return;
    metricsBar.hidden = false;
    const clips = Array.isArray(m.clips) ? m.clips : [];
    if (clips.length && clipSelect.options.length !== clips.length) {
      clipSelect.innerHTML = clips.map((c) => `<option value="${esc(c)}">${esc(c)}</option>`).join("");
    }
    if (m.activeClip && clipSelect.value !== m.activeClip) {
      clipSelect.value = m.activeClip;
    }
    const extra2d = m.mode === "canvas2d"
      ? ` | Mode: Canvas2D | Angles: ${m.cachedAngles ?? 0}/${m.turntableSteps ?? "--"} | Spans: ${m.spanCount ?? "--"}`
      : "";
    metricsBar.textContent = `Asset: ${m.assetId || "--"} | Clip: ${m.activeClip || "--"} (${fmtNum(m.clipTime, 2)}s) | Mood: ${m.mood || "--"} | Parts: ${m.partCount ?? "--"} | FPS: ${fmtNum(m.fps, 1)}${extra2d}`;
  }

  function sendViewerCommand(action, value) {
    if (!activeIframe) return;
    try {
      activeIframe.contentWindow?.postMessage(
        { type: "voxel-viewer:command", action, value, requestId: reqSeq++ },
        "*"
      );
    } catch (_) {}
  }

  if (container.__expMsgHandler) {
    window.removeEventListener("message", container.__expMsgHandler);
  }
  const onViewerMsg = (ev) => {
    if (!activeIframe || ev.source !== activeIframe.contentWindow) return;
    const msg = ev.data;
    if (msg && msg.type === "voxel-viewer:state" && msg.metrics) {
      applyMetrics(msg.metrics);
    }
  };
  container.__expMsgHandler = onViewerMsg;
  window.addEventListener("message", onViewerMsg);

  clipSelect.addEventListener("change", () => sendViewerCommand("setClip", clipSelect.value));
  seekSlider.addEventListener("input", () => {
    const t = Number(seekSlider.value) || 0;
    seekVal.textContent = `${t.toFixed(2)}s`;
    sendViewerCommand("seek", t);
  });
  vvPresenterSel?.addEventListener("change", () => {
    const value = vvPresenterSel.value || "nearest";
    sendViewerCommand("setPresenterMode", value);
    ctx.setLivePresenterMode?.(value);
  });
  moodBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      const mood = btn.dataset.vvMood || "noon";
      moodBtns.forEach((b) => b.classList.toggle("active", b === btn));
      sendViewerCommand("setMood", mood);
    });
  });
  cursorLightChk.addEventListener("change", () => {
    sendViewerCommand("setCursorLight", cursorLightChk.checked);
  });
  btnMetrics.addEventListener("click", () => sendViewerCommand("getMetrics"));

  btnHtml.addEventListener("click", async () => {
    const src = getCommonSource();
    if (!src.vsvox_path) return notify("Enter a .vsvox asset path.", "warn");
    const title = container.querySelector("#v153-html-title").value.trim();
    const mode = htmlModeSel.value || "webgl2";
    const presenter = htmlPresenterSel?.value || "nearest";
    const steps = Number(htmlStepsSel.value) || 48;

    btnHtml.disabled = true;
    try {
      const res = await exportSingleHtml({
        ...src,
        mode,
        presenter,
        ...(mode === "canvas2d" ? { steps } : {}),
        ...(title ? { title } : {})
      });
      if (vvPresenterSel) vvPresenterSel.value = presenter;
      const htmlDlUrl = safeAssetUrl(res.download_url);
      if (htmlDlUrl) {
        htmlDl.href = htmlDlUrl;
        htmlDl.hidden = false;
      } else {
        htmlDl.removeAttribute("href");
        htmlDl.hidden = true;
      }
      htmlCtrls.hidden = false;
      frameWrap.innerHTML = "";
      const iframe = document.createElement("iframe");
      iframe.className = "v153-viewer-iframe";
      iframe.setAttribute("sandbox", "allow-scripts");
      iframe.setAttribute("title", res.asset_id || "VoxelViewer Preview");
      if (typeof res.html === "string" && res.html.length > 0) {
        iframe.srcdoc = res.html;
      } else if (htmlDlUrl) {
        iframe.src = htmlDlUrl;
      }
      iframe.addEventListener("load", () => {
        setTimeout(() => sendViewerCommand("getMetrics"), 250);
      });
      frameWrap.appendChild(iframe);
      activeIframe = iframe;
      notify(`Single-File HTML exported (${res.bytes ?? 0} B).`, "info");
    } catch (err) {
      notify(`Single HTML export failed: ${err.message}`, "error");
    } finally {
      btnHtml.disabled = false;
    }
  });

  // 5. 2D Voxel Tileset (Wang-16 / Blob-47 + Godot 4.4 TileSet ZIP)
  const ts2dElevPreset = container.querySelector("#v153-ts2d-elev-preset");
  const ts2dElevInput = container.querySelector("#v153-ts2d-elev");
  const btnTs2d = container.querySelector("#v153-btn-exp-ts2d");
  const ts2dStatus = container.querySelector("#v153-ts2d-status");
  const ts2dResult = container.querySelector("#v153-ts2d-result");

  const ELEV_PRESET_VALUES = new Set(["42.8", "48.59", "90"]);
  ts2dElevPreset.addEventListener("change", () => {
    if (ts2dElevPreset.value !== "custom") {
      ts2dElevInput.value = ts2dElevPreset.value;
    }
  });
  ts2dElevInput.addEventListener("input", () => {
    const raw = ts2dElevInput.value.trim();
    const num = Number(raw);
    const matched = Number.isFinite(num)
      ? Array.from(ELEV_PRESET_VALUES).find((p) => Math.abs(Number(p) - num) < 0.005)
      : null;
    ts2dElevPreset.value = matched || "custom";
  });

  function fmtDimsPx(val) {
    if (Array.isArray(val) && val.length >= 2) return `${esc(val[0])}×${esc(val[1])} px`;
    if (val != null) return esc(val);
    return "--";
  }

  let ts2dChannels = { preview: "", diffuse: "", normal: "", depth: "", ao: "" };
  let ts2dActiveChannel = "preview";

  function selectTs2dChannel(ch) {
    const imgEl = ts2dResult.querySelector("#v153-ts2d-preview-img");
    const tabs = ts2dResult.querySelectorAll("[data-ts2d-ch]");
    const nextUrl = ts2dChannels[ch] || "";
    if (!nextUrl) return;
    ts2dActiveChannel = ch;
    tabs.forEach((b) => b.classList.toggle("active", b.dataset.ts2dCh === ch));
    if (imgEl) {
      imgEl.src = nextUrl;
      imgEl.alt = `2D Voxel Tileset (${ch})`;
    }
  }

  btnTs2d.addEventListener("click", async () => {
    const biome = container.querySelector("#v153-ts2d-biome").value;
    const mode = container.querySelector("#v153-ts2d-mode").value;
    const tile_vox = Math.round(Number(container.querySelector("#v153-ts2d-tile-vox").value));
    const floors = Math.round(Number(container.querySelector("#v153-ts2d-floors").value));
    const elev_deg = Number(ts2dElevInput.value);
    const angles = Number(container.querySelector("#v153-ts2d-angles").value) || 1;
    const seedRaw = container.querySelector("#v153-ts2d-seed").value.trim();
    const seedParsed = seedRaw === "" ? 42 : Math.trunc(Number(seedRaw));
    const godot_res_dir = container.querySelector("#v153-ts2d-godot-dir").value.trim();
    const maps = Array.from(container.querySelectorAll("[data-ts2d-map]:checked")).map(
      (el) => el.dataset.ts2dMap
    );

    if (!Number.isFinite(tile_vox) || tile_vox < 8 || tile_vox > 32) {
      const msg = "Tile Voxel Size must be between 8 and 32.";
      ts2dStatus.textContent = msg;
      return notify(msg, "warn");
    }
    if (!Number.isFinite(floors) || floors < 1 || floors > 3) {
      const msg = "Floors must be between 1 and 3.";
      ts2dStatus.textContent = msg;
      return notify(msg, "warn");
    }
    if (!Number.isFinite(elev_deg) || elev_deg < 15 || elev_deg > 90) {
      const msg = "Elevation Angle must be between 15° and 90°.";
      ts2dStatus.textContent = msg;
      return notify(msg, "warn");
    }

    const payload = {
      biome,
      mode,
      tile_vox,
      floors,
      elev_deg,
      angles: angles === 4 ? 4 : 1,
      maps,
      seed: Number.isFinite(seedParsed) ? seedParsed : 42,
      ...(godot_res_dir ? { godot_res_dir } : {})
    };

    btnTs2d.disabled = true;
    ts2dStatus.textContent = "Generating tileset…";
    try {
      const res = await exportTileset(payload);
      const meta = res.metadata || {};
      const zipUrl = safeAssetUrl(res.zip_url);
      ts2dChannels = {
        preview: toPngDataUrl(res.preview_b64),
        diffuse: toPngDataUrl(res.diffuse_b64),
        normal: toPngDataUrl(res.normal_b64),
        depth: toPngDataUrl(res.depth_b64),
        ao: toPngDataUrl(res.ao_b64)
      };

      const channelDefs = [
        ["preview", "Composite"],
        ["diffuse", "Diffuse"],
        ["normal", "Normal"],
        ["depth", "Depth"],
        ["ao", "AO"]
      ];
      ts2dActiveChannel = ts2dChannels[ts2dActiveChannel]
        ? ts2dActiveChannel
        : (channelDefs.find(([k]) => Boolean(ts2dChannels[k]))?.[0] || "preview");
      const activeSrc = ts2dChannels[ts2dActiveChannel] || "";

      ts2dResult.hidden = false;
      ts2dResult.innerHTML = `
        <div class="v153-res-row">
          ${badgeHtml(Boolean(res.ok), "TILESET READY", "ERR")}
          <strong>${esc(meta.biome || biome)} · ${esc(meta.mode || mode)}</strong>
          <span class="v153-mono">${esc(res.zip_filename || "")}</span>
          ${zipUrl ? `<a class="btn btn-xs btn-teal" href="${esc(zipUrl)}" download>Download ZIP</a>` : ""}
        </div>
        <div class="v153-kv-grid">
          <div><span>tile_size_px</span><strong>${fmtDimsPx(meta.tile_size_px)}</strong></div>
          <div><span>atlas_cell_size_px</span><strong>${fmtDimsPx(meta.atlas_cell_size_px)}</strong></div>
          <div><span>tile_count</span><strong>${esc(meta.tile_count ?? "--")}</strong></div>
          <div><span>texture_origin_y</span><strong>${meta.texture_origin_y != null ? `${esc(meta.texture_origin_y)} px` : "--"}</strong></div>
        </div>
        <div class="seg-group seg-group-xs" id="v153-ts2d-channels" role="tablist" aria-label="Tileset Channel Preview">
          ${channelDefs
            .map(([key, label]) => {
              const hasImg = Boolean(ts2dChannels[key]);
              const activeCls = key === ts2dActiveChannel && hasImg ? " active" : "";
              return `<button class="seg-btn${activeCls}" type="button" data-ts2d-ch="${key}"${hasImg ? "" : " disabled"}>${label}</button>`;
            })
            .join("")}
        </div>
        <div class="v153-strip-stage">
          ${
            activeSrc
              ? `<img id="v153-ts2d-preview-img" class="v153-pixel-img v153-sheet-img" style="image-rendering: pixelated;" src="${esc(activeSrc)}" alt="2D Voxel Tileset (${esc(ts2dActiveChannel)})" />`
              : `<div class="v153-empty-hint">No preview image returned.</div>`
          }
        </div>
      `;

      ts2dResult.querySelectorAll("[data-ts2d-ch]").forEach((btn) => {
        btn.addEventListener("click", () => selectTs2dChannel(btn.dataset.ts2dCh));
      });
      ts2dStatus.textContent = `Ready (${meta.tile_count ?? "?"} tiles)`;
      notify(`2D voxel tileset generated (${meta.biome || biome}, ${meta.mode || mode}).`, "info");
    } catch (err) {
      ts2dResult.hidden = false;
      ts2dResult.innerHTML = `<div class="v153-msg-err">2D tileset export failed: ${esc(err.message)}</div>`;
      ts2dStatus.textContent = `Error: ${err.message}`;
      notify(`2D tileset export failed: ${err.message}`, "error");
    } finally {
      btnTs2d.disabled = false;
    }
  });

  return {
    setAssetPath(p) {
      const el = container.querySelector("#v153-exp-path");
      if (el && p) el.value = p;
    }
  };
}
