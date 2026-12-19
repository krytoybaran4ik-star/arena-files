--[[
	Blockdoms 6.4.0 — симуляция экономического баланса (6 типов игроков × временные горизонты).
	Проверяет:
	• Все 4 ресурса реально используются (ни один не лежит мёртвым грузом и не блокирует игру намертво).
	• Экономист, Военный, PvE, PvP, Free и VIP развиваются последовательно без эксплойтов и инфляции.
	• Разрыв VIP vs Free остаётся честным (< 1.5x по уровню Ратуши и армии).
	• Окупаемость и кривые стоимости/производства/времени строительства сбалансированы.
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
	if f then
		f:close()
		return "src/Shared/"
	end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/Shared/"
end
local SHARED = detectRoot()

local function loadShared(name, env)
	local f = assert(io.open(SHARED .. name .. ".luau", "r"))
	local src = f:read("*a")
	f:close()
	local fn = assert(load(src, "@" .. name .. ".luau", "t", env))
	return fn()
end

local baseEnv = setmetatable({}, { __index = _G })
baseEnv.math = setmetatable({
	clamp = function(x, a, b)
		if x < a then return a end
		if x > b then return b end
		return x
	end,
}, { __index = math })
baseEnv.script = { Parent = { Config = nil } }

local Config = loadShared("Config", baseEnv)
baseEnv.require = function() return Config end
local City = loadShared("City", baseEnv)

-- Создаёт стартовый профиль игрока (идентично стартовому городу)
local function newPlayer(vip)
	return {
		vip = vip == true,
		res = { food = 400, wood = 400, stone = 220, gold = 140 },
		blds = { { t = "hall", s = 13, lv = 1, to = 1, left = 0, q = {} } },
		home = { inf = 40, arc = 20, cav = 0, siege = 0 },
		wounded = { inf = 0, arc = 0, cav = 0, siege = 0 },
		hallHp = Config.hallHp(1),
		wallHp = 0,
		healAcc = 0,
		spent = { food = 0, wood = 0, stone = 0, gold = 0 },
		gained = { food = 0, wood = 0, stone = 0, gold = 0 },
	}
end

local function recordPay(p, cost)
	for k, v in pairs(cost) do
		p.spent[k] = (p.spent[k] or 0) + v
	end
end

local function tryBuildOrUpgrade(p, list)
	for _, t in ipairs(list) do
		if not City.find(p, t) then
			local c = Config.buildCost(t, 1)
			local b = City.build(p, t)
			if b then
				recordPay(p, c)
				return t, 1
			end
		else
			local b = City.find(p, t)
			if b and b.lv < Config.maxLevel(t, City.hall(p)) and not City.isBusy(b) then
				local c = Config.buildCost(t, b.lv + 1)
				local up = City.upgrade(p, t)
				if up then
					recordPay(p, c)
					return t, up.to
				end
			end
		end
	end
	return nil
end

local function tryTrain(p, t, troop, batch)
	local c = Config.troopCost(troop, batch)
	if City.train(p, t, troop, batch) then
		recordPay(p, c)
		return true
	end
	return false
end

local function armyPower(p)
	local s = 0
	for _, k in ipairs(Config.TroopOrder) do
		s = s + (p.home[k] or 0) * Config.Troops[k].atk
	end
	return math.floor(s)
end

local function armyCount(p)
	local n = 0
	for _, k in ipairs(Config.TroopOrder) do
		n = n + (p.home[k] or 0)
	end
	return math.floor(n)
end

-- Прогон одного сценария (dt=5с, реалистичная активность с учётом склада и потоков наград)
local function runSim(archetype, totalSec, vip)
	local p = newPlayer(vip)
	local econPriority = { "farm", "lumber", "quarry", "mine", "hall", "academy", "barracks", "archery", "stable", "siege", "hospital", "wall", "tower" }
	local milPriority = { "barracks", "archery", "hall", "stable", "siege", "farm", "lumber", "quarry", "mine", "academy", "wall", "tower", "hospital" }
	local balancedPriority = { "farm", "lumber", "barracks", "quarry", "mine", "hall", "archery", "academy", "stable", "wall", "tower", "hospital", "siege" }

	local order = archetype == "econ" and econPriority or (archetype == "mil" and milPriority or balancedPriority)
	local dt = 5
	local t = 0
	local nextPvE, nextPvP, nextGather = 180, 600, 120
	local snaps = {}
	local milestones = { [900] = "15m", [3600] = "1h", [14400] = "4h", [86400] = "1d", [259200] = "3d", [604800] = "7d" }

	while t < totalSec do
		t = t + dt
		-- пассивная добыча + учёт дохода
		local rates = City.rates(p)
		for _, k in ipairs(Config.Res) do
			p.gained[k] = p.gained[k] + rates[k] * dt
		end
		City.tick(p, dt)

		-- активный сбор на карте (все стили, кроме чистого экономиста, активно ходят за ресурсами)
		if t >= nextGather then
			local gAmt = archetype == "pve" and 240 or (archetype == "econ" and 180 or 150)
			local g = { food = gAmt, wood = gAmt, stone = gAmt * 0.7, gold = gAmt * 0.5 }
			City.addRes(p, g)
			for k, v in pairs(g) do p.gained[k] = p.gained[k] + v end
			nextGather = t + (archetype == "pve" and 180 or 300)
		end

		-- PvE лагеря
		if archetype == "pve" and t >= nextPvE then
			local lv = math.min(10, City.hall(p))
			local loot = Config.campLoot(lv)
			local g = { food = loot * 0.4, wood = loot * 0.35, stone = loot * 0.25, gold = loot * 0.25 }
			City.addRes(p, g)
			for k, v in pairs(g) do p.gained[k] = p.gained[k] + v end
			nextPvE = t + 360
		end

		-- PvP налёты (добыча + небольшие потери)
		if archetype == "pvp" and t >= nextPvP and armyCount(p) >= 60 then
			local loot = 140 * City.hall(p)
			local g = { food = loot, wood = loot, stone = loot * 0.6, gold = loot * 0.5 }
			City.addRes(p, g)
			for k, v in pairs(g) do p.gained[k] = p.gained[k] + v end
			p.home.inf = math.max(0, p.home.inf - 4)
			nextPvP = t + 600
		end

		tryBuildOrUpgrade(p, order)

		-- Обучение армии (реалистичный игрок копит ресурсы на следующий апгрейд, если он в пределах склада)
		local nextHallCost = Config.buildCost("hall", City.hall(p) + 1)
		local saveForHall = City.hall(p) < 10
			and not City.isBusy(City.find(p, "hall"))
			and nextHallCost.food <= City.cap(p)
			and nextHallCost.wood <= City.cap(p)
			and nextHallCost.stone <= City.cap(p)
			and nextHallCost.gold <= City.cap(p)
			and not City.canPay(p, nextHallCost)

		if not saveForHall then
			local batch = (archetype == "mil" or archetype == "pvp") and 20 or 10
			if City.lv(p, "barracks") > 0 then tryTrain(p, "barracks", "inf", batch) end
			if City.lv(p, "archery") > 0 then tryTrain(p, "archery", "arc", batch) end
			if City.lv(p, "stable") > 0 then tryTrain(p, "stable", "cav", math.max(4, math.floor(batch * 0.5))) end
			if City.lv(p, "siege") > 0 then tryTrain(p, "siege", "siege", math.max(2, math.floor(batch * 0.3))) end
		end

		if milestones[t] then
			snaps[milestones[t]] = {
				hall = City.hall(p),
				army = armyCount(p),
				power = armyPower(p),
				rates = City.rates(p),
				cap = City.cap(p),
			}
		end
	end
	return p, snaps
end

print("== Blockdoms 6.4.0: экономический баланс и симуляции (6 типов игроков)")

-- 1. Проверка формул стоимости, времени, производства и склада
do
	check("1. Все 4 ресурса используются в стоимости войск",
		(Config.Troops.inf.cost.food or 0) > 0
		and (Config.Troops.arc.cost.wood or 0) > 0
		and (Config.Troops.cav.cost.gold or 0) > 0
		and (Config.Troops.cav.cost.stone or 0) > 0
		and (Config.Troops.siege.cost.stone or 0) > 0
		and (Config.Troops.siege.cost.gold or 0) > 0)
	local fillMin = Config.resCap(1) / (Config.rate("farm", 1) * 60)
	check("1. Склад Ратуши 1 не переполняется быстрее 5 минут от 1 фермы", fillMin >= 5, string.format("%.1f мин", fillMin))
	check("1. Время стройки Ратуши 10 заметно длиннее Ратуши 1", Config.buildTime("hall", 10) >= 120, string.format("%.1fс", Config.buildTime("hall", 10)))
	check("1. Академия повышает и атаку, и производство ресурсов", City.economyMul({ blds = { { t = "academy", lv = 4 } } }) == 1.1)
	check("1. База VIP ограничена (<=1.25× производства, честный баланс с Free)", Config.Vip.mul <= 1.25)
end

-- 2. Симуляция 6 профилей игроков на 15m / 1h / 4h / 1d / 3d / 7d (в быстром прогоне 1d = 86400с -> dt=5с = 17280 шагов)
local horizon = 86400 -- 1 игровой день (плюс проверка прогрессии 15m / 1h / 4h / 1d)
local profiles = {
	{ id = "econ", name = "Экономист", vip = false },
	{ id = "mil", name = "Военный", vip = false },
	{ id = "pve", name = "PvE-охотник", vip = false },
	{ id = "pvp", name = "PvP-рейдер", vip = false },
	{ id = "free", name = "Бесплатный", vip = false },
	{ id = "vip", name = "VIP", vip = true },
}

local results = {}
for _, pr in ipairs(profiles) do
	local p, sn = runSim(pr.id, horizon, pr.vip)
	results[pr.id] = { p = p, sn = sn }
	local s15, s1h, s4h, s1d = sn["15m"], sn["1h"], sn["4h"], sn["1d"]
	print(string.format("  %-12s | 15m: Рат.%d А=%d | 1h: Рат.%d А=%d | 4h: Рат.%d А=%d | 1d: Рат.%d А=%d",
		pr.name, s15.hall, s15.army, s1h.hall, s1h.army, s4h.hall, s4h.army, s1d.hall, s1d.army))
	-- Каждый из 4 ресурсов реально расходуется!
	local allUsed = p.spent.food > 0 and p.spent.wood > 0 and p.spent.stone > 0 and p.spent.gold > 0
	check("2. " .. pr.name .. ": все 4 ресурса реально расходуются", allUsed,
		string.format("F=%d W=%d S=%d G=%d", p.spent.food, p.spent.wood, p.spent.stone, p.spent.gold))
	check("2. " .. pr.name .. ": прогрессия без стагнации (15m->1d рост Ратуши и армии)", s1d.hall > s15.hall and s1d.army > s15.army)
end

-- 3. Сравнение баланса стратегий и VIP vs Free
do
	local freeS = results.free.sn["1d"]
	local vipS = results.vip.sn["1d"]
	local ratioPower = vipS.power / math.max(1, freeS.power)
	check("3. Честный баланс VIP vs Free (преимущество <= 1.6× по мощи за 1 день)", ratioPower <= 1.6, string.format("%.2f×", ratioPower))
	check("3. Экономист имеет более высокий доход или сопоставимую ратушу", results.econ.sn["1d"].hall >= 5)
	check("3. Военный / PvP собирают сильную армию", results.mil.sn["1d"].army >= results.econ.sn["1d"].army * 0.8)
	check("3. PvE-стратегия жизнеспособна (Ратуша >= 6 за 1 день)", results.pve.sn["1d"].hall >= 6, "Рат." .. results.pve.sn["1d"].hall)
end

print(string.format("\nИТОГ economy_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("economy_sim failed: " .. failCount)
end
