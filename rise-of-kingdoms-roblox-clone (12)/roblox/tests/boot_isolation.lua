--[[
	Blockdoms 6.3.5 — тест независимости запуска мира от Social.init / MessagingService.
	Выполняет НАСТОЯЩИЕ Main.server.luau, World.luau, Social.luau и MapData.luau в реальном
	корутинном планировщике task.spawn / task.wait.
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

local function hasLog(logs, needle)
	for _, s in ipairs(logs) do
		if s:find(needle, 1, true) then
			return true
		end
	end
	return false
end

local function indexOfLog(logs, needle)
	for i, s in ipairs(logs) do
		if s:find(needle, 1, true) then
			return i
		end
	end
	return nil
end

local ROOT = "src/"
local function detectRoot()
	local f = io.open("src/Server/Main.server.luau", "r")
	if f then
		f:close()
		return "src/"
	end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
ROOT = detectRoot()

local function readFile(path)
	local f = assert(io.open(path, "r"), "cannot open " .. path)
	local s = f:read("*a")
	f:close()
	return s
end

-- Минимальные типы Roblox
local function makeVec3(x, y, z)
	return { X = x or 0, Y = y or 0, Z = z or 0 }
end
local function makeCF(x, y, z)
	return { Position = makeVec3(x, y, z) }
end
local function makeColor3(r, g, b)
	return { R = r or 0, G = g or 0, B = b or 0 }
end
local function makeEnum()
	return setmetatable({}, {
		__index = function(_, group)
			return setmetatable({}, {
				__index = function(_, item)
					return group .. "." .. item
				end,
			})
		end,
	})
end
local function makeSignal()
	local conns = {}
	return {
		_conns = conns,
		Connect = function(_, fn)
			table.insert(conns, fn)
			return { Disconnect = function() end }
		end,
		Fire = function(_, ...)
			for _, fn in ipairs(conns) do
				fn(...)
			end
		end,
	}
end
local function makeInstance(className, name)
	local children = {}
	local inst
	inst = {
		ClassName = className,
		Name = name or className,
		_children = children,
		IsA = function(self, cls)
			return self.ClassName == cls or (cls == "BasePart" and (self.ClassName == "Part" or self.ClassName == "SpawnLocation"))
		end,
		FindFirstChild = function(_, childName)
			for _, c in ipairs(children) do
				if c.Name == childName then
					return c
				end
			end
			return nil
		end,
		WaitForChild = function(self, childName)
			return self:FindFirstChild(childName)
		end,
		GetChildren = function()
			return children
		end,
		Destroy = function(self)
			if self._parent then
				local pc = self._parent._children
				for i = #pc, 1, -1 do
					if pc[i] == self then
						table.remove(pc, i)
					end
				end
			end
		end,
	}
	if className == "RemoteEvent" then
		inst.OnServerEvent = makeSignal()
		inst.FireClient = function() end
		inst.FireAllClients = function() end
	end
	return setmetatable(inst, {
		__newindex = function(self, k, v)
			if k == "Parent" then
				local old = rawget(self, "_parent")
				if old then
					local oc = old._children
					for i = #oc, 1, -1 do
						if oc[i] == self then
							table.remove(oc, i)
						end
					end
				end
				rawset(self, "_parent", v)
				if v and v._children then
					table.insert(v._children, self)
				end
			else
				rawset(self, k, v)
			end
		end,
		__index = function(self, k)
			if k == "Parent" then
				return rawget(self, "_parent")
			end
			return nil
		end,
	})
end

-- Собирает изолированное окружение с корутинным task.spawn и заданным поведением MessagingService / Terrain / Social
local function runBootScenario(opts)
	opts = opts or {}
	local prints, warns = {}, {}
	local order = {}
	local suspended = {}
	local spawnedCount = 0
	local yieldCount = 0
	local bindToCloseFn = nil

	local function rec(tag)
		table.insert(order, tag)
	end

	-- Настоящий task.spawn: выполняет до первого coroutine.yield() синхронно (как в Roblox Luau!)
	local taskLib = {
		spawn = function(fn, ...)
			spawnedCount = spawnedCount + 1
			local co = coroutine.create(fn)
			local ok, tag = coroutine.resume(co, ...)
			if not ok then
				table.insert(warns, "[TASK ERROR] " .. tostring(tag))
			elseif coroutine.status(co) == "suspended" then
				yieldCount = yieldCount + 1
				table.insert(suspended, { co = co, tag = tag })
			end
			return co
		end,
		wait = function()
			return coroutine.yield("WAIT")
		end,
	}

	local terrainStats = { clears = 0, fills = 0 }
	local workspace = makeInstance("Workspace", "Workspace")
	local terrain = makeInstance("Terrain", "Terrain")
	terrain.Clear = function()
		terrainStats.clears = terrainStats.clears + 1
		if opts.terrainError then
			error(opts.terrainError)
		end
	end
	terrain.FillBlock = function()
		terrainStats.fills = terrainStats.fills + 1
	end
	terrain.Parent = workspace
	workspace.Terrain = terrain

	local lighting = makeInstance("Lighting", "Lighting")
	local rs = makeInstance("ReplicatedStorage", "ReplicatedStorage")
	local sharedFolder = makeInstance("Folder", "Shared")
	sharedFolder.Parent = rs
	local serverFolder = makeInstance("Folder", "Server")

	local players = makeInstance("Players", "Players")
	players.PlayerAdded = makeSignal()
	players.PlayerRemoving = makeSignal()
	players.GetPlayers = function()
		return {}
	end

	local mps = makeInstance("MarketplaceService", "MarketplaceService")
	mps.PromptGamePassPurchaseFinished = makeSignal()

	local runService = {
		IsStudio = function()
			return true
		end,
	}

	local messagingService = nil
	if opts.messagingMode ~= "nil" then
		messagingService = {
			SubscribeAsync = function(_, topic, cb)
				rec("SubscribeAsync:" .. tostring(topic))
				if opts.messagingMode == "hang" then
					coroutine.yield("HANG_SUBSCRIBE")
					return { Disconnect = function() end }
				elseif opts.messagingMode == "error" then
					error("HTTP 503: MessagingService unavailable")
				end
				return { Disconnect = function() end }
			end,
			PublishAsync = function() end,
		}
	end

	local dataStoreService = {
		GetDataStore = function()
			return {
				GetAsync = function() return nil end,
				SetAsync = function() end,
				UpdateAsync = function(_, _, fn) return fn(nil) end,
			}
		end,
		GetOrderedDataStore = function()
			return {
				GetSortedAsync = function()
					return { GetCurrentPage = function() return {} end }
				end,
				SetAsync = function() end,
			}
		end,
	}

	local services = {
		Players = players,
		ReplicatedStorage = rs,
		Workspace = workspace,
		Lighting = lighting,
		MarketplaceService = mps,
		RunService = runService,
		DataStoreService = dataStoreService,
		HttpService = { GenerateGUID = function() return "guid-1" end },
		MessagingService = messagingService,
	}

	local env
	env = setmetatable({
		print = function(...)
			local parts = {}
			for i = 1, select("#", ...) do
				parts[i] = tostring(select(i, ...))
			end
			table.insert(prints, table.concat(parts, "\t"))
		end,
		warn = function(...)
			local parts = {}
			for i = 1, select("#", ...) do
				parts[i] = tostring(select(i, ...))
			end
			table.insert(warns, table.concat(parts, "\t"))
		end,
		Vector3 = { new = makeVec3 },
		CFrame = { new = makeCF },
		Color3 = { fromRGB = makeColor3 },
		Enum = makeEnum(),
		Random = {
			new = function(seed)
				local s = seed or 1
				return {
					NextInteger = function(_, a, b)
						s = (s * 1103515245 + 12345) % 2147483648
						return a + (s % (b - a + 1))
					end,
					NextNumber = function(_, a, b)
						s = (s * 1103515245 + 12345) % 2147483648
						local u = s / 2147483648
						if a and b then
							return a + u * (b - a)
						end
						return u
					end,
				}
			end,
		},
		Instance = {
			new = function(cls)
				return makeInstance(cls, cls)
			end,
		},
		task = taskLib,
		game = {
			GetService = function(_, name)
				if name == "MessagingService" and opts.messagingMode == "nil" then
					error("MessagingService unavailable")
				end
				return services[name] or makeInstance(name, name)
			end,
			BindToClose = function(_, fn)
				bindToCloseFn = fn
			end,
		},
		workspace = workspace,
		script = nil,
		debug = debug,
		os = os,
		math = math,
		table = table,
		string = string,
		pairs = pairs,
		ipairs = ipairs,
		next = next,
		type = type,
		tostring = tostring,
		tonumber = tonumber,
		pcall = pcall,
		xpcall = xpcall,
		error = error,
		assert = assert,
		select = select,
		unpack = table.unpack,
		setmetatable = setmetatable,
		getmetatable = getmetatable,
		rawget = rawget,
		rawset = rawset,
		tick = os.clock,
	}, { __index = _G })

	local moduleCache = {}
	local moduleLoaders = {}

	local function registerModule(folder, name, loader)
		local mod = makeInstance("ModuleScript", name)
		mod.Parent = folder
		moduleLoaders[mod] = loader
		return mod
	end

	local function loadRealModule(folder, name, relPath)
		return registerModule(folder, name, function(selfMod)
			local src = readFile(ROOT .. relPath)
			local modEnv = setmetatable({ script = selfMod }, { __index = env })
			local fn, err = load(src, "@" .. relPath, "t", modEnv)
			assert(fn, "compile error in " .. relPath .. ": " .. tostring(err))
			return fn()
		end)
	end

	env.require = function(mod)
		if moduleCache[mod] ~= nil then
			return moduleCache[mod]
		end
		local loader = moduleLoaders[mod]
		assert(loader, "unregistered module: " .. tostring(mod and mod.Name))
		local res = loader(mod)
		moduleCache[mod] = res
		return res
	end

	-- Shared: реальные модули
	loadRealModule(sharedFolder, "Config", "Shared/Config.luau")
	loadRealModule(sharedFolder, "Util", "Shared/Util.luau")
	loadRealModule(sharedFolder, "Tarveld30Layout", "Shared/Tarveld30Layout.luau")
	loadRealModule(sharedFolder, "MapData", "Shared/MapData.luau")
	loadRealModule(sharedFolder, "City", "Shared/City.luau")
	loadRealModule(sharedFolder, "Battle", "Shared/Battle.luau")

	-- Server: реальные World, Social или обёртки для проверки порядка/ошибок
	local realWorldMod = loadRealModule(serverFolder, "World", "Server/World.luau")
	local realSocialMod = loadRealModule(serverFolder, "Social", "Server/Social.luau")
	local sessionObj = {
		ready = false,
		pending = {},
		pendingLockRelease = {},
		init = function()
			rec("Session.init")
		end,
		online = function()
			return {}
		end,
		get = function()
			return nil
		end,
		rtOf = function()
			return nil
		end,
		join = function() end,
		leave = function() end,
		notify = function() end,
		announce = function() end,
		saveAll = function() end,
		retryPending = function() end,
		playerOf = function()
			return nil
		end,
		credit = function()
			return false
		end,
	}
	local calls = { ensureLobby = 0, worldSetup = 0, matchInit = 0, commandsInit = 0, monInit = 0, socialInit = 0 }

	-- Перехват вызовов без замены реальной реализации World.luau
	if opts.useRealWorld then
		local origLoader = moduleLoaders[realWorldMod]
		moduleLoaders[realWorldMod] = function(selfMod)
			local W = origLoader(selfMod)
			local origEnsure = W.ensureLobby
			local origSetup = W.setup
			W.ensureLobby = function(...)
				calls.ensureLobby = calls.ensureLobby + 1
				rec("World.ensureLobby")
				return origEnsure(...)
			end
			W.setup = function(...)
				calls.worldSetup = calls.worldSetup + 1
				rec("World.setup")
				return origSetup(...)
			end
			return W
		end
	else
		moduleLoaders[realWorldMod] = function()
			return {
				ensureLobby = function()
					calls.ensureLobby = calls.ensureLobby + 1
					rec("World.ensureLobby")
				end,
				setup = function(map)
					calls.worldSetup = calls.worldSetup + 1
					rec("World.setup")
					table.insert(prints, "[BOOT] World setup started")
					table.insert(prints, "[BOOT] Terrain generation completed (" .. map.n .. "×" .. map.n .. ")")
					return true
				end,
			}
		end
	end

	-- Перехват Social.init (либо реальный Social.luau, либо прямой throw)
	if opts.socialDirectThrow then
		moduleLoaders[realSocialMod] = function()
			return {
				pendingCredits = {},
				pendingCreditRem = {},
				pendingPayouts = {},
				pendingPayoutJournal = {},
				init = function()
					calls.socialInit = calls.socialInit + 1
					rec("Social.init")
					error("uncaught Social.init crash")
				end,
				flushPending = function() end,
				loadFor = function() end,
				drainCredits = function() end,
				offline = function() end,
			}
		end
	else
		local origSocialLoader = moduleLoaders[realSocialMod]
		moduleLoaders[realSocialMod] = function(selfMod)
			local S = origSocialLoader(selfMod)
			local origInit = S.init
			S.init = function(...)
				calls.socialInit = calls.socialInit + 1
				rec("Social.init")
				return origInit(...)
			end
			return S
		end
	end

	registerModule(serverFolder, "Session", function()
		return sessionObj
	end)
	registerModule(serverFolder, "Progress", function()
		return {}
	end)
	registerModule(serverFolder, "Store", function()
		return {}
	end)
	registerModule(serverFolder, "Match", function()
		return {
			init = function()
				calls.matchInit = calls.matchInit + 1
				rec("Match.init")
			end,
			tick = function() end,
			onLeave = function() end,
			drainFx = function()
				return {}
			end,
		}
	end)
	registerModule(serverFolder, "Snapshot", function()
		return {
			world = function()
				return { cities = {}, fort = true }
			end,
			me = function()
				return {}
			end,
			moves = function()
				return {}
			end,
		}
	end)
	registerModule(serverFolder, "Commands", function()
		return {
			init = function()
				calls.commandsInit = calls.commandsInit + 1
				rec("Commands.init")
			end,
			onLeave = function() end,
		}
	end)
	registerModule(serverFolder, "Monetization", function()
		return {
			checkVip = function()
				return false
			end,
			init = function()
				calls.monInit = calls.monInit + 1
				rec("Monetization.init")
			end,
		}
	end)

	local mainScript = makeInstance("Script", "Main")
	mainScript.Parent = serverFolder
	env.script = mainScript

	local mainSrc = readFile(ROOT .. "Server/Main.server.luau")
	local mainFn, err = load(mainSrc, "@Server/Main.server.luau", "t", env)
	assert(mainFn, "compile error in Main.server.luau: " .. tostring(err))

	-- Запускаем сам Main.server.luau в корутине, чтобы убедиться, что он НЕ зависает
	local mainCo = coroutine.create(mainFn)
	local okMain, mainErr = coroutine.resume(mainCo)
	-- Если World.setup вызывает task.wait() в цикле заливки Terrain, докручиваем ТОЛЬКО wait-шаги,
	-- но НИКОГДА не возобновляем HANG_SUBSCRIBE!
	local safety = 0
	while okMain and coroutine.status(mainCo) == "suspended" and mainErr == "WAIT" do
		safety = safety + 1
		if safety > 200 then
			break
		end
		okMain, mainErr = coroutine.resume(mainCo, 0.016)
	end

	return {
		okMain = okMain,
		mainErr = mainErr,
		mainStatus = coroutine.status(mainCo),
		prints = prints,
		warns = warns,
		order = order,
		suspended = suspended,
		spawnedCount = spawnedCount,
		calls = calls,
		session = sessionObj,
		workspace = workspace,
		terrainStats = terrainStats,
		bindToCloseFn = bindToCloseFn,
	}
end

print("== Blockdoms 6.3.5: изоляция Social.init / MessagingService")

-- Сценарий 1: РЕАЛЬНЫЙ Social.luau + зависающий SubscribeAsync (coroutine.yield)
do
	local r = runBootScenario({ messagingMode = "hang", useRealWorld = true })
	check("1. Main.server.luau завершается (dead), не висит на SubscribeAsync", r.okMain and r.mainStatus == "dead", "status=" .. tostring(r.mainStatus) .. " err=" .. tostring(r.mainErr))
	local hung = false
	for _, s in ipairs(r.suspended) do
		if s.tag == "HANG_SUBSCRIBE" then
			hung = true
		end
	end
	check("1. Фоновая задача SubscribeAsync действительно зависла", hung)
	check("1. World.setup вызван независимо от зависания Social.init", r.calls.worldSetup == 1, "calls=" .. r.calls.worldSetup)
	check("1. Match.init вызван независимо от зависания Social.init", r.calls.matchInit == 1, "calls=" .. r.calls.matchInit)
	check("1. Session.ready == true", r.session.ready == true)
	check("1. Terrain построен полностью без FallbackGround", r.terrainStats.clears == 1 and r.terrainStats.fills > 1500 and r.workspace:FindFirstChild("FallbackGround") == nil, "fills=" .. r.terrainStats.fills)
	local lobby = r.workspace:FindFirstChild("Lobby")
	check("1. Стартовая площадка Lobby твёрдая и включена", lobby ~= nil and lobby.Anchored and lobby.CanCollide and lobby.Enabled and lobby.Neutral)
	local idxWorld = indexOfLog(r.prints, "[BOOT] World setup started")
	local idxTerr = indexOfLog(r.prints, "[BOOT] Terrain generation completed")
	local idxMatch = indexOfLog(r.prints, "[BOOT] Match initialized")
	local idxSched = indexOfLog(r.prints, "[BOOT] Social initialization scheduled")
	local idxSocStart = indexOfLog(r.prints, "[BOOT] Social.init started")
	local idxReady = indexOfLog(r.prints, "[BOOT] Server ready")
	check("1. Все обязательные [BOOT] сообщения есть при зависшем SubscribeAsync", idxWorld and idxTerr and idxMatch and idxSched and idxSocStart and idxReady)
	check("1. Порядок: World -> Terrain -> Match -> Social scheduled -> Server ready", idxWorld and idxTerr and idxMatch and idxSched and idxReady and idxWorld < idxTerr and idxTerr < idxMatch and idxMatch < idxSched and idxSched < idxReady)
	check("1. Social.init completed НЕ напечатан, пока SubscribeAsync висит", not hasLog(r.prints, "[BOOT] Social.init completed"))
	check("1. Игровые циклы запущены (tick/snapshot/moves/fx/save + Social)", r.spawnedCount >= 6, "spawned=" .. r.spawnedCount)

	-- Дополнительно: если позже SubscribeAsync всё-таки завершается — появляется Social.init completed
	for _, s in ipairs(r.suspended) do
		if s.tag == "HANG_SUBSCRIBE" then
			local okRes = coroutine.resume(s.co)
			check("1. После отвисания SubscribeAsync фоновая задача корректно завершается", okRes and hasLog(r.prints, "[BOOT] Social.init completed"))
		end
	end
end

-- Сценарий 2: РЕАЛЬНЫЙ Social.luau + ошибка SubscribeAsync (HTTP 503)
do
	local r = runBootScenario({ messagingMode = "error", useRealWorld = false })
	check("2. Ошибка SubscribeAsync не останавливает сервер", r.okMain and r.mainStatus == "dead")
	check("2. World.setup и Match.init выполнены", r.calls.worldSetup == 1 and r.calls.matchInit == 1)
	check("2. Session.ready == true", r.session.ready == true)
	check("2. В Output есть [BOOT] Server ready", hasLog(r.prints, "[BOOT] Server ready"))
	check("2. В Output есть [BOOT] WARNING: Social.init failed", hasLog(r.warns, "[BOOT] WARNING: Social.init failed:") and hasLog(r.warns, "503"))
end

-- Сценарий 3: MessagingService отсутствует (nil)
do
	local r = runBootScenario({ messagingMode = "nil", useRealWorld = false })
	check("3. Отсутствие MessagingService не останавливает сервер", r.okMain and r.mainStatus == "dead" and r.session.ready == true)
	check("3. World.setup, Match.init и [BOOT] Server ready выполнены", r.calls.worldSetup == 1 and r.calls.matchInit == 1 and hasLog(r.prints, "[BOOT] Server ready"))
	check("3. Записан WARNING о недоступности MessagingService", hasLog(r.warns, "[BOOT] WARNING: Social.init failed:") and hasLog(r.warns, "unavailable"))
end

-- Сценарий 4: Неперехваченное исключение прямо из Social.init
do
	local r = runBootScenario({ socialDirectThrow = true, useRealWorld = false })
	check("4. Прямое исключение Social.init не роняет сервер", r.okMain and r.mainStatus == "dead" and r.session.ready == true)
	check("4. World.setup, Match.init и [BOOT] Server ready выполнены", r.calls.worldSetup == 1 and r.calls.matchInit == 1 and hasLog(r.prints, "[BOOT] Server ready"))
	check("4. WARNING содержит причину сбоя Social.init", hasLog(r.warns, "[BOOT] WARNING: Social.init failed:") and hasLog(r.warns, "uncaught Social.init crash"))
end

-- Сценарий 5: Одновременно зависающий SubscribeAsync И сбой Terrain:Clear
do
	local r = runBootScenario({ messagingMode = "hang", useRealWorld = true, terrainError = "Simulated Terrain failure" })
	check("5. Сервер завершает старт даже при двойном сбое", r.okMain and r.mainStatus == "dead" and r.session.ready == true)
	check("5. Ошибка Terrain выведена явно (не скрыта)", hasLog(r.warns, "[BOOT] ERROR in buildTerrain:") and hasLog(r.warns, "Simulated Terrain failure"))
	local fb = r.workspace:FindFirstChild("FallbackGround")
	check("5. Создана резервная платформа FallbackGround 1536×4×1536", fb ~= nil and fb.Anchored and fb.CanCollide and fb.Size.X == 1536 and fb.Size.Y == 4 and fb.Size.Z == 1536)
	check("5. Match.init выполнен и [BOOT] Server ready напечатан", r.calls.matchInit == 1 and hasLog(r.prints, "[BOOT] Server ready"))
end

print(string.format("\nИТОГ boot_isolation: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("boot_isolation failed: " .. failCount)
end
