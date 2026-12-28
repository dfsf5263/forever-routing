# Forever Routing

Finds the quickest safe way from one place to another in World of Warcraft: Forever, and a quick order for visiting a list of spots. It says how to travel each leg: riding, flying, by boat or through a pass. It is becoming a standalone addon that any other addon can ask for a route. There is no release yet.

- **`kit/Routes.lua`** is the route code.
- **`kit/World.lua`** is the travel data: zones, flights, boats, lifts and teleports.
- **`kit/Ground.lua`** is where the land can be ridden. It is packed tightly, and its first lines explain the format.
- **`data/`** holds what comes from QuestieDB in a readable form.

## Use it in an addon

Copy the three files of `kit/` into your addon and list them in its `.toc`: `Routes.lua`, `World.lua`, then `Ground.lua`. They put `Routes` and `World` in your addon's own table and make no global names.

```lua
local _, ns = ...
local trip = ns.Routes.New(ns.World, { side = ns.Routes.ALLIANCE, speed = 11.2 })
local plan = trip:Plan({
	start = { map = 1453, x = 60, y = 70 },
	stops = { { name = "First", map = 1452, x = 61.7, y = 37.8 } },
})
for i, stop in ipairs(plan.stops) do
	for _, leg in ipairs(plan.legs[i]) do print(leg.mode, leg.name, leg.seconds) end
end
```

- **Spots** are a map ID and the coordinates shown on the map, 0 to 100. They have no height, so give a city's own map for a spot in a city: on the map of the Undercity it is in the city, and on that of Tirisfal Glades it is in the ruins above.
- **Options:** `side`, `speed` (yards a second), `known` (flight points the character has, by ID), `items` (keys the character has, by item ID, such as `{ [5396] = true }` for the Key to Searing Gorge; without them those gates stay shut), `avoid` (maps not to ride into), and `pause`, a function called now and then so that long work can be spread out with a coroutine. The other times are in `Routes.DEFAULTS`.
- **A request** can also have `finish` and `hearth`.
- **`trip:Times(start, spots)`** gives the seconds to each of many spots, or `false` where there is no way. Use it to find the nearest, or to choose what to visit before asking for a route.
- **The way to ride** is in a leg's `path` when it bends: `{ map, x, y }` each, in the order they are ridden. Rides around blocked ground and traced passes have one.
- **The answer** has `stops` in order, `legs` for each stop, `back`, `seconds`, `cost` in copper, and `unreachable`.

Rides go around ground that is too steep, and swim where that is quicker. Ways from zone to zone, tunnels included, are found from the land itself. Lifts and teleports are marked by hand.

## Tests

`lua5.1 tests/run.lua` runs them outside the game, and `luacheck .` checks the code. Both run on every push.

## Where the data comes from

- **Zones, flights and boats:** the game's own tables. Flight times are the length of each path at 30 yards a second. The nine that differ in game use times recorded by [InFlight](THIRD-PARTY.md). Boat times are estimates.
- **The land:** the shape of the ground and the floors of buildings, bridges and caves. Slopes over 50 degrees, lava and slime are blocked. Walls stop a ride. Fences, doors and trees aren't known.
- **People and some dungeon doors:** [QuestieDB](THIRD-PARTY.md).

`World.lua` and `Ground.lua` are generated and not changed by hand. Something wrong on a route? Please open an issue with both spots, as map coordinates.

## License

Copyright (C) 2026 The Forever Routing contributors. This program is free software under the [GNU General Public License, version 3](LICENSE), and comes without any warranty. Parts from others are listed in [THIRD-PARTY.md](THIRD-PARTY.md).

Any addon may ask this one for a route, whatever its own license. The license matters when its code or data is copied.

World of Warcraft is a trademark of Blizzard Entertainment. This project isn't connected to Blizzard.
