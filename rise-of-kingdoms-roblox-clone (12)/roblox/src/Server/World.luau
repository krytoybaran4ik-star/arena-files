--[[
	Blockdoms 6.4.1 — статичный мир (ServerScriptService/Server/World).
	Яркий мультяшный стилизованный Low-Poly мир в духе красочной фэнтези-диорамы:
	• Светлое дневное освещение, мягкие тени, бирюзовая вода, чистая цветокоррекция.
	• Насыщенные цвета Terrain через SetMaterialColor (с защитой pcall для совместимости).
	• 5 уникальных биомов: Meadow (цветы и пышные дубы), Forest (ярусные ели, грибы, пни),
	  Highland (округлые скалы и водопады), Steppe (золотистые акации, кактусы, песчаник),
	  Tundra (заснеженные ели, ледяные кристаллы и замёрзшие лужи).
	• Главная площадь Цитадели с цветниками, королевскими фонарями и кипарисами.
	• Строгая защита от препятствий на дорогах и в зонах 30 городов.
]]
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))

local World = {}

local function setupLighting()
	Lighting.ClockTime = 13.5
	Lighting.GeographicLatitude = 32
	Lighting.Brightness = 2.75
	Lighting.Ambient = Color3.fromRGB(118, 138, 168)
	Lighting.OutdoorAmbient = Color3.fromRGB(146, 168, 194)
	Lighting.FogStart = 520
	Lighting.FogEnd = 2000
	Lighting.FogColor = Color3.fromRGB(178, 224, 255)
	pcall(function()
		Lighting.GlobalShadows = true
		Lighting.EnvironmentDiffuseScale = 0.65
		Lighting.EnvironmentSpecularScale = 0.45
	end)

	for _, child in ipairs(Lighting:GetChildren()) do
		if child:IsA("Atmosphere") or child:IsA("BloomEffect") or child:IsA("SunRaysEffect") or child:IsA("ColorCorrectionEffect") or child:IsA("Sky") then
			child:Destroy()
		end
	end

	local sky = Instance.new("Sky")
	sky.CelestialBodiesShown = true
	sky.SunAngularSize = 18
	sky.MoonAngularSize = 11
	sky.Parent = Lighting

	local atm = Instance.new("Atmosphere")
	atm.Density = 0.19
	atm.Offset = 0.18
	atm.Color = Color3.fromRGB(190, 232, 255)
	atm.Decay = Color3.fromRGB(118, 186, 240)
	atm.Glare = 0.16
	atm.Haze = 0.85
	atm.Parent = Lighting

	local bloom = Instance.new("BloomEffect")
	bloom.Intensity = 0.22
	bloom.Size = 18
	bloom.Threshold = 0.92
	bloom.Parent = Lighting

	local rays = Instance.new("SunRaysEffect")
	rays.Intensity = 0.06
	rays.Spread = 0.6
	rays.Parent = Lighting

	local cc = Instance.new("ColorCorrectionEffect")
	cc.Saturation = 0.22
	cc.Contrast = 0.06
	cc.Brightness = 0.03
	cc.TintColor = Color3.fromRGB(255, 251, 242)
	cc.Parent = Lighting
end

-- Насыщенные мультяшные оттенки материалов Terrain и яркая бирюзовая вода
local function setupTerrainPalette(terrain)
	pcall(function()
		terrain.WaterColor = Color3.fromRGB(46, 198, 244)
		terrain.WaterReflectance = 0.45
		terrain.WaterTransparency = 0.34
		terrain.WaterWaveSize = 0.14
		terrain.WaterWaveSpeed = 8
	end)
	local palette = {
		{ Enum.Material.Grass, Color3.fromRGB(94, 198, 72) },
		{ Enum.Material.LeafyGrass, Color3.fromRGB(66, 168, 74) },
		{ Enum.Material.Sand, Color3.fromRGB(244, 214, 128) },
		{ Enum.Material.Ground, Color3.fromRGB(204, 174, 130) },
		{ Enum.Material.Rock, Color3.fromRGB(140, 138, 156) },
		{ Enum.Material.Snow, Color3.fromRGB(238, 246, 255) },
		{ Enum.Material.Basalt, Color3.fromRGB(78, 72, 86) },
		{ Enum.Material.Mud, Color3.fromRGB(108, 124, 78) },
		{ Enum.Material.Slate, Color3.fromRGB(118, 128, 146) },
		{ Enum.Material.CrackedLava, Color3.fromRGB(255, 118, 46) },
	}
	for _, entry in ipairs(palette) do
		pcall(function()
			terrain:SetMaterialColor(entry[1], entry[2])
		end)
	end
end

-- Прямоугольник карты (w×h клеток) одного типа: одна заливка Terrain вместо десятков
local function fillRect(terrain, r, map)
	local tile, off = map.tile, map.n * map.tile / 2
	local sx, sz = r.w * tile, r.h * tile
	local x = (r.i - 1) * tile - off + sx / 2
	local z = (r.j - 1) * tile - off + sz / 2
	local t = r.t
	if t == MapData.WATER then
		terrain:FillBlock(CFrame.new(x, -8, z), Vector3.new(sx, 8, sz), Enum.Material.Sand)
		terrain:FillBlock(CFrame.new(x, -2, z), Vector3.new(sx, 4, sz), Enum.Material.Water)
		return
	end
	local top = 0
	local mat = Enum.Material.Grass
	if t == MapData.FOREST then
		mat = Enum.Material.LeafyGrass
	elseif t == MapData.SAND then
		mat = Enum.Material.Sand
	elseif t == MapData.ROAD then
		mat = Enum.Material.Ground
	elseif t == MapData.ROCK then
		top = r.hh
		mat = r.hh >= 15 and Enum.Material.Snow or Enum.Material.Rock
	end
	local bottom = -12
	terrain:FillBlock(CFrame.new(x, (top + bottom) / 2, z), Vector3.new(sx, top - bottom, sz), mat)
end

-- Ландшафт строится пачками с паузами, чтобы не замораживать сервер при загрузке.
local function buildTerrain(map)
	local terrain = Workspace.Terrain
	terrain:Clear()
	setupTerrainPalette(terrain)
	local rects = MapData.planRects(map)
	local n = 0
	for _, r in ipairs(rects) do
		fillRect(terrain, r, map)
		n = n + 1
		if n % 120 == 0 then
			task.wait()
		end
	end
	return #rects
end

local TREE_CAP = 320
local BUSH_CAP = 120
local ROCK_CAP = 80
local PROP_CAP = 110

local function decorPart(folder, size, posOrCf, color, mat, shape)
	local p = Instance.new("Part")
	if shape then
		p.Shape = shape
	end
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CastShadow = false
	p.Size = size
	if type(posOrCf) == "table" and posOrCf._isCF then
		p.CFrame = posOrCf
	elseif typeof and typeof(posOrCf) == "CFrame" then
		p.CFrame = posOrCf
	else
		p.Position = posOrCf
	end
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	p.Parent = folder
	return p
end

-- Проверка: находится ли точка достаточно далеко от всех 30 городов и от дорог
local function isNearCity(map, x, z, minDist)
	local md2 = minDist * minDist
	for _, city in ipairs(map.cities) do
		local cx, cz = MapData.cellToWorld(map, city.i, city.j)
		local dx, dz = x - cx, z - cz
		if dx * dx + dz * dz < md2 then
			return true
		end
	end
	return false
end

local function isNearRoad(map, i, j)
	for dj = -1, 1 do
		for di = -1, 1 do
			if MapData.tileAt(map, i + di, j + dj) == MapData.ROAD then
				return true
			end
		end
	end
	return false
end

---------------------------------------------------------------- КОРОЛЕВСКАЯ ПЛОЩАДЬ И МОСТЫ

-- Стилизованная королевская площадь вокруг Цитадели: светлый камень, золотая кайма, клумбы, кипарисы и фонари
local function buildCenterPlaza(folder)
	local stoneLight = Color3.fromRGB(238, 228, 206)
	local gold = Color3.fromRGB(255, 208, 72)
	local hedgeCol = Color3.fromRGB(76, 188, 74)
	local flowerCols = {
		Color3.fromRGB(255, 118, 168),
		Color3.fromRGB(255, 220, 74),
		Color3.fromRGB(112, 198, 255),
		Color3.fromRGB(255, 148, 92),
	}

	local dirs = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
	for di, d in ipairs(dirs) do
		local dx, dz = d[1], d[2]
		-- Светлая вымощенная дорога с золотыми бордюрами
		for step = 1, 4 do
			local dist = 26 + step * 7.5
			local sx = dx ~= 0 and 6.2 or 8.4
			local sz = dz ~= 0 and 6.2 or 8.4
			decorPart(folder, Vector3.new(sx, 0.36, sz), Vector3.new(dx * dist, 0.18, dz * dist), stoneLight, Enum.Material.Cobblestone)
		end
		-- Фонари, цветники и подстриженные королевские кипарисы по обе стороны каждого входа
		for _, side in ipairs({ -1, 1 }) do
			local px = dx * 33 - dz * side * 7.2
			local pz = dz * 33 + dx * side * 7.2
			decorPart(folder, Vector3.new(0.85, 4.2, 0.85), Vector3.new(px, 2.1, pz), Color3.fromRGB(224, 214, 196), Enum.Material.SmoothPlastic)
			decorPart(folder, Vector3.new(1.3, 0.45, 1.3), Vector3.new(px, 4.2, pz), gold, Enum.Material.Metal)
			decorPart(folder, Vector3.new(1.15, 1.15, 1.15), Vector3.new(px, 4.95, pz), Color3.fromRGB(255, 224, 118), Enum.Material.Neon, Enum.PartType.Ball)

			local fx = dx * 43 - dz * side * 8.6
			local fz = dz * 43 + dx * side * 8.6
			decorPart(folder, Vector3.new(4.2, 0.9, 4.2), Vector3.new(fx, 0.45, fz), Color3.fromRGB(232, 222, 202), Enum.Material.SmoothPlastic)
			decorPart(folder, Vector3.new(3.4, 1.0, 3.4), Vector3.new(fx, 0.95, fz), hedgeCol, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			decorPart(folder, Vector3.new(1.1, 1.0, 1.1), Vector3.new(fx - 0.8, 1.45, fz + 0.5), flowerCols[di], Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			decorPart(folder, Vector3.new(0.9, 0.9, 0.9), Vector3.new(fx + 0.8, 1.45, fz - 0.5), flowerCols[(di % 4) + 1], Enum.Material.SmoothPlastic, Enum.PartType.Ball)

			local cx = dx * 51 - dz * side * 9.5
			local cz = dz * 51 + dx * side * 9.5
			decorPart(folder, Vector3.new(1.0, 2.2, 1.0), Vector3.new(cx, 1.1, cz), Color3.fromRGB(132, 88, 52), Enum.Material.SmoothPlastic)
			decorPart(folder, Vector3.new(3.2, 4.2, 3.2), Vector3.new(cx, 3.6, cz), Color3.fromRGB(72, 178, 86), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			decorPart(folder, Vector3.new(2.2, 3.4, 2.2), Vector3.new(cx, 5.9, cz), Color3.fromRGB(102, 206, 98), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		end
	end
end

-- Стилизованные мостики через воду (светлый камень, парапеты, тёплые столбики)
local function buildBridges(folder, map)
	if not map.bridges then
		return
	end
	local deck = Color3.fromRGB(224, 208, 178)
	local rail = Color3.fromRGB(174, 158, 134)
	for _, b in ipairs(map.bridges) do
		local x, z = MapData.cellToWorld(map, b.i, b.j)
		decorPart(folder, Vector3.new(map.tile * 1.15, 0.65, map.tile * 1.15), Vector3.new(x, 0.25, z), deck, Enum.Material.Cobblestone)
		decorPart(folder, Vector3.new(0.85, 1.5, map.tile * 0.96), Vector3.new(x - map.tile * 0.54, 0.9, z), rail, Enum.Material.SmoothPlastic)
		decorPart(folder, Vector3.new(0.85, 1.5, map.tile * 0.96), Vector3.new(x + map.tile * 0.54, 0.9, z), rail, Enum.Material.SmoothPlastic)
	end
end

---------------------------------------------------------------- НАБОР LOW-POLY МОДЕЛЕЙ ПРИРОДЫ

-- 1. Пышный округлый дуб (Луга / акцентные цветущие деревья)
local function makeOakTree(folder, x, z, s, variant)
	local trunk = Color3.fromRGB(134, 90, 56)
	local cMain, cTop
	if variant == 1 then
		cMain, cTop = Color3.fromRGB(82, 194, 72), Color3.fromRGB(122, 224, 92)
	elseif variant == 2 then
		cMain, cTop = Color3.fromRGB(255, 158, 196), Color3.fromRGB(255, 206, 226) -- весеннее цветущее дерево
	else
		cMain, cTop = Color3.fromRGB(246, 186, 62), Color3.fromRGB(255, 224, 98) -- золотистая крона
	end
	decorPart(folder, Vector3.new(1.3 * s, 5.2 * s, 1.3 * s), Vector3.new(x, 2.6 * s, z), trunk, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(5.8 * s, 4.6 * s, 5.8 * s), Vector3.new(x, 6.2 * s, z), cMain, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(4.2 * s, 3.6 * s, 4.2 * s), Vector3.new(x + 1.4 * s, 7.6 * s, z - 0.8 * s), cTop, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

-- 2. Ярусная мультяшная ель (Лес / Горы / Тундра)
local function makePineTree(folder, x, z, s, snowCap)
	local trunk = snowCap and Color3.fromRGB(108, 84, 68) or Color3.fromRGB(118, 78, 48)
	local c1 = snowCap and Color3.fromRGB(88, 152, 158) or Color3.fromRGB(48, 148, 78)
	local c2 = snowCap and Color3.fromRGB(118, 178, 184) or Color3.fromRGB(68, 172, 86)
	local c3 = snowCap and Color3.fromRGB(238, 248, 255) or Color3.fromRGB(98, 198, 102)
	decorPart(folder, Vector3.new(1.2 * s, 4.0 * s, 1.2 * s), Vector3.new(x, 2.0 * s, z), trunk, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(5.6 * s, 3.2 * s, 5.6 * s), Vector3.new(x, 4.4 * s, z), c1, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(4.2 * s, 3.0 * s, 4.2 * s), Vector3.new(x, 6.6 * s, z), c2, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(2.7 * s, 2.8 * s, 2.7 * s), Vector3.new(x, 8.6 * s, z), c3, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

-- 3. Зонтичная степная акация (Степь)
local function makeAcaciaTree(folder, x, z, s)
	decorPart(folder, Vector3.new(1.1 * s, 6.0 * s, 1.1 * s), CFrame.new(x, 3.0 * s, z) * CFrame.Angles(0, 0, 0.14), Color3.fromRGB(142, 98, 62), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(7.4 * s, 1.8 * s, 6.6 * s), Vector3.new(x + 0.6 * s, 6.2 * s, z), Color3.fromRGB(168, 196, 68), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(5.0 * s, 1.4 * s, 4.6 * s), Vector3.new(x - 0.8 * s, 6.9 * s, z + 0.6 * s), Color3.fromRGB(204, 218, 88), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

-- 4. Пальма для песчаных берегов (Meadow/Steppe coast)
local function makePalmTree(folder, x, z, s)
	decorPart(folder, Vector3.new(0.95 * s, 6.2 * s, 0.95 * s), CFrame.new(x, 3.1 * s, z) * CFrame.Angles(0.16, 0, 0.12), Color3.fromRGB(186, 136, 82), Enum.Material.SmoothPlastic)
	for i = 0, 3 do
		local a = i * math.pi / 2 + 0.3
		local cf = CFrame.new(x + 0.6 * s + math.cos(a) * 1.9 * s, 6.0 * s, z + math.sin(a) * 1.9 * s) * CFrame.Angles(0, -a, -0.35)
		decorPart(folder, Vector3.new(3.8 * s, 0.55 * s, 1.5 * s), cf, Color3.fromRGB(84, 198, 76), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	end
end

-- 5. Сказочные грибы (Лес)
local function makeMushroom(folder, x, z, s)
	decorPart(folder, Vector3.new(0.75 * s, 1.3 * s, 0.75 * s), Vector3.new(x, 0.65 * s, z), Color3.fromRGB(246, 236, 214), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(2.3 * s, 1.3 * s, 2.3 * s), Vector3.new(x, 1.45 * s, z), Color3.fromRGB(238, 72, 78), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(0.55 * s, 0.45 * s, 0.55 * s), Vector3.new(x + 0.55 * s, 1.95 * s, z + 0.35 * s), Color3.fromRGB(255, 248, 232), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

-- 6. Цветочная поляна (Луга)
local function makeFlowerPatch(folder, x, z, s)
	local colors = {
		Color3.fromRGB(255, 114, 176),
		Color3.fromRGB(255, 224, 68),
		Color3.fromRGB(116, 206, 255),
		Color3.fromRGB(255, 162, 86),
	}
	for k = 1, 3 do
		local a = k * 2.1
		local fx, fz = x + math.cos(a) * 1.4 * s, z + math.sin(a) * 1.4 * s
		decorPart(folder, Vector3.new(1.05 * s, 0.75 * s, 1.05 * s), Vector3.new(fx, 0.4 * s, fz), colors[(k + math.floor(x)) % 4 + 1], Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	end
end

-- 7. Ледяной кристалл (Тундра)
local function makeIceCrystal(folder, x, z, s)
	decorPart(folder, Vector3.new(1.6 * s, 3.8 * s, 1.6 * s), CFrame.new(x, 1.7 * s, z) * CFrame.Angles(0.18, 0.6, 0.14), Color3.fromRGB(132, 224, 255), Enum.Material.Ice)
	decorPart(folder, Vector3.new(1.1 * s, 2.4 * s, 1.1 * s), CFrame.new(x + 1.1 * s, 1.0 * s, z - 0.5 * s) * CFrame.Angles(-0.22, 0.4, -0.25), Color3.fromRGB(184, 240, 255), Enum.Material.Neon)
end

-- 8. Пень (Лес)
local function makeStump(folder, x, z, s)
	decorPart(folder, Vector3.new(1.9 * s, 1.2 * s, 1.9 * s), Vector3.new(x, 0.6 * s, z), Color3.fromRGB(122, 80, 48), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(1.55 * s, 0.25 * s, 1.55 * s), Vector3.new(x, 1.22 * s, z), Color3.fromRGB(224, 184, 128), Enum.Material.SmoothPlastic)
end

-- 9. Округлый стилизованный камень / горный уступ с водопадом (Highland)
local function makeRock(folder, x, z, s, biome, withWaterfall)
	local col = biome == "highland" and Color3.fromRGB(138, 146, 168)
		or (biome == "ash" and Color3.fromRGB(66, 62, 74)
		or (biome == "karst" and Color3.fromRGB(168, 172, 184)
		or (biome == "crater" and Color3.fromRGB(84, 72, 112)
		or (biome == "steppe" or biome == "desert") and Color3.fromRGB(214, 166, 114)
		or (biome == "tundra" or biome == "snow") and Color3.fromRGB(194, 214, 232)
		or Color3.fromRGB(154, 162, 174))))
	decorPart(folder, Vector3.new(3.6 * s, 2.4 * s, 3.2 * s), Vector3.new(x, 1.0 * s, z), col, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	if (biome == "highland" or biome == "lakes") and withWaterfall then
		decorPart(folder, Vector3.new(1.5 * s, 3.6 * s, 0.6 * s), Vector3.new(x, 1.8 * s, z + 1.45 * s), Color3.fromRGB(68, 214, 255), Enum.Material.Neon)
		decorPart(folder, Vector3.new(3.2 * s, 0.4 * s, 2.6 * s), Vector3.new(x, 0.2 * s, z + 2.4 * s), Color3.fromRGB(224, 248, 255), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	end
end

-- 10. Крупные биомные деревья Tarveld30 (сакура, клён, исполин, кипарис, олива, вулканический пик)
local function makeAutumnTree(folder, x, z, s, variant)
	local trunk = Color3.fromRGB(118, 76, 46)
	local c1 = variant == 1 and Color3.fromRGB(238, 118, 42) or (variant == 2 and Color3.fromRGB(216, 66, 56) or Color3.fromRGB(246, 184, 52))
	local c2 = variant == 1 and Color3.fromRGB(255, 164, 72) or (variant == 2 and Color3.fromRGB(246, 108, 78) or Color3.fromRGB(255, 218, 98))
	decorPart(folder, Vector3.new(1.3 * s, 5.2 * s, 1.3 * s), Vector3.new(x, 2.6 * s, z), trunk, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(5.8 * s, 4.4 * s, 5.8 * s), Vector3.new(x, 6.1 * s, z), c1, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(4.0 * s, 3.3 * s, 4.0 * s), Vector3.new(x + 1.2 * s, 7.6 * s, z - 0.6 * s), c2, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

local function makeVolcanicSpire(folder, x, z, s)
	decorPart(folder, Vector3.new(4.2 * s, 8.8 * s, 4.2 * s), Vector3.new(x, 4.0 * s, z), Color3.fromRGB(58, 52, 66), Enum.Material.Basalt)
	decorPart(folder, Vector3.new(2.6 * s, 6.0 * s, 2.6 * s), Vector3.new(x + 0.3 * s, 8.4 * s, z - 0.2 * s), Color3.fromRGB(82, 72, 92), Enum.Material.Basalt)
	decorPart(folder, Vector3.new(1.8 * s, 1.2 * s, 1.8 * s), Vector3.new(x, 11.4 * s, z), Color3.fromRGB(255, 112, 42), Enum.Material.Neon, Enum.PartType.Ball)
end

local function makeStoneArch(folder, x, z, s, col, ang)
	local baseCf = CFrame.new(x, 0, z) * CFrame.Angles(0, ang or 0, 0)
	decorPart(folder, Vector3.new(2.6 * s, 9.5 * s, 2.6 * s), baseCf * CFrame.new(-4.4 * s, 4.7 * s, 0), col, Enum.Material.Slate)
	decorPart(folder, Vector3.new(2.6 * s, 9.5 * s, 2.6 * s), baseCf * CFrame.new(4.4 * s, 4.7 * s, 0), col, Enum.Material.Slate)
	decorPart(folder, Vector3.new(11.8 * s, 2.6 * s, 3.0 * s), baseCf * CFrame.new(0, 9.6 * s, 0), col, Enum.Material.Slate)
end

local function makeToriiArch(folder, x, z, s, ang)
	local red = Color3.fromRGB(224, 58, 52)
	local dark = Color3.fromRGB(48, 36, 38)
	local baseCf = CFrame.new(x, 0, z) * CFrame.Angles(0, ang or 0, 0)
	decorPart(folder, Vector3.new(1.4 * s, 9.0 * s, 1.4 * s), baseCf * CFrame.new(-4.0 * s, 4.5 * s, 0), red, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(1.4 * s, 9.0 * s, 1.4 * s), baseCf * CFrame.new(4.0 * s, 4.5 * s, 0), red, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(11.4 * s, 1.3 * s, 1.8 * s), baseCf * CFrame.new(0, 9.0 * s, 0), red, Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(12.2 * s, 0.7 * s, 2.1 * s), baseCf * CFrame.new(0, 9.9 * s, 0), dark, Enum.Material.SmoothPlastic)
end

local function makeWindmill(folder, x, z, s, ang)
	local baseCf = CFrame.new(x, 0, z) * CFrame.Angles(0, ang or 0, 0)
	decorPart(folder, Vector3.new(6.2 * s, 11.0 * s, 6.2 * s), baseCf * CFrame.new(0, 5.5 * s, 0), Color3.fromRGB(242, 232, 210), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(6.8 * s, 4.2 * s, 6.8 * s), baseCf * CFrame.new(0, 12.6 * s, 0), Color3.fromRGB(204, 72, 58), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(1.2 * s, 14.0 * s, 0.4 * s), baseCf * CFrame.new(0, 9.6 * s, 3.6 * s) * CFrame.Angles(0, 0, 0.55), Color3.fromRGB(248, 240, 216), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(14.0 * s, 1.2 * s, 0.4 * s), baseCf * CFrame.new(0, 9.6 * s, 3.6 * s) * CFrame.Angles(0, 0, 0.55), Color3.fromRGB(248, 240, 216), Enum.Material.SmoothPlastic)
end

local function makeGiantRedwood(folder, x, z, s)
	decorPart(folder, Vector3.new(3.2 * s, 16.0 * s, 3.2 * s), Vector3.new(x, 8.0 * s, z), Color3.fromRGB(128, 72, 42), Enum.Material.SmoothPlastic)
	decorPart(folder, Vector3.new(12.0 * s, 6.8 * s, 12.0 * s), Vector3.new(x, 14.8 * s, z), Color3.fromRGB(44, 142, 72), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(8.8 * s, 5.8 * s, 8.8 * s), Vector3.new(x, 19.6 * s, z), Color3.fromRGB(68, 178, 86), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

local function makeLilyPad(folder, x, z, s)
	decorPart(folder, Vector3.new(3.4 * s, 0.35 * s, 3.4 * s), Vector3.new(x, 0.2 * s, z), Color3.fromRGB(78, 188, 92), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	decorPart(folder, Vector3.new(1.1 * s, 0.9 * s, 1.1 * s), Vector3.new(x + 0.3 * s, 0.6 * s, z), Color3.fromRGB(255, 168, 210), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
end

-- Уникальные монументальные достопримечательности всех 16 провинций Tarveld30 (+45% масштаб и многослойная детализация)
local function buildTarveldLandmarks(folder, map)
	if map.profile ~= "tarveld30" or not map.provinces then
		return
	end
	local function safeFarFromCityAndGate(x, z)
		if isNearCity(map, x, z, 58) then return false end
		for _, g in ipairs(map.gates or {}) do
			if (x - g.x) ^ 2 + (z - g.z) ^ 2 < 42 * 42 then return false end
		end
		return true
	end
	for _, p in ipairs(map.provinces) do
		local a = math.rad(p.angle)
		local r = (p.ring == 1) and 555 or ((p.ring == 2) and 295 or 84)
		local lx, lz = math.cos(a) * r, math.sin(a) * r
		if p.key == "crater" then
			-- 5 монументальных звёздных обелисков и корона кратера вокруг центральной цитадели
			for k = 0, 4 do
				local ca = k * math.pi * 2 / 5 + 0.3
				local cx, cz = math.cos(ca) * 100, math.sin(ca) * 100
				decorPart(folder, Vector3.new(10.5, 4.0, 10.5), Vector3.new(cx, 2.0, cz), Color3.fromRGB(64, 54, 92), Enum.Material.Basalt)
				decorPart(folder, Vector3.new(6.8, 3.0, 6.8), Vector3.new(cx, 5.2, cz), Color3.fromRGB(96, 82, 134), Enum.Material.Slate)
				decorPart(folder, Vector3.new(4.8, 22.0, 4.8), CFrame.new(cx, 15.0, cz) * CFrame.Angles(0.1, ca, -0.08), Color3.fromRGB(168, 118, 255), Enum.Material.Neon)
				decorPart(folder, Vector3.new(3.2, 10.0, 3.2), CFrame.new(cx + math.cos(ca + 0.6) * 5.2, 8.2, cz + math.sin(ca + 0.6) * 5.2) * CFrame.Angles(-0.22, ca, 0.2), Color3.fromRGB(218, 186, 255), Enum.Material.Ice)
				decorPart(folder, Vector3.new(4.4, 4.4, 4.4), Vector3.new(cx, 27.6, cz), Color3.fromRGB(255, 232, 148), Enum.Material.Neon, Enum.PartType.Ball)
			end
		elseif safeFarFromCityAndGate(lx, lz) then
			if p.key == "ash" then
				-- Кальдера с тройными базальтовыми пиками и огненным жерлом
				decorPart(folder, Vector3.new(22, 4.5, 22), Vector3.new(lx, 2.2, lz), Color3.fromRGB(58, 50, 64), Enum.Material.Basalt, Enum.PartType.Ball)
				makeVolcanicSpire(folder, lx, lz, 2.1)
				makeVolcanicSpire(folder, lx + 15, lz - 11, 1.45)
				makeVolcanicSpire(folder, lx - 12, lz + 9, 1.25)
				decorPart(folder, Vector3.new(10, 0.8, 10), Vector3.new(lx + 6, 0.5, lz + 6), Color3.fromRGB(255, 116, 44), Enum.Material.Neon, Enum.PartType.Ball)
			elseif p.key == "desert" then
				-- Большая песчаная арка, золотой обелиск и оазисные пальмы
				makeStoneArch(folder, lx, lz, 1.95, Color3.fromRGB(238, 194, 120), a)
				decorPart(folder, Vector3.new(5.6, 22.0, 5.6), Vector3.new(lx + 15, 11.0, lz + 8), Color3.fromRGB(246, 208, 134), Enum.Material.SmoothPlastic)
				decorPart(folder, Vector3.new(6.8, 4.2, 6.8), Vector3.new(lx + 15, 23.0, lz + 8), Color3.fromRGB(255, 208, 62), Enum.Material.Neon, Enum.PartType.Ball)
				makePalmTree(folder, lx - 16, lz + 11, 1.65)
				makePalmTree(folder, lx - 10, lz - 12, 1.45)
			elseif p.key == "tropic" then
				-- Пальмовый атолл и яркий коралловый риф
				decorPart(folder, Vector3.new(20, 1.2, 20), Vector3.new(lx, 0.6, lz), Color3.fromRGB(248, 228, 162), Enum.Material.Sand, Enum.PartType.Ball)
				makePalmTree(folder, lx, lz, 2.0)
				makePalmTree(folder, lx + 13, lz - 9, 1.65)
				makePalmTree(folder, lx - 11, lz + 10, 1.55)
				decorPart(folder, Vector3.new(6.8, 3.6, 6.8), Vector3.new(lx - 9, 1.8, lz - 6), Color3.fromRGB(255, 114, 152), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
				decorPart(folder, Vector3.new(5.2, 2.8, 5.2), Vector3.new(lx + 9, 1.5, lz + 9), Color3.fromRGB(255, 168, 92), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			elseif p.key == "swamp" then
				-- Гигантские кувшинки и древние фонари-светляки над топью
				makeLilyPad(folder, lx, lz, 2.6)
				makeLilyPad(folder, lx + 11, lz - 8, 2.1)
				makeLilyPad(folder, lx - 10, lz + 9, 1.8)
				for _, ox in ipairs({ -12, 12 }) do
					decorPart(folder, Vector3.new(2.0, 9.5, 2.0), Vector3.new(lx + ox, 4.7, lz + ox * 0.4), Color3.fromRGB(98, 78, 54), Enum.Material.SmoothPlastic)
					decorPart(folder, Vector3.new(3.2, 3.2, 3.2), Vector3.new(lx + ox, 10.2, lz + ox * 0.4), Color3.fromRGB(168, 255, 128), Enum.Material.Neon, Enum.PartType.Ball)
				end
			elseif p.key == "vine" then
				-- Античная терракотовая аркада и оливковая роща
				makeStoneArch(folder, lx, lz, 1.75, Color3.fromRGB(228, 194, 148), a + 0.35)
				makeStoneArch(folder, lx + 12, lz - 8, 1.35, Color3.fromRGB(218, 178, 132), a - 0.25)
				makeOakTree(folder, lx - 12, lz + 10, 1.75, 3)
				makeOakTree(folder, lx + 15, lz + 10, 1.55, 1)
			elseif p.key == "meadow" then
				-- Большая мельница с каменным двором и золотым полем
				decorPart(folder, Vector3.new(24, 1.2, 24), Vector3.new(lx, 0.6, lz), Color3.fromRGB(238, 212, 118), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
				makeWindmill(folder, lx, lz, 1.75, a)
				makeOakTree(folder, lx - 16, lz + 10, 1.5, 1)
				makeFlowerPatch(folder, lx + 14, lz - 10, 1.8)
			elseif p.key == "autumn" then
				-- Аллея гигантских янтарных и багряных клёнов
				makeAutumnTree(folder, lx, lz, 2.25, 1)
				makeAutumnTree(folder, lx + 14, lz + 9, 1.9, 2)
				makeAutumnTree(folder, lx - 13, lz - 8, 1.8, 3)
				makeStoneArch(folder, lx, lz + 15, 1.3, Color3.fromRGB(168, 138, 114), a)
			elseif p.key == "snow" then
				-- Кристальная цитадель льда и заснеженные великаны
				decorPart(folder, Vector3.new(18, 3.0, 18), Vector3.new(lx, 1.5, lz), Color3.fromRGB(224, 240, 255), Enum.Material.Snow, Enum.PartType.Ball)
				makeIceCrystal(folder, lx, lz, 3.1)
				makeIceCrystal(folder, lx + 10, lz - 8, 2.0)
				makePineTree(folder, lx - 14, lz + 10, 1.85, true)
				makePineTree(folder, lx + 15, lz + 11, 1.6, true)
			elseif p.key == "sakura" then
				-- Двойная аллея алых тории и цветущая сакура
				makeToriiArch(folder, lx, lz, 1.85, a)
				makeToriiArch(folder, lx + math.cos(a) * 14, lz + math.sin(a) * 14, 1.55, a)
				makeOakTree(folder, lx - 14, lz + 10, 1.85, 2)
				makeOakTree(folder, lx + 15, lz - 10, 1.75, 2)
			elseif p.key == "heath" then
				-- Мегалитический круг менгиров и вересковый курган
				makeStoneArch(folder, lx, lz, 1.75, Color3.fromRGB(132, 126, 152), a)
				for k = 0, 3 do
					local ma = a + k * math.pi * 0.5
					decorPart(folder, Vector3.new(3.4, 11.5, 2.8), Vector3.new(lx + math.cos(ma) * 15, 5.7, lz + math.sin(ma) * 15), Color3.fromRGB(142, 134, 162), Enum.Material.Slate)
				end
				decorPart(folder, Vector3.new(8.2, 3.6, 8.2), Vector3.new(lx - 11, 1.7, lz + 8), Color3.fromRGB(168, 108, 212), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			elseif p.key == "karst" then
				-- Величественные двойные карстовые арки
				makeStoneArch(folder, lx, lz, 2.15, Color3.fromRGB(168, 174, 190), a)
				makeStoneArch(folder, lx + 14, lz - 10, 1.6, Color3.fromRGB(148, 154, 172), a + 0.5)
			elseif p.key == "steppe" then
				-- Степной каменный венец и древние стелы
				for k = 0, 4 do
					local ma = a + (k - 2) * 0.65
					local h = 11 + (k % 2) * 5
					decorPart(folder, Vector3.new(3.8, h, 3.0), Vector3.new(lx + math.cos(ma) * 13, h * 0.5, lz + math.sin(ma) * 13), Color3.fromRGB(192, 176, 148), Enum.Material.Slate)
				end
				decorPart(folder, Vector3.new(7.5, 3.2, 7.5), Vector3.new(lx, 1.6, lz), Color3.fromRGB(238, 198, 128), Enum.Material.Sand, Enum.PartType.Ball)
			elseif p.key == "lakes" then
				-- Высокий скальный уступ с двойным водопадом
				makeRock(folder, lx, lz, 3.0, "lakes", true)
				makeRock(folder, lx + 13, lz - 9, 2.1, "lakes", true)
				makePineTree(folder, lx - 14, lz + 8, 1.7, false)
			elseif p.key == "giants" then
				-- Роща исполинских секвой
				makeGiantRedwood(folder, lx, lz, 1.75)
				makeGiantRedwood(folder, lx + 17, lz - 12, 1.4)
				makeGiantRedwood(folder, lx - 15, lz + 10, 1.25)
			elseif p.key == "pines" then
				-- Древний сосновый бор и резная арка
				makePineTree(folder, lx, lz, 2.35, false)
				makePineTree(folder, lx + 12, lz + 8, 2.0, false)
				makePineTree(folder, lx - 12, lz - 8, 1.85, false)
				makeStoneArch(folder, lx, lz - 14, 1.35, Color3.fromRGB(142, 148, 162), a)
			end
		end
	end
end

-- Читаемые каменные пограничные пилоны-бастионы у всех 30 проходов Tarveld30
local function buildGateBorderPillars(folder, map)
	if map.profile ~= "tarveld30" or not map.gates then
		return
	end
	for _, g in ipairs(map.gates) do
		local tx, tz = -g.nz, g.nx
		local h = g.tier == 3 and 18 or (g.tier == 2 and 14 or 10)
		local col = g.tier == 3 and Color3.fromRGB(248, 206, 86) or (g.tier == 2 and Color3.fromRGB(186, 184, 204) or Color3.fromRGB(184, 152, 118))
		local baseCol = g.tier == 3 and Color3.fromRGB(198, 186, 168) or Color3.fromRGB(136, 138, 154)
		for _, side in ipairs({ -1, 1 }) do
			local px, pz = g.x + tx * side * 14, g.z + tz * side * 14
			decorPart(folder, Vector3.new(4.8, 2.2, 4.8), Vector3.new(px, 1.1, pz), baseCol, Enum.Material.Slate)
			decorPart(folder, Vector3.new(3.8, h, 3.8), Vector3.new(px, h * 0.5, pz), baseCol, Enum.Material.Slate)
			decorPart(folder, Vector3.new(4.6, 2.2, 4.6), Vector3.new(px, h + 0.9, pz), col, Enum.Material.SmoothPlastic)
		end
	end
end

local function buildTrees(map)
	local folder = Instance.new("Folder")
	folder.Name = "Decor"
	folder.Parent = Workspace
	buildCenterPlaza(folder)
	buildBridges(folder, map)
	buildTarveldLandmarks(folder, map)
	buildGateBorderPillars(folder, map)
	local n, count, bushes, rocks, props = map.n, 0, 0, 0, 0
	local tile, off = map.tile, map.n * map.tile / 2
	for j = 1, n do
		for i = 1, n do
			local k = (j - 1) * n + i
			local t = map.tiles[k]
			local x = (i - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.45
			local z = (j - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.45
			local distSq = x * x + z * z
			if distSq > 54 * 54 and not isNearRoad(map, i, j) and not isNearCity(map, x, z, 42) then
				if count < TREE_CAP and t == MapData.FOREST and math.random() < 0.14 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.85 + math.random() * 0.65
					if biome == "tundra" or biome == "snow" then
						makePineTree(folder, x, z, s, true)
					elseif biome == "sakura" then
						makeOakTree(folder, x, z, s, 2)
					elseif biome == "autumn" then
						makeAutumnTree(folder, x, z, s, math.random(1, 3))
					elseif biome == "giants" then
						if math.random() < 0.35 then
							makeGiantRedwood(folder, x, z, s * 0.85)
						else
							makePineTree(folder, x, z, s, false)
						end
					elseif biome == "tropic" then
						makePalmTree(folder, x, z, s)
					elseif biome == "ash" then
						makeVolcanicSpire(folder, x, z, s * 0.8)
					elseif biome == "vine" then
						makeOakTree(folder, x, z, s, math.random() < 0.6 and 1 or 3)
					elseif biome == "swamp" then
						makePineTree(folder, x, z, s * 0.9, false)
					elseif biome == "forest" or biome == "highland" or biome == "pines" then
						if math.random() < 0.68 then
							makePineTree(folder, x, z, s, false)
						else
							makeOakTree(folder, x, z, s, 1)
						end
					elseif biome == "steppe" or biome == "desert" then
						makeAcaciaTree(folder, x, z, s)
					else
						local roll = math.random()
						makeOakTree(folder, x, z, s, roll < 0.72 and 1 or (roll < 0.88 and 2 or 3))
					end
					count = count + 1
					if count % 35 == 0 then
						task.wait()
					end
				elseif count < TREE_CAP and t == MapData.SAND and math.random() < 0.015 then
					makePalmTree(folder, x, z, 0.85 + math.random() * 0.45)
					count = count + 1
				elseif bushes < BUSH_CAP and t == MapData.GRASS and math.random() < 0.01 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.85 + math.random() * 0.7
					local bCol = (biome == "steppe" or biome == "desert") and Color3.fromRGB(184, 182, 74)
						or (biome == "heath" and Color3.fromRGB(158, 102, 198))
						or (biome == "sakura" and Color3.fromRGB(255, 178, 214))
						or (biome == "autumn" and Color3.fromRGB(238, 134, 52))
						or (biome == "ash" and Color3.fromRGB(92, 84, 98))
						or ((biome == "tundra" or biome == "snow") and Color3.fromRGB(178, 214, 224))
						or Color3.fromRGB(72 + math.random(0, 28), 184 + math.random(0, 32), 74)
					decorPart(folder, Vector3.new(3.2 * s, 2.1 * s, 3.0 * s), Vector3.new(x, 0.9 * s, z), bCol, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
					bushes = bushes + 1
				elseif props < PROP_CAP and (t == MapData.GRASS or t == MapData.FOREST) and math.random() < 0.011 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.85 + math.random() * 0.55
					if biome == "tundra" or biome == "snow" then
						makeIceCrystal(folder, x, z, s)
					elseif biome == "swamp" then
						makeLilyPad(folder, x, z, s)
					elseif biome == "forest" or biome == "autumn" or biome == "giants" then
						if math.random() < 0.65 then
							makeMushroom(folder, x, z, s)
						else
							makeStump(folder, x, z, s)
						end
					elseif biome == "ash" then
						makeVolcanicSpire(folder, x, z, s * 0.55)
					else
						makeFlowerPatch(folder, x, z, s)
					end
					props = props + 1
				elseif rocks < ROCK_CAP and (t == MapData.GRASS or t == MapData.SAND) and math.random() < 0.008 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.8 + math.random() * 0.95
					makeRock(folder, x, z, s, biome, (biome == "highland" or biome == "lakes") and math.random() < 0.3)
					rocks = rocks + 1
				end
			end
		end
	end
end

-- Стартовая площадка высоко над картой: игрок появляется здесь, затем переносится в свой город.
function World.ensureLobby()
	local pad = Workspace:FindFirstChild("Lobby")
	if not pad or not pad:IsA("SpawnLocation") then
		if pad then
			pad:Destroy()
		end
		pad = Instance.new("SpawnLocation")
		pad.Name = "Lobby"
		pad.Parent = Workspace
	end
	pad.Anchored = true
	pad.Neutral = true
	pad.Enabled = true
	pad.CanCollide = true
	pad.CanQuery = false
	pad.Size = Vector3.new(20, 2, 20)
	pad.Position = Vector3.new(0, 60, 0)
	pad.Transparency = 1
	pad.Material = Enum.Material.SmoothPlastic
	if pad.FindFirstChildOfClass then
		local decal = pad:FindFirstChildOfClass("Decal")
		if decal then
			decal:Destroy()
		end
	end
	return pad
end

-- Аварийная твёрдая площадка на случай сбоя Terrain: игроки и города не падают в пустоту
local function createFallbackGround(map)
	local existing = Workspace:FindFirstChild("FallbackGround")
	if existing then
		existing:Destroy()
	end
	local span = math.min(2048, map.n * map.tile)
	local ground = Instance.new("Part")
	ground.Name = "FallbackGround"
	ground.Anchored = true
	ground.CanCollide = true
	ground.CanQuery = false
	ground.CastShadow = false
	ground.Size = Vector3.new(span, 4, span)
	ground.Position = Vector3.new(0, -2, 0)
	ground.Color = Color3.fromRGB(94, 198, 72)
	ground.Material = Enum.Material.SmoothPlastic
	ground.Parent = Workspace
	return ground
end

function World.setup(map)
	print("[BOOT] World setup started")
	local okLight, lightErr = xpcall(setupLighting, debug.traceback)
	if not okLight then
		warn("[BOOT] ERROR in setupLighting: " .. tostring(lightErr))
	end

	World.ensureLobby()

	local okTerr, terrOrErr = xpcall(function()
		return buildTerrain(map)
	end, debug.traceback)
	if okTerr then
		print(string.format("[BOOT] Terrain generation completed (%d rects, stylized Low-Poly palette)", tonumber(terrOrErr) or 0))
	else
		warn("[BOOT] ERROR in buildTerrain: " .. tostring(terrOrErr))
		createFallbackGround(map)
	end

	local okTrees, treesErr = xpcall(function()
		buildTrees(map)
	end, debug.traceback)
	if not okTrees then
		warn("[BOOT] ERROR in buildTrees: " .. tostring(treesErr))
	end

	return okTerr
end

return World
