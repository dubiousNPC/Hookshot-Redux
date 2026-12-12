# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

OpenMW Hookshot Enhanced is a Lua mod for OpenMW 0.49+ (rope visual 0.51+) (open-source Morrowind engine). It adds a Zelda-style hookshot that can pull items/actors toward the player, grapple to world surfaces, and rappel from anchor points.

## Development Workflow

There is no build system. This is a pure Lua mod loaded by OpenMW at runtime.

- **Install:** Add the mod folder to OpenMW's data directories in `openmw.cfg`
- **Reload during development:** Run `reloadlua` in the OpenMW in-game console (F2) to hot-reload scripts
- **Tests** (off-engine, against `tests/omwstub.lua`):
  - `tests/gate_test.lua <hookshot_settings.lua>` — equipment gate matrix
  - `tests/tether_test.lua <omwstub.lua> <player.lua>` — tether, ratchet, swing, reel-in, sheath
  - `tests/tether_edge_test.lua <omwstub.lua> <player.lua>` — overhead anchor, run-off momentum, jump-vs-ledge
  - `tests/flow_yield_test.lua <omwstub.lua> <player.lua>` — Parkourwind FLOW stood down for pull/swing/hang, yield before the override write
  - `tests/pose_mask_test.lua <omwstub.lua> <player.lua>` — which poses are full body (only while the hookshot moves the player)
  - `tests/hang_test.lua <omwstub.lua>` — hang position under the anchor, ledge clearance past the edge
  - `tests/seat_gate_test.lua <omwstub.lua> <player.lua>` — no draw or fire while Take a Seat (`I.TakeASeat.isBusy()`) holds the player
  - `tests/holder_gate_test.lua <omwstub.lua> <player.lua>` — no draw or fire while Rope Arrow (`holdsPlayer()`, or `status().mounted`) or another holder in FLOW's registry (`I.Flow.getHolders`) holds the player
  - `tests/owned_effects_test.lua <omwstub.lua> <owned_effects.lua>` — effects booked by owner: acquire/release by difference, save/load books without touching the actor
  - `tests/descent_test.lua <omwstub.lua> <player.lua>` — hang and swing Levitate owned and saved; SlowFall from a drop or a load mid-hold until a settled landing, FLOW yielded meanwhile, none on a swing release
  - `tests/climb_core_test.lua <climb_core.lua>` — the climbing core's Climb on a simulated levitating actor: speed, ends, blocking, steering onto the line
  - `tests/rappel_test.lua <omwstub.lua> <player.lua>` — the rappel by native traversal (no teleports), the Static orbit camera and its handback, a deliberate drop handing control back at once
  - `tests/stance_test.lua <omwstub.lua> <player.lua>` — a readied weapon or spell put away on draw, held away against quick keys, readied again a settled frame after (after the camera handback on a hang)
  - `tests/leave_rope_test.lua <omwstub.lua> <player.lua>` — Activate while hanging asks Rope Arrow (`RopeArrow_LeaveRope_v1`) for a rope at the dart, once per hang
  - `tests/menu_gate_test.lua <omwstub.lua> <player.lua>` — no draw, sheathe, fire, reel-in or rappel keys while a game menu is open (not the item menu)
  - `tests/keydefaults_test.lua <omwstub.lua> <hookshot_settings.lua>` — Z/X bound once on a first run under namespaced binding ids, old ids migrated, a cleared key stays cleared
  - `tests/rebuild_test.lua <playerAnim.lua>` — the held pose across a model rebuild (playBlended handler), held vs playing clips, no replay storm
  - `tests/rope_consumer_test.lua <mod root> [noverlet | real <BeamFX root> | alpha14 ...]` — the rope renderer: taut vs slack, point counts, verlet chain, teardown; `alpha14` takes `replacePathPoints` away (BeamFX API 1.12)
  - Run them under **LuaJIT**, which is what OpenMW runs (Lua 5.1 semantics), not only under
    `tests/runlua.py` (Lua 5.4): e.g. `math.atan(y, x)` ignores its second argument in LuaJIT.
    OpenMW's LuaJIT has Lua 5.2 compat (`table.move`, `table.unpack` exist; `math.type`, `bit`, `load` do not).
- The stub cannot catch engine-side API errors (e.g. writing a read-only property); those need an
  in-engine run.

## Architecture

### Entry Point

`OpenMWHookshot.omwscripts` registers:
- `PLAYER: scripts/OpenMWHookshot/player.lua` — core mod logic
- `PLAYER: scripts/SharedRay/SharedRay_v2.lua` — shared camera ray (vendored)
- `PLAYER: scripts/OpenMWHookshot/example_beam_consumer/player.lua` — rope interface
- `NPC, CREATURE: scripts/OpenMWHookshot/actorAnim.lua` — dragged-in pose on a hooked actor. One line: a script
  path listed twice keeps only its last entry's flags, so separate `NPC:` and `CREATURE:` lines attached it to creatures only.
- `MENU: scripts/OpenMWHookshot/dropin/textSet.lua` — the `textSet_V1` settings renderer (vendored)
- `GLOBAL: scripts/OpenMWHookshot/global.lua` — teleports and inventory moves
- `GLOBAL: scripts/OpenMWHookshot/example_beam_consumer/global.lua` — rope renderer

### Module Responsibilities

**player.lua** — State machine (`IDLE → DRAWN → FIRING → HANDOFF/TETHERED/SWINGING/LAUNCH/LANDING/HANGING → IDLE`, plus `ITEM_MENU`), hook travel, rope and dart, tether and swing, hanging/rappel, input handlers, save/load cleanup.

**hookshot_physics.lua** — Ragdoll sequences, collision-aware teleport, physics tick. Returns completion events to player.lua.

**hookshot_targeting.lua** — Surface probes, rappel clearance, ledge edge detection, target classification, aim-cone fallback.

**hookshot_settings.lua** — Settings registration, live accessors, equipment gates, input registration.

**climb_core.lua** — the suite's rope-climbing core (identical copy in Rope Arrow): native traversal, the hang's rappel. **hang_camera.lua** — the Static orbit camera while hanging, and its handback.

**owned_effects.lua** — magic effects the mod added, booked by owner and effect, saved and restored (a copy of the suite's shared design, not loaded from another mod).

**hookshot_reticle.lua** — Crosshair UI. **hookshot_util.lua** — math, type checks, rope shoulder origin. **playerAnim.lua** — all animation calls.

**global.lua** — Handles operations requiring global script authority:
- `ragdollTeleport` event: moves objects via `teleport()` (only global scripts can teleport arbitrary objects)
- `HookshotInventoryAction` event: moves items to inventory with theft detection via `I.Crimes.commitCrime()`

**hookshot_orient.lua** — Pure math module for surface classification:
- Classifies surfaces by normal Z component (floor > 0.5, ceiling < -0.5, else wall)
- Calculates safe landing offsets per surface type
- Determines rappel eligibility

**hookshot_menu.lua** — Modal UI for item interaction after pulling:
- Take/Steal (context-sensitive based on ownership) and Drop buttons
- Uses OpenMW UI layer system with `I.UI.setMode()` for cursor/pause

### Player ↔ Global Communication

Player scripts send events to global script for privileged operations:
- `core.sendGlobalEvent('ragdollTeleport', { object, newPos, rotation })`
- `core.sendGlobalEvent('HookshotInventoryAction', { object, actor, action })`

### Key Constants

- `M_TO_UNITS = 400` — conversion factor from meters to Morrowind units
- `GRAVITY_MS2 = 9.80665 * 400` — gravity in game units
- `PLAYER_HEIGHT = 128` — standard player height in game units
- `RAYCAST_THROTTLE = 3` — raycasts every N frames for performance
- `HOOKSHOT_PHY` — collision mask excluding water (World + Door + HeightMap + Actor)

## OpenMW Lua API Patterns

- Modules loaded by a player script share its API context — any `require`d module can
  import `openmw.self`, `openmw.nearby`, etc. directly (no dependency injection needed).
  `hookshot_menu.lua` already does this.
- `nearby.castRay()` for target detection (player/local script context only)
- `types.X.objectIsInstance(obj)` for type checking items/actors
- `camera` module for aim direction and crosshair visibility
- `input.registerTrigger/registerAction` for keybindings
- `interfaces.Settings.registerPage/registerGroup` for settings UI
- `ambient.playSoundFile()` for audio feedback
- `vfs.pathsWithPrefix()` for scanning available textures at load time
- Global scripts use `object:teleport()` and `item:moveInto()` for world mutation

## Refactoring

`REFACTORING.md` records the completed split of `player.lua` into modules. Design reasoning is in the README's Design notes.

## File Layout

```
OpenMWHookshot.omwscripts        # Script manifest
scripts/OpenMWHookshot/
  player.lua                     # Main mod logic (player-local)
  global.lua                     # Privileged operations (global)
  hookshot_*.lua                 # physics, targeting, settings, reticle, util, orient, menu
  playerAnim.lua                 # Animation controller
  actorAnim.lua                  # Pose played on a hooked actor (NPC/CREATURE)
  dropin/                        # Bor's Drop-in Utils (vendored): textSet, settingsCache
  example_beam_consumer/         # Rope visuals (beamfx_adapter.lua is vendored)
scripts/SharedRay/SharedRay_v2.lua  # Vendored
Sound/                           # Audio assets (.mp3)
Textures/                        # Reticle textures (.dds)
```
