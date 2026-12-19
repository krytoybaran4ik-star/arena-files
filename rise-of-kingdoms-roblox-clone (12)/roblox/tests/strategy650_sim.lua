--[[
	Blockdoms 6.5.0 — комплексный тест ресурсов, альянсов, флагов/связности,
	4 алтарей, наград и открытых полевых сражений.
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
	local function makeNode(name, map)
		local n = { Name = name, _c = map or {} }
		function n:WaitForChild(k) return self._c[k] or makeNode(k) end
		function n:FindFirstChild(k) return self._c[k] end
		return n
	end
	local sharedFolder = makeNode("Shared")
	local serverFolder = makeNode("Server")
	for _, m in ipairs({ "Config", "Util", "MapData", "City", "Battle" }) do
		local node = { Name = m, Parent = sharedFolder }
		sharedFolder._c[m] = node
		sharedFolder[m] = node
	end
	for _, m in ipairs({ "AllianceTerritory", "Altars", "FieldBattles" }) do
		local node = { Name = m, Parent = serverFolder }
		serverFolder._c[m] = node
		serverFolder[m] = node
	end
	local game = {
		GetService = function(_, svc)
			if svc == "ReplicatedStorage" then return makeNode("RS", { Shared = sharedFolder }) end
			if svc == "ServerScriptService" then return makeNode("SSS", { Server = serverFolder }) end
			return makeNode(svc)
		end,
	}
	local env = setmetatable({}, { __index = _G })
	env.game = game
	env.math = setmetatable({
		clamp = function(x, a, b)
			if x < a then return a end
			if x > b then return b end
			return x
		end,
	}, { __index = math })
	env.os = os

	local function loadMod(rel, node)
		if mods[node] then return mods[node] end
		local modEnv = setmetatable({ script = node }, { __index = env })
		modEnv.require = function(target)
			if target.Parent == sharedFolder then
				return loadMod("Shared/" .. target.Name .. ".luau", target)
			elseif target.Parent == serverFolder then
				return loadMod("Server/" .. target.Name .. ".luau", target)
			end
			error("unknown require: " .. tostring(target.Name))
		end
		local res = assert(load(readSrc(rel), "@" .. rel, "t", modEnv))()
		mods[node] = res
		return res
	end

	return {
		Config = loadMod("Shared/Config.luau", sharedFolder._c.Config),
		MapData = loadMod("Shared/MapData.luau", sharedFolder._c.MapData),
		City = loadMod("Shared/City.luau", sharedFolder._c.City),
		Battle = loadMod("Shared/Battle.luau", sharedFolder._c.Battle),
		AT = loadMod("Server/AllianceTerritory.luau", serverFolder._c.AllianceTerritory),
		Altars = loadMod("Server/Altars.luau", serverFolder._c.Altars),
		FB = loadMod("Server/FieldBattles.luau", serverFolder._c.FieldBattles),
	}
end

print("== Blockdoms 6.5.0: ресурсы, альянсы, флаги, алтари, полевые бои")
local E = makeEnv()
local Config, MapData, AT, Altars, FB, Battle = E.Config, E.MapData, E.AT, E.Altars, E.FB, E.Battle

-- 1. Конфиг и 100 сидов (быстрая проверка 100 сидов размещения алтарей и особых точек альянсов)
check("1. Лимит альянса == 15, макс. офицеров == 2", Config.AllyMaxMembers == 15 and Config.AllyMaxOfficers == 2)
check("1. Обычных источников == 18 × 4 = 72", Config.NodeCountPerTypeLarge == 18)
check("1. Особых точек альянса == 2 × 4 = 8", Config.AllyNodePerType == 2)
check("1. Алтарей ровно 4", #Config.Altars == 4)

local map = MapData.generate(7919, Config.MapSize, Config.Tile, Config.MaxPlayers)
local plots = {}
for i, c in ipairs(map.cities) do
	local x, z = MapData.cellToWorld(map, c.i, c.j)
	plots[i] = { x = x, z = z }
end
Altars.init(map)
AT.init(map, makeRng(7919), plots, Altars)

local badSeeds = 0
for s = 1, 100 do
	local m = MapData.generate(s * 137 + 19, Config.MapSize, Config.Tile, Config.MaxPlayers)
	local pl = {}
	for idx, c in ipairs(m.cities) do
		local x, z = MapData.cellToWorld(m, c.i, c.j)
		pl[idx] = { x = x, z = z }
	end
	Altars.init(m)
	AT.init(m, makeRng(s), pl, Altars)
	if #Altars.list ~= 4 or #AT.allyNodes ~= 8 then
		badSeeds = badSeeds + 1
	end
end
check("1. 100 случайных сидов: 4 алтаря и 8 особых точек альянсов", badSeeds == 0, "плохих=" .. badSeeds)

-- Возвращаемся на базовую карту seed=7919
Altars.init(map)
AT.init(map, makeRng(7919), plots, Altars)

-- 2. Поиск свободной проходимой точки вне городов/дорог/алтарей для тестов штаба и флагов
local function findFreeNear(tx, tz, minCity)
	local i0, j0 = MapData.worldToCell(map, tx, tz)
	for rad = 0, 28 do
		for dj = -rad, rad do
			for di = -rad, rad do
				local ii, jj = i0 + di, j0 + dj
				if MapData.passable(map, ii, jj) and MapData.tileAt(map, ii, jj) ~= MapData.ROAD then
					local x, z = MapData.cellToWorld(map, ii, jj)
					local ok = true
					for _, p in ipairs(plots) do
						if math.sqrt((x - p.x)^2 + (z - p.z)^2) < (minCity or 58) then ok = false break end
					end
					for _, al in ipairs(Altars.list) do
						if math.sqrt((x - al.x)^2 + (z - al.z)^2) < 46 then ok = false break end
					end
					if ok and math.abs(x) < 650 and math.abs(z) < 650 then
						return x, z
					end
				end
			end
		end
	end
	return nil
end

-- 3. Казна альянса и валидация
local okNeg = AT.donate(1, 10, "A", { food = -50 })
check("2. Казна: отрицательный вклад отклонён", not okNeg)
local okNaN = AT.donate(1, 10, "A", { gold = 0/0 })
check("2. Казна: NaN вклад отклонён", not okNaN)
local okDon = AT.donate(1, 10, "A", { food = 10000, wood = 15000, stone = 12000, gold = 6000 })
check("2. Казна: валидный вклад принят", okDon and AT.getTreasury(1).wood == 15000)

local hx, hz = findFreeNear(0, -160)
local hq, hqErr = AT.buildHq(1, hx, hz, 1, true)
check("2. Штаб альянса построен на свободной земле", hq ~= nil and hq.active == true, hqErr)

-- Отказ без альянса
local _, noAllyErr = AT.buildFlag(0, hx + 80, hz, 1, 1, true)
check("2. Нельзя построить флаг без альянса", noAllyErr ~= nil)

-- Отказ несвязанного флага (слишком далеко от HQ)
local fxFar, fzFar = findFreeNear(hx + 450, hz)
local _, farErr = AT.buildFlag(1, fxFar, fzFar, 10, 1, true)
check("2. Нельзя построить несвязанный флаг", farErr ~= nil, farErr)

-- Цепочка флагов HQ -> f1 -> f2 -> тест отключения ветки при уничтожении f1!
local function findLinked(ax, az)
	local i0, j0 = MapData.worldToCell(map, ax, az)
	for rad = 8, 20 do
		for _, off in ipairs({ { rad, 0 }, { -rad, 0 }, { 0, rad }, { 0, -rad }, { rad, rad }, { -rad, rad } }) do
			local ii, jj = i0 + off[1], j0 + off[2]
			if MapData.passable(map, ii, jj) and MapData.tileAt(map, ii, jj) ~= MapData.ROAD then
				local x, z = MapData.cellToWorld(map, ii, jj)
				local d = math.sqrt((x - ax)^2 + (z - az)^2)
				local ok = d >= 60 and d <= 175
				for _, p in ipairs(plots) do
					if math.sqrt((x - p.x)^2 + (z - p.z)^2) < 56 then ok = false break end
				end
				for _, existing in pairs(AT.flags) do
					if math.sqrt((x - existing.x)^2 + (z - existing.z)^2) < 56 then ok = false break end
				end
				if math.sqrt((x - hq.x)^2 + (z - hq.z)^2) < 56 then ok = false end
				if ok then return x, z end
			end
		end
	end
	return nil
end

local f1x, f1z = findLinked(hq.x, hq.z)
local f1, f1Err = AT.buildFlag(1, f1x, f1z, 10, 1, true)
check("2. Связанный флаг F1 построен (active=true)", f1 ~= nil and f1.active == true, f1Err)

local f2x, f2z
-- ищем F2 далеко от HQ (> 195), но близко к F1 (<= 185)
for _, rStep in ipairs({ 165, 145, 178, 125, 182 }) do
	if f2x then break end
	for ang = 0, 355, 5 do
		local a = math.rad(ang)
		local tx, tz = f1.x + math.cos(a) * rStep, f1.z + math.sin(a) * rStep
		local ii, jj = MapData.worldToCell(map, tx, tz)
		if MapData.passable(map, ii, jj) and MapData.tileAt(map, ii, jj) ~= MapData.ROAD then
			local wx, wz = MapData.cellToWorld(map, ii, jj)
			local dH = math.sqrt((wx - hq.x)^2 + (wz - hq.z)^2)
			local dF = math.sqrt((wx - f1.x)^2 + (wz - f1.z)^2)
			local ok = dH > (Config.FlagMaxLinkDist + 10) and dF >= 60 and dF <= (Config.FlagMaxLinkDist - 4) and math.abs(wx) < 680 and math.abs(wz) < 680
			for _, p in ipairs(plots) do
				if math.sqrt((wx - p.x)^2 + (wz - p.z)^2) < 56 then ok = false break end
			end
			for _, al in ipairs(Altars.list) do
				if math.sqrt((wx - al.x)^2 + (wz - al.z)^2) < 42 then ok = false break end
			end
			if ok then f2x, f2z = wx, wz break end
		end
	end
end
local f2 = f2x and AT.buildFlag(1, f2x, f2z, 10, 1, true) or nil
check("2. Флаг-ветка F2 построен через F1 (active=true)", f2 ~= nil and f2.active == true)

if f1 and f2 then
	local okOwn = AT.damageFlag(f1.id, 100, 1, false)
	check("2. Нельзя атаковать флаг своего альянса", not okOwn)
	local okNoWar = AT.damageFlag(f1.id, 100, 2, false)
	check("2. Нельзя атаковать флаг без состояния войны", not okNoWar)
	local okBurn, stBurn = AT.damageFlag(f1.id, 800, 2, true)
	check("2. Флаг начинает гореть при < 45% HP", okBurn and stBurn == "burning" and f1.burning == true)
	local okRep = AT.repairFlag(1, f1.id)
	check("2. Ремонт флага тратит казну и восстанавливает HP", okRep and f1.hp > 400)
	local okDest, stDest = AT.damageFlag(f1.id, 5000, 2, true)
	check("2. Уничтожение F1 отключает отрезанную ветку F2 (BFS)", okDest and stDest == "destroyed" and f2.active == false)
	local f1new = AT.buildFlag(1, f1x, f1z, 10, 1, true)
	check("2. Восстановление связующего флага возвращает F2 активность", f1new ~= nil and f2.active == true)
end

-- Проверка пассивного дохода особой точки альянса
local an = AT.allyNodes[1]
an.x, an.z = hq.x, hq.z
local before = AT.getTreasury(1)[an.t]
AT.tick(60)
local after = AT.getTreasury(1)[an.t]
check("2. Особая точка на активной территории пополняет казну", after > before, string.format("%d -> %d", before, after))

-- 4. Алтари: охрана, отсутствие альянса, спор, захват, суточный ключ и бонусы
local al = Altars.list[1]
local mockTerritory = { covers = function(aid) return aid == 10 or aid == 20 end }
local paidLog = {}
local mockSocial = {
	payMembers = function(aid, reward, key)
		paidLog[#paidLog + 1] = { aid = aid, key = key, reward = reward }
		return true, "ok"
	end,
}

-- Одиночка (ally 0) не захватывает
al.guard = 0
Altars.tick(200, mockTerritory, { [al.id] = { [0] = 500 } }, mockSocial, 1700000000)
check("3. Одиночка без альянса не может захватить алтарь", al.ownerAlly == 0)

-- Спор: два альянса одновременно — прогресс не растёт
Altars.tick(100, mockTerritory, { [al.id] = { [10] = 500, [20] = 500 } }, mockSocial, 1700000000)
check("3. Присутствие врага ставит алтарь в спор (прогресс == 0)", al.contested == true and al.progress == 0)

-- Захват альянсом 10 после 180с
local evs = Altars.tick(180, mockTerritory, { [al.id] = { [10] = 500 } }, mockSocial, 1700000000)
check("3. Захват алтаря после 180с + выдача награды", al.ownerAlly == 10 and #evs == 1 and #paidLog == 1)
check("3. Бонус алтаря применяется владельцу", Altars.bonusFor(10).gather == 0.15 and Altars.bonusFor(20).gather == 0)

-- Повторный захват тем же альянсом в те же сутки НЕ дублирует полную награду
al.ownerAlly = 20
al.progress = 0
Altars.tick(180, mockTerritory, { [al.id] = { [10] = 500 } }, mockSocial, 1700000100)
check("3. Суточный лимит не даёт повторную полную награду в тот же день", #paidLog == 1)
check("3. Потеря алтаря снимает бонус у предыдущего владельца", Altars.bonusFor(20).gather == 0)

-- 5. Открытые полевые сражения (O(N) spatial hash, Battle.step, подкрепление, отступление)
local function mkMarch(id, uid, x, z, inf)
	return { id = id, uid = uid, x = x, z = z, st = "out", online = true, troops = { inf = inf, arc = 0, cav = 0, siege = 0 } }
end
local m1 = mkMarch(1, 101, 220, 220, 200)
local m2 = mkMarch(2, 102, 232, 224, 150)
local m3 = mkMarch(3, 103, 225, 225, 100) -- союзник m1 (ally 10)
local m4 = mkMarch(4, 104, 225, 225, 100) -- третья сторона (ally 99)

local pairsHit = FB.detectPairs({ m1, m2 }, plots, function() return true end, 0)
check("4. Пространственный поиск обнаружил столкновение (dist <= 20)", #pairsHit == 1)

local fb = FB.start(m1, m2, 10, 20)
check("4. Полевой бой запущен (оба марша в бою)", fb ~= nil and m1.fieldBattleId == fb.id and m2.fieldBattleId == fb.id)
local okDup = FB.start(m1, m3, 10, 10)
check("4. Нельзя втянуть марш в два боя одновременно", okDup == nil)

local okReinf = FB.reinforce(fb.id, m3, 10)
check("4. Союзник успешно присоединился подкреплением", okReinf == true and #fb.sideA == 2)
local okThird = FB.reinforce(fb.id, m4, 99)
check("4. Третья сторона не может присоединиться к чужому бою", okThird == false)

-- Шаг боя через реальный Battle.step
local hpBefore = Battle.count(m2.troops)
FB.tick(5)
check("4. Battle.step наносит реальный урон в полевом бою", Battle.count(m2.troops) < hpBefore)

-- Отступление с иммунитетом
FB.retreat(m3, 10)
check("4. Отступление даёт иммунитет 12с и освобождает марш", m3.fieldBattleId == nil and m3.st == "back" and m3.retreatImmuneUntil == 22)

-- Гибель армии в полевом бою: нет зомби-марша в st=="fight" без battleId
local w1 = mkMarch(11, 201, 400, 400, 2000)
local w2 = mkMarch(12, 202, 405, 400, 5)
local wfb = FB.start(w1, w2, 30, 40)
for _ = 1, 20 do
	if not FB.list[wfb.id] then break end
	FB.tick(2)
end
check("4. Погибшая армия помечается fieldDead и выходит из fight", w2.fieldBattleId == nil and w2.st == "back" and w2.fieldDead == true)
check("4. Победитель выходит из боя с fieldNeedHome=true", w1.fieldBattleId == nil and w1.st == "back" and w1.fieldNeedHome == true)

-- Отключение игрока безопасно завершает полевой бой без утечек
local d1 = mkMarch(21, 301, 500, 500, 100)
local d2 = mkMarch(22, 302, 505, 500, 100)
local dfb = FB.start(d1, d2, 50, 60)
d2.online = false
FB.tick(1)
check("4. Отключение участника безопасно закрывает бой и освобождает соперника", FB.list[dfb.id] == nil and d1.fieldBattleId == nil and d1.fieldNeedHome == true and d2.fieldBattleId == nil)

-- Производительность пространственного поиска на 60 маршах (30 игроков)
local many = {}
for i = 1, 60 do
	many[i] = mkMarch(1000 + i, 1000 + i, (i % 10) * 60 - 270, math.floor((i - 1) / 10) * 60 - 150, 100)
end
local t0 = os.clock()
for _ = 1, 50 do
	FB.detectPairs(many, plots, function() return true end, 0)
end
local dtDetect = os.clock() - t0
check("5. Spatial hash 60 маршей × 50 тиков быстрый (<0.2с)", dtDetect < 0.2, string.format("%.4fs", dtDetect))

print(string.format("\nИТОГ strategy650_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("strategy650_sim failed: " .. failCount)
end
