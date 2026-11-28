--!strict
--[[
	HudController (Knit client) — starts Client/UI/Hud.lua, the playable-pass HUD.

	WHY A CONTROLLER AND NOT A LINE IN init.client.lua: the HUD has to start
	AFTER Knit.Start has run the other controllers' KnitInit (they are what
	subscribe to the EventBus and forward the server's signals), and KnitStart is
	exactly that point. init.client.lua is also the file the headless harness
	executes with a deliberately narrow set of Roblox globals, so building
	Instances from it would fail there for reasons that have nothing to do with
	the HUD.

	THE HUD ITSELF BINDS ONLY TO EventBus (Client/UI/Hud.lua) — it never calls a
	Knit service, and this controller does not either: it owns no state, no
	signals and no remotes, it just builds the screen once.

	A failed HUD must never take the client boot down with it (Knit.Start's
	promise is caught and warned in init.client.lua, which would also swallow the
	Match/Combat controllers): the start call is pcall'd, so a UI error costs the
	screen and nothing else.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Knit = require(ReplicatedStorage:WaitForChild("Packages"):WaitForChild("Knit"))

local Hud = require(script.Parent.Parent.UI.Hud)

local HudController = Knit.CreateController({
	Name = "Hud",
})

function HudController:KnitStart()
	local ok, err = pcall(Hud.start)
	if not ok then
		warn(("[BEACON PROTOCOL] HUD failed to start: %s"):format(tostring(err)))
	end
end

return HudController
