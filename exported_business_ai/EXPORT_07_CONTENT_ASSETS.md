# EXPORT_07 — Content Assets

Everything the team has actually produced that is not source code. Paths are
relative to `/home/team/shared`.

## 1. Website — live copy

**File:** `site/src/routes/index.tsx`
**Published at:** `https://2c1ce93d356c9094a4232ddf30b8340c.cto.site`
**Page title:** `BEACON PROTOCOL — Master Operator Games`
**Site metadata:** `site.json` → `{"businessName":"Master Operator Games"}`

### Full text of the page

> **MASTER OPERATOR GAMES**
>
> # BEACON PROTOCOL
>
> An original tactical FPS for Roblox. Server-authoritative hit detection with
> lag compensation, a buy-phase economy, and a round-based objective loop on the
> Meridian Docks map.
>
> ## Play the build
>
> 215 KB · built 30 November 2026
>
> **[ Download .rbxl ]**
>
> 1. Open Roblox Studio and choose **File → Open from File**.
> 2. Pick the downloaded **.rbxl** file. Meridian Docks is already in the place.
> 3. Press **Play**. During the 20-second buy phase press **1**, **2** or **B**
>    to buy a weapon — then left click to fire. You spawn with only a knife.
>
> ### In this build
>
> - Server-authoritative hitscan with ~200 ms lag compensation
> - Match state machine: warmup, buy phase, round, settlement
> - Credits ledger and a data-driven weapon config
> - Meridian Docks blockout, in the place on open
> - First person, with a crosshair, phase timer and credits on screen
> - 79 headless checks passing
>
> ### Not in it yet
>
> - The BEACON objective — rounds resolve by elimination
> - A clickable buy menu, and the kill feed
> - Map art pass; cover heights and sightlines are being corrected
>
> BEACON PROTOCOL is 100% original IP, built with Rojo and Knit.

### Staleness warning

That page text is **out of date as of 2026-11-30**. It still says "79 headless
checks" (now 84) and lists the BEACON objective under "Not in it yet" (it is now
merged). It was written before the BEACON merge and before the buy/fire/respawn
fix. **Rewrite the page from the current state before publishing again** — the
"Not in it yet" list is a factual claim and must stay true.

### Design decisions in the page

- Dark, near-black background; one accent colour (emerald 400/500).
- One primary action, above the fold: the download button.
- The three-step instruction block exists because the first playtester could not
  work out how to shoot. It is not decoration; it is the fix.
- "In this build" / "Not in it yet" as two columns — honesty as a design element.
- No pricing, no sign-up, no email capture. There is nothing to sell yet.

---

## 2. Game content shipped in the build

### Weapons (`src/shared/Config/Weapons.lua`)

| Id | Name | Role | Cost |
|---|---|---|---|
| `Viper9` | Viper-9 | Free starting sidearm/knife class | 0 |
| `CQB2` | CQB-2 "Hound" | Entry rifle | 1200 credits |
| `ARC5` | ARC-5 | Alpha rifle | 2700 credits |

Data-driven: mechanics read from config, not hard-coded.

### Map — Meridian Docks (`map/meridian_docks.luau`)

A dockyard blockout with two objective sites, three spawn points, cover classes
C1–C3 and a declared sightline spec. Generated to `map/MeridianDocks.rbxmx` by
`tools/gen_map.luau` and committed, because Rojo must be able to build a fresh
clone.

Named locations in the copy and the code: Port Bay, Reactor Deck, Tide Bridge
(west/east), Causeway (north/mid), Gangway, Spillway Tower, Muster Deck, Yard
House, Locker Row.

### The BEACON objective (shipped, PR #9)

- Attackers plant at one of two sites: Port Bay (x −42) or Reactor Deck (x +42).
- Plant takes 4 seconds. Once planted, the uplink runs 45 seconds.
- Uplink completes → attackers win the round.
- Defenders disable in 7 seconds → defenders win the round.
- Time expires with the beacon planted → attackers win.
- Plant or disable pays 500 credits.
- Sides swap after round 2 in the Alpha run; the award follows the attacking
  side, not a fixed team.

---

## 3. Design documents produced by the team

These are real, complete specifications — they are the best surviving record of
how this team scopes work.

### `design/beacon-objective-slice.md`
The BEACON implementation slice: constants, the pure-Luau objective module, the
host service, the side-blind report fix, one input key, five test cases, and a
"Harness gotchas" section listing exactly what the test harness fakes.

### `design/playable-pass.md`
First person plus a minimal HUD. Opens with the actual problem in the owner's
terms: *"The owner opened the build, pressed Play, and could not work out how to
shoot. The cause is not the controls: it is that nothing is on screen."*

### `design/first-person-viewmodel.md`
The visible weapon in first person: three blocky silhouettes built from Parts,
parented to the camera, recoil kick and muzzle flash. **Written, not yet built.**

### `master-o-games/README.md`
The repository's own description: layout, the three checks, and the Phase 1 /
Phase 2 split.

---

## 4. Tone of voice

Established and consistent across every artefact:

- **Direct.** No hedging, no filler, no "great question".
- **Numbers over adjectives.** "84 passed, 0 failed", not "tests are looking good".
- **Name the defect.** A stale PR description, a fake API shape in a test stub, a
  map that misses its own spec — all stated plainly, with the consequence.
- **Admit the gap.** "Roblox Studio is not available to the team, so nothing can
  be visually verified" appears in the repository and in the exports.
- **No hype, no urgency, no invented claims.** The site says what is missing.

## 5. What does NOT exist

Be clear with any future team about these, so nobody goes looking:

- No landing page variants, no A/B copy.
- No email templates, no outreach sequences, no newsletters.
- No social media content, no trailer, no screenshots.
- No store page, no product description for a Roblox listing.
- No pricing page, no tiers, no offer.
- No brand guide, logo or wordmark beyond the emerald-on-black site treatment and
  the `favicon.png` inherited from the site template.
- No GDD — the design document the code cites was lost when the machine was
  rebuilt and has not been reconstructed.
