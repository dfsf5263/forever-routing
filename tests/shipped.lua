-- The data that ships with the addon loads, and leads where it should.
return function(Routes, test)
	local World = assert(loadfile("kit/World.lua"))()
	World.ground = assert(loadfile("kit/Ground.lua"))()

	local function ride(side, from, to)
		return Routes.New(World, { side = side, speed = 11.2, stop = 0, known = {} })
			:Plan({ start = { map = from[1], x = from[2], y = from[3] }, stops = { { map = to[1], x = to[2], y = to[3], name = "there" } } })
	end

	test("both sides find a way out of their capital", function()
		for side, trip in pairs({ { { 1453, 63, 71 }, { 1429, 42, 65 } }, { { 1454, 49, 69 }, { 1411, 52, 42 } } }) do
			local plan = ride(side, trip[1], trip[2])
			assert(plan.stops[1] and plan.seconds > 30 and plan.seconds < 600, "side " .. side)
		end
	end)

	test("a gorge leads on to a far part of its zone", function()
		local plan = ride(1, { 1452, 60.5, 37.5 }, { 1452, 57.6, 88.1 })
		assert(math.abs(plan.seconds - 242) < 25, tostring(plan.seconds))
	end)
end
