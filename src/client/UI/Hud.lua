--!strict
--[[
	Client/UI/Hud.lua — the playable-pass HUD (design/playable-pass.md).

	ONE seam: Client/UI/EventBus.lua. This module never touches a Knit service,
	so every number on screen arrives through a controller that already forwards
	the server's own signal (MatchController: phase/round/credits/hit,
	CombatController: the loadout the server says is in hand). Client-only — no
	remotes, no server changes.

	What is on screen, and nothing beyond it:
	  * crosshair at screen centre, hidden while the local character is dead
	  * top bar: phase name, round number, round timer
	  * bottom left: credits + the weapon in hand (by name, melee included)
	  * bottom centre: the controls, always visible
	  * buy prompt, buy phase only: the keys and their prices
	  * hitmarker flash on HitConfirmed

	THE TIMER IS LOCAL AND IS A DISPLAY, NEVER AN AUTHORITY. The server's phase
	payloads carry no end time in the client's clock domain, so each phase event
	arms a countdown from the run's own duration (Shared.RunConfig) and a late
	joiner's snapshot arms the phase it lands in. The server still decides when a
	phase ends; the HUD only counts towards its own estimate.

	NOTHING HERE CALLS task.delay LOOPS OR RunService: one task.wait loop drives
	the timer text, and every panel is built once at start.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local EventBus = require(script.Parent.EventBus)
local Shared = require(ReplicatedStorage:WaitForChild("Shared"))

local Hud = {}

-- Palette: dark translucent panels, high-contrast text, no gradients, no art.
local PANEL_COLOR = Color3.fromRGB(10, 12, 16)
local PANEL_TRANSPARENCY = 0.35
local TEXT_COLOR = Color3.fromRGB(242, 246, 250)
local DIM_TEXT_COLOR = Color3.fromRGB(170, 182, 194)
local ACCENT_COLOR = Color3.fromRGB(130, 220, 255)
local HIT_COLOR = Color3.fromRGB(255, 236, 230)
local OUTLINE_COLOR = Color3.fromRGB(0, 0, 0)

-- The controls line, exactly as the pass specifies it.
local CONTROLS_HINT = "1 / 2 / B — buy   ·   Left click — fire   ·   R — rematch vote"

-- Buy keys the Alpha binds (CombatController KEY_WEAPONS / KEY_CHEAPEST). The
-- weapon names and prices below come from Shared.Weapons, never from here.
local BUY_KEYS = { "1", "2" }

local HITMARKER_SECONDS = 0.12
local TIMER_TICK = 0.2

local PHASE_LABELS = {
	[Shared.Enums.Phase.Lobby] = "WARMUP",
	[Shared.Enums.Phase.BuyPhase] = "BUY",
	[Shared.Enums.Phase.Action] = "ACTION",
	[Shared.Enums.Phase.RoundEnd] = "ROUND END",
	[Shared.Enums.Phase.MatchEnd] = "MATCH END",
}

local PHASE_DURATIONS = {
	[Shared.Enums.Phase.Lobby] = Shared.RunConfig.WarmupDuration,
	[Shared.Enums.Phase.BuyPhase] = Shared.RunConfig.BuyPhaseDuration,
	[Shared.Enums.Phase.Action] = Shared.RunConfig.RoundDuration,
	[Shared.Enums.Phase.RoundEnd] = Shared.RunConfig.RoundEndPause,
}

-- Builders -------------------------------------------------------------------

local function newFrame(parent, name, size, position, anchorPoint, color)
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.BackgroundColor3 = color or PANEL_COLOR
	frame.BorderSizePixel = 0
	frame.Size = size
	frame.Position = position
	frame.AnchorPoint = anchorPoint or Vector2.new(0, 0)
	frame.Parent = parent
	return frame
end

local function newPanel(parent, name, size, position, anchorPoint)
	local panel = newFrame(parent, name, size, position, anchorPoint)
	panel.BackgroundTransparency = PANEL_TRANSPARENCY
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = panel
	return panel
end

local function newLabel(parent, name, size, position, textSize, alignment, font, color)
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Font = font or Enum.Font.GothamMedium
	label.TextSize = textSize
	label.TextColor3 = color or TEXT_COLOR
	label.TextXAlignment = alignment or Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.Text = ""
	label.Size = size
	label.Position = position
	label.Parent = parent
	return label
end

-- A crosshair/hitmarker stroke: a bright bar with a dark outline, so it stays
-- readable over both a pale sky and the map's grey blockout.
local function newBar(parent, size, position, color, rotation)
	local bar = newFrame(parent, "Bar", size, position, Vector2.new(0.5, 0.5), color)
	bar.BackgroundTransparency = 0
	bar.Rotation = rotation or 0
	local stroke = Instance.new("UIStroke")
	stroke.Color = OUTLINE_COLOR
	stroke.Thickness = 1
	stroke.Transparency = 0.35
	stroke.Parent = bar
	return bar
end

-- A weapon's display name off the shared catalogue; the id when the catalogue
-- has drifted, nil when there is no weapon at all.
local function weaponName(weaponId)
	if type(weaponId) ~= "string" then
		return nil
	end
	local weapon = Shared.Weapons[weaponId]
	if type(weapon) == "table" and type(weapon.name) == "string" then
		return weapon.name
	end
	return weaponId
end

-- The buy line: every Alpha key, its weapon and its price, plus the cheapest-key
-- reminder. Built from config so a price change can never leave the HUD lying.
local function buildBuyPromptText()
	local parts = { "BUY PHASE" }
	for index, weaponId in ipairs(Shared.Weapons.AlphaPurchasable or {}) do
		local key = BUY_KEYS[index]
		local weapon = Shared.Weapons[weaponId]
		if key ~= nil and type(weapon) == "table" then
			table.insert(parts, ("%s — %s  %d"):format(key, tostring(weapon.name), weapon.price))
		end
	end
	table.insert(parts, "B — cheapest")
	return table.concat(parts, "   ·   ")
end

-- Start ----------------------------------------------------------------------

function Hud.start()
	local player = Players.LocalPlayer
	if player == nil then
		return nil
	end
	local playerGui = player:WaitForChild("PlayerGui")

	local gui = Instance.new("ScreenGui")
	gui.Name = "BeaconHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 10
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui

	-- Crosshair: four ticks around a dot, at screen centre.
	local crosshair =
		newFrame(gui, "Crosshair", UDim2.fromOffset(40, 40), UDim2.fromScale(0.5, 0.5), Vector2.new(0.5, 0.5))
	crosshair.BackgroundTransparency = 1
	newBar(crosshair, UDim2.fromOffset(2, 8), UDim2.new(0.5, 0, 0.5, -13), TEXT_COLOR)
	newBar(crosshair, UDim2.fromOffset(2, 8), UDim2.new(0.5, 0, 0.5, 13), TEXT_COLOR)
	newBar(crosshair, UDim2.fromOffset(8, 2), UDim2.new(0.5, -13, 0.5, 0), TEXT_COLOR)
	newBar(crosshair, UDim2.fromOffset(8, 2), UDim2.new(0.5, 13, 0.5, 0), TEXT_COLOR)
	newBar(crosshair, UDim2.fromOffset(3, 3), UDim2.fromScale(0.5, 0.5), TEXT_COLOR)

	-- Hitmarker: a small X, hidden until the server confirms a hit.
	local hitmarker =
		newFrame(gui, "Hitmarker", UDim2.fromOffset(26, 26), UDim2.fromScale(0.5, 0.5), Vector2.new(0.5, 0.5))
	hitmarker.BackgroundTransparency = 1
	hitmarker.Visible = false
	newBar(hitmarker, UDim2.fromOffset(2, 18), UDim2.fromScale(0.5, 0.5), HIT_COLOR, 45)
	newBar(hitmarker, UDim2.fromOffset(2, 18), UDim2.fromScale(0.5, 0.5), HIT_COLOR, -45)

	-- Top bar: phase, timer, round number.
	local topBar = newPanel(gui, "TopBar", UDim2.fromOffset(440, 62), UDim2.new(0.5, 0, 0, 12), Vector2.new(0.5, 0))
	local phaseLabel = newLabel(
		topBar,
		"Phase",
		UDim2.new(1, -20, 0, 26),
		UDim2.fromOffset(10, 6),
		20,
		Enum.TextXAlignment.Center,
		Enum.Font.GothamBold,
		ACCENT_COLOR
	)
	local timerLabel = newLabel(topBar, "Timer", UDim2.new(0.5, -10, 0, 24), UDim2.fromOffset(10, 32), 20)
	local roundLabel =
		newLabel(topBar, "Round", UDim2.new(0.5, -10, 0, 24), UDim2.new(0.5, 0, 0, 32), 20, Enum.TextXAlignment.Right)

	-- Bottom left: credits and the weapon in hand.
	local walletPanel = newPanel(gui, "Wallet", UDim2.fromOffset(240, 76), UDim2.new(0, 16, 1, -16), Vector2.new(0, 1))
	local creditsLabel = newLabel(
		walletPanel,
		"Credits",
		UDim2.new(1, -20, 0, 28),
		UDim2.fromOffset(10, 8),
		22,
		nil,
		Enum.Font.GothamBold
	)
	local weaponLabel = newLabel(
		walletPanel,
		"Weapon",
		UDim2.new(1, -20, 0, 24),
		UDim2.fromOffset(10, 40),
		16,
		nil,
		Enum.Font.GothamMedium,
		DIM_TEXT_COLOR
	)

	-- Bottom centre: the controls, always on screen.
	local hintPanel = newPanel(gui, "Hint", UDim2.fromOffset(760, 34), UDim2.new(0.5, 0, 1, -12), Vector2.new(0.5, 1))
	local hintLabel =
		newLabel(hintPanel, "Controls", UDim2.fromScale(1, 1), UDim2.fromScale(0, 0), 18, Enum.TextXAlignment.Center)
	hintLabel.Text = CONTROLS_HINT

	-- Buy prompt, above the controls line, buy phase only.
	local buyPanel =
		newPanel(gui, "BuyPrompt", UDim2.fromOffset(780, 38), UDim2.new(0.5, 0, 1, -54), Vector2.new(0.5, 1))
	buyPanel.Visible = false
	local buyLabel = newLabel(
		buyPanel,
		"BuyText",
		UDim2.fromScale(1, 1),
		UDim2.fromScale(0, 0),
		18,
		Enum.TextXAlignment.Center,
		Enum.Font.GothamBold,
		ACCENT_COLOR
	)
	buyLabel.Text = buildBuyPromptText()

	-- State + render -----------------------------------------------------------

	local state = {
		phase = Shared.Enums.Phase.Lobby,
		round = nil,
		credits = nil,
		loadout = nil,
		dead = false,
		phaseEndsAt = nil,
	}

	local function equippedName()
		local loadout = state.loadout
		if type(loadout) ~= "table" then
			return "—"
		end
		return weaponName(loadout.primary) or weaponName(loadout.sidearm) or weaponName(loadout.melee) or "—"
	end

	local function apply()
		phaseLabel.Text = PHASE_LABELS[state.phase] or "WARMUP"
		roundLabel.Text = if state.round ~= nil then ("ROUND %d"):format(state.round) else "ROUND —"
		creditsLabel.Text = if state.credits ~= nil then ("CREDITS  %d"):format(state.credits) else "CREDITS  —"
		weaponLabel.Text = ("IN HAND  %s"):format(equippedName())
		crosshair.Visible = not state.dead
		buyPanel.Visible = state.phase == Shared.Enums.Phase.BuyPhase
	end

	local function setPhase(phase, round, duration)
		if phase ~= nil then
			state.phase = phase
		end
		if round ~= nil then
			state.round = round
		end
		state.phaseEndsAt = if duration ~= nil then os.clock() + duration else nil
		apply()
	end

	local function timerText()
		local endsAt = state.phaseEndsAt
		if endsAt == nil then
			return "--:--"
		end
		local seconds = math.max(0, math.ceil(endsAt - os.clock()))
		return ("%d:%02d"):format(seconds // 60, seconds % 60)
	end

	-- Local countdown display; the server's own tick decides the real phase end.
	task.spawn(function()
		while gui.Parent ~= nil do
			timerLabel.Text = timerText()
			task.wait(TIMER_TICK)
		end
	end)

	-- The seam -----------------------------------------------------------------

	local connections = {}
	local function on(eventName, fn)
		table.insert(connections, EventBus.Subscribe(eventName, fn))
	end

	on("MatchSnapshot", function(snapshot)
		if type(snapshot) ~= "table" then
			return
		end
		setPhase(snapshot.phase, tonumber(snapshot.round), PHASE_DURATIONS[snapshot.phase])
	end)

	on("BuyPhaseStarted", function(payload)
		local round = if type(payload) == "table" then tonumber(payload.round) else nil
		setPhase(Shared.Enums.Phase.BuyPhase, round, Shared.RunConfig.BuyPhaseDuration)
	end)

	-- The action phase arms its own countdown on RoundStarted, which the server
	-- fires in the same frame, so this only needs to take the prompt away.
	on("BuyPhaseEnded", function()
		buyPanel.Visible = false
	end)

	on("RoundStarted", function(payload)
		local round = if type(payload) == "table" then tonumber(payload.round) else nil
		setPhase(Shared.Enums.Phase.Action, round, Shared.RunConfig.RoundDuration)
	end)

	on("RoundEnded", function(payload)
		local round = if type(payload) == "table" then tonumber(payload.round) else nil
		setPhase(Shared.Enums.Phase.RoundEnd, round, Shared.RunConfig.RoundEndPause)
	end)

	-- Match end: no countdown (the rematch vote has no deadline), and the R key
	-- in the controls line is the way out.
	on("MatchEnded", function()
		setPhase(Shared.Enums.Phase.MatchEnd, nil, nil)
	end)

	-- Credits arrive for EVERY player on a round-wide award, so only this
	-- player's own balance is drawn. A purchase payload also carries the new
	-- loadout; a round award does not, and leaves the in-hand line untouched.
	on("CreditsChanged", function(payload)
		if type(payload) ~= "table" or payload.playerId ~= player.UserId then
			return
		end
		local balance = tonumber(payload.balance)
		if balance ~= nil then
			state.credits = balance
		end
		if type(payload.loadout) == "table" then
			state.loadout = payload.loadout
		end
		apply()
	end)

	-- CombatController re-reads the loadout from the server (the ledger is the
	-- only authority on what is in hand) and forwards it here.
	on("LoadoutChanged", function(loadout)
		if type(loadout) ~= "table" then
			return
		end
		state.loadout = loadout
		apply()
	end)

	on("HitConfirmed", function()
		hitmarker.Visible = true
		task.delay(HITMARKER_SECONDS, function()
			hitmarker.Visible = false
		end)
	end)

	-- Death: the crosshair goes away while the local character is dead.
	local function watchCharacter(character)
		state.dead = false
		apply()
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid == nil then
			humanoid = character:WaitForChild("Humanoid", 5)
		end
		if humanoid == nil then
			return
		end
		humanoid.Died:Connect(function()
			state.dead = true
			apply()
		end)
	end

	player.CharacterAdded:Connect(watchCharacter)
	if player.Character ~= nil then
		watchCharacter(player.Character)
	end

	apply()
	timerLabel.Text = timerText()

	return {
		gui = gui,
		disconnect = function()
			for _, disconnect in connections do
				disconnect()
			end
			gui:Destroy()
		end,
	}
end

return Hud
