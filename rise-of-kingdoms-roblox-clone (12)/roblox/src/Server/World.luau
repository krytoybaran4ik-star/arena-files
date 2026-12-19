--[[
	Blockdoms — статичный мир (ServerScriptService/Server/World).
	Освещение и атмосфера, ландшафт (Terrain по карте), деревья, стартовая площадка над картой.
	Динамические объекты (города, армии, лагеря, цитадель) рисует клиент по данным сервера.
]]
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))

local World = {}

local function setupLighting()
	Lighting.ClockTime = 14.2
	Lighting.GeographicLatitude = 35
	Lighting.Brightness = 2.4
	Lighting.Ambient = Color3.fromRGB(116, 122, 138)
	Lighting.OutdoorAmbient = Color3.fromRGB(148, 156, 170)
	Lighting.FogStart = 420
	Lighting.FogEnd = 1600
	Lighting.FogColor = Color3.fromRGB(190, 212, 238)
	pcall(function()
		Lighting.GlobalShadows = true
		Lighting.EnvironmentDiffuseScale = 0.6
		Lighting.EnvironmentSpecularScale = 0.5
	end)

	for _, child in ipairs(Lighting:GetChildren()) do
		if child:IsA("Atmosphere") or child:IsA("BloomEffect") or child:IsA("SunRaysEffect") or child:IsA("ColorCorrectionEffect") then
			child:Destroy()
		end
	end
	local atm = Instance.new("Atmosphere")
	atm.Density = 0.24
	atm.Offset = 0.22
	atm.Color = Color3.fromRGB(198, 222, 255)
	atm.Decay = Color3.fromRGB(108, 148, 200)
	atm.Glare = 0.14
	atm.Haze = 1.0
	atm.Parent = Lighting

	local bloom = Instance.new("BloomEffect")
	bloom.Intensity = 0.2
	bloom.Size = 16
	bloom.Threshold = 0.94
	bloom.Parent = Lighting

	local rays = Instance.new("SunRaysEffect")
	rays.Intensity = 0.05
	rays.Spread = 0.55
	rays.Parent = Lighting

	local cc = Instance.new("ColorCorrectionEffect")
	cc.Saturation = 0.14
	cc.Contrast = 0.08
	cc.Brightness = 0.02
	cc.TintColor = Color3.fromRGB(255, 248, 235)
	cc.Parent = Lighting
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
		mat = r.hh >= 16 and Enum.Material.Snow or Enum.Material.Rock
	end
	local bottom = -12
	terrain:FillBlock(CFrame.new(x, (top + bottom) / 2, z), Vector3.new(sx, top - bottom, sz), mat)
end

-- Ландшафт строится пачками с паузами, чтобы не замораживать сервер при загрузке.
-- Заливок меньше, чем клеток: соседние клетки одного типа объединяются (MapData.planRects).
local function buildTerrain(map)
	local terrain = Workspace.Terrain
	terrain:Clear()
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

local TREE_CAP = 240 -- общий лимит деревьев на карте: больше — нагрузка на клиентов без пользы
local BUSH_CAP = 64
local TREE_CAP = 320
local BUSH_CAP = 120
local ROCK_CAP = 80

local function decorPart(folder, size, pos, color, mat, shape)
	local p = Instance.new("Part")
	if shape then
		p.Shape = shape
	end
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CastShadow = false
	p.Size = size
	p.Position = pos
	p.Color = color
	p.Material = mat
	p.Parent = folder
	return p
end

-- Окружение вокруг центральной цитадели: каменные дорожки по 4 сторонам и тёплые маяки-фонари
local function buildCenterPlaza(folder)
	local dirs = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
	for _, d in ipairs(dirs) do
		local dx, dz = d[1], d[2]
		for step = 1, 4 do
			local dist = 27 + step * 7
			decorPart(folder, Vector3.new(dx ~= 0 and 5 or 7, 0.35, dz ~= 0 and 5 or 7), Vector3.new(dx * dist, 0.18, dz * dist), Color3.fromRGB(154, 144, 128), Enum.Material.Cobblestone)
		end
		-- Пара декоративных фонарных столбов вдоль входа
		for _, side in ipairs({ -1, 1 }) do
			local px = dx * 32 - dz * side * 6.5
			local pz = dz * 32 + dx * side * 6.5
			decorPart(folder, Vector3.new(0.6, 3.8, 0.6), Vector3.new(px, 1.9, pz), Color3.fromRGB(76, 72, 82), Enum.Material.Slate)
			decorPart(folder, Vector3.new(0.9, 0.9, 0.9), Vector3.new(px, 4.1, pz), Color3.fromRGB(255, 206, 112), Enum.Material.Neon, Enum.PartType.Ball)
		end
	end
end

local function buildBridges(folder, map)
	if not map.bridges then
		return
	end
	for _, b in ipairs(map.bridges) do
		local x, z = MapData.cellToWorld(map, b.i, b.j)
		decorPart(folder, Vector3.new(map.tile * 1.1, 0.5, map.tile * 1.1), Vector3.new(x, 0.15, z), Color3.fromRGB(146, 138, 126), Enum.Material.Cobblestone)
		decorPart(folder, Vector3.new(0.7, 1.3, map.tile * 0.9), Vector3.new(x - map.tile * 0.52, 0.7, z), Color3.fromRGB(110, 104, 98), Enum.Material.Slate)
		decorPart(folder, Vector3.new(0.7, 1.3, map.tile * 0.9), Vector3.new(x + map.tile * 0.52, 0.7, z), Color3.fromRGB(110, 104, 98), Enum.Material.Slate)
	end
end

local function buildTrees(map)
	local folder = Instance.new("Folder")
	folder.Name = "Decor"
	folder.Parent = Workspace
	buildCenterPlaza(folder)
	buildBridges(folder, map)
	local n, count, bushes, rocks = map.n, 0, 0, 0
	local tile, off = map.tile, map.n * map.tile / 2
	for j = 1, n do
		for i = 1, n do
			local k = (j - 1) * n + i
			local t = map.tiles[k]
			local x = (i - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.5
			local z = (j - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.5
			local distSq = x * x + z * z
			if distSq > 34 * 34 then
				if count < TREE_CAP and t == MapData.FOREST and math.random() < 0.12 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.8 + math.random() * 0.7
					local trunkCol = biome == "tundra" and Color3.fromRGB(88, 66, 52) or Color3.fromRGB(110, 75, 40)
					local leafCol = biome == "tundra" and Color3.fromRGB(165, 198, 204)
						or (biome == "steppe" and Color3.fromRGB(122, 148, 68)
						or (biome == "highland" and Color3.fromRGB(58, 118, 66)
						or Color3.fromRGB(70 + math.random(0, 30), 150 + math.random(0, 40), 60)))
					local leafMat = biome == "tundra" and Enum.Material.Snow or Enum.Material.Grass
					decorPart(folder, Vector3.new(1, 5 * s, 1), Vector3.new(x, 2.5 * s, z), trunkCol, Enum.Material.Wood)
					decorPart(folder, Vector3.new(5 * s, 5 * s, 5 * s), Vector3.new(x, 6.5 * s, z), leafCol, leafMat, Enum.PartType.Ball)
					count = count + 1
					if count % 40 == 0 then
						task.wait()
					end
				elseif bushes < BUSH_CAP and t == MapData.GRASS and math.random() < 0.008 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.8 + math.random() * 0.7
					local bCol = biome == "steppe" and Color3.fromRGB(142, 138, 72)
						or (biome == "tundra" and Color3.fromRGB(148, 178, 182)
						or Color3.fromRGB(64 + math.random(0, 26), 132 + math.random(0, 34), 56))
					decorPart(folder, Vector3.new(2.8 * s, 1.8 * s, 2.6 * s), Vector3.new(x, 0.8 * s, z), bCol, Enum.Material.Grass, Enum.PartType.Ball)
					bushes = bushes + 1
				elseif rocks < ROCK_CAP and (t == MapData.GRASS or t == MapData.SAND) and math.random() < 0.006 then
					local biome = MapData.biomeAt(map, x, z)
					local s = 0.7 + math.random() * 0.9
					local rCol = biome == "highland" and Color3.fromRGB(108, 112, 122)
						or (biome == "steppe" and Color3.fromRGB(168, 146, 116)
						or Color3.fromRGB(122 + math.random(0, 24), 120 + math.random(0, 20), 116 + math.random(0, 20)))
					decorPart(folder, Vector3.new(2.4 * s, 1.4 * s, 2.0 * s), Vector3.new(x, 0.5 * s, z), rCol, Enum.Material.Rock)
					rocks = rocks + 1
				end
			end
		end
	end
end

-- Стартовая площадка высоко над картой: игрок появляется здесь, затем переносится в свой город.
-- Создаётся ДО генерации ландшафта и переиспользуется, если уже присутствует в Blockdoms.rbxlx.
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
	pad.Size = Vector3.new(40, 2, 40)
	pad.Position = Vector3.new(0, 260, 0)
	pad.Transparency = 1
	pad.Duration = 0
	return pad
end

-- Резервная твёрдая платформа на уровне земли (создаётся ТОЛЬКО при ошибке генерации Terrain,
-- чтобы игрок не проваливался в пустоту; не заменяет нормальную карту и не скрывает ошибку).
function World.createFallbackGround(map)
	local existing = Workspace:FindFirstChild("FallbackGround")
	if existing then
		existing:Destroy()
	end
	local span = math.min(2048, (map and map.n and map.tile) and (map.n * map.tile) or 896)
	local part = Instance.new("Part")
	part.Name = "FallbackGround"
	part.Anchored = true
	part.CanCollide = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Size = Vector3.new(span, 4, span)
	part.Position = Vector3.new(0, -2, 0)
	part.Color = Color3.fromRGB(96, 150, 74)
	part.Material = Enum.Material.Grass
	part.Parent = Workspace
	return part
end

function World.setup(map)
	local t0 = os.clock()
	print("[BOOT] World setup started")
	World.ensureLobby()
	local oldFallback = Workspace:FindFirstChild("FallbackGround")
	if oldFallback then
		oldFallback:Destroy()
	end
	local tLight = os.clock()
	local okLight, lightErr = xpcall(setupLighting, debug.traceback)
	if not okLight then
		warn("[BOOT] ERROR in setupLighting: " .. tostring(lightErr))
	else
		print(string.format("[BOOT] setupLighting completed [%.3fs]", os.clock() - tLight))
	end
	-- Не включаем StreamingEnabled из кода: на уровне места оно задано в Blockdoms.rbxlx как false,
	-- чтобы карта, стартовая площадка и города гарантированно были видны при запуске в Roblox Studio.
	local tTerrain = os.clock()
	local terrainOk, fillsOrErr = xpcall(function()
		return buildTerrain(map)
	end, debug.traceback)
	if terrainOk then
		print(string.format("[BOOT] Terrain generation completed (%d×%d, fills=%s) [%.3fs]", map.n, map.n, tostring(fillsOrErr), os.clock() - tTerrain))
	else
		warn("[BOOT] ERROR in buildTerrain: " .. tostring(fillsOrErr))
		local okFb, fbErr = xpcall(function()
			World.createFallbackGround(map)
		end, debug.traceback)
		if okFb then
			warn("[BOOT] FallbackGround created to prevent players from falling into void")
		else
			warn("[BOOT] ERROR in createFallbackGround: " .. tostring(fbErr))
		end
	end
	local tTrees = os.clock()
	local okTrees, treesErr = xpcall(function()
		local oldDecor = Workspace:FindFirstChild("Decor")
		if oldDecor then
			oldDecor:Destroy()
		end
		buildTrees(map)
	end, debug.traceback)
	if not okTrees then
		warn("[BOOT] ERROR in buildTrees: " .. tostring(treesErr))
	else
		print(string.format("[BOOT] buildTrees completed [%.3fs]", os.clock() - tTrees))
	end
	if terrainOk then
		print("[Blockdoms] Карта построена: " .. map.n .. "×" .. map.n .. ", заливок ландшафта: " .. tostring(fillsOrErr))
	end
	print(string.format("[BOOT] World setup completed [%.3fs]", os.clock() - t0))
	return terrainOk, (not terrainOk) and fillsOrErr or nil
end

return World
