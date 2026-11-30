--!strict
--[[
	Client/Net/Remote.lua — the ONE way a controller calls a Knit service.

	THE BUG THIS EXISTS FOR (2026-11, owner report: "buying, shooting and
	respawn do not work"). Every client→server call in the game was written

		Service.Method:InvokeAsync(...)

	and that is not Knit. With ServicePromises on — Knit's default — a Client
	method is reflected onto the client as a plain FUNCTION that returns a
	Promise:

		Service:Method(args):andThen(function(answer) ... end)

	(packages/knit/docs/services.md:165 and 414,
	packages/knit/test/client/KnitClientTest.client.lua:15). There is no
	`:InvokeAsync` field on a function, so the call threw "attempt to index
	function with 'InvokeAsync'" INSIDE the pcall that wrapped it — and every
	request silently became "the server did not answer":

	  * FetchMatchState never returned -> the controller's `phase` stayed nil, and
	    TryFire / TryBuyKey both gate on the phase, so the trigger and the buy
	    keys dropped every input without a word (silent by design, which is why
	    this looked like "the game is broken" rather than an error);
	  * FetchLoadout never returned -> nothing was ever "in hand", so even a
	    passed phase gate refused with "nothing equipped";
	  * ReportActive never landed -> the server's AFK kick demoted the player to
	    spectator after 60 s (team = nil, no round registration -> DEAD on every
	    shot);
	  * RequestPurchase / RequestRematchVote / RequestBeaconInteract: same shape,
	    same silence.

	WHY IT SURVIVED THE HARNESS: the headless client stub exposed the method as
	`{ InvokeAsync = fn }`, i.e. it implemented the wrong shape, so 84/84 checks
	proved a call the engine never provides. tests/lib/harness.lua now builds the
	real shape (function -> Promise) and round_loop.lua pins it.

	Keeping the shape in ONE place so no controller can invent it again, and so
	a shape mismatch is LOUD: one warning in Output instead of silence.
]]

local Remote = {}

--[[
	Call one client-exposed Knit remote method and return its answer, or
	`nil, reason` when there is no answer.

	Handles both shapes so a caller never has to know which one it is talking to:
	  * real Knit with ServicePromises = true (the shipped default): the method
	    returns a Promise -> wait on it;
	  * ServicePromises = false, or a plain value: returned as-is.
]]
function Remote.call(remote, ...)
	if type(remote) ~= "function" then
		-- The reflected service did not carry this method at all (a service that
		-- failed to start, a renamed remote). Say so once, loudly.
		warn(("[Net] not a Knit client method (got %s) - call not sent"):format(typeof(remote)))
		return nil, "NOT_A_REMOTE"
	end
	local ok, result = pcall(remote, ...)
	if not ok then
		warn(("[Net] remote call errored: %s"):format(tostring(result)))
		return nil, tostring(result)
	end
	-- A Promise: wait for it. `:await()` raises on rejection, so it gets its own
	-- pcall — a refused remote is a reason string, never a thrown remote.
	if type(result) == "table" and type(result.await) == "function" then
		local awaited, value = pcall(result.await, result)
		if not awaited then
			warn(("[Net] remote rejected: %s"):format(tostring(value)))
			return nil, tostring(value)
		end
		return value
	end
	return result
end

return Remote
