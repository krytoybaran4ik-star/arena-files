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
	Lighting.ClockTime = 14.5
	Lighting.GeographicLatitude = 35
	Lighting.Brightness = 2.2
	Lighting.Ambient = Color3.fromRGB(120, 120, 130)
	Lighting.OutdoorAmbient = Color3.fromRGB(150, 150, 160)
	Lighting.FogEnd = 2000

	for _, child in ipairs(Lighting:GetChildren()) do
		if child:IsA("Atmosphere") or child:IsA("BloomEffect") or child:IsA("SunRaysEffect") or child:IsA("ColorCorrectionEffect") then
			child:Destroy()
		end
	end
	local atm = Instance.new("Atmosphere")
	atm.Density = 0.32
	atm.Offset = 0.25
	atm.Color = Color3.fromRGB(199, 220, 255)
	atm.Decay = Color3.fromRGB(106, 150, 200)
	atm.Glare = 0.15
	atm.Haze = 1.4
	atm.Parent = Lighting

	local bloom = Instance.new("BloomEffect")
	bloom.Intensity = 0.25
	bloom.Size = 18
	bloom.Threshold = 0.92
	bloom.Parent = Lighting

	local rays = Instance.new("SunRaysEffect")
	rays.Intensity = 0.06
	rays.Spread = 0.6
	rays.Parent = Lighting

	local cc = Instance.new("ColorCorrectionEffect")
	cc.Saturation = 0.12
	cc.Contrast = 0.06
	cc.TintColor = Color3.fromRGB(255, 246, 232)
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

local function buildTrees(map)
	local folder = Instance.new("Folder")
	folder.Name = "Decor"
	folder.Parent = Workspace
	local n, count = map.n, 0
	local tile, off = map.tile, map.n * map.tile / 2
	for j = 1, n do
		for i = 1, n do
			local k = (j - 1) * n + i
			if count < TREE_CAP and map.tiles[k] == MapData.FOREST and math.random() < 0.18 then
				local x = (i - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.5
				local z = (j - 0.5) * tile - off + (math.random() - 0.5) * tile * 0.5
				local s = 0.8 + math.random() * 0.6
				local trunk = Instance.new("Part")
				trunk.Anchored = true
				trunk.CanCollide = false
				trunk.CastShadow = false
				trunk.Size = Vector3.new(1, 5 * s, 1)
				trunk.Position = Vector3.new(x, 2.5 * s, z)
				trunk.Color = Color3.fromRGB(110, 75, 40)
				trunk.Material = Enum.Material.Wood
				trunk.Parent = folder
				local crown = Instance.new("Part")
				crown.Shape = Enum.PartType.Ball
				crown.Anchored = true
				crown.CanCollide = false
				crown.CastShadow = false
				crown.Size = Vector3.new(5 * s, 5 * s, 5 * s)
				crown.Position = Vector3.new(x, 6.5 * s, z)
				crown.Color = Color3.fromRGB(70 + math.random(0, 30), 150 + math.random(0, 40), 60)
				crown.Material = Enum.Material.Grass
				crown.Parent = folder
				count = count + 1
				if count % 40 == 0 then
					task.wait()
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
