--!strict
--[[
    MatchService (Knit) — match & round flow (GDD §4) + objective win
    conditions seam (§7.2). Thin wrapper over Logic/MatchStateMachine.lua
    (pure FSM). Maps the SM's internal events onto Knit remote signals that
    the UI/UX designer binds to (see README "UI event contract").

    Phase 2 plug points (Gameplay Scripter):
        - BEACON objective (Logic/BeaconObjective.lua) is hosted HERE, not in a
          service of its own: it ticks beside the FSM, reports through
          ReportUplinkComplete / ReportBeaconDisabled, and the timeout resolver
          below is what makes "time ran out with a beacon up" a win for the
          attacking side instead of the no-plant default.
        - CombatService calls Knit.GetService("Match"):ReportPlayerEliminated(id)
        - warmup: LOBBY phase is ready for a 60 s warmup (Constants.WarmupDuration)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Knit = require(ReplicatedStorage:WaitForChild("Packages"):WaitForChild("Knit"))
local Shared = require(ReplicatedStorage:WaitForChild("Shared"))

local MatchStateMachine = require(script.Parent.Parent.Logic.MatchStateMachine)
local BeaconObjective = require(script.Parent.Parent.Logic.BeaconObjective)

local MatchService = Knit.CreateService({
	Name = "Match",
	Client = {
		-- UI-facing signals (README event contract). Each carries ONE table
		-- payload; server fires all clients via :Fire(payload).
		PhaseChanged = Knit.CreateSignal(),
		PlayerJoined = Knit.CreateSignal(),
		PlayerLeft = Knit.CreateSignal(),
		MatchStarted = Knit.CreateSignal(),
		BuyPhaseStarted = Knit.CreateSignal(),
		BuyPhaseEnded = Knit.CreateSignal(),
		RoundStarted = Knit.CreateSignal(),
		RoundEnded = Knit.CreateSignal(),
		ScoreUpdated = Knit.CreateSignal(),
		MatchEnded = Knit.CreateSignal(),
		PlayerEliminated = Knit.CreateSignal(),
		PlayerDemotedToSpectator = Knit.CreateSignal(),
		RematchVoteUpdated = Knit.CreateSignal(),
	},
})

local sm = MatchStateMachine.new({
	-- Shared.RunConfig, not Shared.Constants: the run numbers come from ONE
	-- module (the GDD baseline with the AlphaRun overlay applied), so the FSM,
	-- the economy and any later UI read the same run.
	Constants = Shared.RunConfig,
	Enums = Shared.Enums,
	-- Roblox's `os` is not a clock object (no `now`); hand the FSM the
	-- function it actually calls. os.clock() is the server's monotonic
	-- second counter and is what every timer below uses.
	clock = { now = os.clock },
})

--[[
    Where a player is standing, for the BEACON's reach check. The objective
    module is pure Luau (no Workspace, no `game`), so the position source is
    injected here: the character's root pivot, the same transform the
    lag-compensation recorder reads. nil when there is no character yet
    (respawning, still loading), which the objective treats as "not on a pad".
]]
local function playerPosition(playerId)
	local player = Players:GetPlayerByUserId(playerId)
	local character = if player ~= nil then player.Character else nil
	if character == nil then
		return nil
	end
	local ok, pivot = pcall(function()
		return character:GetPivot()
	end)
	if not ok or pivot == nil or pivot.Position == nil then
		return nil
	end
	return { X = pivot.Position.X, Y = pivot.Position.Y, Z = pivot.Position.Z }
end

-- The BEACON objective, hosted on this service (no second service to boot).
local beacon = BeaconObjective.new({
	Constants = Shared.RunConfig,
	Enums = Shared.Enums,
	clock = { now = os.clock },
	getPosition = playerPosition,
})

-- The team that is ATTACKING this round. §4 swaps sides, so this cannot be a
-- constant: with AlphaRun.Overrides.SideSwapAfterRound = 2 the Wardens attack
-- round 3, and a Warden plant that reported "Raiders" would score the round for
-- the team that just lost it.
local function attackingTeam()
	for _, team in Shared.RunConfig.TeamList do
		if sm:GetSide(team, sm:GetRound()) == Shared.Enums.Side.Attack then
			return team
		end
	end
	return Shared.RunConfig.Teams.Raiders
end

local function defendingTeam()
	if attackingTeam() == Shared.RunConfig.Teams.Raiders then
		return Shared.RunConfig.Teams.Wardens
	end
	return Shared.RunConfig.Teams.Raiders
end

-- AFK kick bookkeeping (GDD §4: 60 s idle in buy phase / lobby -> spectator)
local lastActive = {} -- playerId -> os.clock()

-- Every player id this service has already seated (Q1-4 join race).
local seated = {}

--[[
    BODY SPAWNING IS THE SERVER'S JOB (2026-11, owner report: "respawn does not
    work"). §7.3 is "no respawns within a round", but Roblox's own respawner is
    unconditional: it rebuilds the body a few seconds after death, and
    PlayerStateService's CharacterAdded mirror then writes the registry's DEAD
    state straight onto it (hp 0, PlatformStand on, AutoRotate off). The result
    was a corpse the player could not move or shoot from for the rest of the
    round, and the next round only revived him by luck of the mirror order.

    With CharacterAutoLoads off this service is the only spawner, and it spawns
    where a body belongs: once when the player is seated, and once at every round
    start (spawn-locked buy phase, §4). A dead player therefore stays dead until
    the round ends and always comes back with a live body — respawn, by design
    and by code, instead of by engine default.

    `LoadCharacter` is a real Roblox Player method; the headless harness' player
    stub has none, so a missing one means "no engine to ask" and is not an error.
]]
local function loadBody(player, force)
	if type(player.LoadCharacter) ~= "function" then
		return false
	end
	if force or player.Character == nil then
		player:LoadCharacter()
		return true
	end
	return false
end

--[[
    THE ONE STARTUP DIAGNOSTIC (2026-11). The owner reported that buying,
    shooting and respawning do not work in Studio and Output said nothing about
    it. One line, printed when a player is seated, carries the four facts all
    three symptoms depend on: the phase the FSM is in, the team the player was
    seated on, his credits and the weapon in hand. Read it first:

        phase=LOBBY          the match never left the lobby -> every buy and shot
                             is refused by the phase gate (the FSM is not ticking
                             or never got PlayersToStart seats)
        team=nil             the player is a SPECTATOR (AFK kick, full server) ->
                             no round registration, every shot answers DEAD
        credits/in hand nil  the ledger never issued a loadout -> NOT_OWNED
        phase=BUY_PHASE, team=Raiders, credits>0, in hand=<weapon>
                             the server side is healthy; the fault is past the
                             remotes (see Client/Net/Remote.lua)

    Deferred one step so the round-start listeners (rental reset + registration)
    have run: the line describes the state the player actually starts in.
]]
local function startupReport(player)
	task.defer(function()
		-- Gone before the line printed (a leave between seat and this step): say
		-- nothing. Reading a departed player's balance would also re-create his
		-- ledger entry (GetBalance goes through _ensure).
		if not seated[player.UserId] then
			return
		end
		local economy = Knit.GetService("Economy")
		local loadout = economy:GetLoadout(player.UserId)
		local inHand = loadout.primary or loadout.sidearm or loadout.melee
		print(
			("[BEACON PROTOCOL] seat %d | phase=%s team=%s credits=%s in hand=%s"):format(
				player.UserId,
				tostring(sm:GetPhase()),
				tostring(sm:GetPlayerTeam(player.UserId)),
				tostring(economy:GetBalance(player.UserId)),
				tostring(inHand)
			)
		)
	end)
end

--[[
    The ONE join path. Knit `task.spawn`s every service's KnitStart after all
    KnitInit calls resolve (packages/knit/src/KnitServer.lua:445-454), so a
    player can already be in the game — Studio Play's local player always is —
    before the PlayerAdded connect below exists. That player used to get no
    seat, no ledger entry and no health entry: he could not buy, could not be
    credited and could not be shot. The catch-up loop in KnitStart therefore
    calls THIS function for everyone already present, so an early joiner and a
    late joiner take identically the same path. `seated` makes it idempotent.
]]
local function seatPlayer(player)
	if seated[player.UserId] then
		return
	end
	seated[player.UserId] = true
	lastActive[player.UserId] = os.clock()
	local result = sm:JoinPlayer(player.UserId)
	-- Initialize economy + health for the player's role.
	Knit.GetService("Economy"):InitPlayer(player.UserId)
	if result.role ~= Shared.Enums.Role.Spectator and result.role ~= Shared.Enums.Role.Waitlist then
		Knit.GetService("PlayerState"):RegisterForRound(player.UserId, result.team)
	end
	-- A body for everyone (CharacterAutoLoads is off: nothing else spawns one), and
	-- Output gets the one diagnostic line.
	loadBody(player)
	startupReport(player)
end

-- Knit signal markers are placeholders until Knit.Start binds remotes; only
-- these named Client signals are wired to state-machine events.
local CLIENT_SIGNALS = {
	"PhaseChanged",
	"PlayerJoined",
	"PlayerLeft",
	"MatchStarted",
	"BuyPhaseStarted",
	"BuyPhaseEnded",
	"RoundStarted",
	"RoundEnded",
	"ScoreUpdated",
	"MatchEnded",
	"PlayerEliminated",
	"PlayerDemotedToSpectator",
	"RematchVoteUpdated",
}

function MatchService:KnitStart()
	-- The engine must not respawn bodies behind our back (see loadBody above):
	-- from here on, a body exists because this service asked for one.
	Players.CharacterAutoLoads = false

	-- Wire SM events -> Knit remote signals (single payload, fire all).
	for _, eventName in CLIENT_SIGNALS do
		local signal = self.Client[eventName]
		if type(signal) == "table" and type(signal.Fire) == "function" then
			sm:Connect(eventName, function(payload)
				signal:Fire(payload)
			end)
		end
	end

	-- Round settlement (§5): award win/loss credits + reset rentals.
	sm:Connect(Shared.Enums.Event.RoundEnded, function(data)
		self:_SettleRound(data)
	end)
	-- Round START state (health + free loadout) is applied on the phase a round
	-- actually begins in — BUY_PHASE — not on RoundEnded. See _BeginRound.
	sm:Connect(Shared.Enums.Event.BuyPhaseStarted, function()
		self:_BeginRound()
	end)
	-- A round begins with nothing planted. BuyPhaseStarted fires for round 1 of
	-- every match too, so this one hook covers the first round and every round
	-- after a round end.
	sm:Connect(Shared.Enums.Event.BuyPhaseStarted, function()
		beacon:Reset()
	end)
	-- Match end: clear credits + health across the board (§5.3).
	sm:Connect(Shared.Enums.Event.MatchEnded, function()
		local economy = Knit.GetService("Economy")
		local playerState = Knit.GetService("PlayerState")
		economy:ResetAllForNewMatch()
		playerState:ResetAllForNewMatch()
	end)

	-- Player lifecycle: connect first, then seat everyone already here (the
	-- local player in Studio Play is always already here — Q1-4).
	Players.PlayerAdded:Connect(seatPlayer)
	for _, player in Players:GetPlayers() do
		seatPlayer(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		seated[player.UserId] = nil
		sm:LeavePlayer(player.UserId)
		lastActive[player.UserId] = nil
		Knit.GetService("Economy"):CleanupPlayer(player.UserId)
		Knit.GetService("PlayerState"):CleanupPlayer(player.UserId)
	end)

	-- Timer tick drives buy/action/round-end transitions.
	RunService.Heartbeat:Connect(function()
		local now = os.clock()
		sm:Tick(now)
		self:_TickBeacon(now)
	end)

	--[[
        §7.2.4 timeout rule, now objective-aware: when the round timer runs out
        with a BEACON UP, the round goes to the attacking side (reason
        TIME_EXPIRED_PLANTED). Returning nil when nothing is planted is
        deliberate — the FSM's _DefaultTimeoutWinner() then decides, which is the
        GDD's no-plant fallback (Wardens win) and what three existing harness
        cases pin.
    ]]
	sm:SetTimeoutResolver(function(_fsm)
		if beacon:IsPlanted() then
			return {
				winner = attackingTeam(),
				reason = Shared.Enums.RoundEndReason.TimeExpiredPlanted,
			}
		end
		return nil
	end)

	-- AFK kick (lobby / buy phase only, per §4).
	task.spawn(function()
		while true do
			task.wait(5)
			local phase = sm:GetPhase()
			if phase == Shared.Enums.Phase.Lobby or phase == Shared.Enums.Phase.BuyPhase then
				local now = os.clock()
				for _, player in Players:GetPlayers() do
					local last = lastActive[player.UserId]
					if last and (now - last) > Shared.RunConfig.AFKKickSeconds then
						sm:DemoteToSpectator(player.UserId)
					end
				end
			end
		end
	end)
end

-- Client-facing remote methods ---------------------------------------------

-- Late-joiner / HUD bootstrap: current authoritative match state.
function MatchService.Client:FetchMatchState(_player)
	return sm:GetStateSnapshot()
end

-- End-of-match rematch vote (§4).
function MatchService.Client:RequestRematchVote(player)
	if sm:VoteRematch(player.UserId) then
		lastActive[player.UserId] = os.clock()
		return true
	end
	return false
end

-- Cheap client keepalive that also resets the AFK timer.
function MatchService.Client:ReportActive(player)
	lastActive[player.UserId] = os.clock()
	return true
end

--[[
    The ONE BEACON interaction remote (the client's E key). `action` is what the
    caller believes it is doing ("PLANT" / "DISABLE"); "INTERACT" or nil means
    "whatever my side does". The server decides either way:

      * the phase must be ACTION (buy phase / round end: refused, no state moves);
      * the ACTION follows the caller's SIDE this round, not the caller's team —
        §4 swaps sides, so after a swap the Wardens are the ones planting;
      * reach, "already planted", "wrong site" and the durations are the
        objective's own rules (Logic/BeaconObjective.lua).

    Returns { ok = true, action, site, duration } or { ok = false, reason },
    plus the objective's snapshot either way so a caller without a HUD can see
    the uplink state.
]]
function MatchService.Client:RequestBeaconInteract(player, action)
	local snapshot = beacon:GetSnapshot()
	local team = sm:GetPlayerTeam(player.UserId)
	if team == nil then
		return { ok = false, reason = "NO_TEAM", beacon = snapshot }
	end
	if not sm:IsActionPhase() then
		return { ok = false, reason = "NOT_IN_ACTION", beacon = snapshot }
	end
	local sideAction = if sm:GetSide(team, sm:GetRound()) == Shared.Enums.Side.Attack then "PLANT" else "DISABLE"
	if action ~= nil and action ~= "INTERACT" and action ~= sideAction then
		return { ok = false, reason = "WRONG_SIDE", beacon = snapshot }
	end
	lastActive[player.UserId] = os.clock()
	local result = if sideAction == "PLANT"
		then beacon:BeginPlant(player.UserId)
		else beacon:BeginDisable(player.UserId)
	result.beacon = beacon:GetSnapshot()
	return result
end

-- Server-facing API used by CombatService / Phase 2 BEACON ------------------

function MatchService:ReportPlayerEliminated(playerId)
	return sm:ReportPlayerEliminated(playerId)
end

-- `winnerTeam` is optional: the attacking side for an uplink, the defending
-- side for a disable (see the FSM's report methods — the default constants are
-- only right before a side swap).
function MatchService:ReportUplinkComplete(winnerTeam)
	return sm:ReportUplinkComplete(winnerTeam or attackingTeam())
end

function MatchService:ReportBeaconDisabled(winnerTeam)
	return sm:ReportBeaconDisabled(winnerTeam or defendingTeam())
end

function MatchService:SetTimeoutResolver(resolverFn)
	sm:SetTimeoutResolver(resolverFn)
end

function MatchService:IsBuyPhase()
	return sm:IsBuyPhase()
end

function MatchService:IsActionPhase()
	return sm:IsActionPhase()
end

function MatchService:GetPhase()
	return sm:GetPhase()
end

function MatchService:GetRound()
	return sm:GetRound()
end

function MatchService:GetScores()
	return sm:GetScores()
end

function MatchService:GetPlayerTeam(playerId)
	return sm:GetPlayerTeam(playerId)
end

function MatchService:GetPlayerRole(playerId)
	return sm:GetPlayerRole(playerId)
end

-- Internal ------------------------------------------------------------------

--[[
    One frame of the BEACON objective. Tick decides, this reports — the same
    split the FSM uses.

    The phase check is not defensive noise: sm:Tick has already run this frame,
    so a round that timed out with the beacon up (or a team that died) is
    already in ROUND_END by the time the uplink reaches zero here. Reporting an
    uplink into a finished round would be a second resolution attempt (the FSM
    refuses it) and, worse, a second credit award.

    §5.1 awards: +500 for the plant (to whoever completed it) on UPLINK_COMPLETE
    and +500 for the disable on BEACON_DISABLED. Both award paths existed in the
    ledger and the service with no caller at all until now.
]]
function MatchService:_TickBeacon(now)
	local outcome = beacon:Tick(now)
	if outcome == nil or not sm:IsActionPhase() then
		return
	end
	local economy = Knit.GetService("Economy")
	if outcome.event == "UPLINK_COMPLETE" then
		sm:ReportUplinkComplete(attackingTeam())
		if outcome.playerId ~= nil then
			economy:AwardBeaconPlant(outcome.playerId)
		end
	elseif outcome.event == "BEACON_DISABLED" then
		sm:ReportBeaconDisabled(defendingTeam())
		if outcome.playerId ~= nil then
			economy:AwardBeaconDisable(outcome.playerId)
		end
	end
end

function MatchService:_SettleRound(data)
	local economy = Knit.GetService("Economy")
	for _, player in Players:GetPlayers() do
		local team = sm:GetPlayerTeam(player.UserId)
		if team ~= nil then
			-- §5.1: round win +3000 / round loss +1500 (flat; no scaling in MVP)
			economy:SettleRoundForPlayer(player.UserId, team, data.winnerTeam)
			-- §5.3 rental reset: re-buy each buy phase.
			economy:ResetRentals(player.UserId)
		end
	end
end

--[[
    Apply the state every round must START from, for every seated player:
    §5.3 rentals reset (which re-issues the free sidearm + melee) and a live
    health entry at full health with the ledger's armor.

    WHY THE BUY PHASE, not RoundEnded (Q4-5): `MatchEnded` wipes both the health
    registry and the ledger match-scoped (§5.3) and the FSM goes back to LOBBY.
    RoundEnded-time registration therefore could not survive match #2: the wipe
    happened *after* it (listeners run through task.spawn, so the order was
    never guaranteed either), leaving round 1 of the next match with
      * no live health entries at all -> every shot answered DEAD
        (CombatService:168-170), and
      * no issued free loadout -> every shot answered NOT_OWNED, with 0 credits
        because §5.3 resets credits at match end.
    BuyPhaseStarted is the phase a round actually begins from, and it fires for
    round 1 of every match, so one hook covers match #1 and every match after it.
]]
function MatchService:_BeginRound()
	local economy = Knit.GetService("Economy")
	local playerState = Knit.GetService("PlayerState")
	for _, player in Players:GetPlayers() do
		local team = sm:GetPlayerTeam(player.UserId)
		if team ~= nil then
			economy:ResetRentals(player.UserId)
			-- Registration FIRST, body second: the fresh body is mirrored from the
			-- registry the moment its CharacterAdded lands, so it must already say
			-- alive or the new body is written dead (see loadBody).
			playerState:RegisterForRound(player.UserId, team)
			-- §4/§7.3 respawn point: every seated player starts the round on a
			-- spawn pad with a live body, including whoever died last round.
			loadBody(player, true)
		end
	end
end

return MatchService
