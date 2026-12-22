--[[
	Blockdoms 6.5.1 — открытые полевые сражения между армиями (ServerScriptService/Server/FieldBattles).
	• Пространственное разбиение (grid cell = Config.FieldGridCell = 40 студов) вместо O(N²).
	• Радиус обнаружения столкновения: Config.FieldDetectRadius = 20 студов.
	• Многопользовательские стороны (A и B), подкрепления союзников с проверкой расстояния (без телепорта).
	• Использует существующий Battle.step с wall = 0, tower = 0 и теми же боевыми множителями (командиры,
	  уровни, академия, навыки, союзники, алтари войны и защиты).
	• Ограничение максимальной длительности (Config.FieldMaxDuration = 120 с) — нет бесконечных ничьих.
	• Начисление реального опыта командирам, учёта убийств и потерь через обратные вызовы opts.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Battle = require(Shared:WaitForChild("Battle"))

local FieldBattles = {
	list = {}, -- [battleId] = { id, x, z, sideA = {}, sideB = {}, allyA, allyB, ownerA, ownerB, age, startA, startB, done }
	nextId = 1,
}

local function dist(ax, az, bx, bz)
	local dx, dz = ax - bx, az - bz
	return math.sqrt(dx * dx + dz * dz)
end

local function newId()
	local id = FieldBattles.nextId
	FieldBattles.nextId = id + 1
	return id
end

local function nearAnyCity(x, z, plots, safeR)
	local r2 = safeR * safeR
	for _, pl in ipairs(plots or {}) do
		local dx, dz = x - pl.x, z - pl.z
		if dx * dx + dz * dz < r2 then
			return true
		end
	end
	return false
end

local function keyOf(x, z, cell)
	return math.floor(x / cell) .. ":" .. math.floor(z / cell)
end

-- Определяет, за какую сторону может воевать марш (A / B / nil). Третья сторона и неоднозначный случай отклоняются.
function FieldBattles.sideFor(fb, uid, allyId, isAllied)
	if not fb or fb.done then return nil end
	local matchesA = (uid == fb.ownerA) or (allyId ~= 0 and fb.allyA ~= 0 and (allyId == fb.allyA or (isAllied and isAllied(allyId, fb.allyA))))
	local matchesB = (uid == fb.ownerB) or (allyId ~= 0 and fb.allyB ~= 0 and (allyId == fb.allyB or (isAllied and isAllied(allyId, fb.allyB))))
	if matchesA and not matchesB then
		return "A"
	elseif matchesB and not matchesA then
		return "B"
	end
	return nil
end

-- Единая политика 6.5.5/6.5.6 допустимости автоматического вовлечения марша в полевой бой.
-- Используется И в detectPairs (allowExplicitReinf = false), И в tryJoinNearby (allowExplicitReinf = true).
-- НИКОГДА не изменяет поля марша (st, kind, tid, altarId, cargo, path, fieldBattleId).
-- Явные команды игрока (attack_march, intercept, reinforce) идут через start/reinforce напрямую.
function FieldBattles.canAutoEngage(m, nowT, allowExplicitReinf)
	if not m or (m.st ~= "out" and m.st ~= "wait") or m.fieldBattleId or m.battle then
		return false, false, false
	end
	if (m.retreatImmuneUntil or 0) > (nowT or 0) then
		return false, false, false
	end
	if m.siegeFlagId or m.siegeHqId or m.interceptId then
		return false, false, false
	end
	local hasExplicitReinf = (m.reinforceBattleId ~= nil)
	if hasExplicitReinf and not allowExplicitReinf then
		return false, false, false
	end
	local isAltarGuard = (m.st == "wait" and m.altarId ~= nil)
	if not isAltarGuard and not hasExplicitReinf and (m.kind ~= nil or m.tid ~= nil) then
		return false, false, false
	end
	return true, isAltarGuard, hasExplicitReinf
end

-- Пространственный поиск пар вражеских маршей для автоматического столкновения.
-- Правила 6.5.6: ОБЕ армии пары проверяются через FieldBattles.canAutoEngage(m, nowT, false).
-- Защищает стратегические приказы (node/camp/post/fort/city/altar, кроме охраны wait+altarId),
-- gather, back, fight, осады, intercept, неподключённый reinforceBattleId и иммунитет отступления.
function FieldBattles.detectPairs(marches, plots, canFight, nowT)
	local cell = Config.FieldGridCell or 40
	local detectR = Config.FieldDetectRadius or 20
	local safeR = Config.FieldCitySafeRadius or 56
	local t = nowT or 0
	local eligible = {}
	local grid = {}
	for _, m in ipairs(marches) do
		if FieldBattles.canAutoEngage(m, t, false) then
			if not nearAnyCity(m.x, m.z, plots, safeR) then
				eligible[m.id] = true
				local k = keyOf(m.x, m.z, cell)
				local bucket = grid[k]
				if not bucket then
					bucket = {}
					grid[k] = bucket
				end
				bucket[#bucket + 1] = m
			end
		end
	end

	local pairsOut = {}
	local paired = {}
	for _, m in ipairs(marches) do
		if eligible[m.id] and not paired[m.id] then
			local ci, cj = math.floor(m.x / cell), math.floor(m.z / cell)
			local found = nil
			for dj = -1, 1 do
				for di = -1, 1 do
					local bucket = grid[(ci + di) .. ":" .. (cj + dj)]
					if bucket then
						for _, other in ipairs(bucket) do
							if other.id ~= m.id and eligible[other.id] and not paired[other.id] and other.uid ~= m.uid then
								if dist(m.x, m.z, other.x, other.z) <= detectR then
									if canFight(m, other) then
										found = other
										break
									end
								end
							end
						end
					end
					if found then break end
				end
				if found then break end
			end
			if found then
				paired[m.id] = true
				paired[found.id] = true
				pairsOut[#pairsOut + 1] = { m, found }
			end
		end
	end
	return pairsOut
end

-- Автоподключение подходящего марша к уже идущему рядом групповому полевому бою.
-- Правила 6.5.5/6.5.6: общая проверка FieldBattles.canAutoEngage(m, nowT, true).
--   • АВТОМАТИЧЕСКИ вступают ТОЛЬКО:
--       1) свободные ожидающие армии (st == "wait", без kind/tid и конфликтующих ID);
--       2) охрана алтарей (st == "wait" и altarId ~= nil — защищает союзников у алтаря);
--       3) незакреплённые марши в пути (st == "out", без kind/tid и конфликтующих ID);
--       4) армии, явно направленные подкреплением ИМЕННО в этот бой (reinforceBattleId == bid).
--   • Для отклонённых армий kind/tid/altarId/cargo НЕ изменяются.
function FieldBattles.tryJoinNearby(m, allyId, isAllied, nowT, plots)
	local okAuto, isAltarGuard, hasExplicitReinf = FieldBattles.canAutoEngage(m, nowT, true)
	if not okAuto then
		return false, nil
	end
	if nearAnyCity(m.x, m.z, plots, Config.FieldCitySafeRadius or 56) then
		return false, nil
	end
	local joinR = Config.FieldReinforceRange or 28
	for bid, fb in pairs(FieldBattles.list) do
		if not fb.done and dist(m.x, m.z, fb.x, fb.z) <= joinR then
			-- Если задан reinforceBattleId, армия вступает ТОЛЬКО в этот целевой бой
			if hasExplicitReinf and m.reinforceBattleId ~= bid then
				-- пропускаем другой бой
			else
				local side = FieldBattles.sideFor(fb, m.uid, allyId or 0, isAllied)
				if side then
					local ok = FieldBattles.reinforce(bid, m, allyId or 0, isAllied)
					if ok then
						-- Очищаем только мягкие ссылки присоединившейся армии (груз cargo не трогаем)
						if isAltarGuard or hasExplicitReinf then
							m.kind = nil
							m.tid = nil
							m.altarId = nil
						end
						return true, bid
					end
				end
			end
		end
	end
	return false, nil
end

-- Создаёт новое полевое сражение между маршами m1 (сторона A) и m2 (сторона B)
function FieldBattles.start(m1, m2, ally1, ally2)
	if not m1 or not m2 or m1.id == m2.id then
		return nil, "Некорректные марши"
	end
	if m1.fieldBattleId or m2.fieldBattleId or m1.battle or m2.battle then
		return nil, "Одна из армий уже в бою"
	end
	local id = newId()
	local n1, n2 = Battle.count(m1.troops), Battle.count(m2.troops)
	if n1 <= 0 or n2 <= 0 then
		return nil, "Одна из армий пуста"
	end
	local fb = {
		id = id,
		x = (m1.x + m2.x) / 2,
		z = (m1.z + m2.z) / 2,
		sideA = { m1 },
		sideB = { m2 },
		allyA = ally1 or 0,
		allyB = ally2 or 0,
		ownerA = m1.uid,
		ownerB = m2.uid,
		startA = n1,
		startB = n2,
		age = 0,
		done = false,
	}
	m1.fieldBattleId = id
	m2.fieldBattleId = id
	m1.interceptId = nil
	m2.interceptId = nil
	m1.reinforceBattleId = nil
	m2.reinforceBattleId = nil
	m1.siegeFlagId = nil
	m2.siegeFlagId = nil
	m1.siegeHqId = nil
	m2.siegeHqId = nil
	m1.st = "fight"
	m2.st = "fight"
	FieldBattles.list[id] = fb
	return fb, nil
end

-- Подкрепление существующего боя с проверкой стороны, расстояния и участия в других боях.
-- Если армия далеко от боя — возвращает (false, "too_far"), чтобы сервер построил маршрут вместо телепорта.
function FieldBattles.reinforce(battleId, m, allyId, isAllied)
	local fb = FieldBattles.list[battleId]
	if not fb or fb.done then
		return false, "Сражение уже завершено"
	end
	if not m or m.fieldBattleId or m.battle or m.st == "back" then
		return false, "Армия недоступна или уже в бою"
	end
	if Battle.count(m.troops) <= 0 then
		return false, "Армия пуста"
	end
	-- Защита от дублирования одного и того же марша в sideA/sideB
	for _, x in ipairs(fb.sideA) do
		if x.id == m.id then return false, "Армия уже участвует в бою" end
	end
	for _, x in ipairs(fb.sideB) do
		if x.id == m.id then return false, "Армия уже участвует в бою" end
	end
	local side = FieldBattles.sideFor(fb, m.uid, allyId or 0, isAllied)
	if not side then
		return false, "Нельзя вмешаться в чужой бой третьей стороной"
	end
	local maxR = Config.FieldReinforceRange or 28
	if dist(m.x, m.z, fb.x, fb.z) > maxR then
		return false, "too_far"
	end
	m.fieldBattleId = battleId
	m.reinforceBattleId = nil
	m.interceptId = nil
	m.siegeFlagId = nil
	m.siegeHqId = nil
	m.st = "fight"
	if side == "A" then
		fb.sideA[#fb.sideA + 1] = m
		fb.startA = fb.startA + Battle.count(m.troops)
	else
		fb.sideB[#fb.sideB + 1] = m
		fb.startB = fb.startB + Battle.count(m.troops)
	end
	return true, side
end

-- Отступление одного марша из полевого боя с иммунитетом против мгновенного повторного втягивания
function FieldBattles.retreat(m, nowT)
	if not m then return false end
	local fb = m.fieldBattleId and FieldBattles.list[m.fieldBattleId]
	if fb then
		for i = #fb.sideA, 1, -1 do
			if fb.sideA[i].id == m.id then table.remove(fb.sideA, i) end
		end
		for i = #fb.sideB, 1, -1 do
			if fb.sideB[i].id == m.id then table.remove(fb.sideB, i) end
		end
	end
	m.fieldBattleId = nil
	m.interceptId = nil
	m.reinforceBattleId = nil
	m.siegeFlagId = nil
	m.siegeHqId = nil
	m.altarId = nil
	m.st = "back"
	m.fieldNeedHome = true
	m.retreatImmuneUntil = (nowT or 0) + (Config.FieldRetreatImmunity or 12)
	return true
end

-- Безопасный выход марша из полевого боя (отключение игрока, повторный вызов, удаление из sideA/sideB).
-- Если одна из сторон опустела, бой закрывается и выжившие участники освобождаются.
-- Если обе стороны ещё не пусты, оставшиеся участники продолжают бой без перебоев.
function FieldBattles.leave(m)
	if not m then return false end
	local targetBid = m.fieldBattleId
	local removed = false

	local function removeFromList(list)
		if not list then return false end
		local found = false
		for i = #list, 1, -1 do
			local x = list[i]
			if x and x.id == m.id then
				table.remove(list, i)
				found = true
			end
		end
		return found
	end

	local function checkClose(bid, fb)
		if not fb or fb.done then
			if bid then FieldBattles.list[bid] = nil end
			return
		end
		if #fb.sideA == 0 or #fb.sideB == 0 then
			fb.done = true
			for _, x in ipairs(fb.sideA) do
				if x then
					x.fieldBattleId = nil
					x.st = "back"
					x.fieldNeedHome = true
				end
			end
			for _, x in ipairs(fb.sideB) do
				if x then
					x.fieldBattleId = nil
					x.st = "back"
					x.fieldNeedHome = true
				end
			end
			FieldBattles.list[bid] = nil
		end
	end

	if targetBid and FieldBattles.list[targetBid] then
		local fb = FieldBattles.list[targetBid]
		if removeFromList(fb.sideA) then removed = true end
		if removeFromList(fb.sideB) then removed = true end
		checkClose(targetBid, fb)
	else
		-- Защита от рассинхрона: если fieldBattleId уже снят, всё равно вычищаем марш из активных боёв
		for bid, fb in pairs(FieldBattles.list) do
			local rA = removeFromList(fb.sideA)
			local rB = removeFromList(fb.sideB)
			if rA or rB then
				removed = true
				checkClose(bid, fb)
			end
		end
	end

	m.fieldBattleId = nil
	m.reinforceBattleId = nil
	m.interceptId = nil
	m.siegeFlagId = nil
	m.siegeHqId = nil
	m.altarId = nil
	return removed
end

local function pruneDead(side)
	local dead = {}
	for i = #side, 1, -1 do
		local m = side[i]
		if Battle.count(m.troops) <= 0.5 or m.st == "back" or not m.online then
			if m.fieldBattleId then
				m.fieldBattleId = nil
				if Battle.count(m.troops) > 0.5 then
					m.st = "back"
					m.fieldNeedHome = true
				else
					m.st = "back"
					m.fieldDead = true
				end
			end
			dead[#dead + 1] = m
			table.remove(side, i)
		end
	end
	return dead
end

local function totalTroops(side)
	local s = 0
	for _, m in ipairs(side) do
		s = s + Battle.count(m.troops)
	end
	return s
end

local function buildCombatSide(list, mulForFn)
	local out = {}
	for _, m in ipairs(list) do
		local atk, taken = 1, (m.mulTaken or 1)
		if mulForFn then
			local a, tk = mulForFn(list, m)
			if a then atk = a end
			if tk then taken = tk end
		end
		out[#out + 1] = {
			troops = m.troops,
			mulAtk = atk,
			mulTaken = taken,
			wallMul = 1,
			ref = m,
		}
	end
	return out
end

-- Один шаг всех полевых боёв (wall = 0, tower = 0 — города не задеваются).
-- opts = { mulFor(list, m) -> atk, taken; onReport(sA, sB, rep, lossA, lossB, dt); onKills(side, kills, rep); onOutcome(fb, winner, reason); maxDuration }
function FieldBattles.tick(dt, opts)
	local optsTbl = (type(opts) == "table") and opts or {}
	local onOutcome = (type(opts) == "function") and opts or optsTbl.onOutcome
	local onReport = optsTbl.onReport
	local onKills = optsTbl.onKills
	local mulForFn = optsTbl.mulFor
	local maxDur = optsTbl.maxDuration or Config.FieldMaxDuration or 120
	local finished = {}

	for id, fb in pairs(FieldBattles.list) do
		if fb.done then
			FieldBattles.list[id] = nil
		else
			fb.age = fb.age + dt
			if #fb.sideA > 0 and #fb.sideB > 0 then
				local sA = buildCombatSide(fb.sideA, mulForFn)
				local sB = buildCombatSide(fb.sideB, mulForFn)
				local beforeA = totalTroops(fb.sideA)
				local beforeB = totalTroops(fb.sideB)
				local rep = Battle.step(sA, sB, dt, { wall = 0, tower = 0 })
				local lossA = math.max(0, beforeA - totalTroops(fb.sideA))
				local lossB = math.max(0, beforeB - totalTroops(fb.sideB))
				-- Единый обратный вызов для пропорционального начисления опыта, убийств, очков и ярости навыков
				if onReport then
					onReport(sA, sB, rep, lossA, lossB, dt)
				end
				if onKills then
					if #fb.sideA > 0 and lossB > 0 then onKills(fb.sideA, lossB, rep) end
					if #fb.sideB > 0 and lossA > 0 then onKills(fb.sideB, lossA, rep) end
				end
			end

			pruneDead(fb.sideA)
			pruneDead(fb.sideB)

			local timeout = fb.age >= maxDur
			if #fb.sideA == 0 or #fb.sideB == 0 or timeout then
				fb.done = true
				local reason = timeout and "timeout" or "elim"
				local winner = "draw"
				if #fb.sideA > 0 and #fb.sideB == 0 then
					winner = "A"
				elseif #fb.sideB > 0 and #fb.sideA == 0 then
					winner = "B"
				elseif timeout and (#fb.sideA > 0 or #fb.sideB > 0) then
					local fracA = totalTroops(fb.sideA) / math.max(1, fb.startA or 1)
					local fracB = totalTroops(fb.sideB) / math.max(1, fb.startB or 1)
					if math.abs(fracA - fracB) > 0.05 then
						winner = fracA > fracB and "A" or "B"
					end
				end
				for _, m in ipairs(fb.sideA) do
					m.fieldBattleId = nil
					m.st = "back"
					m.fieldNeedHome = true
				end
				for _, m in ipairs(fb.sideB) do
					m.fieldBattleId = nil
					m.st = "back"
					m.fieldNeedHome = true
				end
				finished[#finished + 1] = { id = id, winner = winner, reason = reason, fb = fb }
				if onOutcome then
					onOutcome(fb, winner, reason)
				end
				FieldBattles.list[id] = nil
			end
		end
	end
	return finished
end

function FieldBattles.snapshot()
	local maxDur = Config.FieldMaxDuration or 120
	local out = {}
	for _, fb in pairs(FieldBattles.list) do
		if not fb.done then
			local nA, nB = 0, 0
			for _, m in ipairs(fb.sideA) do nA = nA + math.floor(Battle.count(m.troops) + 0.5) end
			for _, m in ipairs(fb.sideB) do nB = nB + math.floor(Battle.count(m.troops) + 0.5) end
			out[#out + 1] = {
				id = fb.id,
				x = fb.x,
				z = fb.z,
				allyA = fb.allyA,
				allyB = fb.allyB,
				ownerA = fb.ownerA,
				ownerB = fb.ownerB,
				armiesA = #fb.sideA,
				armiesB = #fb.sideB,
				nA = nA,
				nB = nB,
				age = math.floor(fb.age + 0.5),
				maxDur = maxDur,
			}
		end
	end
	return out
end

return FieldBattles
