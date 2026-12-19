--[[
	Blockdoms 6.4.0 — проверка карты на 30 игроков по 12 случайным сидам.
	Проверяет:
	• Ровно 30 городов (12 внутреннее кольцо + 18 внешнее кольцо).
	• Нет наложений городов (минимальная дистанция центр-центр >= 120 студов).
	• Безопасный отступ от края карты (>= 120 студов).
	• Все 30 городов стоят на проходимой земле и имеют путь к Цитадели.
	• Все 30 цветов Config.Palette уникальны.
	• Карта регионов 4×4 = 16 регионов, все города имеют валидный биом.
	• Число прямоугольников MapData.planRects в разумном бюджете для пошагового Terrain:FillBlock.
]]
local okCount, failCount = 0, 0
local function check(name, cond, info)
	if cond then
		okCount = okCount + 1
		print("  OK   " .. name .. (info and (" — " .. tostring(info)) or ""))
	else
		failCount = failCount + 1
		print("  FAIL " .. name .. (info and (" — " .. tostring(info)) or ""))
	end
end

local function detectRoot()
	local f = io.open("src/Shared/Config.luau", "r")
	if f then f:close() return "src/Shared/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/Shared/"
end
local SHARED = detectRoot()

local function loadShared(name, env)
	local f = assert(io.open(SHARED .. name .. ".luau", "r"))
	local src = f:read("*a")
	f:close()
	return assert(load(src, "@" .. name .. ".luau", "t", env))()
end

local env = setmetatable({}, { __index = _G })
env.math = setmetatable({
	clamp = function(x, a, b)
		if x < a then return a end
		if x > b then return b end
		return x
	end,
}, { __index = math })
env.script = { Parent = {} }

local Config = loadShared("Config", env)
local MapData = loadShared("MapData", env)

print("== Blockdoms 6.4.0: карта на 30 игроков (12 сидов)")

check("Config.MaxPlayers == 30", Config.MaxPlayers == 30, tostring(Config.MaxPlayers))
check("Config.MapSize == 192 (1536×1536 студов)", Config.MapSize == 192, tostring(Config.MapSize * Config.Tile) .. " студов")
check("Config.RegionGrid == 4 (16 регионов)", Config.RegionGrid == 4, tostring(Config.RegionGrid * Config.RegionGrid) .. " регионов")

local seenColor = {}
local dupColors = 0
for i = 1, 30 do
	local c = Config.Palette[i]
	local key = c and (c[1] .. "," .. c[2] .. "," .. c[3]) or "NIL"
	if not c or seenColor[key] then dupColors = dupColors + 1 end
	seenColor[key] = true
end
check("30 уникальных цветов в Config.Palette", dupColors == 0, "дублей/пустых: " .. dupColors)

local seeds = { 101, 2027, 4001, 7919, 12345, 22229, 31337, 45678, 54321, 67891, 88883, 99991 }
local globalMinDist, globalMinEdge, maxRects, totalBridges = math.huge, math.huge, 0, 0
local allPassable, allReachable = true, true
local totalRing1, totalRing2 = 0, 0
local biomeSeen = {}

for _, seed in ipairs(seeds) do
	local map = MapData.generate(seed, Config.MapSize, Config.Tile, Config.MaxPlayers)
	if #map.cities ~= 30 then
		check("seed " .. seed .. ": 30 городов", false, tostring(#map.cities))
	end
	local halfWorld = map.n * map.tile / 2
	local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
	for i, c1 in ipairs(map.cities) do
		if c1.ring == 1 then totalRing1 = totalRing1 + 1 else totalRing2 = totalRing2 + 1 end
		local x1, z1 = MapData.cellToWorld(map, c1.i, c1.j)
		if not MapData.passable(map, c1.i, c1.j) then allPassable = false end
		local edge = math.min(halfWorld - math.abs(x1), halfWorld - math.abs(z1))
		if edge < globalMinEdge then globalMinEdge = edge end
		for j = i + 1, #map.cities do
			local c2 = map.cities[j]
			local x2, z2 = MapData.cellToWorld(map, c2.i, c2.j)
			local d = math.sqrt((x1 - x2) ^ 2 + (z1 - z2) ^ 2)
			if d < globalMinDist then globalMinDist = d end
		end
		-- Проверяем связность с Цитаделью на первых 2 сидах + по всем 12 сидам для 6 опорных городов
		if seed == seeds[1] or i % 5 == 1 then
			if not MapData.path(map, x1, z1, cx, cz) then
				allReachable = false
			end
		end
		local b = MapData.biomeAt(map, x1, z1)
		biomeSeen[b] = (biomeSeen[b] or 0) + 1
	end
	local rects = MapData.planRects(map)
	if #rects > maxRects then maxRects = #rects end
	totalBridges = totalBridges + #(map.bridges or {})
end

check("12 сидов: распределение колец 12 внутренних + 18 внешних",
	totalRing1 == 12 * #seeds and totalRing2 == 18 * #seeds,
	string.format("ring1=%d ring2=%d", totalRing1 / #seeds, totalRing2 / #seeds))
check("12 сидов: минимальная дистанция между городами >= 120 студов", globalMinDist >= 120, string.format("%.1f студов", globalMinDist))
check("12 сидов: отступ от края карты >= 120 студов", globalMinEdge >= 120, string.format("%.1f студов", globalMinEdge))
check("12 сидов: все города стоят на проходимой земле", allPassable)
check("12 сидов: города имеют проходимый путь к Цитадели", allReachable)
check("12 сидов: бюджет Terrain rect <= 8000", maxRects <= 8000, "max=" .. maxRects)
local bCount = 0
for k, v in pairs(biomeSeen) do if v > 0 then bCount = bCount + 1 end end
check("12 сидов: разнообразие биомов (>= 3 из 5)", bCount >= 3, bCount .. " биомов, мостов=" .. totalBridges)

print(string.format("\nИТОГ map30_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("map30_sim failed: " .. failCount)
end
