# EXPORT_09 — Backlog, Open Questions and Risks

Everything the team knows is unfinished, unverified or undecided, as of
2026-11-30. Nothing here is invented: each item names where the evidence is.

---

## 1. Blocked right now

### B-1. The buy/fire/respawn fix is finished but not merged

- **What:** PR #10, branch `fix/studio-buy-fire-respawn`. Verified by the member:
  84/84 harness, `selene` 0 errors, `stylua` clean, `rojo build` OK.
- **Why blocked:** the merge approval expired unanswered. The lead cannot
  self-approve.
- **Consequence:** the build the owner can download still cannot buy, fire or
  respawn correctly. Everything else the team does is invisible until this lands.
- **Action:** owner approves the merge.

### B-2. Round 1 has zero credits

- **What:** the seat diagnostic prints `credits=0`. The ledger starts players at
  0 by design, so nothing is affordable in the first buy phase — including the
  1200-credit entry rifle.
- **Why it matters:** even with B-1 fixed, the first round of every session has an
  empty buy phase. A new player presses 1 and is told they cannot afford
  anything.
- **Decision needed:** does round 1 start with a starting credit balance (and how
  much), or is a pistol supposed to be free, or is the buy phase meant to be
  skipped in round 1? **This is a game-design decision the owner must make.**
- **Evidence:** `src/shared/Config/Economy.lua`, the harness cases, and the
  member's report on PR #10.

---

## 2. Known defects not yet fixed

### D-1. Five map-spec assertions fail

`lune run tests/map_sightlines.lua` → 18 passed, 5 failed.

| Assertion | Got | Spec |
|---|---|---|
| `MD_SiteBPillarW` (C3 class) height | 5 studs | 9 studs |
| C3 cover must stop a standing head | fails as a result of the above | ≥ 6 studs |
| `TideBridgeW` free run | 43 studs | 57 ± 2 |
| `TideBridgeE` free run | 43 studs | 57 ± 2 |
| `CausewayMid` free run | 19 studs | 26 ± 2 |

The map does not match the cover and sightline specification its own tests
enforce. The generator is `tools/gen_map.luau`, the data is
`map/meridian_docks.luau`.

### D-2. The site page is stale

`site/src/routes/index.tsx` still says "79 headless checks" and lists the BEACON
objective as "Not in it yet". Both are now false. It must be rewritten before the
next publish — the page's honesty is a deliberate design choice and currently it
lies in two places.

### D-3. The HUD has never been seen running

The HUD (crosshair, phase timer, credits, weapon in hand, controls line,
hitmarker) is verified only by build and headless checks. No one has looked at
it. Overlap, scale and legibility at 1080p are unknown. The owner is the only
person who can check.

### D-4. The viewmodel does not exist

The owner asked for a visible gun in first person. The specification is written
(`design/first-person-viewmodel.md`); nothing is built.

---

## 3. The escaped-defect risk (most important lesson in this business)

The team has **no Roblox Studio and no rendering**. Every verification is
headless. On 2026-11-30 that produced a defect that survived 84 passing checks:

> Every client→server call used `Service.Method:InvokeAsync(...)`. Knit does not
> provide that shape — a Client method returns a Promise. The harness's fake
> Knit implemented `{ InvokeAsync = fn }`, so the tests proved a call the engine
> never makes. In the real game, every call failed silently inside a `pcall`:
> the buy keys, the trigger, the loadout, the keepalive, the rematch vote.

**Structural fix applied:** the harness stub is now Knit-faithful and a shape
test pins it.

**Structural risk remaining:** any other place where the harness fakes a
third-party API can hide the same class of bug. When a defect escapes to the
owner, suspect the stub before the logic. Prefer letting a real API surface be
called once in a smoke path over trusting a hand-written fake.

---

## 4. Missing documents

### M-1. The GDD

The code cites `/home/team/shared/gdd/tactical-fps-mvp-gdd.md` in dozens of
comments (`§7.2`, `§9`, `§10.4`, `§13`, the art spec `§1.1`, `§1.3`, `§1.4`,
`§4`). That file did not survive the machine rebuild.

What survives: the durations and end reasons in `Constants.lua` and `Enums.lua`,
and the art-spec numbers embedded in `tests/map_sightlines.lua`. Everything else
— the reasoning, the intent, the alternatives considered — is gone.

**Ask the owner first:** they may hold a copy in notes, Discord or an old chat.
A reconstruction from code is possible but will describe what the code does, not
what the designer meant.

---

## 5. Open questions for the owner

| # | Question | Why it blocks |
|---|---|---|
| Q-1 | Approve the merge of PR #10? | Nothing ships until it lands. |
| Q-2 | Starting credits in round 1 — how much, or is a free sidearm the answer? | Round 1's buy phase is empty today. |
| Q-3 | Does the GDD exist anywhere in your notes? | Determines whether the team reconstructs or recovers the design contract. |
| Q-4 | Is the 20-second buy phase long enough for a real player, given load times? | The first playtester may simply have missed it. |
| Q-5 | Target session length and match length for the Alpha? | Drives `WinScore`, `MaxRounds`, `RoundDuration`. Currently 3 / 5 / 105 s. |

---

## 6. Deliberately deferred (in plan order)

| Item | Why deferred |
|---|---|
| Clickable buy menu | The keyboard buy works; a menu is polish on top of it. |
| Kill feed | Needs a kill event on the seam; not yet published. |
| Map art pass | The blockout must first match its own spec (D-1). |
| Monetisation | A monetisation plan for a game nobody can finish a round in is fiction. |
| Extra weapons, maps, progression, cosmetics | Out of scope until the loop is playable end to end. |
| Marketing, community, launch | Nothing to launch yet. |

## 7. Business-level risks

| Risk | Severity | Note |
|---|---|---|
| **Verification gap** — no Studio, no rendering | High | Already produced one escaped defect. The owner is the only eyes. |
| **Owner is the only playtester** | High | Feedback latency is one round-trip per build. |
| **No commercial layer** | Medium | No payments, no email, no audience. Zero revenue and no path to it yet. |
| **Free plan** | Medium | Blocks email, schedules, webhooks, custom domains. |
| **Single agent holding all context** | Medium | The lead is a single point of failure for the plan and the orchestration model. |
| **Agent role descriptions are wrong for this product** | Low | They describe a deep-sea fishing game. Cosmetic, but it misleads anyone reading the roster. |
| **Machine rebuilds wipe the toolchain** | Low | Mitigated: `setup-toolchain.sh` restores it in one command. |
