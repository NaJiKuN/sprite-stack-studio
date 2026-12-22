/**
 * VoxelStack Studio Pro v3.1 — Live Atlas Sheet Inspector (C · N · E · T)
 *
 * Zero-network-request inspector reading already-decoded atlas Images/Canvases
 * from viewport.getAtlasInspectorData(), visualizing cell grid boundaries,
 * padding gutters, slice/frame labels, grid packing waste %, and jumping
 * directly to the clicked slice on Z-Stack Rail.
 */

function resolveAtlasCellGeometry(imgW, imgH, cols, rows, sw, sh, pad) {
  const safeCols = Math.max(1, cols || 1);
  const safeRows = Math.max(1, rows || 1);
  const p = Math.max(0, pad || 0);

  let originX = 0;
  let strideX = sw;
  if (p > 0) {
    if (imgW === safeCols * (sw + 2 * p)) {
      originX = p;
      strideX = sw + 2 * p;
    } else if (imgW === safeCols * sw + (safeCols + 1) * p) {
      originX = p;
      strideX = sw + p;
    } else if (imgW === safeCols * sw + Math.max(0, safeCols - 1) * p) {
      originX = 0;
      strideX = sw + p;
    } else if (safeCols > 1) {
      strideX = Math.floor((imgW - sw) / (safeCols - 1));
      originX = 0;
    } else {
      originX = Math.floor((imgW - sw) / 2);
      strideX = sw;
    }
  }

  let originY = 0;
  let strideY = sh;
  if (p > 0) {
    if (imgH === safeRows * (sh + 2 * p)) {
      originY = p;
      strideY = sh + 2 * p;
    } else if (imgH === safeRows * sh + (safeRows + 1) * p) {
      originY = p;
      strideY = sh + p;
    } else if (imgH === safeRows * sh + Math.max(0, safeRows - 1) * p) {
      originY = 0;
      strideY = sh + p;
    } else if (safeRows > 1) {
      strideY = Math.floor((imgH - sh) / (safeRows - 1));
      originY = 0;
    } else {
      originY = Math.floor((imgH - sh) / 2);
      strideY = sh;
    }
  }

  return { originX, originY, strideX, strideY };
}

function resolvePartMapImage(part, mapKey) {
  if (!part) return null;
  if (part.images && part.images[mapKey]) return part.images[mapKey];
  if (part.maps && part.maps[mapKey]) return part.maps[mapKey];
  if (part[mapKey]) return part[mapKey];
  const imgProp = `${mapKey}Img`;
  if (part[imgProp]) return part[imgProp];
  if (mapKey === "team") {
    return part.images?.team_mask || part.maps?.team_mask || part.team_mask || part.teamImg || null;
  }
  return null;
}

function getImageDims(img) {
  if (!img) return { w: 0, h: 0 };
  const w = Number(img.naturalWidth || img.videoWidth || img.width || 0);
  const h = Number(img.naturalHeight || img.videoHeight || img.height || 0);
  return { w: Number.isFinite(w) ? w : 0, h: Number.isFinite(h) ? h : 0 };
}

export function createAtlasInspectorController({
  getViewport,
  getI18n,
  onJumpToSlice,
  showToast
} = {}) {
  const modal = document.getElementById("atlas-inspector-modal");
  const closeBtn = document.getElementById("btn-atlas-modal-x");
  const partSelect = document.getElementById("atlas-part-select");
  const mapTabs = document.getElementById("atlas-map-tabs");
  const zoomGroup = document.getElementById("atlas-zoom-group");
  const showGridChk = document.getElementById("atlas-show-grid");
  const showPadChk = document.getElementById("atlas-show-pad");
  const showNumsChk = document.getElementById("atlas-show-nums");
  const stageEl = document.getElementById("atlas-canvas-stage");
  const canvasEl = document.getElementById("atlas-inspector-canvas");

  const statDims = document.getElementById("atlas-stat-dims");
  const statGrid = document.getElementById("atlas-stat-grid");
  const statPad = document.getElementById("atlas-stat-pad");
  const statWasteWrap = document.getElementById("atlas-stat-waste-wrap");
  const statWaste = document.getElementById("atlas-stat-waste");
  const statVram = document.getElementById("atlas-stat-vram");

  let selectedPartId = null;
  let currentMap = "color";
  let currentZoom = "fit";
  let lastSnapshot = null;
  let lastRenderMeta = null;

  function tr(key, vars) {
    const i18n = typeof getI18n === "function" ? getI18n() : getI18n;
    const fn = typeof i18n === "function" ? i18n : i18n?.t;
    return typeof fn === "function" ? fn(key, vars) : key;
  }

  function isOpen() {
    return Boolean(modal?.classList.contains("open"));
  }

  function syncControlStates() {
    if (mapTabs) {
      mapTabs.querySelectorAll("[data-atlas-map]").forEach((btn) => {
        const active = btn.dataset.atlasMap === currentMap;
        btn.classList.toggle("active", active);
        btn.setAttribute("aria-selected", active ? "true" : "false");
      });
    }
    if (zoomGroup) {
      zoomGroup.querySelectorAll("[data-atlas-zoom]").forEach((btn) => {
        const active = btn.dataset.atlasZoom === currentZoom;
        btn.classList.toggle("active", active);
        btn.setAttribute("aria-pressed", active ? "true" : "false");
      });
    }
  }

  function populatePartSelect(parts) {
    if (!partSelect) return;
    partSelect.innerHTML = "";
    parts.forEach((part, idx) => {
      const opt = document.createElement("option");
      const val = String(part.id || idx);
      opt.value = val;
      opt.textContent = String(part.name || part.id || `Part ${idx + 1}`);
      partSelect.appendChild(opt);
    });
    const hasMatch = selectedPartId && parts.some((p, idx) => String(p.id || idx) === selectedPartId);
    if (!hasMatch) {
      selectedPartId = parts.length > 0 ? String(parts[0].id || 0) : null;
    }
    if (selectedPartId !== null) {
      partSelect.value = selectedPartId;
    }
  }

  function getSelectedPart() {
    const parts = lastSnapshot?.parts;
    if (!Array.isArray(parts) || parts.length === 0) return null;
    const idx = parts.findIndex((p, i) => String(p.id || i) === selectedPartId);
    return idx >= 0 ? parts[idx] : parts[0];
  }

  function render() {
    if (!lastSnapshot || !canvasEl) return;
    const part = getSelectedPart();
    if (!part) return;

    const cols = Math.max(1, Number(part.grid_cols) || 1);
    const sliceCount = Math.max(0, Number(part.slice_count) || 0);
    const rows = Math.max(1, Number(part.grid_rows) || Math.ceil(Math.max(1, sliceCount) / cols));
    const pad = Math.max(0, Number(part.cell_padding) || 0);
    const sliceW = Math.max(1, Number(part.slice_w) || 1);
    const sliceH = Math.max(1, Number(part.slice_h) || 1);

    const activeImg = resolvePartMapImage(part, currentMap);
    const fallbackImg = activeImg || resolvePartMapImage(part, "color") || resolvePartMapImage(part, "normal");
    const activeDims = getImageDims(activeImg);
    const fallbackDims = getImageDims(fallbackImg);

    const imgW = activeDims.w > 0
      ? activeDims.w
      : (fallbackDims.w > 0 ? fallbackDims.w : cols * sliceW + Math.max(0, cols - 1) * pad);
    const imgH = activeDims.h > 0
      ? activeDims.h
      : (fallbackDims.h > 0 ? fallbackDims.h : rows * sliceH + Math.max(0, rows - 1) * pad);

    const totalCells = cols * rows;
    const usedCells = Math.max(0, Math.min(totalCells, sliceCount));
    const emptyCells = Math.max(0, totalCells - usedCells);
    const wastePct = totalCells > 0 ? Math.round((emptyCells / totalCells) * 100) : 0;
    const vramMb = ((imgW * imgH * 4) / (1024 * 1024)).toFixed(2);

    if (statDims) statDims.textContent = `${imgW}×${imgH}`;
    if (statGrid) statGrid.textContent = `${cols}×${rows} (${usedCells}/${totalCells})`;
    if (statPad) statPad.textContent = `${pad}px`;
    if (statWaste) statWaste.textContent = `${wastePct}% (${emptyCells})`;
    if (statWasteWrap) statWasteWrap.classList.toggle("is-high-waste", wastePct > 25);
    if (statVram) statVram.textContent = `${vramMb} MB`;

    let scale = 1;
    if (currentZoom === "fit") {
      const stageW = Math.max(160, (stageEl?.clientWidth || 720) - 24);
      const stageH = Math.max(140, (stageEl?.clientHeight || 420) - 24);
      const rawFit = Math.min(stageW / Math.max(1, imgW), stageH / Math.max(1, imgH));
      scale = Math.max(0.25, Math.min(8, rawFit));
    } else {
      scale = Math.max(1, Math.min(8, Number(currentZoom) || 1));
    }

    const cw = Math.max(1, Math.round(imgW * scale));
    const ch = Math.max(1, Math.round(imgH * scale));
    canvasEl.width = cw;
    canvasEl.height = ch;
    canvasEl.style.width = `${cw}px`;
    canvasEl.style.height = `${ch}px`;

    const ctx = canvasEl.getContext("2d");
    if (!ctx) return;

    ctx.imageSmoothingEnabled = false;
    ctx.clearRect(0, 0, cw, ch);

    if (activeImg && activeDims.w > 0 && activeDims.h > 0) {
      ctx.drawImage(activeImg, 0, 0, cw, ch);
    } else {
      ctx.fillStyle = "rgba(255, 255, 255, 0.04)";
      ctx.fillRect(0, 0, cw, ch);
    }

    const showGrid = showGridChk ? showGridChk.checked : true;
    const showPad = showPadChk ? showPadChk.checked : true;
    const showNums = showNumsChk ? showNumsChk.checked : true;

    const geom = (part.geom && Number.isFinite(part.geom.strideX) && Number.isFinite(part.geom.strideY))
      ? part.geom
      : resolveAtlasCellGeometry(imgW, imgH, cols, rows, sliceW, sliceH, pad);
    const slotW = imgW / cols;
    const slotH = imgH / rows;
    const cellPxW = slotW * scale;
    const cellPxH = slotH * scale;

    if (showGrid) {
      ctx.save();
      ctx.strokeStyle = "rgba(255, 255, 255, 0.22)";
      ctx.lineWidth = 1;
      for (let r = 0; r < rows; r++) {
        for (let c = 0; c < cols; c++) {
          const x = Math.round(c * cellPxW) + 0.5;
          const y = Math.round(r * cellPxH) + 0.5;
          const w = Math.max(1, Math.round((c + 1) * cellPxW) - Math.round(c * cellPxW));
          const h = Math.max(1, Math.round((r + 1) * cellPxH) - Math.round(r * cellPxH));
          ctx.strokeRect(x, y, w, h);
        }
      }
      ctx.restore();
    }

    if (showPad && pad > 0) {
      ctx.save();
      ctx.strokeStyle = "rgba(56, 178, 172, 0.45)";
      ctx.lineWidth = 1;
      for (let idx = 0; idx < usedCells; idx++) {
        const c = idx % cols;
        const r = Math.floor(idx / cols);
        const ix = Math.round((geom.originX + c * geom.strideX) * scale) + 0.5;
        const iy = Math.round((geom.originY + r * geom.strideY) * scale) + 0.5;
        const iw = Math.max(1, Math.round(sliceW * scale));
        const ih = Math.max(1, Math.round(sliceH * scale));
        ctx.strokeRect(ix, iy, iw, ih);
      }
      ctx.restore();
    }

    if (showNums && cellPxW >= 18 && cellPxH >= 13) {
      const frameCount = Math.max(1, Number(part.frame_count) || 1);
      const spf = Math.max(1, Number(part.slices_per_frame) || sliceCount || 1);
      const zOff = Math.round(Number(part.z_offset) || 0);
      const fontSize = Math.max(8, Math.min(12, Math.floor(Math.min(cellPxW * 0.24, cellPxH * 0.26))));

      ctx.save();
      ctx.font = `600 ${fontSize}px ui-monospace, SFMono-Regular, Menlo, monospace`;
      ctx.direction = "ltr";
      ctx.textBaseline = "top";
      ctx.textAlign = "left";

      for (let idx = 0; idx < usedCells; idx++) {
        const c = idx % cols;
        const r = Math.floor(idx / cols);
        const zSlice = zOff + (idx % spf) + 1;
        const label = frameCount <= 1
          ? `#${zSlice}`
          : `F${Math.floor(idx / spf) + 1}·Z${zSlice}`;

        const tx = Math.round(c * cellPxW) + 3;
        const ty = Math.round(r * cellPxH) + 3;
        const tw = Math.ceil(ctx.measureText(label).width);
        if (tw + 4 <= cellPxW) {
          ctx.fillStyle = "rgba(12, 12, 15, 0.72)";
          ctx.fillRect(tx - 1, ty - 1, tw + 3, fontSize + 3);
          ctx.fillStyle = "rgba(244, 244, 246, 0.92)";
          ctx.fillText(label, tx, ty);
        }
      }
      ctx.restore();
    }

    lastRenderMeta = {
      part,
      cols,
      rows,
      imgW,
      imgH,
      scale,
      maxZ: Math.max(1, Number(lastSnapshot.maxZ) || 1)
    };
  }

  function handleWindowResize() {
    if (isOpen() && currentZoom === "fit") {
      render();
    }
  }

  function handleKeyDown(e) {
    if (e.key === "Escape" && isOpen()) {
      e.preventDefault();
      e.stopPropagation();
      close();
    }
  }

  function open(preferredPartId = null) {
    const vp = getViewport?.();
    const data = vp?.getAtlasInspectorData?.();
    if (!data || !Array.isArray(data.parts) || data.parts.length === 0) {
      showToast?.(tr("atlas_no_data"), "warn");
      return false;
    }

    lastSnapshot = data;
    if (preferredPartId) {
      selectedPartId = String(preferredPartId);
    }
    populatePartSelect(data.parts);
    syncControlStates();

    if (modal) {
      modal.classList.add("open");
      modal.setAttribute("aria-hidden", "false");
    }

    render();
    requestAnimationFrame(() => render());
    return true;
  }

  function close() {
    if (!modal) return;
    modal.classList.remove("open");
    modal.setAttribute("aria-hidden", "true");
  }

  // Event wiring
  closeBtn?.addEventListener("click", close);
  modal?.addEventListener("click", (e) => {
    if (e.target === modal) close();
  });
  document.addEventListener("keydown", handleKeyDown, true);
  window.addEventListener("resize", handleWindowResize);

  partSelect?.addEventListener("change", () => {
    selectedPartId = partSelect.value;
    render();
  });

  mapTabs?.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-atlas-map]");
    if (!btn) return;
    const next = btn.dataset.atlasMap || "color";
    if (currentMap === next) return;
    currentMap = next;
    syncControlStates();
    render();
  });

  zoomGroup?.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-atlas-zoom]");
    if (!btn) return;
    const next = btn.dataset.atlasZoom || "fit";
    if (currentZoom === next) return;
    currentZoom = next;
    syncControlStates();
    render();
  });

  showGridChk?.addEventListener("change", render);
  showPadChk?.addEventListener("change", render);
  showNumsChk?.addEventListener("change", render);

  canvasEl?.addEventListener("click", (e) => {
    if (!lastRenderMeta) return;
    const { part, cols, rows, imgW, imgH, maxZ } = lastRenderMeta;
    const rect = canvasEl.getBoundingClientRect();
    if (!rect || rect.width <= 0 || rect.height <= 0) return;

    const atlasX = ((e.clientX - rect.left) / rect.width) * imgW;
    const atlasY = ((e.clientY - rect.top) / rect.height) * imgH;
    if (atlasX < 0 || atlasY < 0 || atlasX >= imgW || atlasY >= imgH) return;

    const col = Math.max(0, Math.min(cols - 1, Math.floor(atlasX / (imgW / cols))));
    const row = Math.max(0, Math.min(rows - 1, Math.floor(atlasY / (imgH / rows))));
    const idx = row * cols + col;
    const sliceCount = Math.max(0, Number(part.slice_count) || 0);
    if (idx < 0 || idx >= sliceCount) return;

    const spf = Math.max(1, Number(part.slices_per_frame) || sliceCount || 1);
    const targetZ = Math.max(1, Math.min(maxZ, Math.round(Number(part.z_offset) || 0) + (idx % spf) + 1));
    close();
    onJumpToSlice?.(targetZ, part);
  });

  return {
    open,
    close,
    isOpen,
    render
  };
}
