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
		or (biome == "steppe" and Color3.fromRGB(214, 166, 114)
		or (biome == "tundra" and Color3.fromRGB(194, 214, 232)
		or Color3.fromRGB(154, 162, 174)))
	decorPart(folder, Vector3.new(3.6 * s, 2.4 * s, 3.2 * s), Vector3.new(x, 1.0 * s, z), col, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	if biome == "highland" and withWaterfall then
		decorPart(folder, Vector3.new(1.5 * s, 3.6 * s, 0.6 * s), Vector3.new(x, 1.8 * s, z + 1.45 * s), Color3.fromRGB(68, 214, 255), Enum.Material.Neon)
		decorPart(folder, Vector3.new(3.2 * s, 0.4 * s, 2.6 * s), Vector3.new(x, 0.2 * s, z + 2.4 * s), Color3.fromRGB(224, 248, 255), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
	end
end

local function buildTrees(map)
	local folder = Instance.new("Folder")
	folder.Name = "Decor"
	folder.Parent = Workspace
	buildCenterPlaza(folder)
	buildBridges(folder, map)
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
					if biome == "tundra" then
						makePineTree(folder, x, z, s, true)
					elseif biome == "forest" or biome == "highland" then
						if math.random() < 0.68 then
							makePineTree(folder, x, z, s, false)
						else
							makeOakTree(folder, x, z, s, 1)
						end
					elseif biome == "steppe" then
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
					local bCol = biome == "steppe" and Color3.fromRGB(184, 182, 74)
						or (biome == "tundra" and Color3.fromRGB(178, 214, 224)
						or Color3.fromRGB(72 + math.random(0, 28), 184 + math.random(0, 32), 74))
					decorPart(folder, Vector3.new(3.2 * s, 2.1 * s, 3.0 * s), Vector3.new(x, 0.9 * s, z), bCol, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
					bushes = bushes + 1
				elseif props < PROP_CAP and (t == MapData.GRASS or t == MapData.FOREST) and math.random() < 0.011 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.85 + math.random() * 0.55
					if biome == "tundra" then
						makeIceCrystal(folder, x, z, s)
					elseif biome == "forest" then
						if math.random() < 0.65 then
							makeMushroom(folder, x, z, s)
						else
							makeStump(folder, x, z, s)
						end
					else
						makeFlowerPatch(folder, x, z, s)
					end
					props = props + 1
				elseif rocks < ROCK_CAP and (t == MapData.GRASS or t == MapData.SAND) and math.random() < 0.008 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.8 + math.random() * 0.95
					makeRock(folder, x, z, s, biome, biome == "highland" and math.random() < 0.3)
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
