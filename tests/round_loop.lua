--[[
    BEACON PROTOCOL — Phase 1 executable checks (Lune).

        lune run tests/round_loop.lua          (from the repo root)

    Runs the REAL server code headlessly (see tests/lib/harness.lua) through:
        §1  B1 — server boot (init.server.lua -> Knit.AddServices -> Knit.Start)
        §2  the full cycle: lobby -> buy -> action -> round end -> settlement
        §3  B2 — round history + GetStateSnapshot contents
        §4  B3 — lag-compensation rewind window retention
        §5  B4 — a player joining / leaving mid-round
    Every section asserts the CORRECT behaviour, so each one is a regression
    test for the bug it names.
]]

local H = require("./lib/harness")
local Constants = H.Shared.Constants
local Enums = H.Shared.Enums

local passed, failed = 0, {}
local currentSection = "?"

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed += 1
        print(("  PASS  %s"):format(name))
    else
        table.insert(failed, { name = currentSection .. " / " .. name, err = tostring(err) })
        print(("  FAIL  %s\n          %s"):format(name, tostring(err)))
    end
end

local function section(name)
    currentSection = name
    print(("\n== %s =="):format(name))
end

local function check(condition, message)
    if not condition then
        error(message or "check failed", 2)
    end
end

local function eq(actual, expected, message)
    if actual ~= expected then
        error(
            ("%s — expected %s, got %s"):format(message or "value mismatch", tostring(expected), tostring(actual)),
            2
        )
    end
end

local function deepEq(actual, expected, message)
    local function same(a, b)
        if type(a) ~= type(b) then
            return false
        end
        if type(a) == "table" then
            for k, v in a do
                if not same(v, b[k]) then
                    return false
                end
            end
            for k in b do
                if a[k] == nil then
                    return false
                end
            end
            return true
        end
        return a == b
    end
    check(
        same(actual, expected),
        ("%s — expected %s, got %s"):format(message or "table mismatch", tostring(expected), tostring(actual))
    )
end

-- ---------------------------------------------------------------- fixtures

-- Boot the server, fill a lobby (10 players -> both teams full -> match
-- auto-starts) and run the buy phase out, leaving the match in ACTION round 1.
local function freshAction()
    local ok, err = H.boot()
    assert(ok, "server boot failed: " .. tostring(err))
    local players = H.joinPlayers(101, 10)
    H.advance(Constants.BuyPhaseDuration)
    assert(H.service("Match"):IsActionPhase(), "expected ACTION after the buy phase")
    return {
        players = players,
        raiders = { 101, 102, 103, 104, 105 },
        wardens = { 106, 107, 108, 109, 110 },
    }
end

local function killAll(ids)
    for _, id in ids do
        H.kill(id)
    end
end

local function lastHistory(history)
    return history[#history]
end

-- End the current round by eliminating a whole team, then roll the FSM into
-- the next buy phase (RoundEndPause) so the following round can be played.
-- Advancing the buy phase first is what makes this repeatable: an elimination
-- only counts while the round is live (ACTION), and the FSM sits in BUY_PHASE
-- between rounds.
local function finishRoundAndAdvance(losers)
    H.advance(Constants.BuyPhaseDuration)
    killAll(losers)
    H.advance(Constants.RoundEndPause)
end

-- Play `count` full rounds, always ending them by eliminating `losers`.
local function playRounds(losers, count)
    for _ = 1, count do
        finishRoundAndAdvance(losers)
    end
end

-- ==========================================================================
section("B1 — server boot (src/server/init.server.lua)")
-- ==========================================================================

test("the Roblox-shaped `os` library has no `now` (root cause of B1)", function()
    H.boot()
    -- Roblox's os exposes clock/date/difftime/time only. MatchService used to
    -- inject `clock = os` into MatchStateMachine, which calls clock.now().
    eq(type(H.osShape.clock), "function", "os.clock")
    eq(H.osShape.now, nil, "os.now must not exist")
    eq(H.osShape.time, os.time, "os.time")
    eq(H.osShape.date, os.date, "os.date")
    eq(H.osShape.difftime, os.difftime, "os.difftime")
end)

test("no src file treats Roblox's `os` library as a clock object", function()
    -- Regression guard for B1: whatever the harness does, nothing in src/
    -- may pass `os` where a { now = fn } clock is expected, or call os.now.
    local sources = {
        "src/server/init.server.lua",
        "src/server/Logic/MatchStateMachine.lua",
        "src/server/Services/MatchService.lua",
        "src/server/Services/CombatService.lua",
        "src/server/Services/EconomyService.lua",
        "src/server/Services/PlayerStateService.lua",
    }
    for _, path in sources do
        local src = H.readSource(path)
        check(src:find("os%.now") == nil, path .. " calls os.now (Roblox's os has no `now`)")
        check(src:find("clock%s*=%s*os%f[%W]") == nil, path .. " passes `clock = os` (no `now` on Roblox's os)")
    end
end)

test("the FSM's clock fallback is a { now } function, not the `os` library", function()
    -- B1 root cause: the FSM did `self.clock = config.clock or os` and
    -- MatchService passed `clock = os`. Roblox's `os` has no `now`, so
    -- MatchStateMachine.new crashed on `self.clock.now()` and took the whole
    -- server boot with it. The default must therefore be a { now } table.
    local sm = H.Logic.MatchStateMachine.new({ Constants = Constants, Enums = Enums })
    eq(type(sm.clock), "table", "fallback clock is a table, not `os`")
    eq(type(sm.clock.now), "function", "fallback clock exposes now()")
    eq(type(sm.clock.now()), "number", "now() returns a number")
    eq(sm.phase, Enums.Phase.Lobby, "FSM constructs without a clock config")
end)

test("init.server.lua boots: Knit.AddServices(script.Services) + Knit.Start()", function()
    local ok, err = H.boot()
    check(ok, "server tree failed to boot: " .. tostring(err))
    local names = {}
    for name in H.knit._services do
        table.insert(names, name)
    end
    table.sort(names)
    deepEq(names, { "Combat", "Economy", "Match", "PlayerState" }, "registered services")
end)

test("every Knit.GetService(name) lookup matches a service Name", function()
    local sources = {
        "src/server/init.server.lua",
        "src/server/Services/CombatService.lua",
        "src/server/Services/EconomyService.lua",
        "src/server/Services/MatchService.lua",
        "src/server/Services/PlayerStateService.lua",
    }
    local declared = {}
    local requested = {}
    for _, path in sources do
        local src = H.readSource(path)
        for name in src:gmatch('CreateService%s*%(%s*{%s*Name%s*=%s*"([%w_]+)"') do
            declared[name] = path
        end
        for name in src:gmatch('Knit%.GetService%s*%(%s*"([%w_]+)"%s*%)') do
            requested[name] = path
        end
    end
    eq(H.count(declared), 4, "declared services")
    for name, path in requested do
        check(
            declared[name] ~= nil,
            ("%s calls Knit.GetService(%q) but no service declares that Name"):format(path, name)
        )
    end
end)

-- ==========================================================================
section("full cycle — lobby -> buy -> action -> round end -> settlement")
-- ==========================================================================

test("10 players fill the lobby and the match auto-starts in BUY_PHASE", function()
    freshAction()
    local match = H.service("Match")
    local snapshot = H.snapshot()
    eq(snapshot.phase, Enums.Phase.Action, "phase")
    eq(snapshot.round, 1, "round")
    eq(#snapshot.teams.Raiders, 5, "raiders")
    eq(#snapshot.teams.Wardens, 5, "wardens")
    eq(snapshot.spectators, 0, "spectators")
    eq(match:GetRound(), 1, "MatchService:GetRound")
end)

test("buy gate: purchases work in BUY_PHASE and are refused in ACTION", function()
    H.boot()
    local players = H.joinPlayers(101, 10)
    local economy = H.service("Economy")
    local buyer = players[1]

    local broke = economy.Client:RequestPurchase(buyer, { type = "WEAPON", id = "CQB2" })
    eq(broke.ok, false, "ok")
    eq(broke.reason, "INSUFFICIENT_CREDITS", "round 1 starts with 0 credits")

    H.advance(Constants.BuyPhaseDuration)
    local late = economy.Client:RequestPurchase(buyer, { type = "WEAPON", id = "CQB2" })
    eq(late.ok, false, "ok")
    eq(late.reason, "NOT_BUY_PHASE", "spawn-locked shopping")
end)

test("round 1: elimination -> round end -> credits settled, scores and history", function()
    local ctx = freshAction()
    local match = H.service("Match")
    local economy = H.service("Economy")

    killAll(ctx.wardens)
    local snapshot = H.snapshot()
    eq(snapshot.phase, Enums.Phase.RoundEnd, "phase after the last Warden dies")
    eq(snapshot.scores.Raiders, 1, "raider score")
    eq(snapshot.scores.Wardens, 0, "warden score")
    eq(#snapshot.roundHistory, 1, "round history length")
    eq(snapshot.roundHistory[1].round, 1, "history round")
    eq(snapshot.roundHistory[1].winner, Enums.Teams and "Raiders" or "Raiders", "history winner")
    eq(snapshot.roundHistory[1].reason, Enums.RoundEndReason.TeamEliminated, "history reason")

    -- Settlement is wired asynchronously (RoundEnded -> MatchService:_SettleRound).
    H.flush()
    local balances = economy.Client.Credits:Get()
    eq(balances[101], 3000, "round win award (§5.1 +3000)")
    eq(balances[106], 1500, "round loss award (§5.1 +1500)")
    eq(match:GetPlayerTeam(101), "Raiders", "roster intact")
end)

test("buy -> action -> settlement loop: purchases, rental reset, credit persistence", function()
    local ctx = freshAction()
    local economy = H.service("Economy")
    local playerState = H.service("PlayerState")
    local raider = ctx.players[1]

    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(H.snapshot().round, 2, "round 2")

    local rifle = economy.Client:RequestPurchase(raider, { type = "WEAPON", id = "ARC5" })
    eq(rifle.ok, true, "ARC5 in the win round")
    eq(rifle.balance, 300, "3000 - 2700")
    eq(rifle.loadout.primary, "ARC5", "primary rented")

    local kit = economy.Client:RequestPurchase(raider, { type = "ARMOR", id = "FullKit" })
    eq(kit.ok, false, "Full Kit when broke")
    eq(kit.reason, "INSUFFICIENT_CREDITS", "reason")

    -- Kill attribution / damage application still runs the server authority chain.
    local damage = playerState:ApplyDamage(106, 40, 101, "ARC5")
    eq(damage.lethal, false, "40 damage is not lethal at 100 HP")
    eq(damage.state.hp, 60, "hp after 40 damage")

    H.advance(Constants.BuyPhaseDuration) -- shopping is over: round 2 goes live
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 in action")
    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)
    local balance = economy:GetBalance(101)
    eq(balance, 3300, "credits persist across rounds (300 + 3000)")
    local loadout = economy:GetLoadout(101)
    eq(loadout.primary, nil, "purchased primary resets every round (rental model §5.3)")
    eq(loadout.sidearm, "Viper9", "free sidearm re-issued")
    eq(loadout.melee, "Talon", "free melee re-issued")
    eq(loadout.armor, Enums.Armor.None, "armor rental reset")

    local vest = economy.Client:RequestPurchase(raider, { type = "ARMOR", id = "LightVest" })
    eq(vest.ok, true, "Light Vest affordable in round 3")
    eq(economy:GetArmor(101), Enums.Armor.LightVest, "armor written to the health registry")
end)

test("buy phase and action phase run on the GDD timers", function()
    freshAction()
    local match = H.service("Match")
    killAll({ 106, 107, 108, 109, 110 })
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "round ended")
    H.advance(Constants.RoundEndPause - 0.5)
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "still in the interstitial")
    H.advance(0.5)
    eq(match:GetPhase(), Enums.Phase.BuyPhase, "next buy phase after RoundEndPause")
    H.advance(Constants.BuyPhaseDuration)
    eq(match:GetPhase(), Enums.Phase.Action, "action after the buy phase")
    H.advance(Constants.RoundDuration)
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "105 s timeout resolves the round")
    eq(
        lastHistory(H.snapshot().roundHistory).reason,
        Enums.RoundEndReason.TimeExpiredNotPlanted,
        "no beacon planted -> Wardens"
    )
end)

test("first to 8 wins ends the match and returns the FSM to the lobby", function()
    local ctx = freshAction()
    local match = H.service("Match")
    local economy = H.service("Economy")
    local matchEnd = nil
    local roundEnd = nil
    H.service("Match").Client.MatchEnded:Connect(function(payload)
        matchEnd = payload
    end)
    H.service("Match").Client.RoundEnded:Connect(function(payload)
        roundEnd = payload
    end)

    for _ = 1, Constants.WinScore do
        finishRoundAndAdvance(ctx.wardens)
    end

    check(matchEnd ~= nil, "MatchEnded event payload")
    eq(matchEnd.winnerTeam, "Raiders", "winner team")
    eq(matchEnd.raiders, 8, "raider score")
    eq(matchEnd.wardens, 0, "warden score")
    eq(matchEnd.roundsPlayed, 8, "rounds played")
    eq(#matchEnd.roundHistory, 8, "match end payload carries the round history")
    eq(matchEnd.roundHistory[8].raiders, 8, "the last history entry carries the final score")
    -- The payload is the UI contract in gdd/alpha-ui-spec.md §payloads:
    -- MatchEnded = {winnerTeam, raiders, wardens, roundsPlayed, roundHistory}
    -- and `isMatchWin` belongs to RoundEnded, which fires in the SAME frame
    -- (GDD §art 8: round-end FX must read it there and stand down). Asserting
    -- it on MatchEnded was the harness being wrong, not the machine.
    check(roundEnd ~= nil, "RoundEnded payload")
    eq(roundEnd.isMatchWin, true, "RoundEnded.isMatchWin on the deciding round")
    eq(roundEnd.winnerTeam, "Raiders", "RoundEnded.winnerTeam")
    eq(roundEnd.round, 8, "RoundEnded.round")
    -- The payload must not hand the end screen authoritative history entries.
    matchEnd.roundHistory[1].winner = "HACKED"
    eq(H.snapshot().roundHistory[1].winner, "Raiders", "MatchEnded history is a deep copy")

    eq(match:GetPhase(), Enums.Phase.Lobby, "back to the lobby for rematch voting")
    eq(H.count(economy.Client.Credits:Get()), 0, "credits reset at match end (§5.3)")
    eq(H.service("PlayerState"):GetHealth(101), nil, "health registry reset at match end")

    local snapshot = H.snapshot()
    eq(snapshot.rematchVotes, 0, "no votes yet")
    eq(snapshot.rematchVotesRequired, 10, "all 10 present players must vote")
    eq(#snapshot.roundHistory, 8, "history survives into the lobby for the end screen")
end)

test("rematch vote restarts the match with cleared scores and history", function()
    local ctx = freshAction()
    playRounds(ctx.wardens, Constants.WinScore)
    local match = H.service("Match")
    for _, player in ctx.players do
        match.Client:RequestRematchVote(player)
    end
    local snapshot = H.snapshot()
    eq(snapshot.phase, Enums.Phase.BuyPhase, "rematch started")
    eq(snapshot.round, 1, "round counter reset")
    eq(snapshot.scores.Raiders, 0, "scores reset")
    eq(snapshot.scores.Wardens, 0, "scores reset")
    eq(#snapshot.roundHistory, 0, "round history reset for the new match")
end)

-- ==========================================================================
section("B2 — round history + GetStateSnapshot")
-- ==========================================================================

test("sides swap after round 7 (§4)", function()
    local sm = H.Logic.MatchStateMachine.new({
        Constants = Constants,
        Enums = Enums,
        clock = {
            now = function()
                return 0
            end,
        },
    })
    eq(sm:GetSide("Raiders", 7), Enums.Side.Attack, "round 7 raiders attack")
    eq(sm:GetSide("Raiders", 8), Enums.Side.Defend, "round 8 raiders defend")
    eq(sm:GetSide("Wardens", 8), Enums.Side.Attack, "round 8 wardens attack")
end)

test("round history entries are complete and consistent with the score", function()
    local ctx = freshAction()
    playRounds(ctx.wardens, 3)
    local snapshot = H.snapshot()
    eq(#snapshot.roundHistory, 3, "three rounds recorded")
    eq(snapshot.scores.Raiders, 3, "score matches the history")
    local running = { Raiders = 0, Wardens = 0 }
    for index, entry in snapshot.roundHistory do
        eq(entry.round, index, "round number")
        eq(entry.winner, "Raiders", "winner")
        eq(entry.reason, Enums.RoundEndReason.TeamEliminated, "reason")
        running[entry.winner] += 1
        eq(entry.raiders, running.Raiders, "history entry carries the raider score after the round")
        eq(entry.wardens, running.Wardens, "history entry carries the warden score after the round")
    end
    eq(running.Raiders, snapshot.scores.Raiders, "history and score agree")
end)

test("GetStateSnapshot reports the live roster, alive counts and vote requirement", function()
    local ctx = freshAction()
    killAll({ 106, 107 })
    local snapshot = H.snapshot()

    -- Roster: every connected player stays listed on their team whether or
    -- not they are still alive — that is exactly why aliveCounts exists as a
    -- separate field (eliminated players are rostered until they leave).
    eq(H.count(snapshot.teams.Raiders), 5, "raider roster")
    eq(H.count(snapshot.teams.Wardens), 5, "warden roster")
    deepEq(H.sortedIds(snapshot.teams.Wardens), ctx.wardens, "warden roster ids")
    eq(snapshot.spectators, 0, "spectators")

    -- The live counts, which are what the round resolves on and what the HUD
    -- renders ("4 v 3").
    eq(snapshot.aliveCounts.Raiders, 5, "no raider has died")
    eq(snapshot.aliveCounts.Wardens, 3, "two wardens are down")

    -- Phase / round / rematch fields for the HUD and the end screen.
    eq(snapshot.phase, Enums.Phase.Action, "phase")
    eq(snapshot.round, 1, "round")
    eq(snapshot.rematchVotes, 0, "no votes during a live match")
    eq(snapshot.rematchVotesRequired, 10, "the vote requirement counts the present players")

    -- A snapshot is a value copy: a reader cannot move the authoritative count.
    snapshot.aliveCounts.Raiders = 0
    snapshot.teams.Wardens[1] = 999
    eq(H.snapshot().aliveCounts.Raiders, 5, "alive counts are copied")
    eq(H.snapshot().teams.Wardens[1], 106, "roster is copied")
end)

test("snapshot is a value copy: a reader cannot corrupt authoritative state", function()
    local ctx = freshAction()
    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)

    local snapshot = H.snapshot()
    snapshot.roundHistory[1].winner = "HACKED"
    snapshot.roundHistory[1].reason = "HACKED"
    snapshot.scores.Raiders = 99

    local again = H.snapshot()
    eq(again.roundHistory[1].winner, "Raiders", "history winner is copied")
    eq(again.roundHistory[1].reason, Enums.RoundEndReason.TeamEliminated, "history reason is copied")
    eq(again.scores.Raiders, 1, "scores are copied")
    eq(H.service("Match"):GetScores().Raiders, 1, "authoritative score untouched")
end)

test("GetRoundHistory (Logic) hands out copies, not internal entries", function()
    local sm = H.Logic.MatchStateMachine.new({
        Constants = Constants,
        Enums = Enums,
        clock = {
            now = function()
                return 0
            end,
        },
    })
    for i = 1, 10 do
        sm:JoinPlayer(i)
    end
    sm:StartMatch()
    sm:_StartActionPhase()
    for _, id in { 1, 2, 3, 4, 5 } do
        sm:ReportPlayerEliminated(id)
    end
    local history = sm:GetRoundHistory()
    eq(#history, 1, "one round recorded")
    history[1].winner = "HACKED"
    history[1].reason = "HACKED"
    eq(sm:GetRoundHistory()[1].winner, "Wardens", "internal history winner unchanged")
    eq(sm:GetRoundHistory()[1].reason, Enums.RoundEndReason.TeamEliminated, "internal history reason unchanged")
end)

-- ==========================================================================
section("B3 — lag-compensation rewind window (<= 200 ms)")
-- ==========================================================================

local function newCore(windowSeconds)
    return H.Logic.HitDetectionCore.new({
        WindowSeconds = windowSeconds or Constants.LagCompensationWindowMs / 1000,
        SampleInterval = Constants.LagCompensationSampleInterval,
        Enums = Enums,
        -- The rig the game actually ships: a Logic-level test must resolve hits
        -- against the same hitboxes CombatService injects, or it proves nothing
        -- about the game (the old built-in offsets were the Q1-3 bug).
        RegionProfile = H.Shared.RigProfile.R6,
    })
end

-- Record at 60 Hz, the rate CombatService actually records at (it hooks
-- Heartbeat, not the nominal 0.1 s SampleInterval).
local function recordAt60Hz(core, playerId, duration)
    local steps = math.floor(duration * 60)
    for i = 0, steps do
        local t = i / 60
        core:Record(playerId, t, i * 0.1, 0, 0, 0)
    end
    return steps / 60
end

test("history stays a proper sequence and keeps a full 200 ms of samples at 60 Hz", function()
    local core = newCore()
    local newest = recordAt60Hz(core, 1, 1.0)
    local history = core.history[1]
    check(history ~= nil, "history recorded")
    for i = 2, #history do
        check(
            history[i].t > history[i - 1].t,
            ("samples must be ordered oldest->newest and hole-free (index %d)"):format(i)
        )
    end
    local cutoff = newest - core.WindowSeconds
    local retained = 0
    for _, sample in history do
        if sample.t >= cutoff - 1e-9 then
            retained += 1
        end
    end
    check(retained >= 12, ("only %d samples retained inside the 200 ms window (need >= 12 at 60 Hz)"):format(retained))
    check(history[1].t <= cutoff + 1 / 60 + 1e-9, "oldest retained sample sits inside the window")
end)

test("rewinding 200 ms back returns the sample from that instant, not a stale one", function()
    local core = newCore()
    local newest = recordAt60Hz(core, 1, 1.0)
    local fireTime = newest - 0.2
    local snap = core:GetSnapshotAt(1, fireTime)
    check(snap ~= nil, "no snapshot inside the rewind window")
    check(
        math.abs(snap.t - fireTime) <= 1 / 60 + 1e-9,
        ("rewind landed %d ms off the fire time"):format(math.round(math.abs(snap.t - fireTime) * 1000))
    )
end)

test("samples older than the window are pruned", function()
    local core = newCore()
    core:Record(1, 0, 0, 0, 0, 0)
    recordAt60Hz(core, 1, 1.2)
    for _, sample in core.history[1] do
        check(
            sample.t >= 1.2 - core.WindowSeconds - 1e-9,
            ("stale sample t=%s was retained"):format(tostring(sample.t))
        )
    end
    eq(core:GetSnapshotAt(1, 1.2 - 0.5), nil, "outside the window -> no guess")
end)

test("lag compensation: a 150 ms-old fire time hits the position the victim held then", function()
    local core = newCore()
    -- Victim runs along +X at 10 studs/s; record the last second at 60 Hz.
    for i = 0, 60 do
        core:Record(2, i / 60, i / 6, 0, 0, 0)
    end
    local newest = 1.0
    local fireTime = newest - 0.15
    local rewound = core:GetSnapshotAt(2, fireTime)
    check(rewound ~= nil, "no rewound snapshot")
    -- Aim at the rewound HEAD centre (RigProfile.R6 head offsetY = +1.5 above
    -- the recorded torso centre): the head band is what a rewound shot wins.
    local shooter = { x = 0, y = 1.5, z = -20 }
    local hitPoint = { x = rewound.x, y = rewound.y + 1.5, z = rewound.z }
    local dir = { x = hitPoint.x - shooter.x, y = hitPoint.y - shooter.y, z = hitPoint.z - shooter.z }

    local hit =
        core:ResolveRay(shooter.x, shooter.y, shooter.z, dir.x, dir.y, dir.z, 300, core:BuildCandidates(2, rewound))
    check(hit ~= nil, "shot at the rewound position missed the victim")
    eq(hit.region, Enums.HitRegion.Head, "hit region")

    -- Sanity: the same ray against the CURRENT position misses — that is the
    -- shot the server would wrongly resolve without lag compensation. (The
    -- victim has moved 1.5 studs, which is clear of every sphere: the head
    -- band is ±0.55, the torso ±1.15 and the arm spheres end at ±2.0.)
    local current = core:GetSnapshotAt(2, newest)
    check(current ~= nil, "current snapshot")
    local miss =
        core:ResolveRay(shooter.x, shooter.y, shooter.z, dir.x, dir.y, dir.z, 300, core:BuildCandidates(2, current))
    eq(miss, nil, "no-rewind ray should miss the moved victim")
end)

test("a window above the GDD hard cap of 200 ms is rejected", function()
    local ok, err = pcall(newCore, 0.25)
    eq(ok, false, "0.25 s window must not construct")
    check(tostring(err):find("200 ms") ~= nil, "error names the cap: " .. tostring(err))
end)

-- ==========================================================================
section("P2a — world raycast: cover stops bullets")
-- ==========================================================================

-- A 30-stud shooting lane along -Z: shooter (raider 101, the free Viper-9
-- sidearm) at the origin, victim (warden 106) down the lane. Both stand on the
-- same ground with their ROOT PIVOT — the recorded TORSO CENTRE — 3 studs up,
-- so a ray fired level at pivot height runs straight through the torso band,
-- and the head centre is 1.5 studs above it (RigProfile.R6). One Heartbeat at
-- the current instant records both positions.
local PIVOT_Y = 3.0 -- torso centre above the feet (RigProfile.TorsoCentreAboveFeetStuds)
local HEAD_Y = PIVOT_Y + 1.5 -- head centre (RigProfile.R6 head offsetY)
local LEGS_Y = PIVOT_Y - 2.0 -- leg/feet band (RigProfile.R6 leg offsets)
local function lane(rangeStuds)
    local ctx = freshAction()
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -rangeStuds)
    H.advance(0)
    return ctx
end

-- Fire level down -Z through the victim's TORSO band. Aiming at pivot height
-- matters: the pivot IS the torso centre (the Q1-3 fix — it used to be the
-- limbs sphere and the torso sat 1.15 studs above it).
local function fireAtTorso(shooterId, victimId)
    return H.fire(shooterId, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
end

test("a wall in the way turns the shot into a MISS_GEOMETRY with zero damage", function()
    lane(30)
    H.addWall("DockContainer", { 0, 3, -15 }, { 20, 12, 2 })
    local hpBefore = H.service("PlayerState"):GetHealth(106)

    local result = fireAtTorso(101, 106)

    eq(result.ok, true, "the shot itself is legal and resolves (it is a miss, not a refusal)")
    eq(result.hit, nil, "the wall stopped it")
    eq(result.reason, "MISS_GEOMETRY", "explicit, loggable reason")
    eq(result.blockedBy.name, "DockContainer", "the blocking geometry is named")
    eq(result.blockedBy.distance, 14, "block distance along the ray")
    eq(H.service("PlayerState"):GetHealth(106), hpBefore, "zero damage through cover")
end)

test("the same ray with the cover removed hits (the wall is what stopped it)", function()
    lane(30)
    local hpBefore = H.service("PlayerState"):GetHealth(106)

    -- Control: identical origin/direction, no geometry at all.
    local open = fireAtTorso(101, 106)
    eq(open.reason, nil, "an unobstructed shot is not reported as a miss")
    check(open.hit ~= nil, "control shot must hit")
    eq(open.hit.region, Enums.HitRegion.Torso, "the ray runs through the torso band")
    check(open.hit.distance > 28 and open.hit.distance < 29, "torso surface is ~28.9 studs out")

    -- Damage is exactly the config's answer for that range: the whole chain
    -- (config studs -> DamageModel -> PlayerHealth) is pinned to one number.
    -- `hit.distance` is rounded to 0.1 for the HUD while health is kept to 2
    -- decimals, so compare within one rounding step of the falloff slope.
    local expected = H.Shared.Weapons.DamageAtRange("Viper9", open.hit.distance)
    eq(open.damage, math.round(expected * 10) / 10, "damage matches the weapon config at range")
    local hpAfterOpen = H.service("PlayerState"):GetHealth(106)
    check(
        math.abs((hpBefore - hpAfterOpen) - expected) < 0.05,
        ("health lost %.4f but the config says %.4f at %s studs"):format(
            hpBefore - hpAfterOpen,
            expected,
            open.hit.distance
        )
    )

    -- Now the same shot with a container in the way.
    H.addWall("DockContainer", { 0, 3, -15 }, { 20, 12, 2 })
    H.advance(0.3) -- clear the Viper-9 fire-rate gate (240 RPM -> 0.25 s)
    local blocked = fireAtTorso(101, 106)
    eq(blocked.reason, "MISS_GEOMETRY", "the wall stops the identical shot")
    eq(blocked.hit, nil, "no hit through cover")
    eq(H.service("PlayerState"):GetHealth(106), hpAfterOpen, "no damage from the blocked shot")
end)

test("only cover NEARER than the victim blocks the shot", function()
    lane(30)

    -- Beyond the victim (z = -40): the shot reaches the victim first.
    H.addWall("FarPipe", { 0, 4, -40 }, { 10, 10, 2 })
    local past = fireAtTorso(101, 106)
    eq(past.reason, nil, "geometry beyond the victim must not block")
    check(past.hit ~= nil, "the victim is still hittable through the far geometry")

    -- Nearer than the victim's torso surface (28.85 studs): it stops the shot.
    -- The gantry's near face is 28 studs out, so the block distance is smaller.
    H.clearWalls()
    H.addWall("Gantry", { 0, 4, -28.5 }, { 10, 10, 1 })
    H.advance(0.3)
    local blocked = fireAtTorso(101, 106)
    eq(blocked.reason, "MISS_GEOMETRY", "cover nearer than the victim blocks")
    eq(blocked.hit, nil, "no hit")
end)

test("HitDetectionCore takes the world query as an injected seam (Logic stays DataModel-free)", function()
    -- Fix #1's shape: the geometry query is a PARAMETER, so cover is provable
    -- headlessly and nothing in Logic/ references Workspace.
    local core = newCore()
    core:Record(9, 1.0, 0, 3.0, -30, 0)
    local snap = core:GetSnapshotAt(9, 1.0)
    check(snap ~= nil, "snapshot")
    local candidates = core:BuildCandidates(9, snap)

    -- (a) No world installed at all: the module still resolves hits.
    local open = core:ResolveRay(0, PIVOT_Y, 0, 0, 0, -1, 300, candidates, nil)
    check(open ~= nil, "with no world query the shot reaches the target")
    eq(open.region, Enums.HitRegion.Torso, "torso")

    -- (b) A stub wall 15 studs out — a plain function, not Roblox geometry.
    local wall, block = core:ResolveRay(
        0,
        PIVOT_Y,
        0,
        0,
        0,
        -1,
        300,
        candidates,
        function(_, _, _, _, _, _, maxDistance)
            eq(maxDistance, 300, "the provider is handed the hitscan range")
            return { distance = 15, name = "FakeContainer" }
        end
    )
    eq(wall, nil, "the stub wall stops the bullet")
    eq(block.distance, 15, "block distance")
    eq(block.name, "FakeContainer", "the block carries a loggable name")

    -- (c) The same wall beyond the target does not block.
    local behind = core:ResolveRay(0, PIVOT_Y, 0, 0, 0, -1, 300, candidates, function()
        return { distance = 40, name = "FarWall" }
    end)
    check(behind ~= nil, "geometry beyond the target does not block the shot")
end)

test("weapon config is in studs and the rename changed no damage number", function()
    local Weapons = H.Shared.Weapons
    -- GDD §6.1 band numbers, unit of record = studs (WORKFLOW.md).
    eq(Weapons.Viper9.falloffStartStuds, 18, "Viper-9 full-damage band")
    eq(Weapons.Viper9.falloffEndStuds, 46, "Viper-9 min-damage band")
    eq(Weapons.CQB2.falloffStartStuds, 12, "CQB-2 full-damage band")
    eq(Weapons.CQB2.falloffEndStuds, 30, "CQB-2 min-damage band")
    eq(Weapons.ARC5.falloffStartStuds, 25, "ARC-5 full-damage band")
    eq(Weapons.ARC5.falloffEndStuds, 60, "ARC-5 min-damage band")

    eq(Weapons.DamageAtRange("Viper9", 18), 34, "Viper-9 body damage at full range")
    eq(Weapons.DamageAtRange("Viper9", 32), 30, "Viper-9 half-way through falloff")
    eq(Weapons.DamageAtRange("Viper9", 46), 26, "Viper-9 body damage at min range")
    eq(Weapons.DamageAtRange("CQB2", 12), 24, "CQB-2 body damage at full range")
    eq(Weapons.DamageAtRange("CQB2", 30), 16, "CQB-2 body damage at min range")
    eq(Weapons.DamageAtRange("ARC5", 25), 30, "ARC-5 body damage at full range")
    eq(Weapons.DamageAtRange("ARC5", 60), 22, "ARC-5 body damage at min range")
    eq(Weapons.DamageAtRange("Longshot", 57), 62, "Longshot is flat 62 across the whole map")

    -- A field name must never lie about its unit again.
    local src = H.readSource("src/shared/Config/Weapons.lua")
    for _, bad in { "falloffStartM", "falloffEndM", "effectiveRangeM" } do
        check(src:find(bad) == nil, "Weapons.lua still names " .. bad .. " (the unit of record is studs)")
    end
end)

-- ==========================================================================
section("P2a — per-client hit feedback (never broadcast)")
-- ==========================================================================

test("a hit tells the shooter and the victim, and nobody else", function()
    lane(30)
    local log = H.spyCombat()
    local hpBefore = H.service("PlayerState"):GetHealth(106)

    local result = fireAtTorso(101, 106)
    check(result.hit ~= nil, "the shot must hit for this test to mean anything")

    -- The shooter: the hitmarker and the shot resolution — exactly two signals.
    deepEq(H.signalsFor(log, 101), { "HitConfirmed", "ShotResolved" }, "the shooter's signals")
    local confirm = H.payloadFor(log, 101, "HitConfirmed")
    eq(confirm.victimId, 106, "the hitmarker names the victim")
    eq(confirm.region, Enums.HitRegion.Torso, "the hitmarker names the region")
    eq(confirm.damage, result.damage, "the hitmarker carries the damage dealt")
    eq(confirm.lethal, false, "a 30-stud torso hit is not lethal")
    eq(H.payloadFor(log, 101, "ShotResolved").hit.id, 106, "the shot resolution names the victim")

    -- The victim: their OWN damage and resulting health, from the server's
    -- authoritative numbers.
    deepEq(H.signalsFor(log, 106), { "DamageTaken" }, "the victim's signals")
    local taken = H.payloadFor(log, 106, "DamageTaken")
    eq(taken.attackerId, 101, "the victim learns who shot them")
    eq(taken.weaponId, "Viper9", "the victim learns what shot them")
    eq(taken.damage, result.damage, "the victim's damage is the server's number")
    eq(taken.hp, H.service("PlayerState"):GetHealth(106), "the victim's hp is the authoritative hp")
    eq(taken.maxHp, Constants.MaxHealth, "the victim's max hp")
    eq(math.round((hpBefore - taken.hp) * 10) / 10, result.damage, "health lost matches the damage dealt")

    -- Nobody else was told anything about this shot, and nothing was broadcast.
    deepEq(H.recipients(log), { 101, 106 }, "only the two players involved were told")
    eq(#log.broadcast, 0, "no hit feedback was broadcast to all clients")
end)

test("a shot stopped by cover tells the shooter only — the victim hears nothing", function()
    lane(30)
    H.addWall("DockContainer", { 0, 3, -15 }, { 20, 12, 2 })
    local log = H.spyCombat()
    local hpBefore = H.service("PlayerState"):GetHealth(106)

    local result = fireAtTorso(101, 106)
    eq(result.reason, "MISS_GEOMETRY", "the shot is blocked")

    deepEq(H.signalsFor(log, 101), { "ShotResolved" }, "the shooter still gets their shot resolution")
    eq(H.payloadFor(log, 101, "ShotResolved").reason, "MISS_GEOMETRY", "carrying the miss reason")
    eq(H.payloadFor(log, 101, "ShotResolved").blockedBy.name, "DockContainer", "and the blocker")
    eq(H.count(H.signalsFor(log, 106)), 0, "the victim is not told about a shot that hit a wall")
    deepEq(H.recipients(log), { 101 }, "only the shooter was told")
    eq(#log.broadcast, 0, "no broadcast")
    eq(H.service("PlayerState"):GetHealth(106), hpBefore, "no damage")
end)

test("a clean miss with nothing in the way stays private to the shooter", function()
    lane(30)
    local log = H.spyCombat()

    -- Three studs to the side of the victim's lane, parallel to it: the ray
    -- reaches max range in open air, clear of every sphere in RigProfile.R6
    -- (torso ±1.15, arm spheres out to ±2.0 around x = ±1.5, legs ±0.5 ±0.55).
    local miss = H.fire(101, "Viper9", { x = 3, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(miss.ok, true, "the shot resolves")
    eq(miss.reason, "MISS", "clean-miss reason")
    eq(miss.hit, nil, "no hit")
    eq(miss.blockedBy, nil, "nothing blocked it")
    deepEq(H.signalsFor(log, 101), { "ShotResolved" }, "the shooter's signals")
    eq(H.count(H.signalsFor(log, 106)), 0, "the victim hears nothing about a miss on someone else")
    deepEq(H.recipients(log), { 101 }, "only the shooter was told")
    eq(#log.broadcast, 0, "no broadcast")
end)

-- ==========================================================================
section("P2a — lag-compensation window boundary (server clock, ~200 ms)")
-- ==========================================================================

test("the window is inclusive at 200 ms: that shot resolves against the rewound position", function()
    freshAction()
    H.setCharacter(101, 0, 3, 0) -- shooter, facing -Z
    H.setCharacter(106, 0, 3, -30) -- victim at the far end of the lane
    H.advance(0) -- t = 20.0 : both positions recorded
    local fireTime = H.serverNow()

    -- The victim steps 12 studs sideways, then we fire at where they WERE.
    H.setCharacter(106, 12, 3, -30)
    H.advance(Constants.LagCompensationWindowMs / 1000) -- t = 20.2, one full window later

    local origin, dir = { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 }
    local atBoundary = H.fire(101, "Viper9", origin, dir, fireTime)
    check(
        atBoundary.ok,
        "a 200 ms-old fire time is accepted (the window is inclusive): " .. tostring(atBoundary.reason)
    )
    check(atBoundary.hit ~= nil, "it resolved against the position the victim held 200 ms ago")
    eq(atBoundary.hit.region, Enums.HitRegion.Torso, "the rewound torso was hit")

    -- Same ray at the CURRENT instant: the victim has left that spot, so the
    -- shot misses. This is exactly the shot that needs the rewind to land.
    H.advance(0.3) -- past the Viper-9 fire-rate gate (240 RPM -> 0.25 s)
    local nowShot = H.fire(101, "Viper9", origin, dir)
    eq(nowShot.hit, nil, "without the rewind the identical shot misses")
    eq(nowShot.reason, "MISS", "clean miss")
end)

test("a fire time beyond the window is rejected with an explicit reason and no effect", function()
    freshAction()
    H.setCharacter(101, 0, 3, 0)
    H.setCharacter(106, 0, 3, -30)
    H.advance(0) -- t = 20.0
    local fireTime = H.serverNow()
    H.advance(0.25) -- t = 20.25 : the shot claims to be 250 ms old

    local log = H.spyCombat()
    local hpBefore = H.service("PlayerState"):GetHealth(106)
    local result = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 }, fireTime)

    eq(result.ok, false, "a shot older than the window is refused, not guessed")
    eq(result.reason, "STALE_FIRE_TIME", "explicit reason")
    eq(result.ageMs, 250, "the reported age in ms")
    eq(result.hit, nil, "a refused shot has no hit")
    eq(H.service("PlayerState"):GetHealth(106), hpBefore, "no damage from a refused shot")
    deepEq(H.recipients(log), {}, "nobody is told about a refused shot")
end)

test("a fire time far in the future is refused too (clock-skew guard)", function()
    freshAction()
    H.setCharacter(101, 0, 3, 0)
    H.setCharacter(106, 0, 3, -30)
    H.advance(0)

    local result = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 }, H.serverNow() + 1.0)
    eq(result.ok, false, "refused")
    eq(result.reason, "FUTURE_FIRE_TIME", "explicit reason")
end)

test("the retention cutoff keeps a sample exactly one window old (Logic)", function()
    local core = newCore()
    core:Record(1, 1.0, 0, 0, 0, 0) -- exactly 200 ms before the newest sample
    core:Record(1, 1.2, 0, 0, 0, 0)
    eq(#core.history[1], 2, "the sample exactly one window old is retained")
    eq(core.history[1][1].t, 1.0, "oldest retained sample")

    core:Record(1, 1.201, 0, 0, 0, 0) -- drift one millisecond further
    eq(#core.history[1], 2, "a sample beyond the window is pruned")
    eq(core.history[1][1].t, 1.2, "the new oldest retained sample")
end)

-- ==========================================================================
section("B4 — players joining / leaving mid-round")
-- ==========================================================================

test("duplicate elimination reports for one player count once", function()
    local ctx = freshAction()
    local match = H.service("Match")
    for _ = 1, 5 do
        match:ReportPlayerEliminated(ctx.raiders[1])
    end
    H.flush()
    eq(match:GetPhase(), Enums.Phase.Action, "round still live: 4 raiders are alive")
    local snapshot = H.snapshot()
    eq(snapshot.aliveCounts.Raiders, 4, "alive raiders")
    eq(snapshot.aliveCounts.Wardens, 5, "alive wardens")
end)

test("a player leaving mid-round is uncounted: the team can still be eliminated", function()
    local ctx = freshAction()
    local match = H.service("Match")
    H.players:Remove(ctx.players[1]) -- raider 101 leaves during ACTION
    H.flush()
    eq(H.snapshot().aliveCounts.Raiders, 4, "leaving player stops being alive")

    killAll({ 102, 103, 104, 105 })
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "the last living raider's death ends the round")
    eq(H.snapshot().scores.Wardens, 1, "wardens take the round")
    eq(lastHistory(H.snapshot().roundHistory).reason, Enums.RoundEndReason.TeamEliminated, "elimination, not a timeout")
end)

test("the last living player leaving ends the round for the other team", function()
    local ctx = freshAction()
    local match = H.service("Match")
    killAll({ 102, 103, 104, 105 })
    eq(match:GetPhase(), Enums.Phase.Action, "one raider left")
    H.players:Remove(ctx.players[1]) -- the survivor disconnects
    H.flush()
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "round resolved")
    eq(H.snapshot().scores.Wardens, 1, "wardens win")
end)

test("a mid-round joiner fills the open slot and counts as alive", function()
    local ctx = freshAction()
    local match = H.service("Match")
    H.players:Remove(ctx.players[5]) -- raider 105 leaves; the slot opens
    H.flush()
    eq(H.snapshot().aliveCounts.Raiders, 4, "alive after the leave")

    local latecomer = H.players:Add(111)
    H.flush()
    eq(match:GetPlayerTeam(111), "Raiders", "substituted into the understaffed team")
    eq(H.snapshot().aliveCounts.Raiders, 5, "joiner counts as alive")

    killAll({ 101, 102, 103, 104, 111 })
    eq(match:GetPhase(), Enums.Phase.RoundEnd, "all five living raiders are gone")
    eq(H.snapshot().scores.Wardens, 1, "wardens win the round")
end)

test("a mid-round joiner with no free slot spectates and does not join the alive count", function()
    local ctx = freshAction()
    H.players:Add(112)
    H.flush()
    eq(H.service("Match"):GetPlayerRole(112), Enums.Role.Spectator, "spectator seat")
    eq(H.snapshot().aliveCounts.Wardens, 5, "alive count untouched")
    eq(#H.snapshot().teams.Wardens, 5, "roster untouched")
    check(ctx.wardens ~= nil, "ctx")
end)

test("leaving mid-round leaves no stale roster, credit or health state", function()
    local ctx = freshAction()
    local match = H.service("Match")
    local economy = H.service("Economy")
    local playerState = H.service("PlayerState")
    local leaver = ctx.players[1]

    H.players:Remove(leaver)
    H.flush()

    eq(match:GetPlayerTeam(101), nil, "roster entry removed")
    eq(match:GetPlayerRole(101), nil, "role removed")
    local balances = economy.Client.Credits:Get()
    eq(balances[101], nil, "no ghost credit entry for the departed player")
    eq(H.count(balances), 9, "nine players left in the ledger")
    eq(playerState:GetHealth(101), nil, "health entry removed")
    eq(H.count(H.snapshot().teams.Raiders), 4, "snapshot roster updated")
end)

test("a round-ending leave still settles the players who stayed", function()
    local ctx = freshAction()
    local economy = H.service("Economy")
    killAll({ 102, 103, 104, 105 })
    H.players:Remove(ctx.players[1]) -- the last living raider leaves mid-round
    H.flush() -- settlement runs after the leave

    local balances = economy.Client.Credits:Get()
    eq(balances[101], nil, "departed player is not paid by the settlement")
    for _, id in { 106, 107, 108, 109, 110 } do
        eq(balances[id], 3000, ("warden %d paid the round win"):format(id))
    end
    eq(H.count(balances), 9, "ledger holds exactly the nine connected players")
end)

test("a leave during the buy phase is reflected when the round starts", function()
    H.boot()
    local players = H.joinPlayers(101, 10)
    H.players:Remove(players[1])
    H.flush()
    eq(H.snapshot().teams.Raiders[1] == nil, false, "roster readable")
    eq(#H.snapshot().teams.Raiders, 4, "four raiders remain")
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round starts 4v5 (a team may play short §4)")
    eq(H.snapshot().aliveCounts.Raiders, 4, "alive count matches the roster")
    eq(H.snapshot().aliveCounts.Wardens, 5, "alive count matches the roster")
end)

test("a team emptied during the buy phase does not inherit its last alive count", function()
    local ctx = freshAction()
    -- Play round 1 out so aliveCounts holds a real, non-zero raider count.
    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(H.snapshot().aliveCounts.Raiders, 5, "the raiders who won round 1 are all alive")

    -- Every raider leaves before the round goes live.
    for index = 1, 5 do
        H.players:Remove(ctx.players[index])
    end
    H.flush()
    H.advance(Constants.BuyPhaseDuration)

    local snapshot = H.snapshot()
    eq(snapshot.phase, Enums.Phase.Action, "round 2 is live")
    eq(H.count(snapshot.teams.Raiders), 0, "no raiders are rostered")
    -- Regression: the count used to be left at 5 (the previous round's value,
    -- assigned only for teams that still had a roster entry), so the round
    -- could never resolve — no living raider existed to eliminate.
    eq(snapshot.aliveCounts.Raiders, 0, "an empty team has no living players")
    eq(snapshot.aliveCounts.Wardens, 5, "the wardens who stayed are alive")

    H.advance(Constants.RoundDuration)
    eq(H.snapshot().phase, Enums.Phase.RoundEnd, "the empty-team round still resolves")
    eq(lastHistory(H.snapshot().roundHistory).reason, Enums.RoundEndReason.TimeExpiredNotPlanted, "on the round timer")
end)

-- ==========================================================================
section("P2B — join race: a player already in the game when KnitStart runs")
-- ==========================================================================

-- Knit task.spawns every service's KnitStart after all KnitInit calls resolve
-- (KnitServer.lua:445-454), so in Studio Play the local player is already in
-- Players:GetPlayers() when MatchService connects PlayerAdded. Without the
-- catch-up loop that player was never seated: no roster entry, no ledger, no
-- health -> he could not buy, could not be credited and could not be shot
-- (gdd/spawn-and-boot-audit.md Q1-4). `preJoinPlayers` models exactly that.

test("an early joiner is seated, ledger-registered and registered for the round", function()
    -- Six early joiners so the slate covers both teams (slots fill Raiders
    -- first, so 101-105 are Raiders and 106 is the first Warden).
    local ok, err = H.boot({ preJoinPlayers = 6 })
    check(ok, "server boot failed: " .. tostring(err))
    local match = H.service("Match")
    local economy = H.service("Economy")
    local playerState = H.service("PlayerState")

    -- Seat: the roster entry every later system keys off.
    eq(match:GetPlayerTeam(101), Constants.Teams.Raiders, "first early joiner holds a raider seat")
    eq(match:GetPlayerRole(101), Enums.Role.Raider, "role")
    eq(match:GetPlayerTeam(106), Constants.Teams.Wardens, "sixth early joiner holds a warden seat")
    eq(match:GetPlayerRole(106), Enums.Role.Warden, "role")

    -- Ledger: he can be credited and he can buy.
    eq(economy:GetBalance(101), 0, "ledger entry exists (pistol round starts at 0 credits)")
    eq(economy:GetLoadout(101).sidearm, "Viper9", "free sidearm issued to an early joiner")
    local balances = economy.Client.Credits:Get()
    eq(H.count(balances), 6, "the credits property carries every early joiner")

    -- Health: he can be shot.
    eq(playerState:IsAlive(101), true, "health entry registered: the early joiner is shootable")
    eq(playerState:GetHealth(101), Constants.MaxHealth, "full health")

    local snapshot = H.snapshot()
    eq(H.count(snapshot.teams.Raiders), 5, "snapshot roster carries the early joiners")
    eq(H.count(snapshot.teams.Wardens), 1, "and the one warden")
    eq(snapshot.phase, Enums.Phase.Lobby, "six of ten players: the lobby is still filling")
end)

test("every player is seated exactly once, early or late", function()
    H.boot({ preJoinPlayers = 1 })
    H.players:Add(102) -- a late joiner through the real PlayerAdded path
    H.flush()
    local balances = H.service("Economy").Client.Credits:Get()
    eq(H.count(balances), 2, "one ledger entry per player")
    eq(H.service("Match"):GetPlayerTeam(101), Constants.Teams.Raiders, "early joiner's seat")
    eq(H.service("Match"):GetPlayerTeam(102), Constants.Teams.Raiders, "late joiner's seat")
    eq(H.service("PlayerState"):IsAlive(101), true, "early joiner alive")
    eq(H.service("PlayerState"):IsAlive(102), true, "late joiner alive")
end)

test("the early joiner is a live target: a shot on him resolves as a hit, not DEAD", function()
    H.boot({ preJoinPlayers = 1 })
    H.joinPlayers(102, 9) -- nine later joiners fill the lobby -> the match starts
    H.advance(Constants.BuyPhaseDuration)
    local match = H.service("Match")
    eq(match:IsActionPhase(), true, "the match starts with the early joiner in it")
    eq(match:GetPlayerTeam(101), Constants.Teams.Raiders, "the early joiner's seat survives the fill")
    eq(match:GetPlayerTeam(106), Constants.Teams.Wardens, "warden 106 is the shooter (no friendly fire)")

    -- The 30-stud lane the cover cases use: warden 106 shoots down -Z at the
    -- early-joining raider 101 at the far end.
    H.setCharacter(106, 0, 3, 0)
    H.setCharacter(101, 0, 3, -30)
    H.advance(0)
    local hpBefore = H.service("PlayerState"):GetHealth(101)
    local shot = H.fire(106, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })

    eq(shot.ok, true, "the shot is legal (not refused for a dead/unknown shooter)")
    check(shot.hit ~= nil, "the shot must land on the early joiner: " .. tostring(shot.reason))
    eq(shot.hit.id, 101, "the early joiner is the one who took the hit")
    eq(shot.hit.region, Enums.HitRegion.Torso, "torso band")
    check(H.service("PlayerState"):GetHealth(101) < hpBefore, "damage went through the health authority")
end)

-- ==========================================================================
section("P2B — client boot: MatchController starts on the client")
-- ==========================================================================

-- On the client the reflected service object carries the Client signals
-- DIRECTLY (KnitClient.BuildService -> ClientComm:BuildObject); `.Client` is the
-- SERVER idiom and is nil there. Indexing it threw inside KnitInit,
-- init.client.lua's :catch(warn) swallowed the boot promise, so KnitStart never
-- ran: no FetchMatchState snapshot and no 5 s ReportActive keepalive — which is
-- also why an idle player was demoted to spectator after 60 s (Q2-1, Q4-3).

-- The UI event contract (README / alpha-ui-spec): every signal the controller
-- must re-emit on the EventBus.
local CLIENT_SIGNAL_NAMES = {
    { "Match", "PhaseChanged" },
    { "Match", "PlayerJoined" },
    { "Match", "PlayerLeft" },
    { "Match", "MatchStarted" },
    { "Match", "BuyPhaseStarted" },
    { "Match", "BuyPhaseEnded" },
    { "Match", "RoundStarted" },
    { "Match", "RoundEnded" },
    { "Match", "ScoreUpdated" },
    { "Match", "MatchEnded" },
    { "Match", "PlayerEliminated" },
    { "Match", "PlayerDemotedToSpectator" },
    { "Match", "RematchVoteUpdated" },
    { "Economy", "CreditsChanged" },
    { "Combat", "HitConfirmed" },
}

test("the client tree boots: every controller's KnitInit resolves", function()
    local client = H.bootClient({ server = { preJoinPlayers = 1 } })
    check(client.bootOk, "init.client.lua failed to run: " .. tostring(client.bootErr))
    check(client.initError == nil, "a controller's KnitInit errored: " .. tostring(client.initError))

    -- The negative control that makes the case meaningful: the client service
    -- object has NO `.Client` field — indexing it is the defect itself.
    local reflected = client.knit.GetService("Match")
    eq(reflected.Client, nil, "the client service carries its signals directly, with no .Client proxy")
    eq(type(reflected.PhaseChanged.Connect), "function", "PhaseChanged is a signal on the service object")
    -- The remote method shape Knit really gives the client: a FUNCTION returning a
    -- Promise (docs/services.md:165). The old check asserted an `:InvokeAsync`
    -- field, which does not exist -- that wrong shape is what let every client
    -- call in the game throw in Studio while the suite stayed green.
    eq(type(reflected.FetchMatchState), "function", "remote methods are plain functions on the service object")
    eq(
        type(reflected.FetchMatchState().await),
        "function",
        "a remote method returns a promise (Knit's ServicePromises default)"
    )
end)

test("the controller subscribes to every service signal through the client idiom", function()
    local seen = {}
    local client = H.bootClient({
        server = { preJoinPlayers = 1 },
        beforeFlush = function(self)
            for _, entry in CLIENT_SIGNAL_NAMES do
                seen[entry[2]] = 0
                self.eventBus.Subscribe(entry[2], function()
                    seen[entry[2]] += 1
                end)
            end
        end,
    })
    check(client.initError == nil, "KnitInit errored, so nothing was subscribed: " .. tostring(client.initError))

    -- Fire each signal from the SERVER, the way the game does.
    for _, entry in CLIENT_SIGNAL_NAMES do
        H.service(entry[1]).Client[entry[2]]:Fire({ event = entry[2] })
    end
    H.flush()

    for _, entry in CLIENT_SIGNAL_NAMES do
        eq(seen[entry[2]], 1, entry[1] .. "." .. entry[2] .. " must reach the EventBus exactly once")
    end
end)

test("KnitStart runs: the snapshot is fetched and the 5 s keepalive reports active", function()
    local snapshot = nil
    local client = H.bootClient({
        server = { preJoinPlayers = 1 },
        beforeFlush = function(self)
            self.eventBus.Subscribe("MatchSnapshot", function(payload)
                snapshot = payload
            end)
        end,
    })
    check(client.initError == nil, "KnitInit errored, so KnitStart never ran: " .. tostring(client.initError))
    check(snapshot ~= nil, "no MatchSnapshot: the controller's KnitStart never ran")
    eq(snapshot.phase, Enums.Phase.Lobby, "the snapshot is the server's authoritative state")
    eq(snapshot.round, 0, "round")
    deepEq(snapshot.teams.Raiders, { 101 }, "and it carries this player's own seat")

    -- The keepalive: `while true do task.wait(5)` -> Match:ReportActive, which
    -- resets the server's AFK timer (that is the Q4-3 fix).
    local before = #client.calls
    H.wakeParked()
    local called = false
    for index = before + 1, #client.calls do
        if client.calls[index] == "Match:ReportActive" then
            called = true
        end
    end
    check(called, "the keepalive never called Match:ReportActive (calls: " .. table.concat(client.calls, ", ") .. ")")
end)

-- ==========================================================================
section("P2B — round start state, match #2 included")
-- ==========================================================================

-- MatchEnded wipes the health registry AND the ledger match-scoped (§5.3) and
-- the FSM returns to LOBBY, so re-registering only on RoundEnded left round 1
-- of match #2 with no live entries: every shot came back DEAD
-- (CombatService:168-170), and with no re-issued free sidearm it also came back
-- NOT_OWNED while every balance was 0 (Q4-5). The round-start hook now runs on
-- the phase a round actually begins in.

test("match #2 round 1 is live: every seat has health and a shootable loadout", function()
    local ctx = freshAction()
    local match = H.service("Match")
    local economy = H.service("Economy")
    local playerState = H.service("PlayerState")

    playRounds(ctx.wardens, Constants.WinScore) -- the raiders take the match
    H.flush()
    eq(match:GetPhase(), Enums.Phase.Lobby, "match #1 is over")
    eq(playerState:GetHealth(101), nil, "MatchEnded wipes the health registry (§5.3)")
    eq(H.count(economy.Client.Credits:Get()), 0, "and the credits (§5.3)")

    for _, player in ctx.players do
        match.Client:RequestRematchVote(player)
    end
    H.flush()
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "match #2 round 1 starts in the buy phase")

    -- The seat state the round needs: a live entry for every rostered player...
    for id = 101, 110 do
        eq(playerState:IsAlive(id), true, ("player %d has a live entry for match #2 round 1"):format(id))
        eq(playerState:GetHealth(id), Constants.MaxHealth, ("player %d is at full health"):format(id))
    end
    -- ...and the free loadout §5.3 issues every round (credits are 0 here, so
    -- without it nobody could shoot at all).
    eq(economy:GetLoadout(101).sidearm, "Viper9", "the free sidearm is re-issued for match #2")

    -- And the whole chain works: a warden shoots a raider in match #2 round 1.
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "match #2 round 1 is in action")
    H.setCharacter(106, 0, 3, 0)
    H.setCharacter(101, 0, 3, -30)
    H.advance(0)
    local hpBefore = playerState:GetHealth(101)
    local shot = H.fire(106, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(shot.ok, true, "the shot is accepted (not DEAD / NOT_OWNED): " .. tostring(shot.reason))
    check(shot.hit ~= nil, "and it lands: " .. tostring(shot.reason))
    eq(shot.hit.id, 101, "on the raider")
    check(playerState:GetHealth(101) < hpBefore, "damage is applied through the health authority")
end)

-- ==========================================================================
section("P2B — AlphaRun: one source of run numbers")
-- ==========================================================================

-- The Alpha overlay is the single source of the run numbers (plan §1/§5, and
-- the ruling in gdd/weapons-tranche-readiness-notes.md §14). It must be
-- reachable from BOTH the tree the server boots and the suite: a config the
-- harness cannot see is a config the tests cannot guard.

test("the Alpha overlay is the run the plan and the contract agree on", function()
    local AlphaRun = H.Shared.AlphaRun
    eq(AlphaRun.Enabled, true, "the Alpha overlay is on")
    eq(AlphaRun.Overrides.TeamSize, 2, "TeamSize")
    eq(AlphaRun.Overrides.PlayersToStart, 1, "PlayersToStart (practice start)")
    eq(AlphaRun.Overrides.WinScore, 3, "WinScore")
    eq(AlphaRun.Overrides.MaxRounds, 5, "MaxRounds")
    eq(AlphaRun.Overrides.SideSwapAfterRound, 2, "side swap after round 2")
    for key in AlphaRun.Overrides do
        check(AlphaRun.AllowedFields[key] == true, key .. " is not declared overridable (a silent no-op override)")
        check(Constants[key] ~= nil, key .. " is not a field of the GDD baseline")
    end
end)

test("RunConfig applies the overlay, and the one switch restores the GDD run", function()
    local RunConfig = H.Shared.RunConfig
    local alpha = RunConfig.resolve(Constants, H.Shared.AlphaRun)
    eq(alpha.TeamSize, 2, "TeamSize")
    eq(alpha.PlayersToStart, 1, "PlayersToStart")
    eq(alpha.WinScore, 3, "WinScore")
    eq(alpha.MaxRounds, 5, "MaxRounds")
    eq(alpha.SideSwapAfterRound, 2, "SideSwapAfterRound")
    eq(alpha.BuyPhaseDuration, Constants.BuyPhaseDuration, "everything not overridden is the baseline")
    eq(alpha.Teams.Raiders, Constants.Teams.Raiders, "nested tables survive the merge")
    check(alpha ~= Constants, "a resolved run is a copy — the baseline must never be mutated")
    eq(Constants.TeamSize, 5, "the GDD baseline is untouched by the overlay")

    local off = RunConfig.resolve(Constants, { Enabled = false, Overrides = alpha })
    eq(off.TeamSize, Constants.TeamSize, "Enabled = false restores the GDD run")
    eq(off.WinScore, Constants.WinScore, "with no code change")

    local ok, err = pcall(RunConfig.resolve, Constants, { Enabled = true, Overrides = { NotARunNumber = 1 } })
    eq(ok, false, "a typo'd override must fail loudly, not silently do nothing")
    check(tostring(err):find("NotARunNumber") ~= nil, "the error names the key: " .. tostring(err))
end)

test("the server plays the Alpha run: 2v2 from four players, decided at 3 rounds", function()
    local ok, err = H.boot({ runConfig = "alpha" })
    check(ok, "server boot failed under the Alpha run: " .. tostring(err))
    H.joinPlayers(101, 4)
    H.advance(Constants.BuyPhaseDuration)
    local match = H.service("Match")
    eq(match:IsActionPhase(), true, "four players are enough to start under TeamSize 2")
    local snapshot = H.snapshot()
    eq(#snapshot.teams.Raiders, 2, "raiders")
    eq(#snapshot.teams.Wardens, 2, "wardens")
    eq(snapshot.spectators, 0, "nobody left over")
    eq(snapshot.round, 1, "round 1")

    -- The FSM reads the Alpha side-swap round (2), not the GDD's 7.
    local alpha = H.Shared.RunConfig.resolve(Constants, H.Shared.AlphaRun)
    local sm = H.Logic.MatchStateMachine.new({ Constants = alpha, Enums = Enums })
    eq(sm:GetSide(Constants.Teams.Raiders, 2), Enums.Side.Attack, "round 2: raiders still attack")
    eq(sm:GetSide(Constants.Teams.Raiders, 3), Enums.Side.Defend, "round 3: the sides have swapped")

    -- The match itself: raiders win the first three rounds.
    local ended = nil
    match.Client.MatchEnded:Connect(function(payload)
        ended = payload
    end)
    killAll({ 103, 104 }) -- round 1 (already in ACTION)
    H.advance(Constants.RoundEndPause)
    playRounds({ 103, 104 }, 2) -- rounds 2 and 3
    check(ended ~= nil, "MatchEnded fired")
    eq(ended.winnerTeam, Constants.Teams.Raiders, "winner")
    eq(ended.raiders, 3, "the match is decided at the Alpha WinScore of 3")
    eq(ended.roundsPlayed, 3, "three rounds played")
    eq(match:GetPhase(), Enums.Phase.Lobby, "back to the lobby")
end)

-- ==========================================================================
section("A3a — the hit frame (RigProfile, torso-centre recording)")
-- ==========================================================================

-- Q1-3 (gdd/spawn-and-boot-audit.md): the recorder writes the character PIVOT
-- (the root part centre = the torso centre, ~3 studs above the feet) while the
-- old RegionDefaults placed the head 3.0 studs ABOVE that point — a phantom
-- head ~6 studs up. Chest shots hit nothing; "headshots" aimed at the sky.
-- One rig profile now owns every offset, in the frame the recorder writes.

test("the rig profile is torso-centre-relative and every region is a live enum", function()
    local RigProfile = H.Shared.RigProfile
    local R6 = RigProfile.R6
    check(type(R6) == "table" and type(R6.regions) == "table", "R6 profile present")

    -- Every region key must be a real Enums.HitRegion value, or a hit could be
    -- resolved against a band the damage model has never heard of.
    local known = {}
    for _, region in Enums.HitRegion do
        known[region] = true
    end

    local counts = { head = 0, torso = 0, limbs = 0 }
    local armOffsets, legOffsets = {}, {}
    for _, row in R6.regions do
        check(known[row.region], "unknown region " .. tostring(row.region))
        check(type(row.radius) == "number" and row.radius > 0, "region needs a radius")
        check(type(row.offsetY) == "number", "region needs offsetY")
        if row.region == Enums.HitRegion.Head then
            counts.head += 1
            eq(row.offsetY, 1.5, "head centre is 1.5 studs above the recorded torso centre")
        elseif row.region == Enums.HitRegion.Torso then
            counts.torso += 1
            eq(row.offsetY, 0, "torso centre IS the recorded point")
        else
            counts.limbs += 1
            if row.offsetY == 0 then
                table.insert(armOffsets, row.offsetX)
            elseif row.offsetY == -2.0 then
                table.insert(legOffsets, row.offsetX)
            end
        end
    end
    eq(counts.head, 1, "one head sphere")
    eq(counts.torso, 1, "one torso sphere")
    eq(counts.limbs, 4, "four limb spheres (arms + legs), not one unhittable dot")
    deepEq(H.sortedIds(armOffsets), { -1.5, 1.5 }, "arms sit at the shoulders")
    deepEq(H.sortedIds(legOffsets), { -0.5, 0.5 }, "legs sit under the torso")

    -- The frame itself: torso centre 3 studs above the feet, so the head centre
    -- is 4.5 studs up (a real standing head top is ~5.5 — art spec §2).
    eq(RigProfile.TorsoCentreAboveFeetStuds, 3.0, "torso centre height")
    eq(RigProfile.TorsoCentreAboveFeetStuds + 1.5, 4.5, "head centre above the feet")

    -- The recorded frame is the pivot, unchanged: GetPivot().Position IS the
    -- torso centre for a stock rig, and this conversion is where that is said.
    local centre = RigProfile.TorsoCentreFromPivot({ X = 1, Y = 2, Z = 3 })
    eq(centre.x, 1, "x")
    eq(centre.y, 2, "y (no vertical correction is invented here)")
    eq(centre.z, 3, "z")

    -- Dummies are built to the same frame (plan §1), so they must not drift.
    eq(#RigProfile.Dummy.regions, #R6.regions, "the dummy rig has the same bands")
    eq(RigProfile.Dummy.regions[1].offsetY, 1.5, "dummy head offset matches the player rig")
end)

test("HitDetectionCore refuses to build hitboxes without a rig profile", function()
    local ok, err = pcall(H.Logic.HitDetectionCore.new, {
        WindowSeconds = Constants.LagCompensationWindowMs / 1000,
        SampleInterval = Constants.LagCompensationSampleInterval,
        Enums = Enums,
    })
    eq(ok, false, "a missing rig profile must fail loudly, not resolve against untuned hitboxes")
    check(tostring(err):find("RegionProfile") ~= nil, "the error names the missing config: " .. tostring(err))

    local bad = pcall(H.Logic.HitDetectionCore.new, {
        WindowSeconds = Constants.LagCompensationWindowMs / 1000,
        SampleInterval = Constants.LagCompensationSampleInterval,
        Enums = Enums,
        RegionProfile = { name = "Typo", regions = { { region = "HED", offsetY = 1.5, radius = 0.55 } } },
    })
    eq(bad, false, "a typo'd region name must fail loudly")
end)

test("chest, head and leg shots land in the right band — and the phantom head is gone", function()
    -- (1) The Q1-3 regression itself: the old rig put the head sphere 3.0 studs
    -- above the pivot. Nothing is there in the real rig, so that shot is a MISS.
    lane(30)
    local phantom = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y + 3.0, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(phantom.hit, nil, "the phantom head at pivot + 3.0 does not exist")
    eq(phantom.reason, "MISS", "it is a clean miss, not a hit on a body part")

    -- (2) Leg band.
    H.advance(0.3)
    local legs = H.fire(101, "Viper9", { x = 0, y = LEGS_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    check(legs.hit ~= nil, "a low shot must hit the legs: " .. tostring(legs.reason))
    eq(legs.hit.region, Enums.HitRegion.Limbs, "leg band")
    local legsExpected = H.Shared.Weapons.DamageAtRange("Viper9", legs.hit.distance) * H.Shared.Combat.LimbMultiplier
    eq(legs.damage, math.round(legsExpected * 10) / 10, "limb damage is the config number x the limb multiplier")

    -- (3) Chest band: the shot the owner will take most often.
    H.advance(0.3)
    local chest = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    check(chest.hit ~= nil, "a chest-height shot must hit the torso: " .. tostring(chest.reason))
    eq(chest.hit.region, Enums.HitRegion.Torso, "torso band")
    check(chest.hit.distance > 28 and chest.hit.distance < 29, "torso surface is ~28.9 studs out")

    -- (4) Head band, and it one-taps: the config's head multiplier is x3.5
    -- (plan §4: 119 at full damage, i.e. inside the 18-stud band; this lane is
    -- 30 studs out, so the falloff number is lower — still a one-tap).
    H.advance(0.3)
    local head = H.fire(101, "Viper9", { x = 0, y = HEAD_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    check(head.hit ~= nil, "a head-height shot must hit the head: " .. tostring(head.reason))
    eq(head.hit.region, Enums.HitRegion.Head, "head band")
    local headExpected = H.Shared.Weapons.DamageAtRange("Viper9", head.hit.distance) * H.Shared.Combat.HeadMultiplier
    eq(head.damage, math.round(headExpected * 10) / 10, "head damage is the config number x the head multiplier")
    check(head.damage >= Constants.MaxHealth, ("a headshot must one-tap: %.1f damage"):format(head.damage))
    eq(head.lethal, true, "lethal")
    eq(H.service("PlayerState"):GetHealth(106), 0, "the victim is at 0 HP")
end)

-- ==========================================================================
section("A3a — the body mirrors the registry (damage, death, next round)")
-- ==========================================================================

-- §3: PlayerHealth.hp is the truth, the Humanoid is a one-way mirror. The
-- registry writes (never Humanoid:TakeDamage — two writers), BreakJointsOnDeath
-- stays false so the body never comes apart, and death is a stiff limp pose.

test("damage and death are written to the character, not taken by the engine", function()
    lane(30)
    local humanoid = H.humanoid(106)
    check(humanoid ~= nil, "the character has a Humanoid")
    eq(humanoid.BreakJointsOnDeath, false, "spawn sets BreakJointsOnDeath = false (no gore)")
    eq(humanoid.Health, Constants.MaxHealth, "the body starts at full health")

    -- 40 damage straight through the authority chain.
    local applied = H.service("PlayerState"):ApplyDamage(106, 40, 101, "ARC5")
    eq(applied.applied, true, "the damage was applied by the registry")
    eq(H.service("PlayerState"):GetHealth(106), 60, "registry hp")
    eq(humanoid.Health, 60, "the body mirrors the registry")
    eq(humanoid.PlatformStand, false, "a damaged player still stands")

    -- Lethal: the registry writes 0 and the body is posed.
    local lethal = H.service("PlayerState"):ApplyDamage(106, 60, 101, "ARC5")
    eq(lethal.lethal, true, "lethal")
    eq(humanoid.Health, 0, "the body is dead")
    eq(humanoid.PlatformStand, true, "death pose: PlatformStand")
    eq(humanoid.AutoRotate, false, "death pose: no auto-rotate")
    eq(H.service("PlayerState"):IsAlive(106), false, "and the registry agrees")

    -- A shot at a corpse is not a hit at all (no double-kill, no extra credit).
    local corpse = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(corpse.hit, nil, "a dead player is not a candidate")
end)

test("the next round stands the body back up at full health", function()
    local ctx = lane(30)
    killAll(ctx.wardens) -- the round has to END before round 2 exists
    eq(H.humanoid(106).Health, 0, "body down")
    eq(H.service("PlayerState"):IsAlive(106), false, "out for the round")

    H.advance(Constants.RoundEndPause) -- round 1 ends -> round 2 buy phase
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(H.service("PlayerState"):GetHealth(106), Constants.MaxHealth, "health restored for the round")
    eq(H.humanoid(106).Health, Constants.MaxHealth, "and the body is back on its feet")
    eq(H.humanoid(106).PlatformStand, false, "standing")
end)

-- ==========================================================================
section("A3a — the shot round trip (three Alpha weapons, server-authoritative)")
-- ==========================================================================

-- Every Alpha weapon fires through the ONE remote (Combat.Client:FireRequest)
-- and resolves server-side: ownership from the rental ledger, rate limit,
-- rewound ray, DamageModel, PlayerStateService, targeted feedback. Nothing in
-- these cases touches damage directly — the whole chain is the real code.

-- Win round 1, buy a weapon in the round-2 buy phase, go live again.
local function buyAndAction(shooterId, weaponId)
    killAll({ 106, 107, 108, 109, 110 })
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    local buyer = H.players:GetPlayerByUserId(shooterId)
    local bought = H.service("Economy").Client:RequestPurchase(buyer, { type = "WEAPON", id = weaponId })
    eq(bought.ok, true, "bought " .. weaponId .. ": " .. tostring(bought.reason))
    -- Step a hair PAST the buy-phase deadline: the FSM compares
    -- `now - phaseStartedAt >= BuyPhaseDuration`, and at this clock scale the
    -- exact-boundary subtraction can land 1e-15 short (a float artifact of
    -- advancing one tick; a live server ticks ~60x/s and crosses it anyway).
    H.advance(Constants.BuyPhaseDuration + 1e-6)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 is live")
    H.setCharacter(shooterId, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)
end

test("each Alpha weapon fires end to end and deals its config damage", function()
    -- Viper-9: the free sidearm every round.
    lane(30)
    local free = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(free.ok, true, "Viper-9 fires")
    check(free.hit ~= nil, "and lands: " .. tostring(free.reason))
    eq(free.hit.region, Enums.HitRegion.Torso, "torso")
    check(math.abs(free.damage - H.Shared.Weapons.DamageAtRange("Viper9", free.hit.distance)) < 0.05, "config damage")

    -- CQB-2: bought in the buy phase, 1200 credits.
    buyAndAction(101, "CQB2")
    eq(H.service("Economy"):GetLoadout(101).primary, "CQB2", "the rent is on the ledger")
    local smg = H.fire(101, "CQB2", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(smg.ok, true, "CQB-2 fires")
    check(smg.hit ~= nil, "and lands: " .. tostring(smg.reason))
    eq(smg.weaponId, "CQB2", "the shot is attributed to the SMG")
    check(
        math.abs(smg.damage - H.Shared.Weapons.DamageAtRange("CQB2", smg.hit.distance)) < 0.05,
        ("CQB-2 damage must be the config number at %s studs (got %s)"):format(smg.hit.distance, smg.damage)
    )

    -- ARC-5: bought in the buy phase, 2700 credits.
    buyAndAction(101, "ARC5")
    local rifle = H.fire(101, "ARC5", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(rifle.ok, true, "ARC-5 fires")
    check(rifle.hit ~= nil, "and lands: " .. tostring(rifle.reason))
    check(
        math.abs(rifle.damage - H.Shared.Weapons.DamageAtRange("ARC5", rifle.hit.distance)) < 0.05,
        ("ARC-5 damage must be the config number at %s studs (got %s)"):format(rifle.hit.distance, rifle.damage)
    )
end)

test("the shooter is told about his own shot and nobody else is", function()
    lane(30)
    local log = H.spyCombat()
    local shot = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    check(shot.hit ~= nil, "the shot landed")
    deepEq(H.signalsFor(log, 101), { "HitConfirmed", "ShotResolved" }, "hitmarker + shot resolution")
    deepEq(H.signalsFor(log, 106), { "DamageTaken" }, "the victim hears only their own damage")
    deepEq(H.recipients(log), { 101, 106 }, "exactly the two players involved")
    eq(#log.broadcast, 0, "nothing was broadcast")
end)

test("a weapon the round did not issue is refused (NOT_OWNED)", function()
    lane(30)
    local result = H.fire(101, "CQB2", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(result.ok, false, "the shot is refused")
    eq(result.reason, "NOT_OWNED", "the SMG was not rented this round")
    eq(H.service("PlayerState"):GetHealth(106), Constants.MaxHealth, "no damage from a refused shot")
end)

test("the server enforces the weapon's fire rate (client cannot out-shoot it)", function()
    lane(30)
    local first = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(first.ok, true, "first shot resolves")
    local second = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(second.ok, false, "an immediate second shot is refused")
    eq(second.reason, "RATE_LIMITED", "240 RPM -> one shot per 0.25 s")
    H.advance(0.3)
    eq(H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 }).ok, true, "and it clears")

    -- The CQB-2's own gate is its own number (600 RPM -> 0.1 s).
    buyAndAction(101, "CQB2")
    eq(H.fire(101, "CQB2", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 }).ok, true, "SMG shot 1")
    local rapid = H.fire(101, "CQB2", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(rapid.reason, "RATE_LIMITED", "the automatic's 0.1 s gate is server-side too")
end)

test("a player the server never seated is not a target (no ghost damage)", function()
    lane(30)
    -- Drop the victim from the match-scoped registries mid-round, the way a
    -- leave / round reset does. Nothing may re-create him on the damage path.
    H.service("PlayerState"):CleanupPlayer(106)
    eq(H.service("PlayerState"):GetHealth(106), nil, "no health entry")
    eq(H.service("PlayerState"):IsRegistered(106), false, "not registered")

    local shot = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(shot.hit, nil, "an unregistered player cannot be hit")
    eq(shot.reason, "MISS", "it is a clean miss, not damage to a phantom")

    local refused = H.service("PlayerState"):ApplyDamage(106, 50, 101, "Viper9")
    eq(refused.applied, false, "the registry refuses the damage")
    eq(refused.state, nil, "and hands back no state")
    eq(H.service("PlayerState"):GetHealth(106), nil, "no ghost entry was created")
end)

test("practice dummies, spawn pads and effect parts cannot eat a bullet", function()
    lane(30)
    -- A fat dummy-shaped block, a spawn pad and an effect part, all sitting in
    -- the middle of the lane. Foldered under Dummies / Spawns / FX, they are
    -- excluded from the geometry query as whole folders (readiness notes §9).
    H.addWorldPart("Dummy_1_Torso", "Dummies", { 0, PIVOT_Y, -15 }, { 20, 12, 2 })
    H.addWorldPart("Spawn_Raiders_1", "Spawns", { 0, PIVOT_Y, -15 }, { 20, 12, 2 })
    H.addWorldPart("FX_Tracer", "FX", { 0, PIVOT_Y, -15 }, { 20, 12, 2 })

    local through = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(through.ok, true, "the shot resolves")
    check(through.hit ~= nil, "the bullet reached the player: " .. tostring(through.reason))
    eq(through.hit.id, 106, "and hit the player, not the dummy")
    eq(through.hit.region, Enums.HitRegion.Torso, "torso")

    -- Control: the same geometry OUTSIDE those folders IS cover. Without this
    -- the case above would pass even if the world query did nothing at all.
    H.addWall("DockContainer", { 0, PIVOT_Y, -15 }, { 20, 12, 2 })
    H.advance(0.3)
    local blocked = H.fire(101, "Viper9", { x = 0, y = PIVOT_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    eq(blocked.reason, "MISS_GEOMETRY", "world geometry in the lane still blocks")
    eq(blocked.blockedBy.name, "DockContainer", "the blocker is named")
end)

test("the owner's loop: buy the ARC-5, headshot, kill credit, elimination", function()
    local ctx = freshAction()
    local economy = H.service("Economy")
    local match = H.service("Match")
    local playerState = H.service("PlayerState")

    -- Win round 1 (+3000), shop in the round-2 buy phase.
    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "buy phase")
    local bought = economy.Client:RequestPurchase(ctx.players[1], { type = "WEAPON", id = "ARC5" })
    eq(bought.ok, true, "ARC-5 rented for 2700")
    eq(bought.balance, 300, "3000 - 2700")

    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 in action")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)

    local eliminations = {}
    match.Client.PlayerEliminated:Connect(function(payload)
        table.insert(eliminations, payload)
    end)

    local log = H.spyCombat()
    local shot = H.fire(101, "ARC5", { x = 0, y = HEAD_Y, z = 0 }, { x = 0, y = 0, z = -1 })
    check(shot.hit ~= nil, "the headshot lands: " .. tostring(shot.reason))
    eq(shot.hit.region, Enums.HitRegion.Head, "head band")
    eq(shot.lethal, true, "ARC-5 headshot is a one-tap")
    eq(shot.balance, 600, "kill credit: 300 + the §5.1 kill award")
    H.flush()

    -- The kill is real on every layer: registry, body, economy, match FSM.
    eq(playerState:IsAlive(106), false, "the victim is dead in the registry")
    eq(playerState:GetHealth(106), 0, "at 0 HP")
    eq(H.humanoid(106).Health, 0, "and dead in the world")
    eq(economy:GetBalance(101), 600, "the kill is paid (§5.1 +300)")
    eq(#eliminations, 1, "one elimination report")
    eq(eliminations[1].playerId or eliminations[1].id, 106, "for the victim")

    -- And the shooter was told, the victim was told, nobody else was.
    deepEq(H.signalsFor(log, 101), { "HitConfirmed", "ShotResolved" }, "shooter feedback")
    eq(H.payloadFor(log, 101, "HitConfirmed").lethal, true, "the hitmarker says lethal")
    eq(H.payloadFor(log, 106, "DamageTaken").hp, 0, "the victim's own HUD math sees 0 HP")
end)

-- ==========================================================================
section("A3a — the client firing input (click -> server-authoritative shot)")
-- ==========================================================================
-- Nothing on the client ever called CombatService.Client:FireRequest before
-- this. These cases drive the REAL client tree (init.client.lua ->
-- Knit.AddControllers -> CombatController) with REAL input (a
-- UserInputService.InputBegan carrying MouseButton1) and assert what the
-- server saw — not that a function exists.

-- Bring a booted client to a live round: the local player (101) is the early
-- joiner, nine more fill the lobby, the buy phase ticks out.
local function clientInAction()
    local client = H.bootClient({ server = { preJoinPlayers = 1 } })
    check(client.bootOk, "init.client.lua failed to run: " .. tostring(client.bootErr))
    check(client.initError == nil, "a controller's KnitInit errored: " .. tostring(client.initError))
    check(client.flushError == nil, "a controller's KnitStart errored: " .. tostring(client.flushError))
    H.joinPlayers(102, 9)
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "the round is live")
    return client, client.controller("Combat")
end

local function firedCalls(calls, from)
    local out = {}
    for index = from + 1, #calls do
        if calls[index] == "Combat:FireRequest" then
            table.insert(out, calls[index])
        end
    end
    return out
end

test("a mouse click fires the equipped weapon down the server's own path", function()
    local client, controller = clientInAction()
    check(controller ~= nil, "no Combat controller registered on the client")
    eq(controller.phase, Enums.Phase.Action, "the controller learned the phase from the server, not a timer")
    eq(controller.equipped, "Viper9", "the free sidearm the round issued is what is in hand")
    -- The local player's body and the warden down the -Z lane.
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)
    local hpBefore = H.service("PlayerState"):GetHealth(106)
    -- Aim the camera at the victim's torso centre and click the mouse.
    H.client.aim(0, HEAD_Y, -2, 0, -1.5, -30)
    local before = #client.calls
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, before), 1, "one click -> one fire request (" .. table.concat(client.calls, ", ") .. ")")
    check(
        H.service("PlayerState"):GetHealth(106) < hpBefore,
        "the click must actually hurt the victim through the server authority chain"
    )
    -- Past the RPM gate (Viper-9 is 240 RPM -> 0.25 s), take the server's own
    -- answer so the payload itself is asserted, not just that a call happened.
    H.advance(0.3)
    local shot = controller:TryFire()
    check(shot ~= nil and shot.ok == true, "the trigger path returns the server's answer: " .. tostring(shot and shot.reason))
    eq(shot.weaponId, "Viper9", "the shot is attributed to the weapon in hand")
    check(shot.hit ~= nil, "and it landed: " .. tostring(shot.reason))
    eq(shot.hit.id, 106, "on the player under the camera's aim")
    eq(shot.hit.region, Enums.HitRegion.Torso, "in the torso band the aim points at")
end)
test("outside ACTION the click is dropped silently — no remote call, no error spam", function()
    local client = H.bootClient({ server = { preJoinPlayers = 1 } })
    local controller = client.controller("Combat")
    -- LOBBY: nothing to shoot with, nothing to shoot at.
    eq(H.snapshot().phase, Enums.Phase.Lobby, "the client boots into the lobby")
    local lobbyBefore = #client.calls
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, lobbyBefore), 0, "the lobby swallows the click")
    -- BUY_PHASE: the free sidearm IS in hand here, so this is the phase gate
    -- doing the work, not a missing weapon.
    H.joinPlayers(102, 9)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "buy phase")
    eq(controller.equipped, "Viper9", "the round issued the free sidearm")
    local buyBefore = #client.calls
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, buyBefore), 0, "nothing fires during the buy phase")
    -- Silence means no warn/traceback either: a click loop must not spam.
    eq(client.flushError, nil, "no error came out of the dropped clicks: " .. tostring(client.flushError))
    -- And the same input fires the moment the round goes live.
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "action")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.advance(0)
    H.client.aim(0, HEAD_Y, -2, 0, 0, -1)
    local actionBefore = #client.calls
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, actionBefore), 1, "the same click fires once the round is live")
end)
test("equipped follows the ledger: a rented ARC-5 is what the next click fires", function()
    local client, controller = clientInAction()
    -- Win round 1 (+3000) so the 2700-credit rifle is affordable, then shop in
    -- the round-2 buy phase.
    killAll({ 106, 107, 108, 109, 110 })
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(controller.loadout.primary, nil, "nothing rented yet")
    local bought = H.service("Economy").Client:RequestPurchase(H.players:GetPlayerByUserId(101), {
        type = "WEAPON",
        id = "ARC5",
    })
    eq(bought.ok, true, "ARC-5 rented: " .. tostring(bought.reason))
    eq(controller.equipped, "ARC5", "the client's equipped state followed the ledger off the purchase signal")
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 in action")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)
    H.client.aim(0, HEAD_Y, -2, 0, -1.5, -30)
    local shot = controller:TryFire()
    check(shot ~= nil and shot.ok == true, "the rented rifle fires: " .. tostring(shot and shot.reason))
    eq(shot.weaponId, "ARC5", "the click fired the rifle, not the free sidearm")
    check(shot.hit ~= nil, "and it landed: " .. tostring(shot.reason))
    eq(client.flushError, nil, "no error out of the firing path")
end)
test("a shooting player with no body left (dead/respawning) fires nothing", function()
    local client, controller = clientInAction()
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.advance(0)
    -- The engine clears Character on death and repopulates it on respawn; the
    -- input must survive that window without throwing on every click.
    H.players:GetPlayerByUserId(101).Character = nil
    local before = #client.calls
    H.client.aim(0, HEAD_Y, -2, 0, 0, -1)
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, before), 0, "no fire request without a character to aim from")
    eq(client.flushError, nil, "and no error: " .. tostring(client.flushError))
    eq(controller.equipped, "Viper9", "the weapon state is untouched by the gap")
end)

-- --------------------------------------------------------------------------
-- A3a buy keys (owner-approved): 1 = CQB-2, 2 = ARC-5, B = cheapest affordable
-- Alpha weapon not already in hand. Everything asserted here runs through the
-- REAL client tree — a UserInputService.InputBegan / Keyboard event in, a
-- purchase on the server's own RequestPurchase path out.

local function callsNamed(calls, from, name)
    local count = 0
    for index = from + 1, #calls do
        if calls[index] == name then
            count += 1
        end
    end
    return count
end

-- The lines the loaded trees printed since `from` (H.prints). The buy keys'
-- whole UX is one plain line per press, so the line IS the assertion.
local function linesSince(from)
    local out = {}
    for index = from + 1, #H.prints do
        table.insert(out, H.prints[index])
    end
    return out
end

local function oneLine(lines)
    check(#lines == 1, "exactly one printed line, got " .. #lines .. ": " .. table.concat(lines, " | "))
    return lines[1]
end

test("buy key 1 takes the entry rifle in the buy phase and arms the next shot", function()
    local client, controller = clientInAction()
    -- Win round 1 so round 2's wallet can afford a rifle (RoundWin 3000).
    killAll({ 106, 107, 108, 109, 110 })
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(controller.phase, Enums.Phase.BuyPhase, "the controller followed the server into the buy phase")
    local economy = client.knit.GetService("Economy")
    local balance = economy.Credits:Get()[101]
    check(
        balance >= H.Shared.Weapons.CQB2.price,
        "the replicated wallet can afford the entry rifle: " .. tostring(balance)
    )
    local beforeCalls, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.One)
    H.advance(0)
    eq(
        callsNamed(client.calls, beforeCalls, "Economy:RequestPurchase"),
        1,
        "one press of 1 -> one purchase request down the server's own path (" .. table.concat(client.calls, ", ") .. ")"
    )
    -- The one printed line names what was bought and what it cost.
    local line = oneLine(linesSince(beforeLines))
    check(line:find("CQB-2", 1, true) ~= nil, "the line names the weapon bought: " .. line)
    check(line:find("1200", 1, true) ~= nil, "and what it cost: " .. line)
    -- The ledger granted it and the client's equipped state followed the
    -- ledger's own CreditsChanged signal, not a client-side guess.
    eq(controller.loadout.primary, "CQB2", "the server's ledger granted the primary")
    eq(controller.equipped, "CQB2", "the bought rifle is what is in hand")
    eq(economy.Credits:Get()[101], balance - H.Shared.Weapons.CQB2.price, "the server charged the config price")
    -- Round goes live: the click must fire the RIFLE through the real tree.
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 in action")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)
    H.client.aim(0, HEAD_Y, -2, 0, -1.5, -30)
    local beforeFire = #client.calls
    H.client.click()
    H.advance(0)
    eq(#firedCalls(client.calls, beforeFire), 1, "the click fires the bought rifle")
    H.advance(0.3) -- past CQB-2's 600 RPM gate
    local shot = controller:TryFire()
    check(
        shot ~= nil and shot.ok == true,
        "the trigger path returns the server's answer: " .. tostring(shot and shot.reason)
    )
    eq(shot.weaponId, "CQB2", "the shot is attributed to the bought rifle, not the free sidearm")
    check(shot.hit ~= nil, "and it landed: " .. tostring(shot.reason))
    eq(client.flushError, nil, "no error out of the buy key path")
end)

test("an unaffordable buy key says so in one line and sends no request", function()
    local client = H.bootClient({ server = { preJoinPlayers = 1 } })
    check(client.bootOk, "init.client.lua failed to run: " .. tostring(client.bootErr))
    H.joinPlayers(102, 9)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "the pistol round opens in the buy phase")
    local controller = client.controller("Combat")
    local economy = client.knit.GetService("Economy")
    eq(economy.Credits:Get()[101], 0, "the pistol round opens with no credits")
    local beforeCalls, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.One) -- CQB-2, 1200 credits
    H.client.key(H.client.KeyCode.B) -- cheapest affordable -> nothing
    H.advance(0)
    eq(
        callsNamed(client.calls, beforeCalls, "Economy:RequestPurchase"),
        0,
        "nothing affordable -> no request sent (" .. table.concat(client.calls, ", ") .. ")"
    )
    local lines = linesSince(beforeLines)
    eq(#lines, 2, "one line per key press and nothing else: " .. table.concat(lines, " | "))
    for _, text in lines do
        check(text:find("no request sent", 1, true) ~= nil, "the line states the refusal: " .. text)
    end
    check(lines[1]:find("CQB-2", 1, true) ~= nil, "key 1 with no credits names what it could not afford: " .. lines[1])
    eq(controller.equipped, "Viper9", "still the free sidearm — nothing was bought")
    eq(controller.loadout.primary, nil, "and no primary was granted")
    eq(client.flushError, nil, "no error spam out of the refused keys: " .. tostring(client.flushError))
end)

test("buy key B takes the cheapest affordable weapon, key 2 is bound to the Alpha rifle", function()
    local client, controller = clientInAction()
    killAll({ 106, 107, 108, 109, 110 })
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    local economy = client.knit.GetService("Economy")
    local balance = economy.Credits:Get()[101]
    local cqb, arc = H.Shared.Weapons.CQB2, H.Shared.Weapons.ARC5
    check(
        balance >= cqb.price and balance < cqb.price + arc.price,
        "the wallet affords exactly one rifle: " .. tostring(balance)
    )
    local beforeCalls, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.B)
    H.advance(0)
    eq(callsNamed(client.calls, beforeCalls, "Economy:RequestPurchase"), 1, "B sent one request")
    local line = oneLine(linesSince(beforeLines))
    check(
        line:find(cqb.name, 1, true) ~= nil and line:find(tostring(cqb.price), 1, true) ~= nil,
        "B bought the cheapest: " .. line
    )
    eq(controller.loadout.primary, "CQB2", "which is the entry rifle")
    -- Nothing left to buy: the primary slot is full. Still one line, still no request.
    local spentCalls, spentLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.B)
    H.advance(0)
    eq(callsNamed(client.calls, spentCalls, "Economy:RequestPurchase"), 0, "no second request once the slot is taken")
    check(
        oneLine(linesSince(spentLines)):find("no request sent", 1, true) ~= nil,
        "and it says so in one line: " .. tostring(linesSince(spentLines)[1])
    )
    -- Key 2 is really bound to the Alpha rifle: the refusal line names it and
    -- its config price, and again no request goes out.
    local arcCalls, arcLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.Two)
    H.advance(0)
    eq(
        callsNamed(client.calls, arcCalls, "Economy:RequestPurchase"),
        0,
        "key 2 does not send a request it cannot pay for"
    )
    local arcLine = oneLine(linesSince(arcLines))
    check(arcLine:find(arc.name, 1, true) ~= nil, "key 2 is bound to " .. arc.name .. ": " .. arcLine)
    check(arcLine:find(tostring(arc.price), 1, true) ~= nil, "and names its price: " .. arcLine)
    eq(client.flushError, nil, "no error out of the buy keys")
end)

test("outside the buy phase a buy key is silent: no request, no line", function()
    local client, controller = clientInAction()
    eq(H.snapshot().phase, Enums.Phase.Action, "the round is live, so shopping is over")
    local beforeCalls, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.One)
    H.client.key(H.client.KeyCode.B)
    H.advance(0)
    eq(callsNamed(client.calls, beforeCalls, "Economy:RequestPurchase"), 0, "no request outside the buy phase")
    eq(#linesSince(beforeLines), 0, "and no line either — a held key must not spam")
    eq(controller.equipped, "Viper9", "the loadout is untouched")
    eq(client.flushError, nil, "no error spam: " .. tostring(client.flushError))
end)

test("the free melee cannot be fired as a 300-stud hitscan (NOT_A_RANGED_WEAPON)", function()
    local client = clientInAction()
    -- Talon is issued FREE to every player every round, so it passes the
    -- ownership check (§2 of FireRequest) — the only thing that can refuse this
    -- shot is the ranged-only rule.
    eq(H.service("Economy"):GetLoadout(101).melee, "Talon", "the free melee really is in the loadout")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.setCharacter(106, 0, PIVOT_Y, -30)
    H.advance(0)
    local hpBefore = H.service("PlayerState"):GetHealth(106)
    local origin = { x = 0, y = PIVOT_Y, z = 0 }
    local dir = { x = 0, y = 0, z = -1 }
    local shot = H.fire(101, "Talon", origin, dir)
    eq(shot.ok, false, "a knife is not a bullet")
    eq(shot.reason, "NOT_A_RANGED_WEAPON", "the refusal names the rule: " .. tostring(shot.reason))
    eq(H.service("PlayerState"):GetHealth(106), hpBefore, "and no damage landed 30 studs away")
    -- The gate is unconditional, not a rate limit: 20 requests inside the same
    -- instant (Talon has no fireRateRPM to limit them) are all refused.
    for _ = 1, 20 do
        eq(H.fire(101, "Talon", origin, dir).reason, "NOT_A_RANGED_WEAPON", "still refused, never resolved")
    end
    eq(H.service("PlayerState"):GetHealth(106), hpBefore, "20 more attempts changed nothing")
    eq(client.flushError, nil, "and the client tree is still healthy")
end)

-- ==========================================================================
section("P2B — the solo (one-player) Alpha session")
-- ==========================================================================
-- The Alpha run is TeamSize 2 / PlayersToStart 1 (Shared.AlphaRun), so ONE
-- human is a legal session: the practice start. That is the case this section
-- exists for — the client tree is booted with a single pre-joined player (the
-- local player, id 101, exactly what Studio Play's Play button produces) and
-- everything is driven through REAL input (UserInputService.InputBegan) and the
-- REAL server path. Nothing below calls a service method the game does not.
--
-- One lone player through the practice start. The local player is 101 and he is
-- the only entry in Players when the server chunk runs (H.boot's preJoinPlayers
-- = 1, plus the alpha run config so PlayersToStart is 1).
local function soloClient()
    local client = H.bootClient({ server = { preJoinPlayers = 1, runConfig = "alpha" } })
    check(client.bootOk, "init.client.lua failed to run: " .. tostring(client.bootErr))
    check(client.initError == nil, "a controller's KnitInit errored: " .. tostring(client.initError))
    check(client.flushError == nil, "a controller's KnitStart errored: " .. tostring(client.flushError))
    return client, client.controller("Combat")
end

-- Win rounds by SURVIVING them: the no-plant fallback would crown the empty
-- side, so the round goes to the side still standing (P2B round resolution).
-- Returns the snapshot after `count` rounds have resolved and the interstitial
-- has ticked out — which is LOBBY when one of them ended the match.
local function soloWinRounds(client, count)
    for _ = 1, count do
        H.advance(Constants.BuyPhaseDuration)
        eq(H.snapshot().phase, Enums.Phase.Action, "the round is live")
        H.advance(Constants.RoundDuration + 1)
        -- A win that ends the match leaves the FSM in LOBBY (MatchEnded), not in
        -- the round-end interstitial.
        check(
            H.snapshot().phase == Enums.Phase.RoundEnd or H.snapshot().phase == Enums.Phase.Lobby,
            "the round resolved on the timer, got " .. tostring(H.snapshot().phase)
        )
        H.advance(Constants.RoundEndPause + 0.1)
    end
    return H.snapshot()
end

test("the practice start: one player leaves LOBBY, reaches ACTION and his click fires", function()
    local client, controller = soloClient()
    -- THE DEFECT: the FSM only ever asked "are both teams full", so a lone player
    -- sat in LOBBY forever — the phase never moved, TryFire dropped every click at
    -- its phase gate and the server would have answered NOT_IN_ACTION.
    local boot = H.snapshot()
    check(
        boot.phase ~= Enums.Phase.Lobby,
        "one seated player must move the Alpha run out of LOBBY, got " .. tostring(boot.phase)
    )
    eq(boot.phase, Enums.Phase.BuyPhase, "and into the pistol round's buy phase")
    eq(controller.phase, Enums.Phase.BuyPhase, "which the client read back from the server, not from a timer")
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "the buy phase ticks out into ACTION")
    eq(controller.phase, Enums.Phase.Action, "the controller followed the server")
    eq(controller.equipped, "Viper9", "the round's free sidearm is what is in hand")
    -- A real click on a real body, through the real client tree.
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.advance(0)
    H.client.aim(0, PIVOT_Y + 1.5, 0, 0, 0, -1)
    local before, beforeLines = #client.calls, #H.prints
    H.client.click()
    H.advance(0)
    eq(
        callsNamed(client.calls, before, "Combat:FireRequest"),
        1,
        "one click -> one fire request down the server path (" .. table.concat(client.calls, ", ") .. ")"
    )
    check(#linesSince(beforeLines) >= 1, "and the click reported its outcome: no silent click")
    -- The server RESOLVED the shot (it is MISS, not NOT_IN_ACTION): a lone
    -- player has nobody to shoot, but the round he is in is live.
    H.advance(0.3) -- past the Viper-9's 240 RPM gate
    local shot = controller:TryFire()
    check(shot ~= nil and shot.ok == true, "the trigger path returns the server's answer: " .. tostring(shot and shot.reason))
    check(
        shot.weaponId == nil or shot.weaponId == "Viper9",
        "the shot is attributed to the weapon in hand, not to another: " .. tostring(shot.weaponId)
    )
    check(shot.reason ~= "NOT_IN_ACTION", "the server resolved the shot instead of gating the phase: " .. tostring(shot.reason))
    eq(client.flushError, nil, "and the client tree is healthy")
end)

test("a solo round resolves and the loop continues: credits carried, rentals reset", function()
    local client, controller = soloClient()
    local economy = H.service("Economy")
    local roundTwo = soloWinRounds(client, 1)
    eq(roundTwo.phase, Enums.Phase.BuyPhase, "the round resolved and the next buy phase opened")
    eq(roundTwo.round, 2, "round 2")
    local last = roundTwo.roundHistory[#roundTwo.roundHistory]
    eq(#roundTwo.roundHistory, 1, "one round in the history")
    eq(last.winner, Constants.Teams.Raiders, "the lone player's side took the round")
    eq(
        last.reason,
        Enums.RoundEndReason.TeamEliminated,
        "reason: the side the no-plant fallback would crown has nobody alive, so the side still standing takes it"
    )
    eq(economy:GetBalance(101), 3000, "the round win bonus is on the ledger in round 2")
    -- Buy with a key, so the rental reset below has something real to reset.
    local beforeLines = #H.prints
    H.client.key(H.client.KeyCode.Two) -- ARC-5, 2700
    H.advance(0)
    eq(controller.equipped, "ARC5", "the bought Alpha rifle is what is in hand: " .. table.concat(linesSince(beforeLines), " | "))
    eq(economy:GetBalance(101), 300, "the server charged the config price")
    -- Round 2: the lone player dies. The round goes the other way, and the loop
    -- must carry on into round 3's buy phase anyway.
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 is live")
    H.kill(101)
    eq(H.snapshot().phase, Enums.Phase.RoundEnd, "the elimination resolved round 2")
    H.advance(Constants.RoundEndPause + 0.1)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "and the loop continued into round 3's buy phase")
    eq(H.snapshot().round, 3, "round 3")
    eq(economy:GetBalance(101), 1800, "credits carried across the round boundary (300 + the 1500 loss bonus)")
    local loadout = economy:GetLoadout(101)
    eq(loadout.primary, nil, "the rental is gone: a buy phase starts from nothing but the free kit")
    eq(loadout.sidearm, "Viper9", "and the free sidearm is re-issued")
    eq(controller.equipped, "Viper9", "the client re-read the reset loadout from the server, not from its own memory")
    eq(client.flushError, nil, "the client tree is still healthy after three rounds")
end)

test("a click the GUI already consumed fires nothing (gameProcessedEvent guard)", function()
    local client, controller = soloClient()
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "ACTION")
    eq(controller.phase, Enums.Phase.Action, "the controller is in ACTION too")
    H.setCharacter(101, 0, PIVOT_Y, 0)
    H.advance(0)
    H.client.aim(0, PIVOT_Y + 1.5, 0, 0, 0, -1)
    -- The chat bar / a text box / CoreGui consumed this input: not one line of
    -- this controller may run for it.
    local before, beforeLines = #client.calls, #H.prints
    H.client.click(true)
    H.advance(0)
    eq(
        callsNamed(client.calls, before, "Combat:FireRequest"),
        0,
        "a consumed click sends no fire request (" .. table.concat(client.calls, ", ") .. ")"
    )
    eq(#linesSince(beforeLines), 0, "and prints nothing at all")
    -- Control: the SAME click, unprocessed, does fire — so the negative above is
    -- the guard and not a dead input path.
    H.client.click(false)
    H.advance(0)
    eq(callsNamed(client.calls, before, "Combat:FireRequest"), 1, "the same click unprocessed does fire")
    eq(client.flushError, nil, "and nothing in the guard errored")
end)

test("a processed key press does not buy (the buy keys share the handler)", function()
    local client, controller = soloClient()
    local economy = H.service("Economy")
    soloWinRounds(client, 1) -- round 2's wallet: 3000 credits
    eq(economy:GetBalance(101), 3000, "the round 2 wallet can afford the entry rifle")
    local before, beforeLines = #client.calls, #H.prints
    -- Typing "1" into chat must not buy a rifle: the key press is consumed.
    H.client.key(H.client.KeyCode.One, true)
    H.advance(0)
    eq(
        callsNamed(client.calls, before, "Economy:RequestPurchase"),
        0,
        "a consumed key sends no purchase request (" .. table.concat(client.calls, ", ") .. ")"
    )
    eq(#linesSince(beforeLines), 0, "and prints no line")
    eq(economy:GetBalance(101), 3000, "and the ledger never moved")
    eq(controller.loadout.primary, nil, "and nothing was granted")
    -- Control: the same key, unprocessed, buys the entry rifle.
    H.client.key(H.client.KeyCode.One, false)
    H.advance(0)
    eq(
        callsNamed(client.calls, before, "Economy:RequestPurchase"),
        1,
        "the same key unprocessed buys: " .. table.concat(linesSince(beforeLines), " | ")
    )
    eq(economy:GetBalance(101), 1800, "and the ledger moved by the config price")
    eq(controller.loadout.primary, "CQB2", "and the primary is on the ledger")
    eq(client.flushError, nil, "no error spam out of the refused key")
end)

test("the R key casts the rematch vote, so a solo player can start match #2", function()
    local client, controller = soloClient()
    local economy = H.service("Economy")
    -- Not the end screen: in the first lobby's buy phase R is not ours to
    -- answer, so it is silent and sends nothing.
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 1 of match #1 is in the buy phase")
    local before, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.R)
    H.advance(0)
    eq(callsNamed(client.calls, before, "Match:RequestRematchVote"), 0, "R in the buy phase sends nothing")
    eq(#linesSince(beforeLines), 0, "and prints nothing")
    -- Play match #1 out: three round wins ends it (Alpha WinScore = 3).
    local lobby = soloWinRounds(client, 3)
    eq(lobby.phase, Enums.Phase.Lobby, "the match ends back in LOBBY, where auto-start waits for a vote")
    eq(lobby.scores.Raiders, 3, "3-0 Raiders")
    eq(lobby.rematchVotesRequired, 1, "one vote is what a lone player owes")
    eq(lobby.rematchVotes, 0, "and nobody has cast it: no end screen exists yet")
    eq(economy:GetBalance(101), 0, "the match end wiped the match-scoped credits (§5.3)")
    -- THE DEAD END: without this key there is no way out of that lobby at all.
    before, beforeLines = #client.calls, #H.prints
    H.client.key(H.client.KeyCode.R)
    H.advance(0)
    eq(
        callsNamed(client.calls, before, "Match:RequestRematchVote"),
        1,
        "R at the end of a match casts the vote (" .. table.concat(client.calls, ", ") .. ")"
    )
    local line = oneLine(linesSince(beforeLines))
    check(line:find("rematch vote cast", 1, true) ~= nil, "one plain line says the vote was cast: " .. line)
    local nextMatch = H.snapshot()
    eq(nextMatch.phase, Enums.Phase.BuyPhase, "and the vote starts match #2: the lobby is not a dead end")
    eq(nextMatch.round, 1, "round 1 of match #2")
    eq(nextMatch.scores.Raiders, 0, "with the score reset")
    eq(nextMatch.rematchVotes, 0, "and the vote ledger cleared")
    eq(economy:GetBalance(101), 0, "match #2 starts from the pistol round again")
    eq(economy:GetLoadout(101).sidearm, "Viper9", "the free kit is re-issued")
    check(
        H.service("PlayerState"):GetHealth(101) > 0,
        "and the lone player is re-registered for the round: he can be shot, not DEAD"
    )
    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "match #2's first round goes live")
    eq(controller.phase, Enums.Phase.Action, "and the client followed it there")
    eq(client.flushError, nil, "the client tree survived the whole rematch path")
end)

-- ==========================================================================
section("BEACON objective — a round can be won by the objective (§7.2.2-4)")
-- ==========================================================================
--[[
    Before this slice the only way a round could end was "a whole team died" or
    "105 seconds passed": MatchStateMachine had ReportUplinkComplete /
    ReportBeaconDisabled and the entire round-end pipeline behind them, and
    nothing ever called either one. These five cases drive the real remote
    (Match.Client:RequestBeaconInteract) against the real objective and assert
    the ROUND END the player sees: roundHistory reason + winner, and the §5.1
    credits.

    The sites come from Constants.BeaconSites — the same data the server reads.
    H.workspace holds no MD_Pad_* parts (the map is not in the headless tree),
    which is exactly why the objective measures reach against that data instead
    of looking for parts.
]]

local PORT_BAY = Constants.BeaconSites[1]
local REACTOR_DECK = Constants.BeaconSites[2]

-- Stand a player on a site's pad and press E through the real remote. `action`
-- defaults to what the client sends: "INTERACT", i.e. "do whatever my side
-- does".
local function beaconInteract(playerId, action)
    local player = H.players:GetPlayerByUserId(playerId)
    assert(player ~= nil, ("beaconInteract: no player %d in the game"):format(playerId))
    return H.service("Match").Client:RequestBeaconInteract(player, action or "INTERACT")
end

-- Put a character on a site's pad. The objective measures reach horizontally,
-- so only x/z matter here.
local function standOn(site, playerId)
    H.setCharacter(playerId, site.pos[1], 3, site.pos[3])
end

test("1. plant -> 45 s uplink -> UPLINK_COMPLETE for the attacking side (+500)", function()
    local ctx = freshAction()
    local economy = H.service("Economy")
    standOn(PORT_BAY, 101)

    local started = beaconInteract(101)
    eq(started.ok, true, "a raider on the pad can start a plant")
    eq(started.action, "PLANT", "the attacking side plants")
    eq(started.site, "PortBay", "on the pad he is standing on")
    eq(started.duration, Constants.PlantDuration, "the GDD's 4 s hold")
    eq(started.beacon.planted, false, "nothing is planted the instant he presses")

    H.advance(Constants.PlantDuration)
    local again = beaconInteract(101)
    eq(again.ok, false, "a second plant is refused")
    eq(again.reason, "ALREADY_PLANTED", "reason")
    eq(again.beacon.planted, true, "after PlantDuration the beacon is up")
    eq(again.beacon.site, "PortBay", "on the pad that was planted")
    eq(again.beacon.uplinkRemaining, Constants.UplinkDuration, "45 s of uplink to run")

    H.advance(Constants.UplinkDuration)
    local history = lastHistory(H.snapshot().roundHistory)
    eq(history.reason, Enums.RoundEndReason.UplinkComplete, "reason")
    eq(history.winner, Constants.Teams.Raiders, "the attackers win the round")
    eq(H.snapshot().phase, Enums.Phase.RoundEnd, "the round is over")
    eq(economy:GetBalance(101), 500 + 3000, "plant +500 and round win +3000 (§5.1)")
    eq(economy:GetBalance(106), 1500, "the defenders still get the loss award")
end)

test("2. disable -> 7 s -> BEACON_DISABLED and the defending side takes the round", function()
    local ctx = freshAction()
    local economy = H.service("Economy")
    standOn(PORT_BAY, 101)
    eq(beaconInteract(101).ok, true, "the raider plants")
    H.advance(Constants.PlantDuration)

    -- A Warden walks onto the SAME pad: the beacon is a thing in the world, so
    -- reaching the other site is not reaching it.
    standOn(PORT_BAY, 106)
    local started = beaconInteract(106)
    eq(started.ok, true, "a defender on the planted pad can start a disable")
    eq(started.action, "DISABLE", "the defending side disables")
    eq(started.duration, Constants.DisableDuration, "the GDD's 7 s hold")

    H.advance(Constants.DisableDuration)
    local history = lastHistory(H.snapshot().roundHistory)
    eq(history.reason, Enums.RoundEndReason.BeaconDisabled, "reason")
    eq(history.winner, Constants.Teams.Wardens, "the defenders win the round")
    eq(H.snapshot().phase, Enums.Phase.RoundEnd, "the round is over")
    eq(economy:GetBalance(106), 500 + 3000, "disable +500 and round win +3000 (§5.1)")
    eq(economy:GetBalance(101), 1500, "the plant that was disabled pays the loss award only")
end)

test("3. the round timer with a beacon up -> TIME_EXPIRED_PLANTED, not the no-plant fallback", function()
    local ctx = freshAction()
    -- The action phase is 105 s and started at t=20. Plant late — round-relative
    -- ~70 s (t=90) — so the 4 s plant plus the 45 s uplink (t=139) is still
    -- running when the round timer fires at t=125. Without the planted-aware
    -- timeout resolver this round would go to the Wardens on the no-plant
    -- fallback while the attacking side was holding the objective.
    H.advance(70)
    standOn(REACTOR_DECK, 101)
    eq(beaconInteract(101).ok, true, "the raider plants at the other site")
    eq(beaconInteract(101).beacon.planted, false, "the plant is still in progress")
    H.advance(Constants.PlantDuration)
    H.advance(Constants.RoundDuration - 70 - Constants.PlantDuration)

    local history = lastHistory(H.snapshot().roundHistory)
    eq(history.reason, Enums.RoundEndReason.TimeExpiredPlanted, "reason")
    eq(history.winner, Constants.Teams.Raiders, "the attacking side wins the timeout")
    eq(H.snapshot().phase, Enums.Phase.RoundEnd, "the round is over")
end)

test("4. the objective resets into the next buy phase", function()
    local ctx = freshAction()
    standOn(PORT_BAY, 101)
    eq(beaconInteract(101).ok, true, "round 1: the raider starts a plant")
    H.advance(Constants.PlantDuration)
    eq(beaconInteract(101).beacon.planted, true, "round 1: the beacon is up")

    -- Round 1 ends by elimination instead, so the beacon never completes.
    killAll(ctx.wardens)
    H.advance(Constants.RoundEndPause)
    eq(H.snapshot().phase, Enums.Phase.BuyPhase, "round 2 buy phase")
    eq(beaconInteract(101).reason, "NOT_IN_ACTION", "the buy phase is not an objective phase")

    H.advance(Constants.BuyPhaseDuration)
    eq(H.snapshot().phase, Enums.Phase.Action, "round 2 is live")
    local again = beaconInteract(101)
    eq(again.ok, true, "round 2 accepts a fresh plant")
    eq(again.beacon.planted, false, "round 1's beacon did not carry over")
    eq(again.beacon.uplinkRemaining, 0, "and neither did its uplink")
end)

test("5. no plant -> the no-plant fallback still decides (TIME_EXPIRED_NOT_PLANTED)", function()
    local ctx = freshAction()
    -- Regression guard for the cases above: the resolver must return nil when
    -- nothing is planted, so _DefaultTimeoutWinner() still hands the round to
    -- the Wardens.
    H.advance(Constants.RoundDuration)
    local history = lastHistory(H.snapshot().roundHistory)
    eq(history.reason, Enums.RoundEndReason.TimeExpiredNotPlanted, "reason")
    eq(history.winner, Constants.Teams.Wardens, "the defending side wins an unplanted timeout")
end)

-- ==========================================================================
print(("\n%d passed, %d failed"):format(passed, #failed))
if #failed > 0 then
    for _, failure in failed do
        print(("  FAILED  %s\n            %s"):format(failure.name, failure.err))
    end
    error("phase 1 checks failed", 0)
end
