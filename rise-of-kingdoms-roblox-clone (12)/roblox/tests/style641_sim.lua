--[[
	Blockdoms 6.4.1 — проверка художественной переработки мира (Low-Poly cartoon стиль).
	Проверяет наличие и корректность новых природных моделей, биомной палитры Terrain,
	светлого освещения/атмосферы, защиты дорог и городов от декора, яркой архитектуры
	и отсутствие поддельных rbxassetid://.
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
	local f = io.open("src/Server/World.luau", "r")
	if f then f:close() return "src/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
local SRC = detectRoot()

local function read(rel)
	local f = assert(io.open(SRC .. rel, "r"))
	local s = f:read("*a")
	f:close()
	return s
end

local world = read("Server/World.luau")
local visuals = read("Client/Visuals.luau")

print("== Blockdoms 6.4.1: художественная переработка мира (Low-Poly)")

-- 1. Освещение, небо, бирюзовая вода, палитра Terrain
check("World: Sky + Atmosphere + Bloom + SunRays + ColorCorrection",
	world:find('Instance.new%("Sky"%)') ~= nil
	and world:find('Instance.new%("Atmosphere"%)') ~= nil
	and world:find('Instance.new%("BloomEffect"%)') ~= nil
	and world:find('Instance.new%("SunRaysEffect"%)') ~= nil
	and world:find('Instance.new%("ColorCorrectionEffect"%)') ~= nil)
check("World: бирюзовая вода и SetMaterialColor",
	world:find("terrain%.WaterColor") ~= nil and world:find("SetMaterialColor") ~= nil)
check("World: нет дублирующих объявлений TREE_CAP / BUSH_CAP",
	select(2, world:gsub("local TREE_CAP =", "")) == 1
	and select(2, world:gsub("local BUSH_CAP =", "")) == 1)

-- 2. Полноценный набор стилизованных моделей природы (все 5 биомов)
for _, fn in ipairs({
	"makeOakTree",
	"makePineTree",
	"makeAcaciaTree",
	"makePalmTree",
	"makeMushroom",
	"makeFlowerPatch",
	"makeIceCrystal",
	"makeStump",
	"makeRock",
	"buildCenterPlaza",
	"buildBridges",
}) do
	check("World: модель/декор " .. fn, world:find("local function " .. fn) ~= nil)
end

-- 3. Защита маршрутов и всех 30 городов от препятствий
check("World: проверка isNearRoad и isNearCity при размещении декора",
	world:find("isNearRoad%(map, i, j%)") ~= nil and world:find("isNearCity%(map, x, z, 42%)") ~= nil)

-- 4. Фэнтези-архитектура и читаемые ресурсные узлы
check("Visuals: зелёная лужайка города (116, 208, 86)",
	visuals:find("116, 208, 86") ~= nil)
check("Visuals: белоснежная Цитадель с королевскими крышами",
	visuals:find("246, 240, 230") ~= nil and visuals:find("48, 124, 248") ~= nil and visuals:find("238, 72, 92") ~= nil)
check("Visuals: яркие ресурсные узлы (золотая пшеница / кристаллы золота / круглые камни)",
	visuals:find("252, 212, 68") ~= nil and visuals:find("255, 216, 56") ~= nil and visuals:find("Enum%.PartType%.Ball") ~= nil)
check("Visuals: сохранены уникальные командиры и повреждения стен",
	visuals:find("unitCommander") ~= nil and visuals:find("wallHp < c%.wallMax %* 0%.55") ~= nil)

-- 5. Ноль поддельных Asset ID
check("World и Visuals: 0 поддельных rbxassetid://",
	world:find("rbxassetid://") == nil and visuals:find("rbxassetid://") == nil)

print(string.format("\nИТОГ style641_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("style641_sim failed: " .. failCount)
end
