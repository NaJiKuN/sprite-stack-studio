/**
 * VoxelStack Studio Pro v2.7 — Oklab Palette Lock Module
 *
 * Standalone ES module managing built-in & custom RTS palettes,
 * Oklab K-Means++ palette extraction, hex swatch parsing/editing,
 * and live synchronization with SpriteStackViewport's 32x32x32 Oklab 3D-LUT.
 */

const HEX_TOKEN_RE = /^#?([0-9a-fA-F]{6}|[0-9a-fA-F]{3})$/;

/**
 * Parse comma/space/newline-separated hex color text into normalized #rrggbb array (max 64).
 * @param {string|string[]} text
 * @returns {string[]}
 */
export function parseHexColorsText(text) {
  const tokens = Array.isArray(text)
    ? text.map((x) => String(x || "").trim()).filter(Boolean)
    : String(text || "").split(/[\s,;|\[\]"']+/).filter(Boolean);
  const seen = new Set();
  const out = [];
  for (const tok of tokens) {
    const m = HEX_TOKEN_RE.exec(tok);
    if (!m) continue;
    let hex = m[1];
    if (hex.length === 3) {
      hex = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
    }
    const norm = `#${hex.toLowerCase()}`;
    if (!seen.has(norm)) {
      seen.add(norm);
      out.push(norm);
      if (out.length >= 64) break;
    }
  }
  return out;
}

function indexPalettesList(palettes) {
  const map = {};
  if (Array.isArray(palettes)) {
    for (const p of palettes) {
      if (p && p.id) map[String(p.id)] = p;
    }
  } else if (palettes && typeof palettes === "object") {
    for (const [k, p] of Object.entries(palettes)) {
      if (p && typeof p === "object") {
        const id = String(p.id || k);
        map[id] = { ...p, id };
      }
    }
  }
  return map;
}

async function requestJson(apiJson, url, opts) {
  if (typeof apiJson === "function") return apiJson(url, opts);
  const res = await fetch(url, opts);
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body?.detail || `HTTP ${res.status}`);
  return body;
}

/**
 * Fetch built-in and custom palettes from GET /api/palettes and return an indexed map.
 */
export async function fetchPalettesLibrary(apiJson) {
  const res = await requestJson(apiJson, "/api/palettes");
  return indexPalettesList(res?.palettes);
}

function resolveActivePaletteColors(preset, palettesMap) {
  const customColors = parseHexColorsText(preset?.palette_lock_colors || []);
  if (customColors.length >= 2) return customColors;
  const pid = String(preset?.palette_lock_id || "steel_command");
  const entry = palettesMap?.[pid] || Object.values(palettesMap || {})[0];
  return parseHexColorsText(entry?.colors || []);
}

function renderSwatches(container, colors) {
  if (!container) return;
  container.innerHTML = "";
  for (const hex of colors) {
    const chip = document.createElement("span");
    chip.className = "palette-swatch";
    chip.style.backgroundColor = hex;
    chip.title = hex;
    container.appendChild(chip);
  }
}

/**
 * Bind Palette Lock controls inside #tab-lighting.
 * @param {object} ctx
 */
export function initPaletteControls(ctx) {
  const {
    getPreset,
    getProject,
    getBundleDir,
    getPalettesMap,
    setPalettesMap,
    hasAsset,
    onPresetMutated,
    apiJson,
    showToast,
    t
  } = ctx || {};

  const enabledChk = document.getElementById("palette-lock-enabled");
  const selectEl = document.getElementById("palette-select");
  const delBtn = document.getElementById("btn-palette-delete");
  const hexArea = document.getElementById("palette-custom-hex");
  const nameInp = document.getElementById("palette-custom-name");
  const applyHexBtn = document.getElementById("btn-palette-apply-hex");
  const saveBtn = document.getElementById("btn-palette-save");
  const extractBtns = [16, 24, 32]
    .map((k) => document.getElementById(`btn-palette-extract-${k}`))
    .filter(Boolean);

  if (enabledChk && enabledChk.dataset.plBound !== "1") {
    enabledChk.dataset.plBound = "1";
    enabledChk.addEventListener("change", () => {
      const preset = getPreset?.();
      if (!preset) return;
      preset.palette_lock_enabled = Boolean(enabledChk.checked);
      onPresetMutated?.();
    });
  }

  if (selectEl && selectEl.dataset.plBound !== "1") {
    selectEl.dataset.plBound = "1";
    selectEl.addEventListener("change", () => {
      const preset = getPreset?.();
      if (!preset) return;
      preset.palette_lock_id = selectEl.value || "steel_command";
      preset.palette_lock_colors = [];
      onPresetMutated?.();
    });
  }

  if (delBtn && delBtn.dataset.plBound !== "1") {
    delBtn.dataset.plBound = "1";
    delBtn.addEventListener("click", async () => {
      const preset = getPreset?.();
      const palettesMap = getPalettesMap?.() || {};
      const curId = String(preset?.palette_lock_id || "");
      const pal = palettesMap[curId];
      if (!pal || !pal.is_custom) return;

      const ok = typeof window !== "undefined" && typeof window.confirm === "function"
        ? window.confirm(t("confirm_delete_palette"))
        : true;
      if (!ok) return;

      delBtn.disabled = true;
      try {
        const res = await requestJson(apiJson, `/api/palettes/custom/${encodeURIComponent(curId)}`, {
          method: "DELETE"
        });
        setPalettesMap?.(indexPalettesList(res?.palettes));
        if (preset) {
          preset.palette_lock_id = "steel_command";
          preset.palette_lock_colors = [];
        }
        showToast?.(t("toast_palette_deleted"));
        if (preset?.palette_lock_enabled) {
          onPresetMutated?.();
        } else {
          syncPaletteControls(ctx);
        }
      } catch (err) {
        showToast?.(t("toast_error", { msg: err.message }), "error");
      } finally {
        delBtn.disabled = false;
      }
    });
  }

  for (const btn of extractBtns) {
    if (btn.dataset.plBound === "1") continue;
    btn.dataset.plBound = "1";
    btn.addEventListener("click", async () => {
      if (hasAsset && !hasAsset()) {
        showToast?.(t("no_asset"), "warn");
        return;
      }
      const preset = getPreset?.();
      const proj = getProject?.();
      if (!preset || !proj) return;
      const k = Math.max(2, Math.min(64, parseInt(btn.dataset.extractK || "16", 10) || 16));

      extractBtns.forEach((b) => { b.disabled = true; });
      try {
        const payload = {
          asset_id: proj.asset_id || "",
          source_path: proj.source_path || null,
          bundle_dir: getBundleDir?.() || null,
          pipeline_preset: preset,
          asset_overrides: proj.asset_overrides,
          num_colors: k
        };
        const res = await requestJson(apiJson, "/api/palettes/extract", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload)
        });
        const colors = parseHexColorsText(res?.colors || []);
        if (colors.length < 2) {
          showToast?.(t("palette_err_hex"), "warn");
          return;
        }
        preset.palette_lock_colors = colors;
        preset.palette_lock_enabled = true;
        if (hexArea) hexArea.value = colors.join(", ");
        showToast?.(t("toast_palette_extracted", { count: colors.length }));
        onPresetMutated?.();
      } catch (err) {
        showToast?.(t("toast_error", { msg: err.message }), "error");
      } finally {
        extractBtns.forEach((b) => { b.disabled = false; });
      }
    });
  }

  if (applyHexBtn && applyHexBtn.dataset.plBound !== "1") {
    applyHexBtn.dataset.plBound = "1";
    applyHexBtn.addEventListener("click", () => {
      const preset = getPreset?.();
      if (!preset) return;
      const colors = parseHexColorsText(hexArea?.value || "");
      if (colors.length < 2) {
        showToast?.(t("palette_err_hex"), "warn");
        return;
      }
      preset.palette_lock_colors = colors;
      preset.palette_lock_enabled = true;
      showToast?.(t("toast_palette_applied", { count: colors.length }));
      onPresetMutated?.();
    });
  }

  if (saveBtn && saveBtn.dataset.plBound !== "1") {
    saveBtn.dataset.plBound = "1";
    saveBtn.addEventListener("click", async () => {
      const preset = getPreset?.();
      if (!preset) return;
      const name = String(nameInp?.value || "").trim();
      if (!name) {
        showToast?.(t("palette_err_name"), "warn");
        return;
      }
      const typedColors = parseHexColorsText(hexArea?.value || "");
      const colors = typedColors.length >= 2
        ? typedColors
        : resolveActivePaletteColors(preset, getPalettesMap?.() || {});
      if (colors.length < 2) {
        showToast?.(t("palette_err_hex"), "warn");
        return;
      }
      saveBtn.disabled = true;
      try {
        const res = await requestJson(apiJson, "/api/palettes/custom", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ name, colors })
        });
        setPalettesMap?.(indexPalettesList(res?.palettes));
        if (res?.palette?.id) {
          preset.palette_lock_id = String(res.palette.id);
        }
        preset.palette_lock_colors = [];
        preset.palette_lock_enabled = true;
        if (nameInp) nameInp.value = "";
        showToast?.(t("toast_palette_saved", { name }));
        onPresetMutated?.();
      } catch (err) {
        showToast?.(t("toast_error", { msg: err.message }), "error");
      } finally {
        saveBtn.disabled = false;
      }
    });
  }
}

/**
 * Sync Palette Lock UI controls, swatches, and live viewport 32x32x32 Oklab 3D-LUT.
 * @param {object} ctx
 */
export function syncPaletteControls(ctx) {
  const { getPreset, getPalettesMap, getViewport, getLang, t } = ctx || {};
  const preset = getPreset?.() || {};
  const palettesMap = getPalettesMap?.() || {};
  const lang = getLang?.() || "ar";
  const tr = t || ((k) => k);

  const enabled = Boolean(preset.palette_lock_enabled);
  const paletteId = String(preset.palette_lock_id || "steel_command");
  const activeColors = resolveActivePaletteColors(preset, palettesMap);

  const enabledChk = document.getElementById("palette-lock-enabled");
  if (enabledChk) enabledChk.checked = enabled;

  const bodyEl = document.getElementById("palette-lock-body");
  if (bodyEl) bodyEl.classList.toggle("is-disabled", !enabled);

  const selectEl = document.getElementById("palette-select");
  if (selectEl) {
    selectEl.innerHTML = "";
    const all = Object.values(palettesMap);
    const builtins = all.filter((p) => p && !p.is_custom);
    const customs = all.filter((p) => p && p.is_custom);

    const appendGroup = (label, list) => {
      if (list.length === 0) return;
      const og = document.createElement("optgroup");
      og.label = label;
      for (const p of list) {
        const opt = document.createElement("option");
        opt.value = p.id;
        const lbl = lang === "en" ? (p.label_en || p.name || p.id) : (p.label_ar || p.name || p.id);
        const cnt = Array.isArray(p.colors) ? p.colors.length : 0;
        opt.textContent = (cnt > 0 && !/\(\d+\)\s*$/.test(lbl)) ? `${lbl} (${cnt})` : lbl;
        og.appendChild(opt);
      }
      selectEl.appendChild(og);
    };

    appendGroup(tr("palette_group_builtin"), builtins);
    appendGroup(tr("palette_group_custom"), customs);

    if (palettesMap[paletteId]) {
      selectEl.value = paletteId;
    } else if (selectEl.options.length > 0) {
      selectEl.selectedIndex = 0;
    }
  }

  const delBtn = document.getElementById("btn-palette-delete");
  const selectedPal = palettesMap[paletteId];
  if (delBtn) {
    delBtn.hidden = !(selectedPal && selectedPal.is_custom);
  }

  renderSwatches(document.getElementById("palette-swatches"), activeColors);

  const hexArea = document.getElementById("palette-custom-hex");
  if (hexArea && document.activeElement !== hexArea) {
    hexArea.value = activeColors.join(", ");
  }

  const vp = getViewport?.();
  vp?.setPaletteLock?.({
    enabled,
    paletteId,
    colors: activeColors
  });
}
