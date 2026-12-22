--[[
	Blockdoms 6.4.0 — нагрузочный тест сервера для 1 / 8 / 15 / 30 игроков.
	Проверяет:
	• Карта 192×8 (30 слотов), Match.init масштабирует мир (18 лагерей, 42 жилы, 8 крепостей, 16 регионов).
	• Время Match.tick (dt=0.25с × 20 тиков = 5с игрового времени) на 1, 8, 15 и 30 активных игроках.
	• Отсутствие ошибок, корректные размеры снимков Snapshot.world и Snapshot.moves.
	• Симметрия таблицы контрпиков (Пехота > Кавалерия > Лучники > Пехота).
	• Отсутствие поддельных rbxassetid:// в Config.Sounds и Config.Music.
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
	if f then f:close() return "src/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
local SRC = detectRoot()

local function readSrc(rel)
	local f = assert(io.open(SRC .. rel, "r"))
	local s = f:read("*a")
	f:close()
	return s
end

-- Минимальные заглушки Roblox API для запуска реальных серверных модулей
local function makeRng(seed)
	local s = seed or 7919
	local function next01()
		s = (s * 1103515245 + 12345) % 2147483648
		return s / 2147483648
	end
	return {
		NextNumber = function(_, a, b)
			local u = next01()
			if a and b then return a + (b - a) * u end
			return u
		end,
		NextInteger = function(_, a, b)
			return a + math.floor(next01() * (b - a + 1))
		end,
	}
end

local function makeEnv()
	local mods = {}
	local childNode
	local function makeNode(name, map)
		local n = { Name = name, _c = map or {} }
		function n:WaitForChild(k)
			return self._c[k] or makeNode(k)
		end
		function n:FindFirstChild(k)
			return self._c[k]
		end
		return n
	end

	local sharedFolder = makeNode("Shared")
	local serverFolder = makeNode("Server")
	for _, m in ipairs({ "Config", "Util", "Tarveld30Layout", "MapData", "City", "Battle", "PartBudget" }) do
		local node = { Name = m, Parent = sharedFolder }
		sharedFolder._c[m] = node
		sharedFolder[m] = node
	end
	for _, m in ipairs({ "Store", "Social", "Territory", "AllianceTerritory", "Altars", "FieldBattles", "Gates", "Progress", "Session", "Match", "Snapshot" }) do
		local node = { Name = m, Parent = serverFolder }
		serverFolder._c[m] = node
		serverFolder[m] = node
	end

	local game = {
		GetService = function(_, svc)
			if svc == "ReplicatedStorage" then
				return makeNode("RS", { Shared = sharedFolder })
			elseif svc == "ServerScriptService" then
				return makeNode("SSS", { Server = serverFolder })
			elseif svc == "Players" then
				return {
					GetPlayers = function() return {} end,
					GetPlayerByUserId = function() return nil end,
				}
			elseif svc == "HttpService" then
				return {
					GenerateGUID = function() return "guid" end,
					JSONEncode = function() return "{}" end,
					JSONDecode = function() return {} end,
				}
			elseif svc == "RunService" then
				return { IsStudio = function() return true end }
			end
			return makeNode(svc)
		end,
		JobId = "load30-sim",
	}

	local env = setmetatable({}, { __index = _G })
	env.game = game
	env.warn = function() end
	env.task = { wait = function() end, spawn = function(f, ...) f(...) end, delay = function() end }
	env.Random = { new = makeRng }
	env.math = setmetatable({
		clamp = function(x, a, b)
			if x < a then return a end
			if x > b then return b end
			return x
		end,
	}, { __index = math })
	env.Vector3 = { new = function(x, y, z) return { X = x or 0, Y = y or 0, Z = z or 0 } end }
	env.CFrame = { new = function(...) return { ... } end }
	env.Color3 = { fromRGB = function(r, g, b) return { R = r, G = g, B = b } end }

	local storeMock = {
		load = function() return nil, "new" end,
		save = function() return true, "ok" end,
		setScore = function() return true end,
		releaseLock = function() return true, "ok" end,
		isStudioOffline = function() return true end,
	}
	local function loadMod(folder, rel, node)
		if mods[node] then return mods[node] end
		local src = readSrc(rel)
		local modEnv = setmetatable({ script = node }, { __index = env })
		modEnv.require = function(target)
			if target.Parent == sharedFolder then
				return loadMod("Shared", "Shared/" .. target.Name .. ".luau", target)
			elseif target.Parent == serverFolder then
				if target.Name == "Store" then
					return storeMock
				elseif target.Name == "Social" then
					return {
						init = function() return true end,
						info = function() return nil end,
						allyOf = function() return 0 end,
						sameAlly = function() return false end,
						worldWars = function() return {} end,
						tick = function() end,
						onBattle = function() end,
						onCityLoot = function() end,
						bonusFor = function() return 1 end,
						flushPending = function() end,
						pendingCount = function() return 0 end,
					}
				end
				return loadMod("Server", "Server/" .. target.Name .. ".luau", target)
			end
			error("unknown require: " .. tostring(target.Name))
		end
		local fn = assert(load(src, "@" .. rel, "t", modEnv))
		local res = fn()
		mods[node] = res
		return res
	end

	return {
		Config = loadMod("Shared", "Shared/Config.luau", sharedFolder._c.Config),
		MapData = loadMod("Shared", "Shared/MapData.luau", sharedFolder._c.MapData),
		Territory = loadMod("Server", "Server/Territory.luau", serverFolder._c.Territory),
		Session = loadMod("Server", "Server/Session.luau", serverFolder._c.Session),
		Match = loadMod("Server", "Server/Match.luau", serverFolder._c.Match),
		Snapshot = loadMod("Server", "Server/Snapshot.luau", serverFolder._c.Snapshot),
		game = game,
		setStoreOffline = function() end,
	}
end

print("== Blockdoms 6.4.0: нагрузка 1 / 8 / 15 / 30 игроков и проверки безопасности")

local env = makeEnv()
local Config, MapData, Territory, Session, Match, Snapshot = env.Config, env.MapData, env.Territory, env.Session, env.Match, env.Snapshot

-- 1. Проверка звуков (никаких поддельных rbxassetid://)
local badSounds = 0
for k, s in pairs(Config.Sounds) do
	if type(s.id) ~= "string" or s.id:find("rbxassetid://") or not s.id:find("rbxasset://sounds/") then
		badSounds = badSounds + 1
	end
end
if Config.Music.id:find("rbxassetid://") then badSounds = badSounds + 1 end
check("1. Все звуки и музыка используют встроенные rbxasset:// (0 фейковых ID)", badSounds == 0, "плохих=" .. badSounds)

-- 2. Симметрия треугольника контрпиков
local C = Config.Counter
check("2. Треугольник контрпиков симметричен (П>К>Л>П = 1.5 vs 0.85)",
	C.inf.cav == 1.5 and C.cav.inf == 0.85
	and C.cav.arc == 1.5 and C.arc.cav == 0.85
	and C.arc.inf == 1.5 and C.inf.arc == 0.85)

-- 3. Масштабирование карты 192×8 на 30 игроков
local map = MapData.generate(7919, Config.MapSize, Config.Tile, Config.MaxPlayers)
Session.init(map)
Match.init(map, makeRng(7919))
check("3. Session.plots == 30 слотов", #Session.plots == 30, tostring(#Session.plots))
check("3. Регионов 4×4 == 16", #Territory.list() == 16, tostring(#Territory.list()))
check("3. Лагерей масштабировано (>= 18 + крепости)", #Match.S.camps >= 24, tostring(#Match.S.camps))
check("3. Ресурсных жил масштабировано (72 = 18×4)", #Match.S.nodes == 72, tostring(#Match.S.nodes))
check("3. Особых точек альянсов == 8", #Match.AllianceTerritory.allyNodes == 8, tostring(#Match.AllianceTerritory.allyNodes))
check("3. Стратегических алтарей == 4", #Match.Altars.list == 4, tostring(#Match.Altars.list))

-- 4. Прогоны нагрузки на 1 / 8 / 15 / 30 игроков (подключаем игроков по очереди)
local joined = 0
for _, targetN in ipairs({ 1, 8, 15, 30 }) do
	if targetN == 1 then
		Session.init(map, { Notify = { FireClient = function() end, FireAllClients = function() end } })
		Session.ready = true
	end
	while joined < targetN do
		joined = joined + 1
		local uid = 1000 + joined
		local pl = {
			UserId = uid,
			Name = "Player" .. joined,
			DisplayName = "Player" .. joined,
			Parent = env.game,
			Character = nil,
			CharacterAdded = { Connect = function() end },
			Kick = function(_, msg) print("  KICK #" .. joined .. ": " .. tostring(msg)) end,
		}
		Session.join(pl)
	end

	-- Засекаем 20 тиков Match.tick(0.25) + 1 снимок Snapshot.world + 5 снимков Snapshot.moves
	local t0 = os.clock()
	for _ = 1, 20 do
		Match.tick(0.25)
	end
	local w = Snapshot.world()
	local mv
	for _ = 1, 5 do
		mv = Snapshot.moves()
	end
	local elapsedMs = (os.clock() - t0) * 1000
	check(string.format("4. Нагрузка %2d игроков: 20 тиков + снимки OK (< 250мс)", targetN),
		#w.cities == targetN and #w.regions == 16 and elapsedMs < 250,
		string.format("%.1fмс | cities=%d camps=%d nodes=%d regions=%d", elapsedMs, #w.cities, #w.camps, #w.nodes, #w.regions))
end

print(string.format("\nИТОГ load30_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("load30_sim failed: " .. failCount)
end
