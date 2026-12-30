/**
 * VoxelStack Studio v1.0 — Bucketed Fixed-Tile Slabs 2048² LRU Atlas & Two-Stage Frustum Culler
 *
 * Implements Gate 1.1, Phase 1.3 & Modification 7 of the frozen contract (v1.0-rc2):
 * - 2048×2048 pages subdivided into 16 Super-Blocks of 512×512.
 * - Fixed tile tiers: 64 / 96 / 128 / 192 / 256 px (including 1px transparent gutter)
 *   providing strictly O(1) allocation, O(1) LRU eviction, and 0% fragmentation.
 * - View-Relative cache keys `(assetId, partId, quantize(θ_rel), quantize(E))` =>
 *   0% atlas invalidation on camera rotation!
 * - Mandatory Two-Stage Frustum Culling (Bounding Sphere -> Cell Screen AABB) before
 *   any LRU lookup, preventing Atlas Thrashing.
 * - Strict per-frame bake budget (`1.5 ms` or `4..8` cells/frame) with live Ray-March fallback.
 */

export const ATLAS_PAGE_SIZE = 2048;
export const SUPER_BLOCK_SIZE = 512;
export const SUPER_BLOCKS_PER_AXIS = ATLAS_PAGE_SIZE / SUPER_BLOCK_SIZE; // 4
export const SUPER_BLOCKS_PER_PAGE = SUPER_BLOCKS_PER_AXIS * SUPER_BLOCKS_PER_AXIS; // 16
export const TILE_GUTTER_PX = 1;

export const SLAB_TIERS = Object.freeze([32, 64, 96, 128, 192, 256]);

/**
 * Select the smallest fixed-tile slab tier that fits `(cellW + gutter, cellH + gutter)`.
 * @param {number} cellW
 * @param {number} cellH
 * @returns {number}
 */
export function selectSlabTier(cellW, cellH) {
  const need = Math.max(Math.ceil(cellW), Math.ceil(cellH)) + TILE_GUTTER_PX * 2;
  for (let i = 0; i < SLAB_TIERS.length; i++) {
    if (need <= SLAB_TIERS[i]) return SLAB_TIERS[i];
  }
  return SLAB_TIERS[SLAB_TIERS.length - 1];
}

/**
 * Quantize a relative yaw angle in radians into `[0..facingCount-1]` and return snapped yaw rad.
 */
export function quantizeFacingRad(relYawRad, facingCount = 48) {
  const n = Math.max(1, Math.round(facingCount));
  const tau = Math.PI * 2;
  let wrapped = relYawRad % tau;
  if (wrapped < 0) wrapped += tau;
  const idx = Math.round((wrapped / tau) * n) % n;
  const snappedRad = (idx / n) * tau;
  return { idx, snappedRad, stepRad: tau / n };
}

/**
 * Compute adaptive facing count from part bounding pixel radius (Phase 1.3):
 * `N = clamp(ceil(2π * R_px / 1.5), 32, 384)` or explicit tier (`48` moving / `384` static).
 */
export function resolveFacingCount(partRadiusPx, isStaticBuilding = false, adaptive = false, isAnimated = false) {
  if (isAnimated && !isStaticBuilding) {
    return partRadiusPx <= 14.0 ? 16 : 24;
  }
  if (!adaptive) return isStaticBuilding ? 384 : 48;
  const raw = Math.ceil((Math.PI * 2 * Math.max(4, partRadiusPx)) / 1.5);
  return Math.max(32, Math.min(384, raw));
}

/**
 * Mandatory Two-Stage Frustum Culling (Bounding Sphere -> Screen Cell AABB) for ortho camera.
 * Supports optional sunward culling expansion for the Shadow Pass (Gate 3.3).
 *
 * @param {object} params
 * @returns {{ visible: boolean, stageCulled: 0|1|2, screenX: number, screenY: number }}
 */
export function cullPartTwoStage({
  worldX,
  worldY,
  worldZ,
  boundingRadius,
  cellHalfW,
  cellHalfH,
  camCenterX,
  camCenterY,
  camYawRad,
  camElevRad,
  viewHalfW,
  viewHalfH,
  expandLeft = 0,
  expandRight = 0,
  expandTop = 0,
  expandBottom = 0,
}) {
  const dx = worldX - camCenterX;
  const dy = worldY - camCenterY;
  const cosY = Math.cos(camYawRad);
  const sinY = Math.sin(camYawRad);
  const sinE = Math.sin(camElevRad);
  const cosE = Math.cos(camElevRad);

  // Camera-space orthographic projection (art-pixels, Y-down canvas convention)
  const rx = dx * cosY - dy * sinY;
  const ry = dx * sinY + dy * cosY;
  const sx = rx;
  const sy = ry * sinE - worldZ * cosE;

  const minX = -viewHalfW - expandLeft;
  const maxX = viewHalfW + expandRight;
  const minY = -viewHalfH - expandTop;
  const maxY = viewHalfH + expandBottom;

  // Stage 1: Bounding Sphere quick reject
  const r = Math.max(1, boundingRadius);
  if (sx + r < minX || sx - r > maxX || sy + r < minY || sy - r > maxY) {
    return { visible: false, stageCulled: 1, screenX: sx, screenY: sy };
  }

  // Stage 2: Exact Screen Cell AABB reject
  const hw = Math.max(1, cellHalfW);
  const hh = Math.max(1, cellHalfH);
  if (sx + hw < minX || sx - hw > maxX || sy + hh < minY || sy - hh > maxY) {
    return { visible: false, stageCulled: 2, screenX: sx, screenY: sy };
  }

  return { visible: true, stageCulled: 0, screenX: sx, screenY: sy };
}

/**
 * Doubly-linked LRU Bucketed Fixed-Tile Slab Manager over `2048×2048` pages.
 * Pure JS state machine (zero DOM requirement; optional WebGL2 page textures attached via callbacks).
 */
export class BucketedAtlasLRU {
  constructor({
    maxPages = 4,
    maxBakeCellsPerFrame = 8,
    maxBakeMsPerFrame = 1.5,
    onCreatePage = null,
    onDestroyPage = null,
  } = {}) {
    this.maxPages = Math.max(1, maxPages | 0);
    this.maxBakeCellsPerFrame = Math.max(1, maxBakeCellsPerFrame | 0);
    this.maxBakeMsPerFrame = Math.max(0.1, Number(maxBakeMsPerFrame) || 1.5);
    this._onCreatePage = onCreatePage;
    this._onDestroyPage = onDestroyPage;

    /** @type {Array<{ id: number, gpuHandle: any, superBlocks: Array<{ tier: number, freeSlots: number[] }> }>} */
    this.pages = [];

    /** @type {Map<string, object>} key -> slotNode */
    this._byKey = new Map();

    // Per-tier O(1) doubly-linked LRU lists + free slot pools
    /** @type {Map<number, { head: any, tail: any, free: any[], count: number, capacity: number }>} */
    this._tiers = new Map();
    for (const tier of SLAB_TIERS) {
      this._tiers.set(tier, { head: null, tail: null, free: [], count: 0, capacity: 0 });
    }

    // Frame budget counters
    this._frameBakedCells = 0;
    this._frameBakeMs = 0;

    // Telemetry
    this.stats = {
      hits: 0,
      misses: 0,
      evictions: 0,
      bakes: 0,
      deferredToRayMarch: 0,
      culledStage1: 0,
      culledStage2: 0,
      pagesAllocated: 0,
      superBlocksAllocated: 0,
      superBlocksRecycled: 0,
    };
  }

  beginFrame() {
    this._frameBakedCells = 0;
    this._frameBakeMs = 0;
  }

  recordBakeDuration(ms) {
    this._frameBakeMs += Math.max(0, ms);
    this._frameBakedCells += 1;
    this.stats.bakes += 1;
  }

  canBakeMore() {
    return (
      this._frameBakedCells < this.maxBakeCellsPerFrame &&
      this._frameBakeMs < this.maxBakeMsPerFrame
    );
  }

  /**
   * Build View-Relative Impostor cache key (independent of absolute camera yaw ψ!).
   */
  static makeImpostorKey(assetId, partId, relFacingIdx, elevDeg, stateId = 0) {
    const elevBucket = Math.round(elevDeg * 2); // 0.5 deg quantization
    const st = stateId | 0;
    return st === 0
      ? `imp|${assetId}|${partId}|${relFacingIdx}|${elevBucket}`
      : `imp|${assetId}|${partId}|${relFacingIdx}|${elevBucket}|f${st}`;
  }

  /**
   * Build Sun-Relative Shadow cache key (independent of absolute camera yaw ψ!).
   */
  static makeShadowKey(assetId, partId, sunRelFacingIdx, sunElevDeg, stateId = 0) {
    const elevBucket = Math.round(sunElevDeg); // 1 deg quantization
    const st = stateId | 0;
    return st === 0
      ? `shd|${assetId}|${partId}|${sunRelFacingIdx}|${elevBucket}`
      : `shd|${assetId}|${partId}|${sunRelFacingIdx}|${elevBucket}|f${st}`;
  }

  _touchLRU(tierObj, node) {
    if (tierObj.head === node) return;
    this._unlinkLRU(tierObj, node);
    node.prev = null;
    node.next = tierObj.head;
    if (tierObj.head) tierObj.head.prev = node;
    tierObj.head = node;
    if (!tierObj.tail) tierObj.tail = node;
  }

  _unlinkLRU(tierObj, node) {
    if (node.prev) node.prev.next = node.next;
    else if (tierObj.head === node) tierObj.head = node.next;
    if (node.next) node.next.prev = node.prev;
    else if (tierObj.tail === node) tierObj.tail = node.prev;
    node.prev = null;
    node.next = null;
  }

  _allocateSuperBlockForTier(tier) {
    // 1. Find an unused 512×512 super-block on an existing page
    let targetPage = null;
    let sbIndex = -1;
    for (let p = 0; p < this.pages.length; p++) {
      const sbs = this.pages[p].superBlocks;
      for (let s = 0; s < SUPER_BLOCKS_PER_PAGE; s++) {
        if (sbs[s].tier === 0) {
          targetPage = this.pages[p];
          sbIndex = s;
          break;
        }
      }
      if (targetPage) break;
    }

    // 2. Otherwise allocate a new 2048² page if under maxPages
    if (!targetPage && this.pages.length < this.maxPages) {
      const pageId = this.pages.length;
      const gpuHandle = this._onCreatePage ? this._onCreatePage(pageId, ATLAS_PAGE_SIZE) : null;
      const superBlocks = Array.from({ length: SUPER_BLOCKS_PER_PAGE }, () => ({ tier: 0, used: 0 }));
      targetPage = { id: pageId, gpuHandle, superBlocks };
      this.pages.push(targetPage);
      sbIndex = 0;
      this.stats.pagesAllocated = this.pages.length;
    }

    // 3. v1.4.0 Atomic Super-Block Recycling: reclaim any completely empty (used === 0) SB from another tier!
    let recycled = false;
    if (!targetPage) {
      for (let p = 0; p < this.pages.length; p++) {
        const sbs = this.pages[p].superBlocks;
        for (let s = 0; s < SUPER_BLOCKS_PER_PAGE; s++) {
          if (sbs[s].tier !== 0 && sbs[s].tier !== tier && sbs[s].used === 0) {
            const oldTier = sbs[s].tier;
            const oldTierObj = this._tiers.get(oldTier);
            if (oldTierObj) {
              const before = oldTierObj.free.length;
              oldTierObj.free = oldTierObj.free.filter(
                (sl) => sl.pageId !== this.pages[p].id || sl.superBlockIdx !== s
              );
              const removed = before - oldTierObj.free.length;
              oldTierObj.capacity = Math.max(0, oldTierObj.capacity - removed);
            }
            sbs[s].tier = 0;
            targetPage = this.pages[p];
            sbIndex = s;
            recycled = true;
            break;
          }
        }
        if (targetPage) break;
      }
    }

    if (!targetPage || sbIndex < 0) return false;

    targetPage.superBlocks[sbIndex].tier = tier;
    targetPage.superBlocks[sbIndex].used = 0;
    if (recycled) this.stats.superBlocksRecycled += 1;
    else this.stats.superBlocksAllocated += 1;

    const sbCol = sbIndex % SUPER_BLOCKS_PER_AXIS;
    const sbRow = (sbIndex / SUPER_BLOCKS_PER_AXIS) | 0;
    const baseX = sbCol * SUPER_BLOCK_SIZE;
    const baseY = sbRow * SUPER_BLOCK_SIZE;
    const tilesPerAxis = Math.floor(SUPER_BLOCK_SIZE / tier);
    const tierObj = this._tiers.get(tier);

    for (let ty = 0; ty < tilesPerAxis; ty++) {
      for (let tx = 0; tx < tilesPerAxis; tx++) {
        const px = baseX + tx * tier;
        const py = baseY + ty * tier;
        tierObj.free.push({
          key: null,
          tier,
          pageId: targetPage.id,
          superBlockIdx: sbIndex,
          x: px + TILE_GUTTER_PX,
          y: py + TILE_GUTTER_PX,
          usableSize: tier - TILE_GUTTER_PX * 2,
          outerX: px,
          outerY: py,
          outerSize: tier,
          cellW: 0,
          cellH: 0,
          zMinPhys: 0,
          zMaxPhys: 0,
          prev: null,
          next: null,
        });
        tierObj.capacity += 1;
      }
    }
    return true;
  }

  /**
   * Look up a cached cell; if absent, allocate/evict an O(1) slot if frame bake budget permits.
   *
   * @param {string} key
   * @param {number} cellW
   * @param {number} cellH
   * @returns {{ status: "hit"|"bake_now"|"defer_raymarch", slot: object|null }}
   */
  acquire(key, cellW, cellH) {
    const needW = Math.max(1, Math.ceil(cellW));
    const needH = Math.max(1, Math.ceil(cellH));
    const needDim = Math.max(needW, needH);
    const tier = selectSlabTier(needW, needH);
    const maxUsable = tier - TILE_GUTTER_PX * 2;
    if (needW > maxUsable || needH > maxUsable) {
      this.stats.deferredToRayMarch += 1;
      return { status: "defer_raymarch", slot: null };
    }

    const existing = this._byKey.get(key);
    if (existing) {
      if (existing.usableSize >= needDim) {
        this.stats.hits += 1;
        this._touchLRU(this._tiers.get(existing.tier), existing);
        return { status: "hit", slot: existing };
      }
      if (!this.canBakeMore()) {
        this.stats.deferredToRayMarch += 1;
        return { status: "defer_raymarch", slot: null };
      }
      this.invalidateKey(key);
    }

    this.stats.misses += 1;
    if (!this.canBakeMore()) {
      this.stats.deferredToRayMarch += 1;
      return { status: "defer_raymarch", slot: null };
    }

    const tierObj = this._tiers.get(tier);

    let slot = null;
    if (tierObj.free.length > 0) {
      slot = tierObj.free.pop();
      tierObj.count += 1;
      this.pages[slot.pageId].superBlocks[slot.superBlockIdx].used += 1;
    } else if (this._allocateSuperBlockForTier(tier)) {
      slot = tierObj.free.pop();
      tierObj.count += 1;
      this.pages[slot.pageId].superBlocks[slot.superBlockIdx].used += 1;
    } else if (tierObj.tail) {
      // O(1) LRU eviction inside the exact same tier -> 0% fragmentation!
      slot = tierObj.tail;
      this._unlinkLRU(tierObj, slot);
      if (slot.key !== null) this._byKey.delete(slot.key);
      this.stats.evictions += 1;
    } else {
      this.stats.deferredToRayMarch += 1;
      return { status: "defer_raymarch", slot: null };
    }

    slot.key = key;
    slot.cellW = Math.min(slot.usableSize, Math.max(1, Math.ceil(cellW)));
    slot.cellH = Math.min(slot.usableSize, Math.max(1, Math.ceil(cellH)));
    this._byKey.set(key, slot);
    this._touchLRU(tierObj, slot);

    return { status: "bake_now", slot };
  }

  /**
   * Non-allocating probe (used by Handback state machine to check if target cell is already resident).
   */
  has(key) {
    return this._byKey.has(key);
  }

  getTelemetry() {
    const tierOccupancy = {};
    let usedSlots = 0;
    let totalSlots = 0;
    for (const [tier, tObj] of this._tiers.entries()) {
      tierOccupancy[tier] = { used: tObj.count, capacity: tObj.capacity };
      usedSlots += tObj.count;
      totalSlots += tObj.capacity;
    }
    return {
      ...this.stats,
      usedSlots,
      totalSlots,
      hitRate: (this.stats.hits + this.stats.misses) > 0
        ? this.stats.hits / (this.stats.hits + this.stats.misses)
        : 1,
      tierOccupancy,
      pageSuperBlocks: this.pages.map((p) => p.superBlocks.map((sb) => sb.tier)),
    };
  }

  invalidateKey(key) {
    const slot = this._byKey.get(key);
    if (!slot) return false;
    const tierObj = this._tiers.get(slot.tier);
    if (tierObj) {
      this._unlinkLRU(tierObj, slot);
      tierObj.free.push(slot);
      tierObj.count = Math.max(0, tierObj.count - 1);
    }
    const sb = this.pages[slot.pageId]?.superBlocks?.[slot.superBlockIdx];
    if (sb) sb.used = Math.max(0, sb.used - 1);
    slot.key = null;
    this._byKey.delete(key);
    return true;
  }

  invalidatePart(assetId, partId) {
    return (
      this.invalidatePrefix(`imp|${assetId}|${partId}|`) +
      this.invalidatePrefix(`shd|${assetId}|${partId}|`)
    );
  }

  invalidatePrefix(prefix) {
    let removed = 0;
    for (const [key, slot] of Array.from(this._byKey.entries())) {
      if (!key.startsWith(prefix)) continue;
      const tierObj = this._tiers.get(slot.tier);
      if (tierObj) {
        this._unlinkLRU(tierObj, slot);
        tierObj.free.push(slot);
        tierObj.count = Math.max(0, tierObj.count - 1);
      }
      const sb = this.pages[slot.pageId]?.superBlocks?.[slot.superBlockIdx];
      if (sb) sb.used = Math.max(0, sb.used - 1);
      slot.key = null;
      this._byKey.delete(key);
      removed += 1;
    }
    return removed;
  }

  clear() {
    this._byKey.clear();
    for (const tier of SLAB_TIERS) {
      this._tiers.set(tier, { head: null, tail: null, free: [], count: 0, capacity: 0 });
    }
    if (this._onDestroyPage) {
      for (const p of this.pages) this._onDestroyPage(p.gpuHandle);
    }
    this.pages = [];
    this.stats.pagesAllocated = 0;
    this.stats.superBlocksAllocated = 0;
  }
}
