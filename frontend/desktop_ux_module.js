/**
 * VoxelStack Studio v2.9 — Desktop UX Module
 *
 * Self-contained controller for v2.9 Single-DOM desktop UX:
 * - Non-modal pinnable viewport panels (Shading, Overlays) with instant RTL/LTR insets
 * - Unified alert badges & 4 tracked param section badges
 * - Display preferences persistence (vs.displayPrefs)
 * - Unified playback timeline (Restack / Slice Spread)
 * - Stage vertical splitter (vs.splitRatio)
 * - Topbar save/export split menu, overflow menu, shortcuts dialog
 * - Collapsible param sections (vs.sections) & cross-tab param search
 * - Contextual keyboard shortcuts (F, Space with :focus-visible guard, Esc priority stack)
 */

const DESKTOP_MQ = window.matchMedia("(min-width: 1025px)");

const LS_VP_PANELS = "vs.vpPanels";
const LS_DISPLAY_PREFS = "vs.displayPrefs";
const LS_SPLIT_RATIO = "vs.splitRatio";
const LS_SECTIONS = "vs.sections";
const LAYOUT_SIZES_KEY = "vs.layoutSizes";
const LS_THEME = "vs_studio_theme";

const DEFAULT_SPLIT_RATIO = 0.65;
const MIN_CENTER_W = 420;
const SPLIT_TRACK_W = 6;
const SIDEBAR_START_MIN = 210;
const SIDEBAR_START_MAX = 440;
const DEFAULT_START_W_WIDE = 280;
const DEFAULT_START_W_NARROW = 244;
const SIDEBAR_END_MIN = 250;
const SIDEBAR_END_MAX = 460;
const DEFAULT_END_W_WIDE = 316;
const DEFAULT_END_W_NARROW = 284;
const LIB_PARTS_MIN_PX = 140;
const DEFAULT_LIB_PARTS_RATIO = 0.57;
const CORE_OPEN_SECTIONS = new Set([
  "structure",
  "sculpt",
  "lighting",
  "selected_part",
  "atlas"
]);
const TRACKED_SECTIONS = new Set(["footprint", "palette_lock", "cavity", "team"]);

const VALID_GROUND_THEMES = new Set(["studio", "desert", "concrete", "night"]);
const VALID_OUTLINES = new Set(["off", "dark", "select", "enemy", "amber"]);
const VALID_OUTLINE_MODES = new Set(["4n", "8n"]);
const VALID_SHADOW_MODES = new Set(["projected", "oval", "off"]);

function readJsonStorage(key, fallback) {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === "object" ? parsed : fallback;
  } catch (_) {
    return fallback;
  }
}

function writeJsonStorage(key, value) {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch (_) {
    // Ignore storage quota / privacy mode errors
  }
}

function clamp(n, min, max) {
  return Math.max(min, Math.min(max, n));
}

const isRtl = () => document.documentElement.dir === "rtl";
const defaultStartW = () =>
  window.innerWidth <= 1240 ? DEFAULT_START_W_NARROW : DEFAULT_START_W_WIDE;
const defaultEndW = () =>
  window.innerWidth <= 1240 ? DEFAULT_END_W_NARROW : DEFAULT_END_W_WIDE;

function readLayoutSizes() {
  const parsed = readJsonStorage(LAYOUT_SIZES_KEY, null);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    return { sidebarStartW: null, sidebarEndW: null, libPartsRatio: null };
  }
  const numOrNull = (val, min, max) =>
    typeof val === "number" && Number.isFinite(val) ? clamp(val, min, max) : null;
  return {
    sidebarStartW: numOrNull(parsed.sidebarStartW, SIDEBAR_START_MIN, SIDEBAR_START_MAX),
    sidebarEndW: numOrNull(parsed.sidebarEndW, SIDEBAR_END_MIN, SIDEBAR_END_MAX),
    libPartsRatio: numOrNull(parsed.libPartsRatio, 0.05, 0.95)
  };
}

function writeLayoutSizes(obj) {
  writeJsonStorage(LAYOUT_SIZES_KEY, {
    sidebarStartW:
      typeof obj?.sidebarStartW === "number" && Number.isFinite(obj.sidebarStartW)
        ? Math.round(obj.sidebarStartW)
        : null,
    sidebarEndW:
      typeof obj?.sidebarEndW === "number" && Number.isFinite(obj.sidebarEndW)
        ? Math.round(obj.sidebarEndW)
        : null,
    libPartsRatio:
      typeof obj?.libPartsRatio === "number" && Number.isFinite(obj.libPartsRatio)
        ? Number(obj.libPartsRatio.toFixed(4))
        : null
  });
}

function getSectionHeader(sectionEl) {
  if (!sectionEl) return null;
  return sectionEl.querySelector(
    ":scope > .footprint-head-row, :scope > .palette-head-row, :scope > .param-section-title"
  );
}

/**
 * Initialize v2.9 Desktop UX layer.
 * @param {object} ctx
 * @returns {object} Public hooks for app.js
 */
export function initDesktopUx({
  viewport,
  inspector,
  setStageMode,
  onExitFullStageView,
  getPresetDefaults,
  getProjectState,
  t = (k) => k,
  getLang = () => "ar",
  openShortcutsCb
} = {}) {
  const vpPane = document.querySelector(".viewport-pane");
  const inspPane = document.querySelector(".inspector-pane");
  const vpCanvasWrap = document.getElementById("vp-canvas-wrap");
  const sidebarEnd = document.querySelector(".sidebar-end");
  const stageBody = document.getElementById("stage-body");

  let panelPrefs = {
    shadingPinned: false,
    overlaysPinned: false,
    ...readJsonStorage(LS_VP_PANELS, {})
  };
  panelPrefs.shadingPinned = Boolean(panelPrefs.shadingPinned);
  panelPrefs.overlaysPinned = Boolean(panelPrefs.overlaysPinned);

  let userSections = readJsonStorage(LS_SECTIONS, {});
  if (!userSections || typeof userSections !== "object" || Array.isArray(userSections)) {
    userSections = {};
  }

  let timelineMode = "restack";
  let isRestoringPrefs = false;
  let lastPanelOpener = null;
  let shortcutsOpener = null;
  let hoveredPane = null;
  let preSearchState = null;
  let badgeRafScheduled = false;

  // ==================== 1. VIEWPORT PANELS & PHYSICAL INSETS ====================

  const panelMap = {
    shading: {
      panel: document.getElementById("vp-panel-shading"),
      toggle: document.getElementById("btn-vp-panel-shading"),
      pin: document.querySelector('[data-vp-panel-pin="shading"]'),
      close: document.querySelector('[data-vp-panel-close="shading"]')
    },
    overlays: {
      panel: document.getElementById("vp-panel-overlays"),
      toggle: document.getElementById("btn-vp-panel-overlays"),
      pin: document.querySelector('[data-vp-panel-pin="overlays"]'),
      close: document.querySelector('[data-vp-panel-close="overlays"]')
    }
  };

  function syncInsets() {
    if (!vpCanvasWrap) return;
    const appShell = document.querySelector(".app-shell");
    const fsHiddenControls =
      appShell?.classList.contains("is-fullscreen-mode") &&
      !vpPane?.classList.contains("vp-controls-open");

    const visiblePanels = Array.from(document.querySelectorAll(".vp-panel:not([hidden])"));
    if (!DESKTOP_MQ.matches || fsHiddenControls || visiblePanels.length === 0) {
      viewport?.setViewInsets?.({ left: 0, right: 0 });
      vpCanvasWrap.style.setProperty("--vp-inset-left", "0px");
      vpCanvasWrap.style.setProperty("--vp-inset-right", "0px");
      return;
    }

    const wrapRect = vpCanvasWrap.getBoundingClientRect();
    if (!wrapRect || wrapRect.width <= 0 || wrapRect.height <= 0) {
      viewport?.setViewInsets?.({ left: 0, right: 0 });
      vpCanvasWrap.style.setProperty("--vp-inset-left", "0px");
      vpCanvasWrap.style.setProperty("--vp-inset-right", "0px");
      return;
    }

    const wrapCenter = (wrapRect.left + wrapRect.right) * 0.5;
    let maxPanelRight = -Infinity;
    let minPanelLeft = Infinity;
    let sumCenter = 0;
    let count = 0;

    for (const p of visiblePanels) {
      const r = p.getBoundingClientRect();
      if (!r || r.width <= 0 || r.height <= 0) continue;
      if (r.right > maxPanelRight) maxPanelRight = r.right;
      if (r.left < minPanelLeft) minPanelLeft = r.left;
      sumCenter += (r.left + r.right) * 0.5;
      count++;
    }

    if (count === 0) {
      viewport?.setViewInsets?.({ left: 0, right: 0 });
      vpCanvasWrap.style.setProperty("--vp-inset-left", "0px");
      vpCanvasWrap.style.setProperty("--vp-inset-right", "0px");
      return;
    }

    const panelCenter = sumCenter / count;
    let left = 0;
    let right = 0;
    if (panelCenter < wrapCenter) {
      left = Math.max(0, Math.round(maxPanelRight - wrapRect.left + 8));
      right = 0;
    } else {
      left = 0;
      right = Math.max(0, Math.round(wrapRect.right - minPanelLeft + 8));
    }

    viewport?.setViewInsets?.({ left, right });
    vpCanvasWrap.style.setProperty("--vp-inset-left", `${left}px`);
    vpCanvasWrap.style.setProperty("--vp-inset-right", `${right}px`);
  }

  function isPanelPinned(id) {
    return id === "shading" ? Boolean(panelPrefs.shadingPinned) : Boolean(panelPrefs.overlaysPinned);
  }

  function setPanelPinned(id, pinned) {
    if (id === "shading") panelPrefs.shadingPinned = Boolean(pinned);
    else panelPrefs.overlaysPinned = Boolean(pinned);
    writeJsonStorage(LS_VP_PANELS, panelPrefs);
    const entry = panelMap[id];
    if (entry?.pin) {
      entry.pin.setAttribute("aria-pressed", Boolean(pinned) ? "true" : "false");
    }
  }

  function setPanelOpen(id, open, openerEl = null) {
    const entry = panelMap[id];
    if (!entry?.panel) return;
    entry.panel.hidden = !open;
    entry.toggle?.setAttribute("aria-expanded", open ? "true" : "false");
    if (open && openerEl) {
      lastPanelOpener = openerEl;
    }
  }

  function resetShadingDefaults() {
    const teamOrig = document.querySelector('#team-swatches [data-team="original"]');
    if (teamOrig && !teamOrig.classList.contains("active")) {
      teamOrig.click();
    }
    const crisp = document.getElementById("vp-crisp-toggle");
    if (crisp && !crisp.classList.contains("active")) {
      crisp.click();
    }
    const sun = document.getElementById("vp-sun-toggle");
    if (sun && !sun.classList.contains("active")) {
      sun.click();
    }
    const sunAz = document.getElementById("vp-sun-az");
    if (sunAz && Math.round(Number(sunAz.value)) !== 45) {
      sunAz.value = "45";
      sunAz.dispatchEvent(new Event("input", { bubbles: true }));
    }
    const shadowProj = document.querySelector('#vp-shadow-mode [data-shadow-mode="projected"]');
    if (shadowProj && !shadowProj.classList.contains("active")) {
      shadowProj.click();
    }
    const groundStudio = document.querySelector('#vp-ground-themes [data-ground-theme="studio"]');
    if (groundStudio && !groundStudio.classList.contains("active")) {
      groundStudio.click();
    }
    saveDisplayPrefs();
    refreshBadges();
  }

  function resetOverlaysDefaults() {
    const outDark = document.querySelector('#vp-outline-swatches [data-outline="dark"]');
    if (outDark && !outDark.classList.contains("active")) {
      outDark.click();
    }
    const out4n = document.querySelector('#vp-outline-modes [data-outline-mode="4n"]');
    if (out4n && !out4n.classList.contains("active")) {
      out4n.click();
    }
    for (const id of [
      "vp-hide-upper",
      "vp-sockets-toggle",
      "vp-vfx-toggle",
      "vp-scale-cube-toggle"
    ]) {
      const btn = document.getElementById(id);
      if (btn && btn.classList.contains("active")) {
        btn.click();
      }
    }
    saveDisplayPrefs();
    refreshBadges();
  }

  function initViewportPanels() {
    for (const id of ["shading", "overlays"]) {
      const entry = panelMap[id];
      const pinned = isPanelPinned(id);
      if (entry.pin) {
        entry.pin.setAttribute("aria-pressed", pinned ? "true" : "false");
      }
      if (DESKTOP_MQ.matches && pinned) {
        setPanelOpen(id, true);
      } else {
        setPanelOpen(id, false);
      }

      entry.toggle?.addEventListener("click", () => {
        const isCurrentlyOpen = !entry.panel?.hidden;
        if (isCurrentlyOpen) {
          setPanelOpen(id, false);
        } else {
          const otherId = id === "shading" ? "overlays" : "shading";
          if (!panelMap[otherId]?.panel?.hidden && !isPanelPinned(otherId)) {
            setPanelOpen(otherId, false);
          }
          setPanelOpen(id, true, entry.toggle);
        }
        syncInsets();
      });

      entry.pin?.addEventListener("click", () => {
        const nextPinned = !isPanelPinned(id);
        setPanelPinned(id, nextPinned);
        if (nextPinned && DESKTOP_MQ.matches && entry.panel?.hidden) {
          setPanelOpen(id, true, entry.toggle);
        }
        syncInsets();
      });

      entry.close?.addEventListener("click", () => {
        setPanelOpen(id, false);
        if (isPanelPinned(id)) {
          setPanelPinned(id, false);
        }
        syncInsets();
        entry.toggle?.focus?.();
      });
    }

    document.getElementById("btn-vp-reset-shading")?.addEventListener("click", resetShadingDefaults);
    document.getElementById("btn-vp-reset-overlays")?.addEventListener("click", resetOverlaysDefaults);

    if (typeof ResizeObserver === "function") {
      const ro = new ResizeObserver(() => syncInsets());
      if (vpCanvasWrap) ro.observe(vpCanvasWrap);
      if (panelMap.shading.panel) ro.observe(panelMap.shading.panel);
      if (panelMap.overlays.panel) ro.observe(panelMap.overlays.panel);
    }

    DESKTOP_MQ.addEventListener("change", () => {
      if (DESKTOP_MQ.matches) {
        for (const id of ["shading", "overlays"]) {
          if (isPanelPinned(id)) {
            setPanelOpen(id, true);
          }
        }
      }
      syncInsets();
    });

    syncInsets();
  }

  // ==================== 2. BADGES & UNIFIED ALERT LANGUAGE ====================

  function getTrackedSectionState(key) {
    const preset = getProjectState?.()?.pipeline_preset || {};
    const defaults = getPresetDefaults?.() || {};

    if (key === "footprint") {
      const px = Math.round(Number(preset.target_footprint_px || 0));
      const nonDefault = px > 0;
      return {
        nonDefault,
        summary: nonDefault ? `${px}px` : "",
        tipKey: "sec_badge_footprint_tip"
      };
    }

    if (key === "palette_lock") {
      const nonDefault = Boolean(preset.palette_lock_enabled);
      let summary = "";
      if (nonDefault) {
        const palSel = document.getElementById("palette-select");
        const optText = (
          palSel?.selectedOptions?.[0]?.textContent ||
          preset.palette_lock_id ||
          ""
        ).trim();
        summary = optText.length > 22 ? `${optText.slice(0, 21)}…` : optText;
      }
      return {
        nonDefault,
        summary,
        tipKey: "sec_badge_palette_tip"
      };
    }

    if (key === "cavity") {
      const nonDefault = Boolean(preset.cavity_enabled);
      const summary = nonDefault
        ? t(preset.cavity_mode === "through" ? "sec_badge_cavity_through" : "sec_badge_cavity_relief")
        : "";
      return {
        nonDefault,
        summary,
        tipKey: "sec_badge_cavity_tip"
      };
    }

    if (key === "team") {
      const teamOff = preset.team_enabled === false;
      const dHue = Number(defaults.team_hue ?? 200);
      const dTol = Number(defaults.team_hue_tol ?? 24);
      const dSat = Number(defaults.team_sat_min ?? 0.35);
      const dVal = Number(defaults.team_val_min ?? 0.25);

      const curHue = Number(preset.team_hue ?? dHue);
      const curTol = Number(preset.team_hue_tol ?? dTol);
      const curSat = Number(preset.team_sat_min ?? dSat);
      const curVal = Number(preset.team_val_min ?? dVal);

      const diff =
        teamOff ||
        Math.abs(curHue - dHue) > 1 ||
        Math.abs(curTol - dTol) > 1 ||
        Math.abs(curSat - dSat) > 0.02 ||
        Math.abs(curVal - dVal) > 0.02;

      return {
        nonDefault: diff,
        summary: diff ? (teamOff ? t("sec_badge_team_off") : `${Math.round(curHue)}°`) : "",
        tipKey: "sec_badge_team_tip"
      };
    }

    return { nonDefault: false, summary: "", tipKey: "" };
  }

  function formatModifiedTitle(baseLabel, items) {
    if (!items || items.length === 0) return baseLabel;
    return `${baseLabel} — ${t("vp_modified_prefix", { items: items.join(" · ") })}`;
  }

  function refreshBadges() {
    // Derive Shading non-default items strictly from live DOM
    const shadingItems = [];
    const teamBtn = document.querySelector("#team-swatches .swatch-btn.active");
    const teamKey = teamBtn?.dataset.team || "original";
    if (teamKey !== "original") {
      const teamLabel = t(`team_${teamKey}`) || teamBtn?.title || teamKey;
      shadingItems.push(t("vp_modified_team", { team: teamLabel }));
    }
    const crispOn = document.getElementById("vp-crisp-toggle")?.classList.contains("active") ?? true;
    if (!crispOn) {
      shadingItems.push(t("vp_modified_crisp_off"));
    }
    const sunOn = document.getElementById("vp-sun-toggle")?.classList.contains("active") ?? true;
    if (!sunOn) {
      shadingItems.push(t("vp_modified_sun_off"));
    }
    const sunAz = Math.round(Number(document.getElementById("vp-sun-az")?.value ?? 45));
    if (Number.isFinite(sunAz) && sunAz !== 45) {
      shadingItems.push(t("vp_modified_sun_az", { deg: sunAz }));
    }
    const shadowBtn = document.querySelector("#vp-shadow-mode [data-shadow-mode].active");
    const shadowMode = shadowBtn?.dataset.shadowMode || "projected";
    if (shadowMode !== "projected") {
      const shadowLabel = shadowBtn?.textContent?.trim() || shadowMode;
      shadingItems.push(t("vp_modified_shadow", { mode: shadowLabel }));
    }
    const groundBtn = document.querySelector("#vp-ground-themes [data-ground-theme].active");
    const groundTheme = groundBtn?.dataset.groundTheme || "studio";
    if (groundTheme !== "studio") {
      const groundLabel = groundBtn?.textContent?.trim() || groundTheme;
      shadingItems.push(t("vp_modified_ground", { theme: groundLabel }));
    }

    // Derive Overlays non-default items strictly from live DOM
    const overlaysItems = [];
    const outlineBtn = document.querySelector("#vp-outline-swatches [data-outline].active");
    const outline = outlineBtn?.dataset.outline || "dark";
    const outlineMode =
      document.querySelector("#vp-outline-modes [data-outline-mode].active")?.dataset.outlineMode ||
      "4n";
    if (outline !== "dark" || outlineMode !== "4n") {
      const outlineLabel =
        outline === "dark"
          ? outlineMode
          : `${t(`outline_${outline}`) || outline} · ${outlineMode}`;
      overlaysItems.push(t("vp_modified_outline", { outline: outlineLabel }));
    }
    if (document.getElementById("vp-hide-upper")?.classList.contains("active")) {
      overlaysItems.push(t("vp_modified_hide_upper"));
    }
    if (document.getElementById("vp-sockets-toggle")?.classList.contains("active")) {
      overlaysItems.push(t("vp_modified_sockets"));
    }
    if (document.getElementById("vp-vfx-toggle")?.classList.contains("active")) {
      overlaysItems.push(t("vp_modified_vfx"));
    }
    if (document.getElementById("vp-scale-cube-toggle")?.classList.contains("active")) {
      overlaysItems.push(t("vp_modified_scale_cube"));
    }

    // Z-cutaway badge
    const zInp = document.getElementById("vp-zcut");
    const zVal = document.getElementById("vp-zcut-val");
    const zCut = Number(zInp?.value ?? 36);
    const maxZ = Number(zInp?.max ?? 36);
    const isCut = Number.isFinite(zCut) && Number.isFinite(maxZ) && maxZ > 0 && zCut < maxZ;
    const zCutTitle = isCut ? t("vp_modified_zcut", { val: zCut, max: maxZ }) : "";
    if (zVal) {
      zVal.classList.toggle("is-cut", isCut);
      zVal.title = zCutTitle;
    }

    // Update Shading & Overlays toggles, dots, and reset buttons
    const btnShading = panelMap.shading.toggle;
    const dotShading = document.getElementById("vp-dot-shading");
    const btnResetShading = document.getElementById("btn-vp-reset-shading");
    if (btnShading) {
      btnShading.classList.toggle("has-changes", shadingItems.length > 0);
      const title = formatModifiedTitle(t("vp_panel_shading"), shadingItems);
      btnShading.title = title;
      if (dotShading) dotShading.title = title;
    }
    if (btnResetShading) {
      btnResetShading.disabled = shadingItems.length === 0;
    }

    const btnOverlays = panelMap.overlays.toggle;
    const dotOverlays = document.getElementById("vp-dot-overlays");
    const btnResetOverlays = document.getElementById("btn-vp-reset-overlays");
    if (btnOverlays) {
      btnOverlays.classList.toggle("has-changes", overlaysItems.length > 0);
      const title = formatModifiedTitle(t("vp_panel_overlays"), overlaysItems);
      btnOverlays.title = title;
      if (dotOverlays) dotOverlays.title = title;
    }
    if (btnResetOverlays) {
      btnResetOverlays.disabled = overlaysItems.length === 0;
    }

    // Mobile Display FAB badge
    const extraMobItems = [];
    const mapBtn = document.querySelector("#vp-map-modes [data-map-mode].active");
    const mapMode = mapBtn?.dataset.mapMode || "final";
    if (mapMode !== "final") {
      const mapLabel = mapBtn?.textContent?.trim() || mapMode;
      extraMobItems.push(t("vp_modified_map", { mode: mapLabel }));
    }
    if (isCut) {
      extraMobItems.push(zCutTitle);
    }
    const restackSpacing = Number(viewport?.restackSpacing ?? 1);
    if (restackSpacing < 0.999) {
      extraMobItems.push(t("vp_modified_restack", { pct: Math.round(restackSpacing * 100) }));
    }
    const sliceSpread = Number(viewport?.sliceSpread ?? 1);
    if (sliceSpread > 1.001) {
      const spreadPct =
        typeof viewport?.getSliceSpreadFraction === "function"
          ? Math.round(viewport.getSliceSpreadFraction() * 100)
          : Math.round((sliceSpread - 1) * 100);
      extraMobItems.push(t("vp_modified_spread", { pct: spreadPct }));
    }

    const mobAllItems = [...shadingItems, ...overlaysItems, ...extraMobItems];
    const mobBtn = document.getElementById("btn-mobile-vp-controls");
    const mobDot = document.getElementById("mob-vp-dot");
    if (mobBtn) {
      mobBtn.classList.toggle("has-changes", mobAllItems.length > 0);
      const mobTitle = formatModifiedTitle(t("mob_vp_display"), mobAllItems);
      mobBtn.title = mobTitle;
      if (mobDot) mobDot.title = mobTitle;
    }

    // Update ONLY the 4 tracked param section badges
    for (const key of TRACKED_SECTIONS) {
      const badge = document.querySelector(`[data-sec-badge="${key}"]`);
      if (!badge) continue;
      const st = getTrackedSectionState(key);
      badge.hidden = !st.nonDefault;
      const textEl = badge.querySelector(".sec-badge-text");
      if (textEl) {
        textEl.textContent = st.nonDefault ? st.summary : "";
      }
      badge.title = st.nonDefault ? `${t(st.tipKey)}: ${st.summary}` : "";
    }
  }

  function scheduleBadgeRefresh() {
    if (badgeRafScheduled) return;
    badgeRafScheduled = true;
    queueMicrotask(() => {
      badgeRafScheduled = false;
      refreshBadges();
    });
  }

  function initBadgeObservers() {
    for (const container of [vpPane, sidebarEnd]) {
      if (!container) continue;
      container.addEventListener("click", scheduleBadgeRefresh);
      container.addEventListener("input", scheduleBadgeRefresh);
      container.addEventListener("change", scheduleBadgeRefresh);
    }
  }

  // ==================== 3. DISPLAY PREFS (vs.displayPrefs) ====================

  function saveDisplayPrefs() {
    if (isRestoringPrefs) return;
    const groundTheme =
      document.querySelector("#vp-ground-themes [data-ground-theme].active")?.dataset.groundTheme ||
      "studio";
    const outline =
      document.querySelector("#vp-outline-swatches [data-outline].active")?.dataset.outline ||
      "dark";
    const outlineMode =
      document.querySelector("#vp-outline-modes [data-outline-mode].active")?.dataset.outlineMode ||
      "4n";
    const shadowMode =
      document.querySelector("#vp-shadow-mode [data-shadow-mode].active")?.dataset.shadowMode ||
      "projected";
    const crispPixels =
      document.getElementById("vp-crisp-toggle")?.classList.contains("active") ?? true;

    writeJsonStorage(LS_DISPLAY_PREFS, {
      groundTheme: VALID_GROUND_THEMES.has(groundTheme) ? groundTheme : "studio",
      outline: VALID_OUTLINES.has(outline) ? outline : "dark",
      outlineMode: VALID_OUTLINE_MODES.has(outlineMode) ? outlineMode : "4n",
      shadowMode: VALID_SHADOW_MODES.has(shadowMode) ? shadowMode : "projected",
      crispPixels: Boolean(crispPixels)
    });
  }

  function applyDisplayPrefs() {
    const prefs = readJsonStorage(LS_DISPLAY_PREFS, null);
    if (!prefs || typeof prefs !== "object") return;

    isRestoringPrefs = true;
    try {
      if (VALID_GROUND_THEMES.has(prefs.groundTheme)) {
        const btn = document.querySelector(
          `#vp-ground-themes [data-ground-theme="${prefs.groundTheme}"]`
        );
        if (btn && !btn.classList.contains("active")) btn.click();
      }
      if (VALID_OUTLINES.has(prefs.outline)) {
        const btn = document.querySelector(
          `#vp-outline-swatches [data-outline="${prefs.outline}"]`
        );
        if (btn && !btn.classList.contains("active")) btn.click();
      }
      if (VALID_OUTLINE_MODES.has(prefs.outlineMode)) {
        const btn = document.querySelector(
          `#vp-outline-modes [data-outline-mode="${prefs.outlineMode}"]`
        );
        if (btn && !btn.classList.contains("active")) btn.click();
      }
      if (VALID_SHADOW_MODES.has(prefs.shadowMode)) {
        const btn = document.querySelector(
          `#vp-shadow-mode [data-shadow-mode="${prefs.shadowMode}"]`
        );
        if (btn && !btn.classList.contains("active")) btn.click();
      }
      if (typeof prefs.crispPixels === "boolean") {
        const crispBtn = document.getElementById("vp-crisp-toggle");
        if (crispBtn && crispBtn.classList.contains("active") !== prefs.crispPixels) {
          crispBtn.click();
        }
      }
    } finally {
      isRestoringPrefs = false;
    }
    refreshBadges();
  }

  function initDisplayPrefs() {
    applyDisplayPrefs();
    vpPane?.addEventListener("click", (e) => {
      if (isRestoringPrefs) return;
      const target = e.target;
      if (
        target.closest(
          "#vp-ground-themes [data-ground-theme], #vp-outline-swatches [data-outline], #vp-outline-modes [data-outline-mode], #vp-shadow-mode [data-shadow-mode], #vp-crisp-toggle"
        )
      ) {
        queueMicrotask(saveDisplayPrefs);
      }
    });
  }

  // ==================== 4. UNIFIED PLAYBACK TIMELINE ====================

  const playbackBar = document.getElementById("vp-playback-bar");
  const timelinePlayBtn = document.getElementById("vp-timeline-play");
  const timelineGlyph = document.getElementById("vp-timeline-glyph");
  const timelineScrubber = document.getElementById("vp-timeline-scrubber");
  const timelineVal = document.getElementById("vp-timeline-val");
  const restackRevealBtn = document.getElementById("vp-restack-reveal");

  function setTimelineModeUI(mode) {
    timelineMode = mode === "spread" ? "spread" : "restack";
    if (playbackBar) {
      playbackBar.dataset.timelineMode = timelineMode;
    }
    document.querySelectorAll("#vp-timeline-mode [data-timeline-mode]").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.timelineMode === timelineMode);
    });
  }

  function syncPlayback(payload = {}) {
    const { spacing, playing, progressive, spreadPlaying, spreadFrac } = payload || {};

    if (spreadPlaying && timelineMode !== "spread") {
      setTimelineModeUI("spread");
    } else if (playing && timelineMode !== "restack") {
      setTimelineModeUI("restack");
    }

    let frac;
    let isPlaying;
    if (timelineMode === "spread") {
      const rawFrac =
        spreadFrac !== undefined
          ? Number(spreadFrac)
          : typeof viewport?.getSliceSpreadFraction === "function"
            ? viewport.getSliceSpreadFraction()
            : 0;
      frac = clamp(Number.isFinite(rawFrac) ? rawFrac : 0, 0, 1);
      isPlaying =
        spreadPlaying !== undefined ? Boolean(spreadPlaying) : Boolean(viewport?.sliceSpreadPlaying);
    } else {
      const rawSpacing = spacing !== undefined ? Number(spacing) : Number(viewport?.restackSpacing ?? 1);
      frac = clamp(Number.isFinite(rawSpacing) ? rawSpacing : 1, 0, 1);
      isPlaying = playing !== undefined ? Boolean(playing) : Boolean(viewport?.restackPlaying);
    }

    if (timelineScrubber) {
      timelineScrubber.value = frac.toFixed(2);
    }
    if (timelineVal) {
      timelineVal.textContent = `${Math.round(frac * 100)}%`;
    }
    if (timelineGlyph) {
      timelineGlyph.textContent = isPlaying ? "⏸" : "▶";
    }
    if (timelinePlayBtn) {
      timelinePlayBtn.classList.toggle("active", isPlaying);
      timelinePlayBtn.setAttribute("aria-pressed", isPlaying ? "true" : "false");
    }
    if (restackRevealBtn && progressive !== undefined) {
      restackRevealBtn.classList.toggle("active", Boolean(progressive));
    }
    refreshBadges();
  }

  function initPlaybackBar() {
    setTimelineModeUI("restack");

    document.querySelectorAll("#vp-timeline-mode [data-timeline-mode]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const nextMode = btn.dataset.timelineMode === "spread" ? "spread" : "restack";
        if (nextMode === timelineMode) return;

        if (timelineMode === "restack") {
          if (viewport?.restackPlaying) {
            viewport.setRestackPlaying(false, { resetOnStop: true });
          } else if (Number(viewport?.restackSpacing ?? 1) < 0.999) {
            viewport?.setRestackSpacing?.(1.0);
          }
        } else {
          if (viewport?.sliceSpreadPlaying) {
            viewport.setSliceSpreadPlaying(false, { resetOnStop: true, immediate: true });
          } else if (Number(viewport?.sliceSpread ?? 1) > 1.001) {
            viewport?.setSliceSpreadFraction?.(0);
          }
        }

        setTimelineModeUI(nextMode);
        syncPlayback();
      });
    });

    timelinePlayBtn?.addEventListener("click", () => {
      if (!viewport) return;
      if (timelineMode === "spread") {
        viewport.setSliceSpreadPlaying(!viewport.sliceSpreadPlaying, { resetOnStop: false });
      } else {
        viewport.setRestackPlaying(!viewport.restackPlaying, { resetOnStop: false });
      }
    });

    timelineScrubber?.addEventListener("input", () => {
      if (!viewport) return;
      const val = Number(timelineScrubber.value);
      if (timelineMode === "spread") {
        viewport.setSliceSpreadFraction(val);
      } else {
        viewport.setRestackSpacing(val);
      }
    });

    timelineScrubber?.addEventListener("dblclick", () => {
      if (!viewport) return;
      if (timelineMode === "spread") {
        viewport.setSliceSpreadFraction(0.0);
      } else {
        viewport.setRestackSpacing(1.0);
      }
    });

    syncPlayback();
  }

  // ==================== 5. STAGE SPLITTER (vs.splitRatio) ====================

  let layoutResizeRaf = 0;

  function scheduleLayoutResize() {
    if (layoutResizeRaf) return;
    layoutResizeRaf = requestAnimationFrame(() => {
      layoutResizeRaf = 0;
      viewport?.resize?.();
      inspector?.renderAll?.();
      syncInsets();
    });
  }

  function readSplitRatio() {
    try {
      const raw = Number(localStorage.getItem(LS_SPLIT_RATIO));
      if (Number.isFinite(raw) && raw >= 0.2 && raw <= 0.85) return raw;
    } catch (_) {}
    return DEFAULT_SPLIT_RATIO;
  }

  function writeSplitRatio(ratio) {
    try {
      localStorage.setItem(LS_SPLIT_RATIO, ratio.toFixed(4));
    } catch (_) {}
  }

  function initStageSplitter() {
    const splitter = document.getElementById("stage-splitter");
    if (!splitter || !stageBody) return;

    let currentRatio = readSplitRatio();

    const applyRatio = (ratio, notifyResize = false) => {
      currentRatio = clamp(ratio, 0.2, 0.85);
      stageBody.style.setProperty("--split-vp", `${(currentRatio * 100).toFixed(2)}%`);
      splitter.setAttribute("aria-valuenow", String(Math.round(currentRatio * 100)));
      if (notifyResize) {
        scheduleLayoutResize();
      }
    };

    const clampPixelBounds = (desiredVpPx) => {
      const stageRect = stageBody.getBoundingClientRect();
      const totalH = stageRect.height || 1;
      const splitH = splitter.getBoundingClientRect().height || 6;
      const minVp = 220;
      const maxVp = Math.max(minVp, totalH - 185 - splitH);
      const clampedPx = clamp(desiredVpPx, minVp, maxVp);
      return clampedPx / totalH;
    };

    applyRatio(currentRatio, false);

    let dragging = false;

    splitter.addEventListener("pointerdown", (e) => {
      if (!DESKTOP_MQ.matches || stageBody.dataset.mode !== "split") return;
      if (e.pointerType === "mouse" && e.button !== 0) return;
      e.preventDefault();
      dragging = true;
      splitter.classList.add("is-dragging");
      document.body.classList.add("is-resizing-row");
      try {
        splitter.setPointerCapture(e.pointerId);
      } catch (_) {}
    });

    splitter.addEventListener("pointermove", (e) => {
      if (!dragging || !DESKTOP_MQ.matches) return;
      const stageRect = stageBody.getBoundingClientRect();
      const nextRatio = clampPixelBounds(e.clientY - stageRect.top);
      applyRatio(nextRatio, true);
    });

    const endDrag = (e) => {
      if (!dragging) return;
      dragging = false;
      splitter.classList.remove("is-dragging");
      document.body.classList.remove("is-resizing-row");
      try {
        if (e?.pointerId !== undefined) splitter.releasePointerCapture(e.pointerId);
      } catch (_) {}
      writeSplitRatio(currentRatio);
    };

    splitter.addEventListener("pointerup", endDrag);
    splitter.addEventListener("pointercancel", endDrag);
    splitter.addEventListener("lostpointercapture", endDrag);

    splitter.addEventListener("dblclick", () => {
      if (!DESKTOP_MQ.matches) return;
      applyRatio(DEFAULT_SPLIT_RATIO, true);
      writeSplitRatio(DEFAULT_SPLIT_RATIO);
    });

    splitter.addEventListener("keydown", (e) => {
      if (!DESKTOP_MQ.matches || stageBody.dataset.mode !== "split") return;
      if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return;
      e.preventDefault();
      const delta = e.key === "ArrowUp" ? -0.02 : 0.02;
      const stageH = stageBody.getBoundingClientRect().height;
      const nextRatio =
        stageH > 420 ? clampPixelBounds((currentRatio + delta) * stageH) : currentRatio + delta;
      applyRatio(nextRatio, true);
      writeSplitRatio(currentRatio);
    });
  }

  // ==================== 5B. WORKSPACE SPLITTERS (vs.layoutSizes) ====================

  function initWorkspaceSplitters() {
    const workspaceEl = document.querySelector(".workspace");
    const sidebarStartEl = document.querySelector(".sidebar-start");
    const startSplitter = document.getElementById("splitter-sidebar-start");
    const endSplitter = document.getElementById("splitter-sidebar-end");
    const libPartsSplitter = document.getElementById("splitter-lib-parts");
    const libraryPane = document.querySelector(".library-pane");
    const partsPane = document.querySelector(".parts-pane");
    const appShellEl = document.querySelector(".app-shell");

    if (!workspaceEl) return;

    let prefs = readLayoutSizes();
    let effectiveStartW = defaultStartW();
    let effectiveEndW = defaultEndW();
    let effectiveLibRatio = DEFAULT_LIB_PARTS_RATIO;

    const isFullscreenActive = () =>
      Boolean(appShellEl?.classList.contains("is-fullscreen-mode"));

    const applyEffectiveLayout = (notifyResize = false) => {
      if (!DESKTOP_MQ.matches || isFullscreenActive()) {
        if (notifyResize) scheduleLayoutResize();
        return;
      }

      const desiredStart = prefs.sidebarStartW ?? defaultStartW();
      const desiredEnd = prefs.sidebarEndW ?? defaultEndW();
      const totalW = workspaceEl.getBoundingClientRect().width || window.innerWidth;

      let appliedStart = clamp(desiredStart, SIDEBAR_START_MIN, SIDEBAR_START_MAX);
      let appliedEnd = clamp(desiredEnd, SIDEBAR_END_MIN, SIDEBAR_END_MAX);
      let trimmed = false;

      const maxTotalSidebars = totalW - SPLIT_TRACK_W * 2 - MIN_CENTER_W;
      if (appliedStart + appliedEnd > maxTotalSidebars) {
        trimmed = true;
        const budget = Math.max(SIDEBAR_START_MIN + SIDEBAR_END_MIN, maxTotalSidebars);
        const excess = appliedStart + appliedEnd - budget;
        if (excess > 0) {
          const startSlack = Math.max(0, appliedStart - SIDEBAR_START_MIN);
          const endSlack = Math.max(0, appliedEnd - SIDEBAR_END_MIN);
          const totalSlack = startSlack + endSlack;
          if (totalSlack > 0) {
            const cut = Math.min(excess, totalSlack);
            let cutStart = Math.min(startSlack, Math.round((cut * startSlack) / totalSlack));
            let cutEnd = cut - cutStart;
            if (cutEnd > endSlack) {
              cutEnd = endSlack;
              cutStart = Math.min(startSlack, cut - cutEnd);
            }
            appliedStart = Math.max(SIDEBAR_START_MIN, appliedStart - cutStart);
            appliedEnd = Math.max(SIDEBAR_END_MIN, appliedEnd - cutEnd);
          }
        }
      }

      effectiveStartW = Math.round(appliedStart);
      effectiveEndW = Math.round(appliedEnd);

      if (prefs.sidebarStartW != null || trimmed) {
        workspaceEl.style.setProperty("--sidebar-start-w", `${effectiveStartW}px`);
      } else {
        workspaceEl.style.removeProperty("--sidebar-start-w");
      }

      if (prefs.sidebarEndW != null || trimmed) {
        workspaceEl.style.setProperty("--sidebar-end-w", `${effectiveEndW}px`);
      } else {
        workspaceEl.style.removeProperty("--sidebar-end-w");
      }

      startSplitter?.setAttribute("aria-valuenow", String(effectiveStartW));
      endSplitter?.setAttribute("aria-valuenow", String(effectiveEndW));

      if (sidebarStartEl) {
        const sidebarH = sidebarStartEl.getBoundingClientRect().height || 0;
        const desiredRatio = prefs.libPartsRatio ?? DEFAULT_LIB_PARTS_RATIO;
        let appliedRatio = desiredRatio;
        let ratioTrimmed = false;

        if (sidebarH > LIB_PARTS_MIN_PX * 2 + SPLIT_TRACK_W) {
          const minRatio = LIB_PARTS_MIN_PX / sidebarH;
          const maxRatio = (sidebarH - LIB_PARTS_MIN_PX - SPLIT_TRACK_W) / sidebarH;
          const clampedRatio = clamp(desiredRatio, minRatio, maxRatio);
          if (Math.abs(clampedRatio - desiredRatio) > 1e-4) {
            ratioTrimmed = true;
          }
          appliedRatio = clampedRatio;
        } else {
          appliedRatio = clamp(desiredRatio, 0.2, 0.8);
        }

        effectiveLibRatio = appliedRatio;

        if (prefs.libPartsRatio != null || ratioTrimmed) {
          sidebarStartEl.style.setProperty(
            "--lib-parts-ratio",
            `${(appliedRatio * 100).toFixed(2)}%`
          );
        } else {
          sidebarStartEl.style.removeProperty("--lib-parts-ratio");
        }

        libPartsSplitter?.setAttribute("aria-valuenow", String(Math.round(appliedRatio * 100)));
      }

      if (notifyResize) {
        scheduleLayoutResize();
      }
    };

    const bindColumnSplitter = ({ splitter, isStart }) => {
      if (!splitter) return;
      const minW = isStart ? SIDEBAR_START_MIN : SIDEBAR_END_MIN;
      const maxW = isStart ? SIDEBAR_START_MAX : SIDEBAR_END_MAX;
      const getSelfW = () =>
        (isStart ? sidebarStartEl : sidebarEnd)?.getBoundingClientRect().width ||
        (isStart ? effectiveStartW : effectiveEndW);
      const getOtherW = () =>
        (isStart ? sidebarEnd : sidebarStartEl)?.getBoundingClientRect().width ||
        (isStart ? effectiveEndW : effectiveStartW);
      const setPref = (val) => {
        if (isStart) prefs.sidebarStartW = val;
        else prefs.sidebarEndW = val;
      };
      const computeDelta = (dx) => {
        if (isStart) return isRtl() ? -dx : dx;
        return isRtl() ? dx : -dx;
      };

      let dragging = false;
      let startX = 0;
      let initW = 0;

      splitter.addEventListener("pointerdown", (e) => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        if (e.pointerType === "mouse" && e.button !== 0) return;
        e.preventDefault();
        dragging = true;
        startX = e.clientX;
        initW = getSelfW();
        splitter.classList.add("is-dragging");
        document.body.classList.add("is-resizing-col");
        try {
          splitter.setPointerCapture(e.pointerId);
        } catch (_) {}
      });

      splitter.addEventListener("pointermove", (e) => {
        if (!dragging || !DESKTOP_MQ.matches || isFullscreenActive()) return;
        const totalW = workspaceEl.getBoundingClientRect().width || window.innerWidth;
        const otherW = getOtherW();
        const maxAllowed = Math.min(
          maxW,
          Math.max(minW, totalW - otherW - SPLIT_TRACK_W * 2 - MIN_CENTER_W)
        );
        const delta = computeDelta(e.clientX - startX);
        setPref(clamp(Math.round(initW + delta), minW, maxAllowed));
        applyEffectiveLayout(true);
      });

      const endDrag = (e) => {
        if (!dragging) return;
        dragging = false;
        splitter.classList.remove("is-dragging");
        document.body.classList.remove("is-resizing-col");
        try {
          if (e?.pointerId !== undefined) splitter.releasePointerCapture(e.pointerId);
        } catch (_) {}
        writeLayoutSizes(prefs);
      };

      splitter.addEventListener("pointerup", endDrag);
      splitter.addEventListener("pointercancel", endDrag);
      splitter.addEventListener("lostpointercapture", endDrag);

      splitter.addEventListener("dblclick", () => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        setPref(null);
        writeLayoutSizes(prefs);
        applyEffectiveLayout(true);
      });

      splitter.addEventListener("keydown", (e) => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
        e.preventDefault();
        const dx = e.key === "ArrowRight" ? 12 : -12;
        const delta = computeDelta(dx);
        const totalW = workspaceEl.getBoundingClientRect().width || window.innerWidth;
        const curW = getSelfW();
        const otherW = getOtherW();
        const maxAllowed = Math.min(
          maxW,
          Math.max(minW, totalW - otherW - SPLIT_TRACK_W * 2 - MIN_CENTER_W)
        );
        setPref(clamp(Math.round(curW + delta), minW, maxAllowed));
        writeLayoutSizes(prefs);
        applyEffectiveLayout(true);
      });
    };

    bindColumnSplitter({ splitter: startSplitter, isStart: true });
    bindColumnSplitter({ splitter: endSplitter, isStart: false });

    if (libPartsSplitter && sidebarStartEl && libraryPane && partsPane) {
      let draggingLib = false;

      libPartsSplitter.addEventListener("pointerdown", (e) => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        if (e.pointerType === "mouse" && e.button !== 0) return;
        e.preventDefault();
        draggingLib = true;
        libPartsSplitter.classList.add("is-dragging");
        document.body.classList.add("is-resizing-row");
        try {
          libPartsSplitter.setPointerCapture(e.pointerId);
        } catch (_) {}
      });

      libPartsSplitter.addEventListener("pointermove", (e) => {
        if (!draggingLib || !DESKTOP_MQ.matches || isFullscreenActive()) return;
        const startSidebarRect = sidebarStartEl.getBoundingClientRect();
        const sidebarH = startSidebarRect.height || 1;
        const nextLibPx = e.clientY - startSidebarRect.top - SPLIT_TRACK_W / 2;
        const maxLibPx = Math.max(
          LIB_PARTS_MIN_PX,
          sidebarH - LIB_PARTS_MIN_PX - SPLIT_TRACK_W
        );
        prefs.libPartsRatio =
          clamp(nextLibPx, LIB_PARTS_MIN_PX, maxLibPx) / Math.max(1, sidebarH);
        applyEffectiveLayout(true);
      });

      const endLibDrag = (e) => {
        if (!draggingLib) return;
        draggingLib = false;
        libPartsSplitter.classList.remove("is-dragging");
        document.body.classList.remove("is-resizing-row");
        try {
          if (e?.pointerId !== undefined) libPartsSplitter.releasePointerCapture(e.pointerId);
        } catch (_) {}
        writeLayoutSizes(prefs);
      };

      libPartsSplitter.addEventListener("pointerup", endLibDrag);
      libPartsSplitter.addEventListener("pointercancel", endLibDrag);
      libPartsSplitter.addEventListener("lostpointercapture", endLibDrag);

      libPartsSplitter.addEventListener("dblclick", () => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        prefs.libPartsRatio = null;
        writeLayoutSizes(prefs);
        applyEffectiveLayout(true);
      });

      libPartsSplitter.addEventListener("keydown", (e) => {
        if (!DESKTOP_MQ.matches || isFullscreenActive()) return;
        if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return;
        e.preventDefault();
        const delta = e.key === "ArrowUp" ? -0.02 : 0.02;
        const sidebarH = sidebarStartEl.getBoundingClientRect().height || 0;
        const curRatio = prefs.libPartsRatio ?? effectiveLibRatio;
        let nextRatio = curRatio + delta;
        if (sidebarH > LIB_PARTS_MIN_PX * 2 + SPLIT_TRACK_W) {
          const minRatio = LIB_PARTS_MIN_PX / sidebarH;
          const maxRatio = (sidebarH - LIB_PARTS_MIN_PX - SPLIT_TRACK_W) / sidebarH;
          nextRatio = clamp(nextRatio, minRatio, maxRatio);
        } else {
          nextRatio = clamp(nextRatio, 0.2, 0.8);
        }
        prefs.libPartsRatio = nextRatio;
        writeLayoutSizes(prefs);
        applyEffectiveLayout(true);
      });
    }

    let winResizeRaf = 0;
    window.addEventListener("resize", () => {
      if (winResizeRaf) return;
      winResizeRaf = requestAnimationFrame(() => {
        winResizeRaf = 0;
        applyEffectiveLayout(true);
      });
    });

    DESKTOP_MQ.addEventListener("change", () => applyEffectiveLayout(true));

    if (appShellEl && typeof MutationObserver === "function") {
      let wasFs = isFullscreenActive();
      const fsObserver = new MutationObserver(() => {
        const isFs = isFullscreenActive();
        if (isFs !== wasFs) {
          wasFs = isFs;
          if (!isFs) {
            applyEffectiveLayout(true);
          }
        }
      });
      fsObserver.observe(appShellEl, { attributes: true, attributeFilter: ["class"] });
    }

    applyEffectiveLayout(false);
  }

  // ==================== 6. SAVE / EXPORT SPLIT & OVERFLOW MENUS ====================

  const exportMenu = document.getElementById("export-menu");
  const btnExportToggle = document.getElementById("btn-export-menu-toggle");
  const moreMenu = document.getElementById("desktop-more-menu");
  const btnMore = document.getElementById("desktop-more-btn");
  const shortcutsDialog = document.getElementById("shortcuts-dialog");
  const btnShortcutsHelp = document.getElementById("btn-shortcuts-help");

  function setExportMenuOpen(open, restoreFocus = false) {
    if (!exportMenu) return;
    exportMenu.hidden = !open;
    btnExportToggle?.setAttribute("aria-expanded", open ? "true" : "false");
    if (!open && restoreFocus) {
      btnExportToggle?.focus?.();
    }
  }

  function setMoreMenuOpen(open, restoreFocus = false) {
    if (!moreMenu) return;
    moreMenu.hidden = !open;
    btnMore?.setAttribute("aria-expanded", open ? "true" : "false");
    if (!open && restoreFocus) {
      btnMore?.focus?.();
    }
  }

  function isShortcutsOpen() {
    return Boolean(
      shortcutsDialog &&
        (!shortcutsDialog.hidden || shortcutsDialog.classList.contains("open"))
    );
  }

  function openShortcuts(openerEl = null) {
    if (typeof openShortcutsCb === "function") {
      openShortcutsCb(openerEl);
    }
    if (!shortcutsDialog) return;
    const rawOpener =
      openerEl && openerEl !== document.body
        ? openerEl
        : document.activeElement && document.activeElement !== document.body
          ? document.activeElement
          : btnShortcutsHelp;
    shortcutsOpener =
      rawOpener && rawOpener.id === "btn-desktop-shortcuts"
        ? btnMore || btnShortcutsHelp
        : rawOpener;

    setExportMenuOpen(false);
    setMoreMenuOpen(false);

    shortcutsDialog.hidden = false;
    shortcutsDialog.classList.add("open");
    shortcutsDialog.setAttribute("aria-hidden", "false");
    btnShortcutsHelp?.setAttribute("aria-expanded", "true");

    requestAnimationFrame(() => {
      document.getElementById("btn-close-shortcuts")?.focus?.();
    });
  }

  function closeShortcuts() {
    if (!isShortcutsOpen()) return false;
    shortcutsDialog.classList.remove("open");
    shortcutsDialog.hidden = true;
    shortcutsDialog.setAttribute("aria-hidden", "true");
    btnShortcutsHelp?.setAttribute("aria-expanded", "false");

    const targetFocus =
      shortcutsOpener && !shortcutsOpener.hidden && shortcutsOpener.offsetParent !== null
        ? shortcutsOpener
        : btnShortcutsHelp;
    targetFocus?.focus?.();
    return true;
  }

  function syncInstallMenuItem() {
    const pwaBtn = document.getElementById("btn-pwa-install");
    const deskInstall = document.getElementById("btn-desktop-install");
    if (pwaBtn && deskInstall) {
      deskInstall.hidden = Boolean(pwaBtn.hidden);
    }
  }

  function initSaveExportAndOverflow() {
    document.getElementById("btn-topbar-save-main")?.addEventListener("click", () => {
      document.getElementById("btn-save-proj")?.click();
    });

    btnExportToggle?.addEventListener("click", (e) => {
      e.stopPropagation();
      const willOpen = Boolean(exportMenu?.hidden);
      setMoreMenuOpen(false);
      setExportMenuOpen(willOpen);
    });

    exportMenu?.addEventListener("click", (e) => {
      const item = e.target.closest("[data-export-action]");
      if (!item) return;
      const action = item.dataset.exportAction;
      if (action === "zip") {
        setExportMenuOpen(false, true);
        document.getElementById("btn-export-zip")?.click();
      } else if (action === "batch") {
        setExportMenuOpen(false, false);
        document.getElementById("btn-batch-modal")?.click();
      }
    });

    btnMore?.addEventListener("click", (e) => {
      e.stopPropagation();
      const willOpen = Boolean(moreMenu?.hidden);
      setExportMenuOpen(false);
      setMoreMenuOpen(willOpen);
    });

    document.getElementById("btn-desktop-install")?.addEventListener("click", () => {
      setMoreMenuOpen(false);
      document.getElementById("btn-pwa-install")?.click();
    });

    document.getElementById("btn-desktop-shortcuts")?.addEventListener("click", () => {
      setMoreMenuOpen(false);
      openShortcuts(btnMore);
    });

    btnShortcutsHelp?.addEventListener("click", () => {
      if (isShortcutsOpen()) {
        closeShortcuts();
      } else {
        openShortcuts(btnShortcutsHelp);
      }
    });

    document.getElementById("btn-close-shortcuts")?.addEventListener("click", closeShortcuts);
    shortcutsDialog?.addEventListener("click", (e) => {
      if (e.target === shortcutsDialog) closeShortcuts();
    });

    document.addEventListener("pointerdown", (e) => {
      if (exportMenu && !exportMenu.hidden && !e.target.closest("#save-export-split")) {
        setExportMenuOpen(false);
      }
      if (moreMenu && !moreMenu.hidden && !e.target.closest("#desktop-more-wrap")) {
        setMoreMenuOpen(false);
      }
    });

    syncInstallMenuItem();
  }

  // ==================== 7. PARAM SECTIONS & CROSS-TAB SEARCH ====================

  function syncSectionDefaults() {
    if (sidebarEnd?.classList.contains("is-searching")) return;

    document.querySelectorAll(".param-section[data-section-key]").forEach((sec) => {
      const key = sec.dataset.sectionKey;
      if (!key) return;
      let collapsed;
      if (Object.prototype.hasOwnProperty.call(userSections, key)) {
        collapsed = Boolean(userSections[key]);
      } else if (TRACKED_SECTIONS.has(key) && getTrackedSectionState(key).nonDefault) {
        collapsed = false;
      } else {
        collapsed = !CORE_OPEN_SECTIONS.has(key);
      }
      sec.classList.toggle("is-collapsed", collapsed);
      const header = getSectionHeader(sec);
      if (header) {
        header.setAttribute("aria-expanded", collapsed ? "false" : "true");
      }
    });
  }

  function initParamSections() {
    document.querySelectorAll(".param-section[data-section-key]").forEach((sec) => {
      const key = sec.dataset.sectionKey;
      const header = getSectionHeader(sec);
      if (!key || !header) return;

      header.setAttribute("role", "button");
      header.setAttribute("tabindex", "0");

      const toggleSection = (altKey) => {
        if (!DESKTOP_MQ.matches) return;
        if (altKey) {
          const panel = sec.closest(".tab-panel");
          panel?.querySelectorAll(".param-section[data-section-key]").forEach((sib) => {
            const sibKey = sib.dataset.sectionKey;
            const sibHeader = getSectionHeader(sib);
            const isTarget = sib === sec;
            const nextCollapsed = !isTarget;
            sib.classList.toggle("is-collapsed", nextCollapsed);
            if (sibHeader) sibHeader.setAttribute("aria-expanded", isTarget ? "true" : "false");
            if (sibKey) userSections[sibKey] = nextCollapsed;
          });
          writeJsonStorage(LS_SECTIONS, userSections);
          return;
        }

        const nextCollapsed = !sec.classList.contains("is-collapsed");
        sec.classList.toggle("is-collapsed", nextCollapsed);
        header.setAttribute("aria-expanded", nextCollapsed ? "false" : "true");
        userSections[key] = nextCollapsed;
        writeJsonStorage(LS_SECTIONS, userSections);
      };

      header.addEventListener("click", (e) => {
        if (e.target.closest("input, label, button, select, a, textarea")) return;
        toggleSection(e.altKey);
      });

      header.addEventListener("keydown", (e) => {
        if (e.target !== header) return;
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          toggleSection(e.altKey);
        }
      });
    });

    syncSectionDefaults();
  }

  const paramSearchInput = document.getElementById("param-search");
  const paramSearchClear = document.getElementById("btn-param-search-clear");

  function getSearchEmptyEl() {
    let emptyEl = document.getElementById("param-search-empty");
    if (!emptyEl) {
      const scrollHost = sidebarEnd?.querySelector(".param-scroll");
      if (scrollHost) {
        emptyEl = document.createElement("div");
        emptyEl.id = "param-search-empty";
        emptyEl.className = "param-search-empty";
        emptyEl.hidden = true;
        scrollHost.appendChild(emptyEl);
      }
    }
    return emptyEl;
  }

  function rowMatchesQuery(el, q) {
    if (!el) return false;
    if (el.textContent.toLowerCase().includes(q)) return true;
    const i18nAttr = el.getAttribute("data-i18n");
    if (i18nAttr && i18nAttr.toLowerCase().includes(q)) return true;
    if (el.id && el.id.toLowerCase().includes(q)) return true;

    const i18nNodes = el.querySelectorAll("[data-i18n]");
    for (const node of i18nNodes) {
      if ((node.getAttribute("data-i18n") || "").toLowerCase().includes(q)) return true;
    }
    const idNodes = el.querySelectorAll("[id]");
    for (const node of idNodes) {
      if ((node.id || "").toLowerCase().includes(q)) return true;
    }
    return false;
  }

  function getSearchableRows(sec) {
    return Array.from(
      sec.querySelectorAll(
        ".param-row, :scope > .param-inline-check, :scope > .param-note, .footprint-preset-row, .footprint-custom-row, .footprint-auto-row, .faction-team-chips, .palette-select-row, .palette-extract-row, .palette-save-row, .export-actions-stack"
      )
    );
  }

  function restorePriorSearchState() {
    if (!preSearchState) return;
    const { activeTab, collapsedMap } = preSearchState;
    preSearchState = null;

    for (const [sec, wasCollapsed] of collapsedMap.entries()) {
      sec.classList.toggle("is-collapsed", wasCollapsed);
      const header = getSectionHeader(sec);
      if (header) header.setAttribute("aria-expanded", wasCollapsed ? "false" : "true");
    }

    if (activeTab) {
      document.querySelectorAll("#param-tabs .param-tab").forEach((b) => {
        b.classList.toggle("active", b.dataset.paramTab === activeTab);
      });
      document.querySelectorAll(".tab-panel").forEach((p) => {
        p.classList.toggle("active", p.id === `tab-${activeTab}`);
      });
    }
  }

  function refreshSearch() {
    if (!paramSearchInput || !sidebarEnd) return;
    const q = paramSearchInput.value.trim().toLowerCase();
    const emptyEl = getSearchEmptyEl();

    if (!q) {
      if (paramSearchClear) paramSearchClear.hidden = true;
      sidebarEnd.classList.remove("is-searching");
      sidebarEnd.querySelectorAll(".search-hidden").forEach((el) => {
        el.classList.remove("search-hidden");
      });
      if (emptyEl) emptyEl.hidden = true;
      restorePriorSearchState();
      return;
    }

    if (!sidebarEnd.classList.contains("is-searching")) {
      const activeTab =
        document.querySelector("#param-tabs .param-tab.active")?.dataset.paramTab || "geometry";
      const collapsedMap = new Map();
      sidebarEnd.querySelectorAll(".param-section").forEach((sec) => {
        collapsedMap.set(sec, sec.classList.contains("is-collapsed"));
      });
      preSearchState = { activeTab, collapsedMap };
      sidebarEnd.classList.add("is-searching");
    }

    if (paramSearchClear) paramSearchClear.hidden = false;

    let totalMatches = 0;
    sidebarEnd.querySelectorAll(".tab-panel .param-section").forEach((sec) => {
      const header = getSectionHeader(sec);
      const headerMatches = header ? rowMatchesQuery(header, q) : false;
      const rows = getSearchableRows(sec);

      let anyRowMatch = false;
      for (const row of rows) {
        const hit = headerMatches || rowMatchesQuery(row, q);
        row.classList.toggle("search-hidden", !hit);
        if (hit) anyRowMatch = true;
      }

      const sectionVisible = headerMatches || anyRowMatch;
      sec.classList.toggle("search-hidden", !sectionVisible);
      if (sectionVisible) {
        sec.classList.remove("is-collapsed");
        totalMatches++;
      }
    });

    if (emptyEl) {
      emptyEl.textContent = t("param_search_empty");
      emptyEl.hidden = totalMatches > 0;
    }
  }

  function initParamSearch() {
    paramSearchInput?.addEventListener("input", refreshSearch);
    paramSearchClear?.addEventListener("click", () => {
      if (!paramSearchInput) return;
      paramSearchInput.value = "";
      refreshSearch();
      paramSearchInput.focus();
    });
  }

  // ==================== 8. THEME PERSISTENCE & COMMAND PALETTE (v1.7.0) ====================

  const themeToggleBtn = document.getElementById("btn-theme-toggle");
  const themeLabelEl = document.getElementById("utb-theme-label");
  const cmdkDialog = document.getElementById("command-palette-dialog");
  const cmdkInput = document.getElementById("cmdk-input");
  const cmdkList = document.getElementById("cmdk-list");
  const cmdkCloseBtn = document.getElementById("cmdk-close");
  const cmdkOpenBtn = document.getElementById("btn-open-cmdk");

  let cmdkOpener = null;
  let cmdkItems = [];
  let cmdkActiveIdx = 0;

  function normalizeTheme(theme) {
    return theme === "high-contrast" ? "high-contrast" : "dark";
  }

  function getTheme() {
    try {
      const stored = localStorage.getItem(LS_THEME);
      if (stored === "high-contrast" || stored === "dark") return stored;
    } catch (_) {}
    return normalizeTheme(document.documentElement.dataset.theme);
  }

  function syncThemeButton() {
    const active = normalizeTheme(document.documentElement.dataset.theme || getTheme());
    const isHc = active === "high-contrast";
    if (themeToggleBtn) {
      themeToggleBtn.setAttribute("aria-pressed", isHc ? "true" : "false");
    }
    if (themeLabelEl) {
      const key = isHc ? "utb_theme_hc" : "utb_theme_dark";
      themeLabelEl.dataset.i18n = key;
      themeLabelEl.textContent = t(key);
    }
  }

  function setTheme(theme) {
    const next = normalizeTheme(theme);
    document.documentElement.dataset.theme = next;
    try {
      localStorage.setItem(LS_THEME, next);
    } catch (_) {}
    syncThemeButton();
    return next;
  }

  function initTheme() {
    let initial = "dark";
    try {
      const saved = localStorage.getItem(LS_THEME);
      if (saved === "high-contrast" || saved === "dark") initial = saved;
    } catch (_) {}
    setTheme(initial);
    themeToggleBtn?.addEventListener("click", () => {
      setTheme(getTheme() === "high-contrast" ? "dark" : "high-contrast");
    });
    window.addEventListener("voxelstack:langchange", () => syncThemeButton());
  }

  function isCommandPaletteOpen() {
    return Boolean(cmdkDialog && !cmdkDialog.hidden);
  }

  function focusTrackBSection(selectors) {
    const nav = window.__voxelStudioNav;
    nav?.switchWorkspace?.("maps");
    requestAnimationFrame(() => {
      for (const sel of selectors) {
        const el = document.querySelector(sel);
        if (el) {
          el.scrollIntoView?.({ behavior: "smooth", block: "center" });
          el.focus?.({ preventScroll: true });
          break;
        }
      }
    });
  }

  function buildCommandItems() {
    const nav = window.__voxelStudioNav || {};
    const items = [];

    const add = (id, group, label, meta, searchExtra, run) => {
      items.push({ id, group, label, meta, search: `${label} ${meta} ${group} ${searchExtra || ""}`.toLowerCase(), run });
    };

    const gWs = t("cmdk_grp_workspaces");
    add("ws-asset", gWs, t("ws_asset"), "Asset", "asset studio viewport sprite 3d 4view استوديو الأصول", () => nav.switchWorkspace?.("asset"));
    add("ws-csg", gWs, t("ws_csg"), "CSG/PLY", "csg ply forge look-round aesthetic_qa مسبك", () => nav.switchWorkspace?.("csg"));
    add("ws-maps", gWs, t("ws_maps"), "Track B", "world maps roster terrain track b العالم خرائط", () => nav.switchWorkspace?.("maps"));
    add("ws-export", gWs, t("ws_export"), "Export/QA", "universal export aseprite html tileset presenter التصدير الشامل", () => nav.switchWorkspace?.("export"));

    const gRender = t("cmdk_grp_render");
    add("path-a", gRender, t("cmdk_cmd_path_a"), "Path A", "path a classic 2d z-stack", () => nav.setPathMode?.("path_a"));
    add("path-b", gRender, t("cmdk_cmd_path_b"), "Path B", "path b webgl2 hybrid gl", () => nav.setPathMode?.("path_b"));

    const gVm = t("cmdk_grp_viewmode");
    add("vm-final", gVm, t("cmdk_cmd_vm_final"), "final", "viewmode final lit نهائي", () => nav.setViewMode?.("final"));
    add("vm-stack", gVm, t("cmdk_cmd_vm_sprite_stack"), "sprite_stack", "viewmode sprite stack slices تكديس", () => nav.setViewMode?.("sprite_stack"));
    add("vm-norm", gVm, t("cmdk_cmd_vm_normals"), "normals", "viewmode normals normal نورمال", () => nav.setViewMode?.("normals"));
    add("vm-ao", gVm, t("cmdk_cmd_vm_volume_ao"), "volume_ao", "viewmode volume ao occlusion حجمي", () => nav.setViewMode?.("volume_ao"));
    add("vm-wipe", gVm, t("cmdk_cmd_vm_wipe"), "wipe", "viewmode wipe compare مسح", () => nav.setViewMode?.("wipe"));

    const gPres = t("cmdk_grp_presenter");
    add("pres-nearest", gPres, `${t("utb_presenter")}: ${t("utb_pres_nearest")}`, "Nearest", "presenter nearest pixel أقرب جار", () => nav.setPresenterMode?.("nearest"));
    add("pres-sb", gPres, `${t("utb_presenter")}: ${t("utb_pres_sharp_bilinear")}`, "Sharp-Bilinear", "presenter sharp bilinear", () => nav.setPresenterMode?.("sharp-bilinear"));
    add("pres-int", gPres, `${t("utb_presenter")}: ${t("utb_pres_integer")}`, "Integer", "presenter integer scale عددي", () => nav.setPresenterMode?.("integer"));
    add("pres-crt", gPres, `${t("utb_presenter")}: ${t("utb_pres_crt_subtle")}`, "CRT Subtle", "presenter crt subtle scanline", () => nav.setPresenterMode?.("crt-subtle"));

    const gTools = t("cmdk_grp_tools");
    add("tool-tactical", gTools, t("cmdk_cmd_tactical_lab"), "Track B", "tactical lab searchlight sonic laser burrow jumpjet vpl مختبر التكتيك", () =>
      focusTrackBSection(["#v153-trackb-tactical-lab", "#v153-tactical-lab", "#v153-panel-maps .v153-card"])
    );
    add("tool-forensics", gTools, t("cmdk_cmd_forensics"), "Forensics", "lockstep forensics diff sim-probe hash divergence تزامن", () =>
      focusTrackBSection(["#v153-forensics-panel", "#v153-lockstep-forensics", "#v153-btn-sim-probe"])
    );

    const gAct = t("cmdk_grp_actions");
    add("act-bake", gAct, t("btn_bake"), "Ctrl+Enter", "bake 1.0 production خبز", () => document.getElementById("btn-bake")?.click());
    add("act-save", gAct, t("btn_save_proj"), "Ctrl+S", "save project ssproj حفظ", () => document.getElementById("btn-save-proj")?.click());
    add("act-zip", gAct, t("btn_export_zip"), "ZIP", "export zip bundle تصدير", () => document.getElementById("btn-export-zip")?.click());
    add("act-lang", gAct, t("cmdk_cmd_toggle_lang"), getLang() === "ar" ? "AR→EN" : "EN→AR", "language arabic english لغة عربي انجليزي", () => {
      document.getElementById(getLang() === "ar" ? "lang-en" : "lang-ar")?.click();
    });
    add("act-theme", gAct, t("cmdk_cmd_toggle_theme"), getTheme() === "high-contrast" ? "HC→Dark" : "Dark→HC", "theme dark high contrast مظهر داكن تباين", () => {
      setTheme(getTheme() === "high-contrast" ? "dark" : "high-contrast");
    });
    add("act-keys", gAct, t("cmdk_cmd_shortcuts"), "?", "keyboard shortcuts help اختصارات", () => openShortcuts(cmdkOpener));

    const assets = typeof nav.getAssets === "function" ? nav.getAssets() : [];
    const gAssets = t("cmdk_grp_assets");
    for (const a of assets || []) {
      if (!a?.asset_id) continue;
      const display = (getLang() === "en" ? a.name_en || a.name : a.name_ar || a.name) || a.asset_id;
      add(`asset-${a.asset_id}`, gAssets, display, a.asset_id, `${a.name || ""} ${a.name_ar || ""} ${a.name_en || ""} ${a.category || ""} ${a.faction || ""}`, () => {
        nav.selectAssetById?.(a.asset_id);
      });
    }

    return items;
  }

  function renderCommandList(query = "") {
    if (!cmdkList) return;
    const q = String(query || "").trim().toLowerCase();
    const terms = q ? q.split(/\s+/).filter(Boolean) : [];
    const all = buildCommandItems();
    cmdkItems = terms.length ? all.filter((it) => terms.every((tm) => it.search.includes(tm))) : all;

    cmdkList.textContent = "";
    if (cmdkItems.length === 0) {
      const empty = document.createElement("div");
      empty.className = "cmdk-empty";
      empty.textContent = t("cmdk_empty");
      cmdkList.appendChild(empty);
      cmdkActiveIdx = -1;
      cmdkInput?.removeAttribute("aria-activedescendant");
      return;
    }

    cmdkActiveIdx = clamp(cmdkActiveIdx, 0, cmdkItems.length - 1);
    let lastGroup = "";
    cmdkItems.forEach((it, idx) => {
      if (it.group !== lastGroup) {
        lastGroup = it.group;
        const gEl = document.createElement("div");
        gEl.className = "cmdk-group-lbl";
        gEl.textContent = it.group;
        cmdkList.appendChild(gEl);
      }
      const btn = document.createElement("button");
      btn.type = "button";
      btn.id = `cmdk-opt-${idx}`;
      btn.className = `cmdk-item${idx === cmdkActiveIdx ? " is-active" : ""}`;
      btn.setAttribute("role", "option");
      btn.setAttribute("aria-selected", idx === cmdkActiveIdx ? "true" : "false");

      const lbl = document.createElement("span");
      lbl.className = "cmdk-item-label";
      lbl.textContent = it.label;

      const meta = document.createElement("span");
      meta.className = "cmdk-item-meta";
      meta.textContent = it.meta;

      btn.appendChild(lbl);
      btn.appendChild(meta);

      btn.addEventListener("pointerenter", () => {
        setActiveCmdkIndex(idx, false);
      });
      btn.addEventListener("click", () => {
        executeCmdkIndex(idx);
      });
      cmdkList.appendChild(btn);
    });
    cmdkInput?.setAttribute("aria-activedescendant", `cmdk-opt-${cmdkActiveIdx}`);
  }

  function setActiveCmdkIndex(nextIdx, scroll = true) {
    if (!cmdkItems.length) return;
    cmdkActiveIdx = ((nextIdx % cmdkItems.length) + cmdkItems.length) % cmdkItems.length;
    cmdkList?.querySelectorAll(".cmdk-item").forEach((el, idx) => {
      const active = idx === cmdkActiveIdx;
      el.classList.toggle("is-active", active);
      el.setAttribute("aria-selected", active ? "true" : "false");
      if (active && scroll) {
        el.scrollIntoView?.({ block: "nearest" });
      }
    });
    cmdkInput?.setAttribute("aria-activedescendant", `cmdk-opt-${cmdkActiveIdx}`);
  }

  function executeCmdkIndex(idx) {
    const item = cmdkItems[idx];
    if (!item) return;
    closeCommandPalette({ restoreFocus: false });
    try {
      item.run?.();
    } catch (err) {
      console.error("Command palette action failed:", err);
    }
  }

  function openCommandPalette(openerEl = null) {
    if (!cmdkDialog) return;
    if (!isCommandPaletteOpen()) {
      cmdkOpener =
        openerEl && openerEl !== document.body
          ? openerEl
          : document.activeElement && document.activeElement !== document.body
            ? document.activeElement
            : cmdkOpenBtn;
    }
    setExportMenuOpen(false);
    setMoreMenuOpen(false);
    cmdkDialog.hidden = false;
    cmdkActiveIdx = 0;
    if (cmdkInput) {
      cmdkInput.value = "";
      cmdkInput.setAttribute("aria-expanded", "true");
    }
    renderCommandList("");
    requestAnimationFrame(() => cmdkInput?.focus?.());
  }

  function closeCommandPalette({ restoreFocus = true } = {}) {
    if (!isCommandPaletteOpen()) return false;
    cmdkDialog.hidden = true;
    cmdkInput?.setAttribute("aria-expanded", "false");
    if (restoreFocus) {
      const target = cmdkOpener && cmdkOpener.isConnected ? cmdkOpener : cmdkOpenBtn;
      target?.focus?.();
    }
    return true;
  }

  function initCommandPalette() {
    cmdkOpenBtn?.addEventListener("click", () => openCommandPalette(cmdkOpenBtn));
    cmdkCloseBtn?.addEventListener("click", () => closeCommandPalette({ restoreFocus: true }));
    cmdkDialog?.addEventListener("click", (e) => {
      if (e.target === cmdkDialog) closeCommandPalette({ restoreFocus: true });
    });

    cmdkInput?.addEventListener("input", () => {
      cmdkActiveIdx = 0;
      renderCommandList(cmdkInput.value);
    });

    cmdkInput?.addEventListener("keydown", (e) => {
      if (e.key === "ArrowDown") {
        e.preventDefault();
        setActiveCmdkIndex(cmdkActiveIdx + 1, true);
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        setActiveCmdkIndex(cmdkActiveIdx - 1, true);
      } else if (e.key === "Enter") {
        e.preventDefault();
        executeCmdkIndex(cmdkActiveIdx);
      }
    });

    // Highest priority capture handler for Ctrl+K/Cmd+K and Escape over Command Palette
    document.addEventListener(
      "keydown",
      (e) => {
        const mod = e.ctrlKey || e.metaKey;
        if (mod && !e.altKey && String(e.key || "").toLowerCase() === "k") {
          e.preventDefault();
          e.stopImmediatePropagation();
          if (isCommandPaletteOpen()) closeCommandPalette({ restoreFocus: true });
          else openCommandPalette(document.activeElement);
          return;
        }
        if (e.key === "Escape" && isCommandPaletteOpen()) {
          e.preventDefault();
          e.stopImmediatePropagation();
          closeCommandPalette({ restoreFocus: true });
        }
      },
      true
    );
  }

  // ==================== 9. CONTEXTUAL SHORTCUTS & ESC STACK ====================

  function closeTopLayer() {
    if (closeCommandPalette({ restoreFocus: true })) {
      return true;
    }
    if (inspector?.cancelActiveShape?.()) {
      return true;
    }
    if (closeShortcuts()) {
      return true;
    }
    if (exportMenu && !exportMenu.hidden) {
      setExportMenuOpen(false, true);
      return true;
    }
    if (moreMenu && !moreMenu.hidden) {
      setMoreMenuOpen(false, true);
      return true;
    }
    if (paramSearchInput && paramSearchInput.value.trim() !== "") {
      paramSearchInput.value = "";
      refreshSearch();
      return true;
    }

    const openUnpinned = [];
    for (const id of ["shading", "overlays"]) {
      const entry = panelMap[id];
      if (!entry?.panel || entry.panel.hidden) continue;
      const ariaPinned = entry.pin?.getAttribute("aria-pressed") === "true";
      if (!ariaPinned && !isPanelPinned(id)) {
        openUnpinned.push(id);
      }
    }

    if (openUnpinned.length > 0) {
      for (const id of openUnpinned) {
        setPanelOpen(id, false);
      }
      syncInsets();
      const focusTarget =
        lastPanelOpener && openUnpinned.some((id) => panelMap[id].toggle === lastPanelOpener)
          ? lastPanelOpener
          : panelMap[openUnpinned[0]]?.toggle;
      focusTarget?.focus?.();
      return true;
    }

    if (typeof onExitFullStageView === "function" && onExitFullStageView()) {
      return true;
    }

    return false;
  }

  function adjustActiveBrush(delta) {
    const activeTool =
      document.querySelector("#insp-tool-modes .seg-btn.active")?.dataset.toolMode ||
      inspector?.toolMode ||
      "";
    const inpId = activeTool === "emissive_team" ? "et-brush-size" : "cav-brush-size";
    const inp = document.getElementById(inpId);
    if (!inp) return;
    const min = Number(inp.min || 1);
    const max = Number(inp.max || 20);
    const next = clamp(Math.round(Number(inp.value || 5) + delta), min, max);
    if (next === Number(inp.value)) return;
    inp.value = String(next);
    inp.dispatchEvent(new Event("input", { bubbles: true }));
  }

  function initShortcuts() {
    if (vpPane) {
      vpPane.addEventListener("pointerenter", () => {
        hoveredPane = "viewport";
      });
      vpPane.addEventListener("pointermove", () => {
        hoveredPane = "viewport";
      });
      vpPane.addEventListener("pointerleave", () => {
        if (hoveredPane === "viewport") hoveredPane = null;
      });
    }

    if (inspPane) {
      inspPane.addEventListener("pointerenter", () => {
        hoveredPane = "inspector";
      });
      inspPane.addEventListener("pointermove", () => {
        hoveredPane = "inspector";
      });
      inspPane.addEventListener("pointerleave", () => {
        if (hoveredPane === "inspector") hoveredPane = null;
      });
    }

    document.getElementById("viewport-canvas")?.addEventListener("pointerdown", () => {
      const active = document.activeElement;
      if (active && vpPane?.contains(active) && active.matches("button, a, [role='button']")) {
        active.blur();
      }
    });

    document.addEventListener("keydown", (e) => {
      const mod = e.ctrlKey || e.metaKey;

      if (mod && !e.altKey) {
        const keyLower = String(e.key || "").toLowerCase();
        if (keyLower === "s") {
          e.preventDefault();
          document.getElementById("btn-save-proj")?.click();
          return;
        }
        if (e.key === "Enter") {
          e.preventDefault();
          document.getElementById("btn-bake")?.click();
          return;
        }
        return;
      }

      if (e.altKey) return;

      if (e.key === "Escape") {
        if (e.defaultPrevented) return;
        const otherOpenModal = document.querySelector(
          ".modal-backdrop.open:not(#shortcuts-dialog)"
        );
        if (otherOpenModal) return;
        if (closeTopLayer()) {
          e.preventDefault();
        }
        return;
      }

      const active = document.activeElement;
      if (
        active &&
        active.matches("input, textarea, select, [contenteditable='true'], [role='separator']")
      ) {
        return;
      }

      if (document.querySelector(".modal-backdrop.open:not(#shortcuts-dialog)")) {
        return;
      }

      if (e.key === "?" || (e.key === "/" && e.shiftKey)) {
        e.preventDefault();
        if (isShortcutsOpen()) closeShortcuts();
        else openShortcuts(active || btnShortcutsHelp);
        return;
      }

      if (isShortcutsOpen()) return;

      if (e.key === "1") {
        setStageMode?.("split");
        return;
      }
      if (e.key === "2") {
        setStageMode?.("3d");
        return;
      }
      if (e.key === "3") {
        setStageMode?.("4view");
        return;
      }

      if (e.key === "Home") {
        e.preventDefault();
        viewport?.resetCamera?.();
        return;
      }

      if (e.key === "[") {
        adjustActiveBrush(-1);
        return;
      }
      if (e.key === "]") {
        adjustActiveBrush(1);
        return;
      }

      const keyLower = String(e.key || "").toLowerCase();
      if (keyLower === "f") {
        e.preventDefault();
        if (hoveredPane === "inspector") {
          inspector?.resetZoom?.(inspector?.getHoveredViewName?.() || null);
        } else {
          viewport?.fitToView?.();
        }
        return;
      }

      if (e.code === "Space" || e.key === " ") {
        if (active && active.matches("button, a, [role='button']")) {
          if (active.matches(":focus-visible") || !vpPane?.contains(active)) {
            return;
          }
        }
        if (hoveredPane === "inspector") {
          return;
        }
        if (hoveredPane === "viewport") {
          if (
            active &&
            vpPane?.contains(active) &&
            active.matches("button, a, [role='button']") &&
            !active.matches(":focus-visible")
          ) {
            active.blur();
          }
          e.preventDefault();
          timelinePlayBtn?.click();
        }
      }
    });
  }

  // ==================== BOOTSTRAP ====================

  initTheme();
  initCommandPalette();
  initViewportPanels();
  initDisplayPrefs();
  initPlaybackBar();
  initStageSplitter();
  initWorkspaceSplitters();
  initSaveExportAndOverflow();
  initParamSections();
  initParamSearch();
  initBadgeObservers();
  initShortcuts();
  refreshBadges();

  return {
    refreshBadges,
    syncSectionDefaults,
    syncPlayback,
    syncInstallMenuItem,
    syncInsets,
    applyDisplayPrefs,
    closeTopLayer,
    openShortcuts,
    refreshSearch,
    getTheme,
    setTheme,
    syncThemeButton,
    openCommandPalette,
    closeCommandPalette
  };
}
