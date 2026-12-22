/**
 * VoxelStack Studio Pro v2.7 — Target Footprint Module
 *
 * Standalone ES module managing RTS pixel-footprint presets, custom pixel
 * clamping (16..512), proportional slice count calculation, and DOM sync.
 */

export const FOOTPRINT_PRESETS = [0, 32, 48, 64, 96, 128];

const CUSTOM_MIN_PX = 16;
const CUSTOM_MAX_PX = 512;

let _customRowForced = false;
let _lastSyncedTargetPx = null;

function parseOrigSize(origSize) {
  if (!origSize) return null;
  let origW = 0;
  let origD = 0;
  let origH = 0;
  if (Array.isArray(origSize)) {
    origW = Number(origSize[0] || 0);
    origD = Number(origSize[1] || 0);
    origH = Number(origSize[2] || 0);
  } else if (typeof origSize === "object") {
    origW = Number(origSize.origW ?? origSize.orig_W ?? origSize.W ?? 0);
    origD = Number(origSize.origD ?? origSize.orig_D ?? origSize.D ?? 0);
    origH = Number(origSize.origH ?? origSize.orig_H ?? origSize.H ?? 0);
  }
  if (!Number.isFinite(origW) || !Number.isFinite(origD) || origW <= 0 || origD <= 0) {
    return null;
  }
  return {
    origW: Math.round(origW),
    origD: Math.round(origD),
    origH: Number.isFinite(origH) && origH > 0 ? Math.round(origH) : 0
  };
}

function clampCustomPx(raw) {
  const n = Math.round(Number(raw));
  if (!Number.isFinite(n)) return 64;
  return Math.max(CUSTOM_MIN_PX, Math.min(CUSTOM_MAX_PX, n));
}

/**
 * Compute recommended RTS slice count scaled proportionally to target footprint.
 * Returns null when targetPx <= 0 or origH <= 0.
 */
export function computeProportionalSlices(origW, origD, origH, targetPx, zScale = 1.0) {
  const w = Number(origW || 0);
  const d = Number(origD || 0);
  const h = Number(origH || 0);
  const tp = Number(targetPx || 0);
  if (!Number.isFinite(tp) || tp <= 0 || !Number.isFinite(h) || h <= 0) {
    return null;
  }
  const zs = Number.isFinite(Number(zScale)) && Number(zScale) > 0 ? Number(zScale) : 1.0;
  const fpScale = tp / Math.max(1, w, d);
  const scaledH = h * fpScale * zs;
  return Math.max(12, Math.min(64, Math.round(scaledH / 2.2)));
}

function applyAutoSlicesIfEnabled(preset, origSize, targetPx) {
  if (!preset || preset.target_footprint_auto_slices === false || targetPx <= 0) return;
  const dims = parseOrigSize(origSize);
  if (!dims || dims.origH <= 0) return;
  const nextSlices = computeProportionalSlices(
    dims.origW,
    dims.origD,
    dims.origH,
    targetPx,
    preset.z_scale ?? 1.0
  );
  if (nextSlices !== null) {
    preset.slice_count = nextSlices;
  }
}

/**
 * Bind Target Footprint preset buttons, custom pixel input, and auto-slices toggle.
 * @param {{ getPreset: Function, getOrigSize: Function, onPresetMutated: Function, t?: Function }} ctx
 */
export function initFootprintControls(ctx) {
  const { getPreset, getOrigSize, onPresetMutated } = ctx || {};
  const presetRow = document.getElementById("footprint-presets");
  const customRow = document.getElementById("footprint-custom-row");
  const customInput = document.getElementById("footprint-custom-px");
  const autoCheck = document.getElementById("footprint-auto-slices");

  if (presetRow && presetRow.dataset.fpBound !== "1") {
    presetRow.dataset.fpBound = "1";
    presetRow.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-footprint]");
      if (!btn) return;
      const preset = getPreset?.();
      if (!preset) return;

      const attr = btn.dataset.footprint;
      if (attr === "custom") {
        const curPx = Math.round(Number(preset.target_footprint_px || 0));
        const fallback = curPx >= CUSTOM_MIN_PX ? curPx : (customInput?.value || 64);
        const val = clampCustomPx(fallback);
        _customRowForced = true;
        _lastSyncedTargetPx = val;
        if (customRow) customRow.hidden = false;
        if (customInput) customInput.value = String(val);
        preset.target_footprint_px = val;
        applyAutoSlicesIfEnabled(preset, getOrigSize?.(), val);
        onPresetMutated?.();
        return;
      }

      const val = Math.max(0, Math.round(Number(attr) || 0));
      _customRowForced = false;
      _lastSyncedTargetPx = val;
      if (customRow) customRow.hidden = true;
      preset.target_footprint_px = val;
      if (val > 0) {
        applyAutoSlicesIfEnabled(preset, getOrigSize?.(), val);
      }
      onPresetMutated?.();
    });
  }

  if (customInput && customInput.dataset.fpBound !== "1") {
    customInput.dataset.fpBound = "1";

    customInput.addEventListener("input", () => {
      const raw = Number(customInput.value);
      if (!Number.isFinite(raw) || raw < CUSTOM_MIN_PX || raw > CUSTOM_MAX_PX) return;
      const preset = getPreset?.();
      if (!preset) return;
      const val = Math.round(raw);
      _customRowForced = true;
      _lastSyncedTargetPx = val;
      preset.target_footprint_px = val;
      applyAutoSlicesIfEnabled(preset, getOrigSize?.(), val);
      onPresetMutated?.("footprint-custom");
    });

    customInput.addEventListener("change", () => {
      const preset = getPreset?.();
      if (!preset) return;
      const val = clampCustomPx(customInput.value);
      customInput.value = String(val);
      _customRowForced = true;
      _lastSyncedTargetPx = val;
      preset.target_footprint_px = val;
      applyAutoSlicesIfEnabled(preset, getOrigSize?.(), val);
      onPresetMutated?.();
    });
  }

  if (autoCheck && autoCheck.dataset.fpBound !== "1") {
    autoCheck.dataset.fpBound = "1";
    autoCheck.addEventListener("change", () => {
      const preset = getPreset?.();
      if (!preset) return;
      preset.target_footprint_auto_slices = Boolean(autoCheck.checked);
      const targetPx = Math.max(0, Math.round(Number(preset.target_footprint_px || 0)));
      if (preset.target_footprint_auto_slices && targetPx > 0) {
        applyAutoSlicesIfEnabled(preset, getOrigSize?.(), targetPx);
      }
      onPresetMutated?.();
    });
  }
}

/**
 * Synchronize Target Footprint UI controls and info badge from preset and original dimensions.
 */
export function syncFootprintControls(preset, origSize) {
  const targetPx = Math.max(0, Math.round(Number(preset?.target_footprint_px || 0)));
  const isPresetVal = FOOTPRINT_PRESETS.includes(targetPx);

  if (targetPx === 0 || (_lastSyncedTargetPx !== null && targetPx !== _lastSyncedTargetPx && isPresetVal)) {
    _customRowForced = false;
  }
  _lastSyncedTargetPx = targetPx;

  const isCustom = targetPx > 0 && (!isPresetVal || _customRowForced);

  const presetRow = document.getElementById("footprint-presets");
  if (presetRow) {
    presetRow.querySelectorAll("[data-footprint]").forEach((btn) => {
      const attr = btn.dataset.footprint;
      const active = isCustom
        ? attr === "custom"
        : attr !== "custom" && Number(attr) === targetPx;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-pressed", active ? "true" : "false");
    });
  }

  const customRow = document.getElementById("footprint-custom-row");
  if (customRow) {
    customRow.hidden = !isCustom;
  }

  const customInput = document.getElementById("footprint-custom-px");
  if (customInput && targetPx > 0 && document.activeElement !== customInput) {
    customInput.value = String(clampCustomPx(targetPx));
  }

  const autoCheck = document.getElementById("footprint-auto-slices");
  if (autoCheck) {
    autoCheck.checked = preset?.target_footprint_auto_slices !== false;
  }

  const badge = document.getElementById("footprint-info-badge");
  if (badge) {
    const dims = parseOrigSize(origSize);
    if (dims) {
      if (targetPx > 0) {
        const fpScale = targetPx / Math.max(1, dims.origW, dims.origD);
        const outW = Math.max(2, Math.round(dims.origW * fpScale));
        const outD = Math.max(2, Math.round(dims.origD * fpScale));
        badge.textContent = `${dims.origW}×${dims.origD} → ${outW}×${outD}px`;
      } else {
        badge.textContent = `${dims.origW}×${dims.origD}px`;
      }
    } else {
      badge.textContent = targetPx > 0 ? `${targetPx}px` : "—";
    }
  }
}
