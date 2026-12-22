--[[
	Blockdoms — правила города (ReplicatedStorage/Shared/City). Чистые функции над данными игрока.
	Время стройки и обучения хранится как «осталось секунд», поэтому не зависит от часов сервера.
]]
local City = {}
local Config = require(script.Parent.Config)

local RES = Config.Res
local TYPES = Config.TroopOrder

function City.find(p, t)
	for _, b in ipairs(p.blds) do
		if b.t == t then
			return b
		end
	end
	return nil
end

-- Построенный уровень здания (0, если не построено или строится впервые)
function City.lv(p, t)
	local b = City.find(p, t)
	return b and b.lv or 0
end

function City.hall(p)
	return math.max(1, City.lv(p, "hall"))
end

function City.isBusy(b)
	return (b.left or 0) > 0
end

function City.busyCount(p)
	local n = 0
	for _, b in ipairs(p.blds) do
		if City.isBusy(b) then
			n = n + 1
		end
	end
	return n
end

function City.builders(p)
	return Config.Builders.base + (p.vip and Config.Vip.builders or 0)
end

function City.slots(p)
	local n = Config.slotsFor(City.hall(p))
	if p.vip then
		n = n + Config.Vip.slots
	end
	return math.min(6, n)
end

function City.cap(p)
	local c = Config.resCap(City.hall(p))
	if p.vip then
		c = c * Config.Vip.storage
	end
	return math.floor(c)
end

function City.mul(p)
	return p.vip and Config.Vip.mul or 1
end

function City.gridUsed(p)
	local n = 0
	for _, b in ipairs(p.blds) do
		if type(b.s) == "number" then
			n = n + 1
		end
	end
	return n
end

function City.freeSlot(p)
	for s = 1, 25 do
		local used = false
		for _, b in ipairs(p.blds) do
			if b.s == s then
				used = true
				break
			end
		end
		if not used then
			return s
		end
	end
	return nil
end

function City.canPay(p, cost)
	for k, v in pairs(cost) do
		if (p.res[k] or 0) < v then
			return false
		end
	end
	return true
end

function City.pay(p, cost)
	for k, v in pairs(cost) do
		p.res[k] = p.res[k] - v
	end
end

function City.addRes(p, r)
	local cap = City.cap(p)
	for k, v in pairs(r) do
		p.res[k] = math.min(cap, (p.res[k] or 0) + v)
	end
end

-- Бонус академии к экономическому производству (1.00 — без академии, +2.5% за уровень)
function City.economyMul(p)
	return 1 + 0.025 * City.lv(p, "academy")
end

function City.rates(p)
	local out = {}
	for _, r in ipairs(RES) do
		out[r] = 0
	end
	local mul = City.mul(p) * City.economyMul(p)
	for _, b in ipairs(p.blds) do
		local d = Config.Buildings[b.t]
		if d.res and b.lv > 0 then
			out[d.res] = out[d.res] + Config.rate(b.t, b.lv) * mul
		end
	end
	return out
end

function City.wallLv(p)
	return City.lv(p, "wall")
end

function City.towerLv(p)
	return City.lv(p, "tower")
end

-- Бонус академии к урону (1.00 — без академии)
function City.academyMul(p)
	return 1 + 0.03 * City.lv(p, "academy")
end

function City.wallCount(p)
	local n = 0
	for _ in ipairs(p.blds) do
		n = n + 0
	end
	return n
end

function City.woundedCount(p)
	local n = 0
	for _, k in ipairs(TYPES) do
		n = n + (p.wounded[k] or 0)
	end
	return n
end

---------------------------------------------------------------- стройка

function City.buildWhy(p, t)
	local def = Config.Buildings[t]
	if not def then
		return "Неизвестное здание"
	end
	if City.find(p, t) then
		return "Это здание уже построено"
	end
	if City.hall(p) < def.req then
		return "Нужна Ратуша ур. " .. def.req
	end
	if not def.special and City.gridUsed(p) >= 25 then
		return "Нет свободных участков"
	end
	if City.busyCount(p) >= City.builders(p) then
		return "Все строители заняты"
	end
	if not City.canPay(p, Config.buildCost(t, 1)) then
		return "Не хватает ресурсов"
	end
	return nil
end

function City.build(p, t)
	local why = City.buildWhy(p, t)
	if why then
		return nil, why
	end
	local def = Config.Buildings[t]
	City.pay(p, Config.buildCost(t, 1))
	local slot = def.special and t or City.freeSlot(p)
	local b = { t = t, s = slot, lv = 0, to = 1, left = Config.buildTime(t, 1), q = {} }
	table.insert(p.blds, b)
	return b, nil
end

function City.upgradeWhy(p, t)
	local b = City.find(p, t)
	if not b then
		return "Сначала постройте здание"
	end
	if City.isBusy(b) then
		return "Уже строится"
	end
	if b.lv >= Config.maxLevel(t, City.hall(p)) then
		return "Достигнут максимальный уровень"
	end
	if City.busyCount(p) >= City.builders(p) then
		return "Все строители заняты"
	end
	if not City.canPay(p, Config.buildCost(t, b.lv + 1)) then
		return "Не хватает ресурсов"
	end
	return nil
end

function City.upgrade(p, t)
	local why = City.upgradeWhy(p, t)
	if why then
		return nil, why
	end
	local b = City.find(p, t)
	City.pay(p, Config.buildCost(t, b.lv + 1))
	b.to = b.lv + 1
	b.left = Config.buildTime(t, b.to)
	return b, nil
end

-- Завершение стройки: у ратуши растёт максимальная прочность
local function finish(p, b)
	local old = b.lv
	b.lv = b.to
	b.left = 0
	if b.t == "hall" then
		p.hallHp = p.hallHp + (Config.hallHp(b.lv) - Config.hallHp(math.max(1, old)))
	end
end

---------------------------------------------------------------- обучение

function City.trainWhy(p, t, troop, n)
	local def = Config.Buildings[t]
	local b = City.find(p, t)
	if not b or not def or def.trains ~= troop then
		return "Здесь нельзя обучать этих бойцов"
	end
	if b.lv <= 0 or City.isBusy(b) then
		return "Здание ещё не готово"
	end
	if #b.q >= Config.QueueMax then
		return "Очередь обучения заполнена"
	end
	if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge or math.floor(n) ~= n or n < 1 or n > 500 then
		return "Укажите от 1 до 500 бойцов"
	end
	if not City.canPay(p, Config.troopCost(troop, n)) then
		return "Не хватает ресурсов"
	end
	return nil
end

function City.train(p, t, troop, n)
	local why = City.trainWhy(p, t, troop, n)
	if why then
		return nil, why
	end
	local b = City.find(p, t)
	City.pay(p, Config.troopCost(troop, n))
	table.insert(b.q, { k = troop, n = n, left = Config.troopTime(troop, n, b.lv) })
	return b, nil
end

---------------------------------------------------------------- потери и госпиталь

-- Раздаёт потери: часть раненых уходит в госпиталь (если есть места), остальные гибнут
function City.applyLosses(p, lost)
	local lv = City.lv(p, "hospital")
	local share = lv > 0 and math.min(0.6, 0.3 + 0.03 * lv) or 0
	local room = Config.hospitalCap(lv) - City.woundedCount(p)
	local dead = 0
	for _, k in ipairs(TYPES) do
		local l = math.floor((lost[k] or 0) + 0.5)
		if l > 0 then
			local w = math.min(math.floor(l * share), math.max(0, room))
			p.wounded[k] = p.wounded[k] + w
			room = room - w
			dead = dead + (l - w)
		end
	end
	p.stats.dead = p.stats.dead + dead
	return dead
end

function City.heal(p, dt)
	local lv = City.lv(p, "hospital")
	if lv <= 0 then
		return
	end
	p.healAcc = (p.healAcc or 0) + Config.healRate(lv) * dt
	local n = math.floor(p.healAcc)
	if n <= 0 then
		return
	end
	p.healAcc = p.healAcc - n
	for _, k in ipairs(TYPES) do
		local move = math.min(n, math.floor(p.wounded[k]))
		p.wounded[k] = p.wounded[k] - move
		p.home[k] = p.home[k] + move
		n = n - move
	end
end

---------------------------------------------------------------- шаг времени

-- Производство, стройка и обучение. Возвращает список событий для квестов и уведомлений.
function City.tick(p, dt)
	local events = {}
	local rates = City.rates(p)
	local cap = City.cap(p)
	for _, r in ipairs(RES) do
		-- склад ограничивает рост, но никогда не отнимает уже накопленное
		if rates[r] > 0 and p.res[r] < cap then
			p.res[r] = math.min(cap, p.res[r] + rates[r] * dt)
		end
	end
	for _, b in ipairs(p.blds) do
		if City.isBusy(b) then
			b.left = b.left - dt
			if b.left <= 0 then
				finish(p, b)
				table.insert(events, { k = "built", t = b.t, lv = b.lv })
			end
		end
		if #b.q > 0 and b.lv > 0 then
			local it = b.q[1]
			it.left = it.left - dt
			if it.left <= 0 then
				table.remove(b.q, 1)
				p.home[it.k] = p.home[it.k] + it.n
				table.insert(events, { k = "trained", troop = it.k, n = it.n })
			end
		end
	end
	City.heal(p, dt)
	return events
end

-- Донат «Мгновенная стройка»: завершает стройки и обучение сразу
function City.instant(p)
	for _, b in ipairs(p.blds) do
		if City.isBusy(b) then
			finish(p, b)
		end
		for _, it in ipairs(b.q) do
			p.home[it.k] = p.home[it.k] + it.n
		end
		b.q = {}
	end
end

return City
