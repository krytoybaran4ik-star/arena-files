-- Tarveld30 plan validation. Run from roblox/: lua tests/tarveld30_layout_sim.lua
local function detectRoot()
	local f = io.open("src/Shared/Tarveld30Layout.luau", "r")
	if f then f:close() return "src/Shared/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/Shared/"
end
local SHARED = detectRoot()
local function loadShared(name)
	local f = assert(io.open(SHARED .. name .. ".luau", "r"))
	local src = f:read("*a")
	f:close()
	return assert(load(src, "@" .. name .. ".luau", "t", _G))()
end
local Layout = loadShared("Tarveld30Layout")
local ok, fail = 0, 0
local function check(name, condition, detail)
	if condition then
		ok = ok + 1
		print("  OK   " .. name .. (detail and (" — " .. tostring(detail)) or ""))
	else
		fail = fail + 1
		print("  FAIL " .. name .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

print("== Tarveld30 candidate layout")
check("масштаб согласован с Blockdoms 1536×1536", Layout.WorldSize == 1536 and Layout.Grid * Layout.Tile == 1536)
check("10 стартовых провинций × 3 участка", Layout.PlayerProvinceCount * Layout.SlotsPerProvince == 30)
check("16 провинций всего", #Layout.Provinces == 16)
check("R_EDGE помещается в мир", Layout.R_EDGE < Layout.WorldHalf)

local slots = Layout.buildPlayerSlots()
check("ровно 30 участков", #slots == 30, #slots)
local names, perProvince, minDist, minEdge = {}, {}, math.huge, math.huge
local valid = true
for i, a in ipairs(slots) do
	if names[a.townName] then valid = false end
	names[a.townName] = true
	perProvince[a.provinceId] = (perProvince[a.provinceId] or 0) + 1
	local edge = math.min(Layout.WorldHalf - math.abs(a.x), Layout.WorldHalf - math.abs(a.z))
	minEdge = math.min(minEdge, edge)
	if a.x < -Layout.WorldHalf or a.x > Layout.WorldHalf or a.z < -Layout.WorldHalf or a.z > Layout.WorldHalf then valid = false end
	for j = i + 1, #slots do
		local b = slots[j]
		local d = math.sqrt((a.x - b.x)^2 + (a.z - b.z)^2)
		minDist = math.min(minDist, d)
	end
end
check("уникальные имена участков и координаты внутри карты", valid)
local countsOk = true
for p = 0, 9 do if perProvince[p] ~= 3 then countsOk = false end end
check("в каждой стартовой провинции по 3 участка", countsOk)
check("между участками есть минимальный разнос >= 120 studs", minDist >= 120, string.format("min=%.1f", minDist))
check("запас до квадратной границы >= 100 studs", minEdge >= 100, string.format("min=%.1f", minEdge))

local gates = Layout.buildGatePlan()
local tier = { [1] = 0, [2] = 0, [3] = 0 }
local gateIds, gatesValid = {}, true
for _, g in ipairs(gates) do
	if gateIds[g.id] then gatesValid = false end
	gateIds[g.id] = true
	tier[g.tier] = (tier[g.tier] or 0) + 1
	if g.a < 0 or g.a > 15 or g.b < 0 or g.b > 15 or g.a == g.b then gatesValid = false end
end
check("30 уникальных проходов и допустимые связи провинций", #gates == 30 and gatesValid)
check("градации проходов 10/15/5", tier[1] == 10 and tier[2] == 15 and tier[3] == 5,
	string.format("T1=%d T2=%d T3=%d", tier[1], tier[2], tier[3]))
check("внутренние границы определяют 5 срединных провинций", Layout.middleProvinceAt(0) >= 10 and Layout.middleProvinceAt(359) <= 14)
check("центр определяется как кратер", Layout.provinceAt(0, 0) == 15)

print(string.format("\nИТОГ tarveld30_layout_sim: %d ok, %d fail", ok, fail))
if fail > 0 then error("Tarveld30 layout validation failed") end
