# EXPORT_01 — Business Brief

## Identity

| Field | Value |
|---|---|
| Business name | **Master Operator Games** |
| Type | Roblox game studio (one title in development) |
| Product | **BEACON PROTOCOL** — an original tactical FPS for Roblox |
| Repository | `santaklouse/master-o-games` (GitHub) |
| Website | Team site on the platform's default subdomain, serving a download page |
| Legal entity | None recorded |
| Currency / pricing | None. No commercial layer exists yet. |
| Languages | Owner communicates in **Russian**; all code, comments, commits, tests and docs are written in **English** |
| Timezone | Not recorded — ask the owner before scheduling anything |
| Tone of voice | Direct, operator-grade, no filler, no hype, no manufactured urgency |

## What the business is

A Roblox studio building one game at a time, run with operator discipline rather
than hobby pace. The first title is **BEACON PROTOCOL**: a round-based tactical
FPS with server-authoritative hit detection, lag compensation, a buy-phase
economy, and a bomb-defusal-style objective called the BEACON.

100% original IP. No assets, names or mechanics are copied from an existing game.

The deliverable is a `.rbxl` file the owner opens in Roblox Studio and plays. It
is downloadable from the team site and is refreshed from `main` whenever a build
lands.

## The operating plan (revision 4, team working update)

Revision 3 is the owner-ratified version. Revision 4 adds the state below and has
not yet been re-ratified.

### Objectives (inherited from the owner's founding plan)

1. **Strategic optimisation** — long-term outcomes first; weigh opportunity cost,
   scaleability and sustainability.
2. **Wealth** — multiple income streams, high-income skills, business systems,
   asset acquisition, cash flow; never flashy spending over freedom.
3. **Trading & performance** — risk management, statistical thinking, emotional
   control, repeatable execution; never reckless risk.
4. **Roblox game empire** — retention psychology, monetisation systems,
   progression loops, viral mechanics, scaleable development, update cadence,
   community growth.
5. **Creativity & branding** — emotional impact, recognisable identity,
   consistency, story-telling, aesthetic quality.
6. **Relationships & communication** — honesty, emotional intelligence, clarity,
   trust.
7. **Discipline & execution** — routines, habits, focus, deep work, burn-out
   prevention.
8. **Research & intelligence** — verify claims, separate facts from assumptions,
   surface hidden risks, evidence-based reasoning.

### Execution framework

Analyse (goals, risks, leverage, weaknesses, probabilities) → Strategise
(systems, frameworks) → Execute (steps, priorities, timelines, measurable
targets) → Optimise (feedback, testing, analytics, iteration).

### Core philosophy

Discipline + Leverage + Consistency + Adaptation + Execution = Long-Term Success.

## Where the business actually stands (verified 2026-11-30)

`main` at commit `7149424`.

| Check | Result |
|---|---|
| `rojo build` | Succeeds — produces `build/beacon-protocol.rbxl` |
| `lune run tests/round_loop.lua` | **84 passed, 0 failed** |
| `selene src` | 0 errors, 3 warnings (pre-existing) |
| `stylua --check src` | Clean |
| `lune run tests/map_sightlines.lua` | **18 passed, 5 failed** |

**Shipped and merged:**

- **Solo start** (PR #7) — a single player can start and finish a round; two
  client input fixes; the R key casts a rematch vote.
- **The playable pass** (PR #8) — the place opens in first person
  (`CameraMode` locked, zoom 0.5), with a crosshair, phase and round countdown,
  credits, weapon in hand, an always-visible controls line, a buy-phase prompt
  and a hitmarker.
- **BEACON objective** (PR #9) — plant → 45 s uplink → attackers win; disable →
  7 s → defenders win; planted at time-out → attackers win. Includes the
  side-swap fix so the correct team is credited after the round-3 swap.

**Open and blocking:**

- **PR #10 — the buy/fire/respawn fix — is written, verified, and NOT MERGED.**
  Its merge approval expired without an answer. Until it lands, the build the
  owner downloads cannot buy, fire or respawn correctly.
- Root cause found: every client→server call used `Service.Method:InvokeAsync`,
  a shape Knit does not provide. The headless harness's fake Knit implemented
  that wrong shape, so 84/84 checks passed while the real client silently failed
  every call.
- The map does not satisfy its own art spec: 5 assertions fail (`MD_SiteBPillarW`
  is 5 studs tall where its class says 9; `TideBridgeW`/`TideBridgeE` give a
  43-stud free run against a 57-stud spec; `CausewayMid` gives 19 against 26).

## Commercial state

| Item | State |
|---|---|
| Stripe / payments | **Not connected.** The business cannot take money. |
| Revenue to date | **Zero.** No money has moved. |
| Products, prices, invoices | **None exist.** |
| Offer | **Not defined.** No pricing, no tiers, no funnel. |
| Audience | **Not defined.** No player data, no playtest cohort, no marketing. |
| Monetisation design | Out of scope by plan until the loop is playable end to end. |
| Email | **No integration.** The business cannot send or receive email at all. |
| Domain | None registered. |
| Plan tier | Free. This blocks schedules, email, webhooks and custom domains. |

## Metrics

**There are no business metrics.** Nothing is measured because nothing is
commercial yet.

The only measured numbers are engineering ones, and they are real:

- headless checks passing: **84 of 84**
- map-spec checks passing: **18 of 19 groups, 5 individual assertions failing**
- merged pull requests: **3** (plus 1 open)

The first product metrics that will matter once playtesting starts: session
length, time from spawn to first kill, and whether a solo player completes a
round without asking for instructions.
