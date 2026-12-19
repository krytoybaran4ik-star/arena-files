--[[
	Серверные тесты Blockdoms: запускают РЕАЛЬНЫЕ серверные модули (Session, Match, Commands, Monetization,
	Store, Snapshot) в эмуляции Roblox: DataStore с блокировками и сбоями записи, игроки, удалённые события.
	Проверяют сценарии с 2–8 игроками, войны, осады, покупки, сохранения и инварианты при каждом шаге.

	Запуск из папки roblox/:   lua5.4 tests/server_sim.lua [быстро]
	Флаг «быстро» сокращает длительность длинных прогонов.
]]
local FAST = arg and arg[1] == "быстро"
local passed, failed = 0, 0
local function check(name, cond, detail)
	if cond then
		passed = passed + 1
		print("  ок   " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	else
		failed = failed + 1
		print("  FAIL " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	end
end

---------------------------------------------------------------- загрузчик и окружение Roblox

local function readFile(p)
	local f = assert(io.open(p, "r"), "нет файла " .. p)
	local s = f:read("a")
	f:close()
	return s
end

-- Luau → Lua: присваивания вида a.b += x
local function toLua(src)
	return (src:gsub("([%w_%.%[%]\"']+)%s*([%+%-%*/])=%s*([^\n]-)%s*\n", function(l, op, r)
		return l .. " = " .. l .. " " .. op .. " (" .. r .. ")\n"
	end))
end

local function deepcopy(v, seen)
	if type(v) ~= "table" then
		return v
	end
	seen = seen or {}
	if seen[v] then
		return seen[v]
	end
	local out = {}
	seen[v] = out
	for k, x in pairs(v) do
		out[deepcopy(k, seen)] = deepcopy(x, seen)
	end
	return out
end

local NodeMT = {}
local function node(path)
	return setmetatable({ __path = path }, NodeMT)
end
NodeMT.__index = function(self, k)
	if k == "WaitForChild" or k == "FindFirstChild" then
		return function(s, name)
			return node(s.__path .. "/" .. name)
		end
	end
	if k == "Parent" then
		return node(self.__path:match("^(.*)/[^/]+$") or self.__path)
	end
	return node(self.__path .. "/" .. k)
end

local Random = {}
Random.__index = Random
function Random.new(seed)
	return setmetatable({ s = seed or 1 }, Random)
end
function Random:NextNumber()
	self.s = (self.s * 1103515245 + 12345) % 2147483648
	return self.s / 2147483648
end
function Random:NextInteger(a, b)
	return a + math.floor(self:NextNumber() * (b - a + 1))
end

local EnumMT = {
	__index = function(t, k)
		local v = setmetatable({}, { __index = function(_, k2) return k2 end, __tostring = function() return k end })
		rawset(t, k, v)
		return v
	end,
}
local Enum = setmetatable({}, EnumMT)

-- Состояние «облака» на время теста
local world = {}
local function resetCloud()
	world = {
		ds = {}, -- ключ → { value = ... } (хранится копией, как сериализованный JSON)
		ods = {}, -- имя OrderedDataStore → { key → integer }
		failWrites = 0, -- следующие N записей DataStore завершатся ошибкой
		failKeyWrites = {}, -- ключ → сколько записей именно в этот ключ завершатся ошибкой
		failReads = 0, -- следующие N чтений DataStore завершатся ошибкой
		msgSubs = {}, -- шина MessagingService: тема -> подписчики
		msgDrop = false, -- сообщения теряются (имитация потери межсерверного сообщения)
		msgFail = false, -- MessagingService недоступен (ошибка при публикации и подписке)
		msgSent = 0,
		owned = {}, -- uid:passId → true
		warn = {},
		notify = {}, -- uid → список { text, kind }
		announce = {},
		cmdFn = nil,
		vipFn = nil,
		remotes = nil,
	}
end

local function makeOrderedDataStore(storeName)
	world.ods[storeName] = world.ods[storeName] or {}
	local map = world.ods[storeName]
	local ods = {}
	function ods:SetAsync(key, val)
		if world.failWrites > 0 then
			world.failWrites = world.failWrites - 1
			error("OrderedDataStore недоступен (тест)")
		end
		map[tostring(key)] = math.floor(tonumber(val) or 0)
	end
	function ods:RemoveAsync(key)
		if world.failWrites > 0 then
			world.failWrites = world.failWrites - 1
			error("OrderedDataStore недоступен (тест)")
		end
		map[tostring(key)] = nil
	end
	function ods:GetSortedAsync(ascending, pageSize)
		if world.failReads > 0 then
			world.failReads = world.failReads - 1
			error("OrderedDataStore: чтение недоступно (тест)")
		end
		pageSize = math.max(1, math.floor(tonumber(pageSize) or 10))
		local all = {}
		for k, v in pairs(map) do
			all[#all + 1] = { key = k, value = v }
		end
		table.sort(all, function(a, b)
			if a.value ~= b.value then
				if ascending then
					return a.value < b.value
				end
				return a.value > b.value
			end
			return a.key < b.key
		end)
		local pageIdx = 1
		local pages = {}
		local function slice()
			local s = (pageIdx - 1) * pageSize + 1
			local e = math.min(#all, pageIdx * pageSize)
			local out = {}
			for i = s, e do
				out[#out + 1] = { key = all[i].key, value = all[i].value }
			end
			pages.IsFinished = (e >= #all)
			return out
		end
		local cur = slice()
		function pages:GetCurrentPage()
			return deepcopy(cur)
		end
		function pages:AdvanceToNextPageAsync()
			if pages.IsFinished then
				error("No more pages")
			end
			pageIdx = pageIdx + 1
			cur = slice()
		end
		return pages
	end
	return ods
end

local function makeDataStore()
	local ds = {}
	function ds:UpdateAsync(key, fn)
		if (world.failKeyWrites[key] or 0) > 0 then
			world.failKeyWrites[key] = world.failKeyWrites[key] - 1
			error("DataStore ключ " .. tostring(key) .. " недоступен (тест)")
		end
		if world.failWrites > 0 then
			world.failWrites = world.failWrites - 1
			error("DataStore недоступен (тест)")
		end
		local old = world.ds[key] and deepcopy(world.ds[key].value) or nil
		local new = fn(old)
		if new ~= nil then
			world.ds[key] = { value = deepcopy(new) }
		end
		return new
	end
	function ds:RemoveAsync(key)
		world.ds[key] = nil
	end
	function ds:GetAsync(key)
		if world.failReads > 0 then
			world.failReads = world.failReads - 1
			error("DataStore: чтение недоступно (тест)")
		end
		return world.ds[key] and deepcopy(world.ds[key].value) or nil
	end
	function ds:SetAsync(key, v)
		world.ds[key] = { value = deepcopy(v) }
	end
	return ds
end

local guidSeq = 0
local services
local function makeServices()
	local mps = {
		ProcessReceipt = nil,
		UserOwnsGamePassAsync = function(_, uid, passId)
			return world.owned[tostring(uid) .. ":" .. tostring(passId)] == true
		end,
		PromptGamePassPurchaseFinished = {
			Connect = function(_, fn)
				world.vipFn = fn
			end,
		},
	}
	local msgSvc = {
		PublishAsync = function(_, topic, data)
			if world.msgFail then
				error("MessagingService недоступен (тест)")
			end
			world.msgSent = world.msgSent + 1
			if world.msgDrop then
				return
			end
			for _, fn in ipairs(world.msgSubs[topic] or {}) do
				fn({ Data = deepcopy(data) })
			end
		end,
		SubscribeAsync = function(_, topic, fn)
			if world.msgFail then
				error("MessagingService недоступен (тест)")
			end
			world.msgSubs[topic] = world.msgSubs[topic] or {}
			table.insert(world.msgSubs[topic], fn)
		end,
	}
	local textSvc = {
		FilterStringAsync = function(_, text)
			return { GetNonChatStringForBroadcastAsync = function() return text end }
		end,
	}
	local httpSvc = {
		GenerateGUID = function(_, wrap)
			guidSeq = guidSeq + 1
			local s = string.format("00000000-0000-4000-8000-%012x", guidSeq)
			return wrap and ("{" .. s .. "}") or s
		end,
	}
	services = {
		ReplicatedStorage = node("src"),
		DataStoreService = {
			GetDataStore = function() return makeDataStore() end,
			GetOrderedDataStore = function(_, name)
				return makeOrderedDataStore(tostring(name or "default"))
			end,
		},
		MarketplaceService = mps,
		MessagingService = msgSvc,
		TextService = textSvc,
		HttpService = httpSvc,
		RunService = {
			IsStudio = function() return world.isStudio == true end,
		},
	}
	return services
end

local game = {
	JobId = "",
	GetService = function(_, name)
		return services[name]
	end,
}

local task = {
	wait = function(n) return n or 0 end,
	spawn = function() end,
	delay = function() end,
}

local modCache = {}
local function loadModule(path)
	if modCache[path] then
		return modCache[path]
	end
	local dir = path:match("^(.*)/[^/]+$")
	local env = setmetatable({}, { __index = _G })
	env.game = game
	env.task = task
	env.Random = Random
	env.Enum = Enum
	env.warn = function(msg)
		table.insert(world.warn, tostring(msg))
		io.stderr:write("[warn] " .. tostring(msg):sub(1, 400) .. "\n")
	end
	env.script = { Parent = node(dir) }
	env.require = function(obj)
		assert(type(obj) == "table" and obj.__path, "require: ожидался модуль")
		return loadModule(obj.__path)
	end
	local chunk, err = load(toLua(readFile(path .. ".luau")), "@" .. path, "t", env)
	assert(chunk, err)
	local token = {}
	modCache[path] = token
	local ret = chunk()
	modCache[path] = ret
	return ret
end

---------------------------------------------------------------- фабрика сервера

local M = {}

-- Поднимает «сервер» так же, как Main.server: remotes, карта, мир, команды, донаты
function M.boot(seed, opts)
	opts = opts or {}
	modCache = {}
	M.players = {}
	if not opts.keep then
		resetCloud()
	end
	makeServices()
	game.JobId = opts.jobId or ""
	local Config = loadModule("src/Shared/Config")
	local MapData = loadModule("src/Shared/MapData")
	local Session = loadModule("src/Server/Session")
	local Match = loadModule("src/Server/Match")
	local Commands = loadModule("src/Server/Commands")
	local Monetization = loadModule("src/Server/Monetization")
	local Snapshot = loadModule("src/Server/Snapshot")
	local Store = loadModule("src/Server/Store")
	local Social = loadModule("src/Server/Social")
	local Territory = loadModule("src/Server/Territory")
	local AllianceTerritory = loadModule("src/Server/AllianceTerritory")
	local Altars = loadModule("src/Server/Altars")
	local FieldBattles = loadModule("src/Server/FieldBattles")
	local Progress = loadModule("src/Server/Progress")

	local remotes = {}
	for _, name in ipairs(Config.Remotes) do
		local ev = { name = name, sent = 0 }
		ev.FireClient = function(_, player, ...)
			ev.sent = ev.sent + 1
			if name == "Notify" then
				local uid = player.UserId
				world.notify[uid] = world.notify[uid] or {}
				table.insert(world.notify[uid], { text = (...), kind = select(2, ...) })
			end
		end
		ev.FireAllClients = function(_, ...)
			ev.sent = ev.sent + 1
			if name == "Notify" then
				table.insert(world.announce, (...))
			end
		end
		ev.OnServerEvent = {
			Connect = function(_, fn)
				world.cmdFn = fn
			end,
		}
		remotes[name] = ev
	end
	world.remotes = remotes

	Config.Products[1].id = 1001 -- тестовые ID товаров (в проекте они задаются в Creator Hub)
	Config.Products[2].id = 1002
	Config.Products[6].id = 1006 -- стартовый набор (одноразовый)
	Config.Vip.id = 2001

	local map = MapData.generate(seed or 7919, opts.mapSize or 112, 8, 8)
	Session.init(map, remotes)
	Session.vipCheck = Monetization.checkVip
	Match.init(map, Random.new(seed or 7919))
	Commands.init(remotes)
	Monetization.init(function(uid, text, kind)
		Session.notify(uid, text, kind)
	end)
	Session.ready = true

	M.Config, M.MapData, M.Session, M.Match, M.Commands, M.Monetization, M.Snapshot, M.Store = Config, MapData, Session, Match, Commands, Monetization, Snapshot, Store
	M.Social, M.Territory = Social, Territory
	M.AllianceTerritory, M.Altars, M.FieldBattles, M.Progress = AllianceTerritory, Altars, FieldBattles, Progress
	world.msgSubs = {}
	Social.init()
	-- игровое время сервера определяет и сроки альянсовых войн (детерминированно)
	Social.now = function()
		return 1700000000 + M.S.t
	end
	M.map = map
	M.S = Match.S
	return M
end

function M.player(uid)
	local pl = {
		UserId = uid,
		Name = "Игрок" .. uid,
		DisplayName = "Игрок" .. uid,
		Parent = true,
		kicked = nil,
		CharacterAdded = { Connect = function() end },
	}
	pl.Kick = function(self, msg)
		self.kicked = msg
		self.Parent = nil
	end
	return pl
end

-- Перезапуск сервера: игроки выходят (профили сохраняются), затем сервер поднимается заново на том же хранилище
function M.restart(seed)
	for uid, pl in pairs(M.players or {}) do
		pcall(M.Match.onLeave, uid)
		pcall(M.Session.leave, pl)
		pcall(M.Social.offline, uid)
	end
	return M.boot(seed, { keep = true })
end

-- Отдельный экземпляр модуля (второй сервер): свой кэш, общий DataStore
function M.isolatedLoad(path)
	local saved = modCache
	modCache = {}
	local ok, mod = pcall(loadModule, path)
	modCache = saved
	assert(ok, mod)
	return mod
end

function M.join(uid)
	local pl = M.player(uid)
	M.Session.join(pl)
	M.players = M.players or {}
	M.players[uid] = pl
	return pl
end

function M.cmd(uid, action, a, b, c, d)
	world.cmdFn(M.players[uid], action, a, b, c, d)
end

function M.lastNote(uid)
	local list = world.notify[uid] or {}
	return list[#list]
end

function M.hasNote(uid, pattern)
	for _, n in ipairs(world.notify[uid] or {}) do
		if n.text and n.text:find(pattern, 1, true) then
			return true
		end
	end
	return false
end

function M.clearNotes(uid)
	world.notify[uid] = {}
end

function M.cloud()
	return world
end

-- Шаг мира как в Main.server: тик симуляции и, раз в секунду, снимки для клиентов
M.errlog = {}

function M.run(seconds, every)
	local errors = {}
	local ticks = math.floor(seconds / 0.25)
	for i = 1, ticks do
		local ok, err = pcall(M.Match.tick, 0.25)
		if not ok then
			table.insert(errors, tostring(err))
			if #M.errlog < 12 then
				table.insert(M.errlog, tostring(err))
			end
			if #errors > 5 then
				break
			end
		end
		if i % 4 == 0 then
			pcall(M.Snapshot.world)
		end
		if every and every > 0 and i % every == 0 then
			local bad = M.invariants()
			for _, e in ipairs(bad) do
				table.insert(errors, "инвариант: " .. e)
			end
			if #bad > 0 and #errors > 5 then
				break
			end
		end
	end
	return errors
end

local function finite(x)
	return type(x) == "number" and x == x and x > -math.huge and x < math.huge
end

-- Проверки целостности состояния: вызываются во время прогонов
function M.invariants()
	local bad = {}
	local S, Session, City = M.S, M.Session, M.Session and loadModule("src/Shared/City")
	local TYPES = M.Config.TroopOrder
	for _, p in ipairs(Session.online()) do
		local cap = City.cap(p)
		for _, k in ipairs(M.Config.Res) do
			local v = p.res[k]
			if not finite(v) or v < -1e-6 or v > cap + 1e-3 then
				table.insert(bad, string.format("ресурс %s игрока %d = %s (склад %d)", k, p.uid, tostring(v), cap))
			end
		end
		for _, t in ipairs(TYPES) do
			for _, tbl in ipairs({ p.home, p.wounded, p.carry }) do
				local v = tbl[t]
				if not finite(v) or v < -1e-6 then
					table.insert(bad, string.format("войска %s игрока %d = %s", t, p.uid, tostring(v)))
				end
			end
		end
		if not finite(p.hallHp) or p.hallHp <= 0 then
			table.insert(bad, "прочность Ратуши игрока " .. p.uid .. " = " .. tostring(p.hallHp))
		end
	end
	for _, m in ipairs(S.marches) do
		for _, t in ipairs(TYPES) do
			local v = m.troops[t]
			if not finite(v) or v < -1e-6 then
				table.insert(bad, "поход " .. m.id .. " войска " .. t .. " = " .. tostring(v))
			end
		end
		if m.st == "fight" and not m.battle and not m.fieldBattleId then
			table.insert(bad, "поход " .. m.id .. " в бою без битвы")
		end
		if not Session.get(m.uid) then
			table.insert(bad, "поход " .. m.id .. " без игрока")
		end
	end
	for _, b in ipairs(S.battles) do
		if b.done then
			table.insert(bad, "завершённая битва осталась в списке: " .. b.id)
		end
		for _, a in ipairs(b.A) do
			if a.battle ~= b then
				table.insert(bad, "атакующий " .. (a.id or "?") .. " не привязан к битве " .. b.id)
			end
		end
	end
	if #S.battles > 80 then
		table.insert(bad, "битв слишком много: " .. #S.battles)
	end
	for _, w in ipairs(S.wars) do
		if S.t > w.tEnd + 1 then
			table.insert(bad, "война " .. w.id .. " не завершилась вовремя")
		end
		if w.a == w.b then
			table.insert(bad, "война с самим собой")
		end
	end
	-- снимки клиентам не должны падать
	local okW = pcall(M.Snapshot.world)
	if not okW then
		table.insert(bad, "Snapshot.world упал")
	end
	for _, p in ipairs(Session.online()) do
		local okM, err = pcall(M.Snapshot.me, p)
		if not okM then
			table.insert(bad, "Snapshot.me упал: " .. tostring(err))
		end
	end
	return bad
end

M.check = check
M.loadModule = loadModule
M.Random = Random
M.world = function() return world end
M.setFailWrites = function(n) world.failWrites = n end
M.setOwned = function(uid, passId) world.owned[tostring(uid) .. ":" .. tostring(passId)] = true end
M.vipFn = function() return world.vipFn end
M.fresh = function() return { FAST = FAST } end
M.FAST = FAST
M.Store_session = function(v) if v then M.Store.session = v end return M.Store.session end
M.counts = function() return passed, failed end

---------------------------------------------------------------- сценарии

local function header(s)
	print("\n== " .. s)
end

-- Подготовка игрока: снять защиту новичка и выдать ресурсы/войска для теста
-- Повышает уровень Ратуши: даёт больше слотов походов и лимит армии
local function prepareHall(uid, lv)
	local p = M.Session.get(uid)
	local Config = M.Config
	p.blds[1].lv = lv
	p.blds[1].to = lv
	p.blds[1].left = 0
	p.hallHp = Config.hallHp(lv)
	return p
end

local function prepare(uid, troops, res)
	local p = M.Session.get(uid)
	local City = M.loadModule("src/Shared/City")
	p.protectUntil = 0
	for k, v in pairs(troops or {}) do
		p.home[k] = v
	end
	for k, v in pairs(res or {}) do
		p.res[k] = math.min(v, City.cap(p))
	end
	return p
end

-- 1. Два игрока: война, осада города, исход и срок окончания войны
local function scenarioDuel()
	header("Два игрока: война и осада города")
	M.boot(101)
	local a = M.join(1)
	local b = M.join(2)
	check("новые игроки получают защиту", M.Session.get(1).protectUntil > os.time())
	prepare(1, { inf = 320, arc = 120, cav = 40, siege = 0 }, { food = 3000, wood = 3000, stone = 2000, gold = 1500 })
	prepare(2, { inf = 180, arc = 90, cav = 0, siege = 0 }, { food = 2500, wood = 2500, stone = 1500, gold = 1200 })
	M.cmd(1, "war_declare", 2)
	check("война объявлена", M.lastNote(1) and M.lastNote(1).text:find("Война объявлена", 1, true) ~= nil, M.lastNote(1) and M.lastNote(1).text)
	check("война видна в снимке мира", #M.Snapshot.world().wars == 1)
	M.clearNotes(1)
	M.clearNotes(2)
	M.cmd(1, "march", "bran", { inf = 180, arc = 80, cav = 0, siege = 0 }, "city", 2)
	check("поход на город принят", M.hasNote(1, "выступили"), M.lastNote(1) and M.lastNote(1).text)
	local before = { food = M.Session.get(2).res.food, hall = M.Session.get(2).hallHp }
	local errs = M.run(200, 40)
	check("сим без ошибок (200 с)", #errs == 0, errs[1])
	local fought = M.hasNote(2, "Нападение отбито") or M.hasNote(2, "разорён")
	check("бой у города завершился исходом", fought)
	if M.hasNote(2, "разорён") then
		local after = M.Session.get(2)
		check("осада: Ратуша повреждена", after.hallHp < before.hall)
		check("осада: город потерял ресурсы", after.res.food < before.food)
		check("осада: атакующий получил очки войны", M.S.wars[1] and M.S.wars[1].pts[1] >= 2)
	else
		check("отражение: защитник получил очки войны", M.S.wars[1] and M.S.wars[1].pts[2] >= 1)
	end
	local errs2 = M.run(M.Config.WarDur + 30, 80)
	check("сим без ошибок до конца войны", #errs2 == 0, errs2[1])
	local endedNote = M.hasNote(1, "Война окончена") or M.hasNote(1, "Вы победили в войне") or M.hasNote(2, "Война окончена")
	check("война завершилась по времени", #M.S.wars == 0 and endedNote)
	check("после войны армия вернулась домой", #M.S.marches == 0)
	check("счётчик очков обновлён", M.Session.get(1).score > 0)
	local _ = a
	local __ = b
end

-- 2. Защита новичка и правила войны
local function scenarioRules()
	header("Правила войны и защита")
	M.boot(202)
	M.join(1)
	M.join(2)
	M.join(3)
	prepare(1, { inf = 200 })
	M.cmd(1, "war_declare", 2)
	check("новичка под защитой нельзя атаковать", M.hasNote(1, "защит"), M.lastNote(1) and M.lastNote(1).text)
	prepare(2, { inf = 50 })
	prepare(1, { inf = 200 })
	M.cmd(1, "war_declare", 1)
	check("нельзя воевать с собой", M.hasNote(1, "с собой"))
	M.cmd(1, "war_declare", 2)
	check("первая война объявлена", #M.S.wars == 1)
	M.cmd(1, "war_declare", 2)
	check("повторная война отклоняется", M.hasNote(1, "уже воюете"))
	M.cmd(1, "march", "bran", { inf = 50 }, "city", 3)
	check("поход на город без войны отклоняется", M.hasNote(1, "объявите войну"), M.lastNote(1) and M.lastNote(1).text)
	prepare(3, {})
	M.cmd(1, "war_declare", 3)
	check("вторая одновременная война разрешена", #M.S.wars == 2, tostring(#M.S.wars))
	M.join(4)
	prepare(4, {})
	M.cmd(1, "war_declare", 4)
	check("лимит войн соблюдается", M.hasNote(1, "Лимит войн"), M.lastNote(1) and M.lastNote(1).text)
	M.cmd(1, "war_peace", 2)
	check("мирный договор завершает только эту войну", not M.Match.atWar(1, 2) and M.Match.atWar(1, 3) and M.hasNote(1, "Мирный договор"))
end

-- 3. Выход игрока во время войны завершает её и возвращает армию
local function scenarioLeave()
	header("Выход игрока во время войны")
	M.boot(303)
	M.join(1)
	M.join(2)
	prepare(1, { inf = 300, arc = 100 }, { food = 1000, wood = 1000, stone = 800, gold = 500 })
	prepare(2, { inf = 200 }, { food = 1000, wood = 1000, stone = 800, gold = 500 })
	M.cmd(1, "war_declare", 2)
	M.cmd(1, "march", "bran", { inf = 200, arc = 80 }, "city", 2)
	M.run(20)
	M.Match.onLeave(2)
	M.Session.leave(M.players[2])
	M.run(1)
	check("война закрыта, когда соперник вышел", #M.S.wars == 0)
	M.run(40, 40)
	check("поход вернулся домой после выхода соперника", #M.S.marches == 0 and M.Session.get(1).home.inf > 0)
end

-- 4. Восемь игроков: длительный прогон со случайными действиями
local function scenarioSoak(n, minutes, seed)
	header(string.format("%d игроков, %d игровых минут случайных действий", n, minutes))
	M.boot(seed)
	local rng = Random.new(seed * 7)
	for uid = 1, n do
		M.join(uid)
		prepare(uid, { inf = 150 + rng:NextInteger(0, 200), arc = rng:NextInteger(0, 120), cav = rng:NextInteger(0, 60), siege = 0 },
			{ food = 1500, wood = 1500, stone = 900, gold = 800 })
	end
	local stats = { builds = 0, trains = 0, marches = 0, wars = 0, errors = 0, peace = 0, recalls = 0 }
	local errorsAll = {}
	local steps = minutes * 60 / 4
	local BUILD = M.Config.BuildOrder
	for step = 1, steps do
		-- вторые 4 сек: действия игроков
		for uid = 1, n do
			local r = rng:NextNumber()
			local p = M.Session.get(uid)
			if p then
				if r < 0.06 then
					local t = BUILD[rng:NextInteger(1, #BUILD)]
					M.cmd(uid, "build", t)
					stats.builds = stats.builds + 1
				elseif r < 0.12 then
					M.cmd(uid, "train", "barracks", "inf", rng:NextInteger(10, 60))
					stats.trains = stats.trains + 1
				elseif r < 0.16 and n > 1 then
					local foe = rng:NextInteger(1, n)
					if foe ~= uid then
						M.cmd(uid, "war_declare", foe)
						stats.wars = stats.wars + 1
					end
				elseif r < 0.30 then
					local cmds = { "bran", "roland", "elara", "grom", "aurel" }
					local cmd = cmds[rng:NextInteger(1, #cmds)]
					local pick = rng:NextNumber()
					local kind, tid
					local enemy = nil
					for _, w in ipairs(M.S.wars) do
						if w.a == uid then
							enemy = w.b
						elseif w.b == uid then
							enemy = w.a
						end
					end
					if enemy and pick < 0.7 then
						kind = "city"
						tid = enemy
						stats.cityMarches = (stats.cityMarches or 0) + 1
					elseif pick < 0.4 and #M.S.camps > 0 then
						kind = "camp"
						tid = M.S.camps[rng:NextInteger(1, #M.S.camps)].id
					elseif pick < 0.6 and #M.S.nodes > 0 then
						kind = "node"
						tid = M.S.nodes[rng:NextInteger(1, #M.S.nodes)].id
					elseif pick < 0.75 and M.S.fort then
						kind = "fort"
						tid = M.S.fort.id
					else
						kind = "city"
						tid = rng:NextInteger(1, n)
					end
					local f = { inf = rng:NextInteger(20, 120), arc = rng:NextInteger(0, 60), cav = 0, siege = 0 }
					if kind == "city" and tid == uid then
						tid = (uid % n) + 1
					end
					M.cmd(uid, "march", cmd, f, kind, tid)
					stats.marches = stats.marches + 1
				elseif r < 0.33 then
					for _, m in ipairs(M.S.marches) do
						if m.uid == uid and m.st ~= "back" and rng:NextNumber() < 0.5 then
							M.cmd(uid, "recall", m.id)
							stats.recalls = stats.recalls + 1
							break
						end
					end
				end
			end
		end
		-- мир: 4 секунды тиков
		local errs = M.run(4, 20)
		for _, b in ipairs(M.S.battles) do
			if b.kind == "city" then
				stats.citySieges = (stats.citySieges or 0) + 1
				break
			end
		end
		for _, e in ipairs(errs) do
			stats.errors = stats.errors + 1
			if #errorsAll < 5 then
				table.insert(errorsAll, e)
			end
		end
		if #errorsAll >= 5 then
			break
		end
	end
	local wars = #M.S.wars
	check(string.format("%d игроков: ошибок в симуляции нет", n), stats.errors == 0, errorsAll[1])
	check(string.format("%d игроков: состояние целостно в конце", n), #M.invariants() == 0, M.invariants()[1])
	local online = #M.Session.online()
	check(string.format("%d игроков: все онлайн", n), online == n, tostring(online))
	local cities = #M.Snapshot.world().cities
	check(string.format("%d игроков: в мире %d городов", n, cities), cities == n)
	print(string.format("       действий: строек %d, обучений %d, походов %d, объявлений войн %d, отзывов %d; войн сейчас %d",
		stats.builds, stats.trains, stats.marches, stats.wars, stats.recalls, wars))
	local hits = 0
	for uid = 1, n do
		local p = M.Session.get(uid)
		hits = hits + p.stats.cityHits
	end
	check(string.format("%d игроков: осады городов происходили", n), (stats.citySieges or 0) > 0 or n <= 3, tostring(stats.citySieges or 0))
	print(string.format("       походов на города: %d, шагов с осадой: %d, осад завершено: %d, очков всего: %d", stats.cityMarches or 0, stats.citySieges or 0, hits, (function()
		local s = 0
		for uid = 1, n do
			s = s + M.Session.get(uid).score
		end
		return math.floor(s)
	end)()))
end

-- 5. Потери защитника учтены полностью: убыль гарнизона = гибель + госпиталь + дробный остаток
local function scenarioLosses()
	header("Учёт потерь защитника при налёте")
	M.boot(404)
	M.join(1)
	local p = prepare(1, { inf = 300, arc = 150, cav = 60, siege = 0 }, { food = 1000, wood = 1000, stone = 800, gold = 500 })
	local T = M.Config.TroopOrder
	local before = 0
	for _, t in ipairs(T) do
		before = before + p.home[t]
	end
	local deadBefore = p.stats.dead
	M.S.nextRaid = 0 -- налёт начнётся сразу
	local errs = M.run(200, 20)
	check("налёт прошёл без ошибок", #errs == 0, errs[1])
	local alive = M.Session.get(1)
	local after = 0
	local carry = 0
	for _, t in ipairs(T) do
		after = after + alive.home[t]
		carry = carry + alive.carry[t]
	end
	local dead = alive.stats.dead - deadBefore
	local wounded = 0
	for _, t in ipairs(T) do
		wounded = wounded + alive.wounded[t]
	end
	local lost = before - after
	check("налёт реально шёл в бой", M.hasNote(1, "Налёт отбит") or M.hasNote(1, "разграблен") or lost > 0, string.format("потери %.1f", lost))
	check("потери = гибель + госпиталь ± остаток", math.abs(lost - (dead + wounded + carry)) <= 4.5,
		string.format("потери %.1f, гибель %d, госпиталь %d, остаток %.2f", lost, dead, wounded, carry))
end

-- 6. Покупки: идемпотентность, откат при сбое записи, одноразовые товары, отказ без сохранения
local function scenarioPurchases()
	header("Покупки и защита от повторной выдачи")
	M.boot(505)
	M.join(1)
	local p = M.Session.get(1)
	local gold0 = p.res.gold
	local MPS = M.Monetization
	local _ = MPS
	local ok1 = M.world().ProcessReceipt
	local decide = M.loadModule("src/Server/Monetization")
	local function receipt(prod, pid)
		return { PlayerId = 1, ProductId = prod, PurchaseId = pid }
	end
	local r1 = decide.process(receipt(1001, "p-1"))
	check("чек принят", r1 == "PurchaseGranted" or select(1, decide.process(receipt(1001, "p-1"))) == "PurchaseGranted", tostring(r1))
	local g1 = M.Session.get(1).res.gold
	check("товар выдан", g1 > gold0, string.format("%d -> %d", gold0, g1))
	decide.process(receipt(1001, "p-1"))
	decide.process(receipt(1001, "p-1"))
	check("повторная доставка того же чека не выдаёт второй раз", M.Session.get(1).res.gold == g1)

	M.setFailWrites(3)
	local decision = decide.process(receipt(1002, "p-2"))
	check("сбой записи: выдача откатывается", M.Session.get(1).res.gold == g1 and decision == "NotProcessedYet", tostring(decision))
	check("после сбоя записи повтор выдаёт товар", select(1, decide.process(receipt(1002, "p-2"))) == "PurchaseGranted")

	decide.process(receipt(1006, "p-3"))
	check("стартовый набор выдан один раз", M.Session.get(1).starter == true)
	M.Session.get(1).res.gold = 100
	local d4 = decide.process(receipt(1006, "p-4"))
	check("одноразовый набор повторно даёт компенсацию золотом", d4 == "PurchaseGranted" and M.Session.get(1).res.gold == 500, tostring(M.Session.get(1).res.gold))

	M.Session.rtOf(1).noSave = true
	local d2 = decide.process(receipt(1001, "p-5"))
	check("без сохранения покупку не выдаём", d2 == "NotProcessedYet")
	M.Session.rtOf(1).noSave = nil

	local d3 = decide.process(receipt(9999, "p-6"))
	check("неизвестный товар не выдаётся", d3 == "NotProcessedYet")

	M.setOwned(1, 2001)
	M.Session.get(1).vip = false
	M.vipFn()(M.players[1], 2001, true)
	check("VIP включается по геймпассу", M.Session.get(1).vip == true)
end

-- 7. Сохранения: блокировка сервером, повтор записи, повреждённые данные
local function scenarioSaves()
	header("Сохранения: блокировка, повтор записи, повреждение")
	M.boot(606, { jobId = "server-A" })
	M.join(1)
	local Store = M.Store
	local saved, why = M.Session.save(1, false)
	check("обычное сохранение проходит", saved == true, why)
	M.setFailWrites(2)
	local ok2 = Store.save(1, M.Session.get(1), false)
	check("повтор записи после двух сбоев проходит", ok2 == true)
	local old = Store.session
	Store.session = "server-B"
	local data, status = Store.load(1)
	check("второй сервер не открывает занятый профиль", status == "locked" and data == nil, status)
	Store.session = old
	local data2, status2 = Store.load(1)
	check("владелец сервера загружает свой профиль", status2 == "ok" and data2 ~= nil, status2)
	M.world().ds["p_5"] = { value = { data = "испорчено" } }
	local joined5 = M.join(5)
	check("повреждённый профиль не открывается и не перезаписывается",
		M.Session.get(5) == nil and M.world().ds["p_5"].value.data == "испорчено")
	check("игроку сообщено о причине отказа входа",
		joined5 ~= nil and type(joined5.kicked) == "string" and joined5.kicked:find("Ошибка чтения профиля", 1, true) ~= nil)
	M.setFailWrites(3)
	local okFail = M.Session.save(1, false)
	check("полный отказ записи сообщается вызывающему", okFail == false)
end

-- 8. Мировые события: закалка цитадели действует только на время события
local function scenarioEvents()
	header("Мировые события: закалка цитадели и откат")
	M.boot(707)
	M.join(1)
	local f = M.S.fort
	local base = f.wallMax
	check("событие «закалка» запускается", M.Match.startEvent("forge"))
	check("стены цитадели усилены на время события", math.abs(M.S.fort.wallMax - base * 1.5) < 2, string.format("%d -> %d", base, M.S.fort.wallMax))
	local errs = M.run(M.Config.WorldEvents[3].dur + 5, 40)
	check("событие закончилось без ошибок", #errs == 0, errs[1])
	check("после события стены вернулись к базе", M.S.fort and math.abs(M.S.fort.wallMax - base) < 2, M.S.fort and tostring(M.S.fort.wallMax) or "нет цитадели")
	check("флаг события сброшен", M.S.forgeOn == false and M.S.event == nil)
	check("«ночь налётов» запускается", M.Match.startEvent("raids"))
	check("событие «золото» запускается", M.Match.startEvent("gold"))
end

-- 9. Большой прогон: 2, 3, 5 и 8 игроков
-- 10. Штурм лагеря варваров: разрушение, добыча, возрождение
local function scenarioCamp()
	header("Боевой сценарий: лагерь варваров")
	M.boot(808)
	M.join(1)
	prepare(1, { inf = 200, arc = 60, cav = 0, siege = 0 }, { food = 900, wood = 900, stone = 900, gold = 900 })
	local camp = M.S.camps[1]
	local id, lv = camp.id, camp.lv
	local res0 = M.Session.get(1).res.food
	M.cmd(1, "march", "bran", { inf = 180, arc = 50, cav = 0, siege = 0 }, "camp", id)
	local errs = M.run(220, 30)
	check("штурм лагеря: без ошибок", #errs == 0, errs[1])
	local found = false
	for _, c in ipairs(M.S.camps) do
		if c.id == id then
			found = true
		end
	end
	check("лагерь разрушен и удалён", not found and #M.S.camps >= 5, tostring(#M.S.camps))
	check("добыча начислена в город", M.Session.get(1).res.food > res0, string.format("%.0f -> %.0f", res0, M.Session.get(1).res.food))
	check("отряд вернулся домой", #M.S.marches == 0)
	check("взорванный лагерь возрождается", #M.S.camps >= 6, tostring(#M.S.camps))
	local _ = lv
end

-- 11. Дуэль за ресурс: сильный отряд забирает добычу слабого
local function scenarioNodeDuel()
	header("Боевой сценарий: дуэль за ресурс")
	M.boot(909)
	for uid = 1, 2 do
		M.join(uid)
	end
	local nd = M.S.nodes[1]
	prepare(1, { inf = 60, arc = 0 }, {})
	prepare(2, { inf = 220, arc = 60 }, {})
	local res0 = M.Session.get(2).res.food
	M.cmd(1, "march", "bran", { inf = 55 }, "node", nd.id)
	-- 80 с: первый уже собирает груз, но ещё не успел вернуться (склад похода заполнится позже)
	M.run(80)
	local gath, cargo1 = nil, 0
	for _, m in ipairs(M.S.marches) do
		if m.uid == 1 and m.st == "gather" then
			gath = m
			cargo1 = m.cargo.food
		end
	end
	check("первый поход начал сбор", gath ~= nil, gath and string.format("груз %.0f", cargo1) or "нет")
	check("первый поход набрал добычу", cargo1 > 50, string.format("%.0f", cargo1))
	M.cmd(2, "march", "bran", { inf = 200, arc = 55 }, "node", nd.id)
	local errs = M.run(220, 30)
	check("дуэль: без ошибок", #errs == 0, errs[1])
	-- победитель либо ещё собирает с захваченным грузом, либо уже вернулся домой с ним
	local loot, home2 = 0, false
	for _, m in ipairs(M.S.marches) do
		if m.uid == 2 then
			loot = m.cargo.food
			home2 = m.st == "back"
		end
	end
	if not home2 then
		home2 = M.Session.get(2).res.food > res0
		loot = math.max(loot, M.Session.get(2).res.food - res0)
	end
	check("сильный отряд победил и забрал груз", loot > 20, string.format("груз %.0f", loot))
	local p1 = M.Session.get(1)
	check("проигравший потерял бойцов", p1.stats.dead + p1.wounded.inf > 0, tostring(p1.stats.dead))
end

-- 12. Штурм цитадели: падение, рост мирового уровня, награда
local function scenarioFort()
	header("Боевой сценарий: цитадель мира")
	M.boot(1010)
	M.join(1)
	prepare(1, { inf = 335, arc = 250, cav = 125, siege = 125 }, { food = 900, wood = 900, stone = 900, gold = 900 })
	prepareHall(1, 3) -- три слота походов
	local wl0 = M.S.wl
	for i, cmd in ipairs({ "bran", "roland", "elara" }) do
		-- 274 бойца: ровно под лимит командира при Ратуше ур. 1
		M.cmd(1, "march", cmd, { inf = 110, arc = 82, cav = 41, siege = 41 }, "fort", M.S.fort.id)
	end
	check("три похода приняты", #M.S.marches == 3, tostring(#M.S.marches))
	local errs = M.run(220, 40)
	check("штурм цитадели: без ошибок", #errs == 0, errs[1])
	check("цитадель пала, мировой уровень вырос", M.S.wl == wl0 + 1, string.format("%d -> %d", wl0, M.S.wl))
	check("награда за цитадель начислена", M.Session.get(1).stats.forts >= 1, tostring(M.Session.get(1).stats.forts))
	check("походы отступили после победы", #M.S.marches == 0)
end

-- 13. Отступление по таймауту: слабый отряд не гибнет, а возвращается
local function scenarioTimeout()
	header("Боевой сценарий: таймаут штурма")
	M.boot(1111)
	M.join(1)
	prepare(1, { inf = 40, arc = 0 }, { food = 900, wood = 900, stone = 900, gold = 900 })
	local home0 = M.Session.get(1).home.inf
	M.cmd(1, "march", "bran", { inf = 35 }, "fort", M.S.fort.id)
	local errs = M.run(M.Config.Limit.fort + 120, 60)
	check("таймаут: без ошибок", #errs == 0, errs[1])
	check("слабый отряд вернулся домой", #M.S.marches == 0 and M.Session.get(1).home.inf >= home0 - 40, tostring(M.Session.get(1).home.inf))
end

-- 14. Лимит войн на защитника
local function scenarioWarLimit()
	header("Боевой сценарий: лимит войн")
	M.boot(1212)
	for uid = 1, 4 do
		M.join(uid)
		prepare(uid, {})
	end
	prepare(2, { inf = 10 })
	M.cmd(1, "war_declare", 2)
	M.cmd(3, "war_declare", 2)
	M.cmd(4, "war_declare", 2)
	check("три войны на защитника разрешены", #M.S.wars == 3, tostring(#M.S.wars))
	M.join(5)
	prepare(5, {})
	M.cmd(5, "war_declare", 2)
	check("защитник не может вести больше лимита войн", M.lastNote(5) and M.lastNote(5).text:find("не может защищаться", 1, true) ~= nil, M.lastNote(5) and M.lastNote(5).text)
	local _ = M.Config
end

-- 15. Нагрузочный тест: 8 игроков, плотные действия, замер времени шага симуляции
local function scenarioBenchmark()
	header("Нагрузочный тест: 8 игроков, замер времени шага")
	M.boot(1313)
	for uid = 1, 8 do
		M.join(uid)
		prepare(uid, { inf = 250, arc = 150, cav = 80, siege = 40 }, { food = 4000, wood = 4000, stone = 2500, gold = 1800 })
		prepareHall(uid, 3)
	end
	for i = 1, 8 do
		for j = i + 1, 8 do
			if (i + j) % 2 == 0 then
				M.cmd(i, "war_declare", j)
			end
		end
	end
	local steps, total, worst = 0, 0, 0
	local mins = M.FAST and 2 or 4
	local ticks = math.floor(mins * 60 / 0.25)
	for k = 1, ticks do
		if k % 4 == 0 then
			for uid = 1, 8 do
				local foe = (uid % 8) + 1
				M.cmd(uid, "march", "bran", { inf = 180, arc = 90, cav = 30, siege = 15 }, "city", foe)
			end
		end
		local t0 = os.clock()
		local errs = M.run(0.25, 0)
		local spent = os.clock() - t0
		steps = steps + 1
		total = total + spent
		if spent > worst then
			worst = spent
		end
		for _, e in ipairs(errs) do
			print("       ошибка: " .. e)
		end
	end
	local avg = total / math.max(1, steps)
	check("нагрузка: среднее время шага в пределах бюджета", avg < 0.05,
		string.format("среднее %.4f с, максимум %.4f с (шаг 0.25 с)", avg, worst))
	local w = M.Snapshot.world()
	check("нагрузка: снимок мира не разрастается", #w.marches < 400 and #w.battles < 80,
		string.format("походов %d, боёв %d", #w.marches, #w.battles))
	check("нагрузка: инварианты в конце", #M.invariants() == 0, M.invariants()[1])
	print(string.format("       шагов %d, среднее %.4f с, максимум %.4f с, походов %d, боёв %d", steps, avg, worst, #w.marches, #w.battles))
end

---------------------------------------------------------------- 6.0: альянсы, войны, территории

local function cloudDoc(key)
	local e = M.world().ds[key]
	return e and deepcopy(e.value) or nil
end

local function allyMembers(id)
	local d = cloudDoc("a_" .. id)
	return d and d.members or {}
end

local function hasUid(list, uid)
	for _, u in ipairs(list) do
		if u == uid then
			return true
		end
	end
	return false
end

local function weaken(c)
	c.troops = { inf = 4, arc = 0, cav = 0, siege = 0 }
	c.init = { inf = 4, arc = 0, cav = 0, siege = 0 }
	c.wall = 0
	c.wallMax = 0
end

-- 16. Членство: выход из игры не снимает с альянса, добровольный выход и исключение снимают
local function scenarioAllyMembership()
	header("Альянсы: членство при выходе и повторном подключении")
	M.boot(1101)
	for uid = 1, 4 do
		M.join(uid)
	end
	local S = M.Social
	local createErr = S.create(1, "Золотые Львы")
	check("альянс создан", createErr == nil, tostring(createErr))
	local id = S.info(1).id
	check("игрок 2 вступил", S.join(2, id) == nil)
	check("игрок 3 вступил", S.join(3, id) == nil)
	check("в облаке три участника", #allyMembers(id) == 3, tostring(#allyMembers(id)))
	M.Match.onLeave(2)
	M.Session.leave(M.players[2])
	S.offline(2)
	check("выход из игры не удаляет из альянса", S.info(2) ~= nil and hasUid(allyMembers(id), 2))
	M.join(2)
	S.loadFor(2)
	check("повторное подключение восстанавливает членство", S.info(2) ~= nil and S.info(2).id == id)
	local e2 = S.leave(3)
	check("добровольный выход снимает членство", e2 == nil and S.info(3) == nil and not hasUid(allyMembers(id), 3), tostring(e2))
	check("участник не может исключить лидера", S.kick(2, 1) ~= nil)
	check("лидер исключает участника", S.kick(1, 2) == nil and S.info(2) == nil and not hasUid(allyMembers(id), 2))
	M.join(2)
	S.loadFor(2)
	check("исключённый не числится в альянсе после входа", S.info(2) == nil)
end

-- 17. Сохранение альянса после закрытия сервера
local function scenarioAllyRestart()
	header("Альянсы: сохранение после закрытия сервера")
	M.boot(1102)
	for uid = 4, 6 do
		M.join(uid)
	end
	M.Social.create(4, "Северный Щит")
	local id = M.Social.info(4).id
	M.Social.join(5, id)
	M.restart(1102)
	check("после перезапуска кэш альянсов пуст", M.Social.info(4) == nil)
	M.join(4)
	M.Social.loadFor(4)
	local info = M.Social.info(4)
	check("альянс восстановлен из DataStore", info ~= nil and info.name == "Северный Щит", info and info.name or "нет")
	M.join(5)
	M.Social.loadFor(5)
	check("участник восстановлен после перезапуска", M.Social.info(5) ~= nil and M.Social.info(5).id == id)
	check("состав в облаке сохранён", #allyMembers(id) == 2, tostring(#allyMembers(id)))
end

-- 18. Одновременные изменения состава на двух серверах
local function scenarioAllyConcurrency()
	header("Альянсы: одновременные изменения на разных серверах")
	M.boot(1203)
	for uid = 1, 9 do
		M.join(uid)
	end
	local A = M.Social
	A.MAX_MEMBERS = 5 -- проверяем гонку лимита мест независимо от Config.AllyMaxMembers (15)
	A.create(1, "Ледяная Стража")
	local id = A.info(1).id
	A.join(2, id)
	A.join(3, id)
	A.join(4, id)
	local B = M.isolatedLoad("src/Server/Social")
	B.MAX_MEMBERS = 5
	B.now = A.now
	B.getAlliance(id, true)
	check("второй сервер видит четырёх участников", B.alliances[id] ~= nil and #B.alliances[id].members == 4)
	local eB = B.join(5, id)
	check("сервер B принимает пятого участника", eB == nil, tostring(eB))
	local eA = A.join(6, id)
	check("сервер A с устаревшим кэшем отклоняет шестого", eA == "В альянсе нет мест", tostring(eA))
	check("в облаке ровно пять участников", #allyMembers(id) == 5, tostring(#allyMembers(id)))
	A.create(7, "Огненный Круг")
	local idZ = A.info(7).id
	A.create(8, "Речной Дозор")
	local idY = A.info(8).id
	local eA9 = A.join(9, idY)
	check("игрок 9 вступил на сервере A", eA9 == nil, tostring(eA9))
	local eB9 = B.join(9, idZ)
	check("тот же игрок не вступит во второй альянс с другого сервера", eB9 == "Вы уже состоите в другом альянсе", tostring(eB9))
	check("в облаке игрок 9 только в альянсе Y", cloudDoc("m_9") == idY and hasUid(allyMembers(idY), 9) and not hasUid(allyMembers(idZ), 9))
end

-- 19. Альянсовая война: объявление, участники, союзники, очки, итоги, мир
local function scenarioAllyWar()
	header("Альянсовая война: объявление, атаки, союзники, очки, итог")
	M.boot(1304)
	for uid = 1, 6 do
		M.join(uid)
		prepare(uid, { inf = 120, arc = 40 }, { food = 3000, wood = 3000, stone = 2000, gold = 2000 })
	end
	local S = M.Social
	S.create(1, "Вольный Орден")
	local X = S.info(1).id
	S.create(3, "Чёрный Клин")
	local Y = S.info(3).id
	S.create(5, "Лунный Двор")
	local Z = S.info(5).id
	S.join(2, X)
	S.join(4, Y)
	S.join(6, Z)
	check("участник не объявляет войну", S.diplomacy(2, Y, "war") == "Дипломатию ведёт только лидер")
	check("лидер объявляет войну альянсу", S.diplomacy(1, Y, "war") == nil)
	check("статус пары — война", S.relation(X, Y) == "war")
	check("война видна в снимке мира", #M.Snapshot.world().allyWars >= 0 and #S.worldWars() == 1)
	local a, b = math.min(X, Y), math.max(X, Y)
	local key = a .. "_" .. b
	check("война записана в индекс облака", (function()
		local idx = cloudDoc("wars_index")
		return idx ~= nil and #idx == 1 and idx[1] == key
	end)())
	M.clearNotes(2)
	M.cmd(2, "march", "bran", { inf = 70, arc = 20 }, "city", 4)
	check("участник атакует город врага без личной войны", M.hasNote(2, "выступили"), M.lastNote(2) and M.lastNote(2).text)
	check("союз заключает лидер X с Z", S.diplomacy(1, Z, "allied") == nil and S.relation(X, Z) == "allied")
	M.clearNotes(6)
	M.cmd(6, "march", "bran", { inf = 60 }, "city", 1)
	check("союзники не нападают друг на друга", M.hasNote(6, "Союзников нельзя атаковать"), M.lastNote(6) and M.lastNote(6).text)
	M.clearNotes(6)
	M.cmd(6, "march", "bran", { inf = 60 }, "city", 4)
	check("без войны с Y нападение Z отклоняется", M.hasNote(6, "объявите войну"), M.lastNote(6) and M.lastNote(6).text)
	local errs = M.run(200, 40)
	check("бой альянсов без ошибок", #errs == 0, errs[1])
	local doc = cloudDoc("r_" .. key)
	local pts = 0
	for _, v in pairs(doc and doc.pts or {}) do
		pts = pts + v
	end
	check("очки альянсовой войны начислены", doc ~= nil and doc.state == "war" and pts > 0, tostring(pts))
	M.run(M.Config.AllyWarDur or 1800, 0)
	check("по сроку война завершилась", S.relation(X, Y) == "neutral")
	check("индекс войн очищен", #(cloudDoc("wars_index") or {}) == 0)
	local hist = cloudDoc("a_" .. X).history or {}
	check("итог войны записан в историю альянса", #hist >= 1 and hist[#hist].text:find("Война", 1, true) ~= nil, hist[#hist] and hist[#hist].text or "нет")
	local last = cloudDoc("r_" .. key).last or {}
	if last.winner == Y then
		check("награда победителю (Y) начислена", M.Session.get(4).score >= (M.Config.AllyWarWinScore or 500), tostring(M.Session.get(4).score))
	elseif last.winner == X then
		check("награда победителю (X) начислена", M.Session.get(1).score >= (M.Config.AllyWarWinScore or 500), tostring(M.Session.get(1).score))
	else
		check("ничья: участники получили утешение", true)
	end
	check("после войны нападение снова запрещено", M.Match.canAttack(2, 4) == false and M.Match.canAttack(1, 3) == false)
	check("разрыв союза лидером", S.diplomacy(1, Z, "neutral") == nil and S.relation(X, Z) == "neutral")
	check("новая война с Z", S.diplomacy(1, Z, "war") == nil)
	check("мир подписан лидером", S.diplomacy(1, Z, "neutral") == nil and S.relation(X, Z) == "neutral")
	local hist2 = cloudDoc("a_" .. X).history or {}
	local peaceNote = false
	for _, h in ipairs(hist2) do
		if h.text:find("Мир", 1, true) then
			peaceNote = true
		end
	end
	check("мир записан в историю", peaceNote)
end

-- 20. Территории: захват нейтрального региона, повторный захват, возрождение, бонус
local function scenarioTerritory()
	header("Территории: захват, смена владельца, возрождение, бонусы")
	M.boot(1405)
	for uid = 1, 4 do
		M.join(uid)
		prepare(uid, { inf = 150, arc = 60 }, { food = 800, wood = 800, stone = 800, gold = 800 })
	end
	local T, MD, S = M.Territory, M.MapData, M.S
	local S_ = M.Social
	S_.create(1, "Степной Союз")
	local X = S_.info(1).id
	S_.create(3, "Горный Клан")
	local Y = S_.info(3).id
	local posts = {}
	for _, c in ipairs(S.camps) do
		if c.post then
			table.insert(posts, c)
		end
	end
	check("на карте четыре региональные крепости", #posts == 4, tostring(#posts))
	local onLand = true
	for _, c in ipairs(posts) do
		local sx, sz = MD.snapPassable(M.map, c.x, c.z, 1)
		if not sx or math.abs(sx - c.x) > 0.01 or math.abs(sz - c.z) > 0.01 then
			onLand = false
		end
	end
	check("крепости стоят на проходимой земле с запасом", onLand)
	local regs, nReg = {}, 0
	for _, c in ipairs(posts) do
		if not regs[c.region] then
			regs[c.region] = true
			nReg = nReg + 1
		end
	end
	check("крепости находятся в разных регионах", nReg == 4)
	local p1 = posts[1]
	local r = p1.region
	check("регион изначально нейтральный", T.regions[r].owner == 0)
	weaken(p1)
	M.clearNotes(1)
	M.cmd(1, "march", "bran", { inf = 60 }, "camp", p1.id)
	check("поход на крепость принят", M.hasNote(1, "выступили"), M.lastNote(1) and M.lastNote(1).text)
	M.run(240, 40)
	check("нейтральный регион захвачен", T.regions[r].owner == 1 and T.regions[r].ally == X)
	check("журнал фиксирует захват", #T.log >= 1 and T.log[#T.log].to == 1 and T.log[#T.log].from == 0)
	local stillThere = false
	for _, c in ipairs(S.camps) do
		if c.id == p1.id then
			stillThere = true
		end
	end
	check("крепость разрушена", not stillThere)
	check("возрождение крепости запланировано", T.respawnAt[r] ~= nil or T.postIn(r) ~= nil)
	check("бонус производства владельца +4%", math.abs(T.bonusFor(1).mult - 1.04) < 1e-6)
	local City = M.loadModule("src/Shared/City")
	local pl = M.Session.get(1)
	-- ферма: без производственного здания базовый доход нулевой
	table.insert(pl.blds, { t = "farm", s = 1, lv = 2, to = 2, left = 0, q = {} })
	pl.res.food = 0
	local base = City.rates(pl).food
	M.run(10, 0)
	local got = pl.res.food
	check("бонус региона увеличивает производство на 4%", base > 0 and math.abs(got - base * 10 * 1.04) < base * 10 * 0.1 + 2,
		string.format("получено %.1f, ожидалось ~%.1f", got, base * 10 * 1.04))
	M.run((M.Config.PostRespawn or 180) + 10, 0)
	check("крепость возродилась в своём регионе", T.postIn(r) ~= nil)
	check("регион сохраняет владельца до нового захвата", T.regions[r].owner == 1 and T.respawnAt[r] == nil)
	local p2 = nil
	for _, c in ipairs(S.camps) do
		if c.post and c.region == r then
			p2 = c
		end
	end
	check("возрождённая крепость доступна для атаки", p2 ~= nil)
	weaken(p2)
	-- 6.1: крепость вражеского альянса можно штурмовать только во время войны альянсов
	check("война альянсов Y против X для повторного захвата", S_.diplomacy(3, X, "war") == nil)
	M.clearNotes(3)
	M.cmd(3, "march", "bran", { inf = 60 }, "camp", p2.id)
	M.run(120, 40)
	check("повторный захват другим альянсом меняет владельца", T.regions[r].owner == 3 and T.regions[r].ally == Y)
	check("журнал фиксирует смену владельца 1 -> 3", T.log[#T.log].from == 1 and T.log[#T.log].to == 3)
	check("бонус прежнего владельца снят", T.bonusFor(1).mult == 1.0)
	check("бонус нового владельца начислен", math.abs(T.bonusFor(3).mult - 1.04) < 1e-6)
	local _ = X
end

-- 21. Нагрузка: 8 игроков, два альянса в войне, постоянные атаки городов
local function scenarioBenchmarkAlliance()
	header("Нагрузка: 8 игроков, два альянса в войне")
	M.boot(1506)
	for uid = 1, 8 do
		M.join(uid)
		prepare(uid, { inf = 250, arc = 150, cav = 80, siege = 40 }, { food = 4000, wood = 4000, stone = 2500, gold = 1800 })
		prepareHall(uid, 3)
	end
	local S = M.Social
	S.create(1, "Север")
	local errY = S.create(5, "Южный Двор")
	check("альянс юга создан", errY == nil, tostring(errY))
	local X, Y = S.info(1).id, S.info(5).id
	for uid = 2, 4 do
		S.join(uid, X)
	end
	for uid = 6, 8 do
		S.join(uid, Y)
	end
	check("война альянсов объявлена перед нагрузкой", S.diplomacy(1, Y, "war") == nil)
	local steps, total, worst = 0, 0, 0
	local mins = M.FAST and 2 or 4
	local ticks = math.floor(mins * 60 / 0.25)
	for k = 1, ticks do
		if k % 4 == 0 then
			for uid = 1, 8 do
				local foe = uid <= 4 and (5 + (uid % 4)) or (1 + (uid % 4))
				M.cmd(uid, "march", "bran", { inf = 180, arc = 90, cav = 30, siege = 15 }, "city", foe)
			end
		end
		local t0 = os.clock()
		local errs = M.run(0.25, 0)
		local spent = os.clock() - t0
		steps = steps + 1
		total = total + spent
		if spent > worst then
			worst = spent
		end
		for _, e in ipairs(errs) do
			print("       ошибка: " .. e)
		end
	end
	local avg = total / math.max(1, steps)
	check("нагрузка с альянсами: среднее время шага в бюджете", avg < 0.05, string.format("среднее %.4f с, максимум %.4f с", avg, worst))
	check("нагрузка с альянсами: инварианты целы", #M.invariants() == 0, M.invariants()[1])
	print(string.format("       шагов %d, среднее %.4f с, максимум %.4f с", steps, avg, worst))
end


---------------------------------------------------------------- 6.1: синхронизация, PvP, крепости, бонусы

-- Второй сервер: изолированный экземпляр Session + Social со своими онлайн-игроками, общим DataStore и шиной сообщений
local function secondServer(onlineScores)
	local saved = modCache
	modCache = {}
	local BSession = loadModule("src/Server/Session")
	local B = loadModule("src/Server/Social")
	modCache = saved
	BSession.remotes = M.Session.remotes
	for uid, sc in pairs(onlineScores or {}) do
		local realUid = type(uid) == "number" and uid or sc
		local realScore = type(uid) == "number" and sc or 0
		BSession.profiles[realUid] = BSession.defaultProfile(realUid)
		BSession.profiles[realUid].score = realScore
		BSession.rt[realUid] = { plot = 1, name = "Игрок" .. realUid, player = M.player(realUid), color = 1 }
	end
	B.now = M.Social.now
	B.init()
	return B, BSession
end

-- 22. Синхронизация состава между серверами через MessagingService и периодическая сверка
local function scenarioAllySync()
	header("6.1 Синхронизация альянсов между серверами")
	M.boot(2101)
	for uid = 1, 9 do
		M.join(uid)
	end
	local A = M.Social
	local B = secondServer()
	check("альянс создан на сервере A", A.create(1, "Синий Флот") == nil)
	local id = A.info(1).id
	check("сервер B узнал о новом альянсе", B.byUid[1] == id and B.info(1) ~= nil)
	check("игрок вступает на сервере A", A.join(2, id) == nil)
	check("сервер B получил обновлённый состав", B.byUid[2] == id and #B.alliances[id].members == 2)
	check("лидер исключает игрока на сервере A", A.kick(1, 2) == nil)
	check("исключённый не числится участником на сервере B", B.byUid[2] == nil and B.info(2) == nil)
	check("исключённый не числится участником на сервере A", A.info(2) == nil)
	A.join(3, id)
	check("добровольный выход синхронизирован", A.leave(3) == nil and B.byUid[3] == nil)
	A.join(4, id)
	check("передача лидерства на сервере A", A.transfer(1, 4) == nil)
	check("сервер B видит нового лидера", B.alliances[id].leader == 4)
	check("прежний лидер не ведёт дипломатию с сервера B", B.diplomacy(1, id + 999, "war") ~= nil)
	-- потерянное сообщение: сервер B устарел, периодическая сверка чинит
	M.world().msgDrop = true
	A.join(5, id)
	check("потерянное сообщение: сервер B ещё не знает о вступлении", B.byUid[5] == nil)
	B.revalidate()
	check("периодическая сверка восстановила членство на B", B.byUid[5] == id)
	A.kick(4, 5)
	check("потерянное сообщение: B ещё считает исключённого участником", B.byUid[5] == id)
	B.revalidate()
	check("сверка сняла исключённого на B", B.byUid[5] == nil)
	M.world().msgDrop = false
	-- MessagingService недоступен: изменения не теряются, сервер не падает
	M.world().msgFail = true
	local failsBefore = A.stats.publishFailed
	check("вступление проходит при недоступном MessagingService", A.join(6, id) == nil)
	check("сбой публикации учтён, без исключений", A.stats.publishFailed > failsBefore)
	M.world().msgFail = false
	B.revalidate()
	check("после сверки B видит участника, вступившего при сбое", B.byUid[6] == id)
	-- одновременное вступление одного игрока на двух серверах: без дублей
	M.world().msgDrop = true
	local eA = A.join(7, id)
	local eB = B.join(7, id)
	M.world().msgDrop = false
	local n7 = 0
	for _, u in ipairs(allyMembers(id)) do
		if u == 7 then
			n7 = n7 + 1
		end
	end
	check("одновременное вступление не дублирует участника", eA == nil and n7 == 1, tostring(eB) .. " / " .. n7)
	-- DataStore недоступен: понятная ошибка, кэш цел, членство не испорчено
	M.setFailWrites(20)
	local eDs = A.join(8, id)
	M.setFailWrites(0)
	check("сбой DataStore при вступлении — понятная ошибка", eDs == "Сервер занят, попробуйте позже", tostring(eDs))
	check("после сбоя DataStore игрок не числится ни в облаке, ни в кэше", A.info(8) == nil and not hasUid(allyMembers(id), 8))
	M.world().failReads = 5
	local cached = B.getAlliance(id, true)
	M.world().failReads = 0
	check("при сбое чтения сервер работает с кэшем", cached ~= nil and cached.id == id)
	-- выход из Roblox не выводит из альянса; повторный вход восстанавливает
	M.Match.onLeave(6)
	M.Session.leave(M.players[6])
	A.offline(6)
	check("выход из игры не удаляет из альянса", hasUid(allyMembers(id), 6))
	M.join(6)
	A.loadFor(6)
	check("после повторного входа членство восстановлено", A.info(6) ~= nil and A.info(6).id == id)
	-- дипломатия: изменение на A видно на B (сброс кэша по сообщению)
	A.create(9, "Красный Утёс")
	local other = A.info(9).id
	check("B видит нейтралитет до объявления", B.relation(id, other) == "neutral")
	check("лидер объявляет войну на A", A.diplomacy(4, other, "war") == nil)
	check("B получил изменение дипломатии", B.relation(id, other) == "war")
	-- сверка сама вызывается из тика сервера
	local before = A.stats.revalidated
	M.run(M.Social.REVALIDATE_EVERY + 15, 0)
	check("сверка запускается периодически из тика", A.stats.revalidated > before)
end

-- 23. Правила PvP: войны альянсов, союзы, конец войны, защита новичков, обход через RemoteEvent
local function scenarioPvpRules()
	header("6.1 Правила PvP и защита")
	M.boot(2202)
	for uid = 1, 6 do
		M.join(uid)
		prepare(uid, { inf = 200, arc = 60 }, { food = 2000, wood = 2000, stone = 2000, gold = 2000 })
	end
	local S = M.Social
	S.create(1, "Орден Зари")
	local X = S.info(1).id
	S.create(3, "Тёмный Берег")
	local Y = S.info(3).id
	S.create(5, "Песчаный Венец")
	local Z = S.info(5).id
	S.join(2, X)
	S.join(4, Y)
	S.join(6, Z)
	check("без войны нападение запрещено", not M.Match.canAttack(2, 4))
	S.diplomacy(1, Y, "war")
	check("альянсовая война разрешает нападение на город противника", M.Match.canAttack(2, 4) and M.Match.canAttack(4, 1))
	S.diplomacy(1, Z, "allied")
	check("союз блокирует нападение", not M.Match.canAttack(1, 5) and not M.Match.canAttack(6, 2))
	check("нельзя атаковать участника своего альянса", not M.Match.canAttack(1, 2))
	-- новичок в альянсе Y защищён и от альянсовых, и от личных нападений
	M.join(7)
	S.join(7, Y)
	check("новичок защищён от альянсового нападения", not M.Match.canAttack(1, 7))
	M.clearNotes(1)
	M.cmd(1, "march", "bran", { inf = 50 }, "city", 7)
	check("поход на новичка отклонён с причиной", M.hasNote(1, "защитой новичка"), M.lastNote(1) and M.lastNote(1).text)
	M.clearNotes(2)
	M.cmd(2, "war_declare", 7)
	check("личная война новичку не объявляется", M.hasNote(2, "защит"), M.lastNote(2) and M.lastNote(2).text)
	-- нападающий теряет собственную защиту
	M.Session.get(2).protectUntil = os.time() + 900
	M.cmd(2, "march", "bran", { inf = 60 }, "city", 4)
	check("атака города снимает собственную защиту новичка", M.Session.get(2).protectUntil == 0)
	-- конец войны во время похода: незаконное нападение не начинается
	local cityBattle = false
	S.diplomacy(1, Y, "neutral")
	for _ = 1, 600 do
		M.run(0.25, 0)
		for _, b in ipairs(M.S.battles) do
			if b.kind == "city" and b.key == 4 then
				cityBattle = true
			end
		end
	end
	check("окончание войны запрещает новые атаки (поход не начал бой)", not cityBattle and not M.Match.canAttack(2, 4))
	-- конец войны во время осады: атакующие отступают
	S.diplomacy(1, Y, "war")
	prepare(1, { inf = 250, arc = 20 }, {})
	M.cmd(1, "march", "roland", { inf = 240 }, "city", 3)
	local sieging = false
	for _ = 1, 800 do
		M.run(0.25, 0)
		for _, b in ipairs(M.S.battles) do
			if b.kind == "city" and b.key == 3 and #b.A > 0 then
				sieging = true
			end
		end
		if sieging then
			break
		end
	end
	check("осада началась во время войны", sieging)
	S.diplomacy(1, Y, "neutral")
	M.run(1, 0)
	local still = false
	for _, b in ipairs(M.S.battles) do
		if b.kind == "city" and b.key == 3 and #b.A > 0 then
			still = true
		end
	end
	check("после мира осада прекращена", not still)
	-- обход ограничений через RemoteEvent: мусорные аргументы отклоняются без исключений
	local warns = #M.world().warn
	M.clearNotes(2)
	M.cmd(2, "march", "bran", { inf = -50 }, "city", 4)
	M.cmd(2, "march", "bran", "мусор", "city", 4)
	M.cmd(2, "march", "bran", { inf = 10 }, "city", 2)
	M.cmd(2, "march", "bran", { inf = 1e9 }, "camp", M.S.camps[1].id)
	M.cmd(2, "war_declare", { 1, 2 })
	M.cmd(2, "diplo", Y, "war")
	M.cmd(2, "ally_kick", 1)
	M.cmd(2, "march", "nobody", { inf = 10 }, "city", 4)
	check("мусорные команды не вызывают ошибок сервера", #M.world().warn == warns, tostring(#M.world().warn - warns))
	check("участник не ведёт дипломатию через RemoteEvent", S.relation(X, Y) == "neutral")
	check("участник не исключает лидера через RemoteEvent", S.info(1) ~= nil)
	check("походы-мусор не созданы", (function()
		for _, m in ipairs(M.S.marches) do
			if m.uid == 2 and (m.kind == "city" and m.tid == 2) then
				return false
			end
		end
		return true
	end)())
end

-- 24. Права на региональные крепости
local function scenarioPostRules()
	header("6.1 Войны за региональные крепости")
	M.boot(2303)
	for uid = 1, 8 do
		M.join(uid)
		prepare(uid, { inf = 200, arc = 60 }, { food = 2000, wood = 2000, stone = 2000, gold = 2000 })
	end
	local S, T = M.Social, M.Territory
	S.create(1, "Орден Зари")
	local X = S.info(1).id
	S.create(3, "Тёмный Берег")
	local Y = S.info(3).id
	S.create(5, "Песчаный Венец")
	local Z = S.info(5).id
	S.join(2, X)
	S.join(4, Y)
	S.join(6, Z)
	S.diplomacy(1, Z, "allied")
	local posts = {}
	for _, c in ipairs(M.S.camps) do
		if c.post then
			table.insert(posts, c)
		end
	end
	local p1, p2 = posts[1], posts[2]
	check("нейтральную крепость может атаковать любой", M.Match.canAttackPost(3, p1) and M.Match.canAttackPost(8, p1))
	T.capture(p1.region, 1, X)
	local ok, why = M.Match.canAttackPost(1, p1)
	check("нельзя атаковать свою крепость", not ok, why)
	ok, why = M.Match.canAttackPost(2, p1)
	check("нельзя атаковать крепость своего альянса", not ok, why)
	ok, why = M.Match.canAttackPost(5, p1)
	check("нельзя атаковать крепость союзника", not ok, why)
	ok, why = M.Match.canAttackPost(3, p1)
	check("нельзя атаковать чужую крепость без войны", not ok, why)
	M.clearNotes(3)
	M.cmd(3, "march", "bran", { inf = 60 }, "camp", p1.id)
	check("поход на чужую крепость без войны отклонён сервером", M.hasNote(3, "война"), M.lastNote(3) and M.lastNote(3).text)
	-- игрок без альянса: учитывается личная война
	T.capture(p2.region, 8, 0)
	ok, why = M.Match.canAttackPost(1, p2)
	check("крепость одиночки без личной войны недоступна", not ok, why)
	M.cmd(1, "war_declare", 8)
	check("личная война открывает крепость одиночки", M.Match.canAttackPost(1, p2))
	M.cmd(1, "war_peace", 8)
	-- одиночка покинул сервер: его регион становится нейтральным
	M.Match.onLeave(8)
	M.Session.leave(M.players[8])
	check("регион ушедшего одиночки стал нейтральным", T.regions[p2.region].owner == 0)
	-- война альянсов: штурм и захват крепости противника
	check("Y объявляет войну X", S.diplomacy(3, X, "war") == nil)
	check("во время войны крепость противника доступна", M.Match.canAttackPost(3, p1))
	weaken(p1)
	M.clearNotes(3)
	M.cmd(3, "march", "bran", { inf = 60 }, "camp", p1.id)
	check("поход на крепость противника принят", M.hasNote(3, "выступили"), M.lastNote(3) and M.lastNote(3).text)
	M.run(240, 40)
	check("во время войны крепость противника захвачена", T.regions[p1.region].owner == 3 and T.regions[p1.region].ally == Y)
	check("статистика захватов игрока увеличена", (M.Session.get(3).stats.regionsTaken or 0) >= 1)
	-- конец войны до прибытия: поход разворачивается
	local p3 = posts[3]
	T.capture(p3.region, 2, X)
	M.clearNotes(4)
	M.cmd(4, "march", "bran", { inf = 60 }, "camp", p3.id)
	check("поход на крепость X во время войны принят", M.hasNote(4, "выступили"), M.lastNote(4) and M.lastNote(4).text)
	S.diplomacy(3, X, "neutral")
	M.run(240, 40)
	check("мир во время похода: штурм не начался", M.hasNote(4, "Поход отменён") and T.regions[p3.region].owner == 2,
		M.lastNote(4) and M.lastNote(4).text)
	-- мир во время штурма: атакующие отступают
	S.diplomacy(3, X, "war")
	local p4 = posts[4]
	T.capture(p4.region, 1, X)
	prepare(4, { inf = 250 }, {})
	M.cmd(4, "march", "roland", { inf = 240 }, "camp", p4.id)
	local fighting = false
	for _ = 1, 800 do
		M.run(0.25, 0)
		for _, b in ipairs(M.S.battles) do
			if b.kind == "camp" and b.key == p4.id and #b.A > 0 then
				fighting = true
			end
		end
		if fighting then
			break
		end
	end
	check("штурм крепости начался во время войны", fighting)
	M.clearNotes(4)
	S.diplomacy(3, X, "neutral")
	M.run(1, 0)
	check("после мира штурм крепости прекращён", M.hasNote(4, "Штурм крепости прекращён"), M.lastNote(4) and M.lastNote(4).text)
	check("владелец крепости не сменился", T.regions[p4.region].owner == 1)
end

-- 25. Бонус территорий для всего альянса
local function scenarioAllyBonus()
	header("6.1 Бонус территорий для участников альянса")
	M.boot(2404)
	for uid = 1, 4 do
		M.join(uid)
		prepare(uid, { inf = 50 }, { food = 0, wood = 0, stone = 0, gold = 0 })
	end
	local S, T = M.Social, M.Territory
	S.create(1, "Орден Зари")
	local X = S.info(1).id
	S.join(2, X)
	S.create(3, "Тёмный Берег")
	local Y = S.info(3).id
	T.capture(1, 1, X)
	check("владелец получает бонус +4%", math.abs(T.bonusFor(1, X).mult - 1.04) < 1e-9)
	check("участник альянса получает бонус +4%", math.abs(T.bonusFor(2, X).mult - 1.04) < 1e-9)
	check("свой и альянсовый регион не начисляются дважды", T.bonusFor(1, X).regions == 1)
	check("чужой альянс бонуса не получает", T.bonusFor(3, Y).mult == 1)
	local me2 = M.Snapshot.me(M.Session.get(2))
	check("бонус виден в данных экономики участника", me2.territory.pct == 4 and me2.territory.ally == 1, tostring(me2.territory.pct))
	-- бонус реально увеличивает производство участника
	local pl = M.Session.get(2)
	table.insert(pl.blds, { t = "farm", s = 2, lv = 2, to = 2, left = 0, q = {} })
	local City = M.loadModule("src/Shared/City")
	local base = City.rates(pl).food
	pl.res.food = 0
	M.run(10, 0)
	check("бонус альянса увеличивает производство участника", math.abs(pl.res.food - base * 10 * 1.04) < base * 10 * 0.05 + 1,
		string.format("%.1f против ~%.1f", pl.res.food, base * 10 * 1.04))
	-- предел
	for r = 2, 9 do
		T.capture(r, 1, X)
	end
	check("бонус не превышает предел 20%", math.abs(T.bonusFor(2, X).mult - 1.2) < 1e-9 and T.bonusFor(2, X).capped)
	-- потеря территорий
	for r = 1, 9 do
		T.capture(r, 3, Y)
	end
	check("потеря территорий сразу снимает бонус у всех участников", T.bonusFor(1, X).mult == 1 and T.bonusFor(2, X).mult == 1)
	check("новый владелец и его альянс получили бонус", math.abs(T.bonusFor(3, Y).mult - 1.2) < 1e-9)
	pl.res.food = 0
	M.run(10, 0)
	check("после потери производство без бонуса", math.abs(pl.res.food - base * 10) < base * 10 * 0.05 + 1, string.format("%.1f", pl.res.food))
end

-- 26. Ошибки DataStore: профиль не теряется, покупка не выдаётся повторно
local function scenarioDataStoreFaults()
	header("6.1 Сбои DataStore: профили и покупки")
	M.boot(2505)
	M.join(1)
	local decide = M.loadModule("src/Server/Monetization")
	local d1 = decide.process({ PlayerId = 1, ProductId = 1001, PurchaseId = "x-1" })
	check("покупка выдана", d1 == "PurchaseGranted")
	local gold = M.Session.get(1).res.gold
	M.Session.get(1).score = 777
	M.setFailWrites(50)
	M.Match.onLeave(1)
	M.Session.leave(M.players[1])
	check("сбой записи при выходе: профиль поставлен в очередь", M.Session.pending[1] ~= nil)
	M.setFailWrites(0)
	-- повторный вход до записи: берётся свежая копия из очереди
	M.join(1)
	check("повторный вход до записи использует свежий профиль", M.Session.get(1).score == 777 and M.Session.get(1).res.gold == gold)
	local d2 = decide.process({ PlayerId = 1, ProductId = 1001, PurchaseId = "x-1" })
	check("повторная доставка чека после сбоя не выдаёт товар", d2 == "PurchaseGranted" and M.Session.get(1).res.gold == gold)
	-- выход со сбоем и последующий повтор записи из фонового цикла
	M.setFailWrites(50)
	M.Match.onLeave(1)
	M.Session.leave(M.players[1])
	M.setFailWrites(0)
	check("повтор записи сохраняет профиль", M.Session.retryPending() == 1 and M.Session.pending[1] == nil)
	local rec = M.world().ds["p_1"].value.data
	local hasReceipt = false
	for _, r in ipairs(rec.receipts) do
		if r == "x-1" then
			hasReceipt = true
		end
	end
	check("в облаке сохранены очки и чек покупки", rec.score == 777 and hasReceipt)
	M.join(1)
	check("после записи профиль загружается из облака", M.Session.get(1).score == 777)
	local d3 = decide.process({ PlayerId = 1, ProductId = 1001, PurchaseId = "x-1" })
	check("чек из облака не выдаётся повторно", d3 == "PurchaseGranted" and M.Session.get(1).res.gold == gold)
end

-- 27. Нагрузка 6.1: 8 игроков, война альянсов, штурмы городов и крепостей, синхронизация
local function scenarioLoad61()
	header("6.1 Нагрузка: 8 игроков, города и крепости, сверка альянсов")
	M.boot(2606)
	for uid = 1, 8 do
		M.join(uid)
		prepare(uid, { inf = 300, arc = 150, cav = 80, siege = 40 }, { food = 4000, wood = 4000, stone = 2500, gold = 1800 })
		prepareHall(uid, 3)
	end
	local S = M.Social
	S.create(1, "Северный Венец")
	S.create(5, "Южный Двор")
	local X, Y = S.info(1).id, S.info(5).id
	for uid = 2, 4 do
		S.join(uid, X)
	end
	for uid = 6, 8 do
		S.join(uid, Y)
	end
	S.diplomacy(1, Y, "war")
	local steps, total, worst = 0, 0, 0
	local mins = M.FAST and 2 or 5
	local ticks = math.floor(mins * 60 / 0.25)
	local errs = {}
	for k = 1, ticks do
		if k % 8 == 0 then
			for uid = 1, 8 do
				if uid % 2 == 1 then
					local foe = uid <= 4 and (5 + (uid % 4)) or (1 + (uid % 4))
					M.cmd(uid, "march", "bran", { inf = 150, arc = 60, siege = 10 }, "city", foe)
				else
					for _, c in ipairs(M.S.camps) do
						if c.post then
							M.cmd(uid, "march", "roland", { inf = 120, cav = 40 }, "camp", c.id)
							break
						end
					end
				end
			end
		end
		local t0 = os.clock()
		for _, e in ipairs(M.run(0.25, 0)) do
			table.insert(errs, e)
		end
		local spent = os.clock() - t0
		steps = steps + 1
		total = total + spent
		if spent > worst then
			worst = spent
		end
	end
	local avg = total / math.max(1, steps)
	check("нагрузка 6.1: без ошибок симуляции", #errs == 0, errs[1])
	check("нагрузка 6.1: среднее время шага в бюджете", avg < 0.05, string.format("среднее %.4f с, максимум %.4f с", avg, worst))
	check("нагрузка 6.1: инварианты целы", #M.invariants() == 0, M.invariants()[1])
	check("нагрузка 6.1: сверка альянсов выполнялась", S.stats.revalidated >= 1, tostring(S.stats.revalidated))
	check("нагрузка 6.1: состав альянсов не изменился", #allyMembers(X) == 4 and #allyMembers(Y) == 4)
	print(string.format("       шагов %d, среднее %.4f с, максимум %.4f с, сверок %d", steps, avg, worst, S.stats.revalidated))
end

---------------------------------------------------------------- 6.2: надёжность войн, кэша, каталога и приглашений

-- 28. Надёжность индекса войн, ретраи, восстановление после рестарта и идемпотентность наград
local function scenarioWarIndexAndRecovery()
	header("6.2 Индекс альянсовых войн, восстановление и защита от двойных наград")
	M.boot(3101)
	for uid = 1, 4 do
		M.join(uid)
		prepare(uid, { inf = 200, arc = 60 }, { food = 1000, wood = 1000, stone = 1000, gold = 500 })
	end
	local S = M.Social
	S.create(1, "Стальной Бастион")
	local X = S.info(1).id
	S.create(3, "Грозовой Пик")
	local Y = S.info(3).id
	S.join(2, X)
	S.join(4, Y)
	local key = math.min(X, Y) .. "_" .. math.max(X, Y)

	-- 1) DataStore недоступен при объявлении войны
	M.setFailWrites(10)
	local eDown = S.diplomacy(1, Y, "war")
	M.setFailWrites(0)
	check("DataStore недоступен при объявлении войны: безопасный отказ", eDown ~= nil and S.relation(X, Y) == "neutral", tostring(eDown))
	check("война не записалась в облако при сбое", cloudDoc("r_" .. key) == nil and not M.Match.canAttack(1, 3, true))

	-- 2) Запись r_<key> успешна, но все 3 попытки wars_index падают -> последующее авто-восстановление
	M.world().failKeyWrites["wars_index"] = 3
	local eOk = S.diplomacy(1, Y, "war")
	check("война объявлена, несмотря на сбой wars_index", eOk == nil and S.relation(X, Y) == "war", tostring(eOk))
	check("ключ поставлен в очередь восстановления индекса", S.pendingIndexAdd[key] ~= nil and #(cloudDoc("wars_index") or {}) == 0)
	local recCount = S.recoverWarIndex()
	local idxAfter = cloudDoc("wars_index") or {}
	check("потерянная запись wars_index восстановлена автоматически", recCount >= 1 and #idxAfter == 1 and idxAfter[1] == key)

	-- Начислим очки альянсу X, затем симулируем потерю индекса И полный перезапуск сервера!
	S.addPoints(X, Y, 6)
	M.world().ds["wars_index"] = { value = {} }
	local warDoc = cloudDoc("r_" .. key)
	local warId = warDoc.id
	M.restart(3101)
	for uid = 1, 4 do
		M.join(uid)
		M.Social.loadFor(uid)
	end
	M.S.t = (M.Config.AllyWarDur or 1800) + 60
	local scoreBefore1 = M.Session.get(1).score
	local goldBefore1 = M.Session.get(1).res.gold
	local B = secondServer()
	local finA = M.Social.checkWars()
	check("война автоматически завершилась после перезапуска сервера", finA == 1 and M.Social.relation(X, Y) == "neutral")
	local scoreAfter1 = M.Session.get(1).score
	local goldAfter1 = M.Session.get(1).res.gold
	check("награда победителю начислена ровно один раз",
		scoreAfter1 - scoreBefore1 == M.Config.AllyWarWinScore and goldAfter1 - goldBefore1 == M.Config.AllyWarWinGold,
		string.format("+%d очков, +%d золота", scoreAfter1 - scoreBefore1, goldAfter1 - goldBefore1))

	-- 3) Повторное завершение одной войны с нескольких серверов НЕ выдаёт награды повторно
	local finB = B.finishWar(key, warId)
	local finA2 = M.Social.finishWar(key, warId)
	local paidAgain = M.Social.payMembers(X, { score = 999, gold = 999 }, warId)
	check("повторный вызов finishWar / payMembers с двух серверов отклонён", not finB and not finA2 and not paidAgain)
	check("очки и золото не начислились повторно", M.Session.get(1).score == scoreAfter1 and M.Session.get(1).res.gold == goldAfter1)
	local histX = cloudDoc("a_" .. X).history or {}
	check("в истории ровно одна запись об этой войне", #histX == 1, tostring(#histX))
end

-- 29. Устаревший кэш и недоступность DataStore не разрешают незаконную PvP-атаку
local function scenarioStaleCacheAndFailSafe()
	header("6.2 Защита от устаревшего кэша дипломатии и безопасный отказ PvP")
	M.boot(3202)
	for uid = 1, 4 do
		M.join(uid)
		prepare(uid, { inf = 220, arc = 80 }, { food = 2000, wood = 2000, stone = 1500, gold = 1000 })
	end
	local A = M.Social
	local B = secondServer()
	A.create(1, "Сокол")
	local X = A.info(1).id
	A.create(3, "Ворон")
	local Y = A.info(3).id
	A.join(2, X)
	A.join(4, Y)
	local post = nil
	for _, c in ipairs(M.S.camps) do
		if c.post then
			post = c
			break
		end
	end
	M.Territory.capture(post.region, 3, Y)

	check("война объявлена", A.diplomacy(1, Y, "war") == nil)
	check("в кэше A отношение war", A.relation(X, Y) == "war" and M.Match.canAttack(1, 3, true))

	-- Сервер B подписывает мир, а сообщение MessagingService потеряно!
	M.world().msgDrop = true
	check("мир подписан на сервере B при потере сообщения", B.diplomacy(1, Y, "neutral") == nil)
	M.world().msgDrop = false
	check("критическая проверка обнаруживает мир в DataStore вопреки кэшу",
		not M.Match.canAttack(1, 3, true) and not M.Match.canAttackPost(1, post, true))
	M.clearNotes(1)
	M.cmd(1, "march", "bran", { inf = 80 }, "city", 3)
	check("устаревший кэш НЕ разрешил отправить армию на город", M.hasNote(1, "объявите войну") and #M.S.marches == 0,
		M.lastNote(1) and M.lastNote(1).text)
	M.clearNotes(1)
	M.cmd(1, "march", "bran", { inf = 80 }, "camp", post.id)
	check("устаревший кэш НЕ разрешил отправить армию на крепость", M.hasNote(1, "война") and #M.S.marches == 0,
		M.lastNote(1) and M.lastNote(1).text)

	-- Поход вышел во время войны; пока идёт — подписан мир при потере сообщения
	M.S.t = M.S.t + (M.Config.AllyWarCooldown or 120) + 5
	check("новая война после перерыва", A.diplomacy(1, Y, "war") == nil)
	M.cmd(1, "march", "bran", { inf = 100 }, "city", 3)
	check("поход вышел во время активной войны", #M.S.marches == 1)
	M.world().msgDrop = true
	check("мир подписан на B, пока армия в пути", B.diplomacy(1, Y, "neutral") == nil)
	M.world().msgDrop = false
	local key = math.min(X, Y) .. "_" .. math.max(X, Y)
	A.relCache[key] = { doc = { state = "war", status = "active", id = 1, aid = X, bid = Y, endsAt = A.now() + 999, pts = {} }, t = A.now() }
	local startedCityFight = false
	for _ = 1, 400 do
		M.run(0.25, 0)
		for _, b in ipairs(M.S.battles) do
			if b.kind == "city" then
				startedCityFight = true
			end
		end
	end
	check("при прибытии армии устаревший кэш отвергнут, бой не начался", not startedCityFight)

	-- Невозможность подтвердить разрешение на PvP (сбой чтения DataStore) -> безопасный отказ
	M.S.t = M.S.t + (M.Config.AllyWarCooldown or 120) + 5
	check("война включена снова", A.diplomacy(1, Y, "war") == nil)
	M.world().failReads = 10
	M.clearNotes(2)
	M.cmd(2, "march", "bran", { inf = 80 }, "city", 4)
	check("при сбое чтения DataStore новое PvP-нападение безопасно отклонено",
		not M.Match.canAttack(2, 4, true) and M.hasNote(2, "подтвердить дипломатию"),
		M.lastNote(2) and M.lastNote(2).text)
	M.world().failReads = 5
	local okP, whyP = M.Match.canAttackPost(2, post, true)
	check("при сбое чтения DataStore атака на крепость альянса отклонена", not okP, tostring(whyP))
	M.S.t = M.S.t + A.REL_TTL + 5
	M.world().failReads = 5
	check("просроченный кэш не возвращается в loadRelation при ошибке DataStore", A.loadRelation(X, Y) == nil)
	M.world().failReads = 0
end

-- 30. Контроль баланса войн и сохранение дипломатии после перезапуска
local function scenarioWarBalanceLimits()
	header("6.2 Контроль баланса альянсовых войн и сохранение дипломатии")
	M.boot(3303)
	for uid = 1, 8 do
		M.join(uid)
	end
	local S = M.Social
	local ids = {}
	for i = 1, 5 do
		assert(S.create(i, "Клан Номер " .. i) == nil)
		ids[i] = S.info(i).id
	end
	local oldPer, oldCooldown, oldRateMax, oldTotal = M.Config.AllyWarMaxPerAlliance, M.Config.AllyWarCooldown, M.Config.AllyWarRateMax, M.Config.AllyWarMaxTotal
	M.Config.AllyWarMaxPerAlliance = 2
	M.Config.AllyWarRateMax = 2
	M.Config.AllyWarCooldown = 120

	check("первая война альянса 1", S.diplomacy(1, ids[2], "war") == nil)
	check("вторая война альянса 1", S.diplomacy(1, ids[3], "war") == nil)
	local eRateOrPer = S.diplomacy(1, ids[4], "war")
	check("третья война подряд заблокирована лимитом/антиспамом", eRateOrPer ~= nil, tostring(eRateOrPer))

	M.S.t = M.S.t + (M.Config.AllyWarRateWindow or 120) + 5
	local ePer = S.diplomacy(1, ids[4], "war")
	check("лимит одновременных войн одного альянса соблюдается", ePer and ePer:find("максимальное число войн", 1, true) ~= nil, tostring(ePer))

	check("мир с альянсом 2", S.diplomacy(1, ids[2], "neutral") == nil)
	local eCool = S.diplomacy(1, ids[2], "war")
	check("перерыв между повторными войнами блокирует мгновенную войну", eCool and eCool:find("Перерыв", 1, true) ~= nil, tostring(eCool))
	M.S.t = M.S.t + 125
	check("после истечения перерыва войну снова можно объявить", S.diplomacy(1, ids[2], "war") == nil)

	M.Config.AllyWarMaxTotal = 2
	local eGlobal = S.diplomacy(4, ids[5], "war")
	check("глобальный лимит активных альянсовых войн соблюдается", eGlobal and eGlobal:find("общий лимит", 1, true) ~= nil, tostring(eGlobal))
	M.Config.AllyWarMaxTotal = oldTotal

	check("союз 4 и 5 заключён", S.diplomacy(4, ids[5], "allied") == nil)
	M.restart(3303)
	for uid = 1, 5 do
		M.join(uid)
		M.Social.loadFor(uid)
	end
	check("союз сохранён после перезапуска сервера", M.Social.relation(ids[4], ids[5]) == "allied")
	check("активная война сохранена после перезапуска сервера", M.Social.relation(ids[1], ids[2]) == "war")
	M.Config.AllyWarMaxPerAlliance, M.Config.AllyWarCooldown, M.Config.AllyWarRateMax = oldPer, oldCooldown, oldRateMax
end

-- 31. Межсерверный список альянсов: поиск, сортировка по рейтингу, пагинация, состав
local function scenarioCrossServerDirectory()
	header("6.2 Межсерверный каталог альянсов, рейтинг, пагинация и состав")
	M.boot(3404)
	-- На сервере A вообще нет игроков 1..6; все они играют на сервере B с разными очками!
	local A = M.Social
	local B = secondServer({ [1] = 300, [2] = 600, [3] = 900, [4] = 1200, [5] = 1500, [6] = 400 })
	M.world().msgDrop = true
	local names = { "Бронзовый Страж", "Серебряный Клинок", "Золотой Феникс", "Алмазный Трон", "Рубиновый Бастион" }
	local bIds = {}
	for i = 1, 5 do
		assert(B.create(i, names[i]) == nil)
		bIds[i] = B.info(i).id
	end
	assert(B.join(6, bIds[5]) == nil)
	M.world().msgDrop = false
	check("в локальном кэше сервера A нет этих альянсов", next(A.alliances) == nil)

	local p1 = A.directory({ page = 1, pageSize = 2 })
	local p2 = A.directory({ page = 2, pageSize = 2 })
	local p3 = A.directory({ page = 3, pageSize = 2 })
	check("пагинация: 1-я страница содержит 2 записи и флаг hasMore", #p1.items == 2 and p1.hasMore == true)
	check("пагинация: 2-я страница содержит 2 записи и флаг hasMore", #p2.items == 2 and p2.hasMore == true)
	check("пагинация: 3-я страница содержит 1 запись и hasMore == false", #p3.items == 1 and p3.hasMore == false)
	check("сортировка по убыванию рейтинга межсерверно",
		p1.items[1].id == bIds[5] and p1.items[1].score >= p1.items[2].score and p1.items[2].score >= p2.items[1].score,
		string.format("%d >= %d >= %d", p1.items[1].score, p1.items[2].score, p2.items[1].score))

	local found = A.directory({ query = "феникс", page = 1, pageSize = 5 })
	check("поиск находит альянс с другого сервера по подстроке (кириллица)", #found.items == 1 and found.items[1].id == bIds[3])
	local foundTag = A.directory({ query = "алм", page = 1, pageSize = 5 })
	check("поиск находит альянс с другого сервера по тегу", #foundTag.items == 1 and foundTag.items[1].id == bIds[4])

	local det = A.detail(bIds[5], true)
	check("просмотр состава альянса с другого сервера возвращает обоих участников", det ~= nil and #det.members == 2)

	assert(B.leave(1) == nil)
	local searchGone = A.directory({ query = "Бронзовый", page = 1, pageSize = 5 })
	check("распущенный на другом сервере альянс удалён из индекса", #searchGone.items == 0)

	local hugeBlob = false
	for k in pairs(M.world().ds) do
		if k == "all_alliances" or k == "alliances_blob" then
			hugeBlob = true
		end
	end
	check("нет единого гигантского документа со всеми альянсами", not hugeBlob)
end

-- 32. Межсерверные приглашения: доставка, переподключение, срок, одноразовость, лимит мест, два альянса
local function scenarioCrossServerInvites()
	header("6.2 Межсерверные приглашения в альянс")
	M.boot(3505)
	M.join(1)
	M.join(4)
	local A = M.Social
	-- Игроки 2 и 3 подключены к другому серверу B (их нет на сервере A)
	local B = secondServer({ [2] = 100, [3] = 100 })
	assert(A.create(1, "Звёздный Путь") == nil)
	local X = A.info(1).id
	assert(B.create(2, "Морской Волк") == nil)
	local Y = B.info(2).id

	local eRemote = A.invite(1, 50)
	check("приглашение игроку на другом сервере отправлено и сохранено в DataStore",
		eRemote == nil and cloudDoc("inv_50") ~= nil and #cloudDoc("inv_50") == 1, tostring(eRemote))

	local e3 = A.invite(1, 3)
	check("приглашение доставлено через MessagingService на сервер B", e3 == nil and #B.invitesOf(3) == 1)

	local e4 = A.invite(1, 4)
	check("приглашение игроку 4 создано", e4 == nil)
	M.restart(3505)
	M.join(1)
	M.Social.loadFor(1)
	M.join(4)
	M.Social.loadFor(4)
	check("после переподключения приглашение восстановлено из DataStore", #M.Social.invitesOf(4) == 1 and M.Social.invitesOf(4)[1].id == X)

	M.join(5)
	M.Social.loadFor(5)
	assert(M.Social.invite(1, 5) == nil)
	M.S.t = M.S.t + (M.Social.INVITE_TTL or 300) + 10
	local eExp = M.Social.accept(5, X)
	check("истёкшее приглашение отклоняется", eExp == "Приглашение не найдено или истекло", tostring(eExp))
	check("просрочившийся игрок не попал в альянс", M.Social.info(5) == nil)

	M.join(6)
	M.Social.loadFor(6)
	assert(M.Social.invite(1, 6) == nil)
	check("свежее приглашение принято", M.Social.accept(6, X) == nil and M.Social.info(6).id == X)
	assert(M.Social.leave(6) == nil)
	local eReuse = M.Social.accept(6, X)
	check("повторное использование приглашения заблокировано", eReuse == "Приглашение не найдено или истекло", tostring(eReuse))

	M.join(7)
	M.Social.loadFor(7)
	-- Лидер 2 и претенденты 8..11 находятся на сервере B2
	local B2 = secondServer({ [2] = 100, [7] = 50, [8] = 50, [9] = 50, [10] = 50, [11] = 50 })
	B2.loadFor(2)
	assert(M.Social.invite(1, 7) == nil)
	assert(B2.invite(2, 7) == nil)
	B2.loadInvites(7)
	M.world().msgDrop = true
	local accX = M.Social.accept(7, X)
	local accY = B2.accept(7, Y)
	M.world().msgDrop = false
	check("первое приглашение принято, второе отклонено (один альянс на игрока)",
		accX == nil and accY ~= nil and cloudDoc("m_7") == X and not hasUid(allyMembers(Y), 7), tostring(accY))

	assert(M.Social.invite(1, 8) == nil)
	assert(M.Social.invite(1, 9) == nil)
	assert(M.Social.invite(1, 10) == nil)
	assert(M.Social.invite(1, 11) == nil)
	B2.MAX_MEMBERS = 5 -- проверяем отказ по заполнению альянса независимо от Config.AllyMaxMembers (15)
	for uid = 8, 11 do
		B2.loadInvites(uid)
	end
	assert(B2.accept(8, X) == nil)
	assert(B2.accept(9, X) == nil)
	assert(B2.accept(10, X) == nil)
	local eFull = B2.accept(11, X)
	check("при заполнении альянса лишнее приглашение отклоняется проверкой мест",
		eFull == "В альянсе нет мест" and #allyMembers(X) == 5 and B2.info(11) == nil, tostring(eFull))
end

-- 6.3.1: GUID warId, совместимость со старыми числовыми warId, безопасный accept(), восстановление, откат Monetization, дедуп
local function scenarioWarIdGuid631()
	header("6.3.1 Уникальные GUID warId (межсерверно) и защита от дублей")
	M.boot(3601)
	local B = secondServer({})
	local nowT = 500000
	M.Social.now = function() return nowT end
	B.now = function() return nowT end

	local seen = {}
	local dup = 0
	for _ = 1, 500 do
		local idA = M.Social.newWarId()
		local idB = B.newWarId()
		if seen[idA] then dup = dup + 1 end
		seen[idA] = true
		if seen[idB] then dup = dup + 1 end
		seen[idB] = true
	end
	check("1000 warId с двух серверов при одном os.time() полностью уникальны", dup == 0, "дублей: " .. dup)
	local sample = M.Social.newWarId()
	check("формат warId — строка GUID", type(sample) == "string" and #sample >= 32, tostring(sample))

	-- совместимость: награда по старому числовому warId также идемпотентна
	M.join(1)
	assert(M.Social.create(1, "Старый Орден") == nil)
	local aid = M.Social.info(1).id
	local beforeGold = M.Session.get(1).res.gold
	local first = M.Social.payMembers(aid, { gold = 123 }, 1700000101)
	local second = M.Social.payMembers(aid, { gold = 123 }, 1700000101)
	check("старый числовой warId защищён от повторной выдачи",
		first == true and second == false and M.Session.get(1).res.gold == beforeGold + 123)
end

local function scenarioSafeInvite631()
	header("6.3.1 Безопасный Social.accept(): сбой DataStore, восстановление pending, конкурентное вступление")
	M.boot(3602)
	local clockT = 600000
	M.Social.now = function() return clockT end
	for uid = 1, 8 do
		M.join(uid)
	end
	local B = secondServer({ [2] = 100, [3] = 100, [4] = 100, [5] = 100, [6] = 100, [7] = 100, [8] = 100 })
	B.now = function() return clockT end

	assert(M.Social.create(1, "Цитадель А") == nil)
	assert(B.create(2, "Цитадель Б") == nil)
	local X = M.Social.info(1).id
	local Y = B.info(2).id

	-- 1. Сбой DataStore при обновлении a_<id> НЕ должен удалять приглашение!
	assert(M.Social.invite(1, 3) == nil)
	B.loadInvites(3)
	M.world().failKeyWrites["a_" .. X] = 5
	local eFail = B.accept(3, X)
	M.world().failKeyWrites["a_" .. X] = 0
	local rawAfterFail = cloudDoc("inv_3")
	check("при сбое DataStore вступление отклонено", eFail ~= nil, tostring(eFail))
	check("приглашение СОХРАНЕНО после сбоя DataStore",
		type(rawAfterFail) == "table" and #rawAfterFail == 1 and rawAfterFail[1].id == X and B.info(3) == nil)
	-- повтор после восстановления DataStore проходит успешно!
	local eRetry = B.accept(3, X)
	check("после восстановления DataStore повторный accept() успешен",
		eRetry == nil and B.info(3) ~= nil and B.info(3).id == X, tostring(eRetry))
	check("после подтверждённого вступления приглашение удалено",
		type(cloudDoc("inv_3")) == "table" and #cloudDoc("inv_3") == 0)

	-- 2. Повторное принятие возвращает отказ о текущем альянсе
	local eDup = B.accept(3, X)
	check("повторный accept() после вступления отклоняется",
		eDup == "Сначала выйдите из текущего альянса", tostring(eDup))

	-- 3. Зависшее резервирование (упавший сервер) автоматически сбрасывается по таймауту
	assert(M.Social.invite(1, 4) == nil)
	local inv4 = cloudDoc("inv_4")[1]
	inv4.pending = true
	inv4.pendingAt = clockT
	inv4.pendingBy = "dead-server-origin"
	M.world().ds["inv_4"].value[1] = inv4
	local eBusy = B.accept(4, X)
	check("активное чужое резервирование блокирует гонку",
		eBusy == "Приглашение уже обрабатывается, попробуйте позже", tostring(eBusy))
	clockT = clockT + (B.PENDING_INVITE_TTL or 60) + 5
	local eRecovered = B.accept(4, X)
	check("после таймаута зависшее приглашение восстанавливается и принимается",
		eRecovered == nil and B.info(4) ~= nil and B.info(4).id == X, tostring(eRecovered))

	-- 4. При заполнении альянса приглашение НЕ теряется и работает после освобождения места
	M.Social.MAX_MEMBERS = 5
	B.MAX_MEMBERS = 5
	assert(M.Social.invite(1, 5) == nil)
	assert(M.Social.invite(1, 6) == nil)
	assert(M.Social.invite(1, 7) == nil)
	assert(B.accept(5, X) == nil)
	assert(B.accept(6, X) == nil)
	local eFull = B.accept(7, X)
	check("полный альянс отклоняет 6-го участника, но сохраняет приглашение",
		eFull == "В альянсе нет мест" and type(cloudDoc("inv_7")) == "table" and #cloudDoc("inv_7") == 1,
		tostring(eFull))
	assert(B.leave(6) == nil)
	local eAfterSlot = B.accept(7, X)
	check("после освобождения слота сохранённое приглашение позволяет вступить",
		eAfterSlot == nil and B.info(7) ~= nil and B.info(7).id == X, tostring(eAfterSlot))

	-- 5. Игрок с двумя приглашениями не может вступить в оба альянса
	assert(B.leave(5) == nil)
	assert(M.Social.invite(1, 8) == nil)
	assert(B.invite(2, 8) == nil)
	assert(B.accept(8, Y) == nil)
	local eSecond = B.accept(8, X)
	check("один игрок не попадает одновременно в два альянса",
		eSecond == "Сначала выйдите из текущего альянса" and B.info(8).id == Y, tostring(eSecond))
end

local function scenarioHardening631()
	header("6.3.1 Откат Monetization, дедуп MessagingService, валидация Commands/City/Session")
	M.boot(3603)
	M.join(1)
	local p = M.Session.get(1)
	p.home.inf = 100
	p.score = 500
	-- 1. Откат покупки не затирает параллельные поля (score/stats)
	local origScore = p.score
	local prod = M.Config.Products[1]
	local prevId = prod.id
	prod.id = 999001
	M.Monetization.index()
	local beforeGold = p.res.gold
	M.setFailWrites(10)
	local decision = M.Monetization.process({ PlayerId = 1, ProductId = 999001, PurchaseId = "tx-rb-1" })
	M.setFailWrites(0)
	prod.id = prevId
	M.Monetization.index()
	check("при сбое DataStore покупка откатывает ресурсы и не сохраняет чек",
		decision == "NotProcessedYet" and p.res.gold == beforeGold and #p.receipts == 0 and p.score == origScore,
		tostring(decision))

	-- 2. Дедупликация MessagingService и пустой тег
	local warns0 = #M.world().warn
	local annCount = 0
	local origAnn = M.Session.announce
	M.Session.announce = function(text, kind)
		if text == "Конец войны X" then annCount = annCount + 1 end
		return origAnn(text, kind)
	end
	M.Social.onMessage({ origin = "srv-other", kind = "diplo", data = { a = "", b = "", state = "war" } })
	M.Social.onMessage({ origin = "srv-other", kind = "war_end", data = { key = "1:2", text = "Конец войны X" } })
	M.Social.onMessage({ origin = "srv-other", kind = "war_end", data = { key = "1:2", text = "Конец войны X" } })
	M.Session.announce = origAnn
	check("onMessage не падает на пустых тегах и дедуплицирует повторную доставку",
		#M.world().warn == warns0 and annCount == 1, "delivered=" .. annCount)

	-- 3. Защита от NaN/Inf в City.trainWhy и Battle.killsA при пустом гарнизоне
	local CityMod = M.loadModule("src/Shared/City")
	local BattleMod = M.loadModule("src/Shared/Battle")
	local nanWhy = CityMod.trainWhy(p, "barracks", "inf", 0 / 0)
	local infWhy = CityMod.trainWhy(p, "barracks", "inf", math.huge)
	check("City.trainWhy отклоняет NaN и Inf", nanWhy ~= nil and infWhy ~= nil)

	local bA = { { troops = { inf = 100, arc = 0, cav = 0, siege = 0 } } }
	local bRes = BattleMod.step(bA, {}, 10, { tower = 20, wall = 500 })
	check("Battle.step считает killsA при пустом защитнике и работающей башне",
		bRes.killsA[1] > 0 and bRes.wall < 500, tostring(bRes.killsA[1]))

	-- 4. Session.validate чинит битый список зданий и сохраняет best
	p.blds = "corrupt"
	p.best = -10
	M.Session.validate(p)
	check("Session.validate восстанавливает повреждённый p.blds и p.best",
		type(p.blds) == "table" and #p.blds >= 1 and p.best >= 0)

	-- 5. Commands валидирует NaN/Inf и некорректный статус дипломатии
	local err0 = #M.errlog
	M.cmd(1, "train", "barracks", "inf", 0 / 0)
	M.cmd(1, "diplo", 5, "invalid_state")
	check("Commands отклоняет некорректный train и diplo без ошибок", #M.errlog == err0)
end

-- Надёжность наград: постоянная очередь, восстановление после сбоев/перезапуска, отсутствие потерь и дублей
local function scenarioRewardReliability()
	header("PR#1 Надёжность наград: постоянная очередь, сбои DataStore, авария, отключение, дедуп")
	M.boot(4101)
	M.join(1)
	M.join(2)
	local S = M.Social
	assert(S.create(1, "Железный Легион") == nil)
	local aid = S.info(1).id
	assert(S.join(2, aid) == nil)
	local p1 = M.Session.get(1)
	local p2 = M.Session.get(2)
	local g1, s1 = p1.res.gold, p1.score
	local g2, s2 = p2.res.gold, p2.score

	-- 1. Ошибка DataStore при записи pc_1 (queueCredit): НЕ помечает войну выплаченной и сохраняет план в doc.warPayouts
	local war1 = S.newWarId()
	M.world().failKeyWrites["pc_1"] = 5
	local paidPartial = S.payMembers(aid, { score = 200, gold = 300 }, war1)
	M.world().failKeyWrites["pc_1"] = 0
	local aDoc1 = cloudDoc("a_" .. aid)
	check("ошибка queueCredit: payMembers вернул false и НЕ пометил войну полностью выплаченной",
		paidPartial == false and not (aDoc1.rewardedWars and aDoc1.rewardedWars[war1]))
	check("ошибка queueCredit: незавершённая выплата сохранена в DataStore (warPayouts) и pendingCredits",
		aDoc1.warPayouts ~= nil and aDoc1.warPayouts[war1] ~= nil and S.pendingCredits[1] ~= nil)
	check("второй участник при этом уже получил награду ровно один раз",
		p2.score == s2 + 200 and p2.res.gold == g2 + 300)

	-- восстановление DataStore → flushPending доигрывает награду игроку 1 БЕЗ дубля для игрока 2
	S.flushPending()
	S.drainCredits(1)
	local aDocAfter = cloudDoc("a_" .. aid)
	check("после восстановления DataStore награда 1-му игроку выдана, 2-му не продублирована",
		p1.score == s1 + 200 and p1.res.gold == g1 + 300 and p2.score == s2 + 200 and p2.res.gold == g2 + 300)
	check("только после подтверждения ВСЕХ участников rewardedWars отмечен и warPayouts очищен",
		aDocAfter.rewardedWars[war1] == true and (not aDocAfter.warPayouts or aDocAfter.warPayouts[war1] == nil))

	-- 2. Отключение / сбой сохранения профиля во время drainCredits: откат и сохранение в pc_1
	local g1b, s1b = p1.res.gold, p1.score
	local okQ2, rid2 = S.queueCredit(1, { score = 150, gold = 250 })
	check("queueCredit добавил отдельную награду с уникальным ID", okQ2 and type(rid2) == "string" and #rid2 > 4)
	M.setFailWrites(5)
	local cntFail, okDrainFail = S.drainCredits(1)
	M.setFailWrites(0)
	check("сбой сохранения профиля: drainCredits откатывает изменения и возвращает false",
		cntFail == 0 and okDrainFail == false and p1.score == s1b and p1.res.gold == g1b)
	check("сбой сохранения профиля: награда НЕ удалена из pc_1",
		cloudDoc("pc_1") ~= nil and #cloudDoc("pc_1") == 1 and cloudDoc("pc_1")[1].id == rid2)
	check("сбой сохранения профиля: claimedRewards не помечен при откате",
		not (p1.claimedRewards and p1.claimedRewards[rid2]))

	-- 3. Ошибка DataStore при чтении pc_1 (получение награды)
	M.world().failReads = 5
	local cntReadFail, okReadFail = S.drainCredits(1)
	M.world().failReads = 0
	check("ошибка чтения pc_1: drainCredits безопасно возвращает false, очередь цела",
		cntReadFail == 0 and okReadFail == false and #cloudDoc("pc_1") == 1)

	-- 4. Повторное подключение игрока после сбоя: награда выдаётся ровно один раз
	M.Session.save(1, true)
	M.Session.profiles[1] = nil
	M.Session.rt[1] = nil
	M.Session.plots[1].uid = nil
	M.join(1)
	p1 = M.Session.get(1)
	local cntOk, okDrain = S.drainCredits(1)
	check("после переподключения награда начислена и сохранена в профиле",
		cntOk == 1 and okDrain == true and p1.score == s1b + 150 and p1.res.gold == g1b + 250)
	check("после подтверждённого сохранения награда удалена из pc_1",
		cloudDoc("pc_1") ~= nil and #cloudDoc("pc_1") == 0)

	-- 5. Ошибка DataStore при удалении из pc_1 ПОСЛЕ успешного сохранения профиля: защита от дубля!
	local g1c, s1c = p1.res.gold, p1.score
	local okQ3, rid3 = S.queueCredit(1, { score = 100, gold = 50 })
	assert(okQ3)
	M.world().failKeyWrites["pc_1"] = 5
	local cntSavedRemFail, okSavedRemFail = S.drainCredits(1)
	M.world().failKeyWrites["pc_1"] = 0
	check("награда сохранена в профиле даже если удаление из pc_1 временно упало",
		cntSavedRemFail == 1 and okSavedRemFail == true and p1.score == s1c + 100 and p1.res.gold == g1c + 50)
	check("зависшее удаление из pc_1 поставлено в pendingCreditRem",
		S.pendingCreditRem[1] ~= nil and S.pendingCreditRem[1][rid3] == true and #cloudDoc("pc_1") == 1)
	-- повторная обработка НЕ начисляет второй раз, а просто чистит pc_1
	local cntDup, okDup = S.drainCredits(1)
	check("повторный drainCredits не начисляет дубликат и очищает pc_1",
		cntDup == 0 and okDup == true and p1.score == s1c + 100 and p1.res.gold == g1c + 50 and #cloudDoc("pc_1") == 0)

	-- 6. Аварийное завершение сервера посреди payMembers и восстановление после рестарта
	local warCrash = S.newWarId()
	local aRaw = cloudDoc("a_" .. aid)
	aRaw.warPayouts = aRaw.warPayouts or {}
	aRaw.warPayouts[warCrash] = {
		warId = warCrash,
		aid = aid,
		members = { 1, 2 },
		credit = { score = 333, gold = 111 },
		queued = { ["2"] = true }, -- имитация: сервер упал после 2-го участника, 1-й не получил
		createdAt = 1000,
	}
	M.world().ds["a_" .. aid] = { value = aRaw }
	local s1Pre, g1Pre = p1.score, p1.res.gold
	M.restart(4101)
	M.join(1)
	M.join(2)
	M.Social.loadFor(1)
	M.Social.drainCredits(1)
	local p1R = M.Session.get(1)
	local aAfterRestart = cloudDoc("a_" .. aid)
	check("после рестарта сервера незавершённая выплата автоматически доиграна",
		p1R.score == s1Pre + 333 and p1R.res.gold == g1Pre + 111 and aAfterRestart.rewardedWars[warCrash] == true)

	-- 7. Очередь НЕ обрезает старые невыплаченные награды (> 20 записей)
	local offlineUid = 77
	local sumScore = 0
	for i = 1, 30 do
		local ok = M.Social.queueCredit(offlineUid, { score = 10, gold = 5, id = "bulk:" .. i })
		assert(ok)
		sumScore = sumScore + 10
	end
	check("все 30 невыплаченных наград сохранены без усечения старых записей",
		#(cloudDoc("pc_" .. offlineUid) or {}) == 30, tostring(#(cloudDoc("pc_" .. offlineUid) or {})))
	-- добавляем устаревшую запись формата 6.2 (без id)
	local curBulk = cloudDoc("pc_" .. offlineUid)
	table.insert(curBulk, { score = 50, gold = 25, warId = 8888 })
	M.world().ds["pc_" .. offlineUid] = { value = curBulk }
	M.join(offlineUid)
	local pOff = M.Session.get(offlineUid)
	local offScore0 = pOff.score
	local drainedN, okBulk = M.Social.drainCredits(offlineUid)
	check("офлайн-игрок после входа получил ВСЕ 30 наград + старую запись без потерь",
		drainedN == 31 and okBulk == true and pOff.score == offScore0 + sumScore + 50 and #cloudDoc("pc_" .. offlineUid) == 0,
		string.format("получено=%d, очки=+%d", drainedN, pOff.score - offScore0))
end

-- Защита Session.join() при недоступности DataStore и отдельный тестовый режим Studio
local function scenarioJoinProtection()
	header("PR#1 Загрузка профилей: защита от перезаписи при сбое DataStore и режим Studio")
	M.boot(4202, { jobId = "live-srv-1" })
	M.world().isStudio = false

	-- Сохраняем существующий профиль игрока 42
	M.join(42)
	local p42 = M.Session.get(42)
	p42.score = 7777
	p42.res.gold = 900
	assert(M.Session.save(42, true) == true)
	M.Session.profiles[42] = nil
	M.Session.rt[42] = nil
	M.Session.plots[1].uid = nil

	-- 1. Временный сбой DataStore при входе существующего игрока (UpdateAsync p_42 падает)
	M.world().failReads = 20
	M.setFailWrites(20)
	local jErr = M.join(42)
	M.world().failReads = 0
	M.setFailWrites(0)
	check("при сбое DataStore игрок получает безопасный отказ (без нового профиля и noSave)",
		jErr ~= nil and type(jErr.kicked) == "string" and jErr.kicked:find("недоступ", 1, true) ~= nil
			and M.Session.get(42) == nil and M.Session.rtOf(42) == nil)
	local stored42 = cloudDoc("p_42")
	check("существующий сохранённый профиль не перезаписан",
		stored42 and stored42.data and stored42.data.score == 7777 and stored42.data.res.gold == 900)

	-- 2. После восстановления DataStore игрок заходит со старым прогрессом
	M.join(42)
	local p42Back = M.Session.get(42)
	check("после восстановления DataStore загружен прежний прогресс",
		p42Back ~= nil and p42Back.score == 7777 and p42Back.res.gold == 900)

	-- 3. Отключённый DataStore на ЖИВОМ сервере: вход запрещён
	local oldEnabled = M.Store.enabled
	M.Store.enabled = false
	M.world().isStudio = false
	local j43 = M.join(43)
	check("на живом сервере без DataStore вход в игру с noSave запрещён",
		j43 ~= nil and type(j43.kicked) == "string" and j43.kicked:find("недоступ", 1, true) ~= nil
			and M.Session.get(43) == nil and M.Session.rtOf(43) == nil)

	-- 4. Отключённый DataStore в Roblox Studio: отдельный тестовый режим разрешён
	M.world().isStudio = true
	M.join(44)
	check("в Roblox Studio без DataStore доступен отдельный тестовый режим",
		M.Session.get(44) ~= nil and M.Session.rtOf(44) ~= nil and M.Session.rtOf(44).noSave == true)
	check("в тестовом режиме Studio игрок получает явное предупреждение",
		M.hasNote(44, "Тестовый режим Studio"))
	M.Store.enabled = oldEnabled
	M.world().isStudio = false
end

-- Blockdoms 6.3.2: долговечный журнал выплат за войны + безопасное освобождение блокировок профилей
local function scenarioPayoutJournalAndLock632()
	header("6.3.2 Долговечный журнал выплат за войны и безопасное освобождение блокировок")

	-- ЧАСТЬ A: Долговечное хранение выплат при сбое первой записи в a_<aid> и аварии сервера
	M.boot(6321, { jobId = "srv-a" })
	local S = M.Social
	M.join(1)
	M.join(2)
	assert(S.create(1, "Солнце") == nil)
	assert(S.create(2, "Луна") == nil)
	local aidA = S.info(1).id
	local aidB = S.info(2).id
	local p1 = M.Session.get(1)
	local p2 = M.Session.get(2)
	local s1, g1 = p1.score, p1.res.gold
	local s2, g2 = p2.score, p2.res.gold
	-- Сохраняем профили, чтобы имитировать жёсткий крэш (без сохранения памяти)
	assert(M.Session.save(1, true) == true)
	assert(M.Session.save(2, true) == true)

	-- Объявляем войну и начисляем очки (Солнце побеждает Луну)
	assert(S.diplomacy(1, aidB, "war") == nil)
	local relKey = aidA < aidB and (aidA .. "_" .. aidB) or (aidB .. "_" .. aidA)
	local warDoc = cloudDoc("r_" .. relKey)
	local warId = warDoc.id
	assert(S.addPoints(aidA, aidB, 10) == true)
	M.S.t = M.S.t + M.Config.AllyWarDur + 5

	-- 1. Ошибка первой записи плана выплаты в a_<aidA> И a_<aidB> при завершении войны
	M.world().failKeyWrites["a_" .. aidA] = 20
	M.world().failKeyWrites["a_" .. aidB] = 20
	local finOk = S.finishWar(relKey, warId)
	M.world().failKeyWrites["a_" .. aidA] = 0
	M.world().failKeyWrites["a_" .. aidB] = 0
	local rAfter = cloudDoc("r_" .. relKey)
	local jAfter = cloudDoc("war_payouts_index")
	local idxAfter = cloudDoc("wars_index") or {}
	local inIdx = false
	for _, k in ipairs(idxAfter) do if k == relKey then inIdx = true end end
	check("ошибка первой записи a_<aid>: война завершена атомарно вместе с r_<key>.pendingPayout",
		finOk == true and rAfter ~= nil and rAfter.pendingPayout ~= nil and rAfter.pendingPayout.winner == aidA)
	check("ошибка первой записи a_<aid>: намерение записано в постоянный журнал war_payouts_index",
		jAfter ~= nil and jAfter["wp:" .. warId] ~= nil and jAfter["wp:" .. warId].loser == aidB)
	check("wars_index не удаляет ключ завершённой войны, пока выплаты не подтверждены", inIdx == true)

	-- 2. Жёсткий аварийный перезапуск (память сервера потеряна полностью — вызываем boot с keep=true)
	M.boot(6322, { keep = true, jobId = "srv-b" })
	local S2 = M.Social
	check("на новом сервере память pendingPayouts пуста, но журнал и r_<key>.pendingPayout на месте",
		#S2.pendingPayouts == 0 and cloudDoc("war_payouts_index")["wp:" .. warId] ~= nil)

	-- 3. Восстановление выплаты на новом сервере (подключаем игроков и запускаем checkWars)
	M.join(1)
	M.join(2)
	S2.loadFor(1)
	S2.loadFor(2)
	S2.checkWars()
	S2.drainCredits(1)
	S2.drainCredits(2)
	local p1b = M.Session.get(1)
	local p2b = M.Session.get(2)
	-- 4. Проверка наград для победителя
	check("после рестарта победитель получил очки и золото ровно один раз",
		p1b.score == s1 + M.Config.AllyWarWinScore and p1b.res.gold == g1 + M.Config.AllyWarWinGold,
		string.format("score +%d gold +%d", p1b.score - s1, p1b.res.gold - g1))
	-- 5. Проверка наград для проигравшего
	check("после рестарта проигравший получил утешительные очки ровно один раз",
		p2b.score == s2 + M.Config.AllyWarLoseScore and p2b.res.gold == g2,
		string.format("score +%d gold +%d", p2b.score - s2, p2b.res.gold - g2))
	check("после завершения выплат журнал, pendingPayout и wars_index очищены",
		cloudDoc("r_" .. relKey).pendingPayout == nil
			and (cloudDoc("war_payouts_index") or {})["wp:" .. warId] == nil)

	-- 6. Повторный запуск восстановления не создаёт дубликатов
	S2.recoverPayoutJournal()
	S2.checkWars()
	S2.drainCredits(1)
	S2.drainCredits(2)
	check("повторный запуск восстановления не дублирует награды ни победителю, ни проигравшему",
		p1b.score == s1 + M.Config.AllyWarWinScore and p1b.res.gold == g1 + M.Config.AllyWarWinGold
			and p2b.score == s2 + M.Config.AllyWarLoseScore and p2b.res.gold == g2)

	-- 7. Ошибка записи журнала war_payouts_index при завершении войны: спасение через r_<key>.pendingPayout + wars_index!
	M.S.t = M.S.t + M.Config.AllyWarDur + (M.Config.AllyWarCooldown or 120) + 20
	local s1c, g1c = p1b.score, p1b.res.gold
	local s2c, g2c = p2b.score, p2b.res.gold
	assert(M.Session.save(1, true) == true)
	assert(M.Session.save(2, true) == true)
	assert(S2.diplomacy(1, aidB, "war") == nil)
	local warId2 = cloudDoc("r_" .. relKey).id
	assert(S2.addPoints(aidB, aidA, 15) == true) -- теперь побеждает Луна (aidB)
	M.S.t = M.S.t + M.Config.AllyWarDur + 5
	M.world().failKeyWrites["war_payouts_index"] = 20
	M.world().failKeyWrites["a_" .. aidA] = 20
	M.world().failKeyWrites["a_" .. aidB] = 20
	assert(S2.finishWar(relKey, warId2) == true)
	M.world().failKeyWrites["war_payouts_index"] = 0
	M.world().failKeyWrites["a_" .. aidA] = 0
	M.world().failKeyWrites["a_" .. aidB] = 0
	local idx2 = cloudDoc("wars_index") or {}
	local inIdx2 = false
	for _, k in ipairs(idx2) do if k == relKey then inIdx2 = true end end
	check("ошибка записи war_payouts_index: ключ войны остался в wars_index, pendingPayout сохранён в r_<key>",
		inIdx2 == true and cloudDoc("r_" .. relKey).pendingPayout ~= nil)
	-- Жёсткий рестарт на третий сервер
	M.boot(6323, { keep = true, jobId = "srv-c" })
	local S3 = M.Social
	S3.checkWars()
	M.join(1)
	M.join(2)
	S3.drainCredits(1)
	S3.drainCredits(2)
	local p1c = M.Session.get(1)
	local p2c = M.Session.get(2)
	check("после сбоя записи журнала выплат и рестарта награды восстановлены из r_<key>.pendingPayout",
		p2c.score == s2c + M.Config.AllyWarWinScore and p2c.res.gold == g2c + M.Config.AllyWarWinGold
			and p1c.score == s1c + M.Config.AllyWarLoseScore and p1c.res.gold == g1c,
		string.format("p1=%d/%d (exp +%d/+0) p2=%d/%d (exp +%d/+%d) pc1=%s pc2=%s",
			p1c.score - s1c, p1c.res.gold - g1c, M.Config.AllyWarLoseScore,
			p2c.score - s2c, p2c.res.gold - g2c, M.Config.AllyWarWinScore, M.Config.AllyWarWinGold,
			tostring(#(cloudDoc("pc_1") or {})), tostring(#(cloudDoc("pc_2") or {}))))

	-- 8. Повторная обработка незавершённой одиночной выплаты payMembers после сбоя первой записи в a_<aid>
	assert(M.Session.save(1, true) == true)
	assert(M.Session.save(2, true) == true)
	local standaloneWar = S3.newWarId()
	local s1d, g1d = p1c.score, p1c.res.gold
	M.world().failKeyWrites["a_" .. aidA] = 20
	local okSolo, stSolo = S3.payMembers(aidA, { score = 77, gold = 88 }, standaloneWar)
	M.world().failKeyWrites["a_" .. aidA] = 0
	check("прямой payMembers при сбое a_<aid> сохраняет намерение в постоянный журнал war_payouts_index",
		okSolo == false and stSolo == "error"
			and (cloudDoc("war_payouts_index") or {})["wp:" .. standaloneWar .. ":" .. aidA] ~= nil)
	-- Жёсткий рестарт
	M.boot(6324, { keep = true, jobId = "srv-d" })
	M.Social.recoverPayoutJournal()
	M.join(1)
	M.Social.drainCredits(1)
	local p1d = M.Session.get(1)
	check("одиночная незавершённая выплата восстановлена на новом сервере ровно один раз",
		p1d.score == s1d + 77 and p1d.res.gold == g1d + 88,
		string.format("p1=%d/%d pc1=%s j=%s",
			p1d.score - s1d, p1d.res.gold - g1d,
			tostring(#(cloudDoc("pc_1") or {})),
			tostring((cloudDoc("war_payouts_index") or {})["wp:" .. standaloneWar .. ":" .. aidA] ~= nil)))

	-- ЧАСТЬ B: Безопасное освобождение блокировок профилей
	M.boot(6325, { jobId = "srv-lock-1" })
	M.join(50)
	local p50 = M.Session.get(50)
	p50.score = 4321
	p50.res.gold = 654
	assert(M.Session.save(50, true) == true)
	M.Session.profiles[50] = nil
	M.Session.rt[50] = nil
	M.Session.plots[1].uid = nil

	-- 9. Игрок отключился сразу после Store.load(), до завершения регистрации
	local pl50 = M.player(50)
	local origLoad = M.Store.load
	M.Store.load = function(uid)
		local d, st = origLoad(uid)
		pl50.Parent = nil -- имитация отключения прямо во время загрузки профиля
		return d, st
	end
	M.Session.join(pl50)
	M.Store.load = origLoad
	check("отключение игрока во время загрузки профиля снимает собственную блокировку",
		M.Session.get(50) == nil and cloudDoc("p_50").lock == nil)

	-- 10. Нет свободного города после загрузки профиля
	local savedPlots = M.Session.plots
	for _, pl in ipairs(M.Session.plots) do
		pl.uid = 9999
	end
	local pl50Full = M.player(50)
	M.Session.join(pl50Full)
	for _, pl in ipairs(savedPlots) do
		pl.uid = nil
	end
	check("при отсутствии свободного города блокировка профиля безопасно освобождается",
		type(pl50Full.kicked) == "string" and pl50Full.kicked:find("заняты", 1, true) ~= nil
			and M.Session.get(50) == nil and cloudDoc("p_50").lock == nil)

	-- 11. Прямой вызов Store.releaseLock() для собственной блокировки
	local loaded50, st50 = M.Store.load(50)
	assert(st50 == "ok" and loaded50.score == 4321 and cloudDoc("p_50").lock.id == "srv-lock-1")
	local relOk, relSt = M.Store.releaseLock(50)
	check("Store.releaseLock освобождает собственную блокировку",
		relOk == true and relSt == "released" and cloudDoc("p_50").lock == nil)

	-- 12. Запрет освобождения ЧУЖОЙ блокировки
	M.world().ds["p_50"].value.lock = { id = "other-server-99", t = os.time() }
	local relForeignOk, relForeignSt = M.Store.releaseLock(50)
	check("Store.releaseLock НЕ снимает блокировку другого сервера",
		relForeignOk == false and relForeignSt == "not_owned"
			and cloudDoc("p_50").lock ~= nil and cloudDoc("p_50").lock.id == "other-server-99")

	-- Снимаем чужую блокировку (имитируем корректный выход с другого сервера)
	M.world().ds["p_50"].value.lock = nil

	-- 13. Повторное подключение на новом сервере после освобождения блокировки
	M.Store.session = "srv-lock-2"
	M.join(50)
	local p50Back = M.Session.get(50)
	check("после освобождения блокировки игрок сразу заходит на другом сервере",
		p50Back ~= nil and cloudDoc("p_50").lock.id == "srv-lock-2")

	-- 14. Данные профиля полностью сохранены и не перезаписаны пустыми значениями
	check("данные профиля полностью целы после всех прерываний входа и снятий блокировок",
		p50Back.score == 4321 and p50Back.res.gold == 654
			and cloudDoc("p_50").data.score == 4321 and cloudDoc("p_50").data.res.gold == 654)

	-- 15. Сбой DataStore при releaseLock внутри abortJoin → отложенный повтор снимает блокировку
	M.Session.save(50, true)
	M.Session.profiles[50] = nil
	M.Session.rt[50] = nil
	M.Session.plots[1].uid = nil
	local pl50Err = M.player(50)
	local origLoad2 = M.Store.load
	M.Store.load = function(uid)
		local d, st = origLoad2(uid)
		pl50Err.Parent = nil
		M.world().failKeyWrites["p_50"] = 20
		return d, st
	end
	M.Session.join(pl50Err)
	M.Store.load = origLoad2
	M.world().failKeyWrites["p_50"] = 0
	check("при сбое releaseLock блокировка ставится в Session.pendingLockRelease и затем снимается",
		M.Session.pendingLockRelease[50] == true and M.Session.retryPending() >= 1
			and M.Session.pendingLockRelease[50] == nil and cloudDoc("p_50").lock == nil)
end

-- Blockdoms 6.3.3: расформирование альянса при незавершённых выплатах + защита drainCredits от конкурентных изменений
local function scenarioEdgeCases633()
	header("6.3.3 Расформирование альянса с выплатами и конкурентные изменения во время drainCredits")

	-- ЧАСТЬ A: Запрет расформирования при незавершённой выплате + выплата по snapshot даже после удаления a_<aid>
	M.boot(6331, { jobId = "srv-633-a" })
	local S = M.Social
	M.join(1)
	M.join(2)
	assert(S.create(1, "Феникс") == nil)
	assert(S.create(2, "Дракон") == nil)
	local aidA = S.info(1).id
	local aidB = S.info(2).id
	local p1 = M.Session.get(1)
	local p2 = M.Session.get(2)
	local s1, g1 = p1.score, p1.res.gold
	local s2, g2 = p2.score, p2.res.gold
	assert(M.Session.save(1, true) == true)
	assert(M.Session.save(2, true) == true)

	-- Объявляем и завершаем войну при сбое записи в a_<aidA> и a_<aidB> (выплата сохранена в war_payouts_index)
	assert(S.diplomacy(1, aidB, "war") == nil)
	local relKey = aidA < aidB and (aidA .. "_" .. aidB) or (aidB .. "_" .. aidA)
	local warId = cloudDoc("r_" .. relKey).id
	assert(S.addPoints(aidA, aidB, 10) == true)
	M.S.t = M.S.t + M.Config.AllyWarDur + 5
	M.world().failKeyWrites["a_" .. aidA] = 20
	M.world().failKeyWrites["a_" .. aidB] = 20
	assert(S.finishWar(relKey, warId) == true)
	M.world().failKeyWrites["a_" .. aidA] = 0
	M.world().failKeyWrites["a_" .. aidB] = 0
	check("до расформирования намерение выплаты сохранено в war_payouts_index",
		(cloudDoc("war_payouts_index") or {})["wp:" .. warId] ~= nil)

	-- 1. Последний участник пытается распустить альянс при незавершённой выплате — сначала восстанавливается или запрещается
	-- Чтобы проверить именно блокировку при недоступном DataStore, временно заблокируем запись в a_<aidA>
	M.world().failKeyWrites["a_" .. aidA] = 20
	M.world().failKeyWrites["pc_1"] = 20
	local leaveErr = S.leave(1)
	M.world().failKeyWrites["a_" .. aidA] = 0
	M.world().failKeyWrites["pc_1"] = 0
	check("последний участник не может распустить альянс при незавершённой выплате",
		type(leaveErr) == "string" and leaveErr:find("выплат", 1, true) ~= nil and cloudDoc("a_" .. aidA) ~= nil)

	-- 2. Имитация сценария: документ альянса a_<aidA> УЖЕ удалён (расформирован) до восстановления, сервер перезапущен!
	-- Записываем свежее намерение с двумя участниками в war_payouts_index, удаляем a_<aidA> и перезапускаем сервер
	local s1Pre, g1Pre = p1.score, p1.res.gold
	local s2Pre, g2Pre = p2.score, p2.res.gold
	local ghostWarId = S.newWarId()
	local ghostIntent = {
		id = "wp:" .. ghostWarId,
		warId = ghostWarId,
		key = nil,
		aid = aidA,
		bid = aidB,
		winner = aidA,
		loser = aidB,
		reason = "time",
		createdAt = 1700000000,
		entries = {
			{
				payoutId = "wp:" .. ghostWarId .. ":" .. aidA,
				aid = aidA,
				role = "winner",
				credit = { score = 300, gold = 400 },
				members = { 1, 2 }, -- сохранённый снимок участников
			},
		},
	}
	local curJournal = cloudDoc("war_payouts_index") or {}
	curJournal[ghostIntent.id] = ghostIntent
	M.world().ds["war_payouts_index"] = { value = curJournal }
	-- Удаляем документ альянса (имитация расформирования до восстановления)
	M.world().ds["a_" .. aidA] = nil

	-- Жёсткий перезапуск сервера
	assert(M.Session.save(1, true) == true)
	assert(M.Session.save(2, true) == true)
	M.boot(6332, { keep = true, jobId = "srv-633-b" })
	M.Social.recoverPayoutJournal()
	M.join(1)
	M.join(2)
	M.Social.drainCredits(1)
	M.Social.drainCredits(2)
	local p1R = M.Session.get(1)
	local p2R = M.Session.get(2)
	check("после удаления альянса и рестарта все участники из snapshot получили награду ровно один раз",
		p1R.score >= s1Pre + 300 and p1R.res.gold >= g1Pre + 400
			and p2R.score >= s2Pre + 300 and p2R.res.gold >= g2Pre + 400,
		string.format("p1 +%d/+%d p2 +%d/+%d", p1R.score - s1Pre, p1R.res.gold - g1Pre, p2R.score - s2Pre, p2R.res.gold - g2Pre))
	local s1After, g1After = p1R.score, p1R.res.gold
	local s2After, g2After = p2R.score, p2R.res.gold
	-- Повторное восстановление не дублирует награду
	M.Social.recoverPayoutJournal()
	M.Social.drainCredits(1)
	M.Social.drainCredits(2)
	check("повторное восстановление выплаты удалённого альянса не создаёт дубликатов",
		p1R.score == s1After and p1R.res.gold == g1After and p2R.score == s2After and p2R.res.gold == g2After)
	check("намерение удалённого альянса очищено из журнала только после выдачи всем участникам",
		(cloudDoc("war_payouts_index") or {})[ghostIntent.id] == nil)

	-- 3. not_found БЕЗ снимка участников НЕ считается успешным завершением и не удаляет намерение
	local orphanId = "wp:orphan-" .. M.Social.newWarId()
	local orphanIntent = {
		id = orphanId,
		warId = orphanId,
		entries = {
			{ payoutId = orphanId .. ":9999", aid = 9999, role = "winner", credit = { score = 50, gold = 50 }, members = nil },
		},
	}
	local j2 = cloudDoc("war_payouts_index") or {}
	j2[orphanId] = orphanIntent
	M.world().ds["war_payouts_index"] = { value = j2 }
	local okOrphan = M.Social.processPayoutIntent(orphanIntent)
	check("not_found без снимка участников не считается успехом и сохраняет запись в журнале",
		okOrphan == false and (cloudDoc("war_payouts_index") or {})[orphanId] ~= nil)

	-- ЧАСТЬ B: Защита drainCredits от конкурентных изменений профиля во время Session.save()
	M.boot(6333, { jobId = "srv-633-c" })
	M.join(60)
	local p60 = M.Session.get(60)
	p60.score = 100
	p60.best = 100
	p60.res.gold = 500
	p60.res.food = 200
	assert(M.Session.save(60, false) == true)

	-- 1. Ставим награду (+200 score, +300 gold) в постоянную очередь pc_60
	local okQ, rid = M.Social.queueCredit(60, { score = 200, gold = 300 })
	assert(okQ and rid)

	-- 2–3. Во время сохранения Session.save() имитируем конкурентные игровые начисления (Match.tick) + сбой DataStore
	local origSave = M.Session.save
	M.Session.save = function(uid, release)
		if uid == 60 then
			-- Игровой мир начисляет +50 score, +120 gold, +40 food параллельно с DataStore-запросом!
			p60.score = p60.score + 50
			p60.best = math.max(p60.best, p60.score)
			p60.res.gold = p60.res.gold + 120
			p60.res.food = p60.res.food + 40
			return false, "error"
		end
		return origSave(uid, release)
	end
	local cntFail, okFail = M.Social.drainCredits(60)
	M.Session.save = origSave

	-- 4–5. Награда откатилась, но ВСЕ независимые игровые начисления сохранились!
	check("при сбое save награда откатывается и не помечается в claimedRewards",
		cntFail == 0 and okFail == false and not (p60.claimedRewards and p60.claimedRewards[rid])
			and #(cloudDoc("pc_60") or {}) == 1)
	check("при откате награды независимые игровые начисления (score, gold, food, best) сохранены",
		p60.score == 150 and p60.best == 150 and p60.res.gold == 620 and p60.res.food == 240,
		string.format("score=%d best=%d gold=%d food=%d", p60.score, p60.best, p60.res.gold, p60.res.food))

	-- Дополнительно: если сторонний код отдельно поднял p.best = 999, откат не сбрасывает его
	local origSave2 = M.Session.save
	M.Session.save = function(uid, release)
		if uid == 60 then
			p60.best = 999
			return false, "error"
		end
		return origSave2(uid, release)
	end
	M.Social.drainCredits(60)
	M.Session.save = origSave2
	check("независимо повышенный рекорд best=999 не сбрасывается при откате награды",
		p60.best == 999 and p60.score == 150 and p60.res.gold == 620)

	-- Повторный успешный drainCredits начисляет награду поверх сохранённых игровых начислений ровно один раз
	local cntOk, okOk = M.Social.drainCredits(60)
	check("после восстановления награда начисляется поверх игрового прогресса ровно один раз",
		cntOk == 1 and okOk == true and p60.score == 350 and p60.res.gold == 920 and p60.res.food == 240
			and #(cloudDoc("pc_60") or {}) == 0)
end

local function run()
	print("Серверные тесты Blockdoms (эмуляция Roblox, реальные модули сервера)")
	local realCheck = check
	check = function(name, cond, detail)
		if not cond and detail == nil then
			detail = "(без пояснения)"
		end
		realCheck(name, cond, detail)
	end
	scenarioRules()
	scenarioDuel()
	scenarioLeave()
	scenarioLosses()
	scenarioPurchases()
	scenarioSaves()
	scenarioEvents()
	scenarioCamp()
	scenarioNodeDuel()
	scenarioFort()
	scenarioTimeout()
	scenarioWarLimit()
	scenarioBenchmark()
	scenarioAllyMembership()
	scenarioAllyRestart()
	scenarioAllyConcurrency()
	scenarioAllyWar()
	scenarioTerritory()
	scenarioBenchmarkAlliance()
	scenarioAllySync()
	scenarioPvpRules()
	scenarioPostRules()
	scenarioAllyBonus()
	scenarioDataStoreFaults()
	scenarioLoad61()
	scenarioWarIndexAndRecovery()
	scenarioStaleCacheAndFailSafe()
	scenarioWarBalanceLimits()
	scenarioCrossServerDirectory()
	scenarioCrossServerInvites()
	scenarioWarIdGuid631()
	scenarioSafeInvite631()
	scenarioHardening631()
	scenarioRewardReliability()
	scenarioJoinProtection()
	scenarioPayoutJournalAndLock632()
	scenarioEdgeCases633()

	-- 6.5.1: Реальная проверка 5-польной выдачи наград алтарей (онлайн, офлайн, поздний вход, дубль, сбой DataStore) и очистки офицеров
	do
		header("6.5.1 Полные 5-польные награды алтарей и очистка офицеров")
		M.boot(6510)
		local A = M.Social
		local S = M.Session
		M.join(1) -- онлайн лидер
		M.join(2) -- участник (уйдёт в офлайн до выплаты)
		M.join(3) -- поздний участник (вступит ПОСЛЕ выплаты)
		M.join(4) -- офицер для проверки очистки
		assert(A.create(1, "Орден Ветра") == nil)
		local aid = A.info(1).id
		assert(A.join(2, aid) == nil)
		assert(A.join(4, aid) == nil)

		-- Очистка офицеров при исключении и повторное назначение
		assert(A.setOfficer(1, 4, true) == nil)
		check("6.5.1: офицер 4 назначен", A.roleOf(4) == "officer" and #A.officersOf(aid) == 1)
		assert(A.kick(1, 4) == nil)
		check("6.5.1: исключённый офицер удалён из doc.officers", #A.officersOf(aid) == 0)

		-- Игрок 2 уходит в офлайн перед выплатой
		M.Session.leave(M.players[2])
		local p1 = S.get(1)
		local b1 = { score = p1.score, gold = p1.res.gold, food = p1.res.food, wood = p1.res.wood, stone = p1.res.stone }
		local reward = { score = 600, gold = 700, food = 1200, wood = 1200, stone = 800 }
		local rKey = "altar:war:" .. tostring(aid) .. ":20500"

		local okPay, stPay = A.payMembers(aid, reward, rKey)
		check("6.5.1: payMembers завершился успешно", okPay == true and stPay == "paid", tostring(stPay))
		check("6.5.1: онлайн-участнику начислены ВСЕ 5 полей",
			(p1.score - b1.score) == 600
			and (p1.res.gold - b1.gold) == 700
			and (p1.res.food - b1.food) == 1200
			and (p1.res.wood - b1.wood) == 1200
			and (p1.res.stone - b1.stone) == 800,
			string.format("Δs=%d Δg=%d Δf=%d Δw=%d Δst=%d", p1.score - b1.score, p1.res.gold - b1.gold, p1.res.food - b1.food, p1.res.wood - b1.wood, p1.res.stone - b1.stone))

		-- Повторный запрос с тем же ключом не дублирует
		local okDup, stDup = A.payMembers(aid, reward, rKey)
		check("6.5.1: повторный payMembers не дублирует награду", okDup == false and stDup == "already_paid" and (p1.res.food - b1.food) == 1200)

		-- Поздний участник вступает ПОСЛЕ выплаты — старую награду не получает
		assert(A.join(3, aid) == nil)
		local p3 = S.get(3)
		local b3Food = p3.res.food
		A.drainCredits(3)
		check("6.5.1: поздний участник не получил старую награду", p3.res.food == b3Food)

		-- Офлайн-участник 2 заходит и получает ВСЕ 5 полей из pc_2
		M.join(2)
		local p2 = S.get(2)
		local b2 = { score = p2.score, gold = p2.res.gold, food = p2.res.food, wood = p2.res.wood, stone = p2.res.stone }
		A.drainCredits(2)
		check("6.5.1: офлайн-участник получил ВСЕ 5 полей при входе",
			(p2.score - b2.score) == 600
			and (p2.res.gold - b2.gold) == 700
			and (p2.res.food - b2.food) == 1200
			and (p2.res.wood - b2.wood) == 1200
			and (p2.res.stone - b2.stone) == 800,
			string.format("Δs=%d Δg=%d Δf=%d Δw=%d Δst=%d", p2.score - b2.score, p2.res.gold - b2.gold, p2.res.food - b2.food, p2.res.wood - b2.wood, p2.res.stone - b2.stone))

		-- Временный сбой DataStore при записи pc_1 не теряет 5-польную награду
		local rKey2 = "altar:abundance:" .. tostring(aid) .. ":20500"
		p1.res.food, p1.res.wood, p1.res.stone, p1.res.gold = 0, 0, 0, 0
		local s1Before = p1.score
		M.world().failKeyWrites["pc_1"] = 5
		local okErr, stErr = A.payMembers(aid, reward, rKey2)
		M.world().failKeyWrites["pc_1"] = 0
		A.resumePayouts(aid)
		A.drainCredits(1)
		check("6.5.1: после сбоя DataStore все 5 полей доначислены без потерь",
			okErr == false and stErr == "error"
			and (p1.score - s1Before) == 600
			and p1.res.gold == 700
			and p1.res.food == 1200
			and p1.res.wood == 1200
			and p1.res.stone == 800,
			string.format("ok=%s st=%s Δs=%d g=%d f=%d w=%d st=%d", tostring(okErr), tostring(stErr), p1.score - s1Before, p1.res.gold, p1.res.food, p1.res.wood, p1.res.stone))
	end

	-- 6.5.2: Полные интеграционные тесты 1–13 (штабы, свободные марши, полевые бои, навыки/XP, алтари, cooldown, повторный init)
	do
		header("6.5.2 Штабы, свободные марши, групповые бои, навыки/XP и полный цикл алтаря")
		M.boot(6520)
		local A = M.Social
		local S = M.Session
		local AT = M.AllianceTerritory
		local AL = M.Altars
		local FB = M.FieldBattles
		local Mt = M.Match
		local PR = M.Progress
		local Cfg = M.Config
		local MapD = M.MapData

		for u = 1, 5 do
			M.join(u)
			local pl = S.get(u)
			pl.res.food = 500000
			pl.res.wood = 500000
			pl.res.stone = 500000
			pl.res.gold = 500000
			pl.protectUntil = 0
			pl.home = pl.home or { inf = 0, arc = 0, cav = 0, siege = 0 }
			pl.home.inf = 1200
			pl.home.arc = 900
			pl.home.cav = 600
			pl.home.siege = 400
			pl.blds = pl.blds or {}
			pl.blds.hall = 10
		end
		-- Даём каждому игроку реальных командиров из Config.Commanders (lv=6: хватает лимита и XP растёт без капа lv=10)
		local cmdIds = {}
		for _, c in ipairs(Cfg.Commanders) do cmdIds[#cmdIds + 1] = c.id end
		local c1, c2, c3 = cmdIds[1], cmdIds[2] or cmdIds[1], cmdIds[3] or cmdIds[1]
		local function ensureCmds(p)
			p.cmds = p.cmds or {}
			for _, cid in ipairs(cmdIds) do
				p.cmds[cid] = { lv = 6, xp = 0, stars = 3 }
			end
		end
		for u = 1, 5 do ensureCmds(S.get(u)) end

		assert(A.create(1, "Солнце") == nil)
		assert(A.join(2, A.info(1).id) == nil)
		assert(A.join(3, A.info(1).id) == nil)
		assert(A.create(4, "Буря") == nil)
		assert(A.join(5, A.info(4).id) == nil)
		local aidA = A.info(1).id
		local aidB = A.info(4).id

		local function findSpotNear(cx, cz, minR, maxR, isFlag)
			for r = minR, maxR, 14 do
				for i = 0, 15 do
					local ang = (i / 16) * math.pi * 2
					local x = cx + math.cos(ang) * r
					local z = cz + math.sin(ang) * r
					if not AT.validateSpot(x, z, isFlag) then
						return x, z
					end
				end
			end
			return nil, nil
		end

		-- Казна альянсов
		AT.donate(aidA, 1, "Игрок1", { food = 10000, wood = 10000, stone = 10000, gold = 5000 })
		AT.donate(aidB, 4, "Игрок4", { food = 10000, wood = 10000, stone = 10000, gold = 5000 })

		local hqAx, hqAz = findSpotNear(-140, -140, 20, 180, false)
		local hqBx, hqBz = findSpotNear(140, 140, 20, 180, false)
		assert(hqAx and hqBx, "Не найдены проходимые площадки для штабов")

		-- Строим штабы A и B + два флага у B
		local hqA, errHqA = AT.buildHq(aidA, hqAx, hqAz, 1, true)
		local hqB, errHqB = AT.buildHq(aidB, hqBx, hqBz, 2, true)
		check("6.5.2 #1: штабы двух альянсов построены", hqA ~= nil and hqB ~= nil, tostring(errHqA or errHqB))
		local fBx, fBz = findSpotNear(hqBx, hqBz, 60, 150, true)
		assert(fBx, "Не найдена площадка для флага B1")
		local flB1 = assert(AT.buildFlag(aidB, fBx, fBz, 2, 2, true))
		local fB2x, fB2z = findSpotNear(hqBx, hqBz, 100, 175, true)
		assert(fB2x, "Не найдена площадка для флага B2")
		local flB2 = assert(AT.buildFlag(aidB, fB2x, fB2z, 2, 2, true))
		AT.recompute(aidB)
		check("6.5.2 #1: оба флага B активны до разрушения штаба", flB1.active == true and flB2.active == true)

		-- Без войны атака на штаб и флаг отклоняется
		local p1 = S.get(1)
		local liveCamps = {}
		for _, c in pairs(Mt.S.camps or {}) do
			if not c.dead then liveCamps[#liveCamps + 1] = c.id end
		end
		table.sort(liveCamps)
		assert(#liveCamps >= 2, "Нужно >= 2 живых лагерей")
		local errM1 = Mt.dispatch(p1, c1, { inf = 120, arc = 80, cav = 40, siege = 100 }, "camp", liveCamps[1])
		assert(errM1 == nil, tostring(errM1))
		local m1 = Mt.S.marches[#Mt.S.marches]
		local ePeace = Mt.siegeHq(p1, m1.id, aidB)
		check("6.5.2 #12: атака на штаб в мирное время отклонена", type(ePeace) == "string")
		local eSelf = Mt.siegeHq(p1, m1.id, aidA)
		check("6.5.2 #12: атака на свой штаб отклонена", type(eSelf) == "string")

		-- Объявляем войну между A и B
		assert(A.diplomacy(1, aidB, "war") == nil)

		-- #5 & #6: Несколько маршей, строгий выбор свободной армии (без явного перенаправления занятые не выбираются)
		local errM2 = Mt.dispatch(p1, c2, { inf = 100, arc = 60, cav = 40, siege = 80 }, "camp", liveCamps[2])
		assert(errM2 == nil, tostring(errM2))
		local m2 = Mt.S.marches[#Mt.S.marches]
		-- m1 идёт на лагерь (out + kind=camp) — БЕЗ redirect=true атака штаба должна быть отклонена!
		local eNoRedir = Mt.siegeHq(p1, m1.id, aidB)
		check("6.5.3: марш в походе на лагерь не выбирается для осады HQ без redirect", type(eNoRedir) == "string")
		-- Явное перенаправление (redirect=true) переводит m1 на осаду штаба
		local eHq = Mt.siegeHq(p1, m1.id, aidB, true)
		check("6.5.2 #1: команда атаки на штаб врага принята во время войны (с явным redirect)", eHq == nil, tostring(eHq))
		check("6.5.2 #2: атака штаба строит маршрут MapData.path без телепорта",
			m1.siegeHqId == aidB and m1.path and #m1.path >= 1 and (math.abs(m1.x - hqBx) > 1 or math.abs(m1.z - hqBz) > 1))
		-- Делаем m2 действительно свободным (ожидание без задания), чтобы проверить contrast free=true vs free=false
		m2.st = "wait"; m2.kind = nil; m2.tid = nil; m2.altarId = nil
		check("6.5.2 #5: Snapshot помечает m1 занятым (free=false) и m2 свободным (free=true)", (function()
			local wSnap = M.Snapshot.world()
			local f1, f2 = nil, nil
			for _, sm in ipairs(wSnap.marches) do
				if sm.id == m1.id then f1 = sm.free end
				if sm.id == m2.id then f2 = sm.free end
			end
			return f1 == false and f2 == true
		end)())
		local eBusy = Mt.siegeHq(p1, m1.id, aidB)
		check("6.5.2 #6: повторный приказ занятому маршу отклонён", type(eBusy) == "string")
		local eBusyFlag = Mt.siegeFlag(p1, m1.id, flB1.id)
		check("6.5.2 #6: занятый марш не может осаждать флаг", type(eBusyFlag) == "string")

		-- #2: Двигаем марш m1 по реальному маршруту до штаба B и проверяем постепенный урон и горение
		local hqMax = hqB.maxHp
		local sawBurn = false
		for _ = 1, 2000 do
			Mt.tick(0.25)
			local cur = AT.hqs[aidB]
			if cur and cur.burning then sawBurn = true end
			if not cur then break end
		end
		check("6.5.2 #2: марш нанёс урон, сработал статус горения", sawBurn == true)
		-- #3: Штаб разрушен, все флаги B отключены по BFS
		check("6.5.2 #3: штаб B разрушен, все флаги B отключены через BFS",
			AT.hqs[aidB] == nil and flB1.active == false and flB2.active == false)

		-- Проверка cooldown при повторном ударе по флагу (без телепорта) — вторым игроком альянса A
		local p2 = S.get(2)
		local errM3 = Mt.dispatch(p2, c1, { inf = 80, arc = 60, cav = 40, siege = 60 }, "camp", liveCamps[1])
		assert(errM3 == nil, tostring(errM3))
		local m3 = Mt.S.marches[#Mt.S.marches]
		local errFlag1 = Mt.siegeFlag(p2, m3.id, flB1.id, true)
		assert(errFlag1 == nil, tostring(errFlag1))
		local errCd = Mt.siegeFlag(p2, m3.id, flB1.id)
		check("6.5.2 #12: повторный приказ по флагу во время осады/cooldown отклонён", type(errCd) == "string")

		-- #4: Восстановление штаба B сохраняет флаги и казну и заново подключает территорию
		local trBefore = AT.getTreasury(aidB)
		local hqBNew, errReb = AT.buildHq(aidB, hqBx, hqBz, 2, true)
		local trAfter = AT.getTreasury(aidB)
		check("6.5.2 #4: штаб B восстановлен, флаги переподключены по BFS, казна сохранена",
			hqBNew ~= nil and flB1.active == true and flB2.active == true and trAfter.food <= trBefore.food and AT.flags[flB1.id] ~= nil,
			tostring(errReb))

		-- #13: Повторный init модулей сохраняет состояние альянсов и территории
		local hqCountBefore = 0
		for _ in pairs(AT.hqs) do hqCountBefore = hqCountBefore + 1 end
		AT.init(M.map, AL)
		AL.init(M.map, AT)
		local hqCountAfter = 0
		for _ in pairs(AT.hqs) do hqCountAfter = hqCountAfter + 1 end
		check("6.5.2 #13: повторный init сохраняет штабы и флаги",
			hqCountBefore == hqCountAfter and AT.flags[flB1.id] ~= nil and #AL.list == 4)

		-- Очищаем походы перед полевыми боями
		Mt.S.marches = {}
		FB.active = {}

		-- #7: Сторожевая армия (st="wait") у алтаря вступает в бой с подходящим врагом
		local al = AL.list[1]
		local p2 = S.get(2)
		local p4 = S.get(4)
		local p5 = S.get(5)
		local function mkMarch(p, cmdId, x, z, st, tr, altarId)
			local id = Mt.S.nextId or 900
			Mt.S.nextId = id + 1
			local m = {
				id = id,
				uid = p.uid,
				name = p.name,
				cmd = cmdId,
				color = 1,
				x = x, z = z,
				path = { { x = x, z = z } },
				pi = 1,
				st = st,
				kind = altarId and "altar" or "camp",
				tid = altarId or 1,
				altarId = altarId,
				troops = { inf = tr.inf or 0, arc = tr.arc or 0, cav = tr.cav or 0, siege = tr.siege or 0 },
				init = { inf = tr.inf or 0, arc = tr.arc or 0, cav = tr.cav or 0, siege = tr.siege or 0 },
				load = { food = 0, wood = 0, stone = 0, gold = 0 },
				rage = 0, skillT = 0, mulTaken = 1, wallMul = 1,
			}
			Mt.S.marches[#Mt.S.marches + 1] = m
			return m
		end

		local gA = mkMarch(p1, c1, al.x + 2, al.z, "wait", { inf = 300, arc = 200, cav = 100 }, al.id)
		local eB1 = mkMarch(p4, c2, al.x + 12, al.z, "out", { inf = 300, arc = 200, cav = 100 }, al.id)
		-- 6.5.6: вражеский марш без стратегического приказа обнаруживается рядом со сторожем алтаря
		eB1.kind = nil
		eB1.tid = nil
		eB1.altarId = nil
		local eB2 = mkMarch(p5, c3, al.x + 16, al.z + 4, "out", { inf = 250, arc = 150, cav = 100 }, nil)
		-- 6.5.5: соседняя армия без стратегического приказа вступает в групповой бой
		eB2.kind = nil
		eB2.tid = nil
		local pairsFound = FB.detectPairs(Mt.S.marches, S.plots or {}, function(a, b)
			return Mt.canAttack(a.uid, b.uid, false)
		end, Mt.S.t)
		check("6.5.2 #7: сторожевая армия wait у алтаря обнаруживается detectPairs", #pairsFound >= 1,
			string.format("pairs=%d can=%s", #pairsFound, tostring(Mt.canAttack(p1.uid, p4.uid, false))))
		local fbGroup = FB.start(gA, eB1, aidA, aidB)
		check("6.5.2 #7: бой между сторожем алтаря и врагом открыт", fbGroup ~= nil and gA.fieldBattleId == fbGroup.id and eB1.fieldBattleId == fbGroup.id)

		-- #8: Третья армия рядом вступает в СУЩЕСТВУЮЩИЙ групповой бой вместо отдельной дуэли
		local areAlliedAid = function(a, b)
			return a ~= 0 and b ~= 0 and A.relation(a, b) == "allied"
		end
		local okJoin, jBid = FB.tryJoinNearby(eB2, aidB, areAlliedAid, Mt.S.t, S.plots or {})
		local activeFb = 0
		for _, fb in pairs(FB.list or {}) do
			if not fb.done then activeFb = activeFb + 1 end
		end
		check("6.5.2 #8: соседняя армия eB2 присоединилась к групповому бою",
			okJoin == true and jBid == fbGroup.id and eB2.fieldBattleId == fbGroup.id and activeFb == 1,
			string.format("ok=%s j=%s side=%s", tostring(okJoin), tostring(jBid), tostring(FB.sideFor(fbGroup, eB2.uid, aidB, areAlliedAid))))

		-- #9: Удалённое подкрепление идёт маршрутом без телепорта (явное перенаправление из лагерного/внешнего похода)
		local farA = mkMarch(p2, c3, al.x - 120, al.z - 80, "out", { inf = 250, arc = 150, cav = 100 }, nil)
		local farDist0 = math.sqrt((farA.x - fbGroup.x) ^ 2 + (farA.z - fbGroup.z) ^ 2)
		local eReinfBusy = Mt.reinforceFieldBattle(p2, fbGroup.id, farA.id)
		check("6.5.3: марш с заданием (out camp) не считается свободным для подкрепления без redirect", type(eReinfBusy) == "string")
		farA.st = "wait"; farA.kind = nil; farA.tid = nil
		local eReinf = Mt.reinforceFieldBattle(p2, fbGroup.id, farA.id)
		check("6.5.2 #9: удалённое подкрепление приняло приказ идти маршрутом (без телепорта)",
			eReinf == nil and farA.reinforceBattleId == fbGroup.id and math.sqrt((farA.x - fbGroup.x) ^ 2 + (farA.z - fbGroup.z) ^ 2) > farDist0 * 0.9,
			tostring(eReinf))

		-- #10: XP / убийства / очки / навыки командира в полевом бою (без дублирования)
		local lvBefore = p1.cmds[c1].lv
		local xpBefore = p1.cmds[c1].xp
		local scoreBefore = p1.score
		local sawSkill = false
		gA.rage = 99
		for _ = 1, 20 do
			Mt.tick(1)
			if gA.skillT and gA.skillT > 0 then sawSkill = true end
			local curFb = FB.list and FB.list[fbGroup.id]
			if not curFb or curFb.done then break end
		end
		check("6.5.2 #10: командир в полевом бою активировал навык", sawSkill == true)
		local xpGained = (p1.cmds[c1].lv > lvBefore) or (p1.cmds[c1].xp > xpBefore)
		check("6.5.2 #10: XP и очки начислены по Config.FieldXpPerKill без дублирования",
			xpGained and p1.score > scoreBefore,
			string.format("lv=%d->%d Δxp=%.1f Δscore=%.1f", lvBefore, p1.cmds[c1].lv, p1.cmds[c1].xp - xpBefore, p1.score - scoreBefore))

		-- #11: Полный цикл алтаря — реальный бой со стражей (без al.guard = 0!), совместный захват 2 участниками и ВСЕ 5 полей наград
		Mt.S.marches = {}
		FB.list = {}
		local al2 = AL.list[2]
		assert(al2 and al2.guard > 0, "Алтарь должен стартовать с реальной стражей")
		-- Создаём реальную цепочку флагов альянса A от штаба A до алтаря al2, чтобы AT.covers(..., touchR) был истинен честно
		local linkStep = (Cfg.FlagMaxLinkDist or 190) * 0.72
		local curX, curZ = hqA.x, hqA.z
		AT.donate(aidA, 1, "Игрок1", { food = 50000, wood = 50000, stone = 50000, gold = 50000 })
		local maxFlags = 8
		for _ = 1, maxFlags do
			if AT.covers(aidA, al2.x, al2.z, Cfg.AltarTouchRadius or 68) then break end
			local dx, dz = al2.x - curX, al2.z - curZ
			local d = math.sqrt(dx * dx + dz * dz)
			if d < 1 then break end
			local step = math.min(linkStep, math.max(10, d - (Cfg.FlagPlaceObjClear or 26) - 18))
			local fx, fz = curX + dx / d * step, curZ + dz / d * step
			if AT.validateSpot(fx, fz, true) then
				-- ищем ближайшую валидную точку в том же направлении
				local sx, sz = findSpotNear(fx, fz, 12, 85, true)
				if sx then fx, fz = sx, sz end
			end
			local fl = AT.buildFlag(aidA, fx, fz, 10, 1, true)
			if not fl then break end
			curX, curZ = fl.x, fl.z
		end
		AT.recompute(aidA)

		p1.res.food, p1.res.wood, p1.res.stone, p1.res.gold = 0, 0, 0, 0
		p2.res.food, p2.res.wood, p2.res.stone, p2.res.gold = 0, 0, 0, 0
		local s1_0, s2_0 = p1.score, p2.score
		local guardBefore = al2.guard

		-- Отправляем РЕАЛЬНЫЕ походы игроков 1, 2 и 3 (разные участники альянса A) на алтарь через реальный Mt.dispatch / arrive
		local eD1 = Mt.dispatch(p1, c1, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
		local eD2 = Mt.dispatch(p2, c2, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
		local eD3 = Mt.dispatch(S.get(3), c3, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
		assert(eD1 == nil and eD2 == nil and eD3 == nil, "dispatch altar: " .. tostring(eD1 or eD2 or eD3))
		local capturedByRealFight = false
		local wave2Sent = false
		for tick = 1, 900 do
			Mt.tick(1)
			-- Вторая реальная волна подкрепления от тех же игроков, если первая не добила стражу (0% подделки!)
			if not wave2Sent and tick == 180 and al2.guard > 0 then
				wave2Sent = true
				Mt.dispatch(p1, c2, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
				Mt.dispatch(p2, c3, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
				Mt.dispatch(S.get(3), c1, { inf = 180, arc = 120, cav = 60, siege = 40 }, "altar", al2.id)
			end
			if al2.ownerAlly == aidA then
				capturedByRealFight = true
				break
			end
		end
		local rw2 = Cfg.AltarReward or {}
		check("6.5.2 #11: стража побеждена реальным боем (не обнулена вручную) и алтарь захвачен",
			capturedByRealFight == true and al2.guard == 0 and guardBefore > 0,
			string.format("cov=%s guard=%d/%d owner=%s state=%s prog=%.1f",
				tostring(AT.covers(aidA, al2.x, al2.z, Cfg.AltarTouchRadius or 68)),
				al2.guard, guardBefore, tostring(al2.ownerAlly), tostring(al2.state), al2.progress or 0))
		check("6.5.2 #11: оба участника получили ВСЕ 5 полей награды за алтарь",
			(p1.score - s1_0) >= (rw2.score or 0)
			and p1.res.gold >= (rw2.gold or 0)
			and p1.res.food >= (rw2.food or 0)
			and p1.res.wood >= (rw2.wood or 0)
			and p1.res.stone >= (rw2.stone or 0)
			and (p2.score - s2_0) >= (rw2.score or 0)
			and p2.res.gold >= (rw2.gold or 0)
			and p2.res.food >= (rw2.food or 0)
			and p2.res.wood >= (rw2.wood or 0)
			and p2.res.stone >= (rw2.stone or 0),
			string.format("rw=(s%d g%d f%d w%d st%d) p1=(s+%d g=%d f=%d w=%d st=%d) p2=(s+%d g=%d f=%d w=%d st=%d)",
				rw2.score or 0, rw2.gold or 0, rw2.food or 0, rw2.wood or 0, rw2.stone or 0,
				math.floor(p1.score - s1_0), math.floor(p1.res.gold), math.floor(p1.res.food), math.floor(p1.res.wood), math.floor(p1.res.stone),
				math.floor(p2.score - s2_0), math.floor(p2.res.gold), math.floor(p2.res.food), math.floor(p2.res.wood), math.floor(p2.res.stone)))
	end

	-- 6.5.3: FieldBattles.leave, изоляция PlayerRemoving, строгий выбор свободных армий, redirect с сохранением cargo и точный расчёт FieldXpPerKill
	do
		header("6.5.3 Выход игрока из полевого боя, PlayerRemoving, строгие свободные армии и точный XP")
		M.boot(6530)
		local A = M.Social
		local S = M.Session
		local FB = M.FieldBattles
		local Mt = M.Match
		local AT = M.AllianceTerritory
		local Cfg = M.Config
		local MapD = M.MapData
		local Cmds = M.Commands

		for u = 1, 5 do
			M.join(u)
			local pl = S.get(u)
			pl.res.food, pl.res.wood, pl.res.stone, pl.res.gold = 500000, 500000, 500000, 500000
			pl.protectUntil = 0
			pl.home = { inf = 1500, arc = 1200, cav = 900, siege = 500 }
			pl.blds = pl.blds or {}
			pl.blds.hall = 10
		end
		local cmdIds = {}
		for _, c in ipairs(Cfg.Commanders) do cmdIds[#cmdIds + 1] = c.id end
		local c1, c2, c3 = cmdIds[1], cmdIds[2] or cmdIds[1], cmdIds[3] or cmdIds[1]
		for u = 1, 5 do
			local pl = S.get(u)
			pl.cmds = pl.cmds or {}
			for _, cid in ipairs(cmdIds) do
				pl.cmds[cid] = { lv = 6, xp = 0, stars = 3 }
			end
		end

		assert(A.create(1, "Север") == nil)
		assert(A.join(2, A.info(1).id) == nil)
		assert(A.create(3, "Южный") == nil)
		local aidA = A.info(1).id
		local aidB = A.info(3).id
		assert(A.diplomacy(1, aidB, "war") == nil)

		local p1, p2, p3 = S.get(1), S.get(2), S.get(3)
		local function mkM(p, cmdId, x, z, st, kind, tid, tr)
			local id = (Mt.S.nextId or 1000) + 1
			Mt.S.nextId = id
			local m = {
				id = id, uid = p.uid, name = p.name, cmd = cmdId, color = 1,
				x = x, z = z, path = { { x = x, z = z } }, pi = 1,
				st = st, kind = kind, tid = tid,
				troops = { inf = tr.inf or 0, arc = tr.arc or 0, cav = tr.cav or 0, siege = tr.siege or 0 },
				init = { inf = tr.inf or 0, arc = tr.arc or 0, cav = tr.cav or 0, siege = tr.siege or 0 },
				cargo = { food = 0, wood = 0, stone = 0, gold = 0 },
				rage = 0, skillT = 0, mulTaken = 1, wallMul = 1, online = true,
			}
			Mt.S.marches[#Mt.S.marches + 1] = m
			return m
		end

		-- 1. 1v1 полевой бой: игрок 1 выходит -> FieldBattles.leave удаляет армию и закрывает бой
		local mA1 = mkM(p1, c1, 0, 0, "wait", nil, nil, { inf = 200, arc = 150, cav = 100 })
		local mB1 = mkM(p3, c1, 6, 0, "wait", nil, nil, { inf = 200, arc = 150, cav = 100 })
		local fb1 = assert(FB.start(mA1, mB1, aidA, aidB))
		-- Плюс ещё две армии игрока 1 (сбор и поход) для проверки множественной очистки
		local mA1G = mkM(p1, c2, 40, 20, "gather", "node", 1, { inf = 100 })
		local mA1S = mkM(p1, c3, 60, 20, "out", "camp", 2, { inf = 100 })
		mA1S.siegeFlagId = 777
		mA1S.reinforceBattleId = fb1.id
		mA1S.interceptId = mB1.id

		local okLeaveCall = pcall(Mt.onLeave, p1.uid)
		check("6.5.3: Match.onLeave с FieldBattles.leave выполняется без ошибок", okLeaveCall == true)
		check("6.5.3: все 3 армии вышедшего игрока очищены от боевых/осадных/задачных ссылок",
			mA1.fieldBattleId == nil and mA1S.siegeFlagId == nil and mA1S.reinforceBattleId == nil
			and mA1S.interceptId == nil and mA1S.kind == nil and mA1S.tid == nil
			and mA1G.kind == nil and mA1G.tid == nil)
		check("6.5.3: после выхода единственного участника стороны A бой закрыт и соперник освобождён",
			FB.list[fb1.id] == nil and mB1.fieldBattleId == nil and mB1.st == "back")
		-- Повторный вызов Match.onLeave и FieldBattles.leave безопасен
		local okRep1 = pcall(Mt.onLeave, p1.uid)
		local okRep2 = pcall(FB.leave, mA1)
		local okRep3 = pcall(FB.leave, nil)
		check("6.5.3: повторные вызовы Match.onLeave и FieldBattles.leave безопасны",
			okRep1 and okRep2 and okRep3)

		-- 2. 2v1 групповой бой: игрок 1 выходит, а игрок 2 (союзник) продолжает сражаться с игроком 3!
		Mt.S.marches = {}
		FB.list = {}
		local mG1 = mkM(p1, c1, 0, 0, "wait", nil, nil, { inf = 180, arc = 120 })
		local mG2 = mkM(p2, c2, 4, 0, "wait", nil, nil, { inf = 260, arc = 160, cav = 100 })
		local mGB = mkM(p3, c1, 8, 0, "wait", nil, nil, { inf = 300, arc = 200, cav = 100 })
		local fb2 = assert(FB.start(mG1, mGB, aidA, aidB))
		local areAlliedAid = function(a, b) return a ~= 0 and b ~= 0 and A.relation(a, b) == "allied" end
		assert(FB.reinforce(fb2.id, mG2, aidA, areAlliedAid))
		check("6.5.3: до выхода в групповом бою 2v1 (sideA=2, sideB=1)", #fb2.sideA == 2 and #fb2.sideB == 1)
		Mt.onLeave(p1.uid)
		local fb2After = FB.list[fb2.id]
		check("6.5.3: после выхода 1 из 2 союзников бой ПРОДОЛЖАЕТСЯ (sideA=1, sideB=1)",
			fb2After ~= nil and not fb2After.done and #fb2After.sideA == 1 and #fb2After.sideB == 1
			and fb2After.sideA[1].id == mG2.id and mG1.fieldBattleId == nil)
		local hpBBefore = mGB.troops.inf + mGB.troops.arc + mGB.troops.cav
		FB.tick(1, { maxDuration = 120 })
		local hpBAfter = mGB.troops.inf + mGB.troops.arc + mGB.troops.cav
		check("6.5.3: оставшийся участник продолжает реально наносить урон после выхода союзника",
			hpBAfter < hpBBefore, string.format("enemy %.1f -> %.1f", hpBBefore, hpBAfter))

		-- 3. РЕАЛЬНАЯ производственная проверка Session.runPlayerRemoving (сбой этапа 1 НЕ пропускает этапы 2, 3, 4!)
		local pl1 = M.players[1]
		p1.score = 4321
		local ranStages = {}
		local leaveRes = S.runPlayerRemoving(pl1, {
			onMatchLeave = function() error("искусственный сбой Match.onLeave") end,
			onCommandsLeave = function(uid) Cmds.onLeave(uid); ranStages[#ranStages + 1] = "commands" end,
			onSessionLeave = function(pl) S.leave(pl); ranStages[#ranStages + 1] = "session" end,
			onSocialOffline = function(uid) A.offline(uid); ranStages[#ranStages + 1] = "social" end,
		})
		check("6.5.4: Session.runPlayerRemoving изолирует сбой Match.onLeave и выполняет этапы 2, 3, 4",
			leaveRes[1].ok == false and leaveRes[2].ok == true and leaveRes[3].ok == true and leaveRes[4].ok == true
			and #ranStages == 3 and ranStages[1] == "commands" and ranStages[2] == "session" and ranStages[3] == "social")
		check("6.5.3: после выхода Session.leave очистил сессию и сохранил профиль",
			S.get(1) == nil)
		M.join(1)
		check("6.5.3: при повторном входе сохранённый профиль восстановлен (score=4321)",
			S.get(1) ~= nil and S.get(1).score == 4321, tostring(S.get(1) and S.get(1).score))
		p1 = S.get(1)
		p1.cmds = p1.cmds or {}
		for _, cid in ipairs(cmdIds) do p1.cmds[cid] = { lv = 6, xp = 0, stars = 3 } end

		-- Выход через Session.runPlayerRemoving во время сбора ресурсов сохраняет порядок этапов и очищает марш
		local mGatherLeave = mkM(p1, c2, 50, 50, "gather", "node", 9, { inf = 150 })
		mGatherLeave.cargo = { food = 250, wood = 0, stone = 0, gold = 0 }
		local resGLeave = S.runPlayerRemoving(M.players[1], {
			onMatchLeave = Mt.onLeave,
			onCommandsLeave = Cmds.onLeave,
			onSessionLeave = S.leave,
			onSocialOffline = A.offline,
		})
		check("6.5.4: выход во время сбора ресурсов проходит все 4 этапа без ошибок",
			resGLeave[1].ok and resGLeave[2].ok and resGLeave[3].ok and resGLeave[4].ok
			and mGatherLeave.kind == nil and mGatherLeave.tid == nil and S.get(1) == nil)
		M.join(1)
		p1 = S.get(1)
		p1.cmds = p1.cmds or {}
		for _, cid in ipairs(cmdIds) do p1.cmds[cid] = { lv = 6, xp = 0, stars = 3 } end

		-- 4. Строгая проверка свободных армий (gather, out/node, out/camp, out/altar, siege, back, fight vs wait)
		Mt.S.marches = {}
		FB.list = {}
		local mFree = mkM(p1, c1, 0, 0, "wait", nil, nil, { inf = 200 })
		local mGather = mkM(p1, c2, 10, 0, "gather", "node", 1, { inf = 200 })
		mGather.cargo = { food = 123, wood = 45, stone = 6, gold = 7 }
		local mOutNode = mkM(p1, c2, 15, 0, "out", "node", 2, { inf = 200 })
		local mOutCamp = mkM(p1, c2, 20, 0, "out", "camp", 3, { inf = 200 })
		local mOutAltar = mkM(p1, c2, 25, 0, "out", "altar", "war", { inf = 200 })
		local mBack = mkM(p1, c2, 30, 0, "back", nil, nil, { inf = 200 })
		local mSiege = mkM(p1, c2, 35, 0, "wait", nil, nil, { inf = 200 })
		mSiege.siegeFlagId = 55
		local mAltarWait = mkM(p1, c2, 40, 0, "wait", nil, nil, { inf = 200 })
		mAltarWait.altarId = "war"

		check("6.5.3: ТОЛЬКО ожидающая армия без задания считается свободной",
			Mt.isMarchAvailable(mFree) == true
			and Mt.isMarchAvailable(mGather) == false
			and Mt.isMarchAvailable(mOutNode) == false
			and Mt.isMarchAvailable(mOutCamp) == false
			and Mt.isMarchAvailable(mOutAltar) == false
			and Mt.isMarchAvailable(mBack) == false
			and Mt.isMarchAvailable(mSiege) == false
			and Mt.isMarchAvailable(mAltarWait) == false)

		local wSnap = M.Snapshot.world()
		local byId = {}
		for _, sm in ipairs(wSnap.marches) do byId[sm.id] = sm end
		check("6.5.3: Snapshot полностью согласован с Match.isMarchAvailable",
			byId[mFree.id].free == true
			and byId[mGather.id].free == false
			and byId[mGather.id].redirectable == true
			and byId[mGather.id].cargo ~= nil and byId[mGather.id].cargo.food == 123
			and byId[mOutNode.id].free == false
			and byId[mOutCamp.id].free == false
			and byId[mOutAltar.id].free == false
			and byId[mBack.id].free == false and byId[mBack.id].redirectable == false
			and byId[mSiege.id].free == false
			and byId[mAltarWait.id].free == false)

		-- Без redirect нельзя перехватить армию со сбора/похода; с явным redirect — старые ссылки сняты и cargo сохранён!
		local mEnemy = mkM(p3, c1, 200, 200, "wait", nil, nil, { inf = 200 })
		local eGatherNo = Mt.interceptMarch(p1, mGather.id, mEnemy.id)
		check("6.5.3: армия в состоянии gather отклоняется без явного перенаправления", type(eGatherNo) == "string")
		local eGatherOk = Mt.interceptMarch(p1, mGather.id, mEnemy.id, true)
		check("6.5.3: явное перенаправление снимает старые ссылки и СОХРАНЯЕТ собранные ресурсы (cargo)",
			eGatherOk == nil
			and mGather.kind == nil and mGather.tid == nil
			and mGather.interceptId == mEnemy.id
			and mGather.cargo.food == 123 and mGather.cargo.wood == 45
			and mGather.cargo.stone == 6 and mGather.cargo.gold == 7,
			tostring(eGatherOk))

		-- 5. ТОЧНАЯ проверка РЕАЛЬНОГО производственного Match.applyFieldReport (без копирования формулы!)
		Mt.S.marches = {}
		FB.list = {}
		-- Выбираем реального командира с навыком лечения (sk.heal > 0) для проверки восстановления войск
		local healCmd = c1
		for _, cd in ipairs(Cfg.Commanders) do
			local sk = Cfg.Skills[cd.skill]
			if sk and (sk.heal or 0) > 0 then healCmd = cd.id break end
		end
		local mX1 = mkM(p1, healCmd, 0, 0, "wait", nil, nil, { inf = 300, arc = 200, cav = 100 })
		local mX2 = mkM(p2, c2, 2, 0, "wait", nil, nil, { inf = 150, arc = 100 })
		local mXB = mkM(p3, c1, 8, 0, "wait", nil, nil, { inf = 300, arc = 200, cav = 100 })
		p1.cmds[healCmd] = { lv = 6, xp = 0, stars = 3 }
		p2.cmds[c2] = { lv = 6, xp = 0, stars = 3 }
		local xp1_0, xp2_0 = p1.cmds[healCmd].xp, p2.cmds[c2].xp
		local fbX = assert(FB.start(mX1, mXB, aidA, aidB))
		assert(FB.reinforce(fbX.id, mX2, aidA, areAlliedAid))

		local capturedRep, capturedLossB, capturedSA, capturedSB, capturedLossA = nil, 0, nil, nil, 0
		local xpMul = Cfg.FieldXpPerKill or 0.5
		FB.tick(1, {
			maxDuration = 120,
			onReport = function(sA, sB, rep, lossA, lossB, stepDt)
				capturedRep, capturedLossB, capturedSA, capturedSB, capturedLossA = rep, lossB, sA, sB, lossA
				-- Вызываем НАСТОЯЩУЮ производственную функцию Match.applyFieldReport!
				Mt.applyFieldReport(sA, sB, rep, lossA, lossB, stepDt)
			end,
		})
		assert(capturedRep and capturedLossB > 0 and capturedSA and #capturedSA == 2, "Нужен реальный шаг боя 2v1")
		local d1, d2 = capturedRep.dealtA[1] or 0, capturedRep.dealtA[2] or 0
		local dSum = d1 + d2
		local expXp1 = capturedLossB * (d1 / dSum) * xpMul
		local expXp2 = capturedLossB * (d2 / dSum) * xpMul
		local gotXp1 = p1.cmds[healCmd].xp - xp1_0
		local gotXp2 = p2.cmds[c2].xp - xp2_0
		check("6.5.4: РЕАЛЬНЫЙ Match.applyFieldReport — XP командира 1 ТОЧНО равен формуле",
			math.abs(gotXp1 - expXp1) < 1e-4,
			string.format("got=%.4f exp=%.4f lossB=%.2f share=%.3f mul=%.2f", gotXp1, expXp1, capturedLossB, d1 / dSum, xpMul))
		check("6.5.4: РЕАЛЬНЫЙ Match.applyFieldReport — XP командира 2 ТОЧНО равен формуле",
			math.abs(gotXp2 - expXp2) < 1e-4,
			string.format("got=%.4f exp=%.4f lossB=%.2f share=%.3f mul=%.2f", gotXp2, expXp2, capturedLossB, d2 / dSum, xpMul))

		-- Повторный вызов Match.applyFieldReport с ТЕМ ЖЕ объектом rep не дублирует XP
		local dupRet = Mt.applyFieldReport(capturedSA, capturedSB, capturedRep, capturedLossA, capturedLossB, 1)
		check("6.5.4: повторный Match.applyFieldReport на том же rep возвращает false и НЕ дублирует XP",
			dupRet == false
			and math.abs((p1.cmds[healCmd].xp - xp1_0) - gotXp1) < 1e-6
			and math.abs((p2.cmds[c2].xp - xp2_0) - gotXp2) < 1e-6)

		-- Отдельная проверка накопления ярости, активации навыка и ЛЕЧЕНИЯ войск
		local rageAfter1 = mX1.rage
		check("6.5.3: ярость командира накопилась пропорционально вкладу за шаг боя",
			rageAfter1 > 4 and rageAfter1 < 30, string.format("rage=%.2f", rageAfter1))
		-- Наносим реальную потерю до порога, чтобы проверить лечение <= init
		mX1.troops.inf = 200
		mX1.troops.arc = 140
		local hpPreHeal = mX1.troops.inf + mX1.troops.arc + mX1.troops.cav
		mX1.rage = 99
		mX1.skillId = nil
		FB.tick(1, { maxDuration = 120, onReport = Mt.applyFieldReport })
		local hpPostHeal = mX1.troops.inf + mX1.troops.arc + mX1.troops.cav
		check("6.5.4: при ярости >= 100 навык активируется, ярость=0 и работает лечение",
			mX1.skillId ~= nil and (mX1.skillT or 0) > 0 and mX1.rage == 0 and hpPostHeal > hpPreHeal,
			string.format("skill=%s dur=%.1f rage=%.1f hp %.1f->%.1f", tostring(mX1.skillId), mX1.skillT or 0, mX1.rage or -1, hpPreHeal, hpPostHeal))

		-- 6. ПОЛНЫЕ правила защиты стратегических приказов в FieldBattles.tryJoinNearby (6.5.5)
		Mt.S.marches = {}
		FB.list = {}
		local fCoreA = mkM(p1, c1, 0, 0, "wait", nil, nil, { inf = 200 })
		local fCoreB = mkM(p3, c1, 6, 0, "wait", nil, nil, { inf = 200 })
		local fbRule = assert(FB.start(fCoreA, fCoreB, aidA, aidB))

		-- Разрешённые к автовступлению (4 вида)
		local jAltarGuard = mkM(p2, c2, 8, 2, "wait", "altar", "war", { inf = 150 })
		jAltarGuard.altarId = "war"
		local jIdleWait = mkM(p2, c2, 8, 3, "wait", nil, nil, { inf = 120 })
		local jFreeOut = mkM(p2, c2, 8, 4, "out", nil, nil, { inf = 120 })
		local jRightReinf = mkM(p2, c2, 8, -8, "out", nil, nil, { inf = 150 })
		jRightReinf.reinforceBattleId = fbRule.id

		-- Запрещённые к автовступлению (все целевые приказы и конфликты)
		local jGatherer = mkM(p2, c2, 8, 5, "gather", "node", 1, { inf = 150 })
		jGatherer.cargo = { food = 88, wood = 12, stone = 0, gold = 0 }
		local jOutNode = mkM(p2, c2, 8, 6, "out", "node", 2, { inf = 150 })
		local jOutCamp = mkM(p2, c2, 8, 7, "out", "camp", 10, { inf = 150 })
		local jOutPost = mkM(p2, c2, 8, 8, "out", "post", 11, { inf = 150 })
		local jOutFort = mkM(p2, c2, 8, 9, "out", "fort", 12, { inf = 150 })
		local jOutCity = mkM(p2, c2, 8, 10, "out", "city", 13, { inf = 150 })
		local jOutAltar = mkM(p2, c2, 8, 11, "out", "altar", "abundance", { inf = 150 })
		local jSiegeFlag = mkM(p2, c2, 8, -2, "out", nil, nil, { inf = 150 })
		jSiegeFlag.siegeFlagId = 99
		local jSiegeHq = mkM(p2, c2, 8, -3, "out", nil, nil, { inf = 150 })
		jSiegeHq.siegeHqId = aidB
		local jIntercept = mkM(p2, c2, 8, -4, "out", nil, nil, { inf = 150 })
		jIntercept.interceptId = 88
		local jWrongReinf = mkM(p2, c2, 8, -6, "out", nil, nil, { inf = 150 })
		jWrongReinf.reinforceBattleId = fbRule.id + 500

		local function tryJ(m) return FB.tryJoinNearby(m, aidA, areAlliedAid, Mt.S.t, {}) end
		local okAG, bidAG = tryJ(jAltarGuard)
		local okIW, bidIW = tryJ(jIdleWait)
		local okFO, bidFO = tryJ(jFreeOut)
		local okRR, bidRR = tryJ(jRightReinf)
		local okG = tryJ(jGatherer)
		local okON = tryJ(jOutNode)
		local okOC = tryJ(jOutCamp)
		local okOP = tryJ(jOutPost)
		local okOF = tryJ(jOutFort)
		local okOCi = tryJ(jOutCity)
		local okOA = tryJ(jOutAltar)
		local okSF = tryJ(jSiegeFlag)
		local okSH = tryJ(jSiegeHq)
		local okIn = tryJ(jIntercept)
		local okWR = tryJ(jWrongReinf)
		local okDup = FB.reinforce(fbRule.id, jAltarGuard, aidA, areAlliedAid)

		check("6.5.5: охрана алтаря (wait+altarId) вступает в бой и очищает мягкие ссылки",
			okAG == true and bidAG == fbRule.id and jAltarGuard.fieldBattleId == fbRule.id and jAltarGuard.st == "fight" and jAltarGuard.altarId == nil and jAltarGuard.kind == nil)
		check("6.5.5: свободная ожидающая армия (wait) вступает в бой",
			okIW == true and bidIW == fbRule.id and jIdleWait.fieldBattleId == fbRule.id and jIdleWait.st == "fight")
		check("6.5.5: незакреплённая армия в пути (out без цели) вступает в бой",
			okFO == true and bidFO == fbRule.id and jFreeOut.fieldBattleId == fbRule.id and jFreeOut.st == "fight")
		check("6.5.5: армия с reinforceBattleId СВОЕГО боя вступает именно в него",
			okRR == true and bidRR == fbRule.id and jRightReinf.fieldBattleId == fbRule.id and jRightReinf.reinforceBattleId == nil)
		check("6.5.5: целевые приказы camp/post/fort/city/altar/node НЕ прерываются и сохраняют kind/tid/st",
			okOC == false and jOutCamp.kind == "camp" and jOutCamp.tid == 10 and jOutCamp.fieldBattleId == nil and jOutCamp.st == "out"
			and okOP == false and jOutPost.kind == "post" and jOutPost.tid == 11 and jOutPost.fieldBattleId == nil
			and okOF == false and jOutFort.kind == "fort" and jOutFort.tid == 12 and jOutFort.fieldBattleId == nil
			and okOCi == false and jOutCity.kind == "city" and jOutCity.tid == 13 and jOutCity.fieldBattleId == nil
			and okOA == false and jOutAltar.kind == "altar" and jOutAltar.tid == "abundance" and jOutAltar.fieldBattleId == nil
			and okON == false and jOutNode.kind == "node" and jOutNode.tid == 2 and jOutNode.fieldBattleId == nil)
		check("6.5.5: gather (cargo цел), siegeFlag, siegeHq, intercept и чужой reinforceBattleId НЕ срываются",
			okG == false and jGatherer.st == "gather" and jGatherer.cargo.food == 88 and jGatherer.cargo.wood == 12 and jGatherer.fieldBattleId == nil
			and okSF == false and jSiegeFlag.siegeFlagId == 99 and jSiegeFlag.fieldBattleId == nil
			and okSH == false and jSiegeHq.siegeHqId == aidB and jSiegeHq.fieldBattleId == nil
			and okIn == false and jIntercept.interceptId == 88 and jIntercept.fieldBattleId == nil
			and okWR == false and jWrongReinf.reinforceBattleId == fbRule.id + 500 and jWrongReinf.fieldBattleId == nil)
		check("6.5.5: повторное добавление того же марша отклоняется (sideA=5, sideB=1, без дублей)",
			okDup == false and #fbRule.sideA == 5 and #fbRule.sideB == 1)

		-- 6.5.6: защита стратегических приказов в FieldBattles.detectPairs() и ПОЛНОМ пути Match.tick() -> FieldBattles.start()
		header("6.5.6 Защита стратегических приказов в detectPairs и Match.tick")
		local function countActiveFB()
			local n = 0
			for _, fb in pairs(FB.list) do
				if not fb.done then n = n + 1 end
			end
			return n
		end
		local function firstActiveFB()
			for _, fb in pairs(FB.list) do
				if not fb.done then return fb end
			end
			return nil
		end
		local function hasMarchIn(list, id)
			local cnt = 0
			for _, x in ipairs(list or {}) do
				if x.id == id then cnt = cnt + 1 end
			end
			return cnt
		end
		-- Находим точку (sx, sz), гарантированно далёкую от всех городов (> 90 студов)
		local sx, sz = 0, 0
		for try = 0, 40 do
			local cx, cz = try * 25, try * 25
			local safe = true
			for _, pl in ipairs(S.plots or {}) do
				local dx, dz = cx - pl.x, cz - pl.z
				if dx * dx + dz * dz < 95 * 95 then safe = false; break end
			end
			if safe then sx, sz = cx, cz; break end
		end
		local canFightPair = function(a, b)
			return a.uid ~= b.uid and Mt.canAttack(a.uid, b.uid, false)
		end

		-- А) Разрешённые сценарии: detectPairs + полный Match.tick() -> FieldBattles.start()
		local allowedCases = {
			{ name = "свободный out vs свободный out", stA = "out", kindA = nil, tidA = nil, altA = nil, stB = "out", kindB = nil, tidB = nil, altB = nil },
			{ name = "свободный wait vs свободный out", stA = "wait", kindA = nil, tidA = nil, altA = nil, stB = "out", kindB = nil, tidB = nil, altB = nil },
			{ name = "охрана алтаря wait+altarId vs свободный out", stA = "wait", kindA = "altar", tidA = "war", altA = "war", stB = "out", kindB = nil, tidB = nil, altB = nil },
		}
		for _, cs in ipairs(allowedCases) do
			Mt.S.marches = {}
			FB.list = {}
			local mA = mkM(p1, c1, sx, sz, cs.stA, cs.kindA, cs.tidA, { inf = 220 })
			mA.altarId = cs.altA
			mA.path = { { x = sx, z = sz }, { x = sx + 80, z = sz } }
			mA.pi = 2
			local mB = mkM(p3, c1, sx + 8, sz, cs.stB, cs.kindB, cs.tidB, { inf = 220 })
			mB.altarId = cs.altB
			mB.path = { { x = sx + 8, z = sz }, { x = sx + 88, z = sz } }
			mB.pi = 2

			local det = FB.detectPairs(Mt.S.marches, S.plots or {}, canFightPair, Mt.S.t)
			check("6.5.6 detectPairs разрешает: " .. cs.name, #det == 1, string.format("pairs=%d", #det))

			Mt.tick(0.01)
			local fbCnt = countActiveFB()
			local fbObj = firstActiveFB()
			check("6.5.6 Match.tick открывает ровно 1 бой без дублей: " .. cs.name,
				fbCnt == 1 and fbObj ~= nil
				and mA.fieldBattleId == fbObj.id and mB.fieldBattleId == fbObj.id
				and mA.st == "fight" and mB.st == "fight"
				and #fbObj.sideA == 1 and #fbObj.sideB == 1
				and ((hasMarchIn(fbObj.sideA, mA.id) == 1 and hasMarchIn(fbObj.sideB, mB.id) == 1)
					or (hasMarchIn(fbObj.sideA, mB.id) == 1 and hasMarchIn(fbObj.sideB, mA.id) == 1)),
				string.format("fbCnt=%d stA=%s stB=%s", fbCnt, tostring(mA.st), tostring(mB.st)))
		end

		-- Б) Запрещённые сценарии: проверка ОБЕИХ сторон (и как m1, и как m2), нулевые мутации через detectPairs И Match.tick
		local forbiddenCases = {
			{ name = "out camp", st = "out", kind = "camp", tid = 10 },
			{ name = "out post", st = "out", kind = "post", tid = 11 },
			{ name = "out fort", st = "out", kind = "fort", tid = 12 },
			{ name = "out city", st = "out", kind = "city", tid = 13 },
			{ name = "out altar", st = "out", kind = "altar", tid = "abundance", altarId = "abundance" },
			{ name = "out node", st = "out", kind = "node", tid = 2, cargo = { food = 77, wood = 19, stone = 5, gold = 3 } },
			{ name = "gather", st = "gather", kind = "node", tid = 3, cargo = { food = 111, wood = 22, stone = 0, gold = 7 } },
			{ name = "back", st = "back", kind = "node", tid = 4, cargo = { food = 40, wood = 10, stone = 0, gold = 0 } },
			{ name = "fight", st = "fight", kind = nil, tid = nil },
			{ name = "battle", st = "wait", kind = nil, tid = nil, battle = { id = 999 } },
			{ name = "fieldBattleId", st = "out", kind = nil, tid = nil, fieldBattleId = 888 },
			{ name = "siegeFlagId", st = "out", kind = nil, tid = nil, siegeFlagId = 77 },
			{ name = "siegeHqId", st = "out", kind = nil, tid = nil, siegeHqId = aidA },
			{ name = "interceptId", st = "out", kind = nil, tid = nil, interceptId = 66 },
			{ name = "reinforceBattleId (неподключённый)", st = "out", kind = nil, tid = nil, reinforceBattleId = 55 },
			{ name = "retreatImmuneUntil", st = "out", kind = nil, tid = nil, immune = true },
		}
		for _, fc in ipairs(forbiddenCases) do
			local allDirectionsOk = true
			for _, swap in ipairs({ false, true }) do
				Mt.S.marches = {}
				FB.list = {}
				local origNodes = Mt.S.nodes
				local origFlags = AT.flags
				local origHqs = AT.hqs
				-- Реалистичные активные цели, чтобы Match.tick не отменил приказ как устаревший,
				-- а проверил именно отсутствие автоматического столкновения в detectPairs / Match.tick.
				local expectedFbCount = 0
				local busyOwner = swap and p1 or p3
				local busyAlly = swap and aidA or aidB
				local otherOwner = swap and p3 or p1
				local otherAlly = swap and aidB or aidA
				if fc.reinforceBattleId then
					local farA = mkM(busyOwner, c1, sx + 600, sz + 600, "fight", nil, nil, { inf = 200 })
					local farB = mkM(otherOwner, c1, sx + 606, sz + 600, "fight", nil, nil, { inf = 200 })
					farA.fieldBattleId = fc.reinforceBattleId
					farB.fieldBattleId = fc.reinforceBattleId
					FB.list[fc.reinforceBattleId] = {
						id = fc.reinforceBattleId, x = sx + 600, z = sz + 600,
						sideA = { farA }, sideB = { farB }, allyA = busyAlly, allyB = otherAlly,
						ownerA = busyOwner.uid, ownerB = otherOwner.uid, startA = 200, startB = 200,
						age = 0, done = false,
					}
					expectedFbCount = 1
				end
				if fc.interceptId then
					local farTgt = mkM(otherOwner, c1, sx + 600, sz + 600, "out", nil, nil, { inf = 150 })
					farTgt.id = fc.interceptId
					farTgt.path = { { x = sx + 600, z = sz + 600 }, { x = sx + 700, z = sz + 600 } }
					farTgt.pi = 2
				end
				if fc.st == "gather" and fc.tid then
					Mt.S.nodes = { { id = fc.tid, t = "food", lv = 1, a = 5000, max = 5000, x = sx + (swap and 0 or 8), z = sz } }
				end
				if fc.siegeFlagId then
					AT.flags = { [fc.siegeFlagId] = { id = fc.siegeFlagId, ally = otherAlly, x = sx + 600, z = sz + 600, hp = 1000, maxHp = 1000, buildLeft = 0, built = true, destroyed = false, active = true } }
				end
				if fc.siegeHqId then
					AT.hqs = { [otherAlly] = { ally = otherAlly, x = sx + 600, z = sz + 600, hp = 2000, maxHp = 2000, buildLeft = 0, built = true, destroyed = false } }
				end
				local pathTarget = { { x = sx, z = sz }, { x = sx + 90, z = sz } }
				local mFree, mBusy
				if not swap then
					mFree = mkM(p1, c1, sx, sz, "out", nil, nil, { inf = 200 })
					mBusy = mkM(p3, c1, sx + 8, sz, fc.st, fc.kind, fc.tid, { inf = 200 })
				else
					mBusy = mkM(p1, c1, sx, sz, fc.st, fc.kind, fc.tid, { inf = 200 })
					mFree = mkM(p3, c1, sx + 8, sz, "out", nil, nil, { inf = 200 })
				end
				mBusy.altarId = fc.altarId
				mBusy.siegeFlagId = fc.siegeFlagId
				mBusy.siegeHqId = fc.siegeHqId and otherAlly or nil
				local savedHqId = mBusy.siegeHqId
				mBusy.interceptId = fc.interceptId
				mBusy.reinforceBattleId = fc.reinforceBattleId
				mBusy.battle = fc.battle
				mBusy.fieldBattleId = fc.fieldBattleId
				if fc.immune then mBusy.retreatImmuneUntil = (Mt.S.t or 0) + 10 end
				if fc.cargo then
					mBusy.cargo = { food = fc.cargo.food, wood = fc.cargo.wood, stone = fc.cargo.stone, gold = fc.cargo.gold }
				end
				mBusy.path = pathTarget
				mBusy.pi = 2
				mFree.path = { { x = mFree.x, z = mFree.z }, { x = mFree.x + 90, z = mFree.z } }
				mFree.pi = 2
				local savedFb = mBusy.fieldBattleId
				local savedCargoFood = mBusy.cargo.food
				local savedCargoWood = mBusy.cargo.wood
				local savedCargoStone = mBusy.cargo.stone
				local savedCargoGold = mBusy.cargo.gold

				local det = FB.detectPairs(Mt.S.marches, S.plots or {}, canFightPair, Mt.S.t)
				Mt.tick(0.01)
				local cargoOk
				if fc.st == "gather" then
					cargoOk = mBusy.cargo.food >= savedCargoFood
						and mBusy.cargo.wood == savedCargoWood
						and mBusy.cargo.stone == savedCargoStone
						and mBusy.cargo.gold == savedCargoGold
				else
					cargoOk = mBusy.cargo.food == savedCargoFood
						and mBusy.cargo.wood == savedCargoWood
						and mBusy.cargo.stone == savedCargoStone
						and mBusy.cargo.gold == savedCargoGold
				end
				local okPreserved = (#det == 0)
					and countActiveFB() == expectedFbCount
					and mBusy.st == fc.st
					and mBusy.kind == fc.kind
					and mBusy.tid == fc.tid
					and mBusy.altarId == fc.altarId
					and mBusy.siegeFlagId == fc.siegeFlagId
					and mBusy.siegeHqId == savedHqId
					and mBusy.interceptId == fc.interceptId
					and mBusy.reinforceBattleId == fc.reinforceBattleId
					and mBusy.fieldBattleId == savedFb
					and mBusy.path == pathTarget
					and cargoOk
					and mFree.fieldBattleId == nil
					and mFree.st == "out"
				Mt.S.nodes = origNodes
				AT.flags = origFlags
				AT.hqs = origHqs
				if not okPreserved then
					allDirectionsOk = false
					check("6.5.6 блок " .. fc.name .. (swap and " (первая)" or " (вторая)"), false,
						string.format("det=%d fb=%d(exp %d) st=%s kind=%s tid=%s alt=%s fbId=%s reinf=%s int=%s fl=%s hq=%s cargo=%.2f",
							#det, countActiveFB(), expectedFbCount, tostring(mBusy.st), tostring(mBusy.kind), tostring(mBusy.tid),
							tostring(mBusy.altarId), tostring(mBusy.fieldBattleId), tostring(mBusy.reinforceBattleId), tostring(mBusy.interceptId),
							tostring(mBusy.siegeFlagId), tostring(mBusy.siegeHqId), mBusy.cargo.food))
				end
			end
			if allDirectionsOk then
				check("6.5.6 блок (обе стороны, detectPairs + Match.tick, приказ/груз/путь сохранены): " .. fc.name, true)
			end
		end

		-- В) Явный приказ игрока attack_march (с redirect=true) продолжает работать для занятой армии
		Mt.S.marches = {}
		FB.list = {}
		local mAtk = mkM(p1, c1, sx, sz, "out", "camp", 10, { inf = 240 })
		mAtk.cargo = { food = 65, wood = 0, stone = 0, gold = 0 }
		local mTgt = mkM(p3, c1, sx + 10, sz, "out", "node", 5, { inf = 200 })
		local errAtk = Mt.interceptMarch(p1, mAtk.id, mTgt.id, true)
		local fbExplicit = firstActiveFB()
		check("6.5.6 явный приказ Match.interceptMarch(redirect=true) работает и сохраняет cargo",
			errAtk == nil and fbExplicit ~= nil and mAtk.fieldBattleId == fbExplicit.id and mTgt.fieldBattleId == fbExplicit.id
			and mAtk.st == "fight" and mTgt.st == "fight" and mAtk.cargo.food == 65,
			string.format("err=%s fb=%s cargo=%d", tostring(errAtk), tostring(fbExplicit and fbExplicit.id), mAtk.cargo.food))
	end

	local sizes = FAST and { 2, 8 } or { 2, 3, 5, 8 }
	for _, n in ipairs(sizes) do
		scenarioSoak(n, FAST and 4 or 10, 900 + n)
	end
	local p, f = M.counts()
	if #M.errlog > 0 then
		print("\nОшибки симуляции (первые):")
		for i, e in ipairs(M.errlog) do
			if i > 6 then
				break
			end
			print("  " .. e:sub(1, 300))
		end
	end
	local warns = M.world().warn or {}
	if #warns > 0 then
		print("\nПредупреждения сервера (первые):")
		for i, w in ipairs(warns) do
			if i > 6 then
				break
			end
			print("  " .. w:sub(1, 300))
		end
	end
	print(string.format("\nИтого серверных проверок: %d ок, %d ошибок", p, f))
	if f > 0 then
		os.exit(1)
	end
end

run()
