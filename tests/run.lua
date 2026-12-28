-- Runs outside the game: lua5.1 tests/run.lua
local Routes = assert(loadfile("kit/Routes.lua"))()
local passed, failed = 0, 0
local function test(name, body)
	local ok, problem = pcall(body)
	if ok then passed = passed + 1 else failed = failed + 1; print("FAIL " .. name .. "\n  " .. tostring(problem)) end
end
local function same(expected, actual)
	if expected ~= actual then error(("expected %s, got %s"):format(tostring(expected), tostring(actual)), 2) end
end
local function near(expected, actual)
	if math.abs(expected - actual) > 0.01 then error(("expected %s, got %s"):format(tostring(expected), tostring(actual)), 2) end
end
local function names(list)
	local out = {}
	for i, stop in ipairs(list) do out[i] = stop.name end
	return table.concat(out, " ")
end
local function modes(list)
	local out = {}
	for i, leg in ipairs(list) do out[i] = leg.mode end
	return table.concat(out, " ")
end

-- Two zones of 1,000 by 1,000 yards side by side, so 1 on the map is 10 yards. Riding is 10 yards a second with no
-- detour, so 1 on the map is also 1 second.
local EASY = { speed = 10, detour = 1, board = 0, stop = 0, dock = 0, hearth = 20 }
local function world(more)
	local w = {
		zones = {
			[1] = { name = "West", continent = 1, north = 1000, west = 2000, height = 1000, width = 1000 },
			[2] = { name = "East", continent = 1, north = 1000, west = 1000, height = 1000, width = 1000 },
			[3] = { name = "Isle", continent = 2, north = 1000, west = 1000, height = 1000, width = 1000 },
			[4] = { name = "City", continent = 1, north = 1000, west = 2000, height = 500, width = 500, within = 1 },
		},
		nodes = {}, flights = {}, boats = {}, links = {},
	}
	for name, value in pairs(more or {}) do w[name] = value end
	return w
end
local function options(more)
	local o = {}
	for name, value in pairs(EASY) do o[name] = value end
	for name, value in pairs(more or {}) do o[name] = value end
	return o
end
local function plan(w, request, more) return Routes.New(w, options(more)):Plan(request) end
local function at(map, x, y, name) return { map = map, x = x, y = y, name = name } end

test("a map spot becomes yards and comes back", function()
	local w = world()
	local north, west = Routes.Yards(w, 1, 25, 40)
	same(600, north); same(1750, west)
	local x, y = Routes.Spot(w, 1, north, west)
	near(25, x); near(40, y)
end)

test("a ride is the straight line with the detour", function()
	-- 30 across and 40 down is 50 on the map, 500 yards. Times 1.3 at 10 yards a second: 65 seconds, and 20 at the stop.
	local p = plan(world(), { start = at(1, 0, 0), stops = { at(1, 30, 40, "a") } }, { detour = 1.3, stop = 20 })
	near(85, p.seconds); same("ride", modes(p.legs[1])); near(65, p.legs[1][1].seconds)
end)

test("a city needs no pass to the zone around it", function()
	-- 100 on the city map is its far corner, 500 yards in: 50 on the zone's own map.
	near(10, plan(world(), { start = at(4, 100, 0), stops = { at(1, 60, 0, "a") } }).seconds)
end)

test("without a pass the next zone can't be reached", function()
	local p = plan(world(), { start = at(1, 90, 50), stops = { at(2, 10, 50, "a"), at(1, 50, 50, "b") } })
	same("b", names(p.stops)); same("a", names(p.unreachable))
end)

local PASS = { { name = "Gap", from = { map = 1, x = 100, y = 0 }, to = { map = 2, x = 0, y = 0 } } }

test("a pass is the only way between zones", function()
	-- 30 up to the pass and 30 down again, not 20 straight across.
	local p = plan(world({ links = PASS }), { start = at(1, 100, 30), stops = { at(2, 0, 30, "a") } })
	near(60, p.seconds); same("ride pass ride", modes(p.legs[1])); same("Gap", p.legs[1][1].name)
end)

test("a pass can be one way, for one side, for a key, timed or avoided", function()
	local function reach(link, from, to, more)
		link.name, link.from, link.to = "Gap", PASS[1].from, PASS[1].to
		local p = plan(world({ links = { link } }), { start = from, stops = { to } }, more)
		return p.stops[1] and p.seconds
	end
	local west, east = at(1, 100, 0, "w"), at(2, 0, 0, "e")
	near(0, reach({ oneWay = true }, west, east)); same(nil, reach({ oneWay = true }, east, west))
	near(0, reach({ side = 1 }, west, east)); same(nil, reach({ side = 2 }, west, east)); near(0, reach({ side = 2 }, west, east, { side = 2 }))
	same(nil, reach({ item = 7 }, west, east)); same(nil, reach({ item = 7 }, west, east, { items = { [8] = true } }))
	near(0, reach({ item = 7 }, west, east, { items = { [7] = true } }))
	near(45, reach({ seconds = 45 }, west, east))
	same(nil, reach({}, west, east, { avoid = { [2] = true } }))
end)

test("a traced pass is timed along its path", function()
	-- From 90,0 in the west down to 90,30, across the border to 10,30 in the east, and up to 10,0: 30 + 20 + 30 = 80.
	-- Straight across would be 20. The detour is only for straight lines.
	local road = { name = "Road", from = { map = 1, x = 90, y = 0 }, to = { map = 2, x = 10, y = 0 }, path = { { map = 1, x = 90, y = 30 }, { map = 2, x = 10, y = 30 } } }
	local west, east = at(1, 90, 0, "w"), at(2, 10, 0, "e")
	local there = plan(world({ links = { road } }), { start = west, stops = { east } }, { detour = 1.3 })
	near(80, there.seconds); same("pass", modes(there.legs[1])); same(1, there.legs[1][1].path[1].map)
	local back = plan(world({ links = { road } }), { start = east, stops = { west } }, { detour = 1.3 })
	near(80, back.seconds); same(2, back.legs[1][1].path[1].map); same(1, back.legs[1][1].path[2].map)
	road.seconds = 45
	near(45, plan(world({ links = { road } }), { start = west, stops = { east } }).seconds)
end)

-- Zone 5 is a square of 10 by 10 cells of 16.67 yards in the corner of the grid, so 10 on the map is one cell. Spots are given by cell.
local CELL = 1600 / 3 / 32
local function field(rows)
	local w = world()
	w.zones[5] = { name = "Field", continent = 1, north = CELL * 1024, west = CELL * 1024, height = CELL * 10, width = CELL * 10 }
	local letters = {}
	local function is(x, y) local c = rows[y] and rows[y]:sub(x, x); return c and c ~= "" and c ~= "#" end
	for y = 1, 10 do
		for x = 1, 10 do
			local value = 0
			if is(x, y) then
				value = 1 + (is(x + 1, y) and 1 or 0) + (is(x, y + 1) and 2 or 0)
				if rows[y]:sub(x, x) == "~" then value = value + 4 end
			end
			letters[#letters + 1] = string.char(65 + value)
		end
	end
	w.ground = { [5] = { left = 0, top = 0, width = 10, cells = table.concat(letters) } }
	return w
end
local function cell(x, y, name) return at(5, x * 10 - 5, y * 10 - 5, name) end
local CLEAR = "          "

test("a ride goes round blocked ground", function()
	-- From cell 1,1 to 5,1 with column 3 blocked down to row 4. Slanted to 2,2 (7), down to 2,4 (10), slanted to 3,5 and on to 4,4 (14),
	-- up to 4,2 (10), slanted to 5,1 (7): 48, where one cell is 5. 9.6 cells. A slanted step needs only one side of its corner open.
	local wall = "  #       "
	local w = field({ wall, wall, wall, wall, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	local p = plan(w, { start = cell(1, 1), stops = { cell(5, 1, "a") } })
	near(9.6 * CELL / 10, p.seconds); same("ride", modes(p.legs[1]))
	-- It bends before the wall, below it and behind it. A line right to the middle one would cut the corners of the wall.
	local bends = {}
	for i, b in ipairs(p.legs[1][1].path) do bends[i] = b.x .. "," .. b.y end
	same("15,35 25,45 35,35", table.concat(bends, " "))
	-- Over open ground it is the four cells between them, and has no bends.
	p = plan(field({ CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR }), { start = cell(1, 1), stops = { cell(5, 1, "a") } })
	near(4 * CELL / 10, p.seconds); same(nil, p.legs[1][1].path)
end)

local SPLIT = "    #     "
local HALVES = { SPLIT, SPLIT, SPLIT, SPLIT, SPLIT, SPLIT, SPLIT, SPLIT, SPLIT, SPLIT }

test("ground that is cut off needs a tunnel in the same zone", function()
	local request = { start = cell(3, 1), stops = { cell(7, 1, "a") } }
	same("a", names(plan(field(HALVES), request).unreachable))
	-- One cell to the tunnel, two through it and one on.
	local w = field(HALVES)
	w.links = { { name = "Tunnel", from = { map = 5, x = 35, y = 5 }, to = { map = 5, x = 55, y = 5 } } }
	local p = plan(w, request)
	near(4 * CELL / 10, p.seconds); same("ride pass ride", modes(p.legs[1]))
end)

test("a lift leads to a bridge over the ground", function()
	-- Below, everything is open but column 5. Above, a bridge along row 1 from cell 3 to 8 leads to a plateau at 9,1 to 10,1, where nothing lies below.
	local below = "    #  #  "
	local rest = "    #  ###"
	local w = field({ below, rest, rest, rest, rest, rest, rest, rest, rest, rest })
	-- At cell 3, a surface that leads to none of the first ones. At 4 to 7, each leads to the one before it. At 8 as well, and east to cell 9.
	w.ground[5].more = "3Aa1A-1a1A-1a1A-1a1A-1a1B-1a"
	local request = { start = cell(1, 1), stops = { cell(10, 1, "a") } }
	same("a", names(plan(w, request).unreachable))
	-- Two cells to the lift, 30 seconds up and seven cells over the bridge.
	w.links = { { name = "Lift", from = { map = 5, x = 25, y = 5 }, to = { map = 5, x = 25, y = 5, up = true } } }
	local p = plan(w, request)
	near(9 * CELL / 10 + 30, p.seconds); same("ride pass ride", modes(p.legs[1]))
	-- A spot under the bridge is on the ground. The plateau is no way to it.
	near(3 * CELL / 10, plan(w, { start = cell(1, 1), stops = { cell(4, 1, "b") } }).seconds)
end)

test("a spot in a city below other ground is in the city", function()
	-- Everything is open above. Below row 1, a street leads from cell 3 to cell 6 and nowhere else.
	local w = field({ CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	w.zones[6] = { name = "City", continent = 1, within = 5, north = CELL * 1024, west = CELL * 1024, height = CELL * 10, width = CELL * 10 }
	w.ground[5].more, w.ground[5].built = "3Ac1A-1c1A-1c1A-1c", { [6] = true }
	local from, to = at(6, 25, 5), at(6, 55, 5, "a")
	near(3 * CELL / 10, plan(w, { start = from, stops = { to } }).seconds)
	-- The same spot on the map of the zone is above, and nothing leads down.
	same("a", names(plan(w, { start = cell(1, 1), stops = { to } }).unreachable))
	near(5 * CELL / 10, plan(w, { start = cell(1, 1), stops = { cell(6, 1, "a") } }).seconds)
end)

test("a spot at a flight point is on the same floor", function()
	-- The flight point stands on a platform over cell 3, which leads nowhere: the ground under it is cut off from who stands there.
	local w = field({ CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	w.nodes = { [7] = { name = "Tower", map = 5, north = CELL * 1023.5, west = CELL * 1021.5, side = 3 }, [8] = { name = "Far", map = 1, north = 0, west = 0, side = 3 } }
	w.flights = { { 7, 8, 60, 0 } }
	w.ground[5].more = "3Aa"
	local places = Routes.Measure(w, 5)
	w.ground[5].places, w.ground[5].on, w.ground[5].rides = places, { 101 }, { {} }
	near(60, plan(w, { start = cell(3, 1), stops = { at(1, 0, 0, "a") } }).legs[1][1].seconds)
	same("b", names(plan(w, { start = cell(3, 1), stops = { cell(6, 1, "b") } }).unreachable))
end)

test("a bend lies where the ground of its cell is", function()
	-- Column 3 is blocked down to row 4, and the way round it is cell 3,5 (number 43). It is a ledge along the south edge: the spot in the
	-- first column of the last row, m, is 1/8 of a cell from the west and 7/8 from the north. The cells before and after it are 2,4 and 4,4.
	local wall = "  #       "
	local w = field({ wall, wall, wall, wall, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	w.ground[5].points = "43m"
	local path = plan(w, { start = cell(1, 1), stops = { cell(5, 1, "a") } }).legs[1][1].path
	local found
	for _, p in ipairs(path) do if math.abs(p.x - 21.25) < 0.01 and math.abs(p.y - 48.75) < 0.01 then found = true end end
	same(true, found)
end)

test("a way over open ground is straight, and one along a ledge is not", function()
	-- From 1,1 to 9,5 the cells go slanted and then on, with a bend between. With room to both sides the straight line is taken.
	local all = { CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR }
	local request = { start = cell(2, 2), stops = { cell(9, 5, "a") } }
	local function off(w)
		local most = 0
		for _, p in ipairs(plan(w, request).legs[1][1].path or {}) do most = math.max(most, math.abs((p.y - 15) - (p.x - 15) * 30 / 70)) end
		return most
	end
	same(true, off(field(all)) < 6)
	-- Every cell of row 5 has its way along the south edge (n, 3/8 and 7/8): the bends stay there.
	local w = field(all)
	w.ground[5].points = "41nnnnnnnnnn"
	local path = plan(w, { start = cell(2, 5), stops = { cell(9, 5, "a") } }).legs[1][1].path
	near(48.75, path[1].y)
end)

test("a dungeon door is on its own floor", function()
	-- The door lies in cell 3, on a floor under the hill (number 101) that leads to cell 2 and not to the hill. Column 4 is blocked.
	local wall = "   #      "
	local w = field({ wall, wall, wall, wall, wall, wall, wall, wall, wall, wall })
	w.ground[5].more = "3Aa"
	same("", names(plan(w, { start = cell(2, 1), stops = { cell(3, 1, "door") } }).unreachable))
	w.ground[5].doors = { { CELL * 1023.5, CELL * 1021.5, 101 } }
	same("door", names(plan(w, { start = cell(2, 1), stops = { cell(3, 1, "door") } }).unreachable))
	w.ground[5].more, w.ground[5].grid = "3Ea", nil
	near(CELL / 10, plan(w, { start = cell(2, 1), stops = { cell(3, 1, "door") } }).seconds)
end)

test("a bridge is ridden from its ends", function()
	-- Column 5 is blocked. A bridge over it along row 1 meets the ground at cells 3 and 7.
	local below = "    #     "
	local w = field({ below, below, below, below, below, below, below, below, below, below })
	-- Over cells 4 to 6: the first leads west to cell 3, the last east to cell 7, and each to the one before it.
	w.ground[5].more = "4Ea1A-1a1B-1a"
	near(8 * CELL / 10, plan(w, { start = cell(1, 1), stops = { cell(9, 1, "a") } }).seconds)
	-- Cell 4 lies under the bridge: one back to its end, then six over it.
	near(7 * CELL / 10, plan(w, { start = cell(4, 1), stops = { cell(9, 1, "a") } }).seconds)
end)

test("swimming is slower than riding", function()
	-- Two cells of water: riding to the first counts as swimming, then one between them and one out: 3 x 12, and one ride of 5. 41 / 5 cells.
	local row = " ~~  #####"
	local w = field({ row })
	near(41 / 5 * CELL / 10, plan(w, { start = cell(1, 1), stops = { cell(5, 1, "a") } }).seconds)
end)

test("a spot just off the open ground starts beside it", function()
	-- The spot is in the middle of blocked cell 5,1, one cell from the open one, which counts as standing there.
	local p = plan(field(HALVES), { start = cell(1, 1), stops = { cell(5, 1, "a") } })
	near(4 * CELL / 10, p.seconds)
end)

test("rides between places that never move come from the file", function()
	local w = field(HALVES)
	w.links = {
		{ name = "Tunnel", from = { map = 5, x = 35, y = 5 }, to = { map = 5, x = 55, y = 5 } },
		{ name = "Far", from = { map = 5, x = 5, y = 5 }, to = { map = 1, x = 0, y = 0 } },
		{ name = "On the way", from = { map = 5, x = 25, y = 5 }, to = { map = 1, x = 50, y = 50 } },
	}
	-- On the left, the third lies two cells from one and one cell from the other. Their own ride of three leads past it and is left out.
	-- Nothing can be ridden to the end on the right.
	local places, rides, on = Routes.Measure(w, 5)
	same("5:35:5 5:55:5 5:5:5 5:25:5", table.concat(places, " "))
	same("4 6 1 3", table.concat(on, " "))
	local list = {}
	for number, row in ipairs(rides) do for k = 1, #row, 2 do list[#list + 1] = number .. "-" .. row[k] .. "=" .. row[k + 1] end end
	same("4-1=17 4-3=33", table.concat(list, " "))
	-- Said to be 1,000 yards, a ride takes 100 seconds.
	w.links[3], w.ground[5].places, w.ground[5].rides = nil, { "5:5:5", "5:35:5" }, { {}, { 1, 1000 } }
	local trip = Routes.New(w, options())
	local yards = {}
	for index, far in pairs(trip:Rides(trip.inZone[5][3])) do yards[#yards + 1] = trip.places[index].x .. "=" .. far end
	same("35=1000", table.concat(yards, " "))
end)

test("the land itself leads to the next zone", function()
	local w = field({ CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	-- Zone 6 lies just east of zone 5, and cell 10,1 leads to its cell 1,1.
	w.zones[6] = { name = "Next", continent = 1, north = CELL * 1024, west = CELL * 1014, height = CELL * 10, width = CELL * 10 }
	w.ground[6] = { left = 10, top = 0, width = 10, cells = w.ground[5].cells }
	w.ground.ways = { { 5, 95, 5, 10, 6, 5, 5, 1 } }
	-- Two cells to the border, one over it and two on. And the same back.
	local there = plan(w, { start = cell(8, 1), stops = { at(6, 25, 5, "a") } })
	near(5 * CELL / 10, there.seconds); same("ride pass ride", modes(there.legs[1])); same("Next", there.legs[1][2].name)
	near(5 * CELL / 10, plan(w, { start = at(6, 25, 5), stops = { cell(8, 1, "a") } }).seconds)
	same("a", names(plan(w, { start = cell(8, 1), stops = { at(6, 25, 5, "a") } }, { avoid = { [6] = true } }).unreachable))
end)

test("a spot over the border belongs to the zone whose ground it is on", function()
	local w = field({ CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR, CLEAR })
	-- The map of zone 6 also shows the last two columns of zone 5, which are blocked in its own cells.
	w.zones[6] = { name = "Next", continent = 1, north = CELL * 1024, west = CELL * 1016, height = CELL * 10, width = CELL * 10 }
	w.ground[6] = { left = 8, top = 0, width = 10, cells = ("A2E7D"):rep(9) .. "A2C7B" }
	w.ground.ways = { { 5, 95, 5, 10, 6, 25, 5, 3 } }
	-- From cell 1,1 of zone 5 to its cell 9,1, told as 5,5 on the map of zone 6: eight cells, and never over the border.
	local p = plan(w, { start = cell(1, 1), stops = { at(6, 5, 5, "a") } })
	near(8 * CELL / 10, p.seconds); same("ride", modes(p.legs[1]))
end)

local function flights(more)
	local w = world({
		nodes = {
			[10] = { name = "One", map = 1, north = 1000, west = 2000, side = 1 }, [11] = { name = "Two", map = 1, north = 0, west = 1000, side = 3 },
			[12] = { name = "Three", map = 3, north = 1000, west = 1000, side = 1 },
		},
		flights = { { 10, 11, 40, 50 }, { 11, 12, 30, 25 }, { 11, 10, 40, 50 } },
	})
	for name, value in pairs(more or {}) do w[name] = value end
	return w
end

test("a flight is used when it is quicker", function()
	-- Corner to corner is 141.42 by riding and 10 + 40 by flying.
	local p = plan(flights(), { start = at(1, 0, 0), stops = { at(1, 100, 100, "a") } }, { board = 10 })
	near(50, p.seconds); same("fly", p.legs[1][1].mode); same("Two", p.legs[1][1].name); same(50, p.cost)
	near(141.42, plan(flights(), { start = at(1, 0, 0), stops = { at(1, 100, 100, "a") } }, { board = 200 }).seconds)
end)

test("flying on needs no second flight master", function()
	-- 10 to board once, then 40 and 30 in the air.
	local p = plan(flights(), { start = at(1, 0, 0), stops = { at(3, 0, 0, "a") } }, { board = 10 })
	near(80, p.seconds); same("fly", modes(p.legs[1])); same("Three", p.legs[1][1].name)
	same("Two", table.concat(p.legs[1][1].via, " ")); same(75, p.cost)
end)

test("only known flights of your own side", function()
	local function reached(more) return #plan(flights(), { start = at(1, 0, 0), stops = { at(3, 0, 0, "a") } }, more).stops end
	same(1, reached()); same(0, reached({ side = 2 })); same(0, reached({ known = { [10] = true, [11] = true } }))
	same(1, reached({ known = { [10] = true, [11] = true, [12] = true } }))
end)

test("a boat takes half its round to come, then sails", function()
	-- Sailing 100 there and 120 back with 60 at each dock is a round of 340: wait 170, sail 100. Back: 170 and 120.
	local boats = { { docks = { { name = "Pier", map = 1, x = 0, y = 0 }, { name = "Isle Pier", map = 3, x = 0, y = 0 } }, sail = { 100, 120 } } }
	local w = world({ boats = boats })
	local p = plan(w, { start = at(1, 0, 0), stops = { at(3, 0, 0, "a") } }, { dock = 60 })
	near(270, p.seconds); same("boat", p.legs[1][1].mode); same("Isle Pier", p.legs[1][1].name)
	near(290, plan(w, { start = at(3, 0, 0), stops = { at(1, 0, 0, "a") } }, { dock = 60 }).seconds)
	boats[1].side = 2
	same(0, #plan(w, { start = at(1, 0, 0), stops = { at(3, 0, 0, "a") } }).stops)
end)

test("a boat with three docks calls at the middle one", function()
	-- Round: 10 + 20 + 30 sailing and 3 x 60 docked = 240. To the third dock: wait 120, sail 10, dock 60, sail 20.
	local boats = { { docks = { { name = "A", map = 1, x = 0, y = 0 }, { name = "B", map = 2, x = 50, y = 50 }, { name = "C", map = 3, x = 0, y = 0 } }, sail = { 10, 20, 30 } } }
	near(210, plan(world({ boats = boats }), { start = at(1, 0, 0), stops = { at(3, 0, 0, "a") } }, { dock = 60 }).seconds)
end)

test("the order is the quickest one", function()
	-- From the left edge, along a line: any other order doubles back.
	local stops = { at(1, 60, 0, "c"), at(1, 20, 0, "a"), at(1, 90, 0, "d"), at(1, 40, 0, "b") }
	local p = plan(world(), { start = at(1, 0, 0), stops = stops })
	same("a b c d", names(p.stops)); near(90, p.seconds)
end)

test("where it finishes changes the order", function()
	-- Start at 50 with stops at 40 and 80. Ending anywhere: 40 first (10 + 40). Ending at 0: 80 first (30 + 40, then 40 home).
	local stops = { at(1, 40, 0, "a"), at(1, 80, 0, "b") }
	same("a b", names(plan(world(), { start = at(1, 50, 0), stops = stops }).stops))
	local p = plan(world(), { start = at(1, 50, 0), stops = stops, finish = at(1, 0, 0) })
	same("b a", names(p.stops)); near(110, p.seconds); same("ride", modes(p.back))
end)

test("a hearthstone home is used when it is quicker", function()
	-- With it, 40 then 80 costs 10 + 40 and 20 to hearth.
	local stops = { at(1, 40, 0, "a"), at(1, 80, 0, "b") }
	local p = plan(world(), { start = at(1, 50, 0), stops = stops, finish = at(1, 0, 0), hearth = at(1, 0, 0, "Inn") })
	same("a b", names(p.stops)); near(70, p.seconds); same("hearth", p.back[1].mode); same("Inn", p.back[1].name)
end)

test("a finish with no way to it is reported, not ridden to", function()
	local p = plan(world(), { start = at(1, 0, 0), stops = { at(1, 10, 0, "a") }, finish = at(2, 50, 50, "Home") })
	same("a", names(p.stops)); same("Home", names(p.unreachable)); same(nil, p.back); near(10, p.seconds)
end)

test("stops at one spot count as one visit", function()
	local p = plan(world(), { start = at(1, 0, 0), stops = { at(1, 10, 0, "a"), at(1, 10, 0, "b") } }, { stop = 20 })
	near(30, p.seconds); same(0, #p.legs[2])
end)

test("standing on the only stop, or no stops at all", function()
	near(0, plan(world(), { start = at(1, 10, 0), stops = { at(1, 10, 0, "a") } }, { stop = 20 }).seconds)
	near(0, plan(world(), { start = at(1, 10, 0), stops = {} }).seconds)
end)

test("its answer is close to the best of every order", function()
	-- A fixed row of made-up numbers, so a failure can be repeated.
	local seed = 7
	local function random() seed = (seed * 16807) % 2147483647; return seed % 1000 / 10 end
	local worst = 1
	for _ = 1, 40 do
		local stops, start = {}, at(1, random(), random())
		for i = 1, 6 do stops[i] = at(1, random(), random(), tostring(i)) end
		local best = math.huge
		local function go(seconds, x, y, left)
			if #left == 0 then best = math.min(best, seconds) return end
			for i, s in ipairs(left) do
				local rest = {}
				for j, o in ipairs(left) do if j ~= i then rest[#rest + 1] = o end end
				go(seconds + math.sqrt((s.x - x) ^ 2 + (s.y - y) ^ 2), s.x, s.y, rest)
			end
		end
		go(0, start.x, start.y, stops)
		worst = math.max(worst, plan(world(), { start = start, stops = stops }).seconds / best)
	end
	assert(worst < 1.1, "up to " .. worst .. " times the best")
end)

test("how long each spot takes, or that there is no way", function()
	local times = Routes.New(world(), options()):Times(at(1, 10, 0), { at(1, 40, 0), at(2, 50, 50), at(1, 10, 0) })
	near(30, times[1]); same(false, times[2]); near(0, times[3])
end)

test("long work pauses often", function()
	local pauses = 0
	plan(world(), { start = at(1, 0, 0), stops = { at(1, 10, 0, "a"), at(1, 20, 0, "b") } }, { pause = function() pauses = pauses + 1 end })
	assert(pauses > 3)
end)

assert(loadfile("tests/shipped.lua"))()(Routes, test)

print(passed .. " passed, " .. failed .. " failed")
if failed > 0 then os.exit(1) end
