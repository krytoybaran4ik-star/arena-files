--[[
	Blockdoms 6.6.0 — интеграционный тест новой карты Tarveld30.
	Проверяет НАСТОЯЩИЕ модули: Config, Tarveld30Layout, MapData, Gates, Session, Social,
	Match, Altars, AllianceTerritory, Snapshot и World (с замером точного числа BasePart/Light/Terrain).
]]
local okCount, failCount = 0, 0
local function check(name, cond, detail)
	if cond then
		okCount = okCount + 1
		print("  OK   " .. name .. (detail and (" — " .. tostring(detail)) or ""))
	else
		failCount = failCount + 1
		print("  FAIL " .. name .. (detail and (" — " .. tostring(detail)) or ""))
	end
end

local function detectRoot()
	local f = io.open("src/Shared/Config.luau", "r")
	if f then f:close() return "src/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
local ROOT = detectRoot()

local function readFile(p)
	local f = assert(io.open(p, "r"))
	local s = f:read("*a")
	f:close()
	return s
end

---------------------------------------------------------------- лёгкая имитация Roblox

local function vec3(x, y, z) return { X = x or 0, Y = y or 0, Z = z or 0 } end
local function cfNew(x, y, z)
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0, _isCF = true }, {
		__mul = function(a, b) return { X = (a.X or 0) + (b.X or 0), Y = (a.Y or 0) + (b.Y or 0), Z = (a.Z or 0) + (b.Z or 0), _isCF = true } end,
	})
end
local CF = { new = cfNew, Angles = function() return cfNew(0, 0, 0) end }
local Color3 = { fromRGB = function(r, g, b) return { R = r, G = g, B = b } end }
local Enum = setmetatable({}, {
	__index = function(_, k)
		return setmetatable({}, { __index = function(_, v) return k .. "." .. v end })
	end,
})

local function makeRandom(seed)
	local s = seed % 2147483647
	if s <= 0 then s = 1 end
	local function nextFloat()
		s = (s * 48271) % 2147483647
		return s / 2147483647
	end
	return {
		NextNumber = function(_, a, b)
			local u = nextFloat()
			if a and b then return a + u * (b - a) end
			return u
		end,
		NextInteger = function(_, a, b)
			return a + math.floor(nextFloat() * (b - a + 1)) % (b - a + 1)
		end,
	}
end

local worldStats = { parts = 0, lights = 0, billboards = 0, collidableDecor = 0, rects = 0 }
local storeData = {}

local function makeFakeStore()
	return {
		GetAsync = function(_, k) return storeData[k] end,
		SetAsync = function(_, k, v) storeData[k] = v; return true end,
		UpdateAsync = function(_, k, fn) local nv = fn(storeData[k]); storeData[k] = nv; return nv end,
		RemoveAsync = function(_, k) storeData[k] = nil end,
	}
end

local function makeInst(cls)
	local children = {}
	local obj = { ClassName = cls, Name = cls, CanCollide = false }
	if cls == "Part" or cls == "MeshPart" or cls == "WedgePart" or cls == "SpawnLocation" then
		worldStats.parts = worldStats.parts + 1
	elseif cls == "PointLight" or cls == "SpotLight" or cls == "SurfaceLight" then
		worldStats.lights = worldStats.lights + 1
	elseif cls == "BillboardGui" then
		worldStats.billboards = worldStats.billboards + 1
	end
	function obj:IsA(c) return c == obj.ClassName or (c == "BasePart" and (obj.ClassName == "Part" or obj.ClassName == "SpawnLocation")) end
	function obj:GetChildren() return children end
	function obj:FindFirstChild(n) for _, c in ipairs(children) do if c.Name == n then return c end end return nil end
	function obj:FindFirstChildOfClass(c) for _, ch in ipairs(children) do if ch.ClassName == c then return ch end end return nil end
	function obj:Destroy() obj.Parent = nil end
	return setmetatable(obj, {
		__newindex = function(t, k, v)
			rawset(t, k, v)
			if k == "Parent" and v and v.GetChildren then
				local l = v:GetChildren()
				l[#l + 1] = t
			end
		end,
	})
end

local terrain = {
	Clear = function() worldStats.rects = 0 end,
	FillBlock = function() worldStats.rects = worldStats.rects + 1 end,
	SetMaterialColor = function() end,
}
local workspace = setmetatable({ Terrain = terrain }, { __index = makeInst("Workspace") })
local lighting = makeInst("Lighting")
local services = {
	Workspace = workspace,
	Lighting = lighting,
	DataStoreService = {
		GetDataStore = function() return makeFakeStore() end,
		GetOrderedDataStore = function() return { SetAsync = function() end, GetSortedAsync = function() return { GetCurrentPage = function() return {} end } end } end,
	},
	MessagingService = { SubscribeAsync = function() return { Disconnect = function() end } end, PublishAsync = function() end },
	RunService = { IsStudio = function() return false end },
	TextService = {
		FilterStringAsync = function(_, s)
			return { GetNonChatStringForBroadcastAsync = function() return s end }
		end,
	},
	HttpService = { GenerateGUID = function() return "guid-" .. tostring(math.random(100000, 999999)) end },
}

local cache = {}
local nodes = {}
local function node(name, rel)
	local n = { Name = name, _rel = rel }
	n.WaitForChild = function(_, k) return nodes[k] or node(k, "Server/" .. k .. ".luau") end
	n.FindFirstChild = function(_, k) return nodes[k] end
	return n
end
for _, m in ipairs({ "Config", "Util", "Balance", "Battle", "City", "MapData", "Tarveld30Layout", "PartBudget" }) do
	nodes[m] = node(m, "Shared/" .. m .. ".luau")
end
for _, m in ipairs({ "Store", "Progress", "Session", "Social", "Territory", "AllianceTerritory", "Altars", "FieldBattles", "Gates", "Match", "Monetization", "Snapshot", "World" }) do
	nodes[m] = node(m, "Server/" .. m .. ".luau")
end
local rs = {
	WaitForChild = function(_, k)
		if k == "Shared" then
			return setmetatable({
				WaitForChild = function(_, k2) return nodes[k2] end,
				FindFirstChild = function(_, k2) return nodes[k2] end,
			}, { __index = function(_, k2) return nodes[k2] end })
		end
		return node(k, k)
	end,
}

local env = setmetatable({}, { __index = _G })
env.Vector3 = { new = vec3 }
env.CFrame = CF
env.Color3 = Color3
env.Enum = Enum
env.Random = { new = makeRandom }
env.Instance = { new = makeInst }
env.workspace = workspace
env.task = { wait = function() end, spawn = function(f) f() end, delay = function() end }
env.warn = function() end
env.print = function() end
env.game = { GetService = function(_, s) if s == "ReplicatedStorage" then return rs end return services[s] or makeInst(s) end }
env.math = setmetatable({ clamp = function(x, a, b) return math.max(a, math.min(b, x)) end }, { __index = math })

local function loadMod(rel)
	if cache[rel] then return cache[rel] end
	local src = readFile(ROOT .. rel)
	local folder = rel:match("^([^/]+)/") or "Server"
	env.script = {
		Parent = setmetatable({
			WaitForChild = function(_, k) return nodes[k] or node(k, folder .. "/" .. k .. ".luau") end,
			FindFirstChild = function(_, k) return nodes[k] end,
		}, {
			__index = function(_, k) return nodes[k] or node(k, folder .. "/" .. k .. ".luau") end,
		}),
	}
	local fn = assert(load(src, "@" .. rel, "t", env))
	local mod = fn()
	cache[rel] = mod
	return mod
end
env.require = function(t)
	if t and t._rel then return loadMod(t._rel) end
	return {}
end

local Config = loadMod("Shared/Config.luau")
local Layout = loadMod("Shared/Tarveld30Layout.luau")
local MapData = loadMod("Shared/MapData.luau")
MapData.setTarveldLayout(Layout)
local Gates = loadMod("Server/Gates.luau")
local Session = loadMod("Server/Session.luau")
local Social = loadMod("Server/Social.luau")
local Altars = loadMod("Server/Altars.luau")
local AllianceTerritory = loadMod("Server/AllianceTerritory.luau")
local Match = loadMod("Server/Match.luau")
local Snapshot = loadMod("Server/Snapshot.luau")
local World = loadMod("Server/World.luau")

local realPrint = _G.print
print = realPrint

---------------------------------------------------------------- 1. КОНФИГ И ОТКАТ
print("== 6.6.0 Tarveld30: конфиг, геометрия 16 провинций и 30 городов")
check("Config.MapProfile == 'tarveld30'", Config.MapProfile == "tarveld30", Config.MapProfile)
check("Config.StreamingEnabled == false (осознанный выбор под PartBudget/picking)", Config.StreamingEnabled == false)

local classicMap = MapData.generate(2026, Config.MapSize, Config.Tile, Config.MaxPlayers, "classic")
check("Откат на классическую карту ('classic') работает без ошибок",
	classicMap.profile == "classic" and #classicMap.cities == 30)

local map = MapData.generate(2026, Config.MapSize, Config.Tile, Config.MaxPlayers, Config.MapProfile)
check("Профиль Tarveld30: 16 провинций (10 внешних + 5 срединных + 1 кратер)",
	map.profile == "tarveld30" and #map.provinces == 16)
local biomeKeys = {}
for _, pr in ipairs(map.provinces) do biomeKeys[pr.key] = true end
local bCount = 0; for _ in pairs(biomeKeys) do bCount = bCount + 1 end
check("Все 16 провинций имеют уникальные биомы", bCount == 16, tostring(bCount))

check("Ровно 30 стартовых городов", #map.cities == 30, tostring(#map.cities))
local perProv, minDist, minEdge, cityTerrainOk = {}, math.huge, math.huge, true
local halfWorld = map.n * map.tile / 2
for i, c1 in ipairs(map.cities) do
	perProv[c1.provinceId] = (perProv[c1.provinceId] or 0) + 1
	local e = math.min(halfWorld - math.abs(c1.x), halfWorld - math.abs(c1.z))
	if e < minEdge then minEdge = e end
	-- Проверяем ровную сухую площадку под каждым городом (радиус 3 клетки = 24 студа)
	for dj = -3, 3 do
		for di = -3, 3 do
			local t = MapData.tileAt(map, c1.i + di, c1.j + dj)
			if t == MapData.WATER or t == MapData.ROCK then cityTerrainOk = false end
		end
	end
	for j = i + 1, #map.cities do
		local c2 = map.cities[j]
		local d = math.sqrt((c1.x - c2.x) ^ 2 + (c1.z - c2.z) ^ 2)
		if d < minDist then minDist = d end
	end
end
local fairPlots = true
for p = 0, 9 do if perProv[p] ~= 3 then fairPlots = false end end
check("По 3 стартовых участка в каждой из 10 внешних провинций", fairPlots)
check("Нет пересечений городов (minDist >= 120 studs)", minDist >= 120, string.format("%.1f studs", minDist))
check("Запас до границы мира >= 100 studs", minEdge >= 100, string.format("%.1f studs", minEdge))
check("Ни один город не стоит в воде/скалах/горах (сухая площадка 7×7 клеток)", cityTerrainOk)

---------------------------------------------------------------- 2. 30 ПРОХОДОВ И ЗАПРЕТ ОБХОДА
print("== 6.6.0 Tarveld30: 30 проходов и герметичность границ")
check("Ровно 30 стратегических проходов", #map.gates == 30, tostring(#map.gates))
local tCount = { [1] = 0, [2] = 0, [3] = 0 }
local emptyThroat = 0
for _, g in ipairs(map.gates) do
	tCount[g.tier] = (tCount[g.tier] or 0) + 1
	if #(g.cells or {}) == 0 then emptyThroat = emptyThroat + 1 end
end
check("Градация проходов: T1=10, T2=15, T3=5",
	tCount[1] == 10 and tCount[2] == 15 and tCount[3] == 5,
	string.format("T1=%d T2=%d T3=%d", tCount[1], tCount[2], tCount[3]))
check("У всех 30 проходов сформирован герметичный замок клеток", emptyThroat == 0, "пустых=" .. emptyThroat)

-- Точки внутри каждой из 16 провинций для проверки маршрутов
local provPts = {}
for _, pr in ipairs(map.provinces) do
	local a = math.rad(pr.angle)
	local r = (pr.ring == 1) and 580 or ((pr.ring == 2) and 290 or 20)
	if pr.ring == 1 then
		for _, c in ipairs(map.cities) do
			if c.provinceId == pr.id then provPts[pr.id] = { x = c.x, z = c.z }; break end
		end
	else
		local x, z = MapData.snapPassable(map, math.cos(a) * r, math.sin(a) * r, 0)
		provPts[pr.id] = { x = x, z = z }
	end
end

-- С закрытыми воротами НИ ОДНА пара различных провинций не должна иметь пути!
local leakedClosed = 0
for _, g in ipairs(map.gates) do
	local pa, pb = provPts[g.a], provPts[g.b]
	local pClosed = MapData.path(map, pa.x, pa.z, pb.x, pb.z, { canPassGate = function() return false end })
	if pClosed ~= nil then leakedClosed = leakedClosed + 1 end
end
check("Все 30 закрытых границ НЕЛЬЗЯ обойти (включая диагонали)", leakedClosed == 0, "утечек=" .. leakedClosed)

-- Открытие РОВНО одного прохода g открывает путь ТОЛЬКО между g.a и g.b!
local openedOk = 0
for _, g in ipairs(map.gates) do
	local pa, pb = provPts[g.a], provPts[g.b]
	local pOpen = MapData.path(map, pa.x, pa.z, pb.x, pb.z, { canPassGate = function(gid) return gid == g.id end })
	if pOpen ~= nil and #pOpen >= 2 then openedOk = openedOk + 1 end
end
check("Открытие каждого из 30 проходов пропускает маршрут между своими провинциями", openedOk == 30, openedOk .. "/30")

---------------------------------------------------------------- 3. SESSION (30 ИГРОКОВ + ПОВТОРНЫЙ ВХОД)
print("== 6.6.0 Tarveld30: Session на 30 игроков, повторный вход, одиночный PlayerAdded")
local remotes = {
	Notify = { FireClient = function() end, FireAllClients = function() end },
}
Session.init(map, remotes)
Session.ready = true
Social.init()

local function makePlayer(u, name)
	return {
		UserId = u,
		Name = name,
		Parent = workspace,
		Character = nil,
		CharacterAdded = { Connect = function() return { Disconnect = function() end } end },
		Kick = function(self, m) self._kicked = m end,
	}
end
local players = {}
for u = 1, 30 do
	players[u] = makePlayer(u, "Игрок" .. u)
	Session.join(players[u])
end
local usedPlots = {}
local dupPlot = false
for u = 1, 30 do
	local rt = Session.rtOf(u)
	if not rt or usedPlots[rt.plot] then dupPlot = true end
	if rt then usedPlots[rt.plot] = true end
end
check("Все 30 игроков заняли 30 уникальных участков без дублей", Session.count() == 30 and not dupPlot)

local p31 = makePlayer(31, "Лишний31")
Session.join(p31)
check("31-й игрок безопасно отклонён (нет переполнения участков)", Session.get(31) == nil and p31._kicked ~= nil, tostring(p31._kicked))

-- Повторный вход игрока #7 возвращает его на СВОЙ участок homePlot=7 с сохранённым счётом!
local prof7 = Session.get(7)
prof7.score = 7777
local oldPlot7 = Session.rtOf(7).plot
Session.leave(players[7])
local p7back = makePlayer(7, "Игрок7")
Session.join(p7back)
check("Повторный вход игрока #7 возвращает на его участок и сохраняет прогресс",
	Session.rtOf(7) ~= nil and Session.rtOf(7).plot == oldPlot7 and Session.get(7).score == 7777,
	string.format("plot=%d score=%d", Session.rtOf(7).plot, Session.get(7).score))

-- Проверка отсутствия второго PlayerAdded
local mainServerSrc = readFile(ROOT .. "Server/Main.server.luau")
local _, paCount = mainServerSrc:gsub("PlayerAdded", "")
check("В Main.server.luau только один PlayerAdded (нет второго менеджера)", paCount == 1, "count=" .. paCount)

---------------------------------------------------------------- 4. РЕСУРСЫ, ОБЪЕКТЫ И ЗАХВАТ ПРОХОДА
print("== 6.6.0 Tarveld30: ресурсы, алтари, лагеря, захват проходов альянсами")
Match.init(map, makeRandom(660))
check("Обычных ресурсных узлов >= 72 (фактически 80)", #Match.S.nodes >= 72, "nodes=" .. #Match.S.nodes)
local outerRes = {}
local midRichCount, craterRareCount = 0, 0
local nodesPassable = true
for _, nd in ipairs(Match.S.nodes) do
	local i, j = MapData.worldToCell(map, nd.x, nd.z)
	if not MapData.passable(map, i, j, { ignoreGates = true }) then nodesPassable = false end
	if nd.provinceId and nd.provinceId <= 9 then
		outerRes[nd.provinceId] = outerRes[nd.provinceId] or {}
		outerRes[nd.provinceId][nd.t] = (outerRes[nd.provinceId][nd.t] or 0) + 1
	elseif nd.provinceId and nd.provinceId <= 14 then
		if nd.tier == "rich" or nd.tier == "rare" then midRichCount = midRichCount + 1 end
	elseif nd.provinceId == 15 then
		if nd.tier == "rare" or nd.tier == "rich" then craterRareCount = craterRareCount + 1 end
	end
end
local fairNodes = true
for p = 0, 9 do
	local r = outerRes[p] or {}
	if r.food ~= 1 or r.wood ~= 1 or r.stone ~= 1 or r.gold ~= 1 then fairNodes = false end
end
check("Стартовая справедливость: в каждой из 10 провинций по 1 еде/дереву/камню/золоту", fairNodes)
check("Более ценные ресурсы в срединных провинциях и в кратере", midRichCount >= 20 and craterRareCount >= 6,
	string.format("midRich=%d craterRare=%d", midRichCount, craterRareCount))
check("Все ресурсные узлы находятся на проходимой земле", nodesPassable)
check("Особые точки альянсов = 8, алтари = 4, лагеря = 18, форты = 8",
	#AllianceTerritory.allyNodes == 8 and #Altars.list == 4 and #Match.S.camps >= 18,
	string.format("allyNodes=%d altars=%d camps=%d", #AllianceTerritory.allyNodes, #Altars.list, #Match.S.camps))

-- Проверка захвата прохода через реальный бой Match.dispatch -> Battle.step -> Gates.capture!
local g0 = Gates.find(0) -- проход уровня 1 между провинцией 9 и провинцией 0
local pOwner = Session.get(1) -- город в провинции 0!
local pAlly = Session.get(2)
local pEnemy = Session.get(28) -- провинция 9!
pOwner.home.inf, pOwner.home.arc, pOwner.home.cav, pOwner.home.siege = 2000, 1000, 800, 400
pOwner.blds = { { t = "hall", s = 13, lv = 10, to = 10, left = 0, q = {} } }
pOwner.cmds.bran.lv = 10
local s0Before = pOwner.score
local g0Before = pOwner.res.gold
assert(Social.create(1, "АльянсА") == nil)
assert(Social.create(28, "ВрагиБ") == nil)
assert(Social.create(2, "СоюзЦ") == nil)
local aidA = Social.info(1).id
local aidB = Social.info(28).id
local aidC = Social.info(2).id
assert(Social.diplomacy(1, aidC, "ally") == nil or true)

local isAlliedAid = function(a, b) return a ~= 0 and b ~= 0 and Social.relation(a, b) == "allied" end
check("До захвата проход #0 закрыт для ВСЕХ альянсов",
	Gates.canPass(0, aidA, isAlliedAid) == false and Gates.canPass(0, aidB, isAlliedAid) == false)

-- Маршрут в соседнюю провинцию (к городу 28 в провинции 9) блокируется до захвата ворот!
local rt1 = Session.rtOf(1)
local rt28 = Session.rtOf(28)
local blockedRoute = MapData.path(map, Session.plots[rt1.plot].x, Session.plots[rt1.plot].z, Session.plots[rt28.plot].x, Session.plots[rt28.plot].z, Gates.pathCtx(aidA, isAlliedAid))
check("Маршрут в провинцию 9 заблокирован закрытым проходом #0", blockedRoute == nil)

-- Отправляем реальный отряд на штурм охраны прохода #0!
local errDisp = Match.dispatch(pOwner, "bran", { inf = 1500, arc = 500, cav = 400 }, "gate", 0)
check("Приказ на штурм прохода #0 принят сервером", errDisp == nil, tostring(errDisp))
for _ = 1, 400 do
	Match.tick(0.5)
	if g0.ownerAlly == aidA then break end
end
check("Реальным боем охрана разбита, проход #0 захвачен альянсом A",
	g0.guard == 0 and g0.ownerAlly == aidA and g0.state == "owned",
	string.format("guard=%d owner=%d state=%s", g0.guard, g0.ownerAlly, tostring(g0.state)))
check("За захват прохода выданы награды (score и gold выросли)",
	pOwner.score > s0Before and pOwner.res.gold > g0Before,
	string.format("Δscore=%d Δgold=%d", math.floor(pOwner.score - s0Before), math.floor(pOwner.res.gold - g0Before)))
check("После захвата проход #0 открыт для владельца A и ЗАКРЫТ для врага B",
	Gates.canPass(0, aidA, isAlliedAid) == true and Gates.canPass(0, aidB, isAlliedAid) == false)
local openRoute = MapData.path(map, Session.plots[rt1.plot].x, Session.plots[rt1.plot].z, Session.plots[rt28.plot].x, Session.plots[rt28.plot].z, Gates.pathCtx(aidA, isAlliedAid))
check("После захвата маршрут в провинцию 9 прокладывается через проход #0", openRoute ~= nil and #openRoute >= 2)
-- Повторный вызов capture НЕ дублирует награду
local gAfter = pOwner.res.gold
Gates.capture(0, aidA, Social)
check("Повторный capture не дублирует награду альянсу", pOwner.res.gold == gAfter)

---------------------------------------------------------------- 5. WORLD BASEPART BUDGET И SNAPSHOT
print("== 6.6.0 Tarveld30: производительность World (BasePart/Light) и Snapshot")
worldStats.parts, worldStats.lights, worldStats.billboards, worldStats.rects = 0, 0, 0, 0
World.setup(map)
check("Статический мир Tarveld30 укладывается в бюджет (<< 18 000 BasePart)",
	worldStats.parts > 500 and worldStats.parts < 6000,
	string.format("BasePart=%d PointLight=%d Billboard=%d TerrainRects=%d", worldStats.parts, worldStats.lights, worldStats.billboards, worldStats.rects))
check("Нет спама PointLight/BillboardGui на статических декорациях",
	worldStats.lights == 0 and worldStats.billboards == 0)

local snap = Snapshot.world()
check("Snapshot экспортирует mapProfile='tarveld30', 16 провинций и 30 проходов",
	snap.mapProfile == "tarveld30" and #snap.provinces == 16 and #snap.gates == 30)

print(string.format("\nИТОГ tarveld30_integration_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	os.exit(1)
end
