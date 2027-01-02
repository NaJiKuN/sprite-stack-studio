# RTS Lockstep, Factions & Replay Reference

Back to [SKILL.md](../SKILL.md).

- **Studio Repo paths:** `adapters/godot/rts_template/data/factions_v1.json`, `adapters/godot/rts_template/maps/*.vsmap.json`, `python3 cli.py sim-probe ...`
- **Exported Godot Project paths:** `rts_template/data/factions_v1.json`, `rts_template/maps/*.vsmap.json` (loaded via `RtsFactionDB.DEFAULT_JSON_PATH = "res://rts_template/data/factions_v1.json"`).

## Pure-`int64` Lockstep Baseline

- **Fixed-Point Units:** `Q10 = 1024`, `BAM_MOD = 4096`, `LCM_UNITS_PER_SEC = 7200`, `FIXED_TICK_UNITS = 120` (`60 Hz` authoritative fixed tick).
- **`OPRT-8` Tilt Clamp:** `MAX_TILT_BAM = 88` (`88 / 4096 * 360 = 7.734° <= 7.8° < 8.0°`), `MAX_TGT_TILT_BAM = 82`, keeping ground vehicles `100% IMPOSTOR`.
- **Official `v1.5.9` Lockstep Hash:** **`3592460399058673855`** (bit-identical across `20/60/144 Hz`, repeat runs, `.vsrj` replay, and `VSRS v2` snapshot restore).
- **Zero-Float Rule:** Never put `float`, `libm`, or `ChassisSpringODE` state inside `RtsUnitSim.gd` or `RtsFlowField.gd`. Render state flows strictly one-way from `RtsUnitSim` into `_process()` via `build_batch_entities()`, `build_ground_decals()`, and `drain_pending_*_events()`.

## Factions Data (`factions_v1.json`, schema `vsfactions/1`)

Loaded and quantized to `Q10` by `RtsFactionDB.gd`. Starting credits are `1200` per faction. Each faction defines **6 buildings + 4 units (`Tier 1..3`) = 30 unique faction assets** across the roster.

### Shared Abilities (`abilities`)

| `id` | Label | Cooldown (ticks) | Duration (ticks) | Radius / Range (vox) | Effect / VFX |
| :--- | :--- | :---: | :---: | :---: | :--- |
| `emp_pulse` | EMP Pulse | `360` | `180` | `72` / `96` | `status_tint: "emp"`, `vfx_kind: "emp_pulse"` |
| `overcharge` | Overcharge | `360` | `240` | `48` / `0` | `status_tint: "overcharge"`, `vfx_kind: "overcharge"` |
| `smoke_screen` | Smoke Screen | `300` | `240` | `64` / `72` | `vfx_kind: "smoke_screen"` |
| `repair_pulse` | Repair Pulse | `360` | `90` | `56` / `0` | `heal_hp: 60.0`, `status_tint: "shield"` |

### Faction Roster Matrix (`Tier 1..3` & Power Grid)

Weapon types (`RtsFactionDB`): `WEAPON_DIRECT = 0`, `WEAPON_ARTILLERY = 1`, `WEAPON_AA_HOMING = 2`. Domain masks: `GROUND = 1`, `AMPHIBIOUS = 2`, `AIR = 4`, `ALL = 7`.

#### 1. `vanguard` — Vanguard Armor (`[61, 173, 234]`)
- **Starting base:** `power_plant`, `war_factory`, `radar_relay` + `2× vanguard_trooper`, `1× grizzly_tank`.
- **Buildings:**
  - T1: `power_plant` (`vg_power_plant`, `250`, `+100` pwr, unlocks `power`), `war_factory` (`vg_war_factory`, `500`, `-30` pwr, unlocks `factory`), `radar_relay` (`vg_radar_relay`, `300`, `-25` pwr, `requires_power`, unlocks `radar`), `flak_turret` (`vg_flak_turret`, `300`, `-25` pwr, `requires_power`, mask `7`).
  - T2: `tech_center` (`vg_tech_center`, `450`, `-40` pwr, prereq `factory`, unlocks `tech_t2`).
  - T3: `heavy_armory` (`vg_heavy_armory`, `600`, `-50` pwr, prereq `tech_t2`, unlocks `tech_t3`).
- **Units:**
  - T1: `vanguard_trooper` (`vg_trooper`, `100`, infantry, stealth), `grizzly_tank` (`vg_grizzly`, `265`, vehicle, `overcharge`).
  - T2: `howitzer_spg` (`vg_howitzer`, `340`, artillery, `WEAPON_ARTILLERY`, crater `r=12`).
  - T3: `siege_mech` (`vg_siege_mech`, `460`, vehicle, mask `7`, `overcharge`).

#### 2. `synapse` — Synapse Tech (`[235, 71, 56]`)
- **Starting base:** `fusion_core`, `cyber_foundry`, `sensor_spire` + `2× synapse_trooper`, `1× pulse_skiff`.
- **Buildings:**
  - T1: `fusion_core` (`sy_fusion_core`, `280`, `+120` pwr, unlocks `power`), `cyber_foundry` (`sy_cyber_foundry`, `500`, `-35` pwr, unlocks `factory`), `sensor_spire` (`sy_sensor_spire`, `280`, `-30` pwr, `requires_power`, unlocks `radar`), `sam_battery` (`sy_sam_battery`, `320`, `-30` pwr, `requires_power`, `WEAPON_AA_HOMING`, mask `4`).
  - T2: `neuro_nexus` (`sy_neuro_nexus`, `440`, `-45` pwr, prereq `factory`, unlocks `tech_t2`).
  - T3: `apex_conduit` (`sy_apex_conduit`, `580`, `-55` pwr, prereq `tech_t2`, unlocks `tech_t3`).
- **Units:**
  - T1: `synapse_trooper` (`sy_trooper`, `110`, infantry, stealth, mask `7`), `pulse_skiff` (`sy_pulse_skiff`, `235`, amphibious hover, stealth, `emp_pulse`).
  - T2: `interceptor_gunship` (`sy_interceptor`, `365`, aircraft, `caster_layer: 1`, `WEAPON_AA_HOMING`, mask `7`, `emp_pulse`).
  - T3: `aegis_walker` (`sy_aegis_walker`, `455`, vehicle, mask `7`, `repair_pulse`).

#### 3. `nomad` — Nomad Raiders (`[232, 184, 40]`)
- **Starting base:** `wind_turbine`, `motor_yard`, `comms_mast` + `2× nomad_raider`, `1× dune_skiff`.
- **Buildings:**
  - T1: `wind_turbine` (`nm_wind_turbine`, `200`, `+70` pwr, unlocks `power`), `motor_yard` (`nm_motor_yard`, `460`, `-20` pwr, unlocks `factory`), `comms_mast` (`nm_comms_mast`, `240`, `-20` pwr, `requires_power`, unlocks `radar`), `pillbox_gun` (`nm_pillbox_gun`, `240`, `0` pwr, `requires_power: false`, mask `3`).
  - T2: `scrap_foundry` (`nm_scrap_foundry`, `400`, `-30` pwr, prereq `factory`, unlocks `tech_t2`).
  - T3: `citadel_works` (`nm_citadel_works`, `540`, `-40` pwr, prereq `tech_t2`, unlocks `tech_t3`).
- **Units:**
  - T1: `nomad_raider` (`nm_raider`, `90`, infantry, stealth, `smoke_screen`), `dune_skiff` (`nm_dune_skiff`, `190`, amphibious hover, stealth, `smoke_screen`).
  - T2: `rocket_buggy` (`nm_rocket_buggy`, `300`, artillery, `WEAPON_ARTILLERY`, crater `r=8`).
  - T3: `gunship_raider` (`nm_raider_gunship`, `380`, aircraft, `caster_layer: 1`, mask `7`).

Power & tech helpers on `RtsUnitSim`: `recompute_faction_power_and_tech_q10(f)`, `recompute_all_factions_power_and_tech()`, `has_faction_prereqs(f, prereq_tags)`, `is_faction_low_power(f)`, `faction_has_radar(f)`.

`part_rigs` and `clip_tables` in `factions_v1.json` map each `asset_id` to articulated part names (`turret_part`, `legs_part`, `torso_part`, `rotor_part`, `muzzle_socket`, `no_shadow_parts`, `env_emitter_type`) and deterministic integer clip frame ranges (`idle`, `walk`, `fire`, `die`).

## `RtsUnitSim.gd`

- **Caps & Orders:** `MAX_UNITS = 512`, `MAX_PROJECTILES = 256`, `MAX_BUILD_QUEUE = 5`, `MAX_CARGO_I64 = 100`, `TTC_LOOK_Q10 = 410` (~0.40 s). Orders: `ORDER_NONE = 0`, `ORDER_MOVE = 1`, `ORDER_ATTACK_MOVE = 2`, `ORDER_PATROL = 3`, `ORDER_STOP = 4`, `ORDER_HARVEST = 5`.
- **Init & Spawning:** `ensure_faction_db(match_cfg)`, `init_sim(sdk_dir, terrain, map_data, match_cfg)`, `init_empty_sim(...)`, `spawn_from_spec_q10(...)`, `spawn_unit_q10(spec)`, `place_building_q10(asset_or_spec_id, cx_q10, cy_q10, faction = 0)`.
- **Stepping & Commands:** `apply_command(cmd, record_to_journal = true)`, `step_fixed_units(dt_units)`, `step_fixed_tick()`, `set_replay_mode(on)`, `compute_sim_lockstep_hash() -> int`, `get_victory_state() -> String`.
- **Terrain / Combat / FOW:** `stamp_crater_q10(...)`, `carve_brick_sphere_q10(...)`, `detonate_blast_q10(...)`, `eval_cbo_probe_q10(...)`, `compute_direct_damage_q10(...)`, `eval_air_strike_damage_q10(...)`, `eval_vsc_detect_radius_q10(...)`, `eval_vsc_air_detect_radius_q10(...)`, `eval_vsc_ambush_damage_q10(...)`, `refresh_all_vision_now()`, `get_explored_mask(faction)`, `get_vis_mask(faction)`, `is_world_visible_q10(faction, x_q10, y_q10)`.
- **One-Way Render Queues:** `build_batch_entities()`, `build_ground_decals()`, `drain_pending_vfx_events()`, `drain_pending_carve_events()`, `drain_pending_env_events()`, `drain_pending_audio_events()`.

## `RtsFlowField.gd`

Pure-`int64` navigation, LOS, shadowcasting FOW, blast diffraction (`Q10-CBO`), concealment (`Q10-VSC`), and flow-field grid:

- **Grid:** `GRID_N = 128`, `GRID_CELLS = 16384`, `SECTOR_DIM = 16`, `SECTORS_SIDE = 8`, `TOTAL_SECTORS = 64`, `MAX_BRIDGES = 2048`.
- **Domains:** `DOMAIN_GROUND = 0`, `DOMAIN_AMPHIBIOUS = 1`, `DOMAIN_AIR = 2`. Slabs: `SLAB_NONE = 0`, `SLAB_FLOOR = 1`, `SLAB_ROOF = 2`, `SLAB_BRICK = 3`.
- **Integer Math:** `isqrt_i64(n)`, `sin_bam_q10(bam)`, `cos_bam_q10(bam)`, `atan2_bam(dy, dx)`, `angle_diff_bam(target_bam, cur_bam)`, `fnv1a_step(h, val)`.
- **Key Methods:** `init_from_terrain(...)`, `world_to_cell_x/y(q10)`, `sample_terrain_z_q10`, `sample_terrain_slope_q10`, `is_build_cell_valid_q10`, `is_build_footprint_valid_q10`, `add_rect_obstacle_q10`, `remove_rect_obstacle_q10`, `on_terrain_mutated_rect`, `carve_brick_sphere_q10`, `cast_3d_vision_q10`, `finalize_vision_masks`, `trace_los_q10`, `has_hull_down_defilade_q10`, `propagate_blast_q10`, `decay_cbo_hazards_tick`, `eval_cbo_probe_q10`, `step_dirty_sector_budget`, `sample_flow_q10`, `eval_q10_fim_anisotropy_and_d4_check()`.

## `RtsCommandJournal.gd` (`.vsrj` & `VSRS v2`)

### Command Types (`enum CmdType`)
`CMD_MOVE = 1`, `CMD_ATTACK_MOVE = 2`, `CMD_PATROL = 3`, `CMD_STOP = 4`, `CMD_HOLD_FIRE = 5`, `CMD_SET_RALLY = 6`, `CMD_QUEUE_UNIT = 7`, `CMD_CANCEL_QUEUE = 8`, `CMD_PLACE_BUILDING = 9`, `CMD_HARVEST = 10`, `CMD_STAMP_CRATER = 11`, `CMD_CARVE_SPHERE = 12`, `CMD_DETONATE_BLAST = 13`, `CMD_USE_ABILITY = 14`.

### Binary Formats (Little-Endian, FNV-1a 32-bit Checksum)

| Format | Magic / Version | Header Layout | Payload & Caps |
| :--- | :--- | :--- | :--- |
| **Journal (`.vsrj`)** | `"VSRJ"` / `VSRJ_VERSION = 1` | `magic(4B) + ver(u32) + cmd_count(u32) + final_tick(u32) + fnv1a_32(u32)` | Serialized command array + `final_hash_i64`; `MAX_JOURNAL_COMMANDS = 262144` |
| **Snapshot (`.vsrs`)** | `"VSRS"` / `VSRS_VERSION = 2` | `magic(4B) + ver(u32) + raw_size(u32) + fnv1a_32(u32) + comp_size(u32)` | `FileAccess.COMPRESSION_DEFLATE` stream; `MAX_SNAPSHOT_RAW_BYTES = 67108864`, `MAX_UNITS = 512`, `MAX_PROJECTILES = 4096`, `MAX_BLAST_NODES = 18432` |

- **Journal API:** `make_command(tick, faction, cmd_type, args)`, `record(cmd)`, `get_commands_for_tick(tick)`, `encode_journal(final_tick, final_hash)`, `decode_journal(bytes)`, `save_journal_file(path, ...)`, `load_journal_file(path)`.
- **Snapshot API:** `encode_snapshot(sim, terrain_opt)`, `validate_snapshot_bytes(bytes)`, `decode_snapshot(sim, bytes, terrain_opt)`, `save_snapshot_file(path, sim, terrain_opt)`, `load_snapshot_file(path, sim, terrain_opt)`.

## External Lockstep Forensics (`vssyncforensics/1`, Studio Repo Only)

Non-invasive diagnostic helpers keeping `0 B` diff on `rts_template/*` and preserving `3592460399058673855`:

- **`adapters/godot/vertical_slice/RtsSyncForensics.gd`:** exact 7-part partition of `compute_sim_lockstep_hash()` (`units`, `projectiles`, `build_queues`, `resources`, `craters`, `flow_meta`, `rng`) with lossless 16-char lowercase hex encoding for 62/64-bit hashes/masks, decimal-string encoding for signed `*_i64` fields, chronological ring unwrap (`SyncHistoryRing`, default `capacity = 256`, `capture_details = false`), and fail-closed `no_overlapping_ticks` / `truncated_before_divergence` diagnostics.
- **`sim-probe` trace export (`run_sim_probe.gd` + `cli.py`):** pass `--forensics-out <trace.json>` and optional `--forensics-window <4..2048>` (default `128`) to emit a `vssyncforensics/1` JSON trace directly from headless `sim-probe` without touching frozen `rts_template/`.
- **`scripts/lockstep_forensics.py` & MCP `sim_diff_forensics`:** stdlib-only CLI, library, and Web Studio client-side diff viewer mirroring `RtsSyncForensics.diff_traces()` over exported JSON traces (exit `0` identical / exit `2` diverged with exact tick, subsystem, and entity autopsy).

## `RtsSkirmishAI.gd` & `RtsMatchLobby.gd`

- **`RtsSkirmishAI.gd`:** Deterministic pure-integer autopilot (`EVAL_INTERVAL_TICKS = 30`, `Q10 = 1024`). `enum Phase`: `PHASE_ECONOMY = 0`, `PHASE_BUILD_ARMY = 1`, `PHASE_ATTACK_WAVE = 2`, `PHASE_DEFEND_BASE = 3`. Methods: `reset(faction_id)`, `export_state()`, `import_state(st)`, `evaluate_tick(sim)`.
- **`RtsMatchLobby.gd`:** Tactical Canvas UI (`+0` World DC) with `New Skirmish` and `Replays & Snapshots` tabs.
  - Modes: `MODE_1V1 = 0`, `MODE_3FFA = 1`, `MODE_AI_VS_AI = 2`.
  - Factions: `["vanguard", "synapse", "nomad"]`.
  - 5 built-in `vsmap/1` maps (`res://rts_template/maps/<id>.vsmap.json`): `skirmish_valley`, `desert_canyon`, `arctic_ridge`, `archipelago_straits`, `urban_ruins`.
  - Methods: `open_lobby(replays)`, `refresh_replays(replays)`, `set_feedback(msg)`, `configure_and_launch(factions, map_path, autopilot)`.

## Studio CLI Commands (Studio Repo Context Only)

Every flag below matches `cli.py` verbatim:

```bash
# Headless deterministic skirmish balance probe (wraps run_sim_probe.gd)
python3 cli.py sim-probe --factions vanguard,synapse --ticks 600 \
  --map res://rts_template/maps/skirmish_valley.vsmap.json --seed 1337 --godot godot --json

# Export a vssyncforensics/1 trace directly from sim-probe (window 4..2048)
python3 cli.py sim-probe --factions vanguard,synapse --ticks 120 --seed 1337 \
  --forensics-out ./trace_a.json --forensics-window 128 --json

# 3-FFA probe
python3 cli.py sim-probe --factions vanguard,synapse,nomad --ticks 900 --json

# Install Path B SDK + cloneable RTS starter template into a game project
python3 cli.py install-sdk --out <game>/addons/voxel_path_b --with-template

# Build & dual-atlas SB budget audit a vsroster/1 manifest
python3 cli.py build-roster <manifest.json> --out <dir> --force --json

# Generate & validate symmetric Q22.10 vsmap/1 maps
python3 cli.py generate-map --biome temperate --players 2 --seed 42 --grid 129 --out <file.vsmap.json> --json
python3 cli.py validate-map <file.vsmap.json> --json
```
