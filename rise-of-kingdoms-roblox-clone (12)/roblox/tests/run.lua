--[[
	Проверки ядра Blockdoms без Roblox. Запуск из папки roblox/:
	    lua5.4 tests/run.lua
	Загружает модули из src/Shared, превращает Luau-присваивания (+=, -=) в обычные
	и подменяет script/require/Random/Color3/task. Печатает метрики боя для подбора баланса.
]]
local SHARED = "src/Shared/"
local failed = 0
local passed = 0

local function check(name, cond, detail)
	if cond then
		passed = passed + 1
		print("  ок   " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	else
		failed = failed + 1
		print("  FAIL " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	end
end

local function readFile(path)
	local f = assert(io.open(path, "r"), "нет файла " .. path)
	local s = f:read("a")
	f:close()
	return s
end

-- Луау -> Lua: строки вида `a.b[k] += x` превращаются в `a.b[k] = a.b[k] + (x)`
local function toLua(src)
	return (src:gsub("([%w_%.%[%]\"']+)%s*([%+%-%*/])=%s*([^\n]-)%s*\n", function(lhs, op, rhs)
		return lhs .. " = " .. lhs .. " " .. op .. " (" .. rhs .. ")\n"
	end))
end

local cache = {}
local loadModule

local function dirProxy(dir)
	local function child(name)
		return { __path = dir .. name .. ".luau" }
	end
	return setmetatable({}, {
		__index = function(_, k)
			if k == "WaitForChild" then
				return function(_, name)
					return child(name)
				end
			end
			return child(k)
		end,
	})
end

loadModule = function(path)
	if cache[path] then
		return cache[path].value
	end
	local dir = path:match("^(.*/)")
	local env = setmetatable({}, { __index = _G })
	env.script = { Parent = dirProxy(dir) }
	env.require = function(obj)
		if type(obj) == "table" and obj.__path then
			return loadModule(obj.__path)
		end
		error("require: неизвестный модуль")
	end
	env.Random = {
		new = function()
			return {
				NextNumber = function()
					return math.random()
				end,
				NextInteger = function(_, a, b)
					return math.random(a, b)
				end,
			}
		end,
	}
	env.Color3 = { fromRGB = function(r, g, b) return { r, g, b } end }
	env.task = { wait = function() return 0 end, spawn = function(f) f() end, delay = function() end }
	local chunk, err = load(toLua(readFile(path)), "@" .. path, "t", env)
	assert(chunk, err)
	cache[path] = { value = true }
	local ret = chunk()
	cache[path].value = ret
	return ret
end

local Config = loadModule(SHARED .. "Config.luau")
local Util = loadModule(SHARED .. "Util.luau")
local Battle = loadModule(SHARED .. "Battle.luau")
local City = loadModule(SHARED .. "City.luau")
local MapData = loadModule(SHARED .. "MapData.luau")

local function army(inf, arc, cav, siege)
	return { inf = inf or 0, arc = arc or 0, cav = cav or 0, siege = siege or 0 }
end
local function part(t, mulAtk)
	return { troops = t, mulAtk = mulAtk or 1, mulTaken = 1, wallMul = 1 }
end
local function countOf(t)
	return Battle.count(t)
end

-- Прогоняет бой до конца. Возвращает время, остаток сторон и стену.
local function simulate(A, B, wall, limit, extra)
	local o = { wall = wall or 0, tower = extra and extra.tower or 0 }
	local t, dt = 0, 0.25
	while t < limit do
		if Battle.count(Battle.comp(A)) <= 0.5 or Battle.count(Battle.comp(B)) <= 0.5 then
			break
		end
		local r = Battle.step(A, B, dt, o)
		o.wall = r.wall
		t = t + dt
	end
	return t, Battle.count(Battle.comp(A)), Battle.count(Battle.comp(B)), o.wall
end

print("== Утилиты")
check("fmt 1234", Util.fmt(1234) == "1234", Util.fmt(1234))
check("fmt 15000", Util.fmt(15000) == "15K", Util.fmt(15000))
check("fmt 2300000", Util.fmt(2300000) == "2.3M", Util.fmt(2300000))
check("time 75 с", Util.time(75) == "1:15", Util.time(75))

print("== Конфигурация")
local okCost = true
for _, t in ipairs(Config.BuildOrder) do
	for lv = 1, 9 do
		if Config.buildTime(t, lv + 1) < Config.buildTime(t, lv) then
			okCost = false
		end
	end
end
check("время стройки растёт с уровнем", okCost)
check("склад растёт с ратушей", Config.resCap(5) > Config.resCap(4))
check("слотов походов не больше 5", Config.slotsFor(20) <= 5)
check("бонус альянса ограничен 16%", Config.allyBonus(9) == 0.16, tostring(Config.allyBonus(9)))

print("== Бой")
do
	local A, B = { part(army(100)) }, { part(army(100)) }
	local t, ra, rb = simulate(A, B, 0, 600)
	check("зеркальный бой: обе стороны гибнут одновременно", math.abs(ra - rb) <= 2, string.format("%.1f/%.1f за %.0fс", ra, rb, t))
end
do
	local A, B = { part(army(200)) }, { part(army(100)) }
	local _, ra, rb = simulate(A, B, 0, 600)
	local expect = math.sqrt(200 * 200 - 100 * 100) -- закон квадратов Ланчестера
	check("перевес 2:1 побеждает", rb <= 0.5 and ra > 0)
	check("остаток близок к закону Ланчестера", math.abs(ra - expect) < expect * 0.25, string.format("%.0f ожидалось ~%.0f", ra, expect))
end
do
	local A, B = { part(army(100)) }, { part(army(0, 0, 100)) }
	local _, ra, rb = simulate(A, B, 0, 600)
	check("пехота сильнее кавалерии (контрпика)", ra > 0 and rb <= 0.5, string.format("пех %.0f кав %.0f", ra, rb))
end
do
	local A, B = { part(army(40, 0, 60)) }, { part(army(0, 100)) }
	local _, ra, rb = simulate(A, B, 0, 600)
	check("кавалерия сильнее лучников", rb <= 0.5 and ra > 0, string.format("кав %.0f луч %.0f", ra, rb))
end
do
	-- Лагерь варваров ур. 1 против отряда из 275 пехотинцев: ориентир 20–40 секунд, потери до 15%
	local camp = { troops = army(Config.campTroops(1) * 0.5, Config.campTroops(1) * 0.3, Config.campTroops(1) * 0.2), mulAtk = 1, mulTaken = 1, wallMul = 1 }
	local t, ra, rb, w = simulate({ part(army(275)) }, { camp }, Config.campWall(1), 300)
	local loss = 1 - ra / 275
	check("лагерь ур. 1 падает", rb <= 0.5 and w <= 0.5, string.format("%.0fс, потери %.0f%%", t, loss * 100))
	check("лагерь: длительность 15–45 с", t >= 15 and t <= 45, string.format("%.0f с", t))
	check("лагерь: потери до 15%", loss <= 0.15, string.format("%.0f%%", loss * 100))
end
do
	-- Цитадель ур. 1, один игрок (3 похода по 275): ориентир 60–120 секунд, потери 25–45%
	local fortTroops = Config.fortTroops(1, 1)
	local fort = { troops = army(fortTroops * 0.35, fortTroops * 0.25, fortTroops * 0.2, fortTroops * 0.2), mulAtk = 1, mulTaken = 1, wallMul = 1 }
	local A = {}
	for i = 1, 3 do
		A[i] = part(army(110, 82, 41, 41))
	end
	local t, ra, rb, w = simulate(A, { fort }, Config.fortWall(1, 1), Config.Limit.fort, { tower = Config.fortTower(1) })
	local total = 3 * 275
	local loss = 1 - ra / total
	check("цитадель ур. 1 берётся тремя походами", rb <= 0.5 and w <= 0.5, string.format("%.0fс, потери %.0f%%", t, loss * 100))
	check("цитадель: длительность 60–120 с", t >= 60 and t <= 120, string.format("%.0f с", t))
	check("цитадель: потери 25–45%", loss >= 0.25 and loss <= 0.45, string.format("%.0f%%", loss * 100))
end
do
	-- Слабый налёт (60) против 100 защитников: отбивается до лимита
	local t1, ra1, rb1 = simulate({ part(army(24, 18, 10, 8)) }, { part(army(100)) }, 0, Config.Limit.raid)
	check("слабый налёт отбит до лимита", ra1 <= 0.5 and rb1 > 0.5 and t1 < Config.Limit.raid, string.format("%.0f с, налётчики %.0f защита %.0f", t1, ra1, rb1))
	-- Сильный налёт (180) прорывает оборону из 100 защитников до лимита
	local t2, ra2, rb2 = simulate({ part(army(90, 40, 30, 20)) }, { part(army(100)) }, 0, Config.Limit.raid)
	check("сильный налёт прорывает оборону до лимита", rb2 <= 0.5 and ra2 > 0.5 and t2 < Config.Limit.raid, string.format("%.0f с, налётчики %.0f защита %.0f", t2, ra2, rb2))
end
do
	-- Стена поглощает урон: при прочной стене защитники живут дольше
	local A1, B1 = { part(army(200)) }, { part(army(200)) }
	local _, _, rbNoWall = simulate(A1, B1, 0, 600)
	local A2, B2 = { part(army(200)) }, { part(army(200)) }
	local _, _, rbWall = simulate(A2, B2, 4000, 600)
	check("стена защищает: без стены защитники гибнут быстрее", rbNoWall < rbWall, string.format("без стены %.0f, со стеной %.0f", rbNoWall, rbWall))
end
do
	-- Сумма потерь по участникам совпадает с изменением численности
	local A, B = { part(army(120, 60)) }, { part(army(90, 30, 20)) }
	local before = countOf(A[1].troops) + countOf(B[1].troops)
	local r = Battle.step(A, B, 1, { wall = 0 })
	local after = countOf(A[1].troops) + countOf(B[1].troops)
	local killed = r.killsA[1] + r.killsB[1]
	check("учёт потерь совпадает", math.abs((before - after) - killed) < 1e-6, string.format("%.2f == %.2f", before - after, killed))
end

do
	-- Стена без защитников: атакующие разрушают её и не теряют бойцов
	local A = { part(army(100)) }
	local B = { part(army(0)) }
	local r = Battle.step(A, B, 1, { wall = 500 })
	check("стена без гарнизона разрушается", r.wall < 500 and r.wallDmg > 0, string.format("стена %.0f -> %.0f", 500, r.wall))
	check("атакующие не теряют бойцов у пустой стены", countOf(A[1].troops) == 100)
end

do
	-- Башня бьёт атакующих, даже когда осталась только стена
	local A = { part(army(100)) }
	local B = { part(army(0)) }
	local before = countOf(A[1].troops)
	Battle.step(A, B, 5, { wall = 0, tower = 500 })
	check("башня обстреливает атакующих у пустой стены", countOf(A[1].troops) < before, string.format("%.1f -> %.1f", before, countOf(A[1].troops)))
	-- Башня масштабируется тем же K, что и остальной бой: 20 урона/с не должны убивать отряд за секунду
	local A2 = { part(army(100)) }
	local B2 = { part(army(0)) }
	Battle.step(A2, B2, 1, { wall = 0, tower = 20 })
	check("башня умеренная (K учтён)", countOf(A2[1].troops) > 95, string.format("%.2f", countOf(A2[1].troops)))
end

print("== Город")
do
	local function newCity()
		return {
			res = { food = 2000, wood = 2000, stone = 2000, gold = 2000 },
			blds = { { t = "hall", s = 13, lv = 1, to = 1, left = 0, q = {} } },
			home = army(0), wounded = army(0), stats = { dead = 0 }, hallHp = Config.hallHp(1), wallHp = 0,
			cmds = {}, vip = false,
		}
	end
	local p = newCity()
	local b, why = City.build(p, "barracks")
	check("казарма строится", b ~= nil, tostring(why))
	local ev = {}
	for _ = 1, 40 do
		for _, e in ipairs(City.tick(p, 0.25)) do
			table.insert(ev, e)
		end
	end
	local built = false
	for _, e in ipairs(ev) do
		if e.k == "built" and e.t == "barracks" then
			built = true
		end
	end
	check("казарма достраивается за время стройки", built and City.lv(p, "barracks") == 1)
	local _, why2 = City.train(p, "barracks", "inf", 20)
	check("обучение 20 пехотинцев", why2 == nil, tostring(why2))
	local trained = 0
	for _ = 1, 200 do
		for _, e in ipairs(City.tick(p, 0.25)) do
			if e.k == "trained" then
				trained = trained + e.n
			end
		end
	end
	check("бойцы появляются в городе", trained == 20 and p.home.inf == 20, tostring(p.home.inf))
	local _, why3 = City.train(p, "barracks", "cav", 5)
	check("нельзя обучать чужих бойцов", why3 ~= nil)
	local hpBefore = p.hallHp
	City.upgrade(p, "hall")
	for _ = 1, 400 do
		City.tick(p, 0.25)
	end
	check("ратуша ур. 2 увеличивает прочность", p.hallHp > hpBefore and City.lv(p, "hall") == 2, string.format("%d -> %d", hpBefore, p.hallHp))
	local food0 = p.res.food
	local _, why4 = City.build(p, "farm")
	check("ферма строится", why4 == nil, tostring(why4))
	for _ = 1, 200 do
		City.tick(p, 0.25)
	end
	local gained = p.res.food - food0
	check("ферма производит еду", gained > 0, string.format("+%.0f еды", gained))
	local p2 = newCity()
	p2.res.wood = 0
	local _, why5 = City.build(p2, "lumber")
	check("без ресурсов стройка отклоняется", why5 == "Не хватает ресурсов", tostring(why5))
end

print("== Карта: объединение клеток")
do
	local map = MapData.generate(7919, 112, 8, 8)
	local rects = MapData.planRects(map)
	local cover, overlap = 0, false
	local seen = {}
	for _, r in ipairs(rects) do
		for y = r.j, r.j + r.h - 1 do
			for x = r.i, r.i + r.w - 1 do
				local k = (y - 1) * map.n + x
				if seen[k] then overlap = true end
				seen[k] = true
				cover = cover + 1
				if map.tiles[k] ~= r.t or map.h[k] ~= r.hh then overlap = true end
			end
		end
	end
	check("прямоугольники покрывают карту без пересечений", cover == 112 * 112 and not overlap, tostring(cover))
	-- считаем серии по строкам (как раньше) для сравнения
	local runs = 0
	for j = 1, map.n do
		local i = 1
		while i <= map.n do
			local k = (j - 1) * map.n + i
			local w = 1
			while i + w <= map.n and map.tiles[k + w] == map.tiles[k] and map.h[k + w] == map.h[k] do w = w + 1 end
			runs = runs + 1
			i = i + w
		end
	end
	check("заливок стало меньше, чем строк-серий", #rects < runs, string.format("%d прямоугольников вместо %d серий", #rects, runs))
end

print("== Бюджет деталей графики (PartBudget)")
do
	local PB = loadModule(SHARED .. "PartBudget.luau")
	local L = PB.newLedger(100, 30)
	local city = {}
	PB.reserve(L, city, 40)
	check("деталь учитывается у владельца", L.total == 40 and city.parts == 40)
	PB.release(L, city)
	check("освобождение возвращает бюджет", L.total == 0 and city.parts == 0)
	local obj = {}
	for _ = 1, 50 do
		PB.reserve(L, obj, 40)
		PB.release(L, obj)
	end
	check("50 пересборок не накапливают детали", L.total == 0, tostring(L.total))
	-- улучшение здания: сначала 40, затем пересборка с 55 деталями — счётчик отражает текущий состав
	local b = {}
	PB.reserve(L, b, 40)
	PB.release(L, b)
	PB.reserve(L, b, 55)
	check("улучшение заменяет детали, а не добавляет", L.total == 55 and b.parts == 55, tostring(L.total))
	PB.release(L, b)
	-- восемь городов по 260 деталей пересобираются 20 раз подряд
	local L8 = PB.newLedger(11000, 260)
	local cities = {}
	for k = 1, 8 do
		cities[k] = {}
	end
	for _ = 1, 20 do
		for k = 1, 8 do
			PB.release(L8, cities[k])
			PB.reserve(L8, cities[k], 260)
		end
	end
	check("восемь городов: бюджет стабилен после 20 пересборок", L8.total == 2080 and not L8.over, tostring(L8.total))
	-- предел на один объект
	local a = {}
	PB.reserve(L, a, 30)
	check("декор блокируется на пределе объекта", not PB.canDecor(L, a))
	check("декор разрешён соседнему объекту", PB.canDecor(L, {}))
	-- общий предел мира
	local L2 = PB.newLedger(100, 1000)
	local parts = {}
	for k = 1, 4 do
		parts[k] = {}
		PB.reserve(L2, parts[k], 30) -- 120 > 100: мир перегружен
	end
	check("при исчерпании мира декор запрещён", not PB.canDecor(L2, {}) and L2.total >= L2.cap)
	check("флаг перегрузки поднят", L2.over == true)
	PB.release(L2, parts[1])
	check("после освобождения декор снова разрешён", PB.canDecor(L2, {}) and L2.over == false)
end

print("== PartBudget 6.1: допуск деталей с жёсткими пределами")
do
	local PB = loadModule(SHARED .. "PartBudget.luau")
	local L = PB.newLedger(1000, 100, { decorShare = 0.8, fxCap = 5 })
	local o = {}
	local core, decor = 0, 0
	for _ = 1, 300 do
		if PB.admit(L, o, "decor") then
			decor = decor + 1
		end
	end
	for _ = 1, 300 do
		if PB.admit(L, o, "core") then
			core = core + 1
		end
	end
	check("декор останавливается на 80% предела объекта", decor == 80, tostring(decor))
	check("силуэт добирает до жёсткого предела объекта", o.parts == 100 and core == 20, tostring(o.parts))
	check("предел объекта не превышен никаким способом", not PB.admit(L, o, "core") and o.parts == 100)
	check("отказы учтены", L.refusedDecor > 0 and L.refusedCore > 0)
	-- мир: 30 объектов по 100 — жёсткий предел 1000
	local owners = {}
	for k = 1, 30 do
		owners[k] = {}
		for _ = 1, 100 do
			PB.admit(L, owners[k], "core")
		end
	end
	check("предел мира не превышен", L.total <= 1000, tostring(L.total))
	local ok, sum = PB.audit(L)
	check("сверка владельцев совпадает с общим счётом", ok and sum == L.total)
	-- 20 пересборок одного объекта не дают утечек
	local Lr = PB.newLedger(1000, 100, { decorShare = 0.8 })
	local city = {}
	for _ = 1, 20 do
		PB.release(Lr, city)
		for _ = 1, 60 do
			PB.admit(Lr, city, "core")
		end
		for _ = 1, 40 do
			PB.admit(Lr, city, "decor")
		end
	end
	local okr, _, nOwners = PB.audit(Lr)
	check("20 пересборок: счёт равен составу одной сборки", Lr.total == city.parts and Lr.total <= 100 and okr and nOwners == 1, tostring(Lr.total))
	PB.release(Lr, city)
	local ok0, _, n0 = PB.audit(Lr)
	check("после удаления объекта нет записей учёта", Lr.total == 0 and ok0 and n0 == 0)
	-- резерв минимальных силуэтов: первый крупный объект не забирает весь бюджет
	local Lf = PB.newLedger(200, 1000, { decorShare = 0.8, floor = 10 })
	PB.setExpected(Lf, 10)
	local big = {}
	for _ = 1, 1000 do
		PB.admit(Lf, big, "core")
	end
	local others = 0
	for k = 1, 9 do
		local small = {}
		for _ = 1, 10 do
			if PB.admit(Lf, small, "core") then
				others = others + 1
			end
		end
	end
	check("резерв силуэтов: остальные 9 объектов получили свой минимум", others == 90, tostring(others))
	check("резерв силуэтов: предел мира соблюдён", Lf.total <= 200, tostring(Lf.total))
	-- временные эффекты
	local n = 0
	for _ = 1, 20 do
		if PB.fxAcquire(L) then
			n = n + 1
		end
	end
	check("временных эффектов не больше лимита", n == 5 and L.refusedFx == 15)
	for _ = 1, 20 do
		PB.fxRelease(L)
	end
	check("освобождение эффектов не уходит в минус", L.fx == 0)
	-- бюджет опорных Anchor-деталей и перенастройка configure
	local La = PB.newLedger(500, 50, { anchorCap = 3 })
	local a1, a2, a3, a4 = {}, {}, {}, {}
	check("три Anchor допускаются, четвёртый отклоняется",
		PB.anchorAcquire(La, a1) and PB.anchorAcquire(La, a2) and PB.anchorAcquire(La, a3) and not PB.anchorAcquire(La, a4))
	local okA, _, _, aSum = PB.audit(La)
	check("audit сверяет Anchor-владельцев", okA and aSum == 3 and La.refusedAnchors == 1)
	PB.anchorRelease(La, a2)
	check("освобождение Anchor возвращает слот", PB.anchorAcquire(La, a4) and La.anchors == 3)
	PB.configure(La, 300, 40, { decorShare = 0.0, anchorCap = 10, fxCap = 20 })
	check("configure обновляет лимиты (включая decorShare = 0)", La.cap == 300 and La.perCap == 40 and not PB.canDecor(La, a1))
end

print("== Крепости на проходимой земле (snapPassable)")
do
	math.randomseed(7)
	local bad, tried = 0, 0
	for seed = 1, 5 do
		local map = MapData.generate(seed * 4001, 112, 8, 8)
		for _ = 1, 150 do
			local x = (math.random() - 0.5) * 112 * 8 * 0.8
			local z = (math.random() - 0.5) * 112 * 8 * 0.8
			local sx, sz = MapData.snapPassable(map, x, z, 1)
			tried = tried + 1
			if not sx then
				bad = bad + 1
			else
				local i, j = MapData.worldToCell(map, sx, sz)
				for dj = -1, 1 do
					for di = -1, 1 do
						if not MapData.passable(map, i + di, j + dj) then
							bad = bad + 1
						end
					end
				end
			end
		end
	end
	check("привязка крепостей к суше с запасом в клетку (750 точек)", bad == 0, string.format("%d из %d", bad, tried))
end

print("== Карта")
do
	local okAll, detail = true, ""
	for seed = 1, 6 do
		local map = MapData.generate(seed * 7919, 112, 8, 8)
		local land = #MapData.cellsOf(map, MapData.GRASS) + #MapData.cellsOf(map, MapData.FOREST)
		local ratio = land / (112 * 112)
		if ratio < 0.3 then
			okAll = false
			detail = "мало суши " .. string.format("%.2f", ratio)
		end
		local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
		for k, city in ipairs(map.cities) do
			local x, z = MapData.cellToWorld(map, city.i, city.j)
			local p = MapData.path(map, cx, cz, x, z)
			if not p or #p < 2 then
				okAll = false
				detail = string.format("семя %d город %d недостижим", seed, k)
			end
		end
	end
	check("все города достижимы из центра (6 карт)", okAll, detail)
end
do
	local map = MapData.generate(12345, 112, 8, 8)
	local a = map.cities[1]
	local b = map.cities[5]
	local ax, az = MapData.cellToWorld(map, a.i, a.j)
	local bx, bz = MapData.cellToWorld(map, b.i, b.j)
	local p = MapData.path(map, ax, az, bx, bz)
	check("путь между городами начинается и заканчивается точно", p ~= nil and p[1].x == ax and p[#p].x == bx)
	local rng = { NextNumber = function() return math.random() end }
	local x, z = MapData.randomSpot(map, rng, 60, 200, nil)
	check("случайная точка на суше", x ~= nil and MapData.passable(map, MapData.worldToCell(map, x, z)))

	-- 6.3.4: полное покрытие карты прямоугольниками planRects, типы клеток и высоты
	local rects = MapData.planRects(map)
	local seen = {}
	local dup, oob, mismatch, badH = 0, 0, 0, 0
	for _, r in ipairs(rects) do
		if r.w <= 0 or r.h <= 0 or r.w * map.tile > 2048 or r.h * map.tile > 2048 then
			oob = oob + 1
		end
		if r.t < MapData.WATER or r.t > MapData.ROAD then
			mismatch = mismatch + 1
		end
		if r.t == MapData.ROCK and (type(r.hh) ~= "number" or r.hh < 6 or r.hh > 17) then
			badH = badH + 1
		elseif r.t ~= MapData.ROCK and r.hh ~= 0 then
			badH = badH + 1
		end
		for y = r.j, r.j + r.h - 1 do
			for x2 = r.i, r.i + r.w - 1 do
				if x2 < 1 or y < 1 or x2 > map.n or y > map.n then
					oob = oob + 1
				else
					local k = (y - 1) * map.n + x2
					if seen[k] then
						dup = dup + 1
					end
					if map.tiles[k] ~= r.t or map.h[k] ~= r.hh then
						mismatch = mismatch + 1
					end
					seen[k] = true
				end
			end
		end
	end
	local missing = 0
	for k = 1, map.n * map.n do
		if not seen[k] then
			missing = missing + 1
		end
	end
	check("planRects полностью покрывает карту без пропусков и дублей",
		missing == 0 and dup == 0 and oob == 0 and mismatch == 0,
		string.format("rects=%d missing=%d dup=%d oob=%d mismatch=%d", #rects, missing, dup, oob, mismatch))
	check("высоты и типы всех клеток корректны", badH == 0, tostring(badH))
	check("центр и все города стоят на проходимой ровной земле",
		MapData.passable(map, map.center.i, map.center.j)
			and (function()
				for _, c in ipairs(map.cities) do
					if not MapData.passable(map, c.i, c.j) then return false end
				end
				return true
			end)())
end

print(string.format("\nИтого: %d ок, %d ошибок", passed, failed))
if failed > 0 then
	os.exit(1)
end
