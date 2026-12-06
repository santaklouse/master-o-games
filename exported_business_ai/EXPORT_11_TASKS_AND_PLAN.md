# EXPORT_11 — Tasks and Plan

Readable view of `EXPORT_10_TASKS_AND_PLAN.json`. Generated 2026-11-30.

## Summary

| Status | Count |
|---|---|
| Done | 5 |
| In review | 1 |
| In progress | 1 |
| Backlog | 8 |
| Blocked | 0 |
| **Total** | **15** |

| Priority | Count |
|---|---|
| Critical | 2 |
| High | 6 |
| Medium | 5 |
| Low | 2 |

**No task has a deadline.** None was ever set, and none has been invented here.

---

## All tasks

| ID | Task | Status | Priority | Owner | Depends on |
|---|---|---|---|---|---|
| T-001 | Land the solo-start branch in main | done | high | Lead Developer | — |
| T-002 | Playable pass: first person and a readable HUD | done | high | Gameplay Scripter | T-001 |
| T-003 | BEACON objective logic | done | high | Gameplay Scripter | T-001 |
| T-004 | **Fix buy, fire and respawn in Studio** | **review** | **critical** | Gameplay Scripter | T-002 |
| T-005 | First-person viewmodel: a visible gun in hand | backlog | high | Gameplay Scripter | T-004 |
| T-006 | Clear the five map-spec failures | backlog | high | unassigned | — |
| T-007 | Clickable buy menu and kill feed | backlog | medium | unassigned | T-004 |
| T-008 | Reconstruct the GDD | backlog | medium | Game Designer | — |
| T-009 | Publish the build to the site | done | medium | lead | — |
| T-010 | Install the Roblox dev toolchain | done | medium | lead | — |
| T-011 | **Decide round-1 starting credits** | backlog | **critical** | owner decision | — |
| T-012 | Rewrite the stale site copy | backlog | high | lead | T-004 |
| T-013 | Owner playtest of the fixed build | in progress | medium | owner | T-004, T-011 |
| T-014 | Design the monetisation layer | backlog | low | unassigned | T-013 |
| T-015 | Set up a commercial surface | backlog | low | unassigned | T-014 |

---

## The five next things, in order

### 1. T-004 — merge the buy/fire/respawn fix (critical, blocked on approval)

Written, verified, sitting on a branch. The merge approval expired unanswered.
**Nothing else ships until this lands.** Branch `fix/studio-buy-fire-respawn`,
PR #10, 84/84 checks.

### 2. T-011 — decide round-1 starting credits (critical, owner decision)

Every player starts at 0 credits, so the first buy phase of a session has nothing
affordable. Three options, and it is a design call:

- a starting balance large enough for the entry rifle,
- a free sidearm every round,
- no buy phase in round 1.

### 3. T-005 — the visible gun (high, spec ready)

The owner asked for it. Specification is complete at
`design/first-person-viewmodel.md`. Runs straight after T-004.

### 4. T-006 — clear the five map failures (high, unassigned)

`lune run tests/map_sightlines.lua` → 18 passed, 5 failed. The map does not match
its own cover and sightline spec.

### 5. T-012 — rewrite the site copy (high)

The page still claims 79 checks and lists BEACON as unbuilt. Do it in the same
pass as publishing the T-004 build.

---

## Roadmap

### Phase 1 — Core netcode and match loop · **complete** (2026-11-28)

Goal: a server-authoritative round that starts, resolves and settles, with a real
map in the place.

Tasks: T-010, T-001.
Success: `rojo build` succeeds, headless harness green, a solo player can start
and finish a round.

### Phase 2 — Playable MVP · **in progress**

Goal: a build the owner can open in Studio and play without being told what to
do — first person, a readable HUD, a visible weapon, a working buy phase, and a
round winnable by the objective.

Tasks: T-002, T-003, T-004, T-005, T-006, T-011, T-012, T-013.
Success metrics:

- buy, fire and respawn confirmed working in Studio
- a player obtains a weapon in round 1
- a round can be won by the BEACON objective
- map checks at 0 failed
- the owner completes a round without asking how

### Phase 3 — Content and polish · not scheduled

Goal: make the game feel like a game rather than a blockout.

Tasks: T-007, T-008.
Success: kill feed live, clickable buy menu, map art pass matching the art spec.

### Phase 4 — Monetisation and launch · not scheduled

Goal: turn a playable game into a business.

Tasks: T-014, T-015.
Success: first real payment, first retained player cohort.

---

## Dependency graph

```
T-010 (toolchain)
  └─ T-001 (solo start, merged)
       ├─ T-002 (HUD, merged)
       │    └─ T-004 (buy/fire/respawn fix)  ← BLOCKED ON APPROVAL
       │         ├─ T-005 (viewmodel)
       │         ├─ T-007 (buy menu + kill feed)
       │         ├─ T-012 (site copy + republish)
       │         └─ T-013 (owner playtest) ← also needs T-011
       └─ T-003 (BEACON, merged)

T-011 (round-1 credits, owner decision) ──► T-013
T-006 (map spec) — independent
T-008 (GDD) — independent
T-013 ──► T-014 (monetisation) ──► T-015 (commercial surface)
```

## Checklists

### T-004 — before it can be called done

- [x] Root cause found and named
- [x] Client `Remote` module with one call shape
- [x] Harness stub made Knit-faithful, pinned by a shape test
- [x] Respawn reworked
- [x] Startup diagnostic line
- [x] Checks green on the branch
- [ ] **Merged to main**

### T-013 — the playtest that closes Phase 2

- [ ] Owner downloads the fixed build
- [ ] Buy works in the buy phase
- [ ] Left click fires
- [ ] Death and respawn behave
- [ ] HUD is legible at 1080p
