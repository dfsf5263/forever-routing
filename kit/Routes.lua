-- Finds the quickest order to visit a list of spots, and how to travel between them.
-- Plain Lua 5.1 with no game calls, so the same file runs in an addon and in the tests.
-- In an addon it lands in the addon's own table as ns.Routes. World.lua holds the travel data
-- and Ground.lua where the land can be ridden.
local _, ns = ...
local Routes = {}
if type(ns) == "table" then ns.Routes = Routes end

-- Seconds and yards. Any of them can be replaced through the options of New.
Routes.DEFAULTS = {
	speed = 11.2,  -- yards a second on a 60% mount
	detour = 1.3,  -- a ride is this much longer than a straight line, in a zone whose ground is not known
	board = 10,    -- talking to a flight master
	stop = 20,     -- time spent at each spot
	dock = 60,     -- how long a boat waits at each dock
	lift = 30,     -- waiting for a lift and riding it
	hearth = 20,   -- casting the hearthstone and loading
}

local ALLIANCE, HORDE = 1, 2
local BESIDE = 8 -- yards from a flight point or a dock that count as standing at it
local NATURAL = 2 -- how much further off, in squared cells, natural ground counts for a spot in a built city
local FAR = 1e9 -- the time to a place there is no way to
Routes.ALLIANCE, Routes.HORDE = ALLIANCE, HORDE

local BOTH = 3
local function mayUse(side, mine) return side == nil or side == BOTH or mine == BOTH or side == mine end

-- Travel happens on the zone a city lies in, so riding out of a gate needs no pass.
local function around(world, map)
	local zone = world.zones[map]
	return zone and (zone.within or map)
end

-- A map spot (0-100) in yards. North and west grow, as in the game.
function Routes.Yards(world, map, x, y)
	local zone = world.zones[map]
	if not zone then return nil end
	return zone.north - y / 100 * zone.height, zone.west - x / 100 * zone.width, zone.continent
end

-- Yards back to a spot on a map (0-100).
function Routes.Spot(world, map, north, west)
	local zone = world.zones[map]
	return (zone.west - west) / zone.width * 100, (zone.north - north) / zone.height * 100
end

-- The ground --------------------------------------------------------------------------------------------------------

local CELL = 1600 / 3 / 32 -- yards
local EDGE = CELL * 1024 -- the grid starts this far north and west
local ONWARD, ASLANT = 5, 7 -- the cost of going to the next cell, straight or slanted
local SWIM_ONWARD, SWIM_ASLANT = 12, 17 -- swimming is 2.4 times slower than riding
local YARDS = CELL / ONWARD
local ROOM = 0.4 -- cells to both sides of a straight way over open ground
local PAST = 1.005 -- a ride this much longer past another place counts as leading past it
local REACH = 5 -- cells to look around a spot that isn't on open ground itself

local OFTEN = 400 -- cells looked at between two pauses

-- What a cell's number says: 0 is blocked, and the rest is 1 more than the sum of these.
local EAST, SOUTH, WATER = {}, {}, {}
for value = 0, 8 do
	local bits = value - 1
	for _, list in ipairs({ EAST, SOUTH, WATER }) do
		list[value] = value > 0 and bits % 2 == 1
		bits = math.floor(bits / 2)
	end
end

-- The cells of a zone as one string with a byte for each, which takes far less memory than a table. An empty row lies before and
-- after them. Where a cell has more than one surface, such as a bridge over a valley, the others are numbered on from there:
-- under has the cell of each, beside where it leads and where the cells beside it lead to it, and wet whether it is water. natural has the
-- cells of a built city whose first surface is natural ground, above the others that are up on the open ground over a city
-- below it, double the cells with more surfaces than one, and points where in its cell a way leads through a surface.
local function readGround(ground)
	local width, out, count = ground.width, {}, 0
	for letter, times in ground.cells:gmatch("(%a)(%d*)") do
		local many = tonumber(times) or 1
		out[#out + 1] = string.char(letter:byte() - 65):rep(many)
		count = count + many
	end
	local rows = count / width
	local empty = string.char(0):rep(width)
	local grid = { cells = empty .. table.concat(out) .. empty, width = width, rows = rows, last = (rows + 2) * width,
		under = {}, beside = {}, wet = {}, natural = {}, points = {}, double = {}, above = {} }
	local beside, at, index = grid.beside, width, grid.last
	local function join(a, b)
		beside[a], beside[b] = beside[a] or {}, beside[b] or {}
		table.insert(beside[a], b)
		table.insert(beside[b], a)
	end
	for on, leads, others, kind in (ground.more or ""):gmatch("(%d*)(%u)([-%d]*)(%l)") do
		at, index = at + (tonumber(on) or 0), index + 1
		grid.double[at] = true
		local bits = kind:byte() - 97
		grid.under[index], grid.wet[index], grid.above[index] = at, bits % 2 == 1, bits >= 4
		if bits % 4 >= 2 then grid.natural[at] = true end
		local ways = leads:byte() - 65
		for _, step in ipairs({ 1, width, -1, -width }) do
			if ways % 2 == 1 then join(index, at + step) end
			ways = math.floor(ways / 2)
		end
		for back in others:gmatch("%d+") do join(index, index - tonumber(back)) end
	end
	local number = 0
	for on, spot in (ground.points or ""):gmatch("(%d*)(%l)") do
		number = number + (tonumber(on) or 1)
		grid.points[number <= count and number + width or number - count + grid.last] = spot:byte() - 97
	end
	return grid
end

local function gridOf(world, zone)
	local ground = world.ground and world.ground[zone]
	if ground and not ground.grid then ground.grid = readGround(ground) end
	return ground and ground.grid, ground
end

-- Ground.lua counts the surfaces of a zone from 1, the first of each cell and then the others.
local function numbered(grid, number)
	local first = grid.width * grid.rows
	return number <= first and number + grid.width or number - first + grid.last
end

-- The column and row of a surface, from 0.
local function columnRow(grid, index)
	local cell = (grid.under[index] or index) - 1
	return cell % grid.width, math.floor(cell / grid.width) - 1
end

-- Where a way leads through a surface, in yards.
local function pointOf(grid, ground, index)
	local column, row = columnRow(grid, index)
	local spot = grid.points[index]
	local x, y = 0.5, 0.5
	if spot then x, y = (spot % 4 + 0.5) / 4, (math.floor(spot / 4) + 0.5) / 4 end
	return EDGE - (ground.top + row + y) * CELL, EDGE - (ground.left + column + x) * CELL
end

-- The surface nearest to a spot. A dock counts before the water under it, and otherwise the first of a cell before the others there,
-- except for the top of a lift. For a spot in a built city, natural ground
-- counts less, and over one that lies below, all open ground does.
local function cellAt(grid, ground, north, west, up, built)
	local x, y = (EDGE - west) / CELL - ground.left, (EDGE - north) / CELL - ground.top
	local column, row, best = math.floor(x), math.floor(y), nil
	local near = REACH * REACH
	local function look(index, c, r)
		local wet = grid.wet[index]
		if wet == nil then wet = WATER[grid.cells:byte(index)] end
		local wrong = built and (grid.natural[index] or built == "below" and (index <= grid.last or grid.above[index]))
		local far = (c + 0.5 - x) ^ 2 + (r + 0.5 - y) ^ 2 + (wet and 0.5 or 0) + (wrong and NATURAL or 0)
		if far < near or far == near and best and index < best then near, best = far, index end
	end
	local function others()
		for index in pairs(grid.under) do look(index, columnRow(grid, index)) end
	end
	if up then others() end
	if not best then
		for r = math.max(row - REACH, 0), math.min(row + REACH, grid.rows - 1) do
			for c = math.max(column - REACH, 0), math.min(column + REACH, grid.width - 1) do
				local index = (r + 1) * grid.width + c + 1
				if grid.cells:byte(index) > 0 then look(index, c, r) end
			end
		end
		others()
	end
	return best
end

-- Spreads over the ground from one surface until every wanted one is reached. Costs are small whole numbers, so surfaces wait in a
-- ring of lists, one for each cost. Returns the cost to each surface reached, and the one it was reached from.
-- With a single goal it looks that way first: what is left at least, straight and slanted, counts on top of the cost.
local function spread(grid, start, wanted, pause, goal)
	local cost, from, done, left = { [start] = 0 }, {}, {}, 0
	for _ in pairs(wanted) do left = left + 1 end
	local cells, width, last, under, beside, wetOther = grid.cells, grid.width, grid.last, grid.under, grid.beside, grid.wet
	local byte, size, looked = string.byte, SWIM_ASLANT * 2 + 1, 0
	local goalColumn, goalRow
	if goal then goalColumn, goalRow = columnRow(grid, goal) end
	local function ahead(at)
		if not goal then return 0 end
		local column, row = columnRow(grid, at)
		local across, down = column - goalColumn, row - goalRow
		if across < 0 then across = -across end
		if down < 0 then down = -down end
		if across < down then across, down = down, across end
		return across * ONWARD + down * (ASLANT - ONWARD)
	end
	local now = ahead(start)
	local ring, waiting = { [now % size] = { start } }, 1
	local function reach(at, to, new)
		if new < (cost[to] or math.huge) then
			cost[to], from[to] = new, at
			local slot = (new + ahead(to)) % size
			local list = ring[slot]
			if not list then list = {}; ring[slot] = list end
			list[#list + 1] = to
			waiting = waiting + 1
		end
	end
	local function wet(at) if at > last then return wetOther[at] end return WATER[byte(cells, at)] end
	-- Every surface right beside one.
	local function next(at)
		local list = {}
		for _, to in ipairs(beside[at] or {}) do list[#list + 1] = to end
		if at <= last then
			local here = byte(cells, at)
			if EAST[here] then list[#list + 1] = at + 1 end
			if SOUTH[here] then list[#list + 1] = at + width end
			if EAST[byte(cells, at - 1)] then list[#list + 1] = at - 1 end
			if SOUTH[byte(cells, at - width)] then list[#list + 1] = at - width end
		end
		return list
	end
	while waiting > 0 and left > 0 do
		local list = ring[now % size]
		if not list then
			now = now + 1
		else
			ring[now % size] = nil
			for i = 1, #list do
				local at = list[i]
				waiting = waiting - 1
				if not done[at] then
					done[at] = true
					if wanted[at] then left = left - 1 end
					local spent, swims = cost[at], wet(at)
					local function try(to, aslant)
						if done[to] then return end
						if swims or wet(to) then reach(at, to, spent + (aslant and SWIM_ASLANT or SWIM_ONWARD))
						else reach(at, to, spent + (aslant and ASLANT or ONWARD)) end
					end
					if beside[at] then
						-- Where floors lie over each other, what is aslant is found by going on from what is beside.
						local cell = under[at] or at
						for _, to in ipairs(next(at)) do
							try(to)
							for _, on in ipairs(next(to)) do
								local step = (under[on] or on) - cell
								if step < 0 then step = -step end
								if step == width + 1 or step == width - 1 then try(on, true) end
							end
						end
					else
						-- A slanted step needs an open way round one of its corners.
						local a, b, c = byte(cells, at - width - 1, at - width + 1)
						local d, here, e = byte(cells, at - 1, at + 1)
						local f, g = byte(cells, at + width - 1, at + width)
						local east, south, west, north = EAST[here], SOUTH[here], EAST[d], SOUTH[b]
						if east then try(at + 1) end
						if south then try(at + width) end
						if west then try(at - 1) end
						if north then try(at - width) end
						if east and SOUTH[e] or south and EAST[g] then try(at + width + 1, true) end
						if south and EAST[f] or west and SOUTH[d] then try(at + width - 1, true) end
						if north and EAST[a] or west and SOUTH[a] then try(at - width - 1, true) end
						if north and EAST[b] or east and SOUTH[c] then try(at - width + 1, true) end
					end
					looked = looked + 1
					if looked % OFTEN == 0 then pause() end
				end
			end
		end
	end
	return cost, from
end

-- Whether the straight line from the middle of one cell to that of another stays on open ground of one kind, with room to both sides.
-- Never through a cell where the way isn't in the middle, or that has another surface over or under it.
local function clear(grid, a, b)
	if a > grid.last or b > grid.last then return false end
	local width, cells, water = grid.width, grid.cells, grid.wet[a] or WATER[grid.cells:byte(a)]
	local column, row = columnRow(grid, a)
	local toColumn, toRow = columnRow(grid, b)
	local across, down = toColumn - column, toRow - row
	local length = math.sqrt(across * across + down * down)
	local steps = math.ceil(length * 3)
	for side = -1, 1 do
		local before
		for i = 0, steps do
			local x = math.floor(column + 0.5 + across * i / steps - side * ROOM * down / length)
			local y = math.floor(row + 0.5 + down * i / steps + side * ROOM * across / length)
			local at = (y + 1) * width + x + 1
			local here = at ~= before and x >= 0 and x < width and cells:byte(at) or 0
			if at ~= before then
				if here == 0 or WATER[here] ~= water or at ~= a and at ~= b and (grid.points[at] or grid.double[at]) then return false end
				local step = before and at - before
				if step == 1 and not EAST[cells:byte(before)] or step == -1 and not EAST[here]
					or step == width and not SOUTH[cells:byte(before)] or step == -width and not SOUTH[here] then return false end
				before = at
			end
		end
	end
	return true
end

-- Leaves out the points of a path that lie within a few yards of a straight line between others.
local function simple(points, first, last, out)
	local a, b, far, at = points[first], points[last], CELL * 0.1, nil
	local n, w = b[1] - a[1], b[2] - a[2]
	local length = math.sqrt(n * n + w * w)
	for i = first + 1, last - 1 do
		local pn, pw = points[i][1] - a[1], points[i][2] - a[2]
		local off = length > 0 and math.abs(pn * w - pw * n) / length or math.sqrt(pn * pn + pw * pw)
		if off > far then far, at = off, i end
	end
	if at then
		simple(points, first, at, out)
		out[#out + 1] = points[at]
		simple(points, at, last, out)
	end
	return out
end

-- The network ---------------------------------------------------------------------------------------------------

local Trip = {}
Trip.__index = Trip

local function addPlace(trip, place)
	local list = trip.places
	list[#list + 1] = place
	place.index, place.ways, trip.rides[#list] = #list, {}, {}
	if place.zone then
		trip.inZone[place.zone] = trip.inZone[place.zone] or {}
		table.insert(trip.inZone[place.zone], place)
		trip.fresh[place.zone] = true
	end
	return place
end

-- Whether a zone has ground of its own right at a spot.
local function hasGround(world, zone, north, west)
	local ground = world.ground and world.ground[zone]
	if not ground then return false end
	local column, row = math.floor((EDGE - west) / CELL) - ground.left, math.floor((EDGE - north) / CELL) - ground.top
	if column < 0 or column >= ground.width or row < 0 then return false end
	local grid = gridOf(world, zone)
	return row < grid.rows and grid.cells:byte((row + 1) * grid.width + column + 1) > 0
end

-- The zone a stop is ridden to in. A map shows some of the land over its border, and that is the next zone's.
local function owner(trip, zone, north, west)
	if hasGround(trip.world, zone, north, west) then return zone end
	for _, place in ipairs(trip.inZone[zone] or {}) do
		for _, way in ipairs(place.kind == "border" and place.ways or {}) do
			if way.to.kind == "border" and hasGround(trip.world, way.to.zone, north, west) then return way.to.zone end
		end
	end
	return zone
end

local function addSpot(trip, kind, name, map, x, y, up)
	local north, west, continent = Routes.Yards(trip.world, map, x, y)
	if not north then return nil end
	local key, zone = map .. ":" .. x .. ":" .. y .. (up and ":up" or ""), around(trip.world, map)
	if kind == "stop" then zone = owner(trip, zone, north, west) end
	return addPlace(trip, {
		kind = kind, key = key, name = name, map = map, x = x, y = y, up = up,
		north = north, west = west, continent = continent, zone = zone,
	})
end

local function way(from, to, mode, seconds, cost, path) from.ways[#from.ways + 1] = { to = to, mode = mode, seconds = seconds, cost = cost or 0, path = path } end

local function addFlights(trip, known)
	local options, air = trip.options, {}
	for id, node in pairs(trip.world.nodes) do
		if mayUse(node.side, options.side) and (not known or known[id]) then
			local x, y = Routes.Spot(trip.world, node.map, node.north, node.west)
			local place = addSpot(trip, "flight", node.name, node.map, x, y)
			place.key = "node" .. id
			local sky = addPlace(trip, { kind = "air", name = node.name, map = node.map, x = x, y = y })
			way(place, sky, "board", options.board)
			way(sky, place, "land", 0)
			air[id] = sky
		end
	end
	for _, flight in ipairs(trip.world.flights) do
		local from, to = air[flight[1]], air[flight[2]]
		if from and to then way(from, to, "fly", flight[3], flight[4]) end
	end
end

-- The wait for a boat is half of its round, on average.
local function addBoats(trip)
	local options = trip.options
	for _, boat in ipairs(trip.world.boats) do
		if mayUse(boat.side, options.side) then
			local round, docks, count = 0, {}, #boat.docks
			for i, dock in ipairs(boat.docks) do
				round = round + boat.sail[i] + options.dock
				docks[i] = addSpot(trip, "dock", dock.name, dock.map, dock.x, dock.y)
			end
			for i = 1, count do
				local seconds, at = round / 2, i
				for _ = 1, count - 1 do
					seconds = seconds + boat.sail[at]
					at = at % count + 1
					way(docks[i], docks[at], "boat", seconds)
					seconds = seconds + options.dock
				end
			end
		end
	end
end

-- Seconds to ride along the points traced between two places. They follow the road, so there is no detour to add.
local function pathSeconds(trip, from, path, to)
	local yards, north, west = 0, from.north, from.west
	local function on(n, w)
		yards = yards + math.sqrt((n - north) ^ 2 + (w - west) ^ 2)
		north, west = n, w
	end
	for _, p in ipairs(path) do
		local n, w = Routes.Yards(trip.world, p.map, p.x, p.y)
		if n then on(n, w) end
	end
	on(to.north, to.west)
	return yards / trip.options.speed
end

local function reversed(path)
	local out = {}
	for i = #path, 1, -1 do out[#out + 1] = path[i] end
	return out
end

-- A link joins two spots: a pass between zones, or a road or tunnel. Its time is the one given, or comes from its
-- length: along its path when it has one, or else straight. The far end of a lift is up: above the spot, not on its ground.
-- One with an item, such as a gate with a key, is only for a character who has it.
local function addLinks(trip)
	local options, avoid, items = trip.options, trip.options.avoid or {}, trip.options.items or {}
	for _, link in ipairs(trip.world.links) do
		if mayUse(link.side, options.side) and (not link.item or items[link.item]) and not avoid[link.from.map] and not avoid[link.to.map] then
			local from = addSpot(trip, "pass", link.name, link.from.map, link.from.x, link.from.y)
			local to = addSpot(trip, "pass", link.name, link.to.map, link.to.x, link.to.y, link.to.up)
			if from and to then
				local path = link.path
				local seconds = link.seconds or (link.to.up and options.lift) or (path and pathSeconds(trip, from, path, to)) or trip:Straight(from, to)
				way(from, to, "pass", seconds, 0, path)
				if not link.oneWay then way(to, from, "pass", seconds, 0, path and reversed(path)) end
			end
		end
	end
end

-- The ways between zones that the land itself shows are in Ground.lua: a zone, a spot on its map
-- and the surface there, then those just over the border.
local function addWays(trip)
	local world, avoid = trip.world, trip.options.avoid or {}
	for _, w in ipairs(world.ground and world.ground.ways or {}) do
		if not avoid[w[1]] and not avoid[w[5]] then
			local from = addSpot(trip, "border", world.zones[w[1]].name, w[1], w[2], w[3])
			local to = addSpot(trip, "border", world.zones[w[5]].name, w[5], w[6], w[7])
			from.number, from.key, to.number, to.key = w[4], w[1] .. ":" .. w[4], w[8], w[5] .. ":" .. w[8]
			local seconds = trip:Straight(from, to)
			way(from, to, "pass", seconds)
			way(to, from, "pass", seconds)
		end
	end
end

-- options: side (Routes.ALLIANCE or HORDE), known (flight points the character has, by id; nil for all),
-- items (keys the character has, by item id), avoid (zones not to ride into, by map), pause (called now and then, so a coroutine can yield), and DEFAULTS.
function Routes.New(world, options)
	local trip = setmetatable({ world = world, options = {}, places = {}, inZone = {}, rides = {}, fresh = {} }, Trip)
	for name, value in pairs(Routes.DEFAULTS) do trip.options[name] = value end
	for name, value in pairs(options or {}) do trip.options[name] = value end
	trip.options.side = trip.options.side or ALLIANCE
	trip.options.pause = trip.options.pause or function() end
	addFlights(trip, trip.options.known)
	addBoats(trip)
	addLinks(trip)
	addWays(trip)
	return trip
end

function Trip:Straight(a, b)
	local n, w = a.north - b.north, a.west - b.west
	return math.sqrt(n * n + w * w) * self.options.detour / self.options.speed
end

-- The surface a place is on: the one its zone's file gives, or else the nearest. And the yards to it. Who stands at a flight point or a
-- dock, or in the door of a dungeon, is on the same floor as that.
local function settle(grid, ground, place, others)
	if place.cell ~= nil then return end
	local number = place.number or place.kind ~= "stop" and ground.spots and ground.spots[place.key]
	for _, other in ipairs(not number and others or {}) do
		if other.number and (other.north - place.north) ^ 2 + (other.west - place.west) ^ 2 < BESIDE * BESIDE then number = other.number; break end
	end
	for _, door in ipairs(not number and ground.doors or {}) do
		if (door[1] - place.north) ^ 2 + (door[2] - place.west) ^ 2 < BESIDE * BESIDE then number = door[3]; break end
	end
	place.cell = false
	if number == 0 then return end
	local cell = number and numbered(grid, number) or cellAt(grid, ground, place.north, place.west, place.up, ground.built and ground.built[place.map])
	if not cell then return end
	local column, row = columnRow(grid, cell)
	local off = math.sqrt((EDGE - (ground.top + row + 0.5) * CELL - place.north) ^ 2 + (EDGE - (ground.left + column + 0.5) * CELL - place.west) ^ 2)
	place.cell, place.off = cell, math.max(off - CELL, 0)
end

-- Measures the rides from one place to every other in its zone. There is none where the ground doesn't lead.
function Trip:Measure(from)
	local grid, ground = gridOf(self.world, from.zone)
	local places, wanted, row = self.inZone[from.zone], {}, self.rides[from.index]
	for _, place in ipairs(places) do
		settle(grid, ground, place, places)
		if place.cell then wanted[place.cell] = true end
	end
	local cost = from.cell and spread(grid, from.cell, wanted, self.options.pause) or {}
	for _, place in ipairs(places) do
		local yards = place ~= from and place.cell and cost[place.cell]
		if yards then
			local n, w = place.north - from.north, place.west - from.west
			yards = math.max(yards * YARDS, math.sqrt(n * n + w * w)) + from.off + place.off
			row[place.index], self.rides[place.index][from.index] = yards, yards
		end
	end
	from.measured = true
	self.options.pause()
end

-- The rides from a place to the others in its zone: yards, by their index. Those between places that never move are in Ground.lua.
function Trip:Rides(from)
	local zone, rides = from.zone, self.rides
	if self.fresh[zone] then
		self.fresh[zone] = nil
		local places, ground = self.inZone[zone], self.world.ground and self.world.ground[zone]
		if not ground then
			for _, a in ipairs(places) do
				for _, b in ipairs(places) do if a ~= b then rides[a.index][b.index] = self:Straight(a, b) * self.options.speed end end
			end
		else
			local byKey, numbers = {}, {}
			for number, key in ipairs(ground.places or {}) do numbers[key] = number end
			for _, place in ipairs(places) do
				local number = place.kind ~= "stop" and numbers[place.key]
				if number then
					byKey[number] = byKey[number] or {}
					for _, twin in ipairs(byKey[number]) do rides[place.index][twin.index], rides[twin.index][place.index] = 0, 0 end
					table.insert(byKey[number], place)
					place.measured, place.number = true, ground.on and ground.on[number]
				end
			end
			for number, row in ipairs(ground.rides or {}) do
				for i = 1, #row, 2 do
					for _, a in ipairs(byKey[number] or {}) do
						for _, b in ipairs(byKey[row[i]] or {}) do rides[a.index][b.index], rides[b.index][a.index] = row[i + 1], row[i + 1] end
					end
				end
			end
			-- To many spots that are only arrived at, it is less work to measure from the places that never move.
			local fixed, goals = {}, {}
			for _, place in ipairs(places) do
				if place.goal then goals[#goals + 1] = place elseif place.measured then fixed[#fixed + 1] = place else self:Measure(place) end
			end
			for _, place in ipairs(#goals > #fixed and fixed or goals) do self:Measure(place) end
		end
	end
	return rides[from.index]
end

-- The bends of a ride, as map spots. Nil when it is a straight line.
function Trip:Bends(a, b)
	local grid, ground = gridOf(self.world, a.zone)
	if not grid then return nil end
	settle(grid, ground, a)
	settle(grid, ground, b)
	local start, finish = a.cell, b.cell
	if not start or not finish then return nil end
	local _, from = spread(grid, finish, { [start] = true }, self.options.pause, start)
	local points, cells, cell = { { a.north, a.west } }, {}, start
	while cell do cells[#cells + 1], cell = cell, cell ~= finish and from[cell] end
	-- Straight on as far as the ground is open.
	local at = 1
	while at < #cells do
		if at > 1 then points[#points + 1] = { pointOf(grid, ground, cells[at]) } end
		local next = at + 1
		while next < #cells and clear(grid, cells[at], cells[next + 1]) do next = next + 1 end
		at = next
	end
	points[#points + 1] = { b.north, b.west }
	local path = {}
	for i, p in ipairs(simple(points, 1, #points, {})) do
		local x, y = Routes.Spot(self.world, a.zone, p[1], p[2])
		path[i] = { map = a.zone, x = math.floor(x * 100 + 0.5) / 100, y = math.floor(y * 100 + 0.5) / 100 }
	end
	return path[1] and path
end

-- For writing Ground.lua: the places of a zone that never move, the yards between them and the surface each is on. A ride that leads past another place
-- is left out, as it is the sum of two others.
function Routes.Measure(world, zone)
	local trip = Routes.New(world, { side = BOTH })
	local list, taken, keys, rides, on = {}, {}, {}, {}, {}
	local grid = gridOf(world, zone)
	for _, place in ipairs(trip.inZone[zone] or {}) do
		if not taken[place.key] then
			taken[place.key], list[#list + 1] = true, place
			trip:Measure(place)
		end
	end
	for i, from in ipairs(list) do
		local row = {}
		for j = 1, i - 1 do
			local to = list[j]
			local yards, past = trip.rides[from.index][to.index], false
			for _, over in ipairs(yards and list or {}) do
				local one, other = trip.rides[from.index][over.index], trip.rides[over.index][to.index]
				if one and other and one < yards and other < yards and one + other <= yards * PAST + 1 then past = true; break end
			end
			if yards and not past then row[#row + 1] = j; row[#row + 1] = math.floor(yards + 0.5) end
		end
		local cell = from.cell or grid.width -- 0 for a place with no ground near it
		on[i] = cell > grid.last and cell - grid.last + grid.width * grid.rows or cell - grid.width
		keys[i], rides[i] = from.key, row
	end
	return keys, rides, on
end

local function push(heap, key, value)
	local i = #heap + 1
	while i > 1 do
		local up = math.floor(i / 2)
		if heap[up][1] <= key then break end
		heap[i] = heap[up]
		i = up
	end
	heap[i] = { key, value }
end

local function pop(heap)
	local top, last = heap[1], table.remove(heap)
	local count = #heap
	if count > 0 then
		local i = 1
		while true do
			local child = i * 2
			if child > count then break end
			if child < count and heap[child + 1][1] < heap[child][1] then child = child + 1 end
			if heap[child][1] >= last[1] then break end
			heap[i] = heap[child]
			i = child
		end
		heap[i] = last
	end
	return top[1], top[2]
end

-- The quickest time from one place to every other, and the way each was reached.
function Trip:From(start)
	local best, came, done, heap = { [start.index] = 0 }, {}, {}, {}
	push(heap, 0, start)
	local function reach(place, seconds, from, mode, cost, path)
		if not done[place.index] and seconds < (best[place.index] or math.huge) then
			best[place.index], came[place.index] = seconds, { from = from, mode = mode, seconds = seconds - best[from.index], cost = cost, path = path }
			push(heap, seconds, place)
		end
	end
	while #heap > 0 do
		local seconds, place = pop(heap)
		if not done[place.index] then
			done[place.index] = true
			-- Other stops are only somewhere to arrive: riding through one is never quicker.
			if place.kind ~= "stop" or place == start then
				for _, w in ipairs(place.ways) do reach(w.to, seconds + w.seconds, place, w.mode, w.cost, w.path) end
				for index, yards in pairs(place.zone and self:Rides(place) or {}) do
					if not done[index] then reach(self.places[index], seconds + yards / self.options.speed, place, "ride", 0) end
				end
			end
		end
	end
	return { best = best, came = came }
end

-- The legs of one journey. Hops of one flight are a single leg.
local function legs(trip, from, start, finish)
	local list, place = {}, finish
	while place ~= start do
		local step = from.came[place.index]
		local path = step.path or (step.mode == "ride" and trip:Bends(step.from, place)) or nil
		table.insert(list, 1, { mode = step.mode, seconds = step.seconds, cost = step.cost, place = place, path = path })
		place = step.from
	end
	local out = {}
	for _, leg in ipairs(list) do
		local last = out[#out]
		if last and last.mode == "fly" and (leg.mode == "fly" or leg.mode == "land") then
			if leg.mode == "fly" and last.landing then last.via[#last.via + 1] = last.landing end
			last.seconds, last.cost, last.landing = last.seconds + leg.seconds, last.cost + leg.cost, leg.place.name
			last.name, last.map, last.x, last.y = leg.place.name, leg.place.map, leg.place.x, leg.place.y
		elseif last and last.mode == "ride" and leg.mode == "ride" then
			-- Past a place on the way, it is still one ride.
			local path = last.path or {}
			path[#path + 1] = { map = last.map, x = last.x, y = last.y }
			for _, p in ipairs(leg.path or {}) do path[#path + 1] = p end
			last.seconds, last.name, last.kind, last.path = last.seconds + leg.seconds, leg.place.name, leg.place.kind, path
			last.map, last.x, last.y = leg.place.map, leg.place.x, leg.place.y
		elseif leg.mode ~= "ride" or leg.seconds > 0 then
			out[#out + 1] = { mode = leg.mode == "board" and "fly" or leg.mode, name = leg.place.name, kind = leg.place.kind, seconds = leg.seconds, cost = leg.cost,
				map = leg.place.map, x = leg.place.x, y = leg.place.y, via = leg.mode == "board" and {} or nil, path = leg.path }
		end
	end
	return out
end

-- How long each spot takes from one place, in seconds, or false where there is no way.
function Trip:Times(start, spots)
	local places, times = {}, {}
	for i, s in ipairs(spots) do
		places[i] = assert(addSpot(self, "stop", s.name, s.map, s.x, s.y), "unknown map " .. tostring(s.map))
		places[i].goal = true
	end
	local best = self:From(assert(addSpot(self, "stop", start.name or "Start", start.map, start.x, start.y), "unknown map " .. tostring(start.map))).best
	for i, place in ipairs(places) do times[i] = best[place.index] or false end
	return times
end

-- Ordering the stops -------------------------------------------------------------------------------

-- request: start = { map, x, y }, stops = { { map, x, y, name }, ... },
-- finish = { map, x, y } or nil to end at the last stop, hearth = { map, x, y } when a hearthstone can be used.
-- Returns { stops (in order), legs (a list for each stop), seconds, back (legs to the finish), cost, unreachable }.
function Trip:Plan(request)
	local options, pause = self.options, self.options.pause
	local function spot(s, name)
		return assert(addSpot(self, "stop", s.name or name, s.map, s.x, s.y), "unknown map " .. tostring(s.map))
	end
	local start = spot(request.start, "Start")
	local stops, unreachable = {}, {}
	for i, stop in ipairs(request.stops) do stops[i] = { stop = stop, place = spot(stop) } end
	local finish = request.finish and spot(request.finish, "Finish")
	local hearth = finish and request.hearth and spot(request.hearth, "Hearthstone")

	-- Stops at the same spot share one search.
	local searches, bySpot = {}, {}
	local function search(place)
		local key = place.map .. ":" .. place.x .. ":" .. place.y
		if not bySpot[key] then bySpot[key] = { from = self:From(place), place = place }; pause() end
		searches[place.index] = bySpot[key]
	end
	search(start)
	if hearth then search(hearth) end
	if finish and not searches[start.index].from.best[finish.index] then
		unreachable[1], finish, hearth = request.finish, nil, nil
	end
	local able = {}
	for _, s in ipairs(stops) do
		if searches[start.index].from.best[s.place.index] then able[#able + 1] = s; search(s.place) else unreachable[#unreachable + 1] = s.stop end
	end

	local function travel(a, b) return searches[a.index].from.best[b.index] or FAR end
	local function step(a, b)
		local seconds = travel(a, b)
		return seconds > 0 and seconds + options.stop or 0
	end
	local function home(a)
		if not finish then return 0 end
		local seconds = travel(a, finish)
		if hearth then seconds = math.min(seconds, options.hearth + travel(hearth, finish)) end
		return seconds
	end
	local function total(order)
		local seconds, at = 0, start
		for _, s in ipairs(order) do seconds, at = seconds + step(at, s.place), s.place end
		return seconds + home(at)
	end

	-- Add the stop that takes the least extra time, wherever it fits best, until all are in.
	local function extra(order, s, at)
		local before, after = order[at - 1] and order[at - 1].place or start, order[at] and order[at].place
		return step(before, s.place) + (after and step(s.place, after) or home(s.place)) - (after and step(before, after) or home(before))
	end
	local function fill()
		local order, waiting = {}, {}
		for i, s in ipairs(able) do waiting[i] = s end
		while #waiting > 0 do
			local best
			for i = #waiting, 1, -1 do
				for at = 1, #order + 1 do
					local more = extra(order, waiting[i], at)
					if not best or more < best.more then best = { more = more, at = at, index = i } end
				end
			end
			table.insert(order, best.at, table.remove(waiting, best.index))
			pause()
		end
		return order
	end

	-- Try turning a stretch round, or moving up to three stops elsewhere, for as long as that saves time.
	-- Each try adds up only the journeys it changes.
	local function improve(order)
		local count, better = #order, true
		local function at(i) return i == 0 and start or order[i] and order[i].place end
		local function onward(a, b) if b then return step(a, b) end return home(a) end
		local function turned()
			for i = 1, count - 1 do
				local along, back = 0, 0
				for j = i + 1, count do
					along, back = along + step(at(j - 1), at(j)), back + step(at(j), at(j - 1))
					local before, after = at(i - 1), at(j + 1)
					if step(before, at(j)) + back + onward(at(i), after) < step(before, at(i)) + along + onward(at(j), after) - 0.001 then
						for k = 0, math.floor((j - i - 1) / 2) do order[i + k], order[j - k] = order[j - k], order[i + k] end
						return true
					end
				end
			end
		end
		local function moved()
			for length = 1, math.min(3, count - 1) do
				for i = 1, count - length + 1 do
					local first, last, before, after = at(i), at(i + length - 1), at(i - 1), at(i + length)
					local saved = step(before, first) + onward(last, after) - onward(before, after)
					for to = 0, count do
						if to < i - 1 or to >= i + length then
							local a, b = at(to), at(to + 1)
							if step(a, first) + onward(last, b) - onward(a, b) < saved - 0.001 then
								local stretch = {}
								for k = 1, length do stretch[k] = table.remove(order, i) end
								local place = to < i and to or to - length
								for k = 1, length do table.insert(order, place + k, stretch[k]) end
								return true
							end
						end
					end
				end
			end
		end
		while better do
			better = turned() or moved()
			pause()
		end
		return order, total(order)
	end

	local order, seconds = improve(fill())

	local plan = { stops = {}, legs = {}, seconds = seconds, cost = 0, unreachable = unreachable }
	local function journey(a, b)
		local found = searches[a.index]
		local list = travel(a, b) > 0 and legs(self, found.from, found.place, b) or {}
		for _, leg in ipairs(list) do plan.cost = plan.cost + leg.cost end
		return list
	end
	local at = start
	for i, s in ipairs(order) do
		plan.stops[i], plan.legs[i] = s.stop, journey(at, s.place)
		at = s.place
	end
	if finish then
		if hearth and options.hearth + travel(hearth, finish) < travel(at, finish) then
			plan.back = journey(hearth, finish)
			table.insert(plan.back, 1, { mode = "hearth", name = request.hearth.name, seconds = options.hearth, cost = 0, map = hearth.map, x = hearth.x, y = hearth.y })
		else
			plan.back = journey(at, finish)
		end
	end
	return plan
end

return Routes
