/**
 * VoxelStack Studio v2.5 — Main Studio Application Controller
 *
 * SINGLE SOURCE OF TRUTH:
 * The entire UI reflects ONE `.ssproj` v2 project state object:
 *   { version: 2, asset_id, source_path, pipeline_preset, asset_overrides }
 * Plus Unified Layer Assembly, Structural-Sharing Undo/Redo, and Sculta 3D GLB support.
 */

import { applyI18nToContainer, getLang, setLang, t } from "./i18n.js?v=286";
import { SpriteStackViewport } from "./viewer3d.js?v=286";
import { FourViewInspector } from "./editor4view.js?v=286";
import { initFootprintControls, syncFootprintControls } from "./footprint_module.js?v=286";
import {
  renderLayerKitbashControls,
  fetchKitbashItems,
  renderKitbashList,
  stampKitbashItem
} from "./kitbash_module.js?v=286";
import {
  fetchPalettesLibrary,
  initPaletteControls,
  syncPaletteControls
} from "./palette_module.js?v=286";
import { initDesktopUx } from "./desktop_ux_module.js?v=286";
import { createAtlasInspectorController } from "./atlas_inspector.js?v=286";
import { createSliceEditorController } from "./slice_editor.js?v=286";
import { VoxelPathBStudioController } from "./viewer3d_gl.js?v=286";
import { MaterialBrushController } from "./material_module.js?v=286";
import { safeAssetUrl } from "./modules/api_client.js?v=286";
import { initCsgRefTab } from "./modules/tab_csg_ref.js?v=286";
import { initMapRosterTab } from "./modules/tab_map_roster.js?v=286";
import { initUniversalExportTab } from "./modules/tab_universal_export.js?v=286";

let pathBViewport = null;
let materialBrushCtrl = null;
let studioWorkspaceCtrl = null;

const telemetryState = {
  pathA: { drawCalls: null, pixelScale: null },
  pathB: { drawCalls: null, shadowSB: null, artRes: null, pixelScale: null, presenterMode: null, viewMode: null },
  trackB: { drawCalls: null, vramBytes: null, vramCapBytes: 262144, pixelScale: null },
  roster: { shadowSB: null, shadowCapSB: 16 },
  activeSource: "path_a",
  activePresenterMode: "nearest",
  activeViewMode: "final",
  activePixelScale: 2
};

function normalizePresenterMode(mode) {
  const m = String(mode || "").trim().toLowerCase().replace(/[\s_]+/g, "-");
  if (m === "sharp-bilinear" || m === "sharp" || m === "bilinear") return "sharp-bilinear";
  if (m === "integer" || m === "int") return "integer";
  if (m === "crt-subtle" || m === "crt") return "crt-subtle";
  return "nearest";
}

function formatPresenterModeLabel(mode) {
  const norm = normalizePresenterMode(mode);
  const keyMap = {
    "nearest": "utb_pres_nearest",
    "sharp-bilinear": "utb_pres_sharp_bilinear",
    "integer": "utb_pres_integer",
    "crt-subtle": "utb_pres_crt_subtle"
  };
  return t(keyMap[norm] || "utb_pres_nearest");
}

function renderUnifiedTelemetry() {
  const dcEl = document.getElementById("utb-dc");
  const vramEl = document.getElementById("utb-vram");
  const vramBarEl = document.getElementById("utb-vram-bar");
  const vramPillEl = vramEl?.closest(".utb-pill");
  const sbEl = document.getElementById("utb-shadow-sb");
  const sbPillEl = sbEl?.closest(".utb-pill");
  const presEl = document.getElementById("utb-presenter");

  const activeWs = state.activeWorkspace || "asset";
  let dcVal = null;
  if (activeWs === "maps" && telemetryState.trackB.drawCalls != null) {
    dcVal = telemetryState.trackB.drawCalls;
  } else if (telemetryState.activeSource === "path_b" && telemetryState.pathB.drawCalls != null) {
    dcVal = telemetryState.pathB.drawCalls;
  } else if (telemetryState.activeSource === "track_b" && telemetryState.trackB.drawCalls != null) {
    dcVal = telemetryState.trackB.drawCalls;
  } else {
    dcVal = telemetryState.pathA.drawCalls ?? telemetryState.pathB.drawCalls ?? telemetryState.trackB.drawCalls;
  }
  if (dcEl) {
    dcEl.textContent = dcVal != null && Number.isFinite(Number(dcVal)) ? Number(dcVal).toLocaleString("en-US") : "—";
  }

  const vramBytes = Math.max(0, Number(telemetryState.trackB.vramBytes ?? 0) || 0);
  const vramCap = Math.max(1, Number(telemetryState.trackB.vramCapBytes ?? 262144) || 262144);
  const vramPct = Math.min(100, (vramBytes / vramCap) * 100);
  if (vramEl) {
    vramEl.textContent = `${Math.round(vramBytes).toLocaleString("en-US")} / ${Math.round(vramCap).toLocaleString("en-US")} B`;
  }
  if (vramBarEl) {
    vramBarEl.style.width = `${vramPct.toFixed(1)}%`;
    vramBarEl.classList.toggle("is-over", vramBytes > vramCap);
    vramBarEl.classList.toggle("is-warn", vramBytes <= vramCap && vramPct >= 80);
  }
  if (vramPillEl) {
    vramPillEl.classList.toggle("is-over", vramBytes > vramCap);
    vramPillEl.classList.toggle("is-warn", vramBytes <= vramCap && vramPct >= 80);
  }

  const sbVal = telemetryState.roster.shadowSB ?? telemetryState.pathB.shadowSB ?? 0;
  const sbCap = Math.max(1, Number(telemetryState.roster.shadowCapSB ?? 16) || 16);
  const sbNum = Math.max(0, Number(sbVal) || 0);
  if (sbEl) {
    sbEl.textContent = `${Math.round(sbNum).toLocaleString("en-US")} / ${Math.round(sbCap).toLocaleString("en-US")} SB`;
  }
  if (sbPillEl) {
    sbPillEl.classList.toggle("is-over", sbNum > sbCap);
    sbPillEl.classList.toggle("is-warn", sbNum <= sbCap && sbNum / sbCap >= 0.8);
  }

  const scaleVal =
    (activeWs === "maps" && telemetryState.trackB.pixelScale != null ? telemetryState.trackB.pixelScale : null) ??
    (telemetryState.activeSource === "path_b" && telemetryState.pathB.pixelScale != null ? telemetryState.pathB.pixelScale : null) ??
    telemetryState.activePixelScale ??
    telemetryState.pathA.pixelScale ??
    2;
  const scaleNum = Number(scaleVal);
  const scaleStr = Number.isFinite(scaleNum) && scaleNum > 0
    ? (Number.isInteger(scaleNum) ? `${scaleNum}×` : `${scaleNum.toFixed(1)}×`)
    : "—";
  if (presEl) {
    presEl.textContent = `${scaleStr} · ${formatPresenterModeLabel(telemetryState.activePresenterMode)}`;
  }
}

function mergeTelemetry(detail) {
  if (!detail || typeof detail !== "object") return;
  const src = String(detail.source || "");
  if (src === "path_a") {
    telemetryState.activeSource = "path_a";
    if (detail.drawCalls != null && Number.isFinite(Number(detail.drawCalls))) telemetryState.pathA.drawCalls = Number(detail.drawCalls);
    if (detail.pixelScale != null && Number.isFinite(Number(detail.pixelScale))) {
      telemetryState.pathA.pixelScale = Number(detail.pixelScale);
      telemetryState.activePixelScale = Number(detail.pixelScale);
    }
  } else if (src === "path_b") {
    telemetryState.activeSource = "path_b";
    if (detail.drawCalls != null && Number.isFinite(Number(detail.drawCalls))) telemetryState.pathB.drawCalls = Number(detail.drawCalls);
    if (detail.shadowSB != null && Number.isFinite(Number(detail.shadowSB))) telemetryState.pathB.shadowSB = Number(detail.shadowSB);
    if (Array.isArray(detail.artRes)) telemetryState.pathB.artRes = detail.artRes;
    if (detail.pixelScale != null && Number.isFinite(Number(detail.pixelScale))) {
      telemetryState.pathB.pixelScale = Number(detail.pixelScale);
      telemetryState.activePixelScale = Number(detail.pixelScale);
    }
    if (detail.presenterMode) telemetryState.activePresenterMode = normalizePresenterMode(detail.presenterMode);
    if (detail.viewMode) telemetryState.activeViewMode = String(detail.viewMode);
  } else if (src === "track_b") {
    telemetryState.activeSource = "track_b";
    if (detail.drawCalls != null && Number.isFinite(Number(detail.drawCalls))) telemetryState.trackB.drawCalls = Number(detail.drawCalls);
    if (detail.vramBytes != null && Number.isFinite(Number(detail.vramBytes))) telemetryState.trackB.vramBytes = Number(detail.vramBytes);
    if (detail.vramCapBytes != null && Number.isFinite(Number(detail.vramCapBytes))) telemetryState.trackB.vramCapBytes = Number(detail.vramCapBytes);
    if (detail.pixelScale != null && Number.isFinite(Number(detail.pixelScale))) {
      telemetryState.trackB.pixelScale = Number(detail.pixelScale);
    }
  } else if (src === "roster") {
    if (detail.shadowSB != null && Number.isFinite(Number(detail.shadowSB))) telemetryState.roster.shadowSB = Number(detail.shadowSB);
    if (detail.shadowCapSB != null && Number.isFinite(Number(detail.shadowCapSB))) telemetryState.roster.shadowCapSB = Number(detail.shadowCapSB);
  } else {
    if (detail.vramBytes != null && Number.isFinite(Number(detail.vramBytes))) telemetryState.trackB.vramBytes = Number(detail.vramBytes);
    if (detail.vramCapBytes != null && Number.isFinite(Number(detail.vramCapBytes))) telemetryState.trackB.vramCapBytes = Number(detail.vramCapBytes);
    if (detail.shadowSB != null && Number.isFinite(Number(detail.shadowSB))) telemetryState.roster.shadowSB = Number(detail.shadowSB);
    if (detail.shadowCapSB != null && Number.isFinite(Number(detail.shadowCapSB))) telemetryState.roster.shadowCapSB = Number(detail.shadowCapSB);
    if (detail.presenterMode) telemetryState.activePresenterMode = normalizePresenterMode(detail.presenterMode);
    if (detail.viewMode) telemetryState.activeViewMode = String(detail.viewMode);
    if (detail.pixelScale != null && Number.isFinite(Number(detail.pixelScale))) telemetryState.activePixelScale = Number(detail.pixelScale);
  }
  renderUnifiedTelemetry();
}

function setLivePresenterMode(mode) {
  const norm = normalizePresenterMode(mode);
  telemetryState.activePresenterMode = norm;
  state.livePresenterMode = norm;
  pathBViewport?.setPresenterMode?.(norm);
  renderUnifiedTelemetry();
  return norm;
}

async function setPathMode(mode) {
  const next = mode === "path_b" ? "path_b" : "path_a";
  state.renderPath = next;
  document.querySelectorAll("#vp-render-path [data-render-path]").forEach((b) =>
    b.classList.toggle("active", b.getAttribute("data-render-path") === next)
  );
  await pathBViewport?.setActive?.(next === "path_b");
  telemetryState.activeSource = next;
  renderUnifiedTelemetry();
}

function setViewMode(mode) {
  const norm = String(mode || "final").trim().toLowerCase();
  telemetryState.activeViewMode = norm;
  if (state.renderPath === "path_b") {
    pathBViewport?.setViewMode?.(norm);
  }
  const pathAMap = {
    final: "final",
    normals: "normal",
    normal: "normal",
    diffuse: "diffuse",
    emissive: "emissive",
    team: "team"
  };
  if (pathAMap[norm]) {
    setMapMode(pathAMap[norm]);
  }
  renderUnifiedTelemetry();
}

// Fallback default preset matching engine/presets.py contract
const DEFAULT_PIPELINE_PRESET = {
  category: "building",
  slice_count: 36,
  z_scale: 1.0,
  target_footprint_px: 0,
  target_footprint_auto_slices: true,
  side_nose: "left",
  symmetry: false,
  rounding: 0.15,
  bevel: 0.15,
  thin_protect_px: 3,
  shell_hollow: false,
  shell_thickness: 2,
  photo_hull_enabled: true,
  photo_hull_strength: 0.45,
  auto_align_fb: false,
  cavity_enabled: false,
  cavity_mode: "relief",
  relief_depth_px: 4,
  cavity_contrast: 0.22,
  cavity_enclosure: 0.65,
  normal_smooth_sigma: 1.4,
  normal_convention: "opengl",
  ao_strength: 0.35,
  ao_radius: 2,
  light_strength: 0.35,
  light_azimuth: 45,
  light_elevation: 55,
  rim_strength: 0.18,
  emissive_enabled: true,
  emissive_luma_min: 0.62,
  emissive_sat_min: 0.38,
  team_enabled: true,
  team_hue: 200,
  team_hue_tol: 24,
  team_sat_min: 0.38,
  team_val_min: 0.25,
  quantize_colors: 0,
  palette_lock_enabled: false,
  palette_lock_id: "steel_command",
  palette_lock_colors: [],
  atlas_layout: "auto_grid",
  max_tex_size: 4096,
  cell_padding: 1,
  trim_empty_slices: true,
  export_scale: 1.0,
  pivot_origin: "bottom-center",
  under_cut_inpaint: true
};

// Explicit element ID overrides for pipeline_preset controls that do not use `p-<key>`
const PARAM_CUSTOM_IDS = {
  photo_hull_enabled: "param-photo-hull-enabled",
  photo_hull_strength: "param-photo-hull-strength"
};

function getParamElement(key) {
  return document.getElementById(PARAM_CUSTOM_IDS[key] || `p-${key}`);
}

// Built-in faction team-hue quick presets (enriched by GET /api/presets `faction_teams`)
const FALLBACK_FACTION_TEAMS = {
  atc: {
    label_ar: "ATC سماوي",
    label_en: "ATC Cyan",
    color: "#38c9f0",
    team_hue: 200,
    team_hue_tol: 24,
    team_sat_min: 0.38,
    team_val_min: 0.25
  },
  vid: {
    label_ar: "VID كهرماني",
    label_en: "VID Amber",
    color: "#f08c28",
    team_hue: 28,
    team_hue_tol: 22,
    team_sat_min: 0.48,
    team_val_min: 0.30
  },
  hfs: {
    label_ar: "HFS ذهبي",
    label_en: "HFS Gold",
    color: "#e5b832",
    team_hue: 44,
    team_hue_tol: 22,
    team_sat_min: 0.42,
    team_val_min: 0.30
  }
};

// Fallback quick split templates (overridden by GET /api/presets if server provides them)
const FALLBACK_QUICK_SPLITS = {
  defense_turret: [
    {
      id: "turret",
      name: "Main Turret",
      motion_type: "turret",
      pivot: [0.5, 0.5],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.5, radius: 0.24, z0: 0.52, z1: 1.0 },
        { type: "box", x0: 0.42, x1: 0.58, y0: 0.5, y1: 0.96, z0: 0.62, z1: 0.90 }
      ],
      override_rounding: null,
      override_hollow: null,
      visible: true
    }
  ],
  heli_rotors: [
    {
      id: "main_rotor",
      name: "Main Rotor",
      motion_type: "rotor",
      pivot: [0.5, 0.48],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.48, radius: 0.44, z0: 0.78, z1: 1.0 }
      ],
      override_rounding: 0.0,
      override_hollow: false,
      visible: true
    },
    {
      id: "tail_rotor",
      name: "Tail Rotor",
      motion_type: "rotor",
      pivot: [0.5, 0.12],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.12, radius: 0.14, z0: 0.55, z1: 0.92 }
      ],
      override_rounding: 0.0,
      override_hollow: false,
      visible: true
    }
  ],
  warship_guns: [
    {
      id: "front_turret",
      name: "Bow Turret",
      motion_type: "turret",
      pivot: [0.5, 0.72],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.72, radius: 0.14, z0: 0.48, z1: 0.85 },
        { type: "box", x0: 0.45, x1: 0.55, y0: 0.72, y1: 0.94, z0: 0.56, z1: 0.76 }
      ],
      override_rounding: null,
      override_hollow: null,
      visible: true
    },
    {
      id: "rear_turret",
      name: "Stern Turret",
      motion_type: "turret",
      pivot: [0.5, 0.28],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.28, radius: 0.14, z0: 0.48, z1: 0.85 },
        { type: "box", x0: 0.45, x1: 0.55, y0: 0.06, y1: 0.28, z0: 0.56, z1: 0.76 }
      ],
      override_rounding: null,
      override_hollow: null,
      visible: true
    },
    {
      id: "radar_dish",
      name: "Radar Mast",
      motion_type: "radar",
      pivot: [0.5, 0.5],
      shapes: [
        { type: "cylinder", cx: 0.5, cy: 0.5, radius: 0.13, z0: 0.76, z1: 1.0 }
      ],
      override_rounding: 0.0,
      override_hollow: false,
      visible: true
    }
  ]
};

const PART_COLORS = ["#e59b32", "#38b2ac", "#5aa9f4", "#eb6b6b", "#78c87a", "#e0b44b"];

const LAYER_MOTION_PRESETS = {
  static: { mode: "static", axis: "z", direction: 1, speed_deg_s: 0.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  turret_z: { mode: "sweep", axis: "z", direction: 1, speed_deg_s: 90.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  rotor_z: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 480.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  tail_rotor_x: { mode: "spin", axis: "x", direction: 1, speed_deg_s: 540.0, sweep_deg: 60.0, frame_count: 8, symmetry_period: 180 },
  radar_z: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 110.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 }
};

const LEGACY_MOTION_DEFAULTS = {
  static: { mode: "static", axis: "z", direction: 1, speed_deg_s: 0.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  turret: { mode: "sweep", axis: "z", direction: 1, speed_deg_s: 83.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  rotor: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 470.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 },
  radar: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 106.0, sweep_deg: 60.0, frame_count: 1, symmetry_period: 360 }
};

function clone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function clampNum(v, lo, hi, fallback = lo) {
  const n = Number(v);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(lo, Math.min(hi, n));
}

function normalizeMotionSpec(raw, legacyMotionType = "static") {
  const legKey = String(legacyMotionType || "static").trim().toLowerCase();
  const base = LEGACY_MOTION_DEFAULTS[legKey] || LEGACY_MOTION_DEFAULTS.static;
  const src = (raw && typeof raw === "object") ? raw : {};

  let mode = String(src.mode ?? base.mode).trim().toLowerCase();
  if (!["static", "spin", "sweep"].includes(mode)) mode = base.mode;

  let axis = String(src.axis ?? base.axis).trim().toLowerCase();
  if (!["z", "x", "y"].includes(axis)) axis = base.axis;

  const direction = Number(src.direction ?? base.direction) < 0 ? -1 : 1;
  const speed_deg_s = clampNum(src.speed_deg_s ?? base.speed_deg_s, 0, 1800, base.speed_deg_s);
  const sweep_deg = clampNum(src.sweep_deg ?? base.sweep_deg, 5, 180, base.sweep_deg);
  let frame_count = Math.max(1, Math.round(Number(src.frame_count ?? base.frame_count) || 1));
  if (axis === "z") frame_count = 1;
  else frame_count = clampNum(frame_count, 2, 16, 8);

  let symmetry_period = Math.round(Number(src.symmetry_period ?? base.symmetry_period) || 360);
  if (![360, 180, 90].includes(symmetry_period)) symmetry_period = 360;

  return { mode, axis, direction, speed_deg_s, sweep_deg, frame_count, symmetry_period };
}

function deriveLegacyMotionType(motion) {
  if (!motion || motion.mode === "static") return "static";
  if (motion.mode === "sweep") return "turret";
  if (Number(motion.speed_deg_s || 0) >= 200) return "rotor";
  return "radar";
}

function normalizeLayerTransform(raw) {
  const src = (raw && typeof raw === "object") ? raw : {};
  const rawPivot = Array.isArray(src.pivot) && src.pivot.length >= 2 ? src.pivot : [0.5, 0.5];
  return {
    x: Number(src.x ?? 0) || 0,
    y: Number(src.y ?? 0) || 0,
    z: Math.round(Number(src.z ?? 0) || 0),
    scale: clampNum(src.scale ?? 1.0, 0.05, 4.0, 1.0),
    yaw_deg: Number(src.yaw_deg ?? 0) || 0,
    pivot: [
      clampNum(rawPivot[0], 0, 1, 0.5),
      clampNum(rawPivot[1], 0, 1, 0.5)
    ],
    pivot_z: clampNum(src.pivot_z ?? 0.5, 0, 1, 0.5)
  };
}

function normalizeLayerSpec(raw, idx = 0) {
  const src = (raw && typeof raw === "object") ? raw : {};
  const id = String(src.id || `layer_${idx + 1}`);
  const rawKind = String(src.source_kind || "four_view").toLowerCase();
  const sourceKind = rawKind === "sculta_3d_glb"
    ? "sculta_3d_glb"
    : (rawKind === "vox_3d" ? "vox_3d" : "four_view");
  const geom = (src.geometry_overrides && typeof src.geometry_overrides === "object")
    ? clone(src.geometry_overrides)
    : {};
  return {
    id,
    name: String(src.name || id),
    source_kind: sourceKind,
    asset_id: String(src.asset_id || ""),
    source_path: String(src.source_path || ""),
    bundle_dir: String(src.bundle_dir || ""),
    parent_id: String(src.parent_id || "base_hull"),
    visible: src.visible !== false,
    mirror_x: Boolean(src.mirror_x),
    transform: normalizeLayerTransform(src.transform),
    geometry_overrides: geom,
    motion: normalizeMotionSpec(src.motion, "static")
  };
}

function normalizeLayers(rawLayers) {
  if (!Array.isArray(rawLayers)) return [];
  return rawLayers.map((item, idx) => normalizeLayerSpec(item, idx));
}

function normalizeMasksMap(rawMasks) {
  const src = (rawMasks && typeof rawMasks === "object") ? rawMasks : {};
  const out = {};
  for (const kind of ["cavity", "emissive", "team"]) {
    const sub = (src[kind] && typeof src[kind] === "object") ? src[kind] : {};
    out[kind] = {
      top: sub.top ?? null,
      side: sub.side ?? null,
      front: sub.front ?? null,
      back: sub.back ?? null
    };
  }
  return out;
}

const VALID_SOCKET_KINDS = new Set(["muzzle", "exhaust", "light", "custom"]);
const VALID_DRAW_LAYERS = new Set(["auto", "front", "back"]);
const SOCKET_KIND_DEFAULT_COLORS = {
  muzzle: "#38e8ff",
  exhaust: "#9aa8b8",
  light: "#ffd24d",
  custom: "#e59b32"
};

function normalizeSocketSpec(raw, index = 0) {
  const s = (raw && typeof raw === "object") ? raw : {};
  const kindRaw = String(s.kind || "muzzle").trim().toLowerCase();
  const kind = VALID_SOCKET_KINDS.has(kindRaw) ? kindRaw : "muzzle";
  const dlRaw = String(s.draw_layer ?? s.drawLayer ?? "auto").trim().toLowerCase();
  const drawLayer = VALID_DRAW_LAYERS.has(dlRaw) ? dlRaw : "auto";
  const rawOff = Array.isArray(s.offset_1x_px)
    ? s.offset_1x_px
    : (Array.isArray(s.offset1xPx) ? s.offset1xPx : [0, 0]);
  const id = String(s.id || `sock_${index + 1}`).trim() || `sock_${index + 1}`;
  const defaultColor = SOCKET_KIND_DEFAULT_COLORS[kind] || "#38e8ff";
  return {
    id,
    name: String(s.name || id),
    kind,
    parent_id: String(s.parent_id ?? s.parentId ?? "base_hull").trim() || "base_hull",
    offset_1x_px: [Number(rawOff[0]) || 0, Number(rawOff[1]) || 0],
    z_1x_px: Number(s.z_1x_px ?? s.z1xPx ?? 0) || 0,
    yaw_deg: Number(s.yaw_deg ?? s.yawDeg ?? 0) || 0,
    color: String(s.color || defaultColor),
    fire_group: String(s.fire_group ?? s.fireGroup ?? "main").trim() || "main",
    fire_order: Math.round(Number(s.fire_order ?? s.fireOrder ?? index) || 0),
    draw_layer: drawLayer
  };
}

function normalizeSocketsList(rawSockets) {
  if (!Array.isArray(rawSockets)) return [];
  const seen = new Set();
  const out = [];
  for (let i = 0; i < rawSockets.length; i++) {
    const spec = normalizeSocketSpec(rawSockets[i], i);
    let uid = spec.id;
    let suffix = 2;
    while (seen.has(uid)) {
      uid = `${spec.id}_${suffix++}`;
    }
    seen.add(uid);
    spec.id = uid;
    out.push(spec);
  }
  return out;
}

function normalizeRecoilSpec(raw, defaultDist = 6.0) {
  const r = (raw && typeof raw === "object") ? raw : {};
  const fm = String(r.fire_mode ?? r.fireMode ?? "alternate").trim().toLowerCase();
  return {
    enabled: Boolean(r.enabled),
    distance_px: clampNum(r.distance_px ?? r.distancePx ?? defaultDist, 0, 64, defaultDist),
    duration_ms: Math.round(clampNum(r.duration_ms ?? r.durationMs ?? 180, 40, 2000, 180)),
    fire_mode: fm === "simultaneous" ? "simultaneous" : "alternate",
    rpm: Math.round(clampNum(r.rpm ?? 120, 10, 2400, 120))
  };
}

function normalizeRecoilByPart(rawMap) {
  if (!rawMap || typeof rawMap !== "object") return {};
  const out = {};
  for (const [pid, spec] of Object.entries(rawMap)) {
    const key = String(pid || "").trim();
    if (!key) continue;
    out[key] = normalizeRecoilSpec(spec);
  }
  return out;
}

function normalizeAssetOverrides(raw) {
  const src = (raw && typeof raw === "object") ? raw : {};
  const freshPreflight = {
    clean_bg: false,
    clean_elevation_holes: true,
    side_nose: "left",
    view_offsets: [[0, 0], [0, 0], [0, 0], [0, 0]]
  };
  return {
    preflight: { ...freshPreflight, ...(src.preflight && typeof src.preflight === "object" ? src.preflight : {}) },
    parts: normalizePartRegions(src.parts),
    layers: normalizeLayers(src.layers),
    masks_b64: normalizeMasksMap(src.masks_b64),
    sockets: normalizeSocketsList(src.sockets),
    recoil_by_part: normalizeRecoilByPart(src.recoil_by_part),
    slice_patches: src.slice_patches && typeof src.slice_patches === "object" ? clone(src.slice_patches) : null
  };
}

function makeFreshOverrides() {
  return normalizeAssetOverrides(null);
}

function detectDefaultCategory(item) {
  if (item.default_category) return item.default_category;
  const id = String(item.asset_id || "").toLowerCase();
  const m = id.match(/^(\d{2})_/);
  if (m) {
    const num = parseInt(m[1], 10);
    if (num >= 11 && num <= 15) return "defense";
  }
  if (/turret|bunker|pillbox|casemate|sam|tower|cannon|defense/.test(id)) return "defense";
  if (/heli|chopper|gunship/.test(id)) return "aircraft_heli";
  if (/jet|plane|fighter|bomber|aircraft/.test(id)) return "aircraft";
  if (/sub|submarine/.test(id)) return "naval_sub";
  if (/ship|destroyer|cruiser|carrier|naval|boat/.test(id)) return "naval";
  if (/tank|apc|armor|ifv|artillery/.test(id)) return "armor";
  if (/infantry|trooper|soldier/.test(id)) return "infantry";
  return "building";
}

function detectAssetFactionKey(item) {
  if (!item) return null;
  const rawTeam = String(item.faction_team || "").trim().toLowerCase();
  if (rawTeam === "atc" || rawTeam === "vid" || rawTeam === "hfs") return rawTeam;
  const rawFac = String(item.faction || "").trim().toLowerCase();
  if (rawFac === "atc" || rawFac === "vid" || rawFac === "hfs") return rawFac;
  const id = String(item.asset_id || "").toLowerCase();
  const m = id.match(/(?:^|_)(atc|vid|hfs)(?:_|$)/);
  return m ? m[1] : null;
}

function isScultaBundleItem(item) {
  if (!item) return false;
  return String(item.asset_type || "").toLowerCase() === "sculta_bundle" || Boolean(item.bundle_dir);
}

function isVoxItem(item) {
  if (!item) return false;
  const at = String(item.asset_type || "").toLowerCase();
  if (at === "vox" || at === "vox_3d") return true;
  const p = String(item.source_path || item.name || item.asset_id || "").toLowerCase();
  return p.endsWith(".vox");
}

function getItemCategoryGroup(item) {
  if (!item) return "buildings";
  const explicit = String(item.category_group || "").trim().toLowerCase();
  if (explicit === "buildings" || explicit === "vehicles" || explicit === "sculta3d" || explicit === "vox" || explicit === "uploads") {
    return explicit;
  }
  if (isScultaBundleItem(item)) return "sculta3d";
  if (isVoxItem(item)) return "vox";
  const fac = String(item.faction || "").toUpperCase();
  if (fac === "VEH") return "vehicles";
  if (fac === "SCULTA") return "sculta3d";
  if (fac === "VOX") return "vox";
  if (fac.includes("UPLOAD")) return "uploads";
  const cat = String(item.default_category || item.category || "").toLowerCase();
  if (["armor", "aircraft", "aircraft_heli", "naval", "naval_sub"].includes(cat)) return "vehicles";
  const id = String(item.asset_id || "").toLowerCase();
  if (/tank|apc|ifv|striker|armor|vehicle|artillery|heli|jet|fighter|ship|sub/.test(id)) return "vehicles";
  return "buildings";
}

function isImageFilePath(pathStr) {
  return /\.(png|jpe?g|webp|bmp)$/i.test(String(pathStr || "").trim());
}

function hasFourViewPreviewSource(pathStr) {
  return isImageFilePath(pathStr) || /\.vox$/i.test(String(pathStr || "").trim());
}

function formatFileSize(bytes) {
  const n = Number(bytes || 0);
  if (!Number.isFinite(n) || n <= 0) return "";
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / (1024 * 1024)).toFixed(2)} MB`;
}

// ==================== GLOBAL STUDIO STATE ====================

const state = {
  // Single Source of Truth (.ssproj v2)
  project: {
    version: 2,
    asset_id: "",
    source_path: "",
    pipeline_preset: clone(DEFAULT_PIPELINE_PRESET),
    asset_overrides: makeFreshOverrides()
  },
  // UI-only transient state
  presetsMap: {},
  palettesMap: {},
  defaultPresetId: null,
  quickSplitsMap: clone(FALLBACK_QUICK_SPLITS),
  factionTeamsMap: clone(FALLBACK_FACTION_TEAMS),
  scaleCube: {
    enabled: false,
    preset: "128",
    sizePx: [128, 128, 96],
    extraGapPx: 16,
    opacity: 0.35
  },
  library: [],
  categoryFilter: "all",
  factionFilter: "ALL",
  searchQuery: "",
  selectedPartId: "base_hull",
  baseHullVisible: true,
  hideUpperPartsActive: false,
  sourceMode: "sheet", // "sheet" | "sculta_3d_glb"
  activeBundleDir: "",
  meshStats: null,
  scultaParts: [],
  scultaImportFiles: { glb: null, tex: null, meta: null },
  isImportingSculta: false,
  canonicalDims: [0, 0, 0],
  lastOrigSize: null,
  dirty: false,
  buildDebounceTimer: null,
  buildRequestSeq: 0,
  selectRequestSeq: 0,
  activeBuildCount: 0,
  autoFitRequestSeq: 0,
  isBuilding: false,
  stageMode: "split",
  activeWorkspace: "asset",
  renderPath: "path_a",
  livePresenterMode: "nearest",
  desktopFocusView: "all",
  prevStageModeBeforeExpand: "split",
  fullStageExpanded: false,
  mobileSheet: "none",
  lastAtlasMetrics: null,
  lastBuildBadge: "--",
  activeAssetName: "",
  lastHadBg: null,
  includeMaps: { color: true, normal: true, emissive: true, team_mask: true },
  batchScope: "ALL",
  batchSelectedIds: new Set(),
  batchPollTimer: null,
  // v2.5 Layer assembly, XY Drag, Pivot Overlay, Fullscreen & PWA state
  layerDragActive: false,
  layerDragLayerId: null,
  layerGeomOpen: false,
  showPivotOverlay: false,
  isFullscreen: false,
  pwaDeferredPrompt: null,
  lastScaleUsed: 1.0,
  bakedLayerTransforms: {},
  bakedCutParts: {},
  // v2.6 Sockets, Recoil, 4-Mode Drag & VFX state
  selectedSocketId: null,
  interactionMode: "camera", // "camera" | "layer" | "pivot" | "socket"
  continuousFire: false,
  vfxPreviewEnabled: false,
  showSocketPins: false,
  maskMirrorX: false,
  // v3.0 Viewport-first, Z-rail, 2-decision ET & mobile parts drill-down state
  mapMode: "final",
  etChannel: "team",
  etAction: "eyedrop",
  etTool: "eyedrop_team",
  mobilePartDrillOpen: false,
  // v3.1 Tomographic Inspection & In-Game Truth Suite state
  pipEnabled: false,
  partsPaneView: "scene",
  zRailDragging: false,
  lastBuildToken: null,
  lastMainVolumeZ: null,
  lastPreflightSig: null,
  lastPatchStatus: { state: "none", delta_xy: [0, 0] },
  addLayerModal: {
    srcTab: "library",
    search: "",
    selectedItem: null,
    selectedKitbashItem: null,
    uploadFile: null,
    busy: false
  }
};

function hasActiveAssetSource() {
  return Boolean(
    state.project.source_path ||
    (state.sourceMode === "sculta_3d_glb" && (state.project.asset_id || state.activeBundleDir))
  );
}

let viewport = null;
let inspector = null;
let desktopUx = null;
let atlasInspector = null;
let sliceEditor = null;
let lastPolyState = { active: false, count: 0, canClose: false };

// ==================== LAYER LOOKUP & LIVE 0ms SYNC HELPERS ====================

function findSelectedExternalLayer() {
  const layers = state.project.asset_overrides?.layers;
  if (!Array.isArray(layers)) return null;
  return layers.find((l) => l.id === state.selectedPartId) || null;
}

function findLayerById(id) {
  const layers = state.project.asset_overrides?.layers;
  if (!Array.isArray(layers)) return null;
  return layers.find((l) => l.id === id) || null;
}

function findCutPartById(id) {
  const parts = state.project.asset_overrides?.parts;
  if (!Array.isArray(parts)) return null;
  return parts.find((p) => p.id === id) || null;
}

function findScultaPartById(id) {
  if (!Array.isArray(state.scultaParts)) return null;
  return state.scultaParts.find((p) => p.id === id) || null;
}

function getSelectedSocket() {
  if (!state.selectedSocketId) return null;
  const sockets = state.project.asset_overrides?.sockets;
  if (!Array.isArray(sockets)) return null;
  return sockets.find((s) => s.id === state.selectedSocketId) || null;
}

function setInteractionMode(mode = "camera") {
  const valid = (mode === "layer" || mode === "pivot" || mode === "socket") ? mode : "camera";
  state.interactionMode = valid;
  const selLayer = findSelectedExternalLayer();
  state.layerDragActive = valid === "layer" && Boolean(selLayer);
  state.layerDragLayerId = state.layerDragActive ? selLayer.id : null;
  viewport?.setInteractionMode?.(valid);
  syncDragModeBar();
}

function syncDragModeBar() {
  const wrap = document.getElementById("vp-drag-mode-wrap");
  const btnCam = document.getElementById("vp-drag-camera");
  const btnLayer = document.getElementById("vp-drag-layer");
  const btnPivot = document.getElementById("vp-drag-pivot");
  const btnSocket = document.getElementById("vp-drag-socket");
  const zPill = document.getElementById("vp-socket-z-pill");
  const zSlider = document.getElementById("vp-socket-z-slider");
  const zVal = document.getElementById("vp-socket-z-val");

  const hasAsset = hasActiveAssetSource();
  const selLayer = findSelectedExternalLayer();
  const selCut = findCutPartById(state.selectedPartId);
  const selSculta = findScultaPartById(state.selectedPartId);
  const selSock = getSelectedSocket();

  const canLayer = Boolean(hasAsset && selLayer && selLayer.visible !== false);
  const isSubPart = Boolean(state.selectedPartId && state.selectedPartId !== "base_hull" && state.selectedPartId !== "hull");
  const partVisible = selLayer
    ? selLayer.visible !== false
    : (selCut ? selCut.visible !== false : (selSculta ? selSculta.visible !== false : false));
  const canPivot = Boolean(hasAsset && isSubPart && partVisible);
  const canSocket = Boolean(hasAsset && selSock);

  if (!hasAsset || (!canLayer && !canPivot && !canSocket)) {
    if (wrap) wrap.hidden = true;
    if (zPill) zPill.hidden = true;
    if (state.interactionMode !== "camera") {
      state.interactionMode = "camera";
      state.layerDragActive = false;
      state.layerDragLayerId = null;
      viewport?.setInteractionMode?.("camera");
    }
    return;
  }

  if (
    (state.interactionMode === "layer" && !canLayer) ||
    (state.interactionMode === "pivot" && !canPivot) ||
    (state.interactionMode === "socket" && !canSocket)
  ) {
    state.interactionMode = "camera";
    state.layerDragActive = false;
    state.layerDragLayerId = null;
    viewport?.setInteractionMode?.("camera");
  }

  if (wrap) wrap.hidden = false;
  if (btnCam) btnCam.hidden = false;
  if (btnLayer) btnLayer.hidden = !canLayer;
  if (btnPivot) btnPivot.hidden = !canPivot;
  if (btnSocket) btnSocket.hidden = !canSocket;

  const modeMap = {
    camera: btnCam,
    layer: btnLayer,
    pivot: btnPivot,
    socket: btnSocket
  };
  for (const [m, b] of Object.entries(modeMap)) {
    if (!b) continue;
    const active = state.interactionMode === m;
    b.classList.toggle("active", active);
    b.setAttribute("aria-pressed", active ? "true" : "false");
  }

  const showZ = state.interactionMode === "socket" && Boolean(selSock);
  if (zPill) zPill.hidden = !showZ;
  if (showZ && selSock) {
    const zValNum = Number(selSock.z_1x_px || 0);
    if (zSlider) zSlider.value = String(clampNum(zValNum, -60, 260, 0));
    if (zVal) zVal.textContent = `${Math.round(zValNum)}px`;
  }
}

function syncSocketsToViewport() {
  const sockets = state.project.asset_overrides?.sockets || [];
  const recoilByPart = state.project.asset_overrides?.recoil_by_part || {};
  if (state.selectedSocketId && !sockets.some((s) => s.id === state.selectedSocketId)) {
    state.selectedSocketId = null;
  }
  viewport?.setSocketsData?.(sockets, recoilByPart, state.selectedSocketId);
  syncDragModeBar();
}

function disableLayerDragMode() {
  if (state.layerDragActive || state.interactionMode === "layer") {
    state.layerDragActive = false;
    state.layerDragLayerId = null;
    if (state.interactionMode === "layer") {
      state.interactionMode = "camera";
      viewport?.setInteractionMode?.("camera");
    }
  }
  syncDragModeBar();
}

function syncLayerXyDragButton() {
  syncDragModeBar();
}

function syncPivotOverlay(forceShow = false) {
  if (!viewport?.setPivotOverlay) return;
  const selId = state.selectedPartId;
  const isSubPart = Boolean(selId && selId !== "base_hull");
  const enabled = isSubPart && (state.showPivotOverlay || forceShow);
  if (!enabled) {
    viewport.setPivotOverlay(null, false);
    return;
  }
  const layer = findLayerById(selId);
  const pz = layer ? clampNum(layer.transform?.pivot_z ?? 0.5, 0, 1, 0.5) : 0.5;
  viewport.setPivotOverlay(selId, true, pz);
}

function pivotNormToSliceXy(vpPart, pivotNorm) {
  const px = clampNum(pivotNorm?.[0], 0, 1, 0.5);
  const py = clampNum(pivotNorm?.[1], 0, 1, 0.5);
  if (!vpPart) return [0, 0];
  const gs = Array.isArray(vpPart.grid_size) ? vpPart.grid_size : null;
  const gw = Number(gs?.[0]) || 0;
  const gd = Number(gs?.[1]) || 0;
  if (gw > 0 && gd > 0) {
    const tb = Array.isArray(vpPart.tight_box_xy) ? vpPart.tight_box_xy : [0, 0];
    const tb0 = Number(tb[0]) || 0;
    const tb1 = Number(tb[1]) || 0;
    return [px * gw - tb0, py * gd - tb1];
  }
  const sw = Number(vpPart.slice_w) || 0;
  const sh = Number(vpPart.slice_h) || 0;
  return [px * sw, py * sh];
}

function sliceXyToPivotNorm(vpPart, px, py) {
  if (!vpPart) return [0.5, 0.5];
  const nx = Number(px);
  const ny = Number(py);
  const gs = Array.isArray(vpPart.grid_size) ? vpPart.grid_size : null;
  const gw = Number(gs?.[0]) || 0;
  const gd = Number(gs?.[1]) || 0;
  if (gw > 0 && gd > 0) {
    const tb = Array.isArray(vpPart.tight_box_xy) ? vpPart.tight_box_xy : [0, 0];
    const tb0 = Number(tb[0]) || 0;
    const tb1 = Number(tb[1]) || 0;
    return [
      clampNum((nx + tb0) / gw, 0, 1, 0.5),
      clampNum((ny + tb1) / gd, 0, 1, 0.5)
    ];
  }
  const sw = Math.max(1, Number(vpPart.slice_w) || 0);
  const sh = Math.max(1, Number(vpPart.slice_h) || 0);
  return [
    clampNum(nx / sw, 0, 1, 0.5),
    clampNum(ny / sh, 0, 1, 0.5)
  ];
}

function applyLayerLiveTransform(layer) {
  if (!layer || !viewport?.setLayerLiveTransform) return;
  const baked = state.bakedLayerTransforms[layer.id] || layer.transform;
  const sc = Number(state.lastScaleUsed) > 0 ? Number(state.lastScaleUsed) : 1.0;
  const tx = layer.transform || {};
  const rawX = Number(tx.x) || 0;
  const rawY = Number(tx.y) || 0;
  const dx = (rawX - (Number(baked?.x) || 0)) * sc;
  const dy = (rawY - (Number(baked?.y) || 0)) * sc;
  const dz = Math.round((Number(tx.z) || 0) - (Number(baked?.z) || 0));
  const bakedScale = Math.max(0.05, Number(baked?.scale) || 1.0);
  const scaleRatio = Math.max(0.1, (Number(tx.scale) || 1.0) / bakedScale);
  const yawDeg = (Number(tx.yaw_deg) || 0) - (Number(baked?.yaw_deg) || 0);

  const absX = Math.abs(rawX);
  const absY = Math.abs(rawY);
  let localAnchorXy = [0, 0];
  if (absX > 2 && absY > absX) {
    localAnchorXy = [0, rawY * sc];
  } else if (absY > 2 && absX > absY) {
    localAnchorXy = [rawX * sc, 0];
  }

  const patch = {
    dx,
    dy,
    dz,
    scaleRatio,
    yawDeg,
    motion: clone(layer.motion),
    parentId: layer.parent_id || "base_hull",
    localAnchorXy
  };

  // Live 0ms pivotXy preview for Z/static layers
  const isXyRot = layer.motion && layer.motion.mode !== "static" && (layer.motion.axis === "x" || layer.motion.axis === "y");
  if (!isXyRot && Array.isArray(tx.pivot) && tx.pivot.length >= 2) {
    const vpPart = viewport.parts?.find((p) => p.id === layer.id);
    if (vpPart) {
      patch.pivotXy = pivotNormToSliceXy(vpPart, tx.pivot);
    }
  }

  viewport.setLayerLiveTransform(layer.id, patch);
  syncPivotOverlay();
}

function syncActivePivotSlidersDom(pxNorm, pyNorm, extLayer = null) {
  const pxInp = document.getElementById("layer-tx-pivot-x");
  const pxVal = document.getElementById("layer-tx-val-pivot-x");
  if (pxInp) pxInp.value = String(clampNum(pxNorm, 0, 1, 0.5));
  if (pxVal) pxVal.textContent = `${Math.round(clampNum(pxNorm, 0, 1, 0.5) * 100)}%`;

  const pyInp = document.getElementById("layer-tx-pivot-y");
  const pyVal = document.getElementById("layer-tx-val-pivot-y");
  if (pyInp) pyInp.value = String(clampNum(pyNorm, 0, 1, 0.5));
  if (pyVal) pyVal.textContent = `${Math.round(clampNum(pyNorm, 0, 1, 0.5) * 100)}%`;

  if (extLayer) {
    const xInp = document.getElementById("layer-tx-x");
    const xVal = document.getElementById("layer-tx-val-x");
    if (xInp) xInp.value = String(clampNum(extLayer.transform.x, -256, 256, 0));
    if (xVal) xVal.textContent = `${Number(extLayer.transform.x).toFixed(1)}px`;

    const yInp = document.getElementById("layer-tx-y");
    const yVal = document.getElementById("layer-tx-val-y");
    if (yInp) yInp.value = String(clampNum(extLayer.transform.y, -256, 256, 0));
    if (yVal) yVal.textContent = `${Number(extLayer.transform.y).toFixed(1)}px`;
  }
}

function syncActiveSocketSlidersDom(sock) {
  if (!sock) return;
  const xInp = document.getElementById("layer-tx-sock-x");
  const xVal = document.getElementById("layer-tx-val-sock-x");
  if (xInp) xInp.value = String(clampNum(sock.offset_1x_px?.[0] ?? 0, -256, 256, 0));
  if (xVal) xVal.textContent = `${Number(sock.offset_1x_px?.[0] ?? 0).toFixed(1)}px`;

  const yInp = document.getElementById("layer-tx-sock-y");
  const yVal = document.getElementById("layer-tx-val-sock-y");
  if (yInp) yInp.value = String(clampNum(sock.offset_1x_px?.[1] ?? 0, -256, 256, 0));
  if (yVal) yVal.textContent = `${Number(sock.offset_1x_px?.[1] ?? 0).toFixed(1)}px`;

  const zInp = document.getElementById("layer-tx-sock-z");
  const zVal = document.getElementById("layer-tx-val-sock-z");
  if (zInp) zInp.value = String(clampNum(sock.z_1x_px ?? 0, -60, 260, 0));
  if (zVal) zVal.textContent = `${Number(sock.z_1x_px ?? 0).toFixed(1)}px`;
}

/**
 * Unified Two-Branch Compensated Pivot Setter (v2.6):
 * - Branch 1 (LayerSpec external layer): pivot is local to layer grid; compensates layer.transform.x/y
 *   via localYaw, attached sockets via (scaleUsed * effLayerScale), and direct child layers via scaleUsed.
 * - Branch 2 (PartRegion cut_part & native Sculta sub-parts): pivot is relative to full model grid and
 *   splitter.py computes attach_offset_xy automatically on bake, so applies unrotated live dx/dy relative
 *   to baked pivot while compensating attached sockets and direct child layers.
 */
function setPivotCompensated(targetId, nextPivotNorm, { commit = false, coalesceKey = null, pushHistory = true } = {}) {
  if (!targetId) return;
  const nextPxNorm = Number(clampNum(nextPivotNorm?.[0], 0, 1, 0.5).toFixed(4));
  const nextPyNorm = Number(clampNum(nextPivotNorm?.[1], 0, 1, 0.5).toFixed(4));
  const scaleUsed = Number(state.lastScaleUsed) > 0 ? Number(state.lastScaleUsed) : 1.0;
  const vpPart = viewport?.parts?.find((p) => p.id === targetId) || null;
  const sockets = state.project.asset_overrides?.sockets || [];
  const layers = state.project.asset_overrides?.layers || [];

  const extLayer = findLayerById(targetId);
  if (extLayer) {
    const tx = extLayer.transform || (extLayer.transform = normalizeLayerTransform(null));
    if (!Array.isArray(tx.pivot) || tx.pivot.length < 2) tx.pivot = [0.5, 0.5];
    const oldNorm = [Number(tx.pivot[0]) || 0.5, Number(tx.pivot[1]) || 0.5];
    const [oldPx, oldPy] = vpPart ? pivotNormToSliceXy(vpPart, oldNorm) : [0, 0];
    const [newPx, newPy] = vpPart ? pivotNormToSliceXy(vpPart, [nextPxNorm, nextPyNorm]) : [0, 0];
    const bakedScale = Math.max(0.05, Number(state.bakedLayerTransforms?.[extLayer.id]?.scale) || Number(tx.scale) || 1.0);
    const scaleRatio = viewport?._lastResolvedById?.get(extLayer.id)?.scaleRatio
      ?? Math.max(0.1, (Number(tx.scale) || 1.0) / bakedScale);
    const dPx = (newPx - oldPx) * scaleRatio;
    const dPy = (newPy - oldPy) * scaleRatio;

    if (Math.abs(dPx) > 1e-6 || Math.abs(dPy) > 1e-6) {
      const localYaw = viewport?._lastResolvedById?.get(extLayer.id)?.localYaw
        ?? (((Number(tx.yaw_deg) || 0) * Math.PI) / 180);
      const cosL = Math.cos(localYaw);
      const sinL = Math.sin(localYaw);
      const dAttachX = dPx * cosL - dPy * sinL;
      const dAttachY = dPx * sinL + dPy * cosL;

      tx.x = Number(((Number(tx.x) || 0) + dAttachX / scaleUsed).toFixed(3));
      tx.y = Number(((Number(tx.y) || 0) + dAttachY / scaleUsed).toFixed(3));
      tx.pivot[0] = nextPxNorm;
      tx.pivot[1] = nextPyNorm;

      const effLayerScale = (Number(vpPart?.baked_layer_scale) || 1.0) * scaleRatio;
      const sockDiv = Math.max(1e-4, scaleUsed * effLayerScale);
      for (const s of sockets) {
        if (s.parent_id === extLayer.id) {
          s.offset_1x_px[0] = Number(((Number(s.offset_1x_px?.[0]) || 0) - dPx / sockDiv).toFixed(3));
          s.offset_1x_px[1] = Number(((Number(s.offset_1x_px?.[1]) || 0) - dPy / sockDiv).toFixed(3));
        }
      }
      for (const c of layers) {
        if (c.parent_id === extLayer.id) {
          c.transform.x = Number(((Number(c.transform.x) || 0) - dPx / scaleUsed).toFixed(3));
          c.transform.y = Number(((Number(c.transform.y) || 0) - dPy / scaleUsed).toFixed(3));
          applyLayerLiveTransform(c);
        }
      }
      markDirty(true);
      applyLayerLiveTransform(extLayer);
      syncSocketsToViewport();
      if (state.selectedPartId === extLayer.id) {
        syncActivePivotSlidersDom(nextPxNorm, nextPyNorm, extLayer);
        syncActiveSocketSlidersDom(getSelectedSocket());
      }
    }

    if (coalesceKey) {
      history.push(coalesceKey, 500);
    }
    if (commit) {
      if (pushHistory && !coalesceKey) history.push(null);
      const isXyMotion = extLayer.motion && extLayer.motion.mode !== "static" && (extLayer.motion.axis === "x" || extLayer.motion.axis === "y");
      if (isXyMotion) {
        schedulePreviewBuild("draft");
      }
    }
    return;
  }

  // Branch 2: Cut PartRegion or native Sculta sub-part
  const cutPart = findCutPartById(targetId);
  if (cutPart) {
    if (!Array.isArray(cutPart.pivot) || cutPart.pivot.length < 2) cutPart.pivot = [0.5, 0.5];
    const oldNorm = [Number(cutPart.pivot[0]) || 0.5, Number(cutPart.pivot[1]) || 0.5];
    const gs = Array.isArray(vpPart?.grid_size) ? vpPart.grid_size : null;
    const wW = (Number(gs?.[0]) > 0) ? Number(gs[0]) : Number(viewport?.workingSize?.[0] || 96);
    const wD = (Number(gs?.[1]) > 0) ? Number(gs[1]) : Number(viewport?.workingSize?.[1] || 96);
    const dPx = (nextPxNorm - oldNorm[0]) * wW;
    const dPy = (nextPyNorm - oldNorm[1]) * wD;

    if (Math.abs(dPx) > 1e-6 || Math.abs(dPy) > 1e-6) {
      cutPart.pivot[0] = nextPxNorm;
      cutPart.pivot[1] = nextPyNorm;

      const bakedInfo = state.bakedCutParts?.[cutPart.id];
      const bakedPivotNorm = bakedInfo?.pivot || oldNorm;
      const liveDx = (cutPart.pivot[0] - bakedPivotNorm[0]) * wW;
      const liveDy = (cutPart.pivot[1] - bakedPivotNorm[1]) * wD;
      const bakedPivotXy = bakedInfo?.pivot_xy || vpPart?.pivot_xy || [0, 0];

      if (vpPart && viewport?.setLayerLiveTransform) {
        viewport.setLayerLiveTransform(cutPart.id, {
          dx: liveDx,
          dy: liveDy,
          pivotXy: [
            (Number(bakedPivotXy[0]) || 0) + liveDx,
            (Number(bakedPivotXy[1]) || 0) + liveDy
          ]
        });
      }

      const sockDiv = Math.max(1e-4, scaleUsed * (Number(vpPart?.baked_layer_scale) || 1.0));
      for (const s of sockets) {
        if (s.parent_id === cutPart.id) {
          s.offset_1x_px[0] = Number(((Number(s.offset_1x_px?.[0]) || 0) - dPx / sockDiv).toFixed(3));
          s.offset_1x_px[1] = Number(((Number(s.offset_1x_px?.[1]) || 0) - dPy / sockDiv).toFixed(3));
        }
      }
      for (const c of layers) {
        if (c.parent_id === cutPart.id) {
          c.transform.x = Number(((Number(c.transform.x) || 0) - dPx / scaleUsed).toFixed(3));
          c.transform.y = Number(((Number(c.transform.y) || 0) - dPy / scaleUsed).toFixed(3));
          applyLayerLiveTransform(c);
        }
      }

      markDirty(true);
      inspector?.renderAll?.();
      syncSocketsToViewport();
      syncPivotOverlay();
      if (state.selectedPartId === cutPart.id) {
        syncActivePivotSlidersDom(nextPxNorm, nextPyNorm, null);
        syncActiveSocketSlidersDom(getSelectedSocket());
      }
    }

    if (coalesceKey) {
      history.push(coalesceKey, 500);
    }
    if (commit) {
      if (pushHistory && !coalesceKey) history.push(null);
      schedulePreviewBuild("draft");
    }
    return;
  }

  const scultaPart = findScultaPartById(targetId);
  if (scultaPart) {
    const refPart = vpPart || scultaPart;
    const sw = Math.max(1, Number(refPart.slice_w || scultaPart.slice_w || 1));
    const sh = Math.max(1, Number(refPart.slice_h || scultaPart.slice_h || 1));
    const oldPx = Number(scultaPart.pivot_xy?.[0] ?? sw * 0.5);
    const oldPy = Number(scultaPart.pivot_xy?.[1] ?? sh * 0.5);
    const [newPx, newPy] = pivotNormToSliceXy(refPart, [nextPxNorm, nextPyNorm]);
    const dPx = newPx - oldPx;
    const dPy = newPy - oldPy;

    if (Math.abs(dPx) > 1e-6 || Math.abs(dPy) > 1e-6) {
      scultaPart.pivot_xy = [newPx, newPy];
      const bakedInfo = state.bakedCutParts?.[scultaPart.id];
      const bakedPivotXy = bakedInfo?.pivot_xy || [oldPx, oldPy];
      const liveDx = newPx - (Number(bakedPivotXy[0]) || 0);
      const liveDy = newPy - (Number(bakedPivotXy[1]) || 0);

      viewport?.setLayerLiveTransform?.(scultaPart.id, {
        dx: liveDx,
        dy: liveDy,
        pivotXy: [newPx, newPy]
      });

      const sockDiv = Math.max(1e-4, scaleUsed * (Number(vpPart?.baked_layer_scale) || 1.0));
      for (const s of sockets) {
        if (s.parent_id === scultaPart.id) {
          s.offset_1x_px[0] = Number(((Number(s.offset_1x_px?.[0]) || 0) - dPx / sockDiv).toFixed(3));
          s.offset_1x_px[1] = Number(((Number(s.offset_1x_px?.[1]) || 0) - dPy / sockDiv).toFixed(3));
        }
      }
      for (const c of layers) {
        if (c.parent_id === scultaPart.id) {
          c.transform.x = Number(((Number(c.transform.x) || 0) - dPx / scaleUsed).toFixed(3));
          c.transform.y = Number(((Number(c.transform.y) || 0) - dPy / scaleUsed).toFixed(3));
          applyLayerLiveTransform(c);
        }
      }

      markDirty(true);
      syncSocketsToViewport();
      syncPivotOverlay();
      if (state.selectedPartId === scultaPart.id) {
        syncActivePivotSlidersDom(nextPxNorm, nextPyNorm, null);
        syncActiveSocketSlidersDom(getSelectedSocket());
      }
    }

    if (coalesceKey) {
      history.push(coalesceKey, 500);
    } else if (commit && pushHistory) {
      history.push(null);
    }
  }
}

// ==================== STRUCTURAL-SHARING UNDO / REDO HISTORY (Landmine #4) ====================

function masksEqualByRef(a, b) {
  if (a === b) return true;
  if (!a || !b) return false;
  for (const kind of ["cavity", "emissive", "team"]) {
    const ak = a[kind];
    const bk = b[kind];
    if (ak === bk) continue;
    if (!ak || !bk) return false;
    for (const v of ["top", "side", "front", "back"]) {
      if ((ak[v] ?? null) !== (bk[v] ?? null)) return false;
    }
  }
  return true;
}

function canApplyZeroMsUndoSync(prevSnap, nextSnap) {
  if (!prevSnap || !nextSnap) return false;
  if (JSON.stringify(prevSnap.pipeline_preset) !== JSON.stringify(nextSnap.pipeline_preset)) return false;
  if (JSON.stringify(prevSnap.preflight) !== JSON.stringify(nextSnap.preflight)) return false;
  if (JSON.stringify(prevSnap.parts) !== JSON.stringify(nextSnap.parts)) return false;
  if (JSON.stringify(prevSnap.slice_patches || null) !== JSON.stringify(nextSnap.slice_patches || null)) return false;
  if (!masksEqualByRef(prevSnap.masks, nextSnap.masks)) return false;

  const prevLayers = Array.isArray(prevSnap.layers) ? prevSnap.layers : [];
  const nextLayers = Array.isArray(nextSnap.layers) ? nextSnap.layers : [];
  if (prevLayers.length !== nextLayers.length) return false;

  for (let i = 0; i < prevLayers.length; i++) {
    const a = prevLayers[i];
    const b = nextLayers[i];
    if (
      a.id !== b.id ||
      a.source_kind !== b.source_kind ||
      a.asset_id !== b.asset_id ||
      a.source_path !== b.source_path ||
      a.bundle_dir !== b.bundle_dir ||
      a.parent_id !== b.parent_id ||
      a.visible !== b.visible ||
      Boolean(a.mirror_x) !== Boolean(b.mirror_x)
    ) {
      return false;
    }
    if (Math.abs((Number(a.transform?.scale) || 1) - (Number(b.transform?.scale) || 1)) > 1e-4) {
      return false;
    }
    const ma = a.motion || {};
    const mb = b.motion || {};
    const aIsXY = ma.mode !== "static" && (ma.axis === "x" || ma.axis === "y");
    const bIsXY = mb.mode !== "static" && (mb.axis === "x" || mb.axis === "y");
    if (aIsXY !== bIsXY) return false;
    if (aIsXY) {
      if (ma.axis !== mb.axis || ma.frame_count !== mb.frame_count || ma.symmetry_period !== mb.symmetry_period) {
        return false;
      }
      if (
        Math.abs((Number(a.transform?.pivot?.[0]) || 0.5) - (Number(b.transform?.pivot?.[0]) || 0.5)) > 1e-4 ||
        Math.abs((Number(a.transform?.pivot?.[1]) || 0.5) - (Number(b.transform?.pivot?.[1]) || 0.5)) > 1e-4 ||
        Math.abs((Number(a.transform?.pivot_z) || 0.5) - (Number(b.transform?.pivot_z) || 0.5)) > 1e-4
      ) {
        return false;
      }
    }
    if (JSON.stringify(a.geometry_overrides || {}) !== JSON.stringify(b.geometry_overrides || {})) {
      return false;
    }
  }
  return true;
}

class HistoryManager {
  constructor(maxSteps = 45) {
    this.maxSteps = maxSteps;
    this.stack = [];
    this.index = -1;
    this.lastPushKey = null;
    this.lastPushTime = 0;
    this.activeDragKey = null;
    this._restoring = false;
  }

  current() {
    return this.index >= 0 && this.index < this.stack.length ? this.stack[this.index] : null;
  }

  canUndo() {
    return this.index > 0;
  }

  canRedo() {
    return this.index >= 0 && this.index < this.stack.length - 1;
  }

  updateButtons() {
    const uBtn = document.getElementById("btn-undo");
    const rBtn = document.getElementById("btn-redo");
    if (uBtn) uBtn.disabled = !this.canUndo();
    if (rBtn) rBtn.disabled = !this.canRedo();
    sliceEditor?.syncUndoRedoButtons?.(this.canUndo(), this.canRedo());
  }

  clear() {
    this.stack = [];
    this.index = -1;
    this.lastPushKey = null;
    this.lastPushTime = 0;
    this.activeDragKey = null;
    this.updateButtons();
  }

  reset(initialSnap = null) {
    this.clear();
    if (initialSnap) {
      this.stack = [initialSnap];
      this.index = 0;
    }
    this.updateButtons();
  }

  beginDrag(key) {
    if (this._restoring || !key) return;
    if (this.activeDragKey === key) return;
    this.lastPushKey = null;
    this.activeDragKey = key;
  }

  endDrag(key = null) {
    if (!key || this.activeDragKey === key) {
      this.activeDragKey = null;
    }
    if (!key || this.lastPushKey === key) {
      this.lastPushKey = null;
    }
  }

  captureSnapshot(mutatedMaskKinds = null) {
    const prevMasks = this.current()?.masks || null;
    const srcMasks = state.project.asset_overrides?.masks_b64 || {};
    const mutatedSet = Array.isArray(mutatedMaskKinds)
      ? new Set(mutatedMaskKinds)
      : (mutatedMaskKinds instanceof Set ? mutatedMaskKinds : null);

    const masks = {};
    for (const kind of ["cavity", "emissive", "team"]) {
      if (mutatedSet && !mutatedSet.has(kind) && prevMasks?.[kind]) {
        // Exact object-reference sharing for untouched mask channels
        masks[kind] = prevMasks[kind];
      } else {
        const sub = srcMasks[kind] || {};
        masks[kind] = {
          top: sub.top ?? null,
          side: sub.side ?? null,
          front: sub.front ?? null,
          back: sub.back ?? null
        };
      }
    }

    return {
      pipeline_preset: clone(state.project.pipeline_preset),
      preflight: clone(state.project.asset_overrides.preflight),
      parts: clone(state.project.asset_overrides.parts || []),
      layers: clone(state.project.asset_overrides.layers || []),
      sockets: clone(state.project.asset_overrides.sockets || []),
      recoil_by_part: clone(state.project.asset_overrides.recoil_by_part || {}),
      slice_patches: state.project.asset_overrides.slice_patches ? clone(state.project.asset_overrides.slice_patches) : null,
      masks,
      selectedPartId: state.selectedPartId,
      selectedSocketId: state.selectedSocketId
    };
  }

  push(coalesceKey = null, coalesceWindowMs = 500, mutatedMaskKinds = []) {
    if (this._restoring || !hasActiveAssetSource()) return;
    const snap = this.captureSnapshot(mutatedMaskKinds);
    const now = Date.now();

    if (this.index < 0) {
      this.stack = [snap];
      this.index = 0;
      this.lastPushKey = coalesceKey;
      this.lastPushTime = now;
      this.updateButtons();
      return;
    }

    const canCoalesce = Boolean(
      coalesceKey &&
      this.lastPushKey === coalesceKey &&
      this.index > 0 &&
      (this.activeDragKey === coalesceKey || (now - this.lastPushTime) <= coalesceWindowMs)
    );

    if (canCoalesce) {
      this.stack[this.index] = snap;
      this.lastPushTime = now;
      this.updateButtons();
      return;
    }

    // Truncate redo branch
    if (this.index < this.stack.length - 1) {
      this.stack.length = this.index + 1;
    }

    this.stack.push(snap);
    this.index = this.stack.length - 1;
    while (this.stack.length > this.maxSteps) {
      this.stack.shift();
      this.index--;
    }

    this.lastPushKey = coalesceKey;
    this.lastPushTime = now;
    this.updateButtons();
  }

  async undo() {
    if (!this.canUndo() || this._restoring) return;
    const prevSnap = this.stack[this.index];
    this.index--;
    const nextSnap = this.stack[this.index];
    this.lastPushKey = null;
    this.activeDragKey = null;
    this.updateButtons();
    await this._restoreSnapshot(prevSnap, nextSnap, "undo");
  }

  async redo() {
    if (!this.canRedo() || this._restoring) return;
    const prevSnap = this.stack[this.index];
    this.index++;
    const nextSnap = this.stack[this.index];
    this.lastPushKey = null;
    this.activeDragKey = null;
    this.updateButtons();
    await this._restoreSnapshot(prevSnap, nextSnap, "redo");
  }

  async _restoreSnapshot(prevSnap, nextSnap, dir) {
    if (!nextSnap) return;
    this._restoring = true;
    try {
      const zeroMs = canApplyZeroMsUndoSync(prevSnap, nextSnap);
      if (zeroMs) {
        state.project.asset_overrides.layers = normalizeLayers(nextSnap.layers);
        state.project.asset_overrides.sockets = normalizeSocketsList(nextSnap.sockets);
        state.project.asset_overrides.recoil_by_part = normalizeRecoilByPart(nextSnap.recoil_by_part);
        const selId = nextSnap.selectedPartId;
        if (selId && (selId === "base_hull" || findLayerById(selId) || findCutPartById(selId) || findScultaPartById(selId))) {
          state.selectedPartId = selId;
        } else {
          state.selectedPartId = "base_hull";
        }
        const sockId = nextSnap.selectedSocketId;
        state.selectedSocketId = (sockId && state.project.asset_overrides.sockets.some((s) => s.id === sockId))
          ? sockId
          : null;
        for (const layer of state.project.asset_overrides.layers) {
          applyLayerLiveTransform(layer);
        }
        syncControlsFromProject();
        syncSocketsToViewport();
        syncArticulationControlsState();
        renderPartsList();
        renderSelectedPartEditor();
        syncLayerXyDragButton();
        markDirty(true);
        showToast(t(dir === "undo" ? "toast_undo" : "toast_redo"), "info", 1800);
        return;
      }

      const preflightChanged = JSON.stringify(prevSnap?.preflight) !== JSON.stringify(nextSnap.preflight);
      const masksChanged = !masksEqualByRef(prevSnap?.masks, nextSnap.masks);

      state.project.pipeline_preset = { ...clone(DEFAULT_PIPELINE_PRESET), ...clone(nextSnap.pipeline_preset) };
      state.project.asset_overrides.preflight = clone(nextSnap.preflight);
      state.project.asset_overrides.parts = normalizePartRegions(nextSnap.parts);
      state.project.asset_overrides.layers = normalizeLayers(nextSnap.layers);
      state.project.asset_overrides.sockets = normalizeSocketsList(nextSnap.sockets);
      state.project.asset_overrides.recoil_by_part = normalizeRecoilByPart(nextSnap.recoil_by_part);
      state.project.asset_overrides.slice_patches = nextSnap.slice_patches ? clone(nextSnap.slice_patches) : null;
      state.project.asset_overrides.masks_b64 = normalizeMasksMap(nextSnap.masks);

      const selId = nextSnap.selectedPartId;
      if (selId && (selId === "base_hull" || findLayerById(selId) || findCutPartById(selId) || findScultaPartById(selId))) {
        state.selectedPartId = selId;
      } else {
        state.selectedPartId = "base_hull";
      }
      const sockId = nextSnap.selectedSocketId;
      state.selectedSocketId = (sockId && state.project.asset_overrides.sockets.some((s) => s.id === sockId))
        ? sockId
        : null;

      if (preflightChanged && hasFourViewPreviewSource(state.project.source_path)) {
        await refreshFourViews(state.project.asset_overrides.masks_b64);
      } else if (masksChanged && inspector) {
        await inspector.loadMasksFromB64(state.project.asset_overrides.masks_b64);
      } else if (inspector) {
        inspector.setPartsState(state.project.asset_overrides.parts, state.selectedPartId);
      }

      syncControlsFromProject();
      syncSocketsToViewport();
      syncPartVisibilityToViewport();
      syncArticulationControlsState();
      renderPartsList();
      renderSelectedPartEditor();
      syncLayerXyDragButton();
      sliceEditor?.syncToolbarUI?.();
      markDirty(true);
      schedulePreviewBuild("draft");
      showToast(t(dir === "undo" ? "toast_undo" : "toast_redo"), "info", 1800);
    } finally {
      this._restoring = false;
    }
  }
}

const history = new HistoryManager(45);

// ==================== MOBILE SHELL & VIEWPORT STATE ====================

const MOBILE_MEDIA_QUERY = window.matchMedia ? window.matchMedia("(max-width: 1024px)") : null;
const COARSE_POINTER_MEDIA_QUERY = window.matchMedia ? window.matchMedia("(pointer: coarse)") : null;
let _canvasSyncTimer = null;

function isMobileViewport() {
  return MOBILE_MEDIA_QUERY ? MOBILE_MEDIA_QUERY.matches : window.innerWidth <= 1024;
}

function scheduleCanvasSync() {
  const doSync = () => {
    if (viewport) {
      if (typeof viewport.resize === "function") viewport.resize();
      else {
        viewport._resizeCanvas?.();
        viewport.requestRender?.();
      }
    }
    inspector?.renderAll?.();
    desktopUx?.syncInsets?.();
  };
  requestAnimationFrame(doSync);
  if (_canvasSyncTimer) clearTimeout(_canvasSyncTimer);
  _canvasSyncTimer = setTimeout(doSync, 240);
}

function setMobileTopbarActionsOpen(open) {
  const topbar = document.querySelector(".topbar");
  const moreBtn = document.getElementById("mobile-topbar-more-btn");
  const next = Boolean(open && isMobileViewport());
  topbar?.classList.toggle("mobile-actions-open", next);
  if (moreBtn) {
    moreBtn.setAttribute("aria-expanded", next ? "true" : "false");
  }
}

function syncMobileDockActive() {
  const sheet = isMobileViewport() ? (state.mobileSheet || "none") : "none";
  const stageTab = state.stageMode === "4view" ? "4view" : "3d";
  document.querySelectorAll("#mobile-dock [data-mobile-tab]").forEach((btn) => {
    const tab = btn.dataset.mobileTab;
    const isActive = sheet !== "none" ? tab === sheet : tab === stageTab;
    btn.classList.toggle("active", isActive);
    btn.setAttribute("aria-pressed", isActive ? "true" : "false");
  });
}

function setMobileSheet(sheet) {
  const allowed = new Set(["none", "library", "parts", "params"]);
  const next = isMobileViewport() && allowed.has(sheet) ? sheet : "none";
  if (next !== "parts") {
    closeMobilePartDrill();
  }
  if (next === "params") {
    const activeParamTab = document.querySelector("#param-tabs .param-tab.active")?.dataset.paramTab;
    if (!activeParamTab || activeParamTab === "parts") {
      switchParamTab("geometry");
    }
  }
  state.mobileSheet = next;
  const appShell = document.querySelector(".app-shell");
  if (appShell) {
    appShell.dataset.mobileSheet = next;
  }
  setMobileTopbarActionsOpen(false);
  syncMobileDockActive();
  scheduleCanvasSync();
}

// ==================== v3.0 Z-STACK RAIL, MOBILE DRAWER, ET & DRILL HELPERS ====================

function getPartDisplayColor(partId, fallbackColor = "#38b2ac") {
  const id = String(partId || "");
  if (id === "base_hull") return "#8b97a8";
  const cut = findCutPartById(id);
  if (cut?.color) return cut.color;
  const layer = findLayerById(id);
  if (layer?.color) return layer.color;
  const sc = findScultaPartById(id);
  if (sc?.color) return sc.color;

  try {
    const { ordered } = buildPartsHierarchy();
    let colorIdx = 0;
    for (const { node } of ordered) {
      const isStaticBase = node.isRoot || (node.nodeKind === "sculta_root" && node.motion?.mode === "static");
      const col = isStaticBase ? "#8b97a8" : PART_COLORS[(colorIdx++) % PART_COLORS.length];
      if (node.id === id) return col;
    }
  } catch (_) {}

  return fallbackColor || "#38b2ac";
}

function syncZRailUI(z, maxZ, opts = {}) {
  const rail = document.getElementById("vp-zrail");
  const metrics = viewport?.getZRailMetrics?.() || null;
  const resolvedMaxZ = Math.max(1, Number(maxZ ?? metrics?.maxZ ?? viewport?.maxZ) || 1);
  const resolvedZ = clampNum(
    z ?? metrics?.zCutaway ?? viewport?.zCutaway ?? resolvedMaxZ,
    1,
    resolvedMaxZ,
    resolvedMaxZ
  );

  if (rail) {
    rail.setAttribute("aria-valuemin", "1");
    rail.setAttribute("aria-valuemax", String(resolvedMaxZ));
    rail.setAttribute("aria-valuenow", String(resolvedZ));
    rail.classList.toggle("is-sliced", resolvedZ < resolvedMaxZ);

    const readout = document.getElementById("vp-zrail-readout");
    if (readout) {
      readout.textContent = `${resolvedZ}/${resolvedMaxZ}`;
    }

    const warnBtn = document.getElementById("vp-zrail-patch-warn");
    if (warnBtn) {
      const pState = state.lastPatchStatus?.state || "none";
      const hasAnyPatch = Boolean(
        state.project?.asset_overrides?.slice_patches?.slices?.length > 0
      );
      warnBtn.hidden = !(hasAnyPatch && (pState === "mismatch_offset" || pState === "mismatch_grid"));
    }

    const pct = resolvedMaxZ <= 1 ? 100 : ((resolvedZ - 1) / (resolvedMaxZ - 1)) * 100;
    const fillEl = document.getElementById("vp-zrail-fill");
    if (fillEl) {
      fillEl.style.height = `${pct.toFixed(2)}%`;
    }
    const thumbEl = document.getElementById("vp-zrail-thumb");
    if (thumbEl) {
      thumbEl.style.bottom = `${pct.toFixed(2)}%`;
    }

    const ticksEl = document.getElementById("vp-zrail-ticks");
    const parts = Array.isArray(metrics?.parts) ? metrics.parts : [];
    if (ticksEl) {
      ticksEl.innerHTML = "";
      for (const p of parts) {
        if (!p || p.id === "base_hull") continue;
        const z0 = Number(p.z0);
        if (!(z0 > 0 && z0 < resolvedMaxZ)) continue;
        const tick = document.createElement("div");
        tick.className = "vp-zrail-tick";
        tick.style.bottom = `${((z0 / resolvedMaxZ) * 100).toFixed(2)}%`;
        tick.style.background = getPartDisplayColor(p.id, p.color || "#38b2ac");
        if (p.name || p.id) tick.title = String(p.name || p.id);
        ticksEl.appendChild(tick);
      }
    }

    const bandEl = document.getElementById("vp-zrail-part-band");
    if (bandEl) {
      const selId = state.selectedPartId;
      const selMetric = selId ? parts.find((p) => p && p.id === selId) : null;
      if (selMetric) {
        const z0 = clampNum(selMetric.z0, 0, resolvedMaxZ, 0);
        const z1 = clampNum(selMetric.z1, 0, resolvedMaxZ, 0);
        if (z1 > z0) {
          bandEl.style.bottom = `${((z0 / resolvedMaxZ) * 100).toFixed(2)}%`;
          bandEl.style.height = `${(((z1 - z0) / resolvedMaxZ) * 100).toFixed(2)}%`;
          bandEl.style.background = getPartDisplayColor(selMetric.id, selMetric.color || "#38b2ac");
          bandEl.hidden = false;
        } else {
          bandEl.hidden = true;
        }
      } else {
        bandEl.hidden = true;
      }
    }
  }

  const dragging = opts.dragging !== undefined ? Boolean(opts.dragging) : Boolean(state.zRailDragging);
  const active = dragging || (resolvedZ < resolvedMaxZ);
  if (active) {
    const topOverlay = viewport?.getBakedSliceOverlayForTop?.(resolvedZ) || null;
    inspector?.setCrossViewZ?.({
      active: true,
      z: resolvedZ,
      maxZ: resolvedMaxZ,
      dragging,
      topOverlay
    });
  } else {
    inspector?.setCrossViewZ?.({
      active: false,
      z: resolvedZ,
      maxZ: resolvedMaxZ,
      dragging: false,
      topOverlay: null
    });
  }
}

function applyZRailInsetToViewInsets(left = 0, right = 0) {
  const rawLeft = Math.max(0, Math.round(Number(left) || 0));
  const rawRight = Math.max(0, Math.round(Number(right) || 0));
  if (isMobileViewport()) {
    return { left: rawLeft, right: rawRight };
  }
  const railEl = document.getElementById("vp-zrail");
  const appShell = document.querySelector(".app-shell");
  const vpPane = document.querySelector(".viewport-pane");
  const fsHiddenControls =
    appShell?.classList.contains("is-fullscreen-mode") &&
    !vpPane?.classList.contains("vp-controls-open");
  const railVisible = Boolean(
    railEl &&
    !railEl.hidden &&
    !fsHiddenControls &&
    window.getComputedStyle(railEl).display !== "none"
  );
  if (!railVisible) {
    return { left: rawLeft, right: rawRight };
  }
  const railInset = railEl.offsetWidth > 0 ? Math.max(30, Math.round(railEl.offsetWidth)) : 30;
  const isRtl = document.documentElement.dir === "rtl";
  return {
    left: isRtl ? rawLeft : Math.max(rawLeft, railInset),
    right: isRtl ? Math.max(rawRight, railInset) : rawRight
  };
}

function syncVpPanelOffsetCssVar() {
  const wrap = document.getElementById("vp-canvas-wrap");
  if (!wrap) return;
  if (isMobileViewport()) {
    wrap.style.setProperty("--vp-panel-offset", "0px");
    return;
  }
  const appShell = document.querySelector(".app-shell");
  const vpPane = document.querySelector(".viewport-pane");
  const fsHiddenControls =
    appShell?.classList.contains("is-fullscreen-mode") &&
    !vpPane?.classList.contains("vp-controls-open");
  const openPanels = Array.from(document.querySelectorAll("#vp-panels .vp-panel:not([hidden])"));
  if (fsHiddenControls || openPanels.length === 0) {
    wrap.style.setProperty("--vp-panel-offset", "0px");
    return;
  }
  let maxW = 0;
  for (const p of openPanels) {
    const w = p.getBoundingClientRect().width || p.offsetWidth || 264;
    if (w > maxW) maxW = w;
  }
  wrap.style.setProperty("--vp-panel-offset", `${Math.max(0, Math.round(maxW + 8))}px`);
}

function updateViewportInsets() {
  syncVpPanelOffsetCssVar();
  if (desktopUx?.syncInsets) {
    desktopUx.syncInsets();
    syncVpPanelOffsetCssVar();
    return;
  }
  const wrap = document.getElementById("vp-canvas-wrap");
  if (!wrap) return;
  const { left, right } = applyZRailInsetToViewInsets(0, 0);
  viewport?.setViewInsets?.({ left: 0, right: 0 });
  wrap.style.setProperty("--vp-inset-left", `${left}px`);
  wrap.style.setProperty("--vp-inset-right", `${right}px`);
}

function updateViewportPanelBadges() {
  const btnShading = document.getElementById("btn-vp-panel-shading");
  const btnOverlays = document.getElementById("btn-vp-panel-overlays");
  const dotShading = document.getElementById("vp-dot-shading");
  const dotOverlays = document.getElementById("vp-dot-overlays");
  const mobDotShading = document.getElementById("vp-mob-dot-shading");
  const mobDotOverlays = document.getElementById("vp-mob-dot-overlays");
  const btnResetOverlays = document.getElementById("btn-vp-reset-overlays");

  if (state.pipEnabled) {
    if (btnOverlays && !btnOverlays.classList.contains("has-changes")) {
      btnOverlays.classList.add("has-changes");
    }
    if (btnResetOverlays && btnResetOverlays.disabled) {
      btnResetOverlays.disabled = false;
    }
  }

  const shadingChanged = Boolean(
    btnShading?.classList.contains("has-changes") || dotShading?.classList.contains("active")
  );
  const overlaysChanged = Boolean(
    state.pipEnabled || btnOverlays?.classList.contains("has-changes")
  );

  if (dotOverlays && dotOverlays.classList.contains("active") !== overlaysChanged) {
    dotOverlays.classList.toggle("active", overlaysChanged);
  }

  if (mobDotShading) {
    mobDotShading.classList.toggle("active", shadingChanged);
    mobDotShading.closest(".vp-mob-tab-btn")?.classList.toggle("has-changes", shadingChanged);
  }
  if (mobDotOverlays) {
    mobDotOverlays.classList.toggle("active", overlaysChanged);
    mobDotOverlays.closest(".vp-mob-tab-btn")?.classList.toggle("has-changes", overlaysChanged);
  }
}

function setPipEnabledUI(enabled) {
  const next = Boolean(enabled);
  state.pipEnabled = next;
  viewport?.setPipEnabled?.(next);
  const lens = document.getElementById("vp-pip-lens");
  if (lens) lens.hidden = !next;
  const toggleBtn = document.getElementById("vp-pip-toggle");
  if (toggleBtn) {
    toggleBtn.classList.toggle("active", next);
    toggleBtn.setAttribute("aria-pressed", next ? "true" : "false");
  }
  desktopUx?.refreshBadges?.();
  updateViewportPanelBadges();
}

function resetOverlaysPanel() {
  if (state.pipEnabled) {
    setPipEnabledUI(false);
  }
}

function setCompareABActive(active) {
  const btn = document.getElementById("btn-vp-compare-ab");
  const badge = document.getElementById("vp-compare-badge");
  if (active) {
    const ok = Boolean(viewport?.setCompareAB?.(true));
    if (ok) {
      if (btn) btn.classList.add("active");
      if (badge) badge.hidden = false;
    }
    return ok;
  }
  viewport?.setCompareAB?.(false);
  if (btn) btn.classList.remove("active");
  if (badge) badge.hidden = true;
  return false;
}

function setMobileVpDrawerTab(tab) {
  const allowed = new Set(["view", "motion", "shading", "overlays"]);
  const next = allowed.has(tab) ? tab : "view";
  const vpPane = document.querySelector(".viewport-pane");
  if (vpPane) {
    vpPane.dataset.vpMobTab = next;
  }
  document.querySelectorAll("#vp-mobile-drawer-tabs [data-vp-mob-tab]").forEach((btn) => {
    const isActive = btn.dataset.vpMobTab === next;
    btn.classList.toggle("active", isActive);
    btn.setAttribute("aria-selected", isActive ? "true" : "false");
  });
  scheduleCanvasSync();
}

function setMobileMapMenuOpen(open, { returnFocus = false } = {}) {
  const btn = document.getElementById("btn-mobile-map-mode");
  const menu = document.getElementById("vp-mobile-map-menu");
  const next = Boolean(open && menu);
  if (menu) menu.hidden = !next;
  if (btn) {
    btn.setAttribute("aria-expanded", next ? "true" : "false");
    if (!next && returnFocus) btn.focus?.();
  }
}

function setMapMode(mode = "final") {
  const allowed = new Set(["final", "diffuse", "normal", "emissive", "team"]);
  const next = allowed.has(mode) ? mode : "final";
  state.mapMode = next;
  viewport?.setMapMode?.(next);

  document.querySelectorAll("#vp-map-modes .seg-btn[data-map-mode]").forEach((b) => {
    const active = b.dataset.mapMode === next;
    b.classList.toggle("active", active);
    b.setAttribute("aria-pressed", active ? "true" : "false");
  });

  document.querySelectorAll("#vp-mobile-map-menu [data-mob-map-mode]").forEach((b) => {
    const active = b.dataset.mobMapMode === next;
    b.classList.toggle("active", active);
    b.setAttribute("aria-checked", active ? "true" : "false");
  });

  const mobBtn = document.getElementById("btn-mobile-map-mode");
  if (mobBtn) mobBtn.dataset.mapActive = next;

  const mobLabel = document.getElementById("vp-mob-map-label");
  if (mobLabel) {
    const i18nKey = `map_${next}_short`;
    mobLabel.dataset.i18n = i18nKey;
    mobLabel.textContent = t(i18nKey);
  }

  desktopUx?.refreshBadges?.();
  updateViewportPanelBadges();
}

function setSubbarMenuOpen(menuKey, open, { returnFocus = false } = {}) {
  const defs = {
    cav: {
      btn: document.getElementById("btn-cav-actions-menu"),
      menu: document.getElementById("cav-actions-menu")
    },
    et: {
      btn: document.getElementById("btn-et-actions-menu"),
      menu: document.getElementById("et-actions-menu")
    }
  };
  const target = defs[menuKey];
  if (!target?.menu) return;
  const next = Boolean(open);
  if (next) {
    const otherKey = menuKey === "cav" ? "et" : "cav";
    const other = defs[otherKey];
    if (other?.menu) other.menu.hidden = true;
    other?.btn?.setAttribute("aria-expanded", "false");
  }
  target.menu.hidden = !next;
  target.btn?.setAttribute("aria-expanded", next ? "true" : "false");
  if (!next && returnFocus) {
    target.btn?.focus?.();
  }
}

function deriveEtChannelAndAction(etTool, fallbackChannel = state.etChannel || "team") {
  switch (etTool) {
    case "eraser":
      return { channel: fallbackChannel === "emissive" ? "emissive" : "team", action: "eraser", tool: "eraser" };
    case "em_add":
      return { channel: "emissive", action: "add", tool: "em_add" };
    case "em_erase":
      return { channel: "emissive", action: "erase", tool: "em_erase" };
    case "eyedrop_emissive":
      return { channel: "emissive", action: "eyedrop", tool: "eyedrop_emissive" };
    case "tm_add":
      return { channel: "team", action: "add", tool: "tm_add" };
    case "tm_erase":
      return { channel: "team", action: "erase", tool: "tm_erase" };
    case "eyedrop_team":
    default:
      return { channel: "team", action: "eyedrop", tool: "eyedrop_team" };
  }
}

function resolveEtToolFromChannelAction(channel, action) {
  if (action === "eraser") return "eraser";
  const ch = channel === "emissive" ? "emissive" : "team";
  if (ch === "emissive") {
    if (action === "add") return "em_add";
    if (action === "erase") return "em_erase";
    return "eyedrop_emissive";
  }
  if (action === "add") return "tm_add";
  if (action === "erase") return "tm_erase";
  return "eyedrop_team";
}

function syncEtToolUI(etTool) {
  const { channel, action, tool } = deriveEtChannelAndAction(etTool, state.etChannel);
  state.etChannel = channel;
  state.etAction = action;
  state.etTool = tool;

  document.querySelectorAll("#et-channel-group [data-et-channel]").forEach((btn) => {
    const isAct = btn.dataset.etChannel === channel;
    btn.classList.toggle("active", isAct);
    btn.setAttribute("aria-pressed", isAct ? "true" : "false");
  });
  document.querySelectorAll("#et-action-group [data-et-action]").forEach((btn) => {
    const isAct = btn.dataset.etAction === action;
    btn.classList.toggle("active", isAct);
    btn.setAttribute("aria-pressed", isAct ? "true" : "false");
  });
  document.querySelectorAll("[data-et-tool]").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.etTool === tool);
  });

  const eyedropReadout = document.getElementById("eyedrop-readout");
  if (eyedropReadout) {
    eyedropReadout.hidden = action !== "eyedrop";
  }

  const subbarEt = document.querySelector('[data-subbar="emissive_team"]');
  if (subbarEt) {
    subbarEt.dataset.etTool = tool;
    subbarEt.dataset.etChannel = channel;
    subbarEt.dataset.etAction = action;
    subbarEt.classList.toggle("is-eyedrop", action === "eyedrop");
  }

  inspector?.setEtTool?.(tool);
}

function openMobilePartDrill(partId, partNameOverride = null) {
  if (!isMobileViewport()) return;
  const targetId = partId || state.selectedPartId || "base_hull";
  state.selectedPartId = targetId;

  let resolvedName = partNameOverride;
  if (!resolvedName) {
    const match = buildPartsHierarchy().ordered.find((x) => x.node.id === targetId);
    resolvedName = match?.node?.name || (targetId === "base_hull" ? t("part_base_hull") : targetId);
  }

  renderPartsList();
  renderSelectedPartEditor();
  syncLayerXyDragButton();
  inspector?.setPartsState?.(state.project.asset_overrides.parts, state.selectedPartId);
  syncZRailUI();

  const partsPane = document.getElementById("parts-pane");
  const drillHeader = document.getElementById("mobile-part-drill-header");
  const drillTitle = document.getElementById("mobile-part-drill-title");
  const drillHost = document.getElementById("mobile-part-drill-host");
  const editorSection = document.getElementById("part-editor-section");

  if (editorSection && drillHost && editorSection.parentElement !== drillHost) {
    drillHost.appendChild(editorSection);
  }
  if (drillTitle) drillTitle.textContent = resolvedName;
  if (drillHeader) drillHeader.hidden = false;
  if (drillHost) drillHost.hidden = false;
  if (partsPane) partsPane.classList.add("is-drill-detail");
  state.mobilePartDrillOpen = true;
}

function closeMobilePartDrill() {
  const partsPane = document.getElementById("parts-pane");
  const drillHeader = document.getElementById("mobile-part-drill-header");
  const drillHost = document.getElementById("mobile-part-drill-host");
  const editorSection = document.getElementById("part-editor-section");
  const tabParts = document.getElementById("tab-parts");

  if (partsPane) partsPane.classList.remove("is-drill-detail");
  if (drillHeader) drillHeader.hidden = true;
  if (drillHost) drillHost.hidden = true;
  if (editorSection && tabParts && editorSection.parentElement !== tabParts) {
    const inpaintSec = tabParts.querySelector('[data-section-key="inpaint"]');
    if (inpaintSec && inpaintSec.parentElement === tabParts) {
      inpaintSec.insertAdjacentElement("afterend", editorSection);
    } else {
      tabParts.appendChild(editorSection);
    }
  }
  state.mobilePartDrillOpen = false;
}

function setStageMode(mode) {
  const allowed = new Set(["split", "3d", "4view"]);
  const next = allowed.has(mode) ? mode : "3d";
  state.stageMode = next;
  if (next !== "4view") {
    state.fullStageExpanded = false;
  }

  document.querySelectorAll("#workspace-mode-tabs .seg-btn").forEach((b) => {
    b.classList.toggle("active", b.dataset.stageMode === next);
  });
  const stageBody = document.getElementById("stage-body");
  if (stageBody) {
    stageBody.dataset.mode = next;
  }
  syncMobileDockActive();
  syncDesktopFocusUI();
  scheduleCanvasSync();
}

const VALID_FOCUS_VIEWS = new Set(["all", "top", "side", "front", "back"]);

function syncDesktopFocusUI() {
  const focus = VALID_FOCUS_VIEWS.has(state.desktopFocusView) ? state.desktopFocusView : "all";
  state.desktopFocusView = focus;
  const isExpanded = Boolean(state.fullStageExpanded);

  const grid = document.getElementById("fourview-grid");
  if (grid) {
    grid.dataset.focusView = focus;
  }

  const bar = document.getElementById("desktop-view-focus-bar");
  if (bar) {
    bar.hidden = focus === "all";
  }

  document.querySelectorAll("#desktop-focus-switcher [data-focus-view]").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.focusView === focus);
  });

  const tipKey = isExpanded ? "view_collapse_tip" : "view_expand_tip";
  const tipLabel = t(tipKey);
  document.querySelectorAll(".view-expand-btn[data-expand-view]").forEach((btn) => {
    const isFocused = btn.dataset.expandView === focus;
    btn.setAttribute("aria-pressed", isFocused ? "true" : "false");
    btn.classList.toggle("is-expanded", isFocused && isExpanded);
    btn.dataset.i18nTitle = tipKey;
    btn.title = tipLabel;
  });

  const fullBtn = document.getElementById("btn-focus-fullstage");
  if (fullBtn) {
    const labelKey = isExpanded ? "view_restore_split" : "view_expand_fullstage";
    fullBtn.classList.toggle("active", isExpanded);
    fullBtn.setAttribute("aria-pressed", isExpanded ? "true" : "false");
    fullBtn.dataset.i18n = labelKey;
    fullBtn.textContent = t(labelKey);
  }
}

function setDesktopFocusView(viewName, { autoFit = true } = {}) {
  const next = VALID_FOCUS_VIEWS.has(viewName) ? viewName : "all";
  if (next === "all") {
    state.desktopFocusView = "all";
    if (state.fullStageExpanded) {
      state.fullStageExpanded = false;
      setStageMode(state.prevStageModeBeforeExpand || "split");
    }
    syncDesktopFocusUI();
    requestAnimationFrame(() => inspector?.resetZoom?.(null));
    return;
  }
  state.desktopFocusView = next;
  syncDesktopFocusUI();
  inspector?.setActiveView?.(next);
  if (autoFit) {
    requestAnimationFrame(() => inspector?.resetZoom?.(next));
  }
}

function toggleExpandView(viewName) {
  const target = VALID_FOCUS_VIEWS.has(viewName) && viewName !== "all" ? viewName : "top";
  if (state.desktopFocusView !== target) {
    setDesktopFocusView(target, { autoFit: true });
    return;
  }
  if (state.stageMode !== "4view") {
    state.prevStageModeBeforeExpand = state.stageMode || "split";
    state.fullStageExpanded = true;
    setStageMode("4view");
    syncDesktopFocusUI();
    requestAnimationFrame(() => inspector?.resetZoom?.(target));
    return;
  }
  if (state.fullStageExpanded) {
    state.fullStageExpanded = false;
    state.desktopFocusView = "all";
    setStageMode(state.prevStageModeBeforeExpand || "split");
    syncDesktopFocusUI();
    requestAnimationFrame(() => inspector?.resetZoom?.(null));
    return;
  }
  setDesktopFocusView("all");
}

function exitFullStageExpand() {
  if (!state.fullStageExpanded) return false;
  state.fullStageExpanded = false;
  state.desktopFocusView = "all";
  setStageMode(state.prevStageModeBeforeExpand || "split");
  syncDesktopFocusUI();
  requestAnimationFrame(() => inspector?.resetZoom?.(null));
  return true;
}

function syncPolyActionBar(polyState = lastPolyState) {
  lastPolyState = {
    active: Boolean(polyState?.active),
    count: Number(polyState?.count || 0),
    canClose: Boolean(polyState?.canClose)
  };
  const bar = document.getElementById("poly-action-bar");
  const countEl = document.getElementById("poly-pt-count");
  const closeBtn = document.getElementById("btn-poly-close");
  if (bar) bar.hidden = !lastPolyState.active;
  if (countEl) countEl.textContent = t("poly_pts_count", { count: lastPolyState.count });
  if (closeBtn) closeBtn.disabled = !lastPolyState.canClose;
}

function syncMaskShapeUI(shape) {
  const next = (shape === "wand" || shape === "rect" || shape === "polygon") ? shape : "brush";
  document.querySelectorAll("button[data-mask-shape]").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.maskShape === next);
  });
  const isShapeFill = next === "rect" || next === "polygon";
  const isWand = next === "wand";
  const subbar = document.querySelector(".insp-subbar");
  if (subbar) {
    subbar.dataset.maskShape = next;
    subbar.classList.toggle("is-shape-fill", isShapeFill);
  }
  document.querySelectorAll(".mask-brush-size-wrap").forEach((el) => {
    el.hidden = isWand;
    el.classList.toggle("is-shape-fill", isShapeFill);
  });
  document.querySelectorAll(".mask-wand-tol-wrap").forEach((el) => {
    el.hidden = !isWand;
  });
}

function syncMobileStageHint() {
  const hint = document.getElementById("stage-hint");
  if (!hint) return;
  const isCoarse = Boolean(COARSE_POINTER_MEDIA_QUERY?.matches);
  const key = isCoarse ? "mob_viewport_hint_touch" : "viewport_hint";
  hint.dataset.i18n = key;
  hint.textContent = t(key);
}

function syncMobilePartsBadge(countStr) {
  const badge = document.getElementById("mob-parts-badge");
  if (badge) {
    badge.textContent = String(countStr);
  }
}

// ==================== TOASTS & API HELPERS ====================

function showToast(msg, kind = "info", durationMs = 3200) {
  const stack = document.getElementById("toast-stack");
  if (!stack) return;
  const el = document.createElement("div");
  el.className = `toast${kind === "error" ? " error" : kind === "warn" ? " warn" : ""}`;
  el.textContent = msg;
  stack.appendChild(el);
  setTimeout(() => {
    el.style.opacity = "0";
    el.style.transition = "opacity 0.2s ease";
    setTimeout(() => el.remove(), 220);
  }, durationMs);
}

async function apiJson(url, options = {}) {
  const res = await fetch(url, options);
  if (!res.ok) {
    let detail = `HTTP ${res.status}`;
    try {
      const errData = await res.json();
      detail = errData.detail || errData.error || detail;
    } catch (_) {}
    throw new Error(detail);
  }
  return res.json();
}

function markDirty(isDirty = true) {
  state.dirty = isDirty;
  const dot = document.getElementById("dirty-dot");
  if (dot) dot.classList.toggle("visible", isDirty);
  document.body.classList.toggle("is-dirty", Boolean(isDirty));
}

function setBuildingUI(busy, timingText = null, isErr = false) {
  state.isBuilding = busy;
  const dot = document.getElementById("status-dot");
  const txt = document.getElementById("timing-text");
  if (dot) {
    dot.classList.toggle("busy", busy);
    dot.classList.toggle("err", !!isErr);
  }
  if (txt) {
    if (busy) txt.textContent = t("building_status");
    else if (timingText !== null) txt.textContent = timingText;
  }
}

// ==================== SYNC PROJECT <-> CONTROLS ====================

const PERCENT_PARAMS = new Set([
  "rounding", "bevel", "photo_hull_strength", "ao_strength", "light_strength",
  "rim_strength", "emissive_luma_min", "emissive_sat_min", "team_sat_min", "team_val_min"
]);

function updatePhotoHullControlsState() {
  const row = document.getElementById("photo-hull-strength-row");
  if (row) {
    row.classList.toggle("is-muted", !state.project.pipeline_preset.photo_hull_enabled);
  }
}

function getFactionTeamLabel(factionKey, cfg) {
  const lang = getLang();
  if (lang === "en") {
    return cfg?.label_en || t(`chip_faction_${factionKey}`);
  }
  return cfg?.label_ar || t(`chip_faction_${factionKey}`);
}

function renderFactionTeamChips() {
  const wrap = document.getElementById("faction-team-chips");
  if (!wrap) return;
  const entries = Object.entries(state.factionTeamsMap);
  if (entries.length === 0) return;

  wrap.innerHTML = "";
  for (const [key, cfg] of entries) {
    const color = cfg.color || FALLBACK_FACTION_TEAMS[key]?.color || `hsl(${cfg.team_hue ?? 200}, 82%, 55%)`;
    const label = getFactionTeamLabel(key, cfg);
    const btn = document.createElement("button");
    btn.className = "faction-chip";
    btn.type = "button";
    btn.dataset.factionTeam = key;
    btn.style.setProperty("--chip-color", color);
    btn.title = `${label} · Hue ${Math.round(Number(cfg.team_hue ?? 0))}° ±${Math.round(Number(cfg.team_hue_tol ?? 22))}°`;

    const dot = document.createElement("span");
    dot.className = "faction-chip-dot";
    dot.style.background = color;

    const span = document.createElement("span");
    span.className = "faction-chip-label";
    span.textContent = label;

    btn.appendChild(dot);
    btn.appendChild(span);
    wrap.appendChild(btn);
  }
  updateActiveFactionChip();
}

function updateActiveFactionChip() {
  const p = state.project.pipeline_preset;
  document.querySelectorAll("#faction-team-chips .faction-chip").forEach((btn) => {
    const key = btn.dataset.factionTeam;
    const cfg = state.factionTeamsMap[key];
    if (!cfg) {
      btn.classList.remove("active");
      return;
    }
    const matches =
      !!p.team_enabled &&
      Math.abs(Number(p.team_hue) - Number(cfg.team_hue)) <= 2 &&
      Math.abs(Number(p.team_hue_tol) - Number(cfg.team_hue_tol)) <= 2 &&
      Math.abs(Number(p.team_sat_min) - Number(cfg.team_sat_min)) <= 0.02 &&
      Math.abs(Number(p.team_val_min) - Number(cfg.team_val_min)) <= 0.02;
    btn.classList.toggle("active", matches);
  });
}

function applyFactionTeamPreset(factionKey, { rebuild = true, dirty = true, toast = true } = {}) {
  const key = String(factionKey || "").toLowerCase();
  const cfg = state.factionTeamsMap[key] || FALLBACK_FACTION_TEAMS[key];
  if (!cfg) return;

  const p = state.project.pipeline_preset;
  p.team_enabled = true;
  p.team_hue = Number(cfg.team_hue);
  p.team_hue_tol = Number(cfg.team_hue_tol);
  p.team_sat_min = Number(cfg.team_sat_min);
  p.team_val_min = Number(cfg.team_val_min);

  syncControlsFromProject();
  if (dirty) {
    markDirty(true);
    history.push(null);
  }
  if (toast) {
    showToast(t("toast_faction_team", {
      label: getFactionTeamLabel(key, cfg),
      h: Math.round(p.team_hue)
    }));
  }
  if (rebuild) schedulePreviewBuild("draft");
}

function getPaletteCtx() {
  return {
    getPreset: () => state.project.pipeline_preset,
    getProject: () => state.project,
    getBundleDir: () => state.activeBundleDir,
    getPalettesMap: () => state.palettesMap,
    setPalettesMap: (m) => { state.palettesMap = m || {}; },
    getViewport: () => viewport,
    getLang,
    hasAsset: hasActiveAssetSource,
    onPresetMutated: (coalesceKey = null) => {
      markDirty(true);
      history.push(coalesceKey, 500);
      syncControlsFromProject();
      schedulePreviewBuild("draft");
    },
    apiJson,
    showToast,
    t
  };
}

function syncControlsFromProject() {
  const p = state.project.pipeline_preset;
  const pf = state.project.asset_overrides.preflight;

  // Top bar preset select
  const presetSel = document.getElementById("preset-select");
  if (presetSel && p.category) {
    if (state.presetsMap[p.category]) {
      presetSel.value = p.category;
    } else if (p.base_category && state.presetsMap[p.base_category]) {
      presetSel.value = p.base_category;
    }
  }
  syncPresetActionButtons();

  // Sliders, checkboxes, selects matching PARAM_CUSTOM_IDS[key] or id="p-<key>"
  for (const [key, val] of Object.entries(p)) {
    const el = getParamElement(key);
    if (!el) continue;
    if (el.type === "checkbox") {
      el.checked = !!val;
    } else if (el.type === "range") {
      if (key === "rounding" || key === "bevel" || key === "ao_strength" || key === "light_strength" || key === "rim_strength") {
        el.value = Math.round(Number(val) * 100);
      } else {
        el.value = Number(val);
      }
    } else {
      el.value = String(val);
    }
    updateParamReadout(key, val);
  }

  updatePhotoHullControlsState();

  // Team hue swatch & active faction chip highlight
  const hueSwatch = document.getElementById("team-hue-swatch");
  if (hueSwatch) {
    hueSwatch.style.background = `hsl(${p.team_hue || 0}, 80%, 52%)`;
  }
  updateActiveFactionChip();

  // Pre-Flight controls
  const cleanBgEl = document.getElementById("pf-clean-bg");
  const cleanHolesEl = document.getElementById("pf-clean-holes");
  const sideNoseEl = document.getElementById("pf-side-nose");
  if (cleanBgEl) cleanBgEl.checked = !!pf.clean_bg;
  if (cleanHolesEl) cleanHolesEl.checked = pf.clean_elevation_holes !== false;
  if (sideNoseEl) sideNoseEl.value = pf.side_nose || p.side_nose || "left";

  const offsets = pf.view_offsets || [[0, 0], [0, 0], [0, 0], [0, 0]];
  for (let i = 0; i < 4; i++) {
    const oEl = document.getElementById(`nudge-val-${i}`);
    if (oEl) {
      const pair = offsets[i] || [0, 0];
      oEl.textContent = `${pair[0]}, ${pair[1]}`;
    }
  }

  // Sync viewport helper params
  if (viewport) {
    viewport.setZScale(p.z_scale);
    viewport.setNormalConvention(p.normal_convention);
    viewport.setExportScale?.(Number(p.export_scale) || 1.0);
  }

  renderPartsList();
  renderSelectedPartEditor();
  syncLayerXyDragButton();
  syncFootprintControls(p, state.lastOrigSize);
  syncPaletteControls(getPaletteCtx());
  desktopUx?.refreshBadges?.();
  desktopUx?.syncSectionDefaults?.();
}

function updateParamReadout(key, val) {
  const el = document.getElementById(`v-${key}`);
  if (!el) return;
  const num = Number(val);
  if (key === "slice_count") el.textContent = `${Math.round(num)}`;
  else if (key === "z_scale" || key === "normal_smooth_sigma" || key === "cavity_contrast" || key === "cavity_enclosure") el.textContent = num.toFixed(2);
  else if (key === "thin_protect_px" || key === "shell_thickness" || key === "relief_depth_px" || key === "ao_radius") el.textContent = `${Math.round(num)} px`;
  else if (key === "light_azimuth" || key === "light_elevation" || key === "team_hue" || key === "team_hue_tol") el.textContent = `${Math.round(num)}°`;
  else if (PERCENT_PARAMS.has(key)) el.textContent = `${Math.round(num * 100)}%`;
  else el.textContent = String(val);
}

// ==================== SCULTA 3D MODE & ARTICULATION HELPERS ====================

function syncScultaPartsFromResponse(rawParts, preserveVisibility = true) {
  const prevVis = {};
  const prevMotion = {};
  if (preserveVisibility) {
    for (const p of state.scultaParts) {
      prevVis[p.id] = p.visible !== false;
      if (p.motion) prevMotion[p.id] = p.motion;
    }
  }
  const layerIds = new Set((state.project.asset_overrides?.layers || []).map((l) => l.id));
  const list = Array.isArray(rawParts) ? rawParts : [];
  return list
    .filter((p) => !layerIds.has(String(p.id || "")))
    .map((p, idx) => {
      const id = String(p.id || `part_${idx}`);
      const motion = (preserveVisibility && prevMotion[id])
        ? normalizeMotionSpec(prevMotion[id], p.motion_type || "static")
        : normalizeMotionSpec(p.motion, p.motion_type || "static");
      return {
        id,
        name: String(p.name || p.id || `Part ${idx + 1}`),
        motion_type: String(p.motion_type || deriveLegacyMotionType(motion)),
        motion,
        parent_id: p.parent_id ? String(p.parent_id) : null,
        source_kind: String(p.source_kind || "sculta_3d_glb"),
        slice_w: Number(p.slice_w || 0),
        slice_h: Number(p.slice_h || 0),
        slice_count: Number(p.slice_count || 0),
        slices_per_frame: Number(p.slices_per_frame || p.slice_count || 0),
        frame_count: Number(p.frame_count || 1),
        z_start: Number(p.z_start ?? p.z_offset ?? 0),
        z_end: Number(p.z_end ?? (Number(p.z_offset || 0) + Number(p.slices_per_frame || p.slice_count || 0))),
        z_offset: Number(p.z_offset ?? p.z_start ?? 0),
        pivot_xy: Array.isArray(p.pivot_xy) ? p.pivot_xy : [0, 0],
        attach_offset_xy: Array.isArray(p.attach_offset_xy) ? p.attach_offset_xy : [0, 0],
        visible: preserveVisibility && Object.prototype.hasOwnProperty.call(prevVis, id)
          ? prevVis[id]
          : true
      };
    });
}

function getScultaStatsSummary() {
  const trisRaw = Number(state.meshStats?.triangles ?? 0);
  const tris = Number.isFinite(trisRaw) ? trisRaw.toLocaleString("en-US") : "0";
  const partsCount = state.scultaParts.length > 0
    ? state.scultaParts.length
    : (Array.isArray(state.meshStats?.parts)
      ? state.meshStats.parts.length
      : Number(state.meshStats?.parts || 0));
  const voxelsRaw = Number(state.meshStats?.voxel_count ?? 0);
  const voxels = Number.isFinite(voxelsRaw) ? voxelsRaw.toLocaleString("en-US") : "0";
  return { tris, partsCount, voxels, trisRaw, voxelsRaw };
}

function updateScultaModeUI() {
  const isSculta = state.sourceMode === "sculta_3d_glb";
  const hasFourViewImage = hasFourViewPreviewSource(state.project.source_path);
  const scultaNo4view = Boolean(isSculta && !hasFourViewImage);

  const appShell = document.querySelector(".app-shell");
  if (appShell) {
    appShell.setAttribute("data-sculta-no-4view", String(scultaNo4view));
  }

  if (isMobileViewport() && scultaNo4view && state.stageMode === "4view") {
    setStageMode("3d");
  }

  const inlineGlb = document.getElementById("active-asset-glb");
  if (inlineGlb) inlineGlb.hidden = !isSculta;

  const partsPane = document.getElementById("parts-pane");
  if (partsPane) partsPane.classList.toggle("is-sculta-mode", isSculta);

  const partsBanner = document.getElementById("sculta-parts-banner");
  if (partsBanner) partsBanner.hidden = !isSculta;

  const pill = document.getElementById("sculta-status-pill");
  const pillTxt = document.getElementById("sculta-status-text");
  if (pill && pillTxt) {
    if (isSculta) {
      const { tris, partsCount, voxels } = getScultaStatsSummary();
      pillTxt.textContent = t("sculta_status_pill", { tris, parts: partsCount });
      pill.title = t("sculta_status_tooltip", { voxels });
      pill.hidden = false;
    } else {
      pill.hidden = true;
      pillTxt.textContent = "";
    }
  }
}

function syncArticulationControlsState() {
  const isPartArticulated = (p) => {
    if (!p || p.visible === false) return false;
    if (p.motion && p.motion.mode && p.motion.mode !== "static") return true;
    const mt = String(p.motion_type || "static");
    return mt === "turret" || mt === "rotor" || mt === "radar";
  };

  const loadedParts = Array.isArray(viewport?.parts) ? viewport.parts : [];
  const cutParts = Array.isArray(state.project.asset_overrides?.parts) ? state.project.asset_overrides.parts : [];
  const layers = Array.isArray(state.project.asset_overrides?.layers) ? state.project.asset_overrides.layers : [];
  const scultaParts = Array.isArray(state.scultaParts) ? state.scultaParts : [];

  const hasArticulated =
    loadedParts.some(isPartArticulated) ||
    cutParts.some(isPartArticulated) ||
    layers.some(isPartArticulated) ||
    scultaParts.some(isPartArticulated);

  const grp = document.getElementById("vp-articulation-group");
  if (grp) grp.classList.toggle("articulation-ready", hasArticulated);
  const mobAutoBtn = document.getElementById("btn-mobile-auto-anim");
  if (mobAutoBtn) mobAutoBtn.hidden = !(loadedParts.length > 0 || hasArticulated);
}

function setTurretAngleUI(deg) {
  const clamped = Math.max(-180, Math.min(180, Math.round(Number(deg) || 0)));
  if (viewport) viewport.setTurretAngle(clamped);

  const vpInp = document.getElementById("vp-turret-angle");
  const vpVal = document.getElementById("vp-turret-val");
  if (vpInp) vpInp.value = String(clamped);
  if (vpVal) vpVal.textContent = `${clamped}°`;

  const sideInp = document.getElementById("sculta-turret-slider");
  const sideVal = document.getElementById("sculta-turret-val");
  if (sideInp) sideInp.value = String(clamped);
  if (sideVal) sideVal.textContent = `${clamped}°`;
}

function setAutoAnimUI(enabled) {
  const next = !!enabled;
  if (viewport) viewport.setAutoAnim(next);
  const vpBtn = document.getElementById("vp-auto-anim");
  if (vpBtn) vpBtn.classList.toggle("active", next);
  const sideBtn = document.getElementById("sculta-auto-anim-btn");
  if (sideBtn) sideBtn.classList.toggle("active", next);
  const mobBtn = document.getElementById("btn-mobile-auto-anim");
  if (mobBtn) mobBtn.classList.toggle("active", next);
}

function formatBuildQualityLabels(data, sc) {
  const ms = Number(data.timing_ms || 0).toFixed(0);
  const scStr = Number(sc.toFixed(2)).toString();
  const mode = data.quality_used === "bake" ? "Bake" : "Draft";
  return { ms, qLabel: `${mode} ${scStr}×`, statusBadge: `${ms}ms · ${scStr}×` };
}

async function applyScultaPreviewResponse(data, opts = {}) {
  const startSelSeq = state.selectRequestSeq;
  const startBuildSeq = state.buildRequestSeq;
  const {
    displayName = "",
    bundleDir = "",
    sourcePath = "",
    autoFit = true,
    preserveVisibility = false
  } = opts;

  state.sourceMode = data.source_mode || "sculta_3d_glb";
  state.activeBundleDir = data.bundle_dir || bundleDir || state.activeBundleDir || "";
  state.meshStats = data.mesh_stats || state.meshStats || null;
  if (data.asset_id) {
    state.project.asset_id = data.asset_id;
  }
  const resolvedSrc = data.source_path || sourcePath || "";
  state.project.source_path = resolvedSrc;

  if (displayName) {
    state.activeAssetName = displayName;
  } else if (data.name) {
    state.activeAssetName = data.name;
  } else if (data.asset_id) {
    state.activeAssetName = data.asset_id;
  }

  state.scultaParts = syncScultaPartsFromResponse(data.parts || [], preserveVisibility);

  // Record baked transforms for 0ms live-transform deltas
  const sc = Number(data.scale_used || 1.0);
  state.lastScaleUsed = sc > 0 ? sc : 1.0;
  updateBakedLayerTransformsFromResponse(data.parts, opts.sentLayerTransforms || null);

  // Focus the first articulated part (e.g., turret) so articulation controls are immediately front-and-center
  if (
    !preserveVisibility ||
    (!state.scultaParts.some((p) => p.id === state.selectedPartId) &&
      !findLayerById(state.selectedPartId) &&
      !findCutPartById(state.selectedPartId))
  ) {
    const articulated = state.scultaParts.find((p) => p.motion_type !== "static" || (p.motion && p.motion.mode !== "static"));
    state.selectedPartId = articulated?.id || state.scultaParts[0]?.id || "base_hull";
  }

  if (!preserveVisibility) {
    state.hideUpperPartsActive = false;
    const hideUpperBtn = document.getElementById("vp-hide-upper");
    if (hideUpperBtn) hideUpperBtn.classList.remove("active");
    if (viewport) viewport.setHideUpperParts(false);
    setTurretAngleUI(0);
  }

  const sizeArr = Array.isArray(data.canonical_size)
    ? data.canonical_size
    : (Array.isArray(data.working_size) ? data.working_size : null);
  const origArr = Array.isArray(data.orig_size) ? data.orig_size : sizeArr;
  if (origArr) state.lastOrigSize = origArr;
  if (sizeArr) {
    state.canonicalDims = sizeArr;
    const dimsEl = document.getElementById("active-asset-dims");
    if (dimsEl) dimsEl.textContent = `${sizeArr[0]}×${sizeArr[1]}×${sizeArr[2]}`;
  }

  const { ms, qLabel, statusBadge } = formatBuildQualityLabels(data, sc);
  setBuildingUI(false, statusBadge);

  const emptyMsg = document.getElementById("vp-empty-msg");
  if (emptyMsg) emptyMsg.style.display = "none";

  await viewport.setPreviewData(data, {
    assetId: state.project?.asset_id || data?.asset_id || null,
    autoFit,
    zScale: state.project.pipeline_preset.z_scale,
    normalConvention: state.project.pipeline_preset.normal_convention
  });
  if (startSelSeq !== state.selectRequestSeq || startBuildSeq !== state.buildRequestSeq) return;

  updateBakedCutPartsSnapshot(data.parts);
  if (data.build_token) state.lastBuildToken = data.build_token;
  if (data.vsvox_url && pathBViewport) {
    pathBViewport.setVsvoxUrl(data.vsvox_url);
  }
  if (data.main_volume_z) state.lastMainVolumeZ = data.main_volume_z;
  if (data.preflight_sig) state.lastPreflightSig = data.preflight_sig;
  if (data.patch_status) state.lastPatchStatus = data.patch_status;
  syncZRailUI();
  sliceEditor?.onBuildUpdated?.({
    preflight_sig: state.lastPreflightSig,
    patch_status: state.lastPatchStatus,
    main_volume_z: state.lastMainVolumeZ
  });
  sliceEditor?.refreshMini3DPreview?.();
  syncPartVisibilityToViewport();
  syncSocketsToViewport();
  syncArticulationControlsState();
  updateActiveAssetHeader();
  updateScultaModeUI();
  renderLibraryList();
  renderPartsList();
  renderSelectedPartEditor();
  syncFootprintControls(state.project.pipeline_preset, state.lastOrigSize);
  updateGpuHud(data.atlas_metrics, data.parts, qLabel, ms);

  const hasArticulated = state.scultaParts.some((p) => p.motion_type !== "static");
  if (!preserveVisibility && hasArticulated) {
    switchParamTab("parts");
  }

  // Optionally populate 4-view inspector when the Sculta bundle provides a locked 4-view PNG sheet
  if (!preserveVisibility && hasFourViewPreviewSource(state.project.source_path)) {
    try {
      await refreshFourViews(state.project.asset_overrides.masks_b64);
    } catch (_) {
      // Non-fatal for direct 3D GLB bundles whose source sheet may be 2-row or bundle-only
    }
  }
}

// ==================== CORE BUILD & INSPECT PIPELINE ====================

function updateBakedCutPartsSnapshot(rawParts) {
  const next = {};
  const partMap = new Map();
  if (Array.isArray(rawParts)) {
    for (const p of rawParts) {
      if (p && p.id) partMap.set(String(p.id), p);
    }
  }
  for (const cp of (state.project.asset_overrides?.parts || [])) {
    const vp = partMap.get(cp.id);
    next[cp.id] = {
      pivot: Array.isArray(cp.pivot) ? [...cp.pivot] : [0.5, 0.5],
      pivot_xy: vp && Array.isArray(vp.pivot_xy) ? [...vp.pivot_xy] : [0, 0]
    };
  }
  for (const sp of (state.scultaParts || [])) {
    const vp = partMap.get(sp.id);
    next[sp.id] = {
      pivot_xy: vp && Array.isArray(vp.pivot_xy) ? [...vp.pivot_xy] : (Array.isArray(sp.pivot_xy) ? [...sp.pivot_xy] : [0, 0])
    };
  }
  state.bakedCutParts = next;
}

function updateBakedLayerTransformsFromResponse(rawParts, sentLayerTransforms = null) {
  const next = {};
  if (sentLayerTransforms && typeof sentLayerTransforms === "object") {
    for (const [lid, tx] of Object.entries(sentLayerTransforms)) {
      next[lid] = clone(tx);
    }
  }
  if (Array.isArray(rawParts)) {
    for (const p of rawParts) {
      if (p && p.id && p.transform && typeof p.transform === "object") {
        next[String(p.id)] = normalizeLayerTransform(p.transform);
      }
    }
  }
  state.bakedLayerTransforms = next;
}

function schedulePreviewBuild(quality = "draft") {
  if (!hasActiveAssetSource()) return;
  if (state.buildDebounceTimer) clearTimeout(state.buildDebounceTimer);
  state.buildDebounceTimer = setTimeout(() => {
    runPreviewBuild(quality, false);
  }, 180);
}

async function runPreviewBuild(quality = "draft", autoFit = false) {
  if (!hasActiveAssetSource()) return;
  const reqId = ++state.buildRequestSeq;

  // Smart Bake Rule: automatically use full 1.0x bake for compact assets (W <= 112) when requested as auto-open
  let effectiveQuality = quality;
  if (quality === "auto") {
    const w = state.canonicalDims[0] || 0;
    effectiveQuality = (w > 0 && w <= 112) ? "bake" : "draft";
  }

  // Snapshot transforms sent in this build for accurate 0ms live-drag deltas
  const sentLayerTransforms = {};
  for (const l of (state.project.asset_overrides?.layers || [])) {
    sentLayerTransforms[l.id] = clone(l.transform || {});
  }

  state.activeBuildCount++;
  setBuildingUI(true);
  try {
    const payload = {
      source_path: state.project.source_path || null,
      asset_id: state.project.asset_id,
      pipeline_preset: state.project.pipeline_preset,
      asset_overrides: state.project.asset_overrides,
      quality: effectiveQuality
    };
    if (state.sourceMode === "sculta_3d_glb" && state.activeBundleDir) {
      payload.bundle_dir = state.activeBundleDir;
    }

    const data = await apiJson("/api/build-preview", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload)
    });

    if (reqId !== state.buildRequestSeq) return; // Discard stale response

    if (data.source_mode === "sculta_3d_glb" || state.sourceMode === "sculta_3d_glb") {
      await applyScultaPreviewResponse(data, {
        autoFit,
        preserveVisibility: true,
        sentLayerTransforms
      });
      return;
    }

    const origArr = Array.isArray(data.orig_size)
      ? data.orig_size
      : (Array.isArray(data.canonical_size) ? data.canonical_size : null);
    if (origArr) state.lastOrigSize = origArr;
    if (Array.isArray(data.canonical_size)) {
      state.canonicalDims = data.canonical_size;
      const dimsEl = document.getElementById("active-asset-dims");
      if (dimsEl) dimsEl.textContent = `${data.canonical_size[0]}×${data.canonical_size[1]}×${data.canonical_size[2]}`;
    }

    const sc = Number(data.scale_used || 1.0);
    state.lastScaleUsed = sc > 0 ? sc : 1.0;
    updateBakedLayerTransformsFromResponse(data.parts, sentLayerTransforms);
    const { ms, qLabel, statusBadge } = formatBuildQualityLabels(data, sc);
    setBuildingUI(false, statusBadge);

    const emptyMsg = document.getElementById("vp-empty-msg");
    if (emptyMsg) emptyMsg.style.display = "none";

    await viewport.setPreviewData(data, {
      assetId: state.project?.asset_id || data?.asset_id || null,
      autoFit,
      zScale: state.project.pipeline_preset.z_scale,
      normalConvention: state.project.pipeline_preset.normal_convention
    });
    if (reqId !== state.buildRequestSeq) return;
    updateBakedCutPartsSnapshot(data.parts);
    if (data.build_token) state.lastBuildToken = data.build_token;
    if (data.vsvox_url && pathBViewport) {
      pathBViewport.setVsvoxUrl(data.vsvox_url);
    }
    if (data.preflight_sig) state.lastPreflightSig = data.preflight_sig;
    if (data.patch_status) state.lastPatchStatus = data.patch_status;
    syncZRailUI();
    sliceEditor?.onBuildUpdated?.({
      preflight_sig: state.lastPreflightSig,
      patch_status: state.lastPatchStatus,
      main_volume_z: state.lastMainVolumeZ
    });
    sliceEditor?.refreshMini3DPreview?.();
    syncPartVisibilityToViewport();
    syncSocketsToViewport();
    syncArticulationControlsState();
    renderPartsList();
    renderSelectedPartEditor();
    syncFootprintControls(state.project.pipeline_preset, state.lastOrigSize);
    updateGpuHud(data.atlas_metrics, data.parts, qLabel, ms);
  } catch (err) {
    if (reqId !== state.buildRequestSeq) return;
    setBuildingUI(false, "ERR", true);
    showToast(t("toast_error", { msg: err.message }), "error");
  } finally {
    state.activeBuildCount = Math.max(0, state.activeBuildCount - 1);
    if (state.activeBuildCount === 0 && state.isBuilding) {
      setBuildingUI(false);
    }
  }
}

function updateActiveAssetHeader() {
  const nameEl = document.getElementById("active-asset-name");
  if (!nameEl) return;
  const displayName = state.activeAssetName || t("no_asset");
  nameEl.textContent = displayName;
  nameEl.title = displayName;
}

function updatePreflightStatusBadge() {
  const pfBadge = document.getElementById("pf-status-badge");
  if (!pfBadge || state.lastHadBg === null) return;
  pfBadge.textContent = state.lastHadBg ? t("pf_had_bg") : t("pf_alpha_ok");
  pfBadge.style.color = state.lastHadBg ? "var(--accent-amber)" : "var(--accent-teal)";
}

async function refreshFourViews(savedMasksB64 = null) {
  if (!state.project.source_path || !hasFourViewPreviewSource(state.project.source_path)) return null;
  const pf = state.project.asset_overrides.preflight;
  const data = await apiJson("/api/inspect-views", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      source_path: state.project.source_path,
      preflight: pf
    })
  });

  state.canonicalDims = [data.W || 0, data.D || 0, data.H || 0];
  state.lastOrigSize = [data.W || 0, data.D || 0, data.H || 0];
  syncFootprintControls(state.project.pipeline_preset, state.lastOrigSize);
  const dimsEl = document.getElementById("active-asset-dims");
  if (dimsEl) dimsEl.textContent = `${data.W}×${data.D}×${data.H}`;

  state.lastHadBg = !!data.had_bg;
  updatePreflightStatusBadge();

  await inspector.loadViews(data, savedMasksB64);
  inspector.setPartsState(state.project.asset_overrides.parts, state.selectedPartId);
  return data;
}

// ==================== GPU / VRAM HUD ====================

function updateGpuHud(metrics, parts, qLabel = null, ms = null) {
  state.lastAtlasMetrics = metrics || null;
  if (qLabel !== null && ms !== null) {
    state.lastBuildBadge = `${qLabel} · ${ms}ms`;
  }

  let maxW = 0, maxH = 0, cols = 0, rows = 0, pad = state.project.pipeline_preset.cell_padding ?? 1;
  let layoutName = state.project.pipeline_preset.atlas_layout || "grid";
  let vramMb = 0;
  let gpuWarning = null;

  const activeMaps = [];
  if (state.includeMaps.color) activeMaps.push("C");
  if (state.includeMaps.normal) activeMaps.push("N");
  if (state.includeMaps.emissive && state.project.pipeline_preset.emissive_enabled) activeMaps.push("E");
  if (state.includeMaps.team_mask && state.project.pipeline_preset.team_enabled) activeMaps.push("T");
  const mapsCount = Math.max(1, activeMaps.length);
  const mapsText = activeMaps.join("·") || "C";

  if (metrics) {
    maxW = metrics.max_width || metrics.width || 0;
    maxH = metrics.max_height || metrics.height || 0;
    cols = metrics.cols || metrics.grid_cols || 0;
    rows = metrics.rows || metrics.grid_rows || 0;
    if (metrics.layout) layoutName = metrics.layout;
    if (metrics.cell_padding !== undefined) pad = metrics.cell_padding;
    gpuWarning = metrics.gpu_warning || null;

    const perPart = metrics.per_part || metrics.parts;
    if (Array.isArray(perPart) && perPart.length > 0) {
      let totalBytes = 0;
      for (const pp of perPart) {
        totalBytes += (pp.width || 0) * (pp.height || 0) * 4 * mapsCount;
      }
      vramMb = totalBytes / (1024 * 1024);
      if (!maxW || !maxH) {
        maxW = perPart[0].width || maxW;
        maxH = perPart[0].height || maxH;
        cols = perPart[0].cols || cols;
        rows = perPart[0].rows || rows;
      }
    } else if (metrics.vram_estimate_mb !== undefined) {
      const baseMaps = Math.max(1, metrics.active_maps || 4);
      vramMb = Number(metrics.vram_estimate_mb) * (mapsCount / baseMaps);
    }
  }

  if ((!maxW || !maxH) && Array.isArray(parts) && parts.length > 0) {
    const p0 = parts[0];
    cols = cols || p0.grid_cols || 1;
    rows = rows || p0.grid_rows || 1;
    maxW = cols * p0.slice_w + Math.max(0, cols - 1) * pad;
    maxH = rows * p0.slice_h + Math.max(0, rows - 1) * pad;
  }

  const maxTex = Number(state.project.pipeline_preset.max_tex_size || 4096);
  if (!gpuWarning && (maxW > maxTex || maxH > maxTex)) {
    gpuWarning = `${maxW}×${maxH} > ${maxTex}`;
  }

  if (!vramMb && maxW && maxH) {
    vramMb = (maxW * maxH * 4 * mapsCount) / (1024 * 1024);
  }

  const atlasStr = maxW && maxH ? `${maxW}×${maxH}` : "--";
  const gridStr = cols && rows ? `${layoutName} ${cols}×${rows}` : "--";
  const vramStr = `${Number(vramMb).toFixed(2)} MB`;

  const setTxt = (id, v) => { const el = document.getElementById(id); if (el) el.textContent = v; };
  setTxt("hud-atlas", atlasStr);
  setTxt("hud-grid", gridStr);
  setTxt("hud-pad", `${pad}px`);
  setTxt("hud-maps", mapsText);
  setTxt("hud-vram", vramStr);
  setTxt("hud-quality-tag", state.lastBuildBadge);

  setTxt("exp-sum-atlas", atlasStr);
  setTxt("exp-sum-grid", `${gridStr} (pad ${pad}px)`);
  setTxt("exp-sum-vram", vramStr);

  const warnEl = document.getElementById("hud-gpu-warn");
  const warnMsg = document.getElementById("hud-gpu-warn-msg");
  if (warnEl) {
    warnEl.classList.toggle("visible", !!gpuWarning);
    if (warnMsg) warnMsg.textContent = gpuWarning || "";
  }
}

// ==================== LIBRARY & ASSET LOADING ====================

const SCULTA_THUMB_FALLBACK = "data:image/svg+xml," + encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" width="54" height="30" viewBox="0 0 54 30">' +
  '<rect width="54" height="30" fill="#0d1014"/>' +
  '<polygon points="27,4 37,9.5 27,15 17,9.5" fill="none" stroke="#38b2ac" stroke-width="1.5"/>' +
  '<polyline points="17,9.5 17,20.5 27,26 37,20.5 37,9.5" fill="none" stroke="#7ee2dc" stroke-width="1.5"/>' +
  '<line x1="27" y1="15" x2="27" y2="26" stroke="#38b2ac" stroke-width="1.5"/>' +
  "</svg>"
);

async function loadLibrary() {
  try {
    const data = await apiJson("/api/library");
    state.library = Array.isArray(data.items) ? data.items : [];
    renderLibraryList();
    renderBatchChecklist();
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

function itemMatchesFactionFilter(item, f) {
  if (f === "ALL") return true;
  const fac = String(item.faction || "").toUpperCase();
  const facTeam = String(item.faction_team || "").toUpperCase();
  if (f === "UPLOADS") {
    return fac.includes("UPLOAD") || getItemCategoryGroup(item) === "uploads";
  }
  return fac === f || facTeam === f;
}

function setCategoryFilter(group) {
  const nextGroup = String(group || "all").toLowerCase();
  state.categoryFilter = nextGroup;

  document.querySelectorAll("#category-tabs .cat-pill").forEach((btn) => {
    const isAct = (btn.dataset.categoryGroup || "all") === nextGroup;
    btn.classList.toggle("active", isAct);
    btn.setAttribute("aria-selected", isAct ? "true" : "false");
  });

  // Smart UX: if switching category with a faction filter active yields 0 results
  // while that category actually has assets under ALL, auto-reset faction filter to ALL.
  if (nextGroup !== "all" && state.factionFilter !== "ALL") {
    const inCat = state.library.filter((it) => getItemCategoryGroup(it) === nextGroup);
    const inCatAndFac = inCat.filter((it) => itemMatchesFactionFilter(it, state.factionFilter));
    if (inCat.length > 0 && inCatAndFac.length === 0) {
      state.factionFilter = "ALL";
      const facSelect = document.getElementById("lib-faction-select");
      if (facSelect) facSelect.value = "ALL";
    }
  }

  renderLibraryList();
}

function renderLibraryList() {
  const container = document.getElementById("library-list");
  if (!container) return;
  container.innerHTML = "";

  const q = state.searchQuery.trim().toLowerCase();
  const f = state.factionFilter;
  const catGroup = state.categoryFilter;

  const filtered = state.library.filter((item) => {
    if (catGroup !== "all" && getItemCategoryGroup(item) !== catGroup) {
      return false;
    }
    if (!itemMatchesFactionFilter(item, f)) {
      return false;
    }
    if (q) {
      const hay = `${item.asset_id} ${item.name} ${item.faction} ${item.faction_team || ""} ${item.category_group || ""} ${item.asset_type || ""}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  });

  const cnt = document.getElementById("library-count");
  if (cnt) {
    const isFiltered = catGroup !== "all" || f !== "ALL" || Boolean(q);
    cnt.textContent = isFiltered ? `${filtered.length}/${state.library.length}` : String(state.library.length);
  }

  if (filtered.length === 0) {
    const empty = document.createElement("div");
    empty.style.cssText = "padding:16px 8px;text-align:center;color:var(--ink-dim);font-size:11.5px;";
    empty.textContent = t("empty_library");
    container.appendChild(empty);
    return;
  }

  for (const item of filtered) {
    const isSculta = isScultaBundleItem(item);
    const isVox = !isSculta && isVoxItem(item);
    const row = document.createElement("div");
    row.className = `asset-row${isSculta ? " is-sculta" : ""}${isVox ? " is-vox" : ""}${item.asset_id === state.project.asset_id ? " active" : ""}`;
    row.dataset.assetId = item.asset_id;
    row.dataset.assetType = isSculta ? "sculta_bundle" : (isVox ? "vox" : "sheet");

    const img = document.createElement("img");
    img.className = "asset-thumb";
    img.loading = "lazy";
    img.alt = item.name || item.asset_id;
    img.src = item.thumb_url || `/api/asset-image?asset_id=${encodeURIComponent(item.asset_id)}`;
    img.onerror = () => {
      if (img.src !== SCULTA_THUMB_FALLBACK) {
        img.src = SCULTA_THUMB_FALLBACK;
      }
    };

    const meta = document.createElement("div");
    meta.className = "asset-meta";

    const title = document.createElement("div");
    title.className = "asset-row-title";
    title.textContent = item.name || item.asset_id;
    title.title = item.name || item.asset_id;

    const sub = document.createElement("div");
    sub.className = "asset-row-sub";

    if (isSculta) {
      const glbBadge = document.createElement("span");
      glbBadge.className = "glb-badge";
      glbBadge.textContent = t("badge_3d_glb");
      sub.appendChild(glbBadge);
    } else if (isVox) {
      const voxBadge = document.createElement("span");
      voxBadge.className = "asset-vox-badge";
      voxBadge.textContent = "VOX";
      sub.appendChild(voxBadge);
    }

    const facUpper = String(item.faction || "EXT").toUpperCase();
    const facTeamUpper = String(item.faction_team || "").toUpperCase();
    const displayFac = isSculta && facTeamUpper ? facTeamUpper : facUpper;
    if (!(isVox && displayFac === "VOX")) {
      const facBadge = document.createElement("span");
      facBadge.className = `faction-pill ${displayFac}`;
      facBadge.textContent = displayFac;
      sub.appendChild(facBadge);
    }

    if (!isSculta && facUpper === "VEH" && facTeamUpper && facTeamUpper !== "VEH") {
      const teamPill = document.createElement("span");
      teamPill.className = `faction-pill ${facTeamUpper}`;
      teamPill.textContent = facTeamUpper;
      sub.appendChild(teamPill);
    }

    if (item.width && item.height) {
      const dimSpan = document.createElement("span");
      dimSpan.textContent = `${item.width}×${item.height}`;
      sub.appendChild(dimSpan);
    }

    if (item.has_project) {
      const projBadge = document.createElement("span");
      projBadge.className = "ssproj-badge";
      projBadge.textContent = t("saved_badge");
      sub.appendChild(projBadge);
    }

    meta.appendChild(title);
    meta.appendChild(sub);
    row.appendChild(img);
    row.appendChild(meta);

    row.addEventListener("click", () => selectAsset(item));
    container.appendChild(row);
  }
}

const PRESET_PREFLIGHT_KEYS = new Set(["side_nose", "auto_align_fb", "view_offsets", "clean_bg", "clean_elevation_holes"]);
const PRESET_META_KEYS = new Set(["category", "base_category", "is_custom", "name", "label_ar", "label_en"]);

function stripPresetMetaAndPreflight(src) {
  const out = {};
  if (!src || typeof src !== "object") return out;
  for (const [k, v] of Object.entries(src)) {
    if (PRESET_PREFLIGHT_KEYS.has(k) || PRESET_META_KEYS.has(k)) continue;
    out[k] = clone(v);
  }
  return out;
}

function getPresetDisplayName(cat, cfg = null) {
  const c = cfg || state.presetsMap[cat];
  if (c?.is_custom) {
    return c.name || c.label_ar || c.label_en || cat;
  }
  const key = `preset_${cat}`;
  const translated = t(key);
  if (translated && translated !== key) return translated;
  if (c) {
    return getLang() === "en" ? (c.label_en || c.name || cat) : (c.label_ar || c.name || cat);
  }
  return cat;
}

function syncPresetActionButtons() {
  const curCat = state.project?.pipeline_preset?.category || "building";
  const curPreset = state.presetsMap[curCat];
  const defBtn = document.getElementById("btn-preset-default");
  const delBtn = document.getElementById("btn-preset-delete");
  if (defBtn) {
    const isDef = Boolean(state.defaultPresetId && curCat === state.defaultPresetId);
    defBtn.classList.toggle("active", isDef);
    defBtn.setAttribute("aria-pressed", isDef ? "true" : "false");
  }
  if (delBtn) {
    delBtn.hidden = !Boolean(curPreset?.is_custom);
  }
}

function rebuildPresetSelectOptions() {
  const sel = document.getElementById("preset-select");
  if (!sel) return;
  const curCat = state.project?.pipeline_preset?.category || sel.value || "building";
  const entries = Object.entries(state.presetsMap || {});
  if (entries.length === 0) {
    syncPresetActionButtons();
    return;
  }
  sel.innerHTML = "";
  const builtins = entries.filter(([, cfg]) => !cfg?.is_custom);
  const customs = entries.filter(([, cfg]) => Boolean(cfg?.is_custom));

  const appendGroup = (label, items) => {
    if (items.length === 0) return;
    const grp = document.createElement("optgroup");
    grp.label = label;
    for (const [cat, cfg] of items) {
      const opt = document.createElement("option");
      opt.value = cat;
      const star = (state.defaultPresetId && cat === state.defaultPresetId) ? "★ " : "";
      opt.textContent = `${star}${getPresetDisplayName(cat, cfg)}`;
      grp.appendChild(opt);
    }
    sel.appendChild(grp);
  };

  appendGroup(t("preset_group_builtin"), builtins);
  if (customs.length > 0) {
    appendGroup(t("preset_group_custom"), customs);
  }

  if (state.presetsMap[curCat]) {
    sel.value = curCat;
  } else if (state.project?.pipeline_preset?.base_category && state.presetsMap[state.project.pipeline_preset.base_category]) {
    sel.value = state.project.pipeline_preset.base_category;
  }
  syncPresetActionButtons();
}

function buildInitialPipelinePreset(item, defaultCat) {
  const useDefault = Boolean(state.defaultPresetId && state.presetsMap[state.defaultPresetId]);
  const chosenCat = useDefault ? state.defaultPresetId : defaultCat;
  const presetData = state.presetsMap[chosenCat] || null;
  const baseCat = presetData?.base_category || (presetData?.is_custom ? "building" : chosenCat);

  const initialPreset = {
    ...clone(DEFAULT_PIPELINE_PRESET),
    ...stripPresetMetaAndPreflight(presetData),
    category: chosenCat,
    base_category: baseCat
  };

  if (!presetData?.is_custom) {
    const factionKey = detectAssetFactionKey(item);
    if (factionKey && state.factionTeamsMap[factionKey]) {
      const ft = state.factionTeamsMap[factionKey];
      initialPreset.team_hue = Number(ft.team_hue);
      initialPreset.team_hue_tol = Number(ft.team_hue_tol);
      initialPreset.team_sat_min = Number(ft.team_sat_min);
      initialPreset.team_val_min = Number(ft.team_val_min);
    }
  }
  return initialPreset;
}

function mergeLoadedPipelinePreset(loadedPreset, defaultCat) {
  const projCat = loadedPreset.category || defaultCat;
  const directPreset = state.presetsMap[projCat];
  const fallbackCat = loadedPreset.base_category || defaultCat || "building";
  const catDefaults = directPreset
    ? stripPresetMetaAndPreflight(directPreset)
    : (state.presetsMap[fallbackCat] ? stripPresetMetaAndPreflight(state.presetsMap[fallbackCat]) : {});
  const effCategory = directPreset ? projCat : (state.presetsMap[fallbackCat] ? fallbackCat : "building");
  const effBaseCategory = directPreset?.base_category || loadedPreset.base_category || (directPreset?.is_custom ? "building" : effCategory);
  return {
    ...clone(DEFAULT_PIPELINE_PRESET),
    ...catDefaults,
    ...stripPresetMetaAndPreflight(loadedPreset),
    side_nose: loadedPreset.side_nose || "left",
    category: effCategory,
    base_category: effBaseCategory
  };
}

function applyPresetToProject(cat) {
  const presetData = state.presetsMap[cat];
  const prev = state.project.pipeline_preset;
  const preservedSideNose = state.project.asset_overrides.preflight.side_nose || "left";
  if (presetData) {
    const baseCat = presetData.base_category || (presetData.is_custom ? "building" : cat);
    const nextPreset = {
      ...clone(DEFAULT_PIPELINE_PRESET),
      ...stripPresetMetaAndPreflight(presetData),
      category: cat,
      base_category: baseCat,
      side_nose: preservedSideNose
    };
    if (!presetData.is_custom) {
      nextPreset.team_enabled = prev.team_enabled;
      nextPreset.team_hue = prev.team_hue;
      nextPreset.team_hue_tol = prev.team_hue_tol;
      nextPreset.team_sat_min = prev.team_sat_min;
      nextPreset.team_val_min = prev.team_val_min;
    }
    state.project.pipeline_preset = nextPreset;
  } else {
    state.project.pipeline_preset.category = cat;
  }
}

function openCustomPresetModal() {
  const modal = document.getElementById("custom-preset-modal");
  if (!modal) return;
  const errEl = document.getElementById("custom-preset-error");
  if (errEl) {
    errEl.hidden = true;
    errEl.textContent = "";
  }
  const curCat = state.project?.pipeline_preset?.category || "building";
  const curPreset = state.presetsMap[curCat];
  const isCustom = Boolean(curPreset?.is_custom);

  const updRow = document.getElementById("custom-preset-update-row");
  const updChk = document.getElementById("custom-preset-update-current");
  const nameInp = document.getElementById("custom-preset-name");
  if (updRow) updRow.hidden = !isCustom;
  if (updChk) updChk.checked = isCustom;
  if (nameInp) {
    nameInp.value = isCustom ? (curPreset.name || "") : "";
  }

  modal.classList.add("open");
  modal.setAttribute("aria-hidden", "false");
  setTimeout(() => nameInp?.focus(), 30);
}

function closeCustomPresetModal() {
  const modal = document.getElementById("custom-preset-modal");
  if (!modal) return;
  modal.classList.remove("open");
  modal.setAttribute("aria-hidden", "true");
}

async function confirmSaveCustomPreset() {
  const nameInp = document.getElementById("custom-preset-name");
  const errEl = document.getElementById("custom-preset-error");
  const updChk = document.getElementById("custom-preset-update-current");
  const btn = document.getElementById("btn-confirm-custom-preset");

  const name = (nameInp?.value || "").trim();
  if (!name) {
    if (errEl) {
      errEl.textContent = t("preset_err_name");
      errEl.hidden = false;
    }
    nameInp?.focus();
    return;
  }

  const curCat = state.project?.pipeline_preset?.category || "building";
  const curPreset = state.presetsMap[curCat];
  const isUpdate = Boolean(curPreset?.is_custom && updChk?.checked);
  const presetId = isUpdate ? curCat : null;
  const baseCategory = curPreset?.base_category || (curPreset?.is_custom ? "building" : curCat) || "building";
  const settings = stripPresetMetaAndPreflight(state.project.pipeline_preset);

  if (btn) btn.disabled = true;
  try {
    const res = await apiJson("/api/presets/custom", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        preset_id: presetId,
        name,
        base_category: baseCategory,
        settings
      })
    });
    if (res.presets) state.presetsMap = res.presets;
    if (res.default_preset_id !== undefined) state.defaultPresetId = res.default_preset_id;
    const savedId = res.preset?.category || res.preset?.id;
    if (savedId) {
      state.project.pipeline_preset.category = savedId;
      state.project.pipeline_preset.base_category = res.preset?.base_category || baseCategory;
    }
    rebuildPresetSelectOptions();
    syncControlsFromProject();
    closeCustomPresetModal();
    showToast(t("toast_preset_saved", { name }));
  } catch (err) {
    if (errEl) {
      errEl.textContent = err.message;
      errEl.hidden = false;
    }
  } finally {
    if (btn) btn.disabled = false;
  }
}

async function toggleDefaultPreset() {
  const curCat = state.project?.pipeline_preset?.category || "building";
  const nextDefault = (state.defaultPresetId && curCat === state.defaultPresetId) ? null : curCat;
  try {
    const res = await apiJson("/api/presets/default", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ preset_id: nextDefault })
    });
    state.defaultPresetId = res.default_preset_id ?? null;
    rebuildPresetSelectOptions();
    syncPresetActionButtons();
    if (state.defaultPresetId) {
      showToast(t("toast_preset_default_set", { name: getPresetDisplayName(state.defaultPresetId) }));
    } else {
      showToast(t("toast_preset_default_cleared"), "info");
    }
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

async function deleteActiveCustomPreset() {
  const curCat = state.project?.pipeline_preset?.category || "";
  const curPreset = state.presetsMap[curCat];
  if (!curPreset?.is_custom) return;
  const dispName = getPresetDisplayName(curCat, curPreset);
  if (!window.confirm(t("confirm_delete_preset", { name: dispName }))) return;

  try {
    const res = await apiJson(`/api/presets/custom/${encodeURIComponent(curCat)}`, {
      method: "DELETE"
    });
    if (res.presets) state.presetsMap = res.presets;
    state.defaultPresetId = res.default_preset_id ?? null;
    const fallbackCat = (curPreset.base_category && state.presetsMap[curPreset.base_category])
      ? curPreset.base_category
      : "building";
    applyPresetToProject(fallbackCat);
    rebuildPresetSelectOptions();
    syncControlsFromProject();
    schedulePreviewBuild("draft");
    showToast(t("toast_preset_deleted", { name: dispName }), "info");
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

function syncScaleCubeToViewport() {
  viewport?.setScaleCubeConfig?.({
    enabled: state.scaleCube.enabled,
    sizePx: state.scaleCube.sizePx,
    extraGapPx: state.scaleCube.extraGapPx,
    opacity: state.scaleCube.opacity
  });
}

async function selectScultaBundleAsset(item) {
  if (!item || !item.bundle_dir) return;
  const prevAssetId = state.project?.asset_id || "";
  if (prevAssetId && item.asset_id !== prevAssetId) {
    setCompareABActive(false);
    viewport?.clearCompareSnapshot?.();
    state.lastBuildToken = null;
    state.lastMainVolumeZ = null;
    state.lastPreflightSig = null;
    state.lastPatchStatus = { state: "none", delta_xy: [0, 0] };
    sliceEditor?.close?.();
  }
  const selSeq = ++state.selectRequestSeq;
  closeMobilePartDrill();
  if (isMobileViewport() && state.mobileSheet === "library") {
    setMobileSheet("none");
  }

  const defaultCat = detectDefaultCategory(item);
  const initialPreset = buildInitialPipelinePreset(item, defaultCat);

  state.project = {
    version: 2,
    asset_id: item.asset_id,
    source_path: item.source_path || "",
    pipeline_preset: initialPreset,
    asset_overrides: makeFreshOverrides()
  };
  state.sourceMode = "sculta_3d_glb";
  state.activeBundleDir = item.bundle_dir;
  state.meshStats = null;
  state.lastOrigSize = null;
  state.scultaParts = [];
  state.bakedLayerTransforms = {};
  state.bakedCutParts = {};
  state.selectedSocketId = null;
  state.continuousFire = false;
  viewport?.setContinuousFire?.(false);
  document.getElementById("vp-test-fire-burst")?.classList.remove("active");
  state.autoFitRequestSeq++;
  state.selectedPartId = "base_hull";
  state.baseHullVisible = true;
  state.hideUpperPartsActive = false;
  disableLayerDragMode();
  history.clear();
  markDirty(false);

  state.activeAssetName = item.name || item.asset_id;
  updateActiveAssetHeader();
  updateScultaModeUI();
  renderLibraryList();

  if (item.has_project) {
    try {
      const proj = await apiJson(`/api/project/load/${encodeURIComponent(item.asset_id)}`);
      if (selSeq !== state.selectRequestSeq) return;
      if (proj && proj.pipeline_preset) {
        state.project.pipeline_preset = mergeLoadedPipelinePreset(proj.pipeline_preset, defaultCat);
      }
      if (proj && proj.asset_overrides) {
        state.project.asset_overrides = normalizeAssetOverrides(proj.asset_overrides);
      }
      showToast(t("toast_loaded_proj", { id: item.asset_id }));
    } catch (_) {}
  }

  if (selSeq !== state.selectRequestSeq) return;

  syncControlsFromProject();
  resetSuggestionUI();
  history.reset(history.captureSnapshot());

  const reqId = ++state.buildRequestSeq;
  state.activeBuildCount++;
  setBuildingUI(true);
  try {
    const hasLayers = state.project.asset_overrides.layers.length > 0;
    const data = hasLayers
      ? await apiJson("/api/build-preview", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            bundle_dir: item.bundle_dir,
            asset_id: item.asset_id,
            source_path: item.source_path || null,
            pipeline_preset: state.project.pipeline_preset,
            asset_overrides: state.project.asset_overrides,
            quality: "bake"
          })
        })
      : await apiJson("/api/import-sculta-bundle", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            bundle_dir: item.bundle_dir,
            pipeline_preset: state.project.pipeline_preset,
            asset_overrides: state.project.asset_overrides,
            quality: "bake"
          })
        });

    if (selSeq !== state.selectRequestSeq || reqId !== state.buildRequestSeq) return;

    await applyScultaPreviewResponse(data, {
      displayName: item.name || item.asset_id,
      bundleDir: item.bundle_dir,
      sourcePath: item.source_path || "",
      autoFit: true,
      preserveVisibility: false
    });
    history.reset(history.captureSnapshot());

    if (selSeq !== state.selectRequestSeq || reqId !== state.buildRequestSeq) return;

    const { partsCount } = getScultaStatsSummary();
    showToast(t("toast_sculta_loaded", {
      name: state.activeAssetName,
      parts: partsCount
    }));
  } catch (err) {
    if (selSeq !== state.selectRequestSeq || reqId !== state.buildRequestSeq) return;
    setBuildingUI(false, "ERR", true);
    showToast(t("toast_error", { msg: err.message }), "error");
  } finally {
    state.activeBuildCount = Math.max(0, state.activeBuildCount - 1);
    if (state.activeBuildCount === 0 && state.isBuilding) {
      setBuildingUI(false);
    }
  }
}

async function selectAsset(item) {
  if (!item) return;

  if (isScultaBundleItem(item)) {
    await selectScultaBundleAsset(item);
    return;
  }

  const prevAssetId = state.project?.asset_id || "";
  if (prevAssetId && item.asset_id !== prevAssetId) {
    setCompareABActive(false);
    viewport?.clearCompareSnapshot?.();
    state.lastBuildToken = null;
    state.lastMainVolumeZ = null;
    state.lastPreflightSig = null;
    state.lastPatchStatus = { state: "none", delta_xy: [0, 0] };
    sliceEditor?.close?.();
  }

  const selSeq = ++state.selectRequestSeq;
  closeMobilePartDrill();
  if (isMobileViewport() && state.mobileSheet === "library") {
    setMobileSheet("none");
  }

  // Reset per-asset state cleanly (NEVER leak previous asset's parts, masks, or Sculta mode!)
  state.sourceMode = "sheet";
  state.activeBundleDir = "";
  state.meshStats = null;
  state.lastOrigSize = null;
  state.scultaParts = [];
  state.bakedLayerTransforms = {};
  state.bakedCutParts = {};
  state.selectedSocketId = null;
  state.continuousFire = false;
  viewport?.setContinuousFire?.(false);
  document.getElementById("vp-test-fire-burst")?.classList.remove("active");
  state.hideUpperPartsActive = false;
  disableLayerDragMode();
  history.clear();
  const hideUpperBtn = document.getElementById("vp-hide-upper");
  if (hideUpperBtn) hideUpperBtn.classList.remove("active");
  if (viewport) viewport.setHideUpperParts(false);

  const defaultCat = detectDefaultCategory(item);
  const initialPreset = buildInitialPipelinePreset(item, defaultCat);

  state.project = {
    version: 2,
    asset_id: item.asset_id,
    source_path: item.source_path,
    pipeline_preset: initialPreset,
    asset_overrides: makeFreshOverrides()
  };
  state.autoFitRequestSeq++;
  state.selectedPartId = "base_hull";
  state.baseHullVisible = true;
  markDirty(false);

  state.activeAssetName = item.name || item.asset_id;
  updateActiveAssetHeader();
  updateScultaModeUI();
  renderLibraryList();

  // If asset has a saved .ssproj, load it cleanly
  if (item.has_project) {
    try {
      const proj = await apiJson(`/api/project/load/${encodeURIComponent(item.asset_id)}`);
      if (selSeq !== state.selectRequestSeq) return;
      if (proj && proj.pipeline_preset) {
        state.project.pipeline_preset = mergeLoadedPipelinePreset(proj.pipeline_preset, defaultCat);
      }
      if (proj && proj.asset_overrides) {
        state.project.asset_overrides = normalizeAssetOverrides(proj.asset_overrides);
      }
      showToast(t("toast_loaded_proj", { id: item.asset_id }));
    } catch (_) {
      // Fall back to fresh defaults if load fails
    }
  }

  if (selSeq !== state.selectRequestSeq) return;

  // Keep side_nose synced
  state.project.pipeline_preset.side_nose = state.project.asset_overrides.preflight.side_nose || state.project.pipeline_preset.side_nose || "left";
  syncControlsFromProject();
  resetSuggestionUI();
  history.reset(history.captureSnapshot());

  try {
    let viewInfo = null;
    if (isVoxItem(item)) {
      try {
        viewInfo = await refreshFourViews(state.project.asset_overrides.masks_b64);
      } catch (_) {
        viewInfo = null;
      }
    } else {
      viewInfo = await refreshFourViews(state.project.asset_overrides.masks_b64);
    }
    if (selSeq !== state.selectRequestSeq) return;
    history.reset(history.captureSnapshot());
    const w = viewInfo ? viewInfo.W : 0;
    // Smart Bake on open: W <= 112 automatically runs full Production Bake 1.0x!
    const openQuality = (w > 0 && w <= 112) ? "bake" : "draft";
    await runPreviewBuild(openQuality, true);
  } catch (err) {
    if (selSeq !== state.selectRequestSeq) return;
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

async function handleFileUpload(file) {
  if (!file) return;
  const fd = new FormData();
  fd.append("file", file);
  try {
    const res = await apiJson("/api/upload", { method: "POST", body: fd });
    const isVoxUpload = res.asset_type === "vox" || /\.vox$/i.test(file.name || "");
    showToast(t(isVoxUpload ? "toast_vox_uploaded" : "toast_uploaded", { id: res.asset_id }));
    await loadLibrary();
    const found = state.library.find((x) => x.asset_id === res.asset_id);
    if (found) {
      // Auto-enable BG Clean if inspect_sheet detected opaque background
      await selectAsset(found);
      if (isMobileViewport() && state.mobileSheet === "library") {
        setMobileSheet("none");
      }
      if (res.inspect && res.inspect.needs_bg_clean) {
        state.project.asset_overrides.preflight.clean_bg = true;
        syncControlsFromProject();
        await refreshFourViews(state.project.asset_overrides.masks_b64);
        await runPreviewBuild("auto", true);
      }
    }
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

// ==================== MANUAL SCULTA 3D BUNDLE IMPORT MODAL ====================

function showScultaFormError(msg) {
  const errEl = document.getElementById("sculta-form-error");
  if (!errEl) return;
  if (msg) {
    errEl.textContent = msg;
    errEl.hidden = false;
  } else {
    errEl.textContent = "";
    errEl.hidden = true;
  }
}

function updateScultaSlotDisplay(slotKey) {
  const file = state.scultaImportFiles[slotKey] || null;
  const slotEl = document.getElementById(`sculta-slot-${slotKey}`);
  const nameEl = document.getElementById(`sculta-slot-${slotKey}`)?.querySelector(".sculta-file-name");
  const clrBtn = document.getElementById(`sculta-${slotKey}-clear`);
  if (slotEl) slotEl.classList.toggle("has-file", Boolean(file));
  if (nameEl) {
    if (file) {
      const sz = formatFileSize(file.size);
      nameEl.textContent = sz ? `${file.name} · ${sz}` : file.name;
      nameEl.title = file.name;
      nameEl.classList.remove("is-empty");
    } else {
      nameEl.textContent = t("sculta_no_file");
      nameEl.title = "";
      nameEl.classList.add("is-empty");
    }
  }
  if (clrBtn) clrBtn.hidden = !file;
}

function refreshScultaFileSlotLabels() {
  for (const key of ["glb", "tex", "meta"]) {
    updateScultaSlotDisplay(key);
  }
  const subLbl = document.getElementById("sculta-submit-label");
  if (subLbl) {
    subLbl.textContent = t(state.isImportingSculta ? "sculta_importing" : "sculta_submit");
  }
}

function setScultaFileSlot(slotKey, file) {
  if (!file) {
    state.scultaImportFiles[slotKey] = null;
    const inp = document.getElementById(`sculta-${slotKey}-input`);
    if (inp) inp.value = "";
    updateScultaSlotDisplay(slotKey);
    showScultaFormError("");
    return true;
  }

  const lowerName = String(file.name || "").toLowerCase();
  if (slotKey === "glb" && !/\.(glb|gltf|obj)$/.test(lowerName)) {
    const msg = t("sculta_err_bad_glb");
    showScultaFormError(msg);
    showToast(msg, "warn");
    return false;
  }
  if (slotKey === "tex" && !/\.(png|jpe?g|webp|bmp)$/.test(lowerName)) {
    const msg = t("sculta_err_bad_tex");
    showScultaFormError(msg);
    showToast(msg, "warn");
    return false;
  }
  if (slotKey === "meta" && !lowerName.endsWith(".json")) {
    const msg = t("sculta_err_bad_meta");
    showScultaFormError(msg);
    showToast(msg, "warn");
    return false;
  }

  state.scultaImportFiles[slotKey] = file;
  updateScultaSlotDisplay(slotKey);
  showScultaFormError("");
  return true;
}

function autoAssignDroppedScultaFiles(fileList) {
  const files = Array.from(fileList || []);
  for (const file of files) {
    const low = String(file.name || "").toLowerCase();
    if (/\.(glb|gltf|obj)$/.test(low)) setScultaFileSlot("glb", file);
    else if (/\.(png|jpe?g|webp|bmp)$/.test(low)) setScultaFileSlot("tex", file);
    else if (low.endsWith(".json")) setScultaFileSlot("meta", file);
  }
}

function resetScultaImportModal() {
  state.scultaImportFiles = { glb: null, tex: null, meta: null };
  for (const key of ["glb", "tex", "meta"]) {
    const inp = document.getElementById(`sculta-${key}-input`);
    if (inp) inp.value = "";
  }
  refreshScultaFileSlotLabels();
  showScultaFormError("");
}

function setScultaImportBusy(busy) {
  state.isImportingSculta = !!busy;
  const spinner = document.getElementById("sculta-submit-spinner");
  const subBtn = document.getElementById("btn-sculta-submit");
  const cancelBtn = document.getElementById("btn-sculta-cancel");
  const xBtn = document.getElementById("btn-sculta-x");
  const subLbl = document.getElementById("sculta-submit-label");

  if (spinner) spinner.hidden = !busy;
  if (subBtn) subBtn.disabled = busy;
  if (cancelBtn) cancelBtn.disabled = busy;
  if (xBtn) xBtn.disabled = busy;
  if (subLbl) subLbl.textContent = t(busy ? "sculta_importing" : "sculta_submit");
}

function openScultaImportModal() {
  showScultaFormError("");
  refreshScultaFileSlotLabels();
  const modal = document.getElementById("sculta-import-modal");
  if (modal) modal.classList.add("open");
}

function closeScultaImportModal() {
  if (state.isImportingSculta) return;
  const modal = document.getElementById("sculta-import-modal");
  if (modal) modal.classList.remove("open");
}

async function submitScultaImportModal(e) {
  if (e) e.preventDefault();
  if (state.isImportingSculta) return;

  const { glb, tex, meta } = state.scultaImportFiles;
  if (!glb || !tex) {
    const msg = t("sculta_err_missing_files");
    showScultaFormError(msg);
    showToast(msg, "warn");
    return;
  }

  const qualitySel = document.getElementById("sculta-import-quality");
  const chosenQuality = qualitySel?.value || "bake";

  const fd = new FormData();
  fd.append("glb_file", glb);
  fd.append("texture_sheet", tex);
  if (meta) {
    fd.append("metadata_json", meta);
  }
  fd.append("pipeline_preset_json", JSON.stringify(state.project.pipeline_preset));
  fd.append("quality", chosenQuality);

  showScultaFormError("");
  setScultaImportBusy(true);
  state.activeBuildCount++;
  setBuildingUI(true);
  const reqId = ++state.buildRequestSeq;

  try {
    const data = await apiJson("/api/import-sculta-bundle", {
      method: "POST",
      body: fd
    });

    if (reqId !== state.buildRequestSeq) return;

    const baseName = glb.name.replace(/\.[^.]+$/, "");
    const displayName = data.name || baseName || data.asset_id || "Sculta 3D";

    state.project.asset_overrides = makeFreshOverrides();
    state.bakedLayerTransforms = {};
    disableLayerDragMode();
    markDirty(false);
    resetSuggestionUI();

    await applyScultaPreviewResponse(data, {
      displayName,
      bundleDir: data.bundle_dir || "",
      sourcePath: data.source_path || "",
      autoFit: true,
      preserveVisibility: false
    });
    history.reset(history.captureSnapshot());

    if (reqId !== state.buildRequestSeq) return;

    const { tris, partsCount } = getScultaStatsSummary();
    setScultaImportBusy(false);
    closeScultaImportModal();
    resetScultaImportModal();
    if (isMobileViewport() && state.mobileSheet === "library") {
      setMobileSheet("none");
    }

    showToast(t("toast_sculta_imported", {
      name: displayName,
      tris,
      parts: partsCount
    }), "info", 4200);

    // Refresh library silently in case server registered the imported bundle
    loadLibrary().catch(() => {});
  } catch (err) {
    if (reqId === state.buildRequestSeq) {
      setBuildingUI(false, "ERR", true);
    }
    showScultaFormError(err.message);
    showToast(t("toast_error", { msg: err.message }), "error", 4500);
  } finally {
    setScultaImportBusy(false);
    state.activeBuildCount = Math.max(0, state.activeBuildCount - 1);
    if (state.activeBuildCount === 0 && state.isBuilding) {
      setBuildingUI(false);
    }
  }
}

// ==================== MULTI-REGION 3D PARTS ====================

function syncPartVisibilityToViewport() {
  if (!viewport) return;
  const vis = {};
  if (state.sourceMode === "sculta_3d_glb" && state.scultaParts.length > 0) {
    const hasNativeBaseHull = state.scultaParts.some((p) => p.id === "base_hull");
    for (const p of state.scultaParts) {
      let visible = p.visible !== false;
      if (state.hideUpperPartsActive && !hasNativeBaseHull) {
        const isBase = p.id === "hull" || p.id === "base_hull" || (p.motion_type === "static" && (!p.motion || p.motion.mode === "static"));
        if (!isBase) visible = false;
      }
      vis[p.id] = visible;
    }
    for (const l of (state.project.asset_overrides?.layers || [])) {
      vis[l.id] = state.hideUpperPartsActive ? false : l.visible !== false;
    }
    viewport.setHideUpperParts(hasNativeBaseHull ? state.hideUpperPartsActive : false);
    viewport.setPartVisibilityMap(vis);
    if (viewport.zCutaway < viewport.maxZ) {
      syncZRailUI(viewport.zCutaway, viewport.maxZ);
    }
    return;
  }

  vis.base_hull = state.baseHullVisible;
  for (const p of (state.project.asset_overrides?.parts || [])) {
    vis[p.id] = p.visible !== false;
  }
  for (const l of (state.project.asset_overrides?.layers || [])) {
    vis[l.id] = l.visible !== false;
  }
  viewport.setHideUpperParts(state.hideUpperPartsActive);
  viewport.setPartVisibilityMap(vis);
  if (viewport.zCutaway < viewport.maxZ) {
    syncZRailUI(viewport.zCutaway, viewport.maxZ);
  }
}

function createNewPart(shapeType = "cylinder") {
  const parts = state.project.asset_overrides.parts;
  const idx = parts.length + 1;
  const id = `part_${idx}_${Date.now().toString(36).slice(-3)}`;
  const shape = shapeType === "box"
    ? { type: "box", x0: 0.38, x1: 0.62, y0: 0.45, y1: 0.92, z0: 0.58, z1: 0.92 }
    : { type: "cylinder", cx: 0.5, cy: 0.5, radius: 0.22, z0: 0.55, z1: 1.0 };

  const newPart = {
    id,
    name: shapeType === "box" ? `Box Part ${idx}` : `Turret ${idx}`,
    motion_type: "turret",
    parent_id: "base_hull",
    motion: normalizeMotionSpec(null, "turret"),
    pivot: [0.5, 0.5],
    shapes: [shape],
    override_rounding: null,
    override_hollow: null,
    visible: true
  };
  parts.push(newPart);
  state.selectedPartId = newPart.id;
  markDirty(true);
  history.push(null);
  renderPartsList();
  renderSelectedPartEditor();
  syncLayerXyDragButton();
  inspector.setPartsState(parts, state.selectedPartId);
  schedulePreviewBuild("draft");
  return newPart;
}

function normalizePartRegions(rawParts) {
  if (!Array.isArray(rawParts)) return [];
  return clone(rawParts).map((p, i) => {
    const px = Array.isArray(p.pivot) && Number.isFinite(Number(p.pivot[0])) ? Number(p.pivot[0]) : 0.5;
    const py = Array.isArray(p.pivot) && Number.isFinite(Number(p.pivot[1])) ? Number(p.pivot[1]) : 0.5;
    const mt = p.motion_type || "turret";
    return {
      id: p.id || `part_${i + 1}`,
      name: p.name || `Part ${i + 1}`,
      motion_type: mt,
      parent_id: String(p.parent_id || "base_hull"),
      motion: p.motion ? normalizeMotionSpec(p.motion, mt) : normalizeMotionSpec(null, mt),
      pivot: [px, py],
      shapes: Array.isArray(p.shapes) ? p.shapes : [],
      override_rounding: p.override_rounding ?? null,
      override_hollow: p.override_hollow ?? null,
      visible: p.visible !== false
    };
  });
}

function extractAutoFitSummary(resp, parts) {
  const det = (resp && typeof resp.detected === "object" && resp.detected) ? resp.detected : {};
  const first = parts[0] || null;

  let px = 0.5;
  let py = 0.5;
  if (
    Array.isArray(det.pivot) &&
    det.pivot.length >= 2 &&
    Number.isFinite(Number(det.pivot[0])) &&
    Number.isFinite(Number(det.pivot[1]))
  ) {
    px = Number(det.pivot[0]);
    py = Number(det.pivot[1]);
  } else if (first && Array.isArray(first.pivot) && first.pivot.length >= 2) {
    px = Number.isFinite(Number(first.pivot[0])) ? Number(first.pivot[0]) : 0.5;
    py = Number.isFinite(Number(first.pivot[1])) ? Number(first.pivot[1]) : 0.5;
  }

  let zNorm = null;
  for (const candidate of [det.z_collar_norm, det.z_rotor_norm, det.z_deck_norm, det.z0_norm, det.z_collar]) {
    if (candidate !== undefined && candidate !== null && Number.isFinite(Number(candidate))) {
      const v = Number(candidate);
      if (v >= 0 && v <= 1.0) {
        zNorm = v;
        break;
      }
    }
  }
  if (zNorm === null && first && Array.isArray(first.shapes) && first.shapes.length > 0) {
    const z0s = first.shapes
      .map((s) => Number(s.z0))
      .filter((v) => Number.isFinite(v));
    if (z0s.length > 0) {
      zNorm = Math.min(...z0s);
    }
  }
  const zPct = zNorm !== null ? Math.round(Math.max(0, Math.min(1, zNorm)) * 100) : 0;

  const hasBarrel = typeof det.has_barrel === "boolean"
    ? det.has_barrel
    : parts.some((p) => Array.isArray(p.shapes) && p.shapes.some((s) => s.type === "box"));

  return {
    px: px.toFixed(2),
    py: py.toFixed(2),
    zPct,
    hasBarrel,
    partsCount: parts.length
  };
}

function formatAutoFitToast(tplKey, resp, parts) {
  const { px, py, zPct, hasBarrel, partsCount } = extractAutoFitSummary(resp, parts);
  const labelKey = `autofit_tpl_${tplKey}`;
  const rawLabel = t(labelKey);
  const label = rawLabel === labelKey ? t(`tpl_${tplKey}`) : rawLabel;

  const extras = [];
  if (hasBarrel) {
    extras.push(t("toast_autofit_barrel"));
  }
  if (partsCount > 1) {
    extras.push(
      partsCount === 2
        ? t("toast_autofit_part_two")
        : t("toast_autofit_parts_count", { count: partsCount })
    );
  } else if (!hasBarrel && partsCount === 1) {
    extras.push(t("toast_autofit_part_one"));
  }
  const suffix = extras.length > 0 ? ` · ${extras.join(" · ")}` : "";

  return t("toast_autofit_applied", {
    label,
    px,
    py,
    z: zPct,
    suffix
  });
}

function commitSplitParts(partsList) {
  state.project.asset_overrides.parts = partsList;
  state.selectedPartId = partsList[0]?.id || "base_hull";
  markDirty(true);
  history.push(null);
  renderPartsList();
  renderSelectedPartEditor();
  syncLayerXyDragButton();
  switchInspectorToolMode("parts");
  switchParamTab("parts");
  if (inspector) {
    inspector.setPartsState(state.project.asset_overrides.parts, state.selectedPartId);
  }
  syncPartVisibilityToViewport();
  schedulePreviewBuild("draft");
}

function applyStaticQuickSplitTemplate(tplKey) {
  const rawTpl = state.quickSplitsMap[tplKey] || FALLBACK_QUICK_SPLITS[tplKey];
  if (!rawTpl) return;
  const tplParts = Array.isArray(rawTpl) ? rawTpl : (Array.isArray(rawTpl.parts) ? rawTpl.parts : []);
  commitSplitParts(normalizePartRegions(tplParts));
  showToast(t("toast_template_applied", { name: t(`tpl_${tplKey}`) }));
}

async function applyQuickSplitTemplate(tplKey, triggerBtn = null) {
  const reqSeq = ++state.autoFitRequestSeq;
  const sourcePath = state.project.source_path;

  if (!sourcePath) {
    applyStaticQuickSplitTemplate(tplKey);
    return;
  }

  const btn = triggerBtn || document.querySelector(`[data-template="${tplKey}"]`);
  if (btn) {
    btn.disabled = true;
    btn.setAttribute("aria-busy", "true");
    btn.dataset.activeReq = String(reqSeq);
    btn.textContent = t("autofit_fitting");
  }

  try {
    const resp = await apiJson("/api/auto-fit-split", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        source_path: sourcePath,
        template: tplKey,
        pipeline_preset: state.project.pipeline_preset,
        asset_overrides: state.project.asset_overrides
      })
    });

    if (reqSeq !== state.autoFitRequestSeq || state.project.source_path !== sourcePath) {
      return;
    }

    if (resp && Array.isArray(resp.parts) && resp.parts.length > 0) {
      const fittedParts = normalizePartRegions(resp.parts);
      commitSplitParts(fittedParts);
      showToast(formatAutoFitToast(tplKey, resp, fittedParts), "info", 4200);
      return;
    }

    applyStaticQuickSplitTemplate(tplKey);
  } catch (err) {
    if (reqSeq !== state.autoFitRequestSeq || state.project.source_path !== sourcePath) {
      return;
    }
    console.warn("Auto-fit split failed, falling back to static template:", err);
    applyStaticQuickSplitTemplate(tplKey);
  } finally {
    if (btn && Number(btn.dataset.activeReq) === reqSeq) {
      btn.disabled = false;
      btn.removeAttribute("aria-busy");
      delete btn.dataset.activeReq;
      btn.textContent = t(`tpl_${tplKey}`);
    }
  }
}

function formatMotionLabel(motionType) {
  const mt = String(motionType || "static");
  const key = `motion_${mt}`;
  const label = t(key);
  return label === key ? mt : label;
}

function formatMotionBadgeText(motion, legacyType = "static") {
  const m = motion && typeof motion === "object"
    ? normalizeMotionSpec(motion, legacyType)
    : normalizeMotionSpec(null, legacyType);
  if (m.mode === "static") return t("motion_static");
  const ax = String(m.axis || "z").toUpperCase();
  const dirArrow = m.direction < 0 ? "↺" : "↻";
  if (m.mode === "sweep") {
    return `${ax} ↔ ±${Math.round(m.sweep_deg || 60)}°`;
  }
  if (ax === "X" || ax === "Y") {
    return `${ax} ⇅ ${m.frame_count || 8}f`;
  }
  return `${ax} ${dirArrow} ${Math.round(m.speed_deg_s || 0)}°/s`;
}

function getAllTreeNodes() {
  const isSculta = state.sourceMode === "sculta_3d_glb" && state.scultaParts.length > 0;
  const nodes = [];
  let rootId = "base_hull";

  if (isSculta) {
    const hasBaseHull = state.scultaParts.some((p) => p.id === "base_hull");
    const firstStatic = state.scultaParts.find((p) => p.id === "hull" || p.motion_type === "static") || state.scultaParts[0];
    rootId = hasBaseHull ? "base_hull" : (firstStatic?.id || "base_hull");
    state.scultaParts.forEach((p, idx) => {
      nodes.push({
        id: p.id,
        name: p.id === "base_hull" ? t("part_base_hull") : (p.name || p.id),
        nodeKind: "sculta_root",
        isRoot: p.id === rootId,
        isLayer: false,
        parent_id: p.id === rootId ? null : (p.parent_id || rootId),
        visible: p.visible !== false,
        motion: p.motion || normalizeMotionSpec(null, p.motion_type || "static"),
        motion_type: p.motion_type || "static",
        ref: p,
        idx
      });
    });
  } else {
    nodes.push({
      id: "base_hull",
      name: t("part_base_hull"),
      nodeKind: "base_hull",
      isRoot: true,
      isLayer: false,
      parent_id: null,
      visible: state.baseHullVisible,
      motion: normalizeMotionSpec(null, "static"),
      motion_type: "static",
      ref: null,
      idx: 0
    });
  }

  const parts = Array.isArray(state.project.asset_overrides?.parts) ? state.project.asset_overrides.parts : [];
  parts.forEach((p, idx) => {
    nodes.push({
      id: p.id,
      name: p.name || p.id,
      nodeKind: "cut_part",
      isRoot: false,
      isLayer: false,
      parent_id: p.parent_id || rootId,
      visible: p.visible !== false,
      motion: p.motion ? normalizeMotionSpec(p.motion, p.motion_type || "turret") : normalizeMotionSpec(null, p.motion_type || "turret"),
      motion_type: p.motion_type || "turret",
      ref: p,
      idx
    });
  });

  const layers = Array.isArray(state.project.asset_overrides?.layers) ? state.project.asset_overrides.layers : [];
  layers.forEach((l, idx) => {
    nodes.push({
      id: l.id,
      name: l.name || l.id,
      nodeKind: l.source_kind === "sculta_3d_glb"
        ? "sculta_3d_glb"
        : (l.source_kind === "vox_3d" ? "vox_3d" : "four_view"),
      isRoot: false,
      isLayer: true,
      parent_id: l.parent_id || rootId,
      visible: l.visible !== false,
      motion: normalizeMotionSpec(l.motion, "static"),
      motion_type: deriveLegacyMotionType(l.motion),
      ref: l,
      idx
    });
  });

  return { nodes, rootId };
}

function getDescendantIds(targetId) {
  const { nodes } = getAllTreeNodes();
  const childrenMap = new Map();
  for (const n of nodes) {
    if (!n.parent_id) continue;
    if (!childrenMap.has(n.parent_id)) childrenMap.set(n.parent_id, []);
    childrenMap.get(n.parent_id).push(n.id);
  }
  const result = new Set();
  const stack = [targetId];
  while (stack.length > 0) {
    const cur = stack.pop();
    const kids = childrenMap.get(cur) || [];
    for (const k of kids) {
      if (!result.has(k) && k !== targetId) {
        result.add(k);
        stack.push(k);
      }
    }
  }
  return result;
}

function buildPartsHierarchy() {
  const { nodes, rootId } = getAllTreeNodes();
  const byId = new Map(nodes.map((n) => [n.id, n]));
  const childrenMap = new Map();
  const roots = [];

  for (const n of nodes) {
    if (n.isRoot || !n.parent_id || n.parent_id === n.id || !byId.has(n.parent_id)) {
      if (n.isRoot) {
        roots.push(n);
      } else {
        if (!childrenMap.has(rootId)) childrenMap.set(rootId, []);
        childrenMap.get(rootId).push(n);
      }
    } else {
      if (!childrenMap.has(n.parent_id)) childrenMap.set(n.parent_id, []);
      childrenMap.get(n.parent_id).push(n);
    }
  }

  const ordered = [];
  const visited = new Set();

  const walk = (node, depth, parentName) => {
    if (!node || visited.has(node.id)) return;
    visited.add(node.id);
    ordered.push({ node, depth, parentName });
    const kids = childrenMap.get(node.id) || [];
    for (const kid of kids) {
      walk(kid, depth + 1, node.name);
    }
  };

  for (const r of roots) {
    walk(r, 0, null);
  }
  // Safety pass in case of cycles among non-roots
  for (const n of nodes) {
    if (!visited.has(n.id)) {
      walk(n, 0, null);
    }
  }
  return { ordered, totalCount: nodes.length, rootId };
}

function renderPartsList() {
  const list = document.getElementById("parts-list");
  if (!list) return;
  list.innerHTML = "";

  const cnt = document.getElementById("parts-count");
  const activePartChip = document.getElementById("insp-active-part");
  const { ordered, totalCount } = buildPartsHierarchy();

  const countStr = String(totalCount);
  if (cnt) cnt.textContent = countStr;
  syncMobilePartsBadge(countStr);

  if (activePartChip) {
    const sel = ordered.find((item) => item.node.id === state.selectedPartId);
    activePartChip.textContent = sel ? sel.node.name : "base_hull";
  }

  let colorIdx = 0;
  for (const { node, depth, parentName } of ordered) {
    const isStaticBase = node.isRoot || (node.nodeKind === "sculta_root" && node.motion?.mode === "static");
    const col = isStaticBase ? "#8b97a8" : PART_COLORS[(colorIdx++) % PART_COLORS.length];

    const row = document.createElement("div");
    const cls = ["part-item", "layer-row"];
    if (state.selectedPartId === node.id) cls.push("active");
    if (node.isLayer) cls.push("is-layer");
    if (depth > 0) cls.push("layer-child-indent");
    row.className = cls.join(" ");
    if (depth > 1) {
      row.style.marginInlineStart = `${14 * depth}px`;
    }

    const dot = document.createElement("span");
    dot.className = "part-color-dot";
    dot.style.background = col;

    const info = document.createElement("div");
    info.className = "part-info";

    const titleRow = document.createElement("div");
    titleRow.className = "part-title-row";

    const nameEl = document.createElement("div");
    nameEl.className = "part-name";
    nameEl.textContent = node.name;
    nameEl.title = node.name;
    titleRow.appendChild(nameEl);

    if (node.nodeKind === "four_view") {
      const kb = document.createElement("span");
      kb.className = "layer-kind-badge is-four-view kind-four_view";
      kb.textContent = t("layer_kind_four_view");
      titleRow.appendChild(kb);
    } else if (node.nodeKind === "sculta_3d_glb" || (node.nodeKind === "sculta_root" && !node.isRoot)) {
      const kb = document.createElement("span");
      kb.className = "layer-kind-badge is-sculta kind-sculta_3d_glb";
      kb.textContent = t("layer_kind_sculta");
      titleRow.appendChild(kb);
    } else if (node.nodeKind === "vox_3d") {
      const kb = document.createElement("span");
      kb.className = "layer-kind-badge is-vox kind-vox_3d";
      kb.textContent = t("layer_kind_vox");
      titleRow.appendChild(kb);
    } else if (node.nodeKind === "cut_part") {
      const kb = document.createElement("span");
      kb.className = "layer-kind-badge is-cut kind-cut_part";
      kb.textContent = t("layer_kind_cut");
      titleRow.appendChild(kb);
    }
    if (node.isLayer && node.ref?.mirror_x) {
      const mb = document.createElement("span");
      mb.className = "layer-mirror-badge";
      mb.textContent = "⇄X";
      titleRow.appendChild(mb);
    }

    const sub = document.createElement("div");
    sub.className = "part-sub";

    const mBadge = document.createElement("span");
    const isStatic = !node.motion || node.motion.mode === "static";
    mBadge.className = `layer-motion-badge${isStatic ? " is-static" : ""}`;
    mBadge.textContent = formatMotionBadgeText(node.motion, node.motion_type);
    sub.appendChild(mBadge);

    if (node.nodeKind === "sculta_root" && node.ref) {
      const sz = document.createElement("span");
      sz.className = "part-sub-num";
      sz.textContent = `${node.ref.slices_per_frame || node.ref.slice_count || 0}z`;
      sub.appendChild(sz);
    } else if (node.nodeKind === "cut_part" && node.ref) {
      const sh = document.createElement("span");
      sh.className = "part-sub-num";
      sh.textContent = `${(node.ref.shapes || []).length} shp`;
      sub.appendChild(sh);
    } else if (node.isLayer && node.ref) {
      const tx = node.ref.transform || {};
      const st = document.createElement("span");
      st.className = "part-sub-num";
      const scStr = Math.abs((Number(tx.scale) || 1) - 1) > 0.01 ? ` · ${Number(tx.scale).toFixed(2)}×` : "";
      st.textContent = `Z:${Math.round(Number(tx.z) || 0)}${scStr}`;
      sub.appendChild(st);
    }

    if (depth > 0 && node.parent_id && node.parent_id !== "base_hull" && parentName) {
      const pb = document.createElement("span");
      pb.className = "layer-parent-badge";
      pb.textContent = t("layer_parent_badge", { parent: parentName });
      pb.title = pb.textContent;
      sub.appendChild(pb);
    }

    info.appendChild(titleRow);
    info.appendChild(sub);

    const ctrls = document.createElement("div");
    ctrls.className = "part-controls";

    const visBtn = document.createElement("button");
    visBtn.className = `icon-toggle btn-vis${node.visible ? "" : " off"}`;
    visBtn.type = "button";
    visBtn.title = t("hide_part_tip");
    visBtn.innerHTML = eyeSvg(node.visible);
    visBtn.addEventListener("click", () => {
      if (node.nodeKind === "base_hull") {
        state.baseHullVisible = !state.baseHullVisible;
        renderPartsList();
        syncPartVisibilityToViewport();
        return;
      }
      if (node.nodeKind === "sculta_root" && node.ref) {
        node.ref.visible = node.ref.visible === false;
        renderPartsList();
        renderSelectedPartEditor();
        syncPartVisibilityToViewport();
        syncArticulationControlsState();
        return;
      }
      if (node.ref) {
        node.ref.visible = node.ref.visible === false;
        markDirty(true);
        history.push(null);
        renderPartsList();
        renderSelectedPartEditor();
        syncLayerXyDragButton();
        inspector?.setPartsState?.(state.project.asset_overrides.parts, state.selectedPartId);
        syncPartVisibilityToViewport();
        syncArticulationControlsState();
        schedulePreviewBuild("draft");
      }
    });
    ctrls.appendChild(visBtn);

    if (node.nodeKind === "cut_part" || node.isLayer) {
      const delBtn = document.createElement("button");
      delBtn.className = "icon-toggle danger btn-del";
      delBtn.type = "button";
      delBtn.title = t("delete_part_tip");
      delBtn.textContent = "✕";
      delBtn.addEventListener("click", () => {
        const deletedId = node.id;
        const deletedName = node.name;
        if (node.isLayer) {
          state.project.asset_overrides.layers.splice(node.idx, 1);
        } else {
          state.project.asset_overrides.parts.splice(node.idx, 1);
        }
        // Re-parent any orphaned children cleanly to base_hull
        for (const l of (state.project.asset_overrides.layers || [])) {
          if (l.parent_id === deletedId) l.parent_id = "base_hull";
        }
        for (const p of (state.project.asset_overrides.parts || [])) {
          if (p.parent_id === deletedId) p.parent_id = "base_hull";
        }
        if (Array.isArray(state.project.asset_overrides.sockets)) {
          state.project.asset_overrides.sockets = state.project.asset_overrides.sockets.filter(
            (s) => s.parent_id !== deletedId
          );
        }
        if (state.project.asset_overrides.recoil_by_part) {
          delete state.project.asset_overrides.recoil_by_part[deletedId];
        }
        if (state.selectedPartId === deletedId) {
          state.selectedPartId = "base_hull";
          disableLayerDragMode();
          if (state.mobilePartDrillOpen) {
            closeMobilePartDrill();
          }
        }
        markDirty(true);
        history.push(null);
        renderPartsList();
        renderSelectedPartEditor();
        syncSocketsToViewport();
        syncLayerXyDragButton();
        inspector?.setPartsState?.(state.project.asset_overrides.parts, state.selectedPartId);
        syncPartVisibilityToViewport();
        syncArticulationControlsState();
        syncZRailUI();
        schedulePreviewBuild("draft");
        if (node.isLayer) {
          showToast(t("toast_layer_deleted", { name: deletedName }));
        }
      });
      ctrls.appendChild(delBtn);
    }

    row.appendChild(dot);
    row.appendChild(info);
    row.appendChild(ctrls);

    row.addEventListener("click", (e) => {
      if (e.target.closest("button")) return;
      if (isMobileViewport()) {
        openMobilePartDrill(node.id, node.name);
        return;
      }
      state.selectedPartId = node.id;
      renderPartsList();
      renderSelectedPartEditor();
      syncLayerXyDragButton();
      inspector?.setPartsState?.(state.project.asset_overrides.parts, state.selectedPartId);
      syncZRailUI();
      switchParamTab("parts");
    });

    list.appendChild(row);
  }
}

function eyeSvg(visible) {
  if (visible) {
    return `<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M1 12s4-8 11-8 11 8 11 8-4 8-11 8-11-8-11-8z"/><circle cx="12" cy="12" r="3"/></svg>`;
  }
  return `<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/><line x1="1" y1="1" x2="23" y2="23"/></svg>`;
}

function toggleLayerDragMode() {
  const selLayer = findSelectedExternalLayer();
  if (!selLayer || selLayer.visible === false) {
    disableLayerDragMode();
    return;
  }
  setInteractionMode(state.interactionMode === "layer" ? "camera" : "layer");
}

function handleViewportLayerDrag(dWorldX, dWorldY, isCommit) {
  const layer = findSelectedExternalLayer();
  if (!layer) return;
  const key = `layer-drag:${layer.id}`;
  if (!isCommit) {
    history.beginDrag(key);
    const parentId = layer.parent_id || "base_hull";
    const parentNode = viewport?._lastResolvedById?.get(parentId) || null;
    const pYaw = parentNode ? (Number(parentNode.worldYaw) || 0) : 0;
    const cosP = Math.cos(pYaw);
    const sinP = Math.sin(pYaw);
    const dLocalX = dWorldX * cosP + dWorldY * sinP;
    const dLocalY = -dWorldX * sinP + dWorldY * cosP;
    const sc = Number(state.lastScaleUsed) > 0 ? Number(state.lastScaleUsed) : 1.0;

    layer.transform.x = Number(((Number(layer.transform.x) || 0) + dLocalX / sc).toFixed(2));
    layer.transform.y = Number(((Number(layer.transform.y) || 0) + dLocalY / sc).toFixed(2));
    applyLayerLiveTransform(layer);

    const xInp = document.getElementById("layer-tx-x");
    const xVal = document.getElementById("layer-tx-val-x");
    if (xInp) xInp.value = String(clampNum(layer.transform.x, -256, 256, 0));
    if (xVal) xVal.textContent = `${Number(layer.transform.x).toFixed(1)}px`;

    const yInp = document.getElementById("layer-tx-y");
    const yVal = document.getElementById("layer-tx-val-y");
    if (yInp) yInp.value = String(clampNum(layer.transform.y, -256, 256, 0));
    if (yVal) yVal.textContent = `${Number(layer.transform.y).toFixed(1)}px`;

    markDirty(true);
    history.push(key, 500);
  } else {
    history.endDrag(key);
    renderPartsList();
  }
}

function handleViewportPivotDrag(dWorldX, dWorldY, isCommit) {
  const targetId = state.selectedPartId;
  if (!targetId || targetId === "base_hull" || targetId === "hull") return;
  const vpPart = viewport?.parts?.find((p) => p.id === targetId) || null;
  if (!vpPart) return;
  const key = `pivot-drag:${targetId}`;

  if (isCommit) {
    history.endDrag(key);
    const extLayer = findLayerById(targetId);
    const cutPart = findCutPartById(targetId);
    const scPart = findScultaPartById(targetId);
    const curNorm = extLayer
      ? extLayer.transform.pivot
      : (cutPart ? cutPart.pivot : (scPart ? sliceXyToPivotNorm(vpPart, scPart.pivot_xy?.[0], scPart.pivot_xy?.[1]) : [0.5, 0.5]));
    setPivotCompensated(targetId, curNorm, { commit: true, pushHistory: false });
    return;
  }

  history.beginDrag(key);
  const node = viewport?._lastResolvedById?.get(targetId) || null;
  const wy = node ? (Number(node.worldYaw) || 0) : 0;
  const cosW = Math.cos(wy);
  const sinW = Math.sin(wy);
  const dLocalX = dWorldX * cosW + dWorldY * sinW;
  const dLocalY = -dWorldX * sinW + dWorldY * cosW;

  let nextNorm;
  const extLayer = findLayerById(targetId);
  if (extLayer) {
    const scaleRatio = Math.max(0.05, Number(node?.scaleRatio) || 1.0);
    const [curPx, curPy] = pivotNormToSliceXy(vpPart, extLayer.transform.pivot);
    nextNorm = sliceXyToPivotNorm(vpPart, curPx + dLocalX / scaleRatio, curPy + dLocalY / scaleRatio);
  } else {
    const cutPart = findCutPartById(targetId);
    if (cutPart) {
      const gs = Array.isArray(vpPart.grid_size) ? vpPart.grid_size : null;
      const wW = (Number(gs?.[0]) > 0) ? Number(gs[0]) : Number(viewport?.workingSize?.[0] || 96);
      const wD = (Number(gs?.[1]) > 0) ? Number(gs[1]) : Number(viewport?.workingSize?.[1] || 96);
      nextNorm = [
        clampNum((Number(cutPart.pivot?.[0]) || 0.5) + dLocalX / wW, 0, 1, 0.5),
        clampNum((Number(cutPart.pivot?.[1]) || 0.5) + dLocalY / wD, 0, 1, 0.5)
      ];
    } else {
      const scPart = findScultaPartById(targetId);
      if (!scPart) return;
      const curPx = Number(scPart.pivot_xy?.[0] ?? vpPart.slice_w * 0.5);
      const curPy = Number(scPart.pivot_xy?.[1] ?? vpPart.slice_h * 0.5);
      nextNorm = sliceXyToPivotNorm(vpPart, curPx + dLocalX, curPy + dLocalY);
    }
  }
  setPivotCompensated(targetId, nextNorm, { commit: false, coalesceKey: key, pushHistory: false });
  syncPivotOverlay(true);
}

function handleViewportSocketDrag(dWorldX, dWorldY, isCommit) {
  const sock = getSelectedSocket();
  if (!sock) return;
  const key = `socket-drag:${sock.id}`;
  if (isCommit) {
    history.endDrag(key);
    return;
  }
  history.beginDrag(key);
  const parentNode = viewport?._lastResolvedById?.get(sock.parent_id) || viewport?._lastResolvedById?.get("base_hull") || null;
  const vpPart = parentNode?.part || viewport?.parts?.find((p) => p.id === sock.parent_id) || null;
  const pYaw = parentNode ? (Number(parentNode.worldYaw) || 0) : 0;
  const cosP = Math.cos(pYaw);
  const sinP = Math.sin(pYaw);
  const dLocalX = dWorldX * cosP + dWorldY * sinP;
  const dLocalY = -dWorldX * sinP + dWorldY * cosP;

  const scaleUsed = Number(state.lastScaleUsed) > 0 ? Number(state.lastScaleUsed) : 1.0;
  const effLayerScale = (Number(vpPart?.baked_layer_scale) || 1.0) * (Number(parentNode?.scaleRatio) || 1.0);
  const div = Math.max(1e-4, scaleUsed * effLayerScale);

  sock.offset_1x_px[0] = Number(((Number(sock.offset_1x_px?.[0]) || 0) + dLocalX / div).toFixed(2));
  sock.offset_1x_px[1] = Number(((Number(sock.offset_1x_px?.[1]) || 0) + dLocalY / div).toFixed(2));

  syncActiveSocketSlidersDom(sock);
  markDirty(true);
  syncSocketsToViewport();
  history.push(key, 500);
}

function makeNudgeRow({ idPrefix, label, value, min, max, step, nudgeStep, format, coalesceKey, onInput, onCommit }) {
  const row = document.createElement("div");
  row.className = "nudge-row";

  const lbl = document.createElement("span");
  lbl.className = "nudge-row-lbl";
  lbl.textContent = label;
  lbl.title = label;

  const decBtn = document.createElement("button");
  decBtn.type = "button";
  decBtn.className = "btn btn-xs nudge-step-btn btn-nudge";
  decBtn.textContent = "−";

  const inp = document.createElement("input");
  inp.id = `layer-tx-${idPrefix}`;
  inp.type = "range";
  inp.min = String(min);
  inp.max = String(max);
  inp.step = String(step);
  inp.value = String(clampNum(value, min, max, value));

  const incBtn = document.createElement("button");
  incBtn.type = "button";
  incBtn.className = "btn btn-xs nudge-step-btn btn-nudge";
  incBtn.textContent = "+";

  const valEl = document.createElement("span");
  valEl.id = `layer-tx-val-${idPrefix}`;
  valEl.className = "nudge-val";
  valEl.textContent = format(value);

  const applyVal = (nextVal, isCommit) => {
    const clamped = clampNum(nextVal, min, max, value);
    inp.value = String(clamped);
    valEl.textContent = format(clamped);
    onInput(clamped);
    if (isCommit && onCommit) onCommit(clamped);
  };

  inp.addEventListener("pointerdown", () => history.beginDrag(coalesceKey));
  inp.addEventListener("mousedown", () => history.beginDrag(coalesceKey));
  inp.addEventListener("touchstart", () => history.beginDrag(coalesceKey), { passive: true });
  inp.addEventListener("input", () => {
    const v = Number(inp.value);
    valEl.textContent = format(v);
    onInput(v);
    history.push(coalesceKey, 500);
  });
  inp.addEventListener("change", () => {
    history.endDrag(coalesceKey);
    if (onCommit) onCommit(Number(inp.value));
  });

  decBtn.addEventListener("click", () => {
    const nextVal = Number((Number(inp.value) - nudgeStep).toFixed(3));
    applyVal(nextVal, true);
    history.push(coalesceKey, 500);
  });
  incBtn.addEventListener("click", () => {
    const nextVal = Number((Number(inp.value) + nudgeStep).toFixed(3));
    applyVal(nextVal, true);
    history.push(coalesceKey, 500);
  });

  row.appendChild(lbl);
  row.appendChild(decBtn);
  row.appendChild(inp);
  row.appendChild(incBtn);
  row.appendChild(valEl);
  return row;
}

function renderCustomMotionEditor({ targetId, motion, onLiveUpdate, onRebuildNeeded, onAfterMutate }) {
  const sec = document.createElement("div");
  sec.className = "motion-grid";

  const title = document.createElement("div");
  title.className = "param-section-title";
  title.style.marginBottom = "2px";
  title.textContent = t("sec_layer_motion");
  sec.appendChild(title);

  // Mode pills: static | spin | sweep
  const modeLbl = document.createElement("div");
  modeLbl.className = "param-label-row";
  modeLbl.innerHTML = `<label>${t("lbl_motion_mode")}</label>`;
  sec.appendChild(modeLbl);

  const modeRow = document.createElement("div");
  modeRow.className = "motion-pill-row";
  for (const [mVal, mKey] of [["static", "motion_mode_static"], ["spin", "motion_mode_spin"], ["sweep", "motion_mode_sweep"]]) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = `seg-btn${motion.mode === mVal ? " active" : ""}`;
    btn.textContent = t(mKey);
    btn.addEventListener("click", () => {
      if (motion.mode === mVal) return;
      const prevWasXY = motion.mode !== "static" && (motion.axis === "x" || motion.axis === "y");
      motion.mode = mVal;
      if (mVal !== "static" && Number(motion.speed_deg_s || 0) <= 0) {
        motion.speed_deg_s = mVal === "sweep" ? 90 : 240;
      }
      if (mVal !== "static" && viewport && !viewport.autoAnim) {
        setAutoAnimUI(true);
      }
      const nextIsXY = motion.mode !== "static" && (motion.axis === "x" || motion.axis === "y");
      if (nextIsXY && Number(motion.frame_count || 1) < 2) {
        motion.frame_count = 8;
      }
      markDirty(true);
      onAfterMutate?.();
      history.push(null);
      if (prevWasXY !== nextIsXY || nextIsXY) {
        onRebuildNeeded();
      } else {
        onLiveUpdate();
      }
      renderSelectedPartEditor();
    });
    modeRow.appendChild(btn);
  }
  sec.appendChild(modeRow);

  // Axis pills: z | x | y
  const axisLbl = document.createElement("div");
  axisLbl.className = "param-label-row";
  axisLbl.innerHTML = `<label>${t("lbl_motion_axis")}</label>`;
  sec.appendChild(axisLbl);

  const axisRow = document.createElement("div");
  axisRow.className = "motion-axis-pills";
  for (const [aVal, aKey] of [["z", "motion_axis_z"], ["x", "motion_axis_x"], ["y", "motion_axis_y"]]) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = `seg-btn${motion.axis === aVal ? " active" : ""}`;
    btn.textContent = t(aKey);
    btn.addEventListener("click", () => {
      if (motion.axis === aVal) return;
      const prevWasXY = motion.mode !== "static" && (motion.axis === "x" || motion.axis === "y");
      motion.axis = aVal;
      if (aVal === "z") {
        motion.frame_count = 1;
      } else if (Number(motion.frame_count || 1) < 2) {
        motion.frame_count = 8;
      }
      const nextIsXY = motion.mode !== "static" && (aVal === "x" || aVal === "y");
      markDirty(true);
      onAfterMutate?.();
      history.push(null);
      if (prevWasXY || nextIsXY) {
        onRebuildNeeded();
      } else {
        onLiveUpdate();
      }
      renderSelectedPartEditor();
    });
    axisRow.appendChild(btn);
  }
  sec.appendChild(axisRow);

  if (motion.mode !== "static") {
    // Direction toggle
    const dirRow = document.createElement("div");
    dirRow.className = "motion-dir-row";
    const dirLbl = document.createElement("span");
    dirLbl.style.cssText = "font-size:11px;color:var(--ink-secondary);";
    dirLbl.textContent = t("lbl_motion_direction");
    const dirBtns = document.createElement("div");
    dirBtns.className = "motion-dir-toggle";
    for (const [dVal, dKey] of [[1, "motion_dir_cw"], [-1, "motion_dir_ccw"]]) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `btn btn-xs${Number(motion.direction) === dVal ? " btn-primary active" : ""}`;
      btn.textContent = t(dKey);
      btn.addEventListener("click", () => {
        motion.direction = dVal;
        markDirty(true);
        onAfterMutate?.();
        history.push(null);
        onLiveUpdate();
        renderSelectedPartEditor();
      });
      dirBtns.appendChild(btn);
    }
    dirRow.appendChild(dirLbl);
    dirRow.appendChild(dirBtns);
    sec.appendChild(dirRow);

    // Speed slider (10..900 deg/s)
    sec.appendChild(makeMiniNumericRange(
      t("lbl_motion_speed"),
      clampNum(motion.speed_deg_s, 10, 900, 90),
      10,
      900,
      5,
      (val) => {
        motion.speed_deg_s = val;
        markDirty(true);
        onAfterMutate?.();
        onLiveUpdate();
      },
      (v) => `${Math.round(v)}°/s`,
      `motion:${targetId}:speed`
    ));

    // Sweep slider (10..180 deg)
    if (motion.mode === "sweep") {
      sec.appendChild(makeMiniNumericRange(
        t("lbl_motion_sweep"),
        clampNum(motion.sweep_deg, 10, 180, 60),
        10,
        180,
        1,
        (val) => {
          motion.sweep_deg = val;
          markDirty(true);
          onAfterMutate?.();
          onLiveUpdate();
        },
        (v) => `±${Math.round(v)}°`,
        `motion:${targetId}:sweep`
      ));
    }

    // X/Y multi-frame bake controls
    if (motion.axis === "x" || motion.axis === "y") {
      const frLbl = document.createElement("div");
      frLbl.className = "param-label-row";
      frLbl.innerHTML = `<label>${t("lbl_motion_frames")}</label>`;
      sec.appendChild(frLbl);

      const frRow = document.createElement("div");
      frRow.className = "motion-pill-row";
      const curFrames = Math.max(2, Number(motion.frame_count || 8));
      for (const fc of [4, 6, 8, 12, 16]) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = `seg-btn${curFrames === fc ? " active" : ""}`;
        btn.textContent = `${fc}`;
        btn.addEventListener("click", () => {
          if (motion.frame_count === fc) return;
          motion.frame_count = fc;
          markDirty(true);
          onAfterMutate?.();
          history.push(null);
          onRebuildNeeded();
          renderSelectedPartEditor();
        });
        frRow.appendChild(btn);
      }
      sec.appendChild(frRow);

      const symLbl = document.createElement("div");
      symLbl.className = "param-label-row";
      symLbl.innerHTML = `<label>${t("lbl_symmetry_period")}</label>`;
      sec.appendChild(symLbl);

      const symRow = document.createElement("div");
      symRow.className = "motion-pill-row";
      const curSym = Number(motion.symmetry_period || 360);
      for (const [sp, spKey] of [[360, "symmetry_period_360"], [180, "symmetry_period_180"], [90, "symmetry_period_90"]]) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = `seg-btn${curSym === sp ? " active" : ""}`;
        btn.textContent = t(spKey);
        btn.addEventListener("click", () => {
          if (motion.symmetry_period === sp) return;
          motion.symmetry_period = sp;
          markDirty(true);
          onAfterMutate?.();
          history.push(null);
          onRebuildNeeded();
          renderSelectedPartEditor();
        });
        symRow.appendChild(btn);
      }
      sec.appendChild(symRow);
    }
  }

  return sec;
}

function renderPivotControlsSection({
  targetId,
  pivot,
  pivotZ = 0.5,
  showPivotZ = false,
  onPivotXyLive,
  onPivotXyCommit,
  onPivotZLive,
  onPivotZCommit
}) {
  const sec = document.createElement("div");
  sec.className = "pivot-section";

  const head = document.createElement("div");
  head.className = "pivot-head-row";
  const title = document.createElement("div");
  title.className = "param-section-title";
  title.textContent = t("sec_pivot_point");

  const showBtn = document.createElement("button");
  showBtn.type = "button";
  showBtn.id = "btn-toggle-pivot-overlay";
  showBtn.className = `btn btn-xs${state.showPivotOverlay ? " btn-primary active" : ""}`;
  showBtn.textContent = t("btn_show_pivot");
  showBtn.addEventListener("click", () => {
    state.showPivotOverlay = !state.showPivotOverlay;
    showBtn.classList.toggle("btn-primary", state.showPivotOverlay);
    showBtn.classList.toggle("active", state.showPivotOverlay);
    syncPivotOverlay();
  });

  head.appendChild(title);
  head.appendChild(showBtn);
  sec.appendChild(head);

  const curPx = clampNum(pivot?.[0] ?? 0.5, 0, 1, 0.5);
  const curPy = clampNum(pivot?.[1] ?? 0.5, 0, 1, 0.5);

  // Quick Pivot Presets (Center, Turret Ring, Rear, Front)
  const presetsRow = document.createElement("div");
  presetsRow.className = "pivot-preset-row";
  const presets = [
    ["pivot_preset_center", 0.5, 0.5],
    ["pivot_preset_turret", 0.5, 0.32],
    ["pivot_preset_rear", 0.5, 0.15],
    ["pivot_preset_front", 0.5, 0.75]
  ];
  for (const [lblKey, pxVal, pyVal] of presets) {
    const pb = document.createElement("button");
    pb.type = "button";
    pb.className = "btn btn-xs";
    pb.textContent = t(lblKey);
    pb.addEventListener("click", () => {
      onPivotXyLive(pxVal, pyVal);
      syncPivotOverlay(true);
      onPivotXyCommit(pxVal, pyVal, true);
      renderSelectedPartEditor();
    });
    presetsRow.appendChild(pb);
  }
  sec.appendChild(presetsRow);

  // Pivot X (0%..100%)
  sec.appendChild(makeNudgeRow({
    idPrefix: "pivot-x",
    label: t("lbl_pivot_x"),
    value: curPx,
    min: 0,
    max: 1,
    step: 0.01,
    nudgeStep: 0.02,
    format: (v) => `${Math.round(Number(v) * 100)}%`,
    coalesceKey: `pivot:${targetId}:x`,
    onInput: (v) => {
      const nextX = clampNum(v, 0, 1, 0.5);
      const nextY = clampNum(pivot?.[1] ?? curPy, 0, 1, 0.5);
      onPivotXyLive(nextX, nextY);
      syncPivotOverlay(true);
    },
    onCommit: (v) => {
      const nextX = clampNum(v, 0, 1, 0.5);
      const nextY = clampNum(pivot?.[1] ?? curPy, 0, 1, 0.5);
      onPivotXyCommit(nextX, nextY, false);
      syncPivotOverlay();
    }
  }));

  // Pivot Y (0%..100%)
  sec.appendChild(makeNudgeRow({
    idPrefix: "pivot-y",
    label: t("lbl_pivot_y"),
    value: curPy,
    min: 0,
    max: 1,
    step: 0.01,
    nudgeStep: 0.02,
    format: (v) => `${Math.round(Number(v) * 100)}%`,
    coalesceKey: `pivot:${targetId}:y`,
    onInput: (v) => {
      const nextX = clampNum(pivot?.[0] ?? curPx, 0, 1, 0.5);
      const nextY = clampNum(v, 0, 1, 0.5);
      onPivotXyLive(nextX, nextY);
      syncPivotOverlay(true);
    },
    onCommit: (v) => {
      const nextX = clampNum(pivot?.[0] ?? curPx, 0, 1, 0.5);
      const nextY = clampNum(v, 0, 1, 0.5);
      onPivotXyCommit(nextX, nextY, false);
      syncPivotOverlay();
    }
  }));

  // Pivot Z (0%..100%, shown for X/Y vertical axis rotation like tail rotors or pitching barrels)
  if (showPivotZ) {
    sec.appendChild(makeNudgeRow({
      idPrefix: "pivot-z",
      label: t("lbl_pivot_z"),
      value: clampNum(pivotZ, 0, 1, 0.5),
      min: 0,
      max: 1,
      step: 0.02,
      nudgeStep: 0.05,
      format: (v) => `${Math.round(Number(v) * 100)}%`,
      coalesceKey: `pivot:${targetId}:z`,
      onInput: (v) => {
        const nextZ = clampNum(v, 0, 1, 0.5);
        onPivotZLive?.(nextZ);
        viewport?.setPivotOverlay?.(targetId, true, nextZ);
      },
      onCommit: (v) => {
        const nextZ = clampNum(v, 0, 1, 0.5);
        onPivotZCommit?.(nextZ);
        syncPivotOverlay();
      }
    }));
  }

  return sec;
}

function triggerTestFireForPart(partId = null) {
  const sockets = state.project.asset_overrides?.sockets || [];
  const hasMuzzle = sockets.some((s) => s.kind === "muzzle" && (!partId || s.parent_id === partId));
  if (!hasMuzzle) {
    showToast(t("toast_no_muzzle_sockets"), "info", 2200);
    return null;
  }
  syncSocketsToViewport();
  return viewport?.triggerTestFire?.({ partId }) || null;
}

function createSmartSocketForPart(targetId, kind) {
  const sockets = state.project.asset_overrides.sockets || (state.project.asset_overrides.sockets = []);
  const vpPart = viewport?.parts?.find((p) => p.id === targetId) || null;
  const scaleUsed = Math.max(0.1, Number(state.lastScaleUsed) || 1.0);
  const bakedLayerScale = Math.max(0.05, Number(vpPart?.baked_layer_scale) || 1.0);
  const pxDiv = scaleUsed * bakedLayerScale;

  const sh = Number(vpPart?.slice_h || 40);
  const pivY = Number(vpPart?.pivot_xy?.[1] ?? sh * 0.5);
  const frontY = (sh - pivY) / pxDiv;
  const rearY = -pivY / pxDiv;

  const spf = Number(vpPart?.slices_per_frame || vpPart?.slice_count || 16);
  const dzRef = Number(viewport?.canonicalDz) > 0 ? Number(viewport.canonicalDz) : 1.0;
  const zBase = Number(vpPart?.z_base_local) || 0;
  const midZ1x = Math.max(0, Math.round(((spf * 0.55 - zBase) * dzRef) / pxDiv));

  let offset = [0, 0];
  let z1x = midZ1x;
  let yawDeg = 0;
  if (kind === "muzzle") {
    offset = [0, Number((frontY * 0.9).toFixed(1))];
  } else if (kind === "exhaust") {
    offset = [0, Number((rearY * 0.85).toFixed(1))];
    z1x = Math.max(0, Math.round(midZ1x * 0.8));
    yawDeg = 180;
  } else if (kind === "light") {
    offset = [0, Number((frontY * 0.85).toFixed(1))];
    z1x = Math.max(0, Math.round(midZ1x * 0.6));
  }

  const sameKindCount = sockets.filter((s) => s.parent_id === targetId && s.kind === kind).length;
  const rawId = `${kind}_${Date.now().toString(36).slice(-4)}_${sameKindCount + 1}`;
  let uid = rawId;
  let suffix = 2;
  while (sockets.some((s) => s.id === uid)) {
    uid = `${rawId}_${suffix++}`;
  }

  const kindLabel = t(`socket_kind_${kind}`);
  const spec = normalizeSocketSpec({
    id: uid,
    name: `${kindLabel} ${sameKindCount + 1}`,
    kind,
    parent_id: targetId,
    offset_1x_px: offset,
    z_1x_px: z1x,
    yaw_deg: yawDeg,
    color: SOCKET_KIND_DEFAULT_COLORS[kind] || "#38e8ff",
    fire_group: "main",
    fire_order: sameKindCount,
    draw_layer: "auto"
  });
  sockets.push(spec);
  state.selectedSocketId = spec.id;
  markDirty(true);
  history.push(null);
  syncSocketsToViewport();
  renderSelectedPartEditor();
  showToast(t("toast_socket_added", { name: spec.name }), "info", 1800);
  return spec;
}

function renderSocketsEditorSection(targetId, partKind = "external") {
  const sec = document.createElement("div");
  sec.className = "sockets-section";

  const sockets = state.project.asset_overrides.sockets || (state.project.asset_overrides.sockets = []);
  const partSockets = sockets.filter((s) => s.parent_id === targetId);

  const head = document.createElement("div");
  head.className = "sockets-head-row";
  const title = document.createElement("div");
  title.className = "param-section-title";
  title.textContent = t("sec_sockets");
  const cntBadge = document.createElement("span");
  cntBadge.className = "glb-badge";
  cntBadge.textContent = String(partSockets.length);
  head.appendChild(title);
  head.appendChild(cntBadge);
  sec.appendChild(head);

  // Quick-add 4 socket types
  const addRow = document.createElement("div");
  addRow.className = "socket-add-row";
  const addKinds = [
    ["muzzle", "btn_add_muzzle"],
    ["exhaust", "btn_add_exhaust"],
    ["light", "btn_add_light"],
    ["custom", "btn_add_custom_socket"]
  ];
  for (const [k, lblKey] of addKinds) {
    const ab = document.createElement("button");
    ab.type = "button";
    ab.className = "btn btn-xs";
    ab.textContent = t(lblKey);
    ab.addEventListener("click", () => createSmartSocketForPart(targetId, k));
    addRow.appendChild(ab);
  }
  sec.appendChild(addRow);

  // Auto-select first socket on this part if none on this part is currently selected
  if (partSockets.length > 0 && !partSockets.some((s) => s.id === state.selectedSocketId)) {
    state.selectedSocketId = partSockets[0].id;
    viewport?.setSocketsData?.(sockets, state.project.asset_overrides.recoil_by_part || {}, state.selectedSocketId);
    syncDragModeBar();
  }

  const list = document.createElement("div");
  list.className = "socket-list";
  if (partSockets.length === 0) {
    const empty = document.createElement("p");
    empty.className = "param-note";
    empty.textContent = t("sockets_empty_hint");
    list.appendChild(empty);
  } else {
    for (const sock of partSockets) {
      const chip = document.createElement("div");
      chip.className = `socket-chip-row${sock.id === state.selectedSocketId ? " active" : ""}`;

      const sw = document.createElement("span");
      sw.className = "socket-color-dot";
      sw.style.background = sock.color || "#38e8ff";

      const nameEl = document.createElement("span");
      nameEl.className = "socket-chip-name";
      nameEl.textContent = sock.name || sock.id;

      const kindEl = document.createElement("span");
      kindEl.className = "socket-chip-kind";
      kindEl.textContent = t(`socket_kind_${sock.kind}`);

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "icon-toggle danger btn-del socket-chip-del";
      delBtn.textContent = "✕";
      delBtn.title = t("delete_part_tip");
      delBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        const idx = sockets.findIndex((s) => s.id === sock.id);
        if (idx >= 0) sockets.splice(idx, 1);
        if (state.selectedSocketId === sock.id) {
          const nextOnPart = sockets.find((s) => s.parent_id === targetId);
          state.selectedSocketId = nextOnPart ? nextOnPart.id : null;
        }
        markDirty(true);
        history.push(null);
        syncSocketsToViewport();
        renderSelectedPartEditor();
      });

      chip.addEventListener("click", () => {
        state.selectedSocketId = sock.id;
        syncSocketsToViewport();
        renderSelectedPartEditor();
      });

      chip.appendChild(sw);
      chip.appendChild(nameEl);
      chip.appendChild(kindEl);
      chip.appendChild(delBtn);
      list.appendChild(chip);
    }
  }
  sec.appendChild(list);

  // Selected socket detail card
  const selSock = partSockets.find((s) => s.id === state.selectedSocketId) || null;
  if (selSock) {
    const card = document.createElement("div");
    card.className = "socket-detail-card";

    // Name + Color
    const topRow = document.createElement("div");
    topRow.className = "socket-detail-top";
    const nameWrap = document.createElement("div");
    nameWrap.className = "param-row";
    nameWrap.style.flex = "1";
    nameWrap.innerHTML = `<div class="param-label-row"><label>${t("lbl_socket_name")}</label></div>`;
    const nInp = document.createElement("input");
    nInp.type = "text";
    nInp.className = "cad-input";
    nInp.value = selSock.name || selSock.id;
    nInp.addEventListener("input", () => {
      selSock.name = nInp.value;
      markDirty(true);
      history.push(`sock:${selSock.id}:name`, 500);
      syncSocketsToViewport();
      const chipName = list.querySelector(".socket-chip-row.active .socket-chip-name");
      if (chipName) chipName.textContent = selSock.name || selSock.id;
    });
    nameWrap.appendChild(nInp);

    const colWrap = document.createElement("div");
    colWrap.className = "param-row";
    colWrap.innerHTML = `<div class="param-label-row"><label>${t("lbl_socket_color")}</label></div>`;
    const colInp = document.createElement("input");
    colInp.type = "color";
    colInp.className = "cad-color-input";
    colInp.value = /^#[0-9a-f]{6}$/i.test(selSock.color || "") ? selSock.color : "#38e8ff";
    colInp.addEventListener("input", () => {
      selSock.color = colInp.value;
      markDirty(true);
      history.push(`sock:${selSock.id}:color`, 500);
      syncSocketsToViewport();
      const dot = list.querySelector(".socket-chip-row.active .socket-color-dot");
      if (dot) dot.style.background = selSock.color;
    });
    colWrap.appendChild(colInp);

    topRow.appendChild(nameWrap);
    topRow.appendChild(colWrap);
    card.appendChild(topRow);

    // Offset X / Y / Z / Yaw
    card.appendChild(makeNudgeRow({
      idPrefix: "sock-x",
      label: t("lbl_socket_x"),
      value: Number(selSock.offset_1x_px?.[0] ?? 0),
      min: -256,
      max: 256,
      step: 0.5,
      nudgeStep: 1,
      format: (v) => `${Number(v).toFixed(1)}px`,
      coalesceKey: `sock:${selSock.id}:x`,
      onInput: (v) => {
        selSock.offset_1x_px[0] = Number(v);
        markDirty(true);
        syncSocketsToViewport();
      }
    }));

    card.appendChild(makeNudgeRow({
      idPrefix: "sock-y",
      label: t("lbl_socket_y"),
      value: Number(selSock.offset_1x_px?.[1] ?? 0),
      min: -256,
      max: 256,
      step: 0.5,
      nudgeStep: 1,
      format: (v) => `${Number(v).toFixed(1)}px`,
      coalesceKey: `sock:${selSock.id}:y`,
      onInput: (v) => {
        selSock.offset_1x_px[1] = Number(v);
        markDirty(true);
        syncSocketsToViewport();
      }
    }));

    card.appendChild(makeNudgeRow({
      idPrefix: "sock-z",
      label: t("lbl_socket_z"),
      value: Number(selSock.z_1x_px ?? 0),
      min: -60,
      max: 260,
      step: 0.5,
      nudgeStep: 1,
      format: (v) => `${Number(v).toFixed(1)}px`,
      coalesceKey: `sock:${selSock.id}:z`,
      onInput: (v) => {
        selSock.z_1x_px = Number(v);
        markDirty(true);
        syncSocketsToViewport();
      }
    }));

    card.appendChild(makeNudgeRow({
      idPrefix: "sock-yaw",
      label: t("lbl_socket_yaw"),
      value: Number(selSock.yaw_deg ?? 0),
      min: -180,
      max: 180,
      step: 1,
      nudgeStep: 5,
      format: (v) => `${Math.round(v)}°`,
      coalesceKey: `sock:${selSock.id}:yaw`,
      onInput: (v) => {
        selSock.yaw_deg = Math.round(v);
        markDirty(true);
        syncSocketsToViewport();
      }
    }));

    // Draw layer (auto / front / back)
    const dlRow = document.createElement("div");
    dlRow.className = "param-row";
    dlRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_socket_draw_layer")}</label></div>`;
    const dlSel = document.createElement("select");
    dlSel.className = "cad-select";
    dlSel.style.width = "100%";
    for (const [val, key] of [["auto", "draw_layer_auto"], ["front", "draw_layer_front"], ["back", "draw_layer_back"]]) {
      const opt = document.createElement("option");
      opt.value = val;
      opt.textContent = t(key);
      if ((selSock.draw_layer || "auto") === val) opt.selected = true;
      dlSel.appendChild(opt);
    }
    dlSel.addEventListener("change", () => {
      selSock.draw_layer = dlSel.value || "auto";
      markDirty(true);
      history.push(null);
      syncSocketsToViewport();
    });
    dlRow.appendChild(dlSel);
    card.appendChild(dlRow);

    // Fire Group + Fire Order
    const fgGrid = document.createElement("div");
    fgGrid.className = "socket-fg-grid";

    const fgWrap = document.createElement("div");
    fgWrap.className = "param-row";
    fgWrap.innerHTML = `<div class="param-label-row"><label>${t("lbl_socket_fire_group")}</label></div>`;
    const fgInp = document.createElement("input");
    fgInp.type = "text";
    fgInp.className = "cad-input";
    fgInp.value = selSock.fire_group || "main";
    fgInp.addEventListener("input", () => {
      selSock.fire_group = fgInp.value.trim() || "main";
      markDirty(true);
      history.push(`sock:${selSock.id}:fg`, 500);
      syncSocketsToViewport();
    });
    fgWrap.appendChild(fgInp);

    const foWrap = document.createElement("div");
    foWrap.className = "param-row";
    foWrap.innerHTML = `<div class="param-label-row"><label>${t("lbl_socket_fire_order")}</label></div>`;
    const foInp = document.createElement("input");
    foInp.type = "number";
    foInp.className = "cad-input";
    foInp.step = "1";
    foInp.value = String(Math.round(Number(selSock.fire_order ?? 0)));
    foInp.addEventListener("input", () => {
      selSock.fire_order = Math.round(Number(foInp.value) || 0);
      markDirty(true);
      history.push(`sock:${selSock.id}:fo`, 500);
      syncSocketsToViewport();
    });
    foWrap.appendChild(foInp);

    fgGrid.appendChild(fgWrap);
    fgGrid.appendChild(foWrap);
    card.appendChild(fgGrid);

    sec.appendChild(card);
  }

  return sec;
}

function renderRecoilEditorSection(targetId, partKind = "external") {
  const sec = document.createElement("div");
  sec.className = "recoil-section";

  const map = state.project.asset_overrides.recoil_by_part || (state.project.asset_overrides.recoil_by_part = {});
  const defaultDist = partKind === "cut_part" ? 4.0 : 6.0;
  const rec = map[targetId]
    ? normalizeRecoilSpec(map[targetId], defaultDist)
    : normalizeRecoilSpec(null, defaultDist);

  const commitRecoil = (coalesceKey = null, rerender = false) => {
    map[targetId] = normalizeRecoilSpec(rec, defaultDist);
    markDirty(true);
    syncSocketsToViewport();
    if (coalesceKey === false) return;
    history.push(coalesceKey, 500);
    if (rerender) renderSelectedPartEditor();
  };

  const head = document.createElement("div");
  head.className = "recoil-head-row";
  const title = document.createElement("div");
  title.className = "param-section-title";
  title.textContent = t("sec_recoil");

  const fireBtn = document.createElement("button");
  fireBtn.type = "button";
  fireBtn.className = "btn btn-xs btn-teal";
  fireBtn.textContent = `⚡ ${t("btn_test_fire")}`;
  fireBtn.addEventListener("click", () => triggerTestFireForPart(targetId));

  head.appendChild(title);
  head.appendChild(fireBtn);
  sec.appendChild(head);

  const enLbl = document.createElement("label");
  enLbl.className = "param-inline-check";
  const enSpan = document.createElement("span");
  enSpan.textContent = t("lbl_recoil_enable");
  const enChk = document.createElement("input");
  enChk.type = "checkbox";
  enChk.className = "cad-check";
  enChk.checked = Boolean(rec.enabled);
  enChk.addEventListener("change", () => {
    rec.enabled = enChk.checked;
    commitRecoil(null, true);
  });
  enLbl.appendChild(enSpan);
  enLbl.appendChild(enChk);
  sec.appendChild(enLbl);

  if (partKind === "cut_part") {
    const hint = document.createElement("p");
    hint.className = "recoil-cut-hint";
    hint.textContent = t("recoil_cut_part_hint");
    sec.appendChild(hint);
  }

  if (rec.enabled) {
    sec.appendChild(makeNudgeRow({
      idPrefix: "rec-dist",
      label: t("lbl_recoil_dist"),
      value: rec.distance_px,
      min: 0,
      max: 32,
      step: 0.5,
      nudgeStep: 1,
      format: (v) => `${Number(v).toFixed(1)}px`,
      coalesceKey: `rec:${targetId}:dist`,
      onInput: (v) => {
        rec.distance_px = Number(v);
        commitRecoil(false, false);
      }
    }));

    sec.appendChild(makeNudgeRow({
      idPrefix: "rec-dur",
      label: t("lbl_recoil_dur"),
      value: rec.duration_ms,
      min: 40,
      max: 1000,
      step: 10,
      nudgeStep: 20,
      format: (v) => `${Math.round(v)}ms`,
      coalesceKey: `rec:${targetId}:dur`,
      onInput: (v) => {
        rec.duration_ms = Math.round(v);
        commitRecoil(false, false);
      }
    }));

    const modeRow = document.createElement("div");
    modeRow.className = "param-row";
    modeRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_recoil_mode")}</label></div>`;
    const modeSel = document.createElement("select");
    modeSel.className = "cad-select";
    modeSel.style.width = "100%";
    for (const [val, key] of [["alternate", "recoil_mode_alternate"], ["simultaneous", "recoil_mode_simultaneous"]]) {
      const opt = document.createElement("option");
      opt.value = val;
      opt.textContent = t(key);
      if (rec.fire_mode === val) opt.selected = true;
      modeSel.appendChild(opt);
    }
    modeSel.addEventListener("change", () => {
      rec.fire_mode = modeSel.value === "simultaneous" ? "simultaneous" : "alternate";
      commitRecoil(null, false);
    });
    modeRow.appendChild(modeSel);
    sec.appendChild(modeRow);

    sec.appendChild(makeNudgeRow({
      idPrefix: "rec-rpm",
      label: t("lbl_recoil_rpm"),
      value: rec.rpm,
      min: 10,
      max: 1200,
      step: 10,
      nudgeStep: 30,
      format: (v) => `${Math.round(v)}`,
      coalesceKey: `rec:${targetId}:rpm`,
      onInput: (v) => {
        rec.rpm = Math.round(v);
        commitRecoil(false, false);
      }
    }));
  }

  return sec;
}

function renderExternalLayerEditor(body, layer) {
  // Name
  const nameRow = document.createElement("div");
  nameRow.className = "param-row";
  nameRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_part_name")}</label></div>`;
  const nameInput = document.createElement("input");
  nameInput.className = "cad-input";
  nameInput.type = "text";
  nameInput.value = layer.name || layer.id;
  nameInput.addEventListener("input", () => {
    layer.name = nameInput.value;
    markDirty(true);
    history.push(`layer:${layer.id}:name`, 500);
    renderPartsList();
  });
  nameRow.appendChild(nameInput);
  body.appendChild(nameRow);

  // Parent selector (cycle-safe)
  const descendants = getDescendantIds(layer.id);
  const { nodes } = getAllTreeNodes();
  const parentRow = document.createElement("div");
  parentRow.className = "param-row";
  parentRow.innerHTML = `<div class="param-label-row"><label>${t("add_layer_parent_lbl")}</label></div>`;
  const parentSel = document.createElement("select");
  parentSel.className = "cad-select";
  parentSel.style.width = "100%";
  for (const n of nodes) {
    if (n.id === layer.id || descendants.has(n.id)) continue;
    const opt = document.createElement("option");
    opt.value = n.id;
    opt.textContent = n.name;
    if ((layer.parent_id || "base_hull") === n.id) opt.selected = true;
    parentSel.appendChild(opt);
  }
  parentSel.addEventListener("change", () => {
    layer.parent_id = parentSel.value || "base_hull";
    markDirty(true);
    history.push(null);
    renderPartsList();
    renderSelectedPartEditor();
    schedulePreviewBuild("draft");
  });
  parentRow.appendChild(parentSel);
  body.appendChild(parentRow);

  // Snap-to-Top & Reset Transform bar
  const snapBar = document.createElement("div");
  snapBar.className = "layer-snap-bar";

  const snapBtn = document.createElement("button");
  snapBtn.type = "button";
  snapBtn.className = "btn btn-xs btn-teal";
  snapBtn.textContent = t("btn_auto_snap_top");
  snapBtn.addEventListener("click", () => {
    const parentId = layer.parent_id || "base_hull";
    const bounds = viewport?.getPartBoundsInfo?.(parentId);
    const zTop = bounds?.z_top ?? state.project.pipeline_preset.slice_count ?? 36;
    layer.transform.z = Math.round(zTop);
    markDirty(true);
    applyLayerLiveTransform(layer);
    history.push(null);
    renderPartsList();
    renderSelectedPartEditor();
    showToast(t("toast_snap_top", { z: layer.transform.z }));
  });

  const resetBtn = document.createElement("button");
  resetBtn.type = "button";
  resetBtn.className = "btn btn-xs";
  resetBtn.textContent = t("btn_reset_transform");
  resetBtn.addEventListener("click", () => {
    const prevScale = Number(layer.transform.scale || 1.0);
    layer.transform.x = 0;
    layer.transform.y = 0;
    layer.transform.z = 0;
    layer.transform.scale = 1.0;
    layer.transform.yaw_deg = 0;
    markDirty(true);
    history.push(null);
    if (Math.abs(prevScale - 1.0) > 0.005) {
      schedulePreviewBuild("draft");
    } else {
      applyLayerLiveTransform(layer);
    }
    renderPartsList();
    renderSelectedPartEditor();
    showToast(t("toast_reset_transform"));
  });

  snapBar.appendChild(snapBtn);
  snapBar.appendChild(resetBtn);
  body.appendChild(snapBar);
  body.appendChild(renderLayerKitbashControls(getKitbashCtx(), layer));

  // Transform Section
  const txTitle = document.createElement("div");
  txTitle.className = "param-section-title";
  txTitle.textContent = t("sec_layer_transform");
  body.appendChild(txTitle);

  const tx = layer.transform;
  const maxZRange = Math.max(96, Math.round((state.project.pipeline_preset.slice_count || 36) * 2.5));

  body.appendChild(makeNudgeRow({
    idPrefix: "x",
    label: t("lbl_layer_x"),
    value: Number(tx.x || 0),
    min: -256,
    max: 256,
    step: 0.5,
    nudgeStep: 1,
    format: (v) => `${Number(v).toFixed(1)}px`,
    coalesceKey: `layer:${layer.id}:x`,
    onInput: (v) => {
      tx.x = v;
      markDirty(true);
      applyLayerLiveTransform(layer);
    },
    onCommit: () => renderPartsList()
  }));

  body.appendChild(makeNudgeRow({
    idPrefix: "y",
    label: t("lbl_layer_y"),
    value: Number(tx.y || 0),
    min: -256,
    max: 256,
    step: 0.5,
    nudgeStep: 1,
    format: (v) => `${Number(v).toFixed(1)}px`,
    coalesceKey: `layer:${layer.id}:y`,
    onInput: (v) => {
      tx.y = v;
      markDirty(true);
      applyLayerLiveTransform(layer);
    },
    onCommit: () => renderPartsList()
  }));

  body.appendChild(makeNudgeRow({
    idPrefix: "z",
    label: t("lbl_layer_z"),
    value: Number(tx.z || 0),
    min: -16,
    max: maxZRange,
    step: 1,
    nudgeStep: 1,
    format: (v) => `${Math.round(v)}`,
    coalesceKey: `layer:${layer.id}:z`,
    onInput: (v) => {
      tx.z = Math.round(v);
      markDirty(true);
      applyLayerLiveTransform(layer);
    },
    onCommit: () => renderPartsList()
  }));

  body.appendChild(makeNudgeRow({
    idPrefix: "scale",
    label: t("lbl_layer_scale"),
    value: Number(tx.scale || 1.0),
    min: 0.25,
    max: 2.5,
    step: 0.05,
    nudgeStep: 0.05,
    format: (v) => `${Number(v).toFixed(2)}×`,
    coalesceKey: `layer:${layer.id}:scale`,
    onInput: (v) => {
      tx.scale = Number(v);
      markDirty(true);
      applyLayerLiveTransform(layer);
    },
    onCommit: () => {
      renderPartsList();
      schedulePreviewBuild("draft");
    }
  }));

  body.appendChild(makeNudgeRow({
    idPrefix: "yaw",
    label: t("lbl_layer_yaw"),
    value: Number(tx.yaw_deg || 0),
    min: -180,
    max: 180,
    step: 1,
    nudgeStep: 5,
    format: (v) => `${Math.round(v)}°`,
    coalesceKey: `layer:${layer.id}:yaw`,
    onInput: (v) => {
      tx.yaw_deg = Math.round(v);
      markDirty(true);
      applyLayerLiveTransform(layer);
    },
    onCommit: () => renderPartsList()
  }));

  // Rotation Pivot Point controls (Pivot X, Pivot Y, and Pivot Z for X/Y vertical rotation)
  if (!Array.isArray(tx.pivot) || tx.pivot.length < 2) tx.pivot = [0.5, 0.5];
  const isXyMotion = layer.motion && layer.motion.mode !== "static" && (layer.motion.axis === "x" || layer.motion.axis === "y");
  body.appendChild(renderPivotControlsSection({
    targetId: layer.id,
    pivot: tx.pivot,
    pivotZ: tx.pivot_z ?? 0.5,
    showPivotZ: Boolean(isXyMotion),
    onPivotXyLive: (px, py) => {
      setPivotCompensated(layer.id, [px, py], { commit: false, pushHistory: false });
    },
    onPivotXyCommit: (px, py, fromPreset = false) => {
      setPivotCompensated(layer.id, [px, py], { commit: true, pushHistory: Boolean(fromPreset) });
    },
    onPivotZLive: (pz) => {
      tx.pivot_z = Number(pz.toFixed(3));
      markDirty(true);
    },
    onPivotZCommit: () => {
      history.push(null);
      schedulePreviewBuild("draft");
    }
  }));

  // Custom Motion Editor
  body.appendChild(renderCustomMotionEditor({
    targetId: layer.id,
    motion: layer.motion,
    onLiveUpdate: () => applyLayerLiveTransform(layer),
    onRebuildNeeded: () => schedulePreviewBuild("draft"),
    onAfterMutate: () => {
      renderPartsList();
      syncArticulationControlsState();
    }
  }));

  // Collapsible Per-Layer Geometry Overrides
  const details = document.createElement("details");
  details.className = "layer-geom-details";
  if (state.layerGeomOpen) details.open = true;
  details.addEventListener("toggle", () => {
    state.layerGeomOpen = details.open;
  });

  const summary = document.createElement("summary");
  summary.textContent = t("sec_layer_geom_overrides");
  details.appendChild(summary);

  const gBody = document.createElement("div");
  gBody.className = "layer-geom-body";
  const gov = layer.geometry_overrides || (layer.geometry_overrides = {});

  // Helper for numeric override with Inherit toggle
  const addNumericOverride = (key, labelKey, defVal, min, max, step, fmt) => {
    const hasOv = gov[key] !== undefined && gov[key] !== null;
    const wrap = document.createElement("div");
    wrap.className = "param-row";
    const lbl = document.createElement("label");
    lbl.className = "param-inline-check";
    lbl.innerHTML = `<span>${t(labelKey)}</span>`;
    const chkWrap = document.createElement("span");
    chkWrap.style.cssText = "display:inline-flex;align-items:center;gap:5px;font-size:10px;color:var(--ink-muted);";
    const inhLbl = document.createElement("span");
    inhLbl.textContent = hasOv ? "" : t("geom_inherit_global");
    const chk = document.createElement("input");
    chk.type = "checkbox";
    chk.className = "cad-check";
    chk.checked = hasOv;
    chk.addEventListener("change", () => {
      if (chk.checked) {
        gov[key] = state.project.pipeline_preset[key] ?? defVal;
      } else {
        delete gov[key];
      }
      markDirty(true);
      history.push(null);
      renderSelectedPartEditor();
      schedulePreviewBuild("draft");
    });
    chkWrap.appendChild(inhLbl);
    chkWrap.appendChild(chk);
    lbl.appendChild(chkWrap);
    wrap.appendChild(lbl);

    if (hasOv) {
      wrap.appendChild(makeMiniNumericRange("", Number(gov[key]), min, max, step, (val) => {
        gov[key] = val;
        markDirty(true);
        schedulePreviewBuild("draft");
      }, fmt, `layer:${layer.id}:geom:${key}`));
    }
    gBody.appendChild(wrap);
  };

  addNumericOverride("rounding", "lbl_geom_rounding", 0.15, 0, 1, 0.05, (v) => `${Math.round(v * 100)}%`);
  addNumericOverride("bevel", "lbl_geom_bevel", 0.15, 0, 1, 0.05, (v) => `${Math.round(v * 100)}%`);

  // Symmetry select (Inherit / Off / On)
  const symRow = document.createElement("div");
  symRow.className = "param-row";
  symRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_geom_symmetry")}</label></div>`;
  const symSel = document.createElement("select");
  symSel.className = "cad-select";
  symSel.style.width = "100%";
  const curSym = gov.symmetry === undefined || gov.symmetry === null ? "inherit" : (gov.symmetry ? "true" : "false");
  for (const [val, text] of [["inherit", t("geom_inherit_global")], ["false", "Off"], ["true", "On"]]) {
    const opt = document.createElement("option");
    opt.value = val;
    opt.textContent = text;
    if (val === curSym) opt.selected = true;
    symSel.appendChild(opt);
  }
  symSel.addEventListener("change", () => {
    if (symSel.value === "inherit") delete gov.symmetry;
    else gov.symmetry = symSel.value === "true";
    markDirty(true);
    history.push(null);
    schedulePreviewBuild("draft");
  });
  symRow.appendChild(symSel);
  gBody.appendChild(symRow);

  addNumericOverride("thin_protect_px", "lbl_geom_thin_protect", 3, 0, 6, 1, (v) => `${Math.round(v)} px`);

  details.appendChild(gBody);
  body.appendChild(details);

  body.appendChild(renderSocketsEditorSection(layer.id, "external"));
  body.appendChild(renderRecoilEditorSection(layer.id, "external"));
}

function renderScultaSelectedPartEditor(container) {
  const part = state.scultaParts.find((p) => p.id === state.selectedPartId) || state.scultaParts[0];
  if (!part) {
    const empty = document.createElement("p");
    empty.className = "param-note";
    empty.textContent = t("no_part_selected");
    container.appendChild(empty);
    return;
  }

  const card = document.createElement("div");
  card.className = "sculta-part-card";

  const head = document.createElement("div");
  head.className = "param-label-row";
  const nameStrong = document.createElement("strong");
  nameStrong.style.fontSize = "12px";
  nameStrong.textContent = part.id === "base_hull" ? t("part_base_hull") : (part.name || part.id);
  const badge = document.createElement("span");
  badge.className = "glb-badge";
  badge.textContent = formatMotionBadgeText(part.motion, part.motion_type);
  head.appendChild(nameStrong);
  head.appendChild(badge);
  card.appendChild(head);

  const visLbl = document.createElement("label");
  visLbl.className = "param-inline-check";
  const visSpan = document.createElement("span");
  visSpan.textContent = t("lbl_part_visible");
  const visChk = document.createElement("input");
  visChk.className = "cad-check";
  visChk.type = "checkbox";
  visChk.checked = part.visible !== false;
  visChk.addEventListener("change", () => {
    part.visible = visChk.checked;
    renderPartsList();
    syncPartVisibilityToViewport();
    syncArticulationControlsState();
  });
  visLbl.appendChild(visSpan);
  visLbl.appendChild(visChk);
  card.appendChild(visLbl);

  const px = Number(part.pivot_xy?.[0] ?? 0).toFixed(1);
  const py = Number(part.pivot_xy?.[1] ?? 0).toFixed(1);
  const metaGrid = document.createElement("div");
  metaGrid.className = "sculta-meta-grid";
  const kvs = [
    [t("sculta_part_slices"), `${part.slices_per_frame || part.slice_count} (${part.slice_w}×${part.slice_h})`],
    [t("sculta_part_zrange"), `${part.z_start}..${part.z_end}`],
    [t("sculta_part_pivot"), `${px}, ${py}`],
    [t("lbl_motion_type"), formatMotionBadgeText(part.motion, part.motion_type)]
  ];
  for (const [k, v] of kvs) {
    const kv = document.createElement("div");
    kv.className = "sculta-meta-kv";
    const ks = document.createElement("span");
    ks.textContent = k;
    const vs = document.createElement("strong");
    vs.textContent = v;
    kv.appendChild(ks);
    kv.appendChild(vs);
    metaGrid.appendChild(kv);
  }
  card.appendChild(metaGrid);
  container.appendChild(card);

  // Live Pivot Point controls for articulated Sculta 3D sub-parts
  if (part.id !== "base_hull" && part.id !== "hull") {
    const vpPart = viewport?.parts?.find((vp) => vp.id === part.id) || part;
    const sw = Math.max(1, Number(vpPart.slice_w || part.slice_w || 1));
    const sh = Math.max(1, Number(vpPart.slice_h || part.slice_h || 1));
    const scultaPivotNorm = sliceXyToPivotNorm(
      vpPart,
      part.pivot_xy?.[0] ?? sw * 0.5,
      part.pivot_xy?.[1] ?? sh * 0.5
    );
    container.appendChild(renderPivotControlsSection({
      targetId: part.id,
      pivot: scultaPivotNorm,
      showPivotZ: false,
      onPivotXyLive: (px, py) => {
        scultaPivotNorm[0] = px;
        scultaPivotNorm[1] = py;
        setPivotCompensated(part.id, [px, py], { commit: false, pushHistory: false });
      },
      onPivotXyCommit: (px, py, fromPreset = false) => {
        scultaPivotNorm[0] = px;
        scultaPivotNorm[1] = py;
        setPivotCompensated(part.id, [px, py], { commit: true, pushHistory: Boolean(fromPreset) });
      }
    }));
  }

  // Unified Custom Motion Editor for Sculta part (read-only geometry, live motion)
  if (!part.motion) {
    part.motion = normalizeMotionSpec(null, part.motion_type || "static");
  }
  container.appendChild(renderCustomMotionEditor({
    targetId: part.id,
    motion: part.motion,
    onLiveUpdate: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      viewport?.setLayerLiveTransform?.(part.id, { motion: clone(part.motion) });
    },
    onRebuildNeeded: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      viewport?.setLayerLiveTransform?.(part.id, { motion: clone(part.motion) });
      schedulePreviewBuild("draft");
    },
    onAfterMutate: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      renderPartsList();
      syncArticulationControlsState();
    }
  }));

  container.appendChild(renderSocketsEditorSection(part.id, "sculta"));
  container.appendChild(renderRecoilEditorSection(part.id, "sculta"));

  // Live 360° Turret Articulation Card whenever any part/layer articulates
  const hasArticulated =
    state.scultaParts.some((p) => p.motion_type !== "static" || p.motion?.mode !== "static") ||
    (state.project.asset_overrides?.layers || []).some((l) => l.motion?.mode !== "static");
  if (hasArticulated) {
    const artCard = document.createElement("div");
    artCard.className = "sculta-articulation-card";

    const artTitle = document.createElement("div");
    artTitle.className = "param-section-title";
    artTitle.style.marginBottom = "2px";
    artTitle.textContent = t("sculta_articulation_title");
    artCard.appendChild(artTitle);

    const curDeg = Math.round(viewport?.turretAngleDeg || 0);
    const sliderRow = document.createElement("div");
    sliderRow.className = "param-row";
    sliderRow.style.marginBottom = "2px";
    sliderRow.innerHTML = `
      <div class="param-label-row">
        <label for="sculta-turret-slider">${t("turret_angle")}</label>
        <span class="param-val" id="sculta-turret-val">${curDeg}°</span>
      </div>
      <input id="sculta-turret-slider" type="range" min="-180" max="180" step="1" value="${curDeg}" />
    `;
    const sliderEl = sliderRow.querySelector("#sculta-turret-slider");
    sliderEl.addEventListener("input", () => {
      setTurretAngleUI(Number(sliderEl.value));
    });
    artCard.appendChild(sliderRow);

    const presetRow = document.createElement("div");
    presetRow.className = "angle-preset-row";
    for (const ang of [-90, 0, 90, 180]) {
      const ab = document.createElement("button");
      ab.type = "button";
      ab.className = "btn btn-xs";
      ab.textContent = ang > 0 ? `+${ang}°` : `${ang}°`;
      ab.addEventListener("click", () => setTurretAngleUI(ang));
      presetRow.appendChild(ab);
    }
    artCard.appendChild(presetRow);

    const autoBtn = document.createElement("button");
    autoBtn.id = "sculta-auto-anim-btn";
    autoBtn.type = "button";
    autoBtn.className = `btn btn-xs${viewport?.autoAnim ? " active" : ""}`;
    autoBtn.textContent = t("auto_motion");
    autoBtn.addEventListener("click", () => {
      setAutoAnimUI(!viewport?.autoAnim);
    });
    artCard.appendChild(autoBtn);

    container.appendChild(artCard);
  }

  // Mesh telemetry summary (triangles + voxel count)
  if (state.meshStats) {
    const { tris, voxels } = getScultaStatsSummary();
    const statCard = document.createElement("div");
    statCard.className = "sculta-part-card";
    statCard.style.marginTop = "8px";
    const statTitle = document.createElement("div");
    statTitle.className = "param-section-title";
    statTitle.style.marginBottom = "2px";
    statTitle.textContent = t("sculta_mesh_info");
    statCard.appendChild(statTitle);

    const statGrid = document.createElement("div");
    statGrid.className = "sculta-meta-grid";
    for (const [k, v] of [[t("sculta_tris_lbl"), tris], [t("sculta_voxels_lbl"), voxels]]) {
      const kv = document.createElement("div");
      kv.className = "sculta-meta-kv";
      const ks = document.createElement("span");
      ks.textContent = k;
      const vs = document.createElement("strong");
      vs.textContent = v;
      kv.appendChild(ks);
      kv.appendChild(vs);
      statGrid.appendChild(kv);
    }
    statCard.appendChild(statGrid);
    container.appendChild(statCard);
  }
}

function renderSelectedPartEditor() {
  syncZRailUI();
  if (state.mobilePartDrillOpen) {
    const drillTitle = document.getElementById("mobile-part-drill-title");
    if (drillTitle) {
      const match = buildPartsHierarchy().ordered.find((x) => x.node.id === state.selectedPartId);
      drillTitle.textContent = match?.node?.name || (state.selectedPartId === "base_hull" ? t("part_base_hull") : (state.selectedPartId || "--"));
    }
  }
  const container = document.getElementById("part-editor-container");
  if (!container) return;
  container.innerHTML = "";

  const body = document.createElement("div");
  body.id = "part-editor-body";
  body.className = "part-editor-body";
  container.appendChild(body);

  // 1. External LayerSpec selected
  const extLayer = findSelectedExternalLayer();
  if (extLayer) {
    renderExternalLayerEditor(body, extLayer);
    syncPivotOverlay();
    return;
  }

  // 2. Native Sculta 3D GLB part selected (or active in Sculta mode)
  if (state.sourceMode === "sculta_3d_glb" && state.scultaParts.length > 0) {
    renderScultaSelectedPartEditor(body);
    syncPivotOverlay();
    return;
  }

  // 3. Cut PartRegion selected (or Base Hull when active asset loaded)
  const part = state.project.asset_overrides.parts.find((p) => p.id === state.selectedPartId);
  if (!part) {
    syncPivotOverlay();
    if (hasActiveAssetSource()) {
      const baseCard = document.createElement("div");
      baseCard.className = "sculta-part-card";
      const baseHead = document.createElement("div");
      baseHead.className = "param-label-row";
      const baseStrong = document.createElement("strong");
      baseStrong.style.fontSize = "12px";
      baseStrong.textContent = t("sec_base_hull_title");
      const baseBadge = document.createElement("span");
      baseBadge.className = "glb-badge";
      baseBadge.textContent = "base_hull";
      baseHead.appendChild(baseStrong);
      baseHead.appendChild(baseBadge);
      baseCard.appendChild(baseHead);

      const hint = document.createElement("p");
      hint.className = "param-note";
      hint.textContent = t("base_hull_editor_hint");
      baseCard.appendChild(hint);
      body.appendChild(baseCard);

      body.appendChild(renderSocketsEditorSection("base_hull", "base_hull"));
      body.appendChild(renderRecoilEditorSection("base_hull", "base_hull"));
      return;
    }
    const empty = document.createElement("p");
    empty.className = "param-note";
    empty.textContent = t("no_part_selected");
    body.appendChild(empty);
    return;
  }

  // Name
  const nameRow = document.createElement("div");
  nameRow.className = "param-row";
  nameRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_part_name")}</label></div>`;
  const nameInput = document.createElement("input");
  nameInput.className = "cad-input";
  nameInput.type = "text";
  nameInput.value = part.name || part.id;
  nameInput.addEventListener("input", () => {
    part.name = nameInput.value;
    markDirty(true);
    history.push(`part:${part.id}:name`, 500);
    renderPartsList();
  });
  nameRow.appendChild(nameInput);
  body.appendChild(nameRow);

  // Custom Motion Editor (unified v2.5)
  if (!part.motion) {
    part.motion = normalizeMotionSpec(null, part.motion_type || "turret");
  }
  body.appendChild(renderCustomMotionEditor({
    targetId: part.id,
    motion: part.motion,
    onLiveUpdate: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      viewport?.setLayerLiveTransform?.(part.id, { motion: clone(part.motion) });
    },
    onRebuildNeeded: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      schedulePreviewBuild("draft");
    },
    onAfterMutate: () => {
      part.motion_type = deriveLegacyMotionType(part.motion);
      renderPartsList();
      syncArticulationControlsState();
    }
  }));

  // Pivot X / Y with live 0ms 3D crosshair & quick presets
  if (!Array.isArray(part.pivot) || part.pivot.length < 2) part.pivot = [0.5, 0.5];
  body.appendChild(renderPivotControlsSection({
    targetId: part.id,
    pivot: part.pivot,
    showPivotZ: false,
    onPivotXyLive: (px, py) => {
      setPivotCompensated(part.id, [px, py], { commit: false, pushHistory: false });
    },
    onPivotXyCommit: (px, py, fromPreset = false) => {
      setPivotCompensated(part.id, [px, py], { commit: true, pushHistory: Boolean(fromPreset) });
    }
  }));
  syncPivotOverlay();

  body.appendChild(renderSocketsEditorSection(part.id, "cut_part"));
  body.appendChild(renderRecoilEditorSection(part.id, "cut_part"));

  // Override Rounding
  const ovRoundWrap = document.createElement("div");
  ovRoundWrap.className = "param-row";
  ovRoundWrap.style.marginTop = "4px";
  const hasRoundOv = part.override_rounding !== null && part.override_rounding !== undefined;
  ovRoundWrap.innerHTML = `
    <label class="param-inline-check">
      <span>${t("lbl_override_rounding")}</span>
      <input class="cad-check" type="checkbox" ${hasRoundOv ? "checked" : ""} />
    </label>
  `;
  const ovRoundChk = ovRoundWrap.querySelector("input");
  ovRoundChk.addEventListener("change", () => {
    part.override_rounding = ovRoundChk.checked ? 0.0 : null;
    markDirty(true);
    history.push(null);
    renderSelectedPartEditor();
    schedulePreviewBuild("draft");
  });
  if (hasRoundOv) {
    ovRoundWrap.appendChild(makeMiniNumericRange("", part.override_rounding, 0, 1, 0.05, (val) => {
      part.override_rounding = val;
      markDirty(true);
      schedulePreviewBuild("draft");
    }, (v) => `${Math.round(v * 100)}%`, `part:${part.id}:round`));
  }
  body.appendChild(ovRoundWrap);

  // Override Hollow
  const ovHolRow = document.createElement("div");
  ovHolRow.className = "param-row";
  ovHolRow.innerHTML = `<div class="param-label-row"><label>${t("lbl_override_hollow")}</label></div>`;
  const holSel = document.createElement("select");
  holSel.className = "cad-select";
  holSel.style.width = "100%";
  const curHol = part.override_hollow === null || part.override_hollow === undefined ? "inherit" : (part.override_hollow ? "true" : "false");
  for (const [val, lblKey] of [["inherit", "inherit"], ["false", "force_solid"], ["true", "force_hollow"]]) {
    const opt = document.createElement("option");
    opt.value = val;
    opt.textContent = t(lblKey);
    if (val === curHol) opt.selected = true;
    holSel.appendChild(opt);
  }
  holSel.addEventListener("change", () => {
    part.override_hollow = holSel.value === "inherit" ? null : holSel.value === "true";
    markDirty(true);
    history.push(null);
    schedulePreviewBuild("draft");
  });
  ovHolRow.appendChild(holSel);
  body.appendChild(ovHolRow);

  // Composite Shapes Header + Add Cylinder/Box to THIS part
  const shpHead = document.createElement("div");
  shpHead.className = "param-section-title";
  shpHead.style.marginTop = "6px";
  shpHead.innerHTML = `<span>${t("sec_part_shapes")}</span>`;
  const shpBtns = document.createElement("div");
  shpBtns.style.cssText = "display:flex;gap:4px;";
  const addCylBtn = document.createElement("button");
  addCylBtn.className = "btn btn-xs";
  addCylBtn.type = "button";
  addCylBtn.textContent = t("btn_add_cyl");
  addCylBtn.addEventListener("click", () => {
    part.shapes.push({ type: "cylinder", cx: part.pivot[0], cy: part.pivot[1], radius: 0.2, z0: 0.55, z1: 1.0 });
    markDirty(true);
    history.push(null);
    renderPartsList();
    renderSelectedPartEditor();
    inspector.renderAll();
    schedulePreviewBuild("draft");
  });
  const addBoxBtn = document.createElement("button");
  addBoxBtn.className = "btn btn-xs";
  addBoxBtn.type = "button";
  addBoxBtn.textContent = t("btn_add_box");
  addBoxBtn.addEventListener("click", () => {
    part.shapes.push({ type: "box", x0: 0.42, x1: 0.58, y0: 0.5, y1: 0.95, z0: 0.6, z1: 0.9 });
    markDirty(true);
    history.push(null);
    renderPartsList();
    renderSelectedPartEditor();
    inspector.renderAll();
    schedulePreviewBuild("draft");
  });
  shpBtns.appendChild(addCylBtn);
  shpBtns.appendChild(addBoxBtn);
  shpHead.appendChild(shpBtns);
  body.appendChild(shpHead);

  // Individual Shape Cards
  (part.shapes || []).forEach((shape, sIdx) => {
    const card = document.createElement("div");
    card.className = "shape-card";

    const head = document.createElement("div");
    head.className = "shape-card-head";
    head.innerHTML = `<span>#${sIdx + 1} · ${shape.type === "cylinder" ? t("shape_cylinder") : t("shape_box")}</span>`;
    const delBtn = document.createElement("button");
    delBtn.className = "icon-toggle danger";
    delBtn.type = "button";
    delBtn.textContent = "✕";
    delBtn.addEventListener("click", () => {
      part.shapes.splice(sIdx, 1);
      markDirty(true);
      history.push(null);
      renderPartsList();
      renderSelectedPartEditor();
      inspector.renderAll();
      schedulePreviewBuild("draft");
    });
    head.appendChild(delBtn);
    card.appendChild(head);

    const grid = document.createElement("div");
    grid.className = "shape-sliders";
    const fields = shape.type === "cylinder"
      ? [["cx", "CX", 0, 1], ["cy", "CY", 0, 1], ["radius", "R", 0.02, 0.5], ["z0", "Z0", 0, 1], ["z1", "Z1", 0, 1]]
      : [["x0", "X0", 0, 1], ["x1", "X1", 0, 1], ["y0", "Y0", 0, 1], ["y1", "Y1", 0, 1], ["z0", "Z0", 0, 1], ["z1", "Z1", 0, 1]];

    for (const [fKey, fLbl, minV, maxV] of fields) {
      grid.appendChild(makeMiniNumericRange(fLbl, shape[fKey] ?? 0.5, minV, maxV, 0.01, (val) => {
        shape[fKey] = val;
        markDirty(true);
        inspector.renderAll();
        schedulePreviewBuild("draft");
      }, null, `part:${part.id}:s${sIdx}:${fKey}`));
    }
    card.appendChild(grid);
    body.appendChild(card);
  });
}

function makeMiniNumericRange(label, initialVal, min, max, step, onChange, fmt = null, coalesceKey = null) {
  const wrap = document.createElement("div");
  wrap.className = "param-row";
  const lblRow = document.createElement("div");
  lblRow.className = "param-label-row";
  const lbl = document.createElement("label");
  lbl.textContent = label;
  const valSpan = document.createElement("span");
  valSpan.className = "param-val";
  const format = fmt || ((v) => Number(v).toFixed(2));
  valSpan.textContent = format(initialVal);
  lblRow.appendChild(lbl);
  lblRow.appendChild(valSpan);

  const inp = document.createElement("input");
  inp.type = "range";
  inp.min = String(min);
  inp.max = String(max);
  inp.step = String(step);
  inp.value = String(initialVal);
  if (coalesceKey) {
    inp.addEventListener("pointerdown", () => history.beginDrag(coalesceKey));
    inp.addEventListener("mousedown", () => history.beginDrag(coalesceKey));
    inp.addEventListener("touchstart", () => history.beginDrag(coalesceKey), { passive: true });
    inp.addEventListener("change", () => history.endDrag(coalesceKey));
  }
  inp.addEventListener("input", () => {
    const v = Number(inp.value);
    valSpan.textContent = format(v);
    onChange(v);
    if (coalesceKey) {
      history.push(coalesceKey, 500);
    }
  });

  wrap.appendChild(lblRow);
  wrap.appendChild(inp);
  return wrap;
}

// ==================== ADD MODEL LAYER MODAL (v2.5) ====================

function showAddLayerFormError(msg) {
  const el = document.getElementById("add-layer-form-error");
  if (!el) return;
  if (msg) {
    el.textContent = msg;
    el.hidden = false;
  } else {
    el.textContent = "";
    el.hidden = true;
  }
}

function updateKitbashQuickCount(items) {
  const countEl = document.getElementById("kitbash-quick-count");
  if (countEl && Array.isArray(items)) {
    countEl.textContent = String(items.length);
  }
}

function getKitbashCtx() {
  return {
    getOverrides: () => state.project.asset_overrides,
    getPipelinePreset: () => state.project.pipeline_preset,
    getViewport: () => viewport,
    setSelectedPartId: (id) => { state.selectedPartId = id; },
    normalizeLayer: normalizeLayerSpec,
    normalizeSocket: normalizeSocketSpec,
    normalizeRecoil: normalizeRecoilSpec,
    apiJson: async (url, opts) => {
      const res = await apiJson(url, opts);
      if (typeof url === "string" && url.startsWith("/api/kitbash") && Array.isArray(res?.items)) {
        updateKitbashQuickCount(res.items);
        if (state.partsPaneView === "kitbash") {
          queueMicrotask(() => renderPartsKitbashPanelList());
        }
      }
      return res;
    },
    markDirty,
    pushHistory: () => history.push(null),
    switchParamTab,
    renderPartsList,
    renderSelectedPartEditor,
    syncSocketsToViewport,
    syncLayerXyDragButton,
    syncArticulationControlsState,
    enableAutoAnimIfNeeded: () => {
      if (viewport && !viewport.autoAnim) setAutoAnimUI(true);
    },
    schedulePreviewBuild,
    showToast,
    t
  };
}

function renderPartsKitbashPanelList() {
  const listEl = document.getElementById("parts-kitbash-list");
  if (!listEl) return;
  const kCtx = getKitbashCtx();
  renderKitbashList(
    kCtx,
    listEl,
    null,
    (item) => {
      if (!hasActiveAssetSource()) {
        showToast(t("no_asset"), "warn");
        return;
      }
      const parentId = state.selectedPartId || "base_hull";
      stampKitbashItem(kCtx, item, { parentId, autoSnap: true });
      setPartsPaneView("scene");
    },
    () => {
      renderPartsKitbashPanelList();
    }
  );
}

function setPartsPaneView(view = "scene") {
  const next = view === "kitbash" ? "kitbash" : "scene";
  state.partsPaneView = next;
  const pane = document.getElementById("parts-pane");
  if (pane) pane.dataset.partsView = next;
  document.querySelectorAll("#parts-pane-tabs [data-parts-view]").forEach((btn) => {
    const act = btn.dataset.partsView === next;
    btn.classList.toggle("active", act);
    btn.setAttribute("aria-selected", act ? "true" : "false");
  });
  const kbPanel = document.getElementById("parts-kitbash-panel");
  if (kbPanel) kbPanel.hidden = next !== "kitbash";

  if (next === "kitbash") {
    closeMobilePartDrill();
    renderPartsKitbashPanelList();
    fetchKitbashItems(getKitbashCtx())
      .then((items) => {
        updateKitbashQuickCount(items);
        if (state.partsPaneView === "kitbash") {
          renderPartsKitbashPanelList();
        }
      })
      .catch(() => {});
  }
}

function renderAddLayerKitbashList() {
  const listEl = document.getElementById("add-layer-kitbash-list");
  if (!listEl) return;
  const kCtx = getKitbashCtx();
  renderKitbashList(
    kCtx,
    listEl,
    state.addLayerModal.selectedKitbashItem?.id || null,
    (item) => {
      state.addLayerModal.selectedKitbashItem = item;
      showAddLayerFormError("");
      renderAddLayerKitbashList();
    },
    (deletedItem) => {
      if (state.addLayerModal.selectedKitbashItem?.id === deletedItem?.id) {
        state.addLayerModal.selectedKitbashItem = null;
      }
      renderAddLayerKitbashList();
    }
  );
}

function setAddLayerSrcTab(srcTab) {
  const next = srcTab === "upload" ? "upload" : (srcTab === "kitbash" ? "kitbash" : "library");
  state.addLayerModal.srcTab = next;
  document.querySelectorAll("#add-layer-source-tabs [data-layer-src]").forEach((btn) => {
    const act = btn.dataset.layerSrc === next;
    btn.classList.toggle("active", act);
    btn.setAttribute("aria-selected", act ? "true" : "false");
  });
  const libPane = document.getElementById("add-layer-library-pane");
  const upPane = document.getElementById("add-layer-upload-pane");
  const kbPane = document.getElementById("add-layer-kitbash-pane");
  if (libPane) libPane.hidden = next !== "library";
  if (upPane) upPane.hidden = next !== "upload";
  if (kbPane) kbPane.hidden = next !== "kitbash";
  if (next === "kitbash") {
    renderAddLayerKitbashList();
    fetchKitbashItems(getKitbashCtx()).then(() => {
      if (state.addLayerModal.srcTab === "kitbash") renderAddLayerKitbashList();
    }).catch(() => {});
  }
  showAddLayerFormError("");
}

function populateAddLayerParentSelect() {
  const sel = document.getElementById("add-layer-parent");
  if (!sel) return;
  sel.innerHTML = "";
  const { nodes } = getAllTreeNodes();
  for (const n of nodes) {
    const opt = document.createElement("option");
    opt.value = n.id;
    opt.textContent = n.id === "base_hull" ? t("layer_root_base") : n.name;
    sel.appendChild(opt);
  }
  const curSel = state.selectedPartId;
  if (nodes.some((n) => n.id === curSel)) {
    sel.value = curSel;
  } else {
    sel.value = "base_hull";
  }
}

function renderAddLayerLibraryList() {
  const list = document.getElementById("add-layer-library-list");
  if (!list) return;
  list.innerHTML = "";

  const q = String(state.addLayerModal.search || "").trim().toLowerCase();
  const filtered = state.library.filter((item) => {
    if (!q) return true;
    const hay = `${item.asset_id} ${item.name} ${item.faction || ""} ${item.faction_team || ""} ${item.asset_type || ""}`.toLowerCase();
    return hay.includes(q);
  });

  if (filtered.length === 0) {
    const empty = document.createElement("div");
    empty.style.cssText = "padding:14px 8px;text-align:center;color:var(--ink-dim);font-size:11.5px;";
    empty.textContent = t("add_layer_empty_lib");
    list.appendChild(empty);
    return;
  }

  for (const item of filtered) {
    const isSculta = isScultaBundleItem(item);
    const isVox = !isSculta && isVoxItem(item);
    const isSel = state.addLayerModal.selectedItem?.asset_id === item.asset_id;

    const row = document.createElement("div");
    row.className = `add-layer-lib-item${isVox ? " is-vox" : ""}${isSel ? " active" : ""}`;

    const img = document.createElement("img");
    img.className = "asset-thumb";
    img.loading = "lazy";
    img.alt = item.name || item.asset_id;
    img.src = item.thumb_url || `/api/asset-image?asset_id=${encodeURIComponent(item.asset_id)}`;
    img.onerror = () => {
      if (img.src !== SCULTA_THUMB_FALLBACK) img.src = SCULTA_THUMB_FALLBACK;
    };

    const meta = document.createElement("div");
    meta.className = "asset-meta";

    const title = document.createElement("div");
    title.className = "asset-row-title";
    title.textContent = item.name || item.asset_id;

    const sub = document.createElement("div");
    sub.className = "asset-row-sub";

    const kindBadge = document.createElement("span");
    kindBadge.className = `layer-kind-badge ${
      isSculta
        ? "is-sculta kind-sculta_3d_glb"
        : (isVox ? "is-vox kind-vox_3d" : "is-four-view kind-four_view")
    }`;
    kindBadge.textContent = isSculta
      ? t("layer_kind_sculta")
      : (isVox ? t("layer_kind_vox") : t("layer_kind_four_view"));
    sub.appendChild(kindBadge);

    const facUpper = String(item.faction || "EXT").toUpperCase();
    if (!(isVox && facUpper === "VOX")) {
      const facBadge = document.createElement("span");
      facBadge.className = `faction-pill ${facUpper}`;
      facBadge.textContent = facUpper;
      sub.appendChild(facBadge);
    }

    if (item.width && item.height) {
      const dim = document.createElement("span");
      dim.textContent = `${item.width}×${item.height}`;
      sub.appendChild(dim);
    }

    meta.appendChild(title);
    meta.appendChild(sub);
    row.appendChild(img);
    row.appendChild(meta);

    row.addEventListener("click", () => {
      state.addLayerModal.selectedItem = item;
      showAddLayerFormError("");
      renderAddLayerLibraryList();
    });

    list.appendChild(row);
  }
}

function openAddLayerModal() {
  if (!hasActiveAssetSource()) {
    showToast(t("no_asset"), "warn");
    return;
  }
  state.addLayerModal.search = "";
  state.addLayerModal.selectedItem = null;
  state.addLayerModal.selectedKitbashItem = null;
  state.addLayerModal.uploadFile = null;
  state.addLayerModal.busy = false;
  fetchKitbashItems(getKitbashCtx()).then(() => {
    if (state.addLayerModal.srcTab === "kitbash") renderAddLayerKitbashList();
  }).catch(() => {});

  const searchInp = document.getElementById("add-layer-search");
  if (searchInp) searchInp.value = "";
  const fileInp = document.getElementById("add-layer-file-input");
  if (fileInp) fileInp.value = "";
  const fileNameEl = document.getElementById("add-layer-file-name");
  if (fileNameEl) {
    fileNameEl.textContent = t("sculta_no_file");
    fileNameEl.classList.add("is-empty");
  }
  const slotEl = document.getElementById("add-layer-upload-slot");
  if (slotEl) slotEl.classList.remove("has-file");

  setAddLayerSrcTab("library");
  populateAddLayerParentSelect();
  renderAddLayerLibraryList();
  showAddLayerFormError("");

  const modal = document.getElementById("add-layer-modal");
  if (modal) modal.classList.add("open");
}

function closeAddLayerModal() {
  if (state.addLayerModal.busy) return;
  const modal = document.getElementById("add-layer-modal");
  if (modal) modal.classList.remove("open");
}

async function confirmAddLayer() {
  if (state.addLayerModal.busy) return;
  showAddLayerFormError("");

  const confirmBtn = document.getElementById("btn-confirm-add-layer");
  const parentId = document.getElementById("add-layer-parent")?.value || "base_hull";
  const presetKey = document.getElementById("add-layer-motion-preset")?.value || "turret_z";
  const autoSnap = document.getElementById("add-layer-auto-snap")?.checked !== false;

  if (state.addLayerModal.srcTab === "kitbash") {
    const kbItem = state.addLayerModal.selectedKitbashItem;
    if (!kbItem) {
      showAddLayerFormError(t("add_layer_err_no_source"));
      return;
    }
    stampKitbashItem(getKitbashCtx(), kbItem, { parentId, autoSnap });
    closeAddLayerModal();
    return;
  }

  let chosenItem = state.addLayerModal.selectedItem;
  if (state.addLayerModal.srcTab === "upload") {
    const file = state.addLayerModal.uploadFile;
    if (!file) {
      showAddLayerFormError(t("add_layer_err_no_source"));
      return;
    }
    state.addLayerModal.busy = true;
    if (confirmBtn) confirmBtn.disabled = true;
    try {
      const fd = new FormData();
      fd.append("file", file);
      const res = await apiJson("/api/upload", { method: "POST", body: fd });
      const isVoxUpload = res.asset_type === "vox" || /\.vox$/i.test(file.name || "") || /\.vox$/i.test(res.source_path || "");
      chosenItem = {
        asset_id: res.asset_id,
        name: res.name || file.name.replace(/\.[^.]+$/, "") || res.asset_id,
        source_path: res.source_path,
        asset_type: isVoxUpload ? "vox" : (res.asset_type || "sheet")
      };
      loadLibrary().catch(() => {});
    } catch (err) {
      showAddLayerFormError(err.message);
      state.addLayerModal.busy = false;
      if (confirmBtn) confirmBtn.disabled = false;
      return;
    }
  } else if (!chosenItem) {
    showAddLayerFormError(t("add_layer_err_no_source"));
    return;
  }

  const isSculta = isScultaBundleItem(chosenItem);
  const isVox = !isSculta && isVoxItem(chosenItem);
  const rawSlug = String(chosenItem.asset_id || chosenItem.name || "layer").replace(/[^a-zA-Z0-9_-]+/g, "_").slice(0, 18);
  const newId = `layer_${rawSlug}_${Date.now().toString(36).slice(-4)}`;
  const parentBounds = viewport?.getPartBoundsInfo?.(parentId);
  const snappedZ = autoSnap
    ? Math.round(parentBounds?.z_top ?? state.project.pipeline_preset.slice_count ?? 36)
    : 0;
  const motion = normalizeMotionSpec(LAYER_MOTION_PRESETS[presetKey] || LAYER_MOTION_PRESETS.turret_z, "static");

  const newLayer = normalizeLayerSpec({
    id: newId,
    name: chosenItem.name || chosenItem.asset_id || newId,
    source_kind: isSculta ? "sculta_3d_glb" : (isVox ? "vox_3d" : "four_view"),
    asset_id: chosenItem.asset_id || "",
    source_path: chosenItem.source_path || "",
    bundle_dir: chosenItem.bundle_dir || "",
    parent_id: parentId,
    visible: true,
    transform: { x: 0, y: 0, z: snappedZ, scale: 1.0, yaw_deg: 0.0, pivot: [0.5, 0.5] },
    geometry_overrides: {},
    motion
  });

  if (!Array.isArray(state.project.asset_overrides.layers)) {
    state.project.asset_overrides.layers = [];
  }
  state.project.asset_overrides.layers.push(newLayer);
  state.selectedPartId = newLayer.id;
  state.addLayerModal.busy = false;
  if (confirmBtn) confirmBtn.disabled = false;

  closeAddLayerModal();
  markDirty(true);
  history.push(null);
  switchParamTab("parts");
  renderPartsList();
  renderSelectedPartEditor();
  syncLayerXyDragButton();
  syncArticulationControlsState();
  if (newLayer.motion && newLayer.motion.mode !== "static" && viewport && !viewport.autoAnim) {
    setAutoAnimUI(true);
  }
  showToast(t("toast_layer_added", { name: newLayer.name }));
  schedulePreviewBuild("draft");
}

// ==================== SAVE .ssproj, SINGLE EXPORT & BATCH EXPORT ====================

async function saveProject() {
  if (!state.project.asset_id || !hasActiveAssetSource()) return;
  try {
    // Sync canonical masks before saving
    state.project.asset_overrides.masks_b64 = inspector.exportMasksB64();
    await apiJson("/api/project/save", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(state.project)
    });
    markDirty(false);
    // Mark library entry as having a project
    const libItem = state.library.find((x) => x.asset_id === state.project.asset_id);
    if (libItem) libItem.has_project = true;
    renderLibraryList();
    showToast(t("toast_saved", { id: state.project.asset_id }));
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

async function exportCurrentAssetZip() {
  if (!state.project.asset_id || !hasActiveAssetSource()) return;
  const btnTop = document.getElementById("btn-export-zip");
  const btnTab = document.getElementById("btn-tab-export-zip");
  if (btnTop) btnTop.disabled = true;
  if (btnTab) btnTab.disabled = true;

  try {
    state.project.asset_overrides.masks_b64 = inspector.exportMasksB64();
    const expPayload = {
      asset_id: state.project.asset_id,
      source_path: state.project.source_path || null,
      pipeline_preset: state.project.pipeline_preset,
      asset_overrides: state.project.asset_overrides,
      include_maps: state.includeMaps,
      include_godot_adapter: Boolean(document.getElementById("p-include_godot_adapter")?.checked ?? true),
      export_format: document.getElementById("p-export_format")?.value || "dual"
    };
    if (state.sourceMode === "sculta_3d_glb" && state.activeBundleDir) {
      expPayload.bundle_dir = state.activeBundleDir;
    }
    const res = await apiJson("/api/export", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(expPayload)
    });
    showToast(t("toast_exported", { id: state.project.asset_id }));
    if (res.zip_url) {
      triggerDownload(res.zip_url, `${state.project.asset_id}.zip`);
    }
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  } finally {
    if (btnTop) btnTop.disabled = false;
    if (btnTab) btnTab.disabled = false;
  }
}

function triggerDownload(url, filename) {
  const safe = safeAssetUrl(url);
  if (!safe) return;
  const a = document.createElement("a");
  a.href = safe;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
}

// ==================== BATCH EXPORT MODAL ====================

function renderBatchChecklist() {
  const box = document.getElementById("batch-checklist");
  if (!box) return;
  box.innerHTML = "";
  for (const item of state.library) {
    const lbl = document.createElement("label");
    lbl.className = "batch-check-item";
    const chk = document.createElement("input");
    chk.type = "checkbox";
    chk.checked = state.batchSelectedIds.has(item.asset_id);
    chk.addEventListener("change", () => {
      if (chk.checked) state.batchSelectedIds.add(item.asset_id);
      else state.batchSelectedIds.delete(item.asset_id);
    });
    const sp = document.createElement("span");
    sp.textContent = item.name || item.asset_id;
    lbl.appendChild(chk);
    lbl.appendChild(sp);
    box.appendChild(lbl);
  }
}

function openBatchModal() {
  const modal = document.getElementById("batch-modal");
  if (modal) modal.classList.add("open");
  const pw = document.getElementById("batch-progress-wrap");
  if (pw && !state.batchPollTimer) pw.classList.remove("visible");
  renderBatchChecklist();
}

function closeBatchModal() {
  const modal = document.getElementById("batch-modal");
  if (modal) modal.classList.remove("open");
}

async function startBatchExport() {
  const scope = state.batchScope === "CUSTOM"
    ? Array.from(state.batchSelectedIds)
    : state.batchScope;

  if (Array.isArray(scope) && scope.length === 0) {
    showToast(t("toast_error", { msg: "Select at least 1 asset" }), "warn");
    return;
  }

  const respect = !!document.getElementById("batch-respect-overrides")?.checked;
  const includeMaps = {
    color: !!document.getElementById("batch-map-color")?.checked,
    normal: !!document.getElementById("batch-map-normal")?.checked,
    emissive: !!document.getElementById("batch-map-emissive")?.checked,
    team_mask: !!document.getElementById("batch-map-team")?.checked
  };

  const startBtn = document.getElementById("btn-batch-start");
  const pw = document.getElementById("batch-progress-wrap");
  const fill = document.getElementById("batch-progress-fill");
  const pTxt = document.getElementById("batch-progress-text");
  const curEl = document.getElementById("batch-current-asset");
  const dlLink = document.getElementById("batch-download-link");

  if (startBtn) startBtn.disabled = true;
  if (pw) pw.classList.add("visible");
  if (fill) fill.style.width = "0%";
  if (dlLink) dlLink.style.display = "none";

  try {
    const startRes = await apiJson("/api/batch", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        faction_or_ids: scope,
        pipeline_preset: state.project.pipeline_preset,
        respect_asset_overrides: respect,
        include_maps: includeMaps,
        include_godot_adapter: Boolean(document.getElementById("p-include_godot_adapter")?.checked ?? true)
      })
    });

    const jobId = startRes.job_id;
    if (pTxt) pTxt.textContent = t("batch_progress", { completed: 0, total: startRes.total || 0 });

    if (state.batchPollTimer) clearInterval(state.batchPollTimer);
    state.batchPollTimer = setInterval(async () => {
      try {
        const st = await apiJson(`/api/batch/${encodeURIComponent(jobId)}`);
        const tot = Math.max(1, st.total || 1);
        const comp = st.completed || 0;
        const pct = Math.min(100, Math.round((comp / tot) * 100));
        if (fill) fill.style.width = `${pct}%`;
        if (pTxt) pTxt.textContent = t("batch_progress", { completed: comp, total: st.total || tot });
        if (curEl) curEl.textContent = st.current_asset || "";

        if (st.status === "done") {
          clearInterval(state.batchPollTimer);
          state.batchPollTimer = null;
          if (startBtn) startBtn.disabled = false;
          if (curEl) curEl.textContent = t("batch_done");
          if (dlLink && st.zip_url) {
            const safeZipUrl = safeAssetUrl(st.zip_url);
            if (safeZipUrl) {
              dlLink.href = safeZipUrl;
              dlLink.style.display = "inline-flex";
            }
          }
          showToast(t("batch_done"));
        } else if (st.status === "error") {
          clearInterval(state.batchPollTimer);
          state.batchPollTimer = null;
          if (startBtn) startBtn.disabled = false;
          showToast(t("toast_error", { msg: st.error || "Batch failed" }), "error");
        }
      } catch (pollErr) {
        clearInterval(state.batchPollTimer);
        state.batchPollTimer = null;
        if (startBtn) startBtn.disabled = false;
        showToast(t("toast_error", { msg: pollErr.message }), "error");
      }
    }, 500);
  } catch (err) {
    if (startBtn) startBtn.disabled = false;
    showToast(t("toast_error", { msg: err.message }), "error");
  }
}

// ==================== SUGGEST CAVITY UI ====================

function resetSuggestionUI() {
  inspector.clearSuggestion();
  const accBtn = document.getElementById("btn-accept-suggestion");
  const clrBtn = document.getElementById("btn-clear-suggestion");
  const statsEl = document.getElementById("suggest-stats");
  const confirmEl = document.getElementById("cav-suggest-confirm");
  if (accBtn) accBtn.disabled = true;
  if (clrBtn) clrBtn.disabled = true;
  if (statsEl) statsEl.style.display = "none";
  if (confirmEl) confirmEl.hidden = true;
}

async function runSuggestCavity() {
  if (!state.project.source_path || !isImageFilePath(state.project.source_path)) return;
  const btn = document.getElementById("btn-suggest-cavity");
  if (btn) btn.disabled = true;
  try {
    const p = state.project.pipeline_preset;
    const res = await apiJson("/api/suggest-cavity", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        source_path: state.project.source_path,
        preflight: state.project.asset_overrides.preflight,
        contrast_delta: p.cavity_contrast,
        enclosure_min: p.cavity_enclosure
      })
    });

    await inspector.setSuggestedCavityMasks(res.masks_b64);

    let totalPx = 0;
    const fMap = res.stats?.flagged_pixels_per_view || res.stats || {};
    for (const val of Object.values(fMap)) {
      if (typeof val === "number") totalPx += val;
    }

    const hasSuggested = totalPx > 0;
    if (!hasSuggested) {
      inspector.clearSuggestion();
    }
    const accBtn = document.getElementById("btn-accept-suggestion");
    const clrBtn = document.getElementById("btn-clear-suggestion");
    const statsEl = document.getElementById("suggest-stats");
    const confirmEl = document.getElementById("cav-suggest-confirm");
    if (accBtn) accBtn.disabled = !hasSuggested;
    if (clrBtn) clrBtn.disabled = !hasSuggested;
    if (confirmEl) confirmEl.hidden = !hasSuggested;
    if (statsEl) {
      statsEl.style.display = hasSuggested ? "inline-block" : "none";
      statsEl.textContent = hasSuggested ? t("suggest_stats", { count: totalPx }) : "";
    }
    showToast(t("toast_suggested", { count: totalPx }));
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  } finally {
    if (btn) btn.disabled = false;
  }
}

// ==================== AUTO-ALIGN FRONT/BACK ====================

async function runAutoAlignFB() {
  if (!state.project.source_path || !isImageFilePath(state.project.source_path)) return;
  const btn = document.getElementById("btn-auto-align-fb");
  if (btn) btn.disabled = true;
  try {
    const res = await apiJson("/api/auto-align", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        source_path: state.project.source_path,
        preflight: state.project.asset_overrides.preflight
      })
    });

    const curOffsets = Array.isArray(state.project.asset_overrides.preflight.view_offsets)
      ? clone(state.project.asset_overrides.preflight.view_offsets)
      : [[0, 0], [0, 0], [0, 0], [0, 0]];
    while (curOffsets.length < 4) curOffsets.push([0, 0]);

    if (Array.isArray(res.view_offsets) && res.view_offsets.length === 4) {
      for (let i = 0; i < 4; i++) {
        const pair = res.view_offsets[i];
        if (Array.isArray(pair) && pair.length >= 2) {
          if (i === 3 || Number(pair[0]) !== 0 || Number(pair[1]) !== 0) {
            curOffsets[i] = [Number(pair[0]) || 0, Number(pair[1]) || 0];
          }
        }
      }
    } else {
      curOffsets[3] = [Number(res.back_dx) || 0, Number(res.back_dy) || 0];
    }

    state.project.asset_overrides.preflight.view_offsets = curOffsets;
    markDirty(true);
    history.push(null);
    syncControlsFromProject();

    state.project.asset_overrides.masks_b64 = inspector.exportMasksB64();
    await refreshFourViews(state.project.asset_overrides.masks_b64);
    schedulePreviewBuild("draft");

    const appliedDx = Number(curOffsets[3]?.[0] ?? res.back_dx ?? 0);
    const dxStr = appliedDx > 0 ? `+${appliedDx}` : `${appliedDx}`;
    const iouBefore = Math.round(Number(res.iou_before ?? 0) * 100);
    const iouAfter = Math.round(Number(res.iou_after ?? 0) * 100);
    showToast(t("toast_auto_align", { dx: dxStr, before: iouBefore, after: iouAfter }));
  } catch (err) {
    showToast(t("toast_error", { msg: err.message }), "error");
  } finally {
    if (btn) btn.disabled = false;
  }
}

// ==================== WIRE ALL DOM EVENTS ====================

function syncRestackPlayLabel() {
  desktopUx?.syncPlayback?.();
}

function syncInspectorZoomUI(info = null) {
  const z = info || inspector?.getActiveZoomInfo?.();
  if (!z) return;
  const readoutBtn = document.getElementById("btn-insp-zoom-readout");
  const fitBtn = document.getElementById("btn-insp-zoom-fit");
  const panBtn = document.getElementById("btn-insp-pan");
  if (readoutBtn) {
    readoutBtn.textContent = z.label;
    readoutBtn.classList.toggle("active", !z.isFit);
  }
  if (fitBtn) {
    fitBtn.classList.toggle("active", Boolean(z.allFit));
  }
  if (panBtn) {
    panBtn.classList.toggle("active", Boolean(z.panMode));
    panBtn.setAttribute("aria-pressed", z.panMode ? "true" : "false");
  }
}

function bindAllEvents() {
  // Language switch
  const onLangSwitched = (lang) => {
    setLang(lang);
    syncMobileStageHint();
    updateActiveAssetHeader();
    updatePreflightStatusBadge();
    updateScultaModeUI();
    refreshScultaFileSlotLabels();
    syncRestackPlayLabel();
    syncInspectorZoomUI();
    syncDesktopFocusUI();
    if (lastPolyState.active) syncPolyActionBar(lastPolyState);
    syncFullscreenUI();
    rebuildPresetSelectOptions();
    renderFactionTeamChips();
    syncPaletteControls(getPaletteCtx());
    renderLibraryList();
    renderPartsList();
    renderSelectedPartEditor();
    if (document.getElementById("add-layer-modal")?.classList.contains("open")) {
      populateAddLayerParentSelect();
      renderAddLayerLibraryList();
      renderAddLayerKitbashList();
    }
    desktopUx?.refreshBadges?.();
    updateViewportPanelBadges();
    desktopUx?.syncInsets?.();
    updateViewportInsets();
    desktopUx?.refreshSearch?.();
    desktopUx?.syncThemeButton?.();
    renderUnifiedTelemetry();
    setMapMode(state.mapMode || "final");
    sliceEditor?.syncToolbarUI?.();
    if (state.partsPaneView === "kitbash") {
      renderPartsKitbashPanelList();
    }
    if (atlasInspector?.isOpen?.()) {
      atlasInspector.render?.();
    }
    if (state.pipEnabled) {
      viewport?.setPipEnabled?.(true);
    }
  };
  document.getElementById("lang-ar")?.addEventListener("click", () => onLangSwitched("ar"));
  document.getElementById("lang-en")?.addEventListener("click", () => onLangSwitched("en"));

  // History Undo / Redo buttons & keyboard shortcuts
  document.getElementById("btn-undo")?.addEventListener("click", () => history.undo());
  document.getElementById("btn-redo")?.addEventListener("click", () => history.redo());

  document.addEventListener("keydown", (e) => {
    const mod = e.ctrlKey || e.metaKey;
    if (!mod || e.altKey) return;
    const keyLower = String(e.key || "").toLowerCase();
    if (keyLower !== "z" && keyLower !== "y") return;

    const active = document.activeElement;
    const tag = active?.tagName?.toLowerCase();
    if (tag === "textarea" || active?.isContentEditable) return;
    if (tag === "input") {
      const inpType = (active.type || "text").toLowerCase();
      if (!["range", "checkbox", "radio", "button", "submit", "reset"].includes(inpType)) return;
    }

    if (keyLower === "z" && !e.shiftKey) {
      e.preventDefault();
      history.undo();
    } else if (keyLower === "y" || (keyLower === "z" && e.shiftKey)) {
      e.preventDefault();
      history.redo();
    }
  });

  // Add Model Layer Modal & Explicit XY Drag Toggle
  document.getElementById("btn-add-layer-modal")?.addEventListener("click", openAddLayerModal);
  document.getElementById("btn-close-add-layer")?.addEventListener("click", closeAddLayerModal);
  document.getElementById("btn-cancel-add-layer")?.addEventListener("click", closeAddLayerModal);
  document.getElementById("add-layer-modal")?.addEventListener("click", (e) => {
    if (e.target.id === "add-layer-modal") closeAddLayerModal();
  });
  document.querySelectorAll("#add-layer-source-tabs [data-layer-src]").forEach((btn) => {
    btn.addEventListener("click", () => setAddLayerSrcTab(btn.dataset.layerSrc));
  });
  document.getElementById("add-layer-search")?.addEventListener("input", (e) => {
    state.addLayerModal.search = e.target.value || "";
    renderAddLayerLibraryList();
  });
  document.getElementById("add-layer-file-input")?.addEventListener("change", (e) => {
    const file = e.target.files?.[0] || null;
    state.addLayerModal.uploadFile = file;
    const nameEl = document.getElementById("add-layer-file-name");
    const slotEl = document.getElementById("add-layer-upload-slot");
    if (slotEl) slotEl.classList.toggle("has-file", Boolean(file));
    if (nameEl) {
      if (file) {
        const sz = formatFileSize(file.size);
        nameEl.textContent = sz ? `${file.name} · ${sz}` : file.name;
        nameEl.classList.remove("is-empty");
      } else {
        nameEl.textContent = t("sculta_no_file");
        nameEl.classList.add("is-empty");
      }
    }
    showAddLayerFormError("");
  });
  document.getElementById("btn-confirm-add-layer")?.addEventListener("click", confirmAddLayer);
  document.getElementById("btn-layer-xy-drag")?.addEventListener("click", toggleLayerDragMode);

  // Category Preset Dropdown & Custom Presets Controls (v2.6)
  document.getElementById("preset-select")?.addEventListener("change", (e) => {
    applyPresetToProject(e.target.value);
    markDirty(true);
    history.push(null);
    syncControlsFromProject();
    schedulePreviewBuild("draft");
  });

  document.getElementById("btn-preset-save")?.addEventListener("click", openCustomPresetModal);
  document.getElementById("btn-preset-default")?.addEventListener("click", toggleDefaultPreset);
  document.getElementById("btn-preset-delete")?.addEventListener("click", deleteActiveCustomPreset);
  document.getElementById("btn-close-custom-preset")?.addEventListener("click", closeCustomPresetModal);
  document.getElementById("btn-cancel-custom-preset")?.addEventListener("click", closeCustomPresetModal);
  document.getElementById("btn-confirm-custom-preset")?.addEventListener("click", confirmSaveCustomPreset);
  document.getElementById("custom-preset-modal")?.addEventListener("click", (e) => {
    if (e.target.id === "custom-preset-modal") closeCustomPresetModal();
  });
  document.getElementById("custom-preset-name")?.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      e.preventDefault();
      confirmSaveCustomPreset();
    }
  });

  // Top Bar Build / Save / Export buttons
  document.getElementById("btn-draft")?.addEventListener("click", () => runPreviewBuild("draft", false));
  document.getElementById("btn-bake")?.addEventListener("click", () => runPreviewBuild("bake", false));
  document.getElementById("btn-save-proj")?.addEventListener("click", saveProject);
  document.getElementById("btn-tab-save-proj")?.addEventListener("click", saveProject);
  document.getElementById("btn-export-zip")?.addEventListener("click", exportCurrentAssetZip);
  document.getElementById("btn-tab-export-zip")?.addEventListener("click", exportCurrentAssetZip);
  document.getElementById("btn-batch-modal")?.addEventListener("click", openBatchModal);

  // Upload Drag & Drop + File Input
  const uploadZone = document.getElementById("upload-zone");
  const uploadInput = document.getElementById("upload-input");
  uploadZone?.addEventListener("click", () => uploadInput?.click());
  uploadZone?.addEventListener("keydown", (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      uploadInput?.click();
    }
  });
  uploadZone?.addEventListener("dragover", (e) => {
    e.preventDefault();
    uploadZone.classList.add("drag-over");
  });
  uploadZone?.addEventListener("dragleave", () => uploadZone.classList.remove("drag-over"));
  uploadZone?.addEventListener("drop", (e) => {
    e.preventDefault();
    uploadZone.classList.remove("drag-over");
    const file = e.dataTransfer?.files?.[0];
    if (file) handleFileUpload(file);
  });
  uploadInput?.addEventListener("change", () => {
    const file = uploadInput.files?.[0];
    if (file) handleFileUpload(file);
    uploadInput.value = "";
  });

  // Manual Sculta 3D Bundle Import Button & Modal
  document.getElementById("btn-open-sculta-import")?.addEventListener("click", openScultaImportModal);
  document.getElementById("btn-sculta-x")?.addEventListener("click", closeScultaImportModal);
  document.getElementById("btn-sculta-cancel")?.addEventListener("click", closeScultaImportModal);
  document.getElementById("sculta-import-modal")?.addEventListener("click", (e) => {
    if (e.target.id === "sculta-import-modal") closeScultaImportModal();
  });
  document.getElementById("sculta-import-form")?.addEventListener("submit", submitScultaImportModal);

  document.querySelectorAll("[data-trigger-input]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const targetId = btn.dataset.triggerInput;
      if (targetId) document.getElementById(targetId)?.click();
    });
  });

  for (const slotKey of ["glb", "tex", "meta"]) {
    const inp = document.getElementById(`sculta-${slotKey}-input`);
    const clr = document.getElementById(`sculta-${slotKey}-clear`);
    const slot = document.getElementById(`sculta-slot-${slotKey}`);

    inp?.addEventListener("change", () => {
      const file = inp.files?.[0] || null;
      if (file) setScultaFileSlot(slotKey, file);
    });
    clr?.addEventListener("click", () => setScultaFileSlot(slotKey, null));

    slot?.addEventListener("dragover", (e) => {
      e.preventDefault();
      e.stopPropagation();
      slot.classList.add("drag-over");
    });
    slot?.addEventListener("dragleave", () => slot.classList.remove("drag-over"));
    slot?.addEventListener("drop", (e) => {
      e.preventDefault();
      e.stopPropagation();
      slot.classList.remove("drag-over");
      const files = e.dataTransfer?.files;
      if (!files || files.length === 0) return;
      if (files.length === 1) {
        setScultaFileSlot(slotKey, files[0]);
      } else {
        autoAssignDroppedScultaFiles(files);
      }
    });
  }

  const scultaDropzone = document.getElementById("sculta-modal-dropzone");
  scultaDropzone?.addEventListener("dragover", (e) => {
    e.preventDefault();
    scultaDropzone.classList.add("drag-over");
  });
  scultaDropzone?.addEventListener("dragleave", (e) => {
    if (e.target === scultaDropzone) scultaDropzone.classList.remove("drag-over");
  });
  scultaDropzone?.addEventListener("drop", (e) => {
    e.preventDefault();
    scultaDropzone.classList.remove("drag-over");
    if (e.dataTransfer?.files?.length) {
      autoAssignDroppedScultaFiles(e.dataTransfer.files);
    }
  });

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") {
      const cmdkDialog = document.getElementById("command-palette-dialog");
      if (cmdkDialog && !cmdkDialog.hidden) {
        return;
      }
      const customPresetModal = document.getElementById("custom-preset-modal");
      if (customPresetModal?.classList.contains("open")) {
        e.preventDefault();
        closeCustomPresetModal();
        return;
      }
      const addLayerModal = document.getElementById("add-layer-modal");
      if (addLayerModal?.classList.contains("open")) {
        e.preventDefault();
        closeAddLayerModal();
        return;
      }
      const scultaModal = document.getElementById("sculta-import-modal");
      if (scultaModal?.classList.contains("open")) {
        e.preventDefault();
        closeScultaImportModal();
        return;
      }
      const batchModal = document.getElementById("batch-modal");
      if (batchModal?.classList.contains("open")) {
        e.preventDefault();
        closeBatchModal();
        return;
      }
      if (desktopUx?.closeTopLayer?.()) {
        e.preventDefault();
        return;
      }
      const topbar = document.querySelector(".topbar");
      if (topbar?.classList.contains("mobile-actions-open")) {
        e.preventDefault();
        setMobileTopbarActionsOpen(false);
        return;
      }
      if (state.mobileSheet && state.mobileSheet !== "none") {
        e.preventDefault();
        setMobileSheet("none");
        return;
      }
      const vpPane = document.querySelector(".viewport-pane");
      if (vpPane?.classList.contains("vp-controls-open")) {
        e.preventDefault();
        vpPane.classList.remove("vp-controls-open");
        document.getElementById("btn-mobile-vp-controls")?.setAttribute("aria-expanded", "false");
        scheduleCanvasSync();
        return;
      }
      if (state.isFullscreen) {
        e.preventDefault();
        setFullscreenMode(false);
        return;
      }
    }
  });

  // Library Category Group Filter Pills (All | Buildings | Vehicles | Sculta 3D | VOX)
  document.querySelectorAll("#category-tabs .cat-pill").forEach((btn) => {
    btn.addEventListener("click", () => {
      setCategoryFilter(btn.dataset.categoryGroup || btn.dataset.cat || "all");
    });
  });

  // Faction Filter Dropdown
  document.getElementById("lib-faction-select")?.addEventListener("change", (e) => {
    state.factionFilter = e.target.value || "ALL";
    renderLibraryList();
  });

  // Search Input
  document.getElementById("library-search")?.addEventListener("input", (e) => {
    state.searchQuery = e.target.value || "";
    renderLibraryList();
  });

  // Quick Split Templates & Add Part buttons
  document.querySelectorAll("[data-template]").forEach((btn) => {
    btn.addEventListener("click", () => applyQuickSplitTemplate(btn.dataset.template, btn));
  });
  document.getElementById("btn-part-add-cyl")?.addEventListener("click", () => {
    createNewPart("cylinder");
    if (isMobileViewport()) {
      openMobilePartDrill(state.selectedPartId);
    } else {
      switchParamTab("parts");
    }
  });
  document.getElementById("btn-part-add-box")?.addEventListener("click", () => {
    createNewPart("box");
    if (isMobileViewport()) {
      openMobilePartDrill(state.selectedPartId);
    } else {
      switchParamTab("parts");
    }
  });

  // Center Workspace Mode Switcher (Split | 360° | 4-View)
  document.querySelectorAll("#workspace-mode-tabs .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      setStageMode(btn.dataset.stageMode || "split");
    });
  });

  document.getElementById("btn-reset-cam")?.addEventListener("click", () => {
    viewport?.resetCamera?.();
    syncZRailUI();
  });

  // Viewport Map Mode Pills (Desktop #vp-map-modes + Mobile 1-Tap #btn-mobile-map-mode)
  document.querySelectorAll("#vp-map-modes .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      setMapMode(btn.dataset.mapMode || "final");
    });
  });

  // Team Color Swatches
  document.querySelectorAll("#team-swatches .swatch-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#team-swatches .swatch-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      viewport.setTeamColor(btn.dataset.team);
    });
  });

  // Viewport Crisp / Silhouette Outline / Ground Terrain / Dynamic Sun / Sun Azimuth
  const crispBtn = document.getElementById("vp-crisp-toggle");
  crispBtn?.addEventListener("click", () => {
    const next = !crispBtn.classList.contains("active");
    crispBtn.classList.toggle("active", next);
    viewport.setCrispPixels(next);
  });

  const outlineModesWrap = document.getElementById("vp-outline-modes");
  document.querySelectorAll("#vp-outline-swatches .swatch-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#vp-outline-swatches .swatch-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      const key = btn.dataset.outline || "off";
      if (outlineModesWrap) outlineModesWrap.classList.toggle("is-disabled", key === "off");
      viewport.setOutlineColor(key);
    });
  });

  document.querySelectorAll("#vp-outline-modes .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#vp-outline-modes .seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      viewport.setOutlineMode(btn.dataset.outlineMode || "4n");
    });
  });

  document.querySelectorAll("#vp-ground-themes .ground-chip").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#vp-ground-themes .ground-chip").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      viewport.setGroundTheme(btn.dataset.groundTheme || "studio");
    });
  });

  document.querySelectorAll("#vp-shadow-mode [data-shadow-mode]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#vp-shadow-mode [data-shadow-mode]").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      viewport.setShadowMode(btn.dataset.shadowMode || "projected");
    });
  });

  const sunBtn = document.getElementById("vp-sun-toggle");
  sunBtn?.addEventListener("click", () => {
    const next = !sunBtn.classList.contains("active");
    sunBtn.classList.toggle("active", next);
    viewport.setDynamicSun(next);
  });

  const sunAzInp = document.getElementById("vp-sun-az");
  const sunAzVal = document.getElementById("vp-sun-az-val");
  sunAzInp?.addEventListener("input", () => {
    const az = Number(sunAzInp.value);
    if (sunAzVal) sunAzVal.textContent = `${az}°`;
    viewport.setSunAngles(az, state.project.pipeline_preset.light_elevation || 55);
  });

  // Viewport Pitch / Zoom / Z-Cutaway / Turret / Auto-Anim / Hide Upper Parts / Re-stack
  const pitchInp = document.getElementById("vp-pitch");
  const pitchVal = document.getElementById("vp-pitch-val");
  pitchInp?.addEventListener("input", () => {
    const deg = Number(pitchInp.value);
    if (pitchVal) pitchVal.textContent = `${deg}°`;
    viewport.setPitch(deg);
  });

  document.getElementById("vp-zoom-out")?.addEventListener("click", () => viewport.stepZoom(-1));
  document.getElementById("vp-zoom-in")?.addEventListener("click", () => viewport.stepZoom(1));

  // Legacy horizontal Z-Cutaway slider (guarded if absent in v3.0)
  const zcutInp = document.getElementById("vp-zcut");
  const zcutVal = document.getElementById("vp-zcut-val");
  zcutInp?.addEventListener("input", () => {
    const z = Number(zcutInp.value);
    if (zcutVal) zcutVal.textContent = `${z}/${viewport.maxZ}`;
    viewport?.setZCutaway?.(z);
  });

  // v3.0 Vertical Z-Stack Rail (#vp-zrail)
  const zRail = document.getElementById("vp-zrail");
  const zRailTrack = document.getElementById("vp-zrail-track");
  if (zRail && zRailTrack) {
    let zDragPointerId = null;
    let zDragStartX = 0;
    let zDragStartY = 0;
    let zDragMaxMove = 0;
    let zLastTapTime = 0;
    let zLastTapX = 0;
    let zLastTapY = 0;

    const applyZFromClientY = (clientY, opts = {}) => {
      const trackRect = zRailTrack.getBoundingClientRect();
      if (!trackRect || trackRect.height <= 0) return;
      const maxZ = Math.max(1, Number(viewport?.maxZ) || 1);
      const frac = clampNum((trackRect.bottom - clientY) / trackRect.height, 0, 1, 1);
      const z = clampNum(Math.round(1 + frac * (maxZ - 1)), 1, maxZ, maxZ);
      viewport?.setZCutaway?.(z);
      syncZRailUI(z, maxZ, opts);
      desktopUx?.refreshBadges?.();
      updateViewportPanelBadges();
    };

    const resetZCutaway = () => {
      state.zRailDragging = false;
      const maxZ = Math.max(1, Number(viewport?.maxZ) || 1);
      viewport?.setZCutaway?.(maxZ);
      syncZRailUI(maxZ, maxZ, { dragging: false });
      desktopUx?.refreshBadges?.();
      updateViewportPanelBadges();
    };

    zRail.addEventListener("pointerdown", (e) => {
      if (e.target.closest("button")) return;
      if (e.button !== undefined && e.button !== 0 && e.pointerType === "mouse") return;
      e.stopPropagation();
      e.preventDefault();
      zDragPointerId = e.pointerId;
      zDragStartX = e.clientX;
      zDragStartY = e.clientY;
      zDragMaxMove = 0;
      state.zRailDragging = true;
      zRail.classList.add("is-dragging");
      try {
        zRail.setPointerCapture(e.pointerId);
      } catch (_) {}
      applyZFromClientY(e.clientY, { dragging: true });
    });

    zRail.addEventListener("pointermove", (e) => {
      if (zDragPointerId === null || e.pointerId !== zDragPointerId) return;
      e.stopPropagation();
      const dist = Math.hypot(e.clientX - zDragStartX, e.clientY - zDragStartY);
      if (dist > zDragMaxMove) zDragMaxMove = dist;
      applyZFromClientY(e.clientY, { dragging: true });
    });

    const endZRailDrag = (e, cancelled = false) => {
      if (zDragPointerId === null || e.pointerId !== zDragPointerId) return;
      e.stopPropagation();
      state.zRailDragging = false;
      zRail.classList.remove("is-dragging");
      try {
        if (zRail.hasPointerCapture?.(e.pointerId)) {
          zRail.releasePointerCapture(e.pointerId);
        }
      } catch (_) {}
      zDragPointerId = null;

      if (!cancelled && zDragMaxMove < 10) {
        const now = performance.now();
        if (
          zLastTapTime > 0 &&
          (now - zLastTapTime) < 320 &&
          Math.hypot(e.clientX - zLastTapX, e.clientY - zLastTapY) < 10
        ) {
          resetZCutaway();
          zLastTapTime = 0;
          return;
        }
        zLastTapTime = now;
        zLastTapX = e.clientX;
        zLastTapY = e.clientY;
      } else {
        zLastTapTime = 0;
      }
      const maxZ = Math.max(1, Number(viewport?.maxZ) || 1);
      const curZ = clampNum(viewport?.zCutaway ?? maxZ, 1, maxZ, maxZ);
      syncZRailUI(curZ, maxZ, { dragging: false });
    };

    zRail.addEventListener("pointerup", (e) => endZRailDrag(e, false));
    zRail.addEventListener("pointercancel", (e) => endZRailDrag(e, true));

    zRail.addEventListener("dblclick", (e) => {
      e.stopPropagation();
      e.preventDefault();
      zLastTapTime = 0;
      resetZCutaway();
    });

    zRail.addEventListener("keydown", (e) => {
      const maxZ = Math.max(1, Number(viewport?.maxZ) || 1);
      const curZ = clampNum(viewport?.zCutaway ?? maxZ, 1, maxZ, maxZ);
      let nextZ = null;
      if (e.key === "ArrowUp" || e.key === "ArrowRight") nextZ = curZ + 1;
      else if (e.key === "ArrowDown" || e.key === "ArrowLeft") nextZ = curZ - 1;
      else if (e.key === "PageUp") nextZ = curZ + 5;
      else if (e.key === "PageDown") nextZ = curZ - 5;
      else if (e.key === "Home") nextZ = 1;
      else if (e.key === "End") nextZ = maxZ;
      if (nextZ === null) return;
      e.preventDefault();
      e.stopPropagation();
      state.zRailDragging = false;
      nextZ = clampNum(nextZ, 1, maxZ, maxZ);
      viewport?.setZCutaway?.(nextZ);
      syncZRailUI(nextZ, maxZ, { dragging: false });
      desktopUx?.refreshBadges?.();
      updateViewportPanelBadges();
    });
  }

  // v3.1 1:1 In-Game Truth PiP, Mechanical Yaw Snap & Live Hold A/B Compare
  document.getElementById("vp-pip-toggle")?.addEventListener("click", () => {
    setPipEnabledUI(!state.pipEnabled);
  });

  document.getElementById("vp-pip-lens")?.addEventListener("click", () => {
    viewport?.cyclePipGroundTheme?.();
  });

  document.getElementById("btn-vp-reset-overlays")?.addEventListener("click", () => {
    resetOverlaysPanel();
  });

  document.querySelectorAll("#vp-yaw-snap [data-yaw-snap]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const dirs = Number(btn.dataset.yawSnap) || 0;
      viewport?.setYawSnapDirs?.(dirs);
      document.querySelectorAll("#vp-yaw-snap [data-yaw-snap]").forEach((b) => {
        const act = (Number(b.dataset.yawSnap) || 0) === dirs;
        b.classList.toggle("active", act);
        b.setAttribute("aria-pressed", act ? "true" : "false");
      });
    });
  });

  const compareAbBtn = document.getElementById("btn-vp-compare-ab");
  if (compareAbBtn) {
    compareAbBtn.addEventListener("contextmenu", (e) => e.preventDefault());
    compareAbBtn.addEventListener("pointerdown", (e) => {
      if (compareAbBtn.disabled) return;
      if (e.button !== undefined && e.button !== 0 && e.pointerType === "mouse") return;
      e.preventDefault();
      try {
        compareAbBtn.setPointerCapture(e.pointerId);
      } catch (_) {}
      setCompareABActive(true);
    });
    const endCompareAb = (e) => {
      try {
        if (compareAbBtn.hasPointerCapture?.(e.pointerId)) {
          compareAbBtn.releasePointerCapture(e.pointerId);
        }
      } catch (_) {}
      setCompareABActive(false);
    };
    compareAbBtn.addEventListener("pointerup", endCompareAb);
    compareAbBtn.addEventListener("pointercancel", endCompareAb);
    compareAbBtn.addEventListener("lostpointercapture", () => setCompareABActive(false));
  }

  document.addEventListener("keydown", (e) => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    const active = document.activeElement;
    if (active && active.matches("input, textarea, select, [contenteditable='true']")) return;
    if (document.querySelector(".modal-backdrop.open")) return;

    if (e.code === "KeyB" && !e.repeat) {
      const btn = document.getElementById("btn-vp-compare-ab");
      if (btn && !btn.disabled) {
        e.preventDefault();
        setCompareABActive(true);
      }
      return;
    }

    if ((e.key === "ArrowLeft" || e.key === "ArrowRight") && !e.shiftKey) {
      if (active?.id === "vp-zrail") return;
      if ((viewport?.yawSnapDirs || 0) > 0) {
        e.preventDefault();
        viewport.stepYawSnap(e.key === "ArrowRight" ? 1 : -1);
      }
    }
  });

  document.addEventListener("keyup", (e) => {
    if (e.code === "KeyB") {
      setCompareABActive(false);
    }
  });
  window.addEventListener("blur", () => {
    setCompareABActive(false);
  });

  // v3.1 Quick Kitbash Tab in #parts-pane
  document.querySelectorAll("#parts-pane-tabs [data-parts-view]").forEach((btn) => {
    btn.addEventListener("click", () => {
      setPartsPaneView(btn.dataset.partsView || "scene");
    });
  });

  // v3.1 Live Atlas Inspector Open Triggers
  document.getElementById("btn-open-atlas-hud")?.addEventListener("click", () => {
    atlasInspector?.open?.();
  });
  document.getElementById("btn-tab-inspect-atlas")?.addEventListener("click", () => {
    atlasInspector?.open?.();
  });
  document.getElementById("btn-tray-inspect-atlas")?.addEventListener("click", () => {
    const topbar = document.querySelector(".topbar");
    topbar?.classList.remove("mobile-actions-open");
    const moreBtn = document.getElementById("mobile-topbar-more-btn");
    if (moreBtn) moreBtn.setAttribute("aria-expanded", "false");
    atlasInspector?.open?.();
  });
  // v3.1 Z-Slice Touch-Up Open Triggers on Z-Stack Rail
  document.getElementById("btn-zrail-edit-slice")?.addEventListener("click", (e) => {
    e.stopPropagation();
    const curZ = Math.max(1, Number(viewport?.zCutaway) || Number(viewport?.maxZ) || 1);
    sliceEditor?.open?.(curZ);
  });
  document.getElementById("vp-zrail-patch-warn")?.addEventListener("click", (e) => {
    e.stopPropagation();
    const curZ = Math.max(1, Number(viewport?.zCutaway) || Number(viewport?.maxZ) || 1);
    sliceEditor?.open?.(curZ);
  });
  document.getElementById("gpu-hud")?.addEventListener("click", (e) => {
    if (e.target.closest("#hud-gpu-warn") || e.target.closest("#btn-open-atlas-hud")) return;
    if (e.target.closest(".hud-items")) {
      atlasInspector?.open?.();
    }
  });

  const turretInp = document.getElementById("vp-turret-angle");
  turretInp?.addEventListener("input", () => {
    setTurretAngleUI(Number(turretInp.value));
  });

  const autoAnimBtn = document.getElementById("vp-auto-anim");
  autoAnimBtn?.addEventListener("click", () => {
    setAutoAnimUI(!autoAnimBtn.classList.contains("active"));
  });

  const hideUpperBtn = document.getElementById("vp-hide-upper");
  hideUpperBtn?.addEventListener("click", () => {
    const next = !hideUpperBtn.classList.contains("active");
    hideUpperBtn.classList.toggle("active", next);
    state.hideUpperPartsActive = next;
    syncPartVisibilityToViewport();
  });

  const restackRevealBtn = document.getElementById("vp-restack-reveal");
  restackRevealBtn?.addEventListener("click", () => {
    const next = !restackRevealBtn.classList.contains("active");
    restackRevealBtn.classList.toggle("active", next);
    viewport.setRestackProgressive(next);
  });

  // v2.6 Top Contextual Drag Bar + Socket Z Pill
  document.querySelectorAll("#vp-drag-mode-bar [data-drag-mode]").forEach((btn) => {
    btn.addEventListener("click", () => {
      setInteractionMode(btn.dataset.dragMode);
    });
  });

  const vpSockZ = document.getElementById("vp-socket-z-slider");
  if (vpSockZ) {
    const beginSockZ = () => {
      const sock = getSelectedSocket();
      if (sock) history.beginDrag(`sock:${sock.id}:z`);
    };
    vpSockZ.addEventListener("pointerdown", beginSockZ);
    vpSockZ.addEventListener("mousedown", beginSockZ);
    vpSockZ.addEventListener("touchstart", beginSockZ, { passive: true });
    vpSockZ.addEventListener("input", () => {
      const sock = getSelectedSocket();
      if (!sock) return;
      sock.z_1x_px = Number(vpSockZ.value);
      const valEl = document.getElementById("vp-socket-z-val");
      if (valEl) valEl.textContent = `${Math.round(sock.z_1x_px)}px`;
      syncActiveSocketSlidersDom(sock);
      markDirty(true);
      syncSocketsToViewport();
      history.push(`sock:${sock.id}:z`, 500);
    });
    vpSockZ.addEventListener("change", () => {
      const sock = getSelectedSocket();
      if (sock) history.endDrag(`sock:${sock.id}:z`);
    });
  }

  // v2.6 Viewport VFX & Test Fire Controls
  document.getElementById("vp-test-fire")?.addEventListener("click", () => {
    triggerTestFireForPart(null);
  });

  const burstBtn = document.getElementById("vp-test-fire-burst");
  burstBtn?.addEventListener("click", () => {
    const next = !state.continuousFire;
    if (next) {
      const sockets = state.project.asset_overrides?.sockets || [];
      if (!sockets.some((s) => s.kind === "muzzle")) {
        showToast(t("toast_no_muzzle_sockets"), "info", 2200);
        return;
      }
    }
    state.continuousFire = next;
    burstBtn.classList.toggle("active", next);
    burstBtn.setAttribute("aria-pressed", next ? "true" : "false");
    syncSocketsToViewport();
    viewport?.setContinuousFire?.(next);
  });

  const vfxBtn = document.getElementById("vp-vfx-toggle");
  vfxBtn?.addEventListener("click", () => {
    const next = !state.vfxPreviewEnabled;
    state.vfxPreviewEnabled = next;
    vfxBtn.classList.toggle("active", next);
    vfxBtn.setAttribute("aria-pressed", next ? "true" : "false");
    syncSocketsToViewport();
    viewport?.setVfxPreviewEnabled?.(next);
  });

  const pinsBtn = document.getElementById("vp-sockets-toggle");
  pinsBtn?.addEventListener("click", () => {
    const next = !state.showSocketPins;
    state.showSocketPins = next;
    pinsBtn.classList.toggle("active", next);
    pinsBtn.setAttribute("aria-pressed", next ? "true" : "false");
    syncSocketsToViewport();
    viewport?.setShowSocketPins?.(next);
  });

  // v2.6 RTS Scale Reference Cubes
  const cubeToggleBtn = document.getElementById("vp-scale-cube-toggle");
  const cubeBar = document.getElementById("vp-scale-cube-bar");
  const cubeCustomGroup = document.getElementById("vp-scale-cube-custom");
  const CUBE_PRESET_SIZES = {
    "64": [64, 64, 48],
    "128": [128, 128, 96],
    "256": [256, 256, 160]
  };
  cubeToggleBtn?.addEventListener("click", () => {
    const next = !state.scaleCube.enabled;
    state.scaleCube.enabled = next;
    cubeToggleBtn.classList.toggle("active", next);
    cubeToggleBtn.setAttribute("aria-pressed", next ? "true" : "false");
    if (cubeBar) cubeBar.hidden = !next;
    syncScaleCubeToViewport();
  });
  document.querySelectorAll("#vp-scale-cube-presets [data-cube-preset]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const pKey = btn.dataset.cubePreset;
      state.scaleCube.preset = pKey;
      document.querySelectorAll("#vp-scale-cube-presets [data-cube-preset]").forEach((b) => {
        b.classList.toggle("active", b.dataset.cubePreset === pKey);
      });
      if (pKey === "custom") {
        if (cubeCustomGroup) cubeCustomGroup.hidden = false;
        const cw = clampNum(document.getElementById("vp-cube-w")?.value, 16, 512, 128);
        const cd = clampNum(document.getElementById("vp-cube-d")?.value, 16, 512, 128);
        const ch = clampNum(document.getElementById("vp-cube-h")?.value, 16, 512, 96);
        state.scaleCube.sizePx = [cw, cd, ch];
      } else {
        if (cubeCustomGroup) cubeCustomGroup.hidden = true;
        if (CUBE_PRESET_SIZES[pKey]) {
          state.scaleCube.sizePx = [...CUBE_PRESET_SIZES[pKey]];
        }
      }
      syncScaleCubeToViewport();
    });
  });
  for (const [id, idx, defVal] of [["vp-cube-w", 0, 128], ["vp-cube-d", 1, 128], ["vp-cube-h", 2, 96]]) {
    const inp = document.getElementById(id);
    if (!inp) continue;
    const onCubeDim = () => {
      const val = clampNum(inp.value, 16, 512, defVal);
      state.scaleCube.sizePx[idx] = val;
      syncScaleCubeToViewport();
    };
    inp.addEventListener("input", onCubeDim);
    inp.addEventListener("change", () => {
      inp.value = String(state.scaleCube.sizePx[idx]);
    });
  }
  const cubeOffInp = document.getElementById("vp-cube-offset");
  const cubeOffVal = document.getElementById("vp-cube-offset-val");
  cubeOffInp?.addEventListener("input", () => {
    const g = clampNum(cubeOffInp.value, 0, 240, 16);
    state.scaleCube.extraGapPx = g;
    if (cubeOffVal) cubeOffVal.textContent = `+${Math.round(g)}px`;
    syncScaleCubeToViewport();
  });
  const cubeOpInp = document.getElementById("vp-cube-opacity");
  const cubeOpVal = document.getElementById("vp-cube-opacity-val");
  cubeOpInp?.addEventListener("input", () => {
    const op = clampNum(cubeOpInp.value, 0.05, 0.9, 0.35);
    state.scaleCube.opacity = op;
    if (cubeOpVal) cubeOpVal.textContent = `${Math.round(op * 100)}%`;
    syncScaleCubeToViewport();
  });

  // 4-View Inspector Modes, Pan & Precision Zoom
  document.querySelectorAll("#insp-tool-modes .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      switchInspectorToolMode(btn.dataset.toolMode);
    });
  });

  document.getElementById("btn-insp-pan")?.addEventListener("click", () => {
    inspector?.togglePanMode?.();
  });

  document.getElementById("btn-insp-zoom-out")?.addEventListener("click", () => {
    inspector?.zoomOut?.();
  });

  document.getElementById("btn-insp-zoom-in")?.addEventListener("click", () => {
    inspector?.zoomIn?.();
  });

  document.getElementById("btn-insp-zoom-readout")?.addEventListener("click", () => {
    inspector?.cycleQuickZoom?.();
  });

  document.getElementById("btn-insp-zoom-fit")?.addEventListener("click", () => {
    inspector?.resetZoom?.(null);
  });

  // Pre-Flight controls
  const onPreflightMutated = async (coalesceKey = null) => {
    markDirty(true);
    history.push(coalesceKey, 500);
    state.project.asset_overrides.masks_b64 = inspector.exportMasksB64();
    try {
      await refreshFourViews(state.project.asset_overrides.masks_b64);
      schedulePreviewBuild("draft");
    } catch (err) {
      showToast(t("toast_error", { msg: err.message }), "error");
    }
  };

  document.getElementById("pf-clean-bg")?.addEventListener("change", (e) => {
    state.project.asset_overrides.preflight.clean_bg = e.target.checked;
    onPreflightMutated(null);
  });
  document.getElementById("pf-clean-holes")?.addEventListener("change", (e) => {
    state.project.asset_overrides.preflight.clean_elevation_holes = e.target.checked;
    onPreflightMutated(null);
  });
  document.getElementById("pf-side-nose")?.addEventListener("change", (e) => {
    state.project.asset_overrides.preflight.side_nose = e.target.value;
    state.project.pipeline_preset.side_nose = e.target.value;
    onPreflightMutated(null);
  });
  document.getElementById("btn-auto-align-fb")?.addEventListener("click", runAutoAlignFB);
  document.getElementById("pf-reset-offsets")?.addEventListener("click", () => {
    state.project.asset_overrides.preflight.view_offsets = [[0, 0], [0, 0], [0, 0], [0, 0]];
    syncControlsFromProject();
    onPreflightMutated(null);
  });

  document.querySelectorAll(".nudge-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      const vi = Number(btn.dataset.nudgeView);
      const dx = Number(btn.dataset.dx);
      const dy = Number(btn.dataset.dy);
      const offs = state.project.asset_overrides.preflight.view_offsets;
      offs[vi] = [(offs[vi]?.[0] || 0) + dx, (offs[vi]?.[1] || 0) + dy];
      syncControlsFromProject();
      onPreflightMutated(`pf-nudge:${vi}`);
    });
  });

  // Cavity Mask subbar & Contextual Actions Menu
  document.getElementById("btn-cav-actions-menu")?.addEventListener("click", (e) => {
    e.stopPropagation();
    const menu = document.getElementById("cav-actions-menu");
    setSubbarMenuOpen("cav", Boolean(menu?.hidden));
  });
  document.getElementById("btn-et-actions-menu")?.addEventListener("click", (e) => {
    e.stopPropagation();
    const menu = document.getElementById("et-actions-menu");
    setSubbarMenuOpen("et", Boolean(menu?.hidden));
  });
  document.addEventListener("pointerdown", (e) => {
    if (!e.target.closest("#btn-cav-actions-menu") && !e.target.closest("#cav-actions-menu")) {
      setSubbarMenuOpen("cav", false);
    }
    if (!e.target.closest("#btn-et-actions-menu") && !e.target.closest("#et-actions-menu")) {
      setSubbarMenuOpen("et", false);
    }
  });
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Escape") return;
    const cavMenu = document.getElementById("cav-actions-menu");
    if (cavMenu && !cavMenu.hidden) {
      e.preventDefault();
      e.stopPropagation();
      setSubbarMenuOpen("cav", false, { returnFocus: true });
      return;
    }
    const etMenu = document.getElementById("et-actions-menu");
    if (etMenu && !etMenu.hidden) {
      e.preventDefault();
      e.stopPropagation();
      setSubbarMenuOpen("et", false, { returnFocus: true });
    }
  });

  document.getElementById("btn-suggest-cavity")?.addEventListener("click", () => {
    setSubbarMenuOpen("cav", false);
    runSuggestCavity();
  });
  document.getElementById("btn-accept-suggestion")?.addEventListener("click", () => {
    if (inspector.acceptSuggestion()) {
      resetSuggestionUI();
      showToast(t("toast_accepted_cav"));
    }
  });
  document.getElementById("btn-clear-suggestion")?.addEventListener("click", resetSuggestionUI);
  document.getElementById("btn-clear-cavity")?.addEventListener("click", () => {
    setSubbarMenuOpen("cav", false);
    inspector.clearMaskLayer("cavity");
    resetSuggestionUI();
    markDirty(true);
  });

  document.querySelectorAll("[data-cav-brush]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-cav-brush]").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      inspector.setCavityBrush(btn.dataset.cavBrush);
    });
  });
  document.getElementById("cav-brush-size")?.addEventListener("input", (e) => {
    const sz = Number(e.target.value);
    const v = document.getElementById("cav-brush-val");
    if (v) v.textContent = `${sz}px`;
    inspector.setCavityBrushSize(sz);
  });

  // Emissive / Team subbar (2-decision Channel × Action + legacy fallback)
  document.querySelectorAll("#et-channel-group [data-et-channel]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const ch = btn.dataset.etChannel === "emissive" ? "emissive" : "team";
      const nextAction = state.etAction === "eraser" ? "add" : (state.etAction || "eyedrop");
      syncEtToolUI(resolveEtToolFromChannelAction(ch, nextAction));
    });
  });
  document.querySelectorAll("#et-action-group [data-et-action]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const act = btn.dataset.etAction || "eyedrop";
      syncEtToolUI(resolveEtToolFromChannelAction(state.etChannel, act));
    });
  });
  document.querySelectorAll("[data-et-tool]").forEach((btn) => {
    btn.addEventListener("click", () => {
      syncEtToolUI(btn.dataset.etTool);
    });
  });
  document.getElementById("et-brush-size")?.addEventListener("input", (e) => {
    const sz = Number(e.target.value);
    const v = document.getElementById("et-brush-val");
    if (v) v.textContent = `${sz}px`;
    inspector.setEtBrushSize(sz);
  });
  document.getElementById("btn-clear-et")?.addEventListener("click", () => {
    setSubbarMenuOpen("et", false);
    inspector.clearMaskLayer("emissive_team");
    markDirty(true);
  });

  // Mask shape selector (Brush | Wand | Rect | Polygon) synced across Cavity & Emissive/Team subbars
  document.querySelectorAll("button[data-mask-shape]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const shape = btn.dataset.maskShape || "brush";
      syncMaskShapeUI(shape);
      inspector?.setMaskShapeTool?.(shape);
    });
  });

  // Mask L/R mirror toggle synced across Cavity & Emissive/Team subbars
  document.querySelectorAll("[data-mask-mirror]").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.maskMirrorX = !state.maskMirrorX;
      document.querySelectorAll("[data-mask-mirror]").forEach((b) => {
        b.classList.toggle("active", state.maskMirrorX);
        b.setAttribute("aria-pressed", state.maskMirrorX ? "true" : "false");
      });
      inspector?.setMaskMirrorX?.(state.maskMirrorX);
    });
  });

  // Magic Wand Tolerance sliders (#cav-wand-tol & #et-wand-tol) synced across subbars
  const syncWandToleranceInputs = (val) => {
    const str = String(val);
    document.querySelectorAll("[data-wand-tol]").forEach((inp) => {
      if (inp.value !== str) inp.value = str;
    });
    document.querySelectorAll("[data-wand-tol-val]").forEach((lbl) => {
      lbl.textContent = str;
    });
  };
  document.querySelectorAll("[data-wand-tol]").forEach((inp) => {
    inp.addEventListener("input", (e) => {
      const val = Number(e.target.value);
      syncWandToleranceInputs(val);
      inspector?.retuneLastWand?.(val, false);
    });
    inp.addEventListener("change", (e) => {
      const val = Number(e.target.value);
      syncWandToleranceInputs(val);
      inspector?.retuneLastWand?.(val, true);
    });
  });

  // Polygon Action Bar controls
  document.getElementById("btn-poly-close")?.addEventListener("click", () => {
    inspector?.closeActivePolygon?.();
  });
  document.getElementById("btn-poly-undo")?.addEventListener("click", () => {
    inspector?.undoPolygonVertex?.();
  });
  document.getElementById("btn-poly-cancel")?.addEventListener("click", () => {
    inspector?.cancelActiveShape?.();
  });

  // 3D Parts subbar
  document.querySelectorAll("[data-part-tool]").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("[data-part-tool]").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      inspector.setPartTool(btn.dataset.partTool);
    });
  });

  // 4-Tab Parameter Sidebar Switching
  document.querySelectorAll("#param-tabs .param-tab").forEach((btn) => {
    btn.addEventListener("click", () => switchParamTab(btn.dataset.paramTab));
  });

  // 1-Click Faction Team-Hue Quick Chips (delegated so dynamic re-renders stay bound)
  document.getElementById("faction-team-chips")?.addEventListener("click", (e) => {
    const chip = e.target.closest(".faction-chip");
    if (!chip) return;
    applyFactionTeamPreset(chip.dataset.factionTeam);
  });

  // Bind every parameter control directly to Single Source of Truth `state.project.pipeline_preset`
  for (const key of Object.keys(DEFAULT_PIPELINE_PRESET)) {
    const el = getParamElement(key);
    if (!el) continue;
    const isRange = el.type === "range";
    const evtName = isRange ? "input" : "change";
    const coalesceKey = isRange ? `param:${key}` : null;

    if (isRange) {
      el.addEventListener("pointerdown", () => history.beginDrag(coalesceKey));
      el.addEventListener("mousedown", () => history.beginDrag(coalesceKey));
      el.addEventListener("touchstart", () => history.beginDrag(coalesceKey), { passive: true });
      el.addEventListener("change", () => history.endDrag(coalesceKey));
    }

    el.addEventListener(evtName, () => {
      let val;
      if (el.type === "checkbox") {
        val = el.checked;
      } else if (isRange) {
        val = Number(el.value);
        if (key === "rounding" || key === "bevel" || key === "ao_strength" || key === "light_strength" || key === "rim_strength") {
          val = Number((val / 100).toFixed(2));
        }
      } else if (key === "quantize_colors" || key === "max_tex_size" || key === "cell_padding") {
        val = parseInt(el.value, 10);
      } else if (key === "export_scale") {
        val = parseFloat(el.value);
        viewport?.setExportScale?.(val);
      } else {
        val = el.value;
      }

      state.project.pipeline_preset[key] = val;
      updateParamReadout(key, val);
      markDirty(true);
      history.push(coalesceKey, 500);

      if (key === "photo_hull_enabled") {
        updatePhotoHullControlsState();
      }
      if (key === "team_enabled" || key === "team_hue" || key === "team_hue_tol" || key === "team_sat_min" || key === "team_val_min") {
        if (key === "team_hue") {
          const sw = document.getElementById("team-hue-swatch");
          if (sw) sw.style.background = `hsl(${val}, 80%, 52%)`;
        }
        updateActiveFactionChip();
      }
      if (key === "z_scale") {
        viewport.setZScale(val);
      }
      if (key === "normal_convention") {
        viewport.setNormalConvention(val);
      }
      if (key === "light_azimuth" || key === "light_elevation") {
        const az = state.project.pipeline_preset.light_azimuth;
        const elev = state.project.pipeline_preset.light_elevation;
        viewport.setSunAngles(az, elev);
        const vpAz = document.getElementById("vp-sun-az");
        const vpAzVal = document.getElementById("vp-sun-az-val");
        if (vpAz) vpAz.value = String(az);
        if (vpAzVal) vpAzVal.textContent = `${az}°`;
      }

      schedulePreviewBuild("draft");
    });
  }

  initFootprintControls({
    getPreset: () => state.project.pipeline_preset,
    getOrigSize: () => state.lastOrigSize,
    onPresetMutated: (coalesceKey = null) => {
      markDirty(true);
      history.push(coalesceKey, 500);
      syncControlsFromProject();
      schedulePreviewBuild("draft");
    },
    t
  });
  initPaletteControls(getPaletteCtx());

  // Export Map Checkboxes
  const mapMap = [
    ["map-color", "color"],
    ["map-normal", "normal"],
    ["map-emissive", "emissive"],
    ["map-team", "team_mask"]
  ];
  for (const [id, mKey] of mapMap) {
    document.getElementById(id)?.addEventListener("change", (e) => {
      state.includeMaps[mKey] = e.target.checked;
      updateGpuHud(state.lastAtlasMetrics, viewport.parts);
    });
  }

  // Batch Modal Controls
  document.getElementById("btn-batch-x")?.addEventListener("click", closeBatchModal);
  document.getElementById("btn-batch-close")?.addEventListener("click", closeBatchModal);
  document.getElementById("batch-modal")?.addEventListener("click", (e) => {
    if (e.target.id === "batch-modal") closeBatchModal();
  });
  document.querySelectorAll("#batch-scope-tabs .seg-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#batch-scope-tabs .seg-btn").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      state.batchScope = btn.dataset.batchScope;
      const cw = document.getElementById("batch-custom-wrap");
      if (cw) cw.style.display = state.batchScope === "CUSTOM" ? "block" : "none";
    });
  });
  document.getElementById("batch-sel-all")?.addEventListener("click", () => {
    state.library.forEach((x) => state.batchSelectedIds.add(x.asset_id));
    renderBatchChecklist();
  });
  document.getElementById("batch-sel-none")?.addEventListener("click", () => {
    state.batchSelectedIds.clear();
    renderBatchChecklist();
  });
  document.getElementById("btn-batch-start")?.addEventListener("click", startBatchExport);

  bindMobileEvents();
}

function bindMobileEvents() {
  // Bottom Navigation Dock
  document.querySelectorAll("#mobile-dock [data-mobile-tab]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const tab = btn.dataset.mobileTab;
      if (tab === "3d" || tab === "4view") {
        setMobileSheet("none");
        if (tab === "4view" && document.querySelector(".app-shell")?.getAttribute("data-sculta-no-4view") === "true") {
          setStageMode("3d");
          return;
        }
        setStageMode(tab);
        return;
      }
      if (tab === "library" || tab === "parts" || tab === "params") {
        setMobileSheet(state.mobileSheet === tab ? "none" : tab);
      }
    });
  });

  // Backdrop & Sheet Close Buttons
  document.getElementById("mobile-sheet-backdrop")?.addEventListener("click", () => setMobileSheet("none"));
  document.getElementById("btn-close-sheet-start")?.addEventListener("click", () => setMobileSheet("none"));
  document.getElementById("btn-close-sheet-end")?.addEventListener("click", () => setMobileSheet("none"));

  // Active Asset Pill opens Library sheet on mobile
  document.getElementById("active-asset-pill")?.addEventListener("click", () => {
    if (!isMobileViewport()) return;
    setMobileSheet(state.mobileSheet === "library" ? "none" : "library");
  });

  // Mobile Topbar Overflow Tray
  const topbar = document.querySelector(".topbar");
  const moreBtn = document.getElementById("mobile-topbar-more-btn");
  moreBtn?.addEventListener("click", (e) => {
    e.stopPropagation();
    const isOpen = Boolean(topbar?.classList.contains("mobile-actions-open"));
    setMobileTopbarActionsOpen(!isOpen);
  });

  topbar?.addEventListener("click", (e) => {
    if (!isMobileViewport() || !topbar.classList.contains("mobile-actions-open")) return;
    const clickedBtn = e.target.closest("button");
    if (clickedBtn && clickedBtn.id !== "mobile-topbar-more-btn") {
      setMobileTopbarActionsOpen(false);
    }
  });

  document.getElementById("preset-select")?.addEventListener("change", () => {
    if (isMobileViewport()) setMobileTopbarActionsOpen(false);
  });

  document.addEventListener("click", (e) => {
    if (!topbar?.classList.contains("mobile-actions-open")) return;
    if (!e.target.closest(".topbar")) {
      setMobileTopbarActionsOpen(false);
    }
  });

  // Mobile 3D Viewport FABs + Tabbed Display Drawer + 1-Tap Map Pill
  document.getElementById("btn-mobile-vp-controls")?.addEventListener("click", () => {
    const vpPane = document.querySelector(".viewport-pane");
    if (!vpPane) return;
    const next = !vpPane.classList.contains("vp-controls-open");
    vpPane.classList.toggle("vp-controls-open", next);
    document.getElementById("btn-mobile-vp-controls")?.setAttribute("aria-expanded", next ? "true" : "false");
    if (next) {
      setMobileVpDrawerTab(vpPane.dataset.vpMobTab || "view");
    } else {
      scheduleCanvasSync();
    }
  });

  document.querySelectorAll("#vp-mobile-drawer-tabs [data-vp-mob-tab]").forEach((btn) => {
    btn.addEventListener("click", () => {
      setMobileVpDrawerTab(btn.dataset.vpMobTab || "view");
    });
  });

  document.getElementById("btn-mobile-map-mode")?.addEventListener("click", (e) => {
    e.stopPropagation();
    const menu = document.getElementById("vp-mobile-map-menu");
    setMobileMapMenuOpen(Boolean(menu?.hidden));
  });
  document.querySelectorAll("#vp-mobile-map-menu [data-mob-map-mode]").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      setMapMode(btn.dataset.mobMapMode || "final");
      setMobileMapMenuOpen(false);
    });
  });
  document.addEventListener("pointerdown", (e) => {
    if (!e.target.closest("#vp-mob-map-wrap")) {
      setMobileMapMenuOpen(false);
    }
  });
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Escape") return;
    const menu = document.getElementById("vp-mobile-map-menu");
    if (menu && !menu.hidden) {
      e.preventDefault();
      e.stopPropagation();
      setMobileMapMenuOpen(false, { returnFocus: true });
    }
  });

  document.getElementById("btn-mobile-reset-cam")?.addEventListener("click", () => {
    viewport?.resetCamera?.();
    syncZRailUI();
  });

  document.getElementById("btn-mobile-auto-anim")?.addEventListener("click", () => {
    const vpAuto = document.getElementById("vp-auto-anim");
    const next = vpAuto ? !vpAuto.classList.contains("active") : !viewport?.autoAnim;
    setAutoAnimUI(next);
  });

  document.getElementById("btn-fullscreen")?.addEventListener("click", () => {
    setFullscreenMode(!state.isFullscreen);
  });

  const onNativeFullscreenChange = () => {
    const fsEl = document.fullscreenElement || document.webkitFullscreenElement || null;
    if (fsEl) {
      nativeFullscreenEntered = true;
      if (!state.isFullscreen) {
        setFullscreenMode(true, { skipNative: true });
      }
    } else if (nativeFullscreenEntered) {
      nativeFullscreenEntered = false;
      if (state.isFullscreen) {
        setFullscreenMode(false, { skipNative: true });
      }
    }
    scheduleCanvasSync();
  };
  document.addEventListener("fullscreenchange", onNativeFullscreenChange);
  document.addEventListener("webkitfullscreenchange", onNativeFullscreenChange);

  // Parts -> Mobile Drill-Down Back & Legacy Shortcut
  document.getElementById("btn-mobile-parts-back")?.addEventListener("click", () => {
    closeMobilePartDrill();
  });
  document.getElementById("btn-mobile-part-props")?.addEventListener("click", () => {
    if (isMobileViewport()) {
      setMobileSheet("parts");
      openMobilePartDrill(state.selectedPartId);
      return;
    }
    switchParamTab("parts");
    setMobileSheet("params");
  });

  // Mobile 4-View Focus Switcher
  document.querySelectorAll("#mobile-view-switcher [data-mobile-view]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const view = btn.dataset.mobileView || "top";
      const grid = document.getElementById("fourview-grid");
      if (grid) grid.dataset.mobileView = view;
      document.querySelectorAll("#mobile-view-switcher [data-mobile-view]").forEach((b) => {
        b.classList.toggle("active", b.dataset.mobileView === view);
      });
      if (view !== "all") {
        inspector?.setActiveView?.(view);
      }
      requestAnimationFrame(() => inspector?.renderAll?.());
    });
  });

  // Desktop 4-View Focus & Full-Stage Expand
  document.querySelectorAll(".view-expand-btn[data-expand-view]").forEach((btn) => {
    btn.addEventListener("click", () => {
      toggleExpandView(btn.dataset.expandView);
    });
  });
  document.querySelectorAll("#desktop-focus-switcher [data-focus-view]").forEach((btn) => {
    btn.addEventListener("click", () => {
      setDesktopFocusView(btn.dataset.focusView || "all");
    });
  });
  document.getElementById("btn-focus-fullstage")?.addEventListener("click", () => {
    const focusTarget = state.desktopFocusView === "all" ? null : state.desktopFocusView;
    if (state.fullStageExpanded) {
      state.fullStageExpanded = false;
      setStageMode(state.prevStageModeBeforeExpand || "split");
    } else {
      state.prevStageModeBeforeExpand = state.stageMode === "4view" ? "split" : (state.stageMode || "split");
      state.fullStageExpanded = true;
      setStageMode("4view");
    }
    syncDesktopFocusUI();
    requestAnimationFrame(() => inspector?.resetZoom?.(focusTarget));
  });

  // Progressive Disclosure Accordions (mobile only, delegated)
  document.querySelector(".sidebar-end")?.addEventListener("click", (e) => {
    if (!isMobileViewport()) return;
    const titleEl = e.target.closest('.param-section[data-mobile-collapsible="true"] .param-section-title');
    if (!titleEl) return;
    const section = titleEl.closest(".param-section");
    if (section) {
      section.classList.toggle("is-expanded");
    }
  });

  // Responsive Breakpoint Crossing & Orientation Resize Sync
  MOBILE_MEDIA_QUERY?.addEventListener?.("change", () => {
    if (!isMobileViewport()) {
      closeMobilePartDrill();
      setMobileSheet("none");
      setMobileTopbarActionsOpen(false);
      document.querySelector(".viewport-pane")?.classList.remove("vp-controls-open");
      document.getElementById("btn-mobile-vp-controls")?.setAttribute("aria-expanded", "false");
    } else if (state.stageMode === "split") {
      setStageMode("3d");
    }
    syncMobileDockActive();
    scheduleCanvasSync();
  });

  window.addEventListener("resize", scheduleCanvasSync);
  COARSE_POINTER_MEDIA_QUERY?.addEventListener?.("change", syncMobileStageHint);
}

let nativeFullscreenEntered = false;

function syncFullscreenUI() {
  const isFs = Boolean(state.isFullscreen);
  document.querySelector(".app-shell")?.classList.toggle("is-fullscreen-mode", isFs);
  const btn = document.getElementById("btn-fullscreen");
  if (!btn) return;
  btn.classList.toggle("active", isFs);
  btn.setAttribute("aria-pressed", isFs ? "true" : "false");
  const label = t(isFs ? "btn_fullscreen_exit" : "btn_fullscreen_enter");
  btn.title = label;
  btn.setAttribute("aria-label", label);
  const enterIcon = btn.querySelector(".fs-icon-enter");
  const exitIcon = btn.querySelector(".fs-icon-exit");
  if (enterIcon) enterIcon.hidden = isFs;
  if (exitIcon) exitIcon.hidden = !isFs;
}

function setFullscreenMode(next, opts = {}) {
  const target = Boolean(next);
  state.isFullscreen = target;

  if (target) {
    setMobileSheet("none");
    setMobileTopbarActionsOpen(false);
    if (state.stageMode === "4view") {
      setStageMode(isMobileViewport() ? "3d" : "split");
    }
    const vpPane = document.querySelector(".viewport-pane");
    if (vpPane?.classList.contains("vp-controls-open")) {
      vpPane.classList.remove("vp-controls-open");
      document.getElementById("btn-mobile-vp-controls")?.setAttribute("aria-expanded", "false");
    }
  }

  syncFullscreenUI();

  if (!opts.skipNative) {
    const fsEl = document.fullscreenElement || document.webkitFullscreenElement || null;
    if (target && !fsEl) {
      const rootEl = document.documentElement;
      const req = rootEl.requestFullscreen || rootEl.webkitRequestFullscreen;
      if (typeof req === "function") {
        try {
          Promise.resolve(req.call(rootEl)).catch(() => {
            // CSS fallback (.is-fullscreen-mode) remains active when native Fullscreen is blocked/unsupported (e.g. iOS Safari)
          });
        } catch {
          // CSS fallback stays active
        }
      }
    } else if (!target && fsEl) {
      nativeFullscreenEntered = false;
      const ex = document.exitFullscreen || document.webkitExitFullscreen;
      if (typeof ex === "function") {
        try {
          Promise.resolve(ex.call(document)).catch(() => {});
        } catch {
          // ignore
        }
      }
    }
  }

  scheduleCanvasSync();
  requestAnimationFrame(() => scheduleCanvasSync());
}

function isPwaStandaloneMode() {
  return Boolean(
    window.matchMedia?.("(display-mode: standalone)")?.matches ||
    window.matchMedia?.("(display-mode: fullscreen)")?.matches ||
    window.navigator?.standalone === true
  );
}

function syncPwaInstallButton() {
  const btn = document.getElementById("btn-pwa-install");
  if (!btn) return;
  if (isPwaStandaloneMode()) {
    btn.hidden = true;
    btn.classList.remove("pwa-ready");
    desktopUx?.syncInstallMenuItem?.();
    return;
  }
  btn.hidden = false;
  btn.classList.toggle("pwa-ready", Boolean(state.pwaDeferredPrompt));
  desktopUx?.syncInstallMenuItem?.();
}

function initPwaSupport() {
  syncPwaInstallButton();

  if ("serviceWorker" in navigator) {
    navigator.serviceWorker.register("/sw.js", { scope: "/" }).catch((err) => {
      console.warn("Service worker registration skipped:", err);
    });
  }

  window.addEventListener("beforeinstallprompt", (e) => {
    e.preventDefault();
    state.pwaDeferredPrompt = e;
    syncPwaInstallButton();
  });

  window.addEventListener("appinstalled", () => {
    state.pwaDeferredPrompt = null;
    syncPwaInstallButton();
    showToast(t("toast_pwa_installed"), "success", 3600);
  });

  window.matchMedia?.("(display-mode: standalone)")?.addEventListener?.("change", syncPwaInstallButton);

  document.getElementById("btn-pwa-install")?.addEventListener("click", async () => {
    setMobileTopbarActionsOpen(false);
    if (state.pwaDeferredPrompt) {
      const promptEvent = state.pwaDeferredPrompt;
      state.pwaDeferredPrompt = null;
      syncPwaInstallButton();
      try {
        await promptEvent.prompt();
        const choice = await promptEvent.userChoice;
        if (choice?.outcome === "accepted") {
          showToast(t("toast_pwa_installed"), "success", 3600);
        }
      } catch (err) {
        console.warn("PWA install prompt failed:", err);
      }
      return;
    }
    showToast(t("toast_pwa_manual"), "info", 5500);
  });
}

function switchInspectorToolMode(mode) {
  document.querySelectorAll("#insp-tool-modes .seg-btn").forEach((b) => {
    b.classList.toggle("active", b.dataset.toolMode === mode);
  });
  document.querySelectorAll(".subbar-group").forEach((g) => {
    g.classList.toggle("active", g.dataset.subbar === mode);
  });
  if (inspector) {
    inspector.setToolMode(mode);
  }
}

function switchParamTab(tabName) {
  document.querySelectorAll("#param-tabs .param-tab").forEach((b) => {
    b.classList.toggle("active", b.dataset.paramTab === tabName);
  });
  document.querySelectorAll(".tab-panel").forEach((p) => {
    p.classList.toggle("active", p.id === `tab-${tabName}`);
  });
}

// ==================== BOOTSTRAP ====================

async function init() {
  // Default Arabic RTL
  setLang("ar");
  syncMobileStageHint();
  updateActiveAssetHeader();

  // Instantiate WYSIWYG 360° Sprite-Stacking Viewport
  viewport = new SpriteStackViewport(
    document.getElementById("viewport-canvas"),
    document.getElementById("vp-canvas-wrap"),
    {
      onCameraChange: ({ pitchDeg, zoom, crispPixels }) => {
        const pInp = document.getElementById("vp-pitch");
        const pVal = document.getElementById("vp-pitch-val");
        const zVal = document.getElementById("vp-zoom-val");
        if (pInp) pInp.value = String(Math.round(pitchDeg));
        if (pVal) pVal.textContent = `${Math.round(pitchDeg)}°`;
        const isCrisp = crispPixels !== undefined ? crispPixels : viewport?.crispPixels;
        if (zVal) zVal.textContent = isCrisp ? `${Math.round(zoom)}×` : `${Number(zoom).toFixed(2)}×`;
      },
      onSliceRangeChange: (cut, maxZ) => {
        const zInp = document.getElementById("vp-zcut");
        const zVal = document.getElementById("vp-zcut-val");
        if (zInp) {
          zInp.max = String(maxZ);
          zInp.value = String(cut);
        }
        if (zVal) zVal.textContent = `${cut}/${maxZ}`;
        syncZRailUI(cut, maxZ);
        desktopUx?.refreshBadges?.();
        updateViewportPanelBadges();
      },
      onRestackChange: (payload) => {
        desktopUx?.syncPlayback?.(payload);
      },
      onTelemetry: (str) => {
        const el = document.getElementById("vp-telemetry");
        if (el) el.textContent = str;
        const mScale = String(str || "").match(/INT\s+(\d+(?:\.\d+)?)×/i);
        if (mScale) {
          const parsed = Number(mScale[1]);
          if (Number.isFinite(parsed) && parsed > 0) {
            telemetryState.pathA.pixelScale = parsed;
            if (state.renderPath !== "path_b") {
              telemetryState.activePixelScale = parsed;
            }
            renderUnifiedTelemetry();
          }
        }
      },
      onLayerDrag: handleViewportLayerDrag,
      onPivotDrag: handleViewportPivotDrag,
      onSocketDrag: handleViewportSocketDrag
    }
  );

  // Instantiate Path B WebGL2 Dual-Mode Studio Controller & 4-bit Material Swatches
  pathBViewport = new VoxelPathBStudioController(document.getElementById("vp-canvas-wrap"));
  document.querySelectorAll("#vp-render-path [data-render-path]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const mode = btn.getAttribute("data-render-path");
      await setPathMode(mode);
    });
  });
  materialBrushCtrl = new MaterialBrushController(document.getElementById("material-lut-swatches"));
  materialBrushCtrl.init();

  // Instantiate Interactive 4-View Inspector & Mask Studio
  inspector = new FourViewInspector({
    onMaskStrokeCommit: (layerKey, viewName, opts = null) => {
      const kinds = (layerKey === "emissive_team" || layerKey === "emissive_team_both")
        ? ["emissive", "team"]
        : [layerKey];
      const viewsToUpdate = viewName ? [viewName] : ["top", "side", "front", "back"];
      if (!state.project.asset_overrides.masks_b64) {
        state.project.asset_overrides.masks_b64 = makeFreshOverrides().masks_b64;
      }
      const masks = state.project.asset_overrides.masks_b64;
      for (const k of kinds) {
        if (!masks[k]) masks[k] = { top: null, side: null, front: null, back: null };
        else masks[k] = { ...masks[k] };
        for (const v of viewsToUpdate) {
          masks[k][v] = inspector.exportSingleMaskB64(k, v);
        }
      }
      if (kinds.includes("cavity") && !state.project.pipeline_preset.cavity_enabled) {
        const hasAny = Object.values(masks.cavity || {}).some(Boolean);
        if (hasAny) {
          state.project.pipeline_preset.cavity_enabled = true;
          syncControlsFromProject();
        }
      }
      markDirty(true);
      history.push(opts?.coalesceKey || null, opts?.coalesceMs ?? 500, kinds);
    },
    onMasksChanged: () => {
      markDirty(true);
      schedulePreviewBuild("draft");
    },
    onEyedropperPick: ({ target, r, g, b, h, s, v, luma }) => {
      const sw = document.getElementById("eyedrop-swatch");
      const readout = document.getElementById("eyedrop-hsv");
      if (sw) sw.style.background = `rgb(${r},${g},${b})`;
      if (readout) readout.textContent = `H:${h}° S:${Math.round(s * 100)}% V:${Math.round(v * 100)}%`;

      const p = state.project.pipeline_preset;
      if (target === "team") {
        p.team_enabled = true;
        p.team_hue = h;
        p.team_sat_min = Number(Math.max(0.12, Math.min(0.85, s * 0.72)).toFixed(2));
        p.team_val_min = Number(Math.max(0.10, Math.min(0.75, v * 0.65)).toFixed(2));
        showToast(t("toast_eyedrop_team", { h, s: Math.round(p.team_sat_min * 100) }));
      } else {
        p.emissive_enabled = true;
        p.emissive_luma_min = Number(Math.max(0.35, Math.min(0.95, luma * 0.90)).toFixed(2));
        p.emissive_sat_min = Number(Math.max(0.05, Math.min(0.90, s * 0.75)).toFixed(2));
        showToast(t("toast_eyedrop_em", { l: Math.round(p.emissive_luma_min * 100), s: Math.round(p.emissive_sat_min * 100) }));
      }
      markDirty(true);
      history.push(null);
      syncControlsFromProject();
      schedulePreviewBuild("draft");
    },
    onRequestCreatePart: (shapeType) => createNewPart(shapeType),
    onSelectPart: (partId) => {
      state.selectedPartId = partId;
      renderPartsList();
      renderSelectedPartEditor();
      syncLayerXyDragButton();
      syncZRailUI();
    },
    onZoomChanged: (info) => {
      syncInspectorZoomUI(info);
    },
    onPolygonStateChange: (polyState) => {
      syncPolyActionBar(polyState);
    },
    onPartsChanged: (shouldRebuild) => {
      markDirty(true);
      if (!shouldRebuild) {
        history.beginDrag("inspector-part");
        history.push("inspector-part", 500);
      } else {
        history.push("inspector-part", 500);
        history.endDrag("inspector-part");
      }
      renderPartsList();
      renderSelectedPartEditor();
      syncLayerXyDragButton();
      if (shouldRebuild) {
        schedulePreviewBuild("draft");
      }
    }
  });

  if (typeof viewport.setViewInsets === "function") {
    const origSetViewInsets = viewport.setViewInsets.bind(viewport);
    viewport.setViewInsets = ({ left = 0, right = 0 } = {}) => {
      const { left: nextLeft, right: nextRight } = applyZRailInsetToViewInsets(left, right);
      origSetViewInsets({ left: nextLeft, right: nextRight });
      queueMicrotask(() => {
        const wrap = document.getElementById("vp-canvas-wrap");
        if (wrap) {
          wrap.style.setProperty("--vp-inset-left", `${nextLeft}px`);
          wrap.style.setProperty("--vp-inset-right", `${nextRight}px`);
        }
        syncVpPanelOffsetCssVar();
      });
    };
  }
  if (typeof viewport.setZCutaway === "function") {
    const origSetZCutaway = viewport.setZCutaway.bind(viewport);
    viewport.setZCutaway = (z) => {
      origSetZCutaway(z);
      syncZRailUI(viewport.zCutaway, viewport.maxZ, { dragging: state.zRailDragging });
      updateViewportPanelBadges();
    };
  }

  viewport.attachPipElements?.(
    document.getElementById("vp-pip-canvas"),
    document.getElementById("vp-pip-badge"),
    (theme) => t("ground_" + theme)
  );
  viewport.setExportScale?.(
    Number(document.getElementById("p-export_scale")?.value || state.project?.pipeline_preset?.export_scale || 1.0)
  );
  viewport.onCompareAvailabilityChange = (avail) => {
    const b = document.getElementById("btn-vp-compare-ab");
    if (b) b.disabled = !avail;
  };

  atlasInspector = createAtlasInspectorController({
    getViewport: () => viewport,
    getI18n: () => ({ t, getLang }),
    showToast,
    onJumpToSlice: (targetZ) => {
      const maxZ = Math.max(1, Number(viewport?.maxZ) || 1);
      const clampedZ = clampNum(targetZ, 1, maxZ, maxZ);
      state.zRailDragging = false;
      viewport?.setZCutaway?.(clampedZ);
      syncZRailUI(clampedZ, maxZ, { dragging: false });
      desktopUx?.refreshBadges?.();
      updateViewportPanelBadges();
      if (state.stageMode === "4view") {
        setStageMode(isMobileViewport() ? "3d" : "split");
      }
      showToast(t("toast_atlas_jump_z", { z: clampedZ }));
    }
  });

  sliceEditor = createSliceEditorController({
    getState: () => state,
    getViewport: () => viewport,
    getI18n: () => ({ t, getLang }),
    showToast,
    getTopReferenceImage: () => inspector?.views?.top?.baseImg || null,
    fetchRawSliceBundle: async (zIdx) => {
      const fallbackReq = {
        source_path: state.project.source_path || null,
        asset_id: state.project.asset_id,
        pipeline_preset: state.project.pipeline_preset,
        asset_overrides: state.project.asset_overrides,
        quality: state.lastScaleUsed > 0 && state.lastScaleUsed < 0.99 ? "draft" : "bake"
      };
      if (state.sourceMode === "sculta_3d_glb" && state.activeBundleDir) {
        fallbackReq.bundle_dir = state.activeBundleDir;
      }
      const res = await apiJson("/api/raw-slice-bundle", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          build_token: state.lastBuildToken,
          z: Math.max(0, Math.trunc(Number(zIdx) || 0)),
          fallback_build_req: fallbackReq
        })
      });
      if (res?.build_token) state.lastBuildToken = res.build_token;
      if (res?.preflight_sig) state.lastPreflightSig = res.preflight_sig;
      if (res?.patch_status) state.lastPatchStatus = res.patch_status;
      if (res?.z_count) {
        state.lastMainVolumeZ = {
          base_z_start: Number(res.base_z_start) || 0,
          z_count: Number(res.z_count) || 1,
          occupied_min_z: Number(res.occupied_min_z) || 0,
          occupied_max_z: Number(res.occupied_max_z) || 0
        };
      }
      return res;
    },
    resolveSlicePatchOnServer: async (payload) => {
      return apiJson("/api/slice-patch/resolve", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
    },
    commitSlicePatches: (nextPatches, coalesceKey = null) => {
      state.project.asset_overrides.slice_patches = nextPatches ? clone(nextPatches) : null;
      markDirty(true);
      history.push(coalesceKey, 500);
      syncZRailUI();
      schedulePreviewBuild(state.lastScaleUsed > 0 && state.lastScaleUsed < 0.99 ? "draft" : "bake");
    },
    onUndo: () => history.undo(),
    onRedo: () => history.redo()
  });

  bindAllEvents();
  desktopUx = initDesktopUx({
    viewport,
    inspector,
    setStageMode,
    onExitFullStageView: exitFullStageExpand,
    getPresetDefaults: () =>
      state.presetsMap?.[state.project.pipeline_preset?.category] || DEFAULT_PIPELINE_PRESET,
    getProjectState: () => state.project,
    t,
    getLang
  });
  if (typeof MutationObserver === "function") {
    const badgeObs = new MutationObserver(() => updateViewportPanelBadges());
    for (const id of ["btn-vp-panel-shading", "btn-vp-panel-overlays", "vp-dot-shading", "vp-dot-overlays"]) {
      const el = document.getElementById(id);
      if (el) badgeObs.observe(el, { attributes: true, attributeFilter: ["class"] });
    }
  }
  syncInspectorZoomUI();
  syncDesktopFocusUI();
  syncPolyActionBar({ active: false, count: 0, canClose: false });
  syncFullscreenUI();
  initPwaSupport();
  renderFactionTeamChips();
  syncControlsFromProject();
  updateScultaModeUI();
  syncArticulationControlsState();
  syncMobilePartsBadge("1");
  refreshScultaFileSlotLabels();
  setMapMode(state.mapMode || "final");
  syncEtToolUI(state.etTool || "eyedrop_team");
  resetSuggestionUI();
  syncZRailUI();
  updateViewportPanelBadges();
  updateViewportInsets();
  window.addEventListener("voxelstack:telemetry", (ev) => mergeTelemetry(ev.detail));
  renderUnifiedTelemetry();
  studioWorkspaceCtrl = initStudioV153Drawer();
  window.__voxelStudioNav = {
    switchWorkspace: (ws) => studioWorkspaceCtrl?.switchWorkspace?.(ws),
    setTheme: (theme) => desktopUx?.setTheme?.(theme),
    openCommandPalette: (opener) => desktopUx?.openCommandPalette?.(opener),
    getAssets: () =>
      Array.isArray(state.library)
        ? state.library.map((it) => ({
            asset_id: it.asset_id,
            name: it.name,
            name_ar: it.name_ar,
            name_en: it.name_en,
            category: it.category,
            faction: it.faction
          }))
        : [],
    selectAssetById: async (assetId, opts = null) => {
      const found = state.library.find((x) => x.asset_id === assetId);
      if (!found) return false;
      if (!opts?.keepWorkspace && state.activeWorkspace !== "asset") {
        studioWorkspaceCtrl?.switchWorkspace?.("asset");
      }
      await selectAsset(found);
      return true;
    },
    setPresenterMode: setLivePresenterMode,
    setViewMode,
    setPathMode
  };

  // Initialize mobile-first viewport priority on <=1024px without altering >1024px desktop defaults
  const fourviewGrid = document.getElementById("fourview-grid");
  if (fourviewGrid && !fourviewGrid.dataset.mobileView) {
    fourviewGrid.dataset.mobileView = "top";
  }
  document.querySelectorAll("#mobile-view-switcher [data-mobile-view]").forEach((b) => {
    b.classList.toggle("active", b.dataset.mobileView === (fourviewGrid?.dataset.mobileView || "top"));
  });
  if (isMobileViewport()) {
    setStageMode("3d");
    setMobileSheet("none");
  } else {
    state.stageMode = document.getElementById("stage-body")?.dataset.mode || "split";
    const appShell = document.querySelector(".app-shell");
    if (appShell && !appShell.dataset.mobileSheet) appShell.dataset.mobileSheet = "none";
  }

  // Fetch presets & library from FastAPI server
  try {
    const presetResp = await apiJson("/api/presets");
    if (presetResp.presets) state.presetsMap = presetResp.presets;
    state.defaultPresetId = presetResp.default_preset_id ?? null;
    rebuildPresetSelectOptions();
    if (presetResp.quick_splits) state.quickSplitsMap = presetResp.quick_splits;
    if (presetResp.faction_teams && typeof presetResp.faction_teams === "object") {
      const merged = clone(FALLBACK_FACTION_TEAMS);
      for (const [fk, cfg] of Object.entries(presetResp.faction_teams)) {
        const k = String(fk).toLowerCase();
        merged[k] = {
          ...(merged[k] || {}),
          ...cfg,
          color: cfg.color || merged[k]?.color || `hsl(${cfg.team_hue ?? 200}, 82%, 55%)`
        };
      }
      state.factionTeamsMap = merged;
      renderFactionTeamChips();
    }
  } catch (err) {
    console.warn("Failed to load /api/presets, using fallback defaults:", err);
  }

  try {
    state.palettesMap = await fetchPalettesLibrary(apiJson);
    syncPaletteControls(getPaletteCtx());
  } catch (err) {
    console.warn("Failed to load /api/palettes:", err);
  }
  fetchKitbashItems(getKitbashCtx())
    .then(updateKitbashQuickCount)
    .catch(() => {});
  desktopUx?.refreshBadges?.();
  desktopUx?.syncSectionDefaults?.();

  await loadLibrary();

  // Auto-select first asset on startup for instant WYSIWYG delight!
  if (state.library.length > 0) {
    await selectAsset(state.library[0]);
  }
}

function initStudioV153Drawer() {
  const appShell = document.querySelector(".app-shell");
  const toggleBtn = document.getElementById("btn-studio-v153");
  const drawer = document.getElementById("studio-v153-drawer");
  const closeBtn = document.getElementById("btn-studio-v153-close");
  const splitBtn = document.getElementById("btn-v153-split-preview");
  const wsBtns = document.querySelectorAll("#studio-workspace-switcher [data-workspace]");
  if (!drawer || !appShell) return null;

  const VALID_WS = new Set(["asset", "csg", "maps", "export"]);
  let mounted = false;
  let csgApi = null;
  let mapApi = null;
  let exportApi = null;
  let activeWorkspace = "asset";
  let activeTab = "csg";
  let lastModuleWs = "csg";
  let splitPreview = false;

  const panels = {
    csg: document.getElementById("v153-panel-csg"),
    maps: document.getElementById("v153-panel-maps"),
    export: document.getElementById("v153-panel-export")
  };
  const tabBtns = drawer.querySelectorAll("#v153-main-tabs [data-v153-tab]");

  function ensureMounted() {
    if (mounted) return;
    mounted = true;
    const ctx = {
      showToast,
      setActiveVsvoxPath(p) {
        if (!p) return;
        csgApi?.setAssetPath?.(p);
        exportApi?.setAssetPath?.(p);
      },
      setLivePresenterMode,
      switchWorkspace
    };
    csgApi = initCsgRefTab(panels.csg, ctx);
    mapApi = initMapRosterTab(panels.maps, ctx);
    exportApi = initUniversalExportTab(panels.export, ctx);
    applyI18nToContainer(drawer);
  }

  function syncSplitPreviewUI() {
    const allowed = activeWorkspace === "csg" || activeWorkspace === "export";
    const effective = allowed && splitPreview;
    appShell.dataset.splitPreview = effective ? "true" : "false";
    if (splitBtn) {
      splitBtn.hidden = !allowed;
      splitBtn.classList.toggle("active", effective);
      splitBtn.setAttribute("aria-pressed", effective ? "true" : "false");
    }
    if (effective || activeWorkspace === "asset") {
      requestAnimationFrame(() => {
        scheduleCanvasSync();
        pathBViewport?.resize?.();
      });
    }
  }

  function syncMapActive() {
    mapApi?.setActive?.(!drawer.hidden && activeTab === "maps");
  }

  function setOpen(isOpen) {
    switchWorkspace(isOpen ? lastModuleWs : "asset");
    syncMapActive();
  }

  function switchWorkspace(ws) {
    const next = VALID_WS.has(ws) ? ws : "asset";
    activeWorkspace = next;
    state.activeWorkspace = next;
    appShell.dataset.workspace = next;

    const isModule = next !== "asset";
    if (isModule) {
      ensureMounted();
      activeTab = next;
      lastModuleWs = next;
    }

    drawer.hidden = !isModule;
    if (toggleBtn) {
      toggleBtn.setAttribute("aria-expanded", String(isModule));
      toggleBtn.classList.toggle("active", isModule);
    }

    wsBtns.forEach((b) => {
      const active = b.dataset.workspace === next;
      b.classList.toggle("active", active);
      b.setAttribute("aria-selected", String(active));
    });

    tabBtns.forEach((b) => {
      const active = b.dataset.v153Tab === activeTab;
      b.classList.toggle("active", active);
      b.setAttribute("aria-selected", String(active));
    });

    for (const [key, panel] of Object.entries(panels)) {
      if (panel) panel.hidden = key !== activeTab;
    }

    syncMapActive();
    syncSplitPreviewUI();
    renderUnifiedTelemetry();
  }

  wsBtns.forEach((btn) => {
    btn.addEventListener("click", () => switchWorkspace(btn.dataset.workspace || "asset"));
  });

  tabBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      switchWorkspace(btn.dataset.v153Tab || "csg");
      syncMapActive();
    });
  });

  splitBtn?.addEventListener("click", () => {
    splitPreview = !splitPreview;
    syncSplitPreviewUI();
  });

  toggleBtn?.addEventListener("click", () => {
    setOpen(activeWorkspace === "asset");
  });

  closeBtn?.addEventListener("click", () => setOpen(false));

  window.addEventListener("voxelstack:langchange", () => {
    if (mounted) applyI18nToContainer(drawer);
    renderUnifiedTelemetry();
    desktopUx?.syncThemeButton?.();
  });

  switchWorkspace("asset");
  return { switchWorkspace };
}

document.addEventListener("DOMContentLoaded", init);
