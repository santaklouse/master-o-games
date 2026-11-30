--!strict
--[[
    BeaconObjective — the BEACON plant/uplink/disable state (GDD §7.2.2-§7.2.4,
    §7 BEACON objective).

    This is the missing half of the win conditions. MatchStateMachine already
    owns the reports (ReportUplinkComplete / ReportBeaconDisabled) and the
    round-end pipeline behind them (round end -> credit settlement -> pause ->
    next buy phase), but nothing ever produced a report, so the only way a
    round could end was elimination or the 105 s timer. This module produces
    them.

    Purity: no Roblox globals, no Workspace, no requires — the same shape as
    MatchStateMachine. Config is injected:

        Constants  Shared.RunConfig (BeaconSites, PlantDuration, ...)
        Enums      Shared.Enums
        clock      { now = fn }  — NEVER the `os` library (Roblox's os has no
                   `now`; that mistake took the server boot down once already)
        getPosition(playerId) -> { X, Y, Z } | nil
                   where a player is standing. The sites are data
                   (Constants.BeaconSites), not parts, so reach is a distance
                   test against that data — the module never looks for an
                   MD_Pad_* part in the world.

    PHASE IS THE CALLER'S JOB. BeginPlant / BeginDisable do not read a match
    phase; MatchService refuses outside ACTION before it ever gets here. This
    module only knows the objective's own rules: a site must be in reach, a
    plant cannot start twice, and a disable only exists once something is
    planted.

    PROGRESS DOES NOT SAVE (§7.2.3): Cancel() drops whatever was being held,
    and Reset() (called on every BuyPhaseStarted, so it covers round 1 of every
    match too) puts the objective back to "nothing planted" for the round
    ahead. A completed uplink/disable is NOT reset by itself — the round is over
    by then and the end-of-round read-back should still be able to say what
    happened.

    THE ONE SIMPLIFICATION, stated plainly: a hold is driven by the server
    clock from the moment the interaction starts, so one press starts the
    PlantDuration/DisableDuration countdown and it runs to the end unless
    Cancel() is called. There is no key-up remote in this slice (the client
    binds one key, E, and prints one line), so "hold" means "started, and not
    cancelled" — the durations are still the GDD's, and every round-changing
    decision stays server-side.
]]

local BeaconObjective = {}
BeaconObjective.__index = BeaconObjective

local PLANT_ACTION = "PLANT"
local DISABLE_ACTION = "DISABLE"
local UPLINK_COMPLETE = "UPLINK_COMPLETE"
local BEACON_DISABLED = "BEACON_DISABLED"

-- config = { Constants = RunConfig, Enums = Enums, clock = { now = fn }, getPosition = fn }
function BeaconObjective.new(config)
	assert(type(config) == "table", "BeaconObjective.new requires a config table")
	local self = setmetatable({}, BeaconObjective)
	self.Constants = assert(config.Constants, "BeaconObjective requires Constants")
	self.Enums = assert(config.Enums, "BeaconObjective requires Enums")
	self.clock = config.clock or { now = os.clock }
	-- Reach-check input. Without it the objective cannot tell who is standing on
	-- a pad, so every interaction is refused (OUT_OF_REACH) rather than allowed
	-- from anywhere: an objective that can be planted from the spawn is worse
	-- than one that cannot be planted at all.
	self.getPosition = config.getPosition
	self:Reset()
	return self
end

-- State ----------------------------------------------------------------------

function BeaconObjective:Reset()
	self.planted = false
	self.site = nil -- site id the beacon sits on ("PortBay" | "ReactorDeck")
	self.plantedBy = nil -- playerId who completed the plant
	self.plantedAt = nil -- clock time the plant completed
	self.plantProgress = 0 -- seconds of PlantDuration accrued this hold
	self.disableProgress = 0 -- seconds of DisableDuration accrued this hold
	self.uplinkRemaining = 0 -- seconds left on the uplink once planted
	self.completed = nil -- UPLINK_COMPLETE | BEACON_DISABLED once the round's objective resolved
	-- Private timing/ownership. Not part of the public snapshot: they are how
	-- progress is derived, not what anyone reads back.
	self._plantBy = nil
	self._plantSite = nil
	self._plantStartedAt = nil
	self._disableBy = nil
	self._disableStartedAt = nil
end

function BeaconObjective:IsPlanted()
	return self.planted == true
end

-- Deep-enough copy for a caller (or a payload on its way out).
function BeaconObjective:GetSnapshot()
	return {
		planted = self.planted,
		site = self.site,
		plantedBy = self.plantedBy,
		plantedAt = self.plantedAt,
		plantProgress = self.plantProgress,
		disableProgress = self.disableProgress,
		uplinkRemaining = self.uplinkRemaining,
		disabledBy = self._disableBy,
		completed = self.completed,
	}
end

-- Reach ----------------------------------------------------------------------

--[[
    The site a player is standing on, or nil.

    HORIZONTAL distance only (X/Z). The pads are floor plates 12 studs across
    and a character's root pivot sits ~3 studs above the feet
    (RigProfile.R6 TorsoCentreAboveFeetStuds), so a 3D test against a site whose
    y is 0 would charge every player that height and shrink the usable pad by a
    third. "In reach" is a question about the floor they stand on.
]]
function BeaconObjective:GetSiteInReach(playerId)
	local position = nil
	if self.getPosition ~= nil then
		local ok, result = pcall(self.getPosition, playerId)
		if ok then
			position = result
		end
	end
	if type(position) ~= "table" then
		return nil
	end
	local px, pz = position.X, position.Z
	if type(px) ~= "number" or type(pz) ~= "number" then
		return nil
	end
	local radius = self.Constants.BeaconInteractRadiusStuds or 0
	local best, bestDistance = nil, nil
	for _, site in self.Constants.BeaconSites or {} do
		local dx = px - site.pos[1]
		local dz = pz - site.pos[3]
		local distance = math.sqrt(dx * dx + dz * dz)
		if distance <= radius and (bestDistance == nil or distance < bestDistance) then
			best, bestDistance = site, distance
		end
	end
	return best
end

-- Interactions ---------------------------------------------------------------

--[[
    Start (or continue) a plant. Returns the result table the caller answers the
    client with: { ok = true, action, site, duration } or { ok = false, reason }.

    Reasons: ALREADY_PLANTED (something is already up — a second plant is not a
    thing), OUT_OF_REACH (not on a pad). Re-pressing on the pad while the hold
    runs is idempotent: the timer is NOT restarted, otherwise a held key would
    push the plant out forever.
]]
function BeaconObjective:BeginPlant(playerId)
	if self.planted then
		return { ok = false, reason = "ALREADY_PLANTED" }
	end
	local site = self:GetSiteInReach(playerId)
	if site == nil then
		return { ok = false, reason = "OUT_OF_REACH" }
	end
	if self._plantBy == nil then
		self._plantBy = playerId
		self._plantSite = site.id
		self._plantStartedAt = self.clock.now()
		self.plantProgress = 0
	elseif self._plantBy ~= playerId then
		-- Another player on the pad takes the hold over. §7.2 gives the credit
		-- to whoever COMPLETES it, so progress is kept but ownership is not.
		self._plantBy = playerId
	end
	return {
		ok = true,
		action = PLANT_ACTION,
		site = self._plantSite,
		duration = self.Constants.PlantDuration,
	}
end

--[[
    Start (or continue) a disable. Only once a beacon is up, and only from the
    pad the beacon is on: reaching the OTHER site is not reaching the beacon.
]]
function BeaconObjective:BeginDisable(playerId)
	if not self.planted then
		return { ok = false, reason = "NOT_PLANTED" }
	end
	local site = self:GetSiteInReach(playerId)
	if site == nil then
		return { ok = false, reason = "OUT_OF_REACH" }
	end
	if self.site ~= nil and site.id ~= self.site then
		return { ok = false, reason = "WRONG_SITE" }
	end
	if self._disableBy == nil then
		self._disableBy = playerId
		self._disableStartedAt = self.clock.now()
		self.disableProgress = 0
	elseif self._disableBy ~= playerId then
		self._disableBy = playerId
	end
	return {
		ok = true,
		action = DISABLE_ACTION,
		site = site.id,
		duration = self.Constants.DisableDuration,
	}
end

--[[
    Drop the hold in progress. §7.2.3: a cancelled disable's progress does not
    save (same rule for the plant — a plant that is let go starts over). The
    beacon itself is untouched: cancelling a disable does not un-plant it.
    Returns true when there was something to cancel.
]]
function BeaconObjective:Cancel()
	local had = false
	if not self.planted and self._plantBy ~= nil then
		had = true
		self._plantBy = nil
		self._plantSite = nil
		self._plantStartedAt = nil
		self.plantProgress = 0
	end
	if self._disableBy ~= nil then
		had = true
		self._disableBy = nil
		self._disableStartedAt = nil
		self.disableProgress = 0
	end
	return had
end

--[[
    Advance the objective to `now` and report the ONE round-changing outcome,
    or nil. Same contract as MatchStateMachine:Tick: the caller (MatchService,
    from RunService.Heartbeat) does the reporting, this module only decides.

    Order matters, and it is the §7.2 order: a plant that completes this frame
    is planted and the uplink does not count until it is — a 4 s plant plus a
    45 s uplink is 49 s, never 45. Once the round's objective has resolved
    (uplink complete or beacon disabled) it is reported exactly once.
]]
function BeaconObjective:Tick(now)
	now = now or self.clock.now()
	if self.completed ~= nil then
		return nil -- already reported; the round is over and Reset() clears it
	end

	if not self.planted then
		if self._plantStartedAt == nil then
			return nil
		end
		local elapsed = now - self._plantStartedAt
		local duration = self.Constants.PlantDuration
		if elapsed < 0 then
			elapsed = 0
		end
		if elapsed < duration then
			self.plantProgress = elapsed
			return nil
		end
		self.plantProgress = duration
		self.planted = true
		self.site = self._plantSite
		self.plantedBy = self._plantBy
		self.plantedAt = now
		self.uplinkRemaining = self.Constants.UplinkDuration
		self._plantBy = nil
		self._plantSite = nil
		self._plantStartedAt = nil
		return nil
	end

	-- Planted: the disable and the uplink race. A finished disable ends the
	-- round before the uplink gets another second.
	if self._disableStartedAt ~= nil then
		local elapsed = now - self._disableStartedAt
		local duration = self.Constants.DisableDuration
		if elapsed < 0 then
			elapsed = 0
		end
		if elapsed >= duration then
			self.disableProgress = duration
			self.completed = BEACON_DISABLED
			return { event = BEACON_DISABLED, playerId = self._disableBy, site = self.site }
		end
		self.disableProgress = elapsed
	end

	local remaining = self.Constants.UplinkDuration - (now - self.plantedAt)
	if remaining < 0 then
		remaining = 0
	end
	self.uplinkRemaining = remaining
	if remaining <= 0 then
		self.completed = UPLINK_COMPLETE
		return { event = UPLINK_COMPLETE, playerId = self.plantedBy, site = self.site }
	end
	return nil
end

return BeaconObjective
