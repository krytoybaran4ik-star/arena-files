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

-- Стартовая площадка высоко над картой: игрок появляется здесь, затем переносится в свой город
local function spawnLobby()
	local pad = Instance.new("SpawnLocation")
	pad.Name = "Lobby"
	pad.Anchored = true
	pad.Neutral = true
	pad.Size = Vector3.new(40, 2, 40)
	pad.Position = Vector3.new(0, 260, 0)
	pad.Transparency = 1
	pad.CanCollide = true
	pad.Duration = 0
	pad.Parent = Workspace
end

function World.setup(map)
	setupLighting()
	spawnLobby()
	-- потоковая передача мира: клиент грузит только видимую часть карты (важно для слабых устройств)
	pcall(function()
		Workspace.StreamingEnabled = true
		Workspace.StreamingMinRadius = 512
		Workspace.StreamingTargetRadius = 1024
	end)
	local fills = buildTerrain(map)
	buildTrees(map)
	print("[Blockdoms] Карта построена: " .. map.n .. "×" .. map.n .. ", заливок ландшафта: " .. fills)
end

return World
