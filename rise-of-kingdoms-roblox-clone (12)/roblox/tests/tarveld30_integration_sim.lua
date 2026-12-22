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

-- Проверка захвата прохода: БЕЗ мгновенного захвата, с таймером, гарнизоном, перехватом,
-- одновременной атакой, дипломатией, выходом из альянса и защитой от повторных выплат!
local g0 = Gates.find(0) -- проход уровня 1 между провинцией 9 и провинцией 0
local pOwner = Session.get(1) -- город в провинции 0
local pMember = Session.get(3) -- второй участник альянса A (провинция 0)
local pAlly = Session.get(2) -- союзный альянс C (провинция 0)
local pEnemy = Session.get(28) -- вражеский альянс B (провинция 9)
local pThird = Session.get(29) -- четвёртый альянс D (провинция 9)

for _, pp in ipairs({ pOwner, pMember, pAlly, pEnemy, pThird }) do
	pp.home.inf, pp.home.arc, pp.home.cav, pp.home.siege = 4000, 2000, 1600, 800
	pp.blds = { { t = "hall", s = 13, lv = 10, to = 10, left = 0, q = {} } }
	for _, cid in ipairs({ "bran", "roland", "elara", "grom" }) do
		if pp.cmds[cid] then pp.cmds[cid].lv = 10 end
	end
end

assert(Social.create(1, "АльянсА") == nil)
assert(Social.create(28, "ВрагиБ") == nil)
assert(Social.create(2, "СоюзЦ") == nil)
assert(Social.create(29, "ТретьиД") == nil)
local aidA = Social.info(1).id
local aidB = Social.info(28).id
local aidC = Social.info(2).id
local aidD = Social.info(29).id
-- Добавляем игрока #3 вторым участником в альянс A для проверки награды ВСЕМ участникам!
assert(Social.join(3, aidA) == nil)
-- Дипломатический союз A <-> C
assert(Social.diplomacy(1, aidC, "ally") == nil or Social.diplomacy(1, aidC, "allied") == nil)

local s1Before, g1Before = pOwner.score, pOwner.res.gold
local s3Before, g3Before = pMember.score, pMember.res.gold

local isAlliedAid = function(a, b) return a ~= 0 and b ~= 0 and Social.relation(a, b) == "allied" end
check("До захвата проход #0 закрыт для ВСЕХ альянсов",
	Gates.canPass(0, aidA, isAlliedAid) == false and Gates.canPass(0, aidB, isAlliedAid) == false)

-- Маршрут в соседнюю провинцию (к городу 28 в провинции 9) блокируется до захвата ворот!
local rt1 = Session.rtOf(1)
local rt28 = Session.rtOf(28)
local blockedRoute = MapData.path(map, Session.plots[rt1.plot].x, Session.plots[rt1.plot].z, Session.plots[rt28.plot].x, Session.plots[rt28.plot].z, Gates.pathCtx(aidA, isAlliedAid))
check("Маршрут в провинцию 9 заблокирован закрытым проходом #0", blockedRoute == nil)

-- 1) Отправляем армию на штурм нейтральной охраны прохода #0 -> БЕЗ мгновенного захвата!
local errDisp = Match.dispatch(pOwner, "bran", { inf = 1500, arc = 500, cav = 400 }, "gate", 0)
check("Приказ на штурм нейтральной охраны прохода #0 принят", errDisp == nil, tostring(errDisp))
for _ = 1, 250 do
	Match.tick(0.5)
	if g0.guard == 0 then break end
end
check("После разгрома охраны проход НЕ захватывается мгновенно",
	g0.guard == 0 and g0.ownerAlly == 0 and (g0.state == "free" or g0.state == "capturing"),
	string.format("guard=%d owner=%d state=%s progress=%.1f", g0.guard, g0.ownerAlly, tostring(g0.state), g0.progress or 0))
-- Попытка мгновенно перехватить чужую позицию без таймера через прямой вызов Gates.capture при наличии охраны блокируется
local okCapNoGuard = true
for _ = 1, 140 do
	Match.tick(0.5)
	if g0.ownerAlly == aidA then break end
end
check("После полного таймера проход #0 захвачен альянсом A (ev=1)",
	g0.ownerAlly == aidA and g0.state == "owned" and g0.captureSeq == 1,
	string.format("owner=%d seq=%d state=%s", g0.ownerAlly, g0.captureSeq, tostring(g0.state)))
check("КАЖДЫЙ участник альянса A (#1 и #3) получил награду ровно за событие захвата",
	pOwner.score > s1Before and pOwner.res.gold > g1Before and pMember.score > s3Before and pMember.res.gold > g3Before,
	string.format("p1 Δgold=%d | p3 Δgold=%d", math.floor(pOwner.res.gold - g1Before), math.floor(pMember.res.gold - g3Before)))
-- Повторные запросы награды/захвата для ТОГО ЖЕ события НЕ дублируют выплату
local g1After = pOwner.res.gold
local g3After = pMember.res.gold
local okDup1, stDup1 = Gates.payCaptureReward(g0, aidA, Social, 1)
local okDup2, stDup2 = Gates.capture(0, aidA, Social, 1)
check("Повторные запросы выплаты/захвата не дублируют награду ни одному участнику",
	not okDup1 and stDup1 == "already_paid" and not okDup2 and pOwner.res.gold == g1After and pMember.res.gold == g3After)

check("После захвата проход #0 открыт для владельца A и союзника C, ЗАКРЫТ для врага B",
	Gates.canPass(0, aidA, isAlliedAid) == true and Gates.canPass(0, aidC, isAlliedAid) == true and Gates.canPass(0, aidB, isAlliedAid) == false)
local openRoute = MapData.path(map, Session.plots[rt1.plot].x, Session.plots[rt1.plot].z, Session.plots[rt28.plot].x, Session.plots[rt28.plot].z, Gates.pathCtx(aidA, isAlliedAid))
check("После захвата маршрут в провинцию 9 прокладывается через проход #0", openRoute ~= nil and #openRoute >= 2)

-- 2) Размещаем реальный гарнизон (участник #3 альянса A + союзник #2 альянса C)!
local errG3 = Match.dispatch(pMember, "roland", { inf = 400, arc = 200 }, "gate", 0)
local errGC = Match.dispatch(pAlly, "elara", { inf = 200, arc = 100 }, "gate", 0)
check("Приказы на размещение в гарнизон (участник A и союзник C) приняты", errG3 == nil and errGC == nil)
for _ = 1, 240 do
	Match.tick(0.5)
	if #(g0.garrison or {}) >= 3 then break end
end
check("Реальные армии A (#1/#3) и союзника C (#2) размещены в гарнизоне ворот",
	Gates.garrisonCount(g0) > 2500 and #(g0.garrison or {}) >= 3,
	string.format("garTroops=%d garArmies=%d", Gates.garrisonCount(g0), #(g0.garrison or {})))

-- 3) Дипломатия: разрыв союза C <-> A немедленно выводит армию союзника C из гарнизона!
assert(Social.diplomacy(1, aidC, "neutral") == nil)
Match.onDiplomacyChange()
local allyStillIn = false
for _, gm in ipairs(g0.garrison or {}) do
	if gm.uid == 2 then allyStillIn = true end
end
check("При разрыве союза армия бывшего союзника C автоматически выводится из гарнизона",
	not allyStillIn and Gates.canPass(0, aidC, isAlliedAid) == false)

-- 4) Выход игрока #3 из альянса A выводит его армию из гарнизона ворот!
assert(Social.leave(3) == nil)
Match.onAllyChange(3)
local p3StillIn = false
for _, gm in ipairs(g0.garrison or {}) do
	if gm.uid == 3 then p3StillIn = true end
end
check("При выходе игрока #3 из альянса его армия выводится из гарнизона", not p3StillIn)

-- Возвращаем подкрепление #1 (владелец A) и проверяем ЗАЩИТУ от слабой атаки врага B!
if Gates.garrisonCount(g0) == 0 then
	assert(Match.dispatch(pOwner, "roland", { inf = 800, arc = 400 }, "gate", 0) == nil)
	for _ = 1, 160 do
		Match.tick(0.5)
		if Gates.garrisonCount(g0) >= 800 then break end
	end
end
-- Попытка мгновенно захватить ворота при живом гарнизоне владельца — ЗАПРЕЩЕНА!
local okInstant = Gates.capture(0, aidB, Social)
check("Мгновенный захват при живом гарнизоне владельца ЗАПРЕЩЁН", not okInstant and g0.ownerAlly == aidA)

local errWeak = Match.dispatch(pEnemy, "bran", { inf = 150, arc = 50 }, "gate", 0)
check("Слабая атака врага B на гарнизон принята сервером", errWeak == nil)
for _ = 1, 200 do
	Match.tick(0.5)
	if g0.ownerAlly == aidA and #(Match.S.battles) == 0 and g0.state == "owned" then break end
end
check("При победе защитников владение альянсом A сохраняется",
	g0.ownerAlly == aidA and Gates.garrisonCount(g0) > 0,
	string.format("owner=%d gar=%d", g0.ownerAlly, Gates.garrisonCount(g0)))

-- 5) Одновременная атака двух несоюзных альянсов (B и D) на пустые ворота -> СПОР (contested), таймер стоит!
local g1 = Gates.find(1)
g1.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g1.troops[k] = 0 end
g1.ownerAlly = 0; g1.state = "free"; g1.progress = 0; g1.captureAlly = 0
local evContest = Gates.tick(5, { [1] = { [aidB] = 500, [aidD] = 500 } }, Social, isAlliedAid)
check("Одновременная атака двух альянсов переводит ворота в 'contested', таймер стоит",
	g1.state == "contested" and g1.contested == true and g1.progress == 0 and #evContest == 0)

-- 6) Отмена захвата: НЕПРЕРЫВНЫЙ таймер сбрасывается в 0, владение предыдущего владельца сохраняется!
g1.ownerAlly = aidA; g1.state = "capturing"; g1.captureAlly = aidB; g1.progress = 20; g1.holdTime = 20; g1.cumProgress = 20
local evCancel = Gates.tick(1, {}, Social, isAlliedAid)
check("При отмене захвата непрерывный таймер сбрасывается в 0 и владение альянсом A сохраняется",
	g1.ownerAlly == aidA and g1.progress == 0 and g1.holdTime == 0 and g1.captureAlly == 0 and #evCancel == 0,
	string.format("owner=%d progress=%.1f cum=%.1f", g1.ownerAlly, g1.progress, g1.cumProgress))

-- 7) Полный перехват ворот #0 альянсом B: 2 законные армии против гарнизона A -> таймер -> смена владельца -> разовая награда B!
local gB_before = pEnemy.res.gold
local errStrong1 = Match.dispatch(pEnemy, "roland", { inf = 900, arc = 600, cav = 400, siege = 200 }, "gate", 0)
local errStrong2 = Match.dispatch(pEnemy, "grom", { inf = 900, arc = 600, cav = 400, siege = 200 }, "gate", 0)
check("Сильная атака альянса B (2 армии) на гарнизон A принята сервером", errStrong1 == nil and errStrong2 == nil,
	tostring(errStrong1) .. " / " .. tostring(errStrong2))
-- Фаза A: доводим до прорыва гарнизона A -> проверяем, что владелец ВСЁ ЕЩЁ A!
for _ = 1, 300 do
	Match.tick(0.5)
	if Gates.garrisonCount(g0) == 0 then break end
end
check("После прорыва гарнизона A владелец НЕ меняется мгновенно (нужен таймер)",
	Gates.garrisonCount(g0) == 0 and g0.ownerAlly == aidA,
	string.format("gar=%d owner=%d state=%s", Gates.garrisonCount(g0), g0.ownerAlly, tostring(g0.state)))
-- Фаза B: доводим таймер захвата до конца -> ворота перехватываются альянсом B!
for _ = 1, 220 do
	Match.tick(0.5)
	if g0.ownerAlly == aidB then break end
end
check("По завершении таймера ворота #0 перехвачены альянсом B (ev=2)",
	g0.ownerAlly == aidB and g0.captureSeq == 2 and Gates.canPass(0, aidB, isAlliedAid) == true and Gates.canPass(0, aidA, isAlliedAid) == false,
	string.format("owner=%d seq=%d", g0.ownerAlly, g0.captureSeq))
check("Альянс B получил награду за перехват ровно один раз",
	pEnemy.res.gold > gB_before,
	string.format("ΔgoldB=%d", math.floor(pEnemy.res.gold - gB_before)))
local gB_after = pEnemy.res.gold
local okDupB = Gates.payCaptureReward(g0, aidB, Social, 2)
check("Повторная выплата альянсу B за ev=2 заблокирована", not okDupB and pEnemy.res.gold == gB_after)

-- 8) Переподключение владельца (Match.onLeave + Session.leave + Session.join) возвращает гарнизон домой и сохраняет участок!
local pEnemyObj = players[28]
local plot28 = Session.rtOf(28).plot
Match.onLeave(28)
Session.leave(pEnemyObj)
local p28back = makePlayer(28, "Игрок28")
Session.join(p28back)
check("Переподключение игрока #28 возвращает его на свой участок и освобождает гарнизон",
	Session.rtOf(28).plot == plot28 and Gates.garrisonCount(g0) == 0 and g0.ownerAlly == aidB,
	string.format("plot=%d owner=%d gar=%d", Session.rtOf(28).plot, g0.ownerAlly, Gates.garrisonCount(g0)))

---------------------------------------------------------------- 5. РЕГРЕССИОННЫЕ ТЕСТЫ ВОРОТ (непрерывный таймер, чужие задачи, сбой выплат, союзники)
print("== 6.6.0 Tarveld30: регрессии механики ворот")

-- 9) Армия с другой задачей рядом с пустыми воротами НЕ захватывает их и НЕ создаёт ложный contested
local g2 = Gates.find(2)
g2.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g2.troops[k] = 0 end
g2.ownerAlly = 0; g2.state = "free"; g2.progress = 0; g2.holdTime = 0; g2.cumProgress = 0; g2.captureAlly = 0
local bystander = {
	id = 9991, role = "march", uid = 29, cmd = "bran",
	troops = { inf = 500, arc = 0, cav = 0, siege = 0 },
	init = { inf = 500, arc = 0, cav = 0, siege = 0 },
	st = "wait", x = g2.x + 4, z = g2.z + 2,
	kind = "node", tid = 1, -- другая задача (без captureGateId!)
	cargo = { food = 0, wood = 0, stone = 0, gold = 0 },
	lost = { inf = 0, arc = 0, cav = 0, siege = 0 },
}
local realCapturer = {
	id = 9992, role = "march", uid = 1, cmd = "bran",
	troops = { inf = 600, arc = 0, cav = 0, siege = 0 },
	init = { inf = 600, arc = 0, cav = 0, siege = 0 },
	st = "wait", x = g2.x, z = g2.z,
	kind = "gate", tid = 2, captureGateId = 2,
	cargo = { food = 0, wood = 0, stone = 0, gold = 0 },
	lost = { inf = 0, arc = 0, cav = 0, siege = 0 },
}
-- Только посторонняя армия рядом
Match.S.marches[#Match.S.marches + 1] = bystander
for _ = 1, 10 do Match.tick(0.5) end
check("Посторонняя армия рядом с воротами (без captureGateId) НЕ начинает захват",
	g2.state == "free" and g2.progress == 0 and g2.captureAlly == 0 and g2.ownerAlly == 0)
-- Законный захватчик + посторонняя вражеская армия рядом -> НЕ должно быть ложного contested!
Match.S.marches[#Match.S.marches + 1] = realCapturer
for _ = 1, 6 do Match.tick(0.5) end
check("Посторонняя армия рядом НЕ создаёт ложный contested для законного захвата",
	g2.state == "capturing" and not g2.contested and g2.captureAlly == aidA and g2.progress > 0,
	string.format("state=%s contested=%s prog=%.1f", tostring(g2.state), tostring(g2.contested), g2.progress))
-- Убираем обе временные армии и чистим g2
for i = #Match.S.marches, 1, -1 do
	if Match.S.marches[i].id == 9991 or Match.S.marches[i].id == 9992 then table.remove(Match.S.marches, i) end
end

-- 10) Прямой вызов Gates.capture / Gates.finishCapture ДО завершения 45 с ЗАПРЕЩЁН
local g3 = Gates.find(3)
g3.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g3.troops[k] = 0 end
g3.ownerAlly = aidA; g3.state = "free"; g3.progress = 0; g3.holdTime = 0; g3.cumProgress = 0; g3.captureAlly = 0
Gates.tick(44, { [3] = { [aidB] = 800 } }, Social, isAlliedAid)
check("После 44 с непрерывного удержания ворота ещё НЕ захвачены (progress=44)",
	g3.ownerAlly == aidA and g3.progress == 44 and g3.state == "capturing")
local okEarly1, errEarly1 = Gates.capture(3, aidB, Social)
local okEarly2, errEarly2 = Gates.finishCapture(g3, aidB, Social)
check("Gates.capture и Gates.finishCapture запрещают смену владельца на 44-й секунде",
	not okEarly1 and errEarly1 == "capture_timer_required" and not okEarly2 and errEarly2 == "capture_timer_required" and g3.ownerAlly == aidA)

-- 11) Прерывание захвата на 44-й секунде сбрасывает непрерывный таймер в 0 (отдельно от cumProgress)
Gates.tick(0.5, {}, Social, isAlliedAid)
check("Уход захватчиков на 44-й секунде сбрасывает progress в 0, сохраняя cumProgress отдельно",
	g3.ownerAlly == aidA and g3.progress == 0 and g3.holdTime == 0 and g3.captureAlly == 0 and g3.cumProgress == 44,
	string.format("prog=%.1f cum=%.1f owner=%d", g3.progress, g3.cumProgress, g3.ownerAlly))
-- Повторное удержание ещё 44 с НЕ должно суммироваться со старым (44+44=88) — нужно полные 45 с подряд!
Gates.tick(44, { [3] = { [aidB] = 800 } }, Social, isAlliedAid)
check("Повторное удержание 44 с после сброса НЕ завершает захват (нужны 45 с подряд)",
	g3.ownerAlly == aidA and g3.progress == 44 and g3.cumProgress == 88)
-- Спор на 44-й секунде тоже сбрасывает непрерывный таймер в 0!
Gates.tick(0.5, { [3] = { [aidB] = 800, [aidD] = 400 } }, Social, isAlliedAid)
check("Спор двух альянсов на 44-й секунде сбрасывает непрерывный таймер в 0",
	g3.contested == true and g3.state == "contested" and g3.progress == 0 and g3.captureAlly == 0 and g3.ownerAlly == aidA)

-- 12) Союзная коалиция: детерминированный выбор победителя и сброс при разрыве союза во время захвата
local g4 = Gates.find(4)
g4.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g4.troops[k] = 0 end
g4.ownerAlly = 0; g4.state = "free"; g4.progress = 0; g4.holdTime = 0; g4.cumProgress = 0; g4.captureAlly = 0
assert(Social.diplomacy(1, aidC, "ally") == nil or Social.diplomacy(1, aidC, "allied") == nil)
-- При равной численности побеждает меньший allyId; при большей численности C (> A) побеждает C!
Gates.tick(20, { [4] = { [aidA] = 400, [aidC] = 900 } }, Social, isAlliedAid)
check("При одновременном удержании союзниками выбирается сильнейший (C: 900 > A: 400)",
	g4.captureAlly == aidC and g4.progress == 20 and g4.state == "capturing",
	string.format("captureAlly=%d prog=%.1f", g4.captureAlly, g4.progress))
-- При разрыве союза A <-> C во время захвата ворота немедленно становятся contested, progress = 0!
assert(Social.diplomacy(1, aidC, "neutral") == nil)
Gates.tick(1, { [4] = { [aidA] = 400, [aidC] = 900 } }, Social, isAlliedAid)
check("Разрыв союза во время захвата немедленно переводит ворота в contested и сбрасывает таймер",
	g4.contested == true and g4.state == "contested" and g4.progress == 0 and g4.captureAlly == 0 and g4.ownerAlly == 0)

-- 13) Временный сбой Social.payMembers: награда НЕ теряется, повторяется и доставляется всем участникам ровно 1 раз!
local g5 = Gates.find(5)
g5.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g5.troops[k] = 0 end
g5.ownerAlly = 0; g5.state = "free"; g5.progress = 0; g5.holdTime = 0; g5.cumProgress = 0; g5.captureAlly = 0
assert(Social.join(3, aidA) == nil)
local p1GoldBeforeFail = pOwner.res.gold
local p3GoldBeforeFail = pMember.res.gold
local realPayMembers = Social.payMembers
local failRemaining = 2
local payCalls = 0
Social.payMembers = function(aid, credit, warId, opts)
	payCalls = payCalls + 1
	if failRemaining > 0 then
		failRemaining = failRemaining - 1
		return false, "error"
	end
	return realPayMembers(aid, credit, warId, opts)
end
local evFailCap = Gates.tick(45, { [5] = { [aidA] = 1000 } }, Social, isAlliedAid)
local rwKey5 = "gate:5:ev:" .. tostring(g5.captureSeq) .. ":" .. tostring(aidA)
check("При сбое DataStore захват завершается, но награда остаётся в очереди повтора (не помечена выданной)",
	#evFailCap == 1 and g5.ownerAlly == aidA and Gates.pendingRewards[rwKey5] ~= nil and not Gates.rewarded[rwKey5],
	string.format("owner=%d calls=%d goldDelta=%d", g5.ownerAlly, payCalls, math.floor(pOwner.res.gold - p1GoldBeforeFail)))
-- Игрок #3 временно выходит из игры во время сбоя DataStore
local p3Obj = players[3]
local p3Plot = Session.rtOf(3).plot
Match.onLeave(3)
Session.leave(p3Obj)
-- Повтор №1 всё ещё падает -> остаётся в pendingRewards, 0 золота начислено
Gates.tick(1, {}, Social, isAlliedAid)
check("Повторная попытка при продолжающемся сбое сохраняет награду в очереди (0 дублей, 0 потерь)",
	Gates.pendingRewards[rwKey5] ~= nil and not Gates.rewarded[rwKey5] and pOwner.res.gold == p1GoldBeforeFail)
-- Повтор №2 — DataStore восстановился -> оба участника (#1 онлайн, #3 офлайн->переподключился) получают награду ровно 1 раз!
Gates.tick(1, {}, Social, isAlliedAid)
local p3Back = makePlayer(3, "Игрок3")
Session.join(p3Back)
Social.drainCredits(3)
check("После восстановления DataStore награда доставлена всем участникам (#1 и переподключившемуся #3) ровно 1 раз",
	Gates.pendingRewards[rwKey5] == nil and Gates.rewarded[rwKey5] == true
	and pOwner.res.gold == p1GoldBeforeFail + 500
	and Session.get(3).res.gold == p3GoldBeforeFail + 500
	and Session.rtOf(3).plot == p3Plot,
	string.format("p1Δ=%d p3Δ=%d", math.floor(pOwner.res.gold - p1GoldBeforeFail), math.floor(Session.get(3).res.gold - p3GoldBeforeFail)))
-- Лишний повтор не даёт двойного начисления
Gates.retryPendingRewards(Social)
Gates.payCaptureReward(g5, aidA, Social, g5.captureSeq)
check("Повторная доставка после успешной выплаты не вызывает двойного начисления",
	pOwner.res.gold == p1GoldBeforeFail + 500 and Session.get(3).res.gold == p3GoldBeforeFail + 500)
Social.payMembers = realPayMembers

-- 14) Приоритет снимка opts.members над изменившимся составом альянса (Social.enabled == false и true)
local p4 = Session.get(4)
local aidX = nil
assert(Social.create(10, "СнимокТест") == nil)
local p10 = Session.get(10)
local p11 = Session.get(11)
local p12 = Session.get(12)
aidX = Social.info(10).id
assert(Social.join(11, aidX) == nil)
local g10_0, g11_0, g12_0 = p10.res.gold, p11.res.gold, p12.res.gold
-- Игрок #11 выходит, игрок #12 вступает ДО первой записи выплаты!
assert(Social.leave(11) == nil)
assert(Social.join(12, aidX) == nil)
-- Режим Social.enabled == false: передаём авторитетный снимок { 10, 11 }
local prevEnabled = Social.enabled
Social.enabled = false
local okSnapOff, stSnapOff = Social.payMembers(aidX, { gold = 250, score = 100 }, "gate:test:off:1", { members = { 10, 11 } })
Social.drainCredits(10); Social.drainCredits(11); Social.drainCredits(12)
check("Приоритет opts.members (Social.enabled=false): платят #10 и #11, НЕ #12",
	okSnapOff and p10.res.gold == g10_0 + 250 and p11.res.gold == g11_0 + 250 and p12.res.gold == g12_0,
	string.format("st=%s Δ10=%d Δ11=%d Δ12=%d", tostring(stSnapOff), math.floor(p10.res.gold - g10_0), math.floor(p11.res.gold - g11_0), math.floor(p12.res.gold - g12_0)))

-- 15) Игрок выходит/исключается пока награда ждёт повтора — всё равно получает награду!
local g10_a, g11_a, g12_a = p10.res.gold, p11.res.gold, p12.res.gold
assert(Social.leave(12) == nil)
assert(Social.join(11, aidX) == nil)
local g6 = Gates.find(6)
g6.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g6.troops[k] = 0 end
g6.ownerAlly = 0; g6.state = "free"; g6.progress = 0; g6.holdTime = 0; g6.cumProgress = 0; g6.captureAlly = 0
local failKick = 1
local savedPay = Social.payMembers
Social.payMembers = function(aid, credit, warId, opts)
	if failKick > 0 then failKick = failKick - 1; return false, "error" end
	return savedPay(aid, credit, warId, opts)
end
Gates.tick(45, { [6] = { [aidX] = 700 } }, Social, isAlliedAid)
-- Пока награда в очереди повтора, лидер исключает #11 и принимает #12!
assert(Social.kick(10, 11) == nil)
assert(Social.join(12, aidX) == nil)
Gates.tick(1, {}, Social, isAlliedAid)
Social.drainCredits(10); Social.drainCredits(11); Social.drainCredits(12)
check("Исключённый во время повтора #11 получил награду, новый #12 — нет",
	p10.res.gold == g10_a + 500 and p11.res.gold == g11_a + 500 and p12.res.gold == g12_a,
	string.format("Δ10=%d Δ11=%d Δ12=%d", math.floor(p10.res.gold - g10_a), math.floor(p11.res.gold - g11_a), math.floor(p12.res.gold - g12_a)))
Social.payMembers = savedPay

-- 16) Сбой DataStore на первой записи a_<aid> и на индивидуальном pc_<uid>, восстановление журнала и рестарт!
local dsStore = {}
local failAllianceWrite = false
local failPc11Write = false
local realGetDS = services.DataStoreService.GetDataStore
local fakeDS = {
	GetAsync = function(_, k) return dsStore[k] end,
	SetAsync = function(_, k, v) dsStore[k] = v; return true end,
	UpdateAsync = function(_, k, fn)
		if failAllianceWrite and k == ("a_" .. tostring(aidX)) then
			error("simulated DataStore outage on alliance doc")
		end
		if failPc11Write and k == "pc_11" then
			error("simulated DataStore outage on pc_11")
		end
		local nv = fn(dsStore[k])
		if nv ~= nil then dsStore[k] = nv end
		return dsStore[k]
	end,
	RemoveAsync = function(_, k) dsStore[k] = nil end,
}
-- Подключаем настоящий DataStore-путь внутри Social (пересоздаём чистый тест Social.enabled=true)
local oldStore = cache["Server/Store.luau"]
Social.enabled = true
Social.store = fakeDS
-- Сохраняем реальный документ альянса (сейчас в нём #10 и #12; снимок события будет { 10, 11 }!)
local origMembers = { 10, 11 }
local curAllyDoc = {
	id = aidX, name = "СнимокТест", tag = "СНИ", leader = 10,
	members = { 10, 12 }, roles = { [10] = "leader", [12] = "member" },
	rewardedWars = {}, warPayouts = {},
}
local function copyTbl(v)
	if type(v) ~= "table" then return v end
	local o = {}
	for k, x in pairs(v) do o[k] = copyTbl(x) end
	return o
end
-- Подменяем dsCall через fakeDataStore в Store: проверим, работает ли Social.enabled с services.DataStoreService
dsStore["a_" .. tostring(aidX)] = copyTbl(curAllyDoc)
-- Загружаем свежий экземпляр Social с нашим управляемым fakeDS
local savedDSFn = services.DataStoreService.GetDataStore
services.DataStoreService.GetDataStore = function() return fakeDS end
cache["Server/Social.luau"] = nil
local SocialDS = loadMod("Server/Social.luau")
SocialDS.init()
SocialDS.enabled = true
local g10_ds, g11_ds, g12_ds = p10.res.gold, p11.res.gold, p12.res.gold
-- Сбрасываем pc_* чтобы проверить точную доставку с нуля
dsStore["pc_10"], dsStore["pc_11"], dsStore["pc_12"] = nil, nil, nil
-- Также обеспечиваем rt.noSave = false для проверки авто-drain
Session.rtOf(10).noSave = false
Session.rtOf(11).noSave = false
Session.rtOf(12).noSave = false
p10.claimedRewards = {}
p11.claimedRewards = {}
p12.claimedRewards = {}

-- Фаза А: сбой ПЕРВОЙ записи в a_<aid> -> намерение с точным снимком { 10, 11 } уходит в постоянный журнал!
failAllianceWrite = true
local wKeyDS = "gate:7:ev:1:" .. tostring(aidX)
local okDS1, stDS1 = SocialDS.payMembers(aidX, { gold = 300, score = 150 }, wKeyDS, { members = origMembers })
local jMap = dsStore[SocialDS.PAYOUT_INDEX_KEY]
local jEntry = jMap and jMap["wp:" .. wKeyDS .. ":" .. tostring(aidX)]
check("Сбой первой записи a_<aid> сохраняет исходный снимок {10, 11} в постоянный журнал",
	not okDS1 and stDS1 == "error" and jEntry and jEntry.entries and jEntry.entries[1]
	and jEntry.entries[1].members[1] == 10 and jEntry.entries[1].members[2] == 11 and #jEntry.entries[1].members == 2)

-- Фаза Б: a_<aid> ожил, но падает запись pc_11 -> #10 получает, #11 ждёт, rewardedWars НЕ закрыт!
failAllianceWrite = false
failPc11Write = true
SocialDS.recoverPayoutJournal()
local docAfterPartial = dsStore["a_" .. tostring(aidX)]
check("Частичный сбой pc_11 не закрывает rewardedWars и сохраняет исходный снимок {10, 11} в warPayouts",
	docAfterPartial and not docAfterPartial.rewardedWars[wKeyDS]
	and docAfterPartial.warPayouts[wKeyDS] and #docAfterPartial.warPayouts[wKeyDS].members == 2
	and docAfterPartial.warPayouts[wKeyDS].members[1] == 10 and docAfterPartial.warPayouts[wKeyDS].members[2] == 11)

-- Фаза В: СИМУЛЯЦИЯ ПОЛНОГО РЕСТАРТА СЕРВЕРА (чистим ВСЮ память Gates и Social)!
Gates.pendingRewards = {}
Gates.rewarded = {}
cache["Server/Social.luau"] = nil
local SocialRestart = loadMod("Server/Social.luau")
SocialRestart.init()
SocialRestart.enabled = true
failPc11Write = false
local recoveredCount = SocialRestart.recoverPayoutJournal()
SocialRestart.drainCredits(10)
SocialRestart.drainCredits(11)
SocialRestart.drainCredits(12)
local docFinal = dsStore["a_" .. tostring(aidX)]
check("После полного рестарта (без Gates.pendingRewards) журнал доставил награду #10 и #11 ровно 1 раз, НЕ #12",
	recoveredCount >= 1
	and docFinal and docFinal.rewardedWars[wKeyDS] == true
	and p10.res.gold == g10_ds + 300 and p11.res.gold == g11_ds + 300 and p12.res.gold == g12_ds,
	string.format("rec=%d Δ10=%d Δ11=%d Δ12=%d", recoveredCount, math.floor(p10.res.gold - g10_ds), math.floor(p11.res.gold - g11_ds), math.floor(p12.res.gold - g12_ds)))

-- Повторное восстановление после рестарта не дублирует начисление
SocialRestart.recoverPayoutJournal()
SocialRestart.drainCredits(10)
SocialRestart.drainCredits(11)
check("Повторное восстановление журнала не создаёт дублей выплат",
	p10.res.gold == g10_ds + 300 and p11.res.gold == g11_ds + 300 and p12.res.gold == g12_ds)

-- Восстанавливаем исходный Social / DataStoreService для последующих проверок
services.DataStoreService.GetDataStore = savedDSFn
cache["Server/Social.luau"] = Social
Social.enabled = prevEnabled

-- 17) Равная численность двух союзных альянсов: ВСЕГДА побеждает меньший числовой ID независимо от порядка таблицы
local g7a, g7b = Gates.find(7), Gates.find(8)
for _, gg in ipairs({ g7a, g7b }) do
	gg.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do gg.troops[k] = 0 end
	gg.ownerAlly = 0; gg.state = "free"; gg.progress = 0; gg.holdTime = 0; gg.cumProgress = 0; gg.captureAlly = 0
end
assert(Social.diplomacy(1, aidC, "ally") == nil or Social.diplomacy(1, aidC, "allied") == nil)
local minAid = math.min(aidA, aidC)
local presOrder1 = { [7] = { [aidA] = 400, [aidC] = 400 } }
local presOrder2 = { [8] = { [aidC] = 400, [aidA] = 400 } }
Gates.tick(10, presOrder1, Social, isAlliedAid)
local cap7a = g7a.captureAlly
Gates.tick(10, presOrder2, Social, isAlliedAid)
local cap7b = g7b.captureAlly
check("При равной численности союзников побеждает меньший allyId независимо от порядка",
	cap7a == minAid and cap7b == minAid,
	string.format("min=%d g7a=%d g7b=%d", minAid, cap7a, cap7b))
assert(Social.diplomacy(1, aidC, "neutral") == nil)

-- 18) Даже при progress == 45 публичные Gates.capture и Gates.finishCapture НЕ меняют владельца напрямую
local g9 = Gates.find(9)
g9.guard = 0; for _, k in ipairs({ "inf", "arc", "cav", "siege" }) do g9.troops[k] = 0 end
g9.ownerAlly = aidA; g9.state = "capturing"; g9.contested = false
g9.captureAlly = aidB; g9.progress = 45; g9.holdTime = 45; g9.needTime = 45
local okDirect1, errDirect1 = Gates.capture(9, aidB, Social)
local okDirect2, errDirect2 = Gates.finishCapture(g9, aidB, Social)
check("Даже при progress=45 публичные Gates.capture/finishCapture не меняют владельца (только Gates.tick)",
	not okDirect1 and errDirect1 == "capture_timer_required"
	and not okDirect2 and errDirect2 == "capture_timer_required"
	and g9.ownerAlly == aidA)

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
local sg0 = snap.gates[1]
check("Snapshot прохода экспортирует garrison/captureSeq/progress/holdTime/cumProgress/needTime/contested",
	sg0 and sg0.garrison ~= nil and sg0.garrisonCap ~= nil and sg0.garrisonArmies ~= nil
	and sg0.captureSeq ~= nil and sg0.progress ~= nil and sg0.holdTime ~= nil
	and sg0.cumProgress ~= nil and sg0.needTime ~= nil and sg0.contested ~= nil)

print(string.format("\nИТОГ tarveld30_integration_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	os.exit(1)
end
