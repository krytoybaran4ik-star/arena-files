--[[
	Blockdoms 6.6.0 — стратегические проходы Tarveld30 (ServerScriptService/Server/Gates).
	• 30 проходов (10 уровня 1, 15 уровня 2, 5 уровня 3), соединяющих 16 провинций.
	• Состояния прохода:
	    guard     — стоит первоначальная нейтральная охрана (захват невозможен);
	    free      — охрана уничтожена, владельца нет (нужен таймер захвата);
	    capturing — один альянс (или коалиция союзников) ведёт непрерывный захват;
	    contested — спор между двумя враждебными/несоюзными альянсами (таймер стоит);
	    owned     — принадлежит альянсу; владелец и союзники могут размещать гарнизон.
	• Гарнизон состоит из РЕАЛЬНЫХ армий (march) участников альянса-владельца или его
	  дипломатических союзников.
	• Запрещён мгновенный захват поверх нейтральной охраны ИЛИ живого гарнизона владельца.
	  Смена владельца происходит ТОЛЬКО по завершении непрерывного неспорного таймера
	  Config.GateCaptureTime при нулевом гарнизоне.
	• При отмене захвата, победе защитников или уходе захватчиков владение сохраняется.
	• Награда за событие захвата (captureSeq) выдаётся КАЖДОМУ участнику победившего
	  альянса ровно один раз через Social.payMembers с ключом "gate:<id>:ev:<seq>:<aid>".
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Battle = require(Shared:WaitForChild("Battle"))

local Gates = {
	list = {},
	byId = {},
	rewarded = {}, -- "gate:<id>:ev:<seq>:<aid>" = true (страховка от повторной выплаты)
	pendingRewards = {}, -- "gate:<id>:ev:<seq>:<aid>" = { gateId, allyId, seq, rw, members, attempts }
	map = nil,
}

local function makeGuardTroops(total)
	local mix = Config.GateGuardMix or { inf = 0.45, arc = 0.25, cav = 0.20, siege = 0.10 }
	local t = {
		inf = math.floor(total * (mix.inf or 0.45)),
		arc = math.floor(total * (mix.arc or 0.25)),
		cav = math.floor(total * (mix.cav or 0.20)),
		siege = math.floor(total * (mix.siege or 0.10)),
	}
	local sum = t.inf + t.arc + t.cav + t.siege
	if sum < total then
		t.inf = t.inf + (total - sum)
	end
	return t
end

local function removeFromList(list, item)
	for i = #list, 1, -1 do
		if list[i] == item then
			table.remove(list, i)
			return true
		end
	end
	return false
end

local function isInList(list, item)
	for _, v in ipairs(list) do
		if v == item then
			return true
		end
	end
	return false
end

local function canCoalition(a, b, isAllied)
	if not a or not b or a == 0 or b == 0 then
		return false
	end
	if a == b then
		return true
	end
	if Config.GateOpenToAllies ~= false and isAllied and isAllied(a, b) then
		return true
	end
	return false
end

function Gates.init(map)
	Gates.list = {}
	Gates.byId = {}
	Gates.rewarded = {}
	Gates.pendingRewards = {}
	Gates.map = map
	if not map or not map.gates then
		return
	end
	local troopsByTier = Config.GateGuardTroops or { [1] = 600, [2] = 1100, [3] = 1900 }
	local lvByTier = Config.GateGuardLv or { [1] = 4, [2] = 6, [3] = 8 }
	local needTime = Config.GateCaptureTime or 45
	for _, gm in ipairs(map.gates) do
		local tier = gm.tier or 1
		local guardMax = math.floor(troopsByTier[tier] or 600)
		local lv = lvByTier[tier] or 4
		local g = {
			id = gm.id,
			kind = gm.kind,
			tier = tier,
			a = gm.a,
			b = gm.b,
			x = gm.x,
			z = gm.z,
			nx = gm.nx or 1,
			nz = gm.nz or 0,
			angle = gm.angle or 0,
			ownerAlly = 0,
			captureAlly = 0,
			captureSeq = 0,
			progress = 0, -- непрерывное удержание 0..needTime (сбрасывается при уходе/споре/разрыве союза)
			holdTime = 0, -- зеркало progress для прозрачной телеметрии
			cumProgress = 0, -- отдельный накопительный счётчик текущей осады (не влияет на таймер удержания)
			needTime = needTime,
			contested = false,
			state = "guard", -- guard | free | capturing | contested | owned
			guard = guardMax,
			guardMax = guardMax,
			troops = makeGuardTroops(guardMax),
			garrison = {}, -- реальные армии (march) владельца и его союзников
			wall = 0,
			tower = (Config.GateTowerDps and Config.GateTowerDps[tier]) or 0,
			lv = lv,
			mulAtk = 1 + 0.03 * lv,
			cells = gm.cells or {},
		}
		gm.open = false
		gm.ownerAlly = 0
		Gates.list[#Gates.list + 1] = g
		Gates.byId[g.id] = g
	end
end

function Gates.find(id)
	return Gates.byId[id]
end

function Gates.syncGuard(g)
	if not g then return 0 end
	if g.troops then
		local n = Battle.count(g.troops)
		g.guard = n <= 0.5 and 0 or math.floor(n + 0.5)
	end
	return g.guard
end

function Gates.garrisonCap(g)
	if not g then return 0 end
	local base = Config.GateGarrisonCap or 2400
	local muls = Config.GateGarrisonTierMul or { [1] = 1.0, [2] = 1.25, [3] = 1.5 }
	return math.floor(base * (muls[g.tier or 1] or 1.0))
end

function Gates.garrisonMaxArmies()
	return Config.GateGarrisonMaxArmies or 4
end

-- Удаляет мёртвые/выбывшие армии из гарнизона; возвращает актуальное число живых бойцов.
function Gates.garrisonCount(g)
	if not g or not g.garrison then return 0 end
	local total = 0
	for i = #g.garrison, 1, -1 do
		local m = g.garrison[i]
		local cnt = (m and m.troops) and Battle.count(m.troops) or 0
		if not m or m.dead or m.garrisonGateId ~= g.id or cnt <= 0.5 then
			if m and m.garrisonGateId == g.id then
				m.garrisonGateId = nil
			end
			table.remove(g.garrison, i)
		else
			total = total + cnt
		end
	end
	return total <= 0.5 and 0 or math.floor(total + 0.5)
end

-- Проверяет, может ли армия альянса allyId занять место в гарнизоне ворот g.
function Gates.canGarrison(g, m, allyId, isAllied)
	if not g or not m then
		return false, "Проход не найден"
	end
	if g.guard > 0 then
		return false, "Сначала разбейте нейтральную охрану прохода"
	end
	if g.ownerAlly == 0 then
		return false, "Проход ещё не захвачен альянсом"
	end
	if not canCoalition(allyId, g.ownerAlly, isAllied) then
		return false, "Гарнизон доступен только владельцу прохода и его союзникам"
	end
	if isInList(g.garrison, m) then
		return true
	end
	Gates.garrisonCount(g)
	if #g.garrison >= Gates.garrisonMaxArmies() then
		return false, "Гарнизон прохода заполнен (максимум армий)"
	end
	local addN = Battle.count(m.troops)
	if addN <= 0.5 then
		return false, "В армии нет живых войск"
	end
	local cap = Gates.garrisonCap(g)
	if Gates.garrisonCount(g) + addN > cap then
		return false, "Превышен лимит бойцов гарнизона прохода"
	end
	return true
end

-- Размещает реальную армию m внутри защитного гарнизона ворот g.
function Gates.addGarrison(g, m, allyId, isAllied)
	local ok, err = Gates.canGarrison(g, m, allyId, isAllied)
	if not ok then
		return false, err
	end
	if not isInList(g.garrison, m) then
		g.garrison[#g.garrison + 1] = m
	end
	m.garrisonGateId = g.id
	m.captureGateId = nil
	m.st = "garrison"
	m.x, m.z = g.x, g.z
	m.path = nil
	m.pi = nil
	return true
end

-- Извлекает армию m из гарнизона ворот g (при отзыве, гибели, выходе из альянса или разрыве союза).
function Gates.removeGarrison(g, m)
	if not g or not m then return false end
	local removed = removeFromList(g.garrison, m)
	if m.garrisonGateId == g.id then
		m.garrisonGateId = nil
	end
	return removed
end

-- Очищает гарнизон от армий, потерявших право защиты (мёртвые, вышедшие из альянса, бывшие союзники).
-- Возвращает массив выселенных армий, чтобы Match вернул их домой.
function Gates.pruneGarrison(g, allyOfFn, isAllied)
	local evicted = {}
	if not g or not g.garrison then return evicted end
	for i = #g.garrison, 1, -1 do
		local m = g.garrison[i]
		local cnt = (m and m.troops) and Battle.count(m.troops) or 0
		local mAid = (m and allyOfFn) and (allyOfFn(m.uid) or 0) or 0
		local valid = m and not m.dead and m.garrisonGateId == g.id and cnt > 0.5
			and g.ownerAlly ~= 0
			and canCoalition(mAid, g.ownerAlly, isAllied)
		if not valid then
			table.remove(g.garrison, i)
			if m then
				if m.garrisonGateId == g.id then
					m.garrisonGateId = nil
				end
				if not m.dead and cnt > 0.5 then
					evicted[#evicted + 1] = m
				end
			end
		end
	end
	return evicted
end

-- Вызывает вывод всех армий игрока uid из гарнизонов при выходе/исключении из альянса.
function Gates.evictUser(uid, allyOfFn, isAllied)
	local evicted = {}
	for _, g in ipairs(Gates.list) do
		for i = #g.garrison, 1, -1 do
			local m = g.garrison[i]
			if m and m.uid == uid then
				local mAid = allyOfFn and (allyOfFn(uid) or 0) or 0
				if g.ownerAlly == 0 or not canCoalition(mAid, g.ownerAlly, isAllied) then
					table.remove(g.garrison, i)
					if m.garrisonGateId == g.id then
						m.garrisonGateId = nil
					end
					evicted[#evicted + 1] = m
				end
			end
		end
	end
	return evicted
end

-- Серверная проверка, может ли армия альянса allyId пройти через проход gateId.
-- Закрытый или вражеский проход всегда возвращает false.
function Gates.canPass(gateId, allyId, isAllied)
	local g = Gates.byId[gateId]
	if not g then
		return false
	end
	if g.ownerAlly == 0 then
		return false
	end
	if not allyId or allyId == 0 then
		return false
	end
	if allyId == g.ownerAlly then
		return true
	end
	if Config.GateOpenToAllies ~= false and isAllied and isAllied(allyId, g.ownerAlly) then
		return true
	end
	return false
end

-- Контекст проходимости для MapData.path(map, x1, z1, x2, z2, ctx).
-- Разрешает подойти к целевому проходу (targetGateId) для штурма, захвата или размещения гарнизона.
function Gates.pathCtx(allyId, isAllied, targetGateId)
	return {
		canPassGate = function(gid)
			if targetGateId ~= nil and gid == targetGateId then
				return true
			end
			return Gates.canPass(gid, allyId, isAllied)
		end,
	}
end

function Gates.syncMap(map)
	map = map or Gates.map
	if not map or not map.gatesById then return end
	for _, g in ipairs(Gates.list) do
		local gm = map.gatesById[g.id]
		if gm then
			gm.ownerAlly = g.ownerAlly
			gm.open = (g.ownerAlly ~= 0)
		end
	end
end

local function snapshotAllianceMembers(socialRef, allyId)
	if not socialRef or not allyId or allyId == 0 then
		return nil
	end
	if type(socialRef.getAlliance) == "function" then
		local ok, a = pcall(socialRef.getAlliance, allyId, false)
		if ok and type(a) == "table" and type(a.members) == "table" and #a.members > 0 then
			local copy = {}
			for i, uid in ipairs(a.members) do copy[i] = uid end
			return copy
		end
	end
	return nil
end

local function makeGateReward(g)
	local base = Config.GateReward or { score = 450, gold = 500, food = 800, wood = 800, stone = 600 }
	local mul = g.tier == 3 and 1.8 or (g.tier == 2 and 1.3 or 1.0)
	return {
		score = math.floor((base.score or 450) * mul),
		gold = math.floor((base.gold or 500) * mul),
		food = math.floor((base.food or 800) * mul),
		wood = math.floor((base.wood or 800) * mul),
		stone = math.floor((base.stone or 600) * mul),
	}
end

local function cloneReward(rw)
	return {
		score = rw.score,
		gold = rw.gold,
		food = rw.food,
		wood = rw.wood,
		stone = rw.stone,
	}
end

local function resetHoldTimer(g)
	g.progress = 0
	g.holdTime = 0
	g.captureAlly = 0
end

-- Разовая выплата награды каждому участнику альянса за конкретное событие захвата (captureSeq).
-- При временном сбое Social.payMembers награда НЕ помечается выданной и сохраняется в Gates.pendingRewards
-- для повторной идемпотентной доставки без двойного начисления.
function Gates.payCaptureReward(g, allyId, socialRef, eventSeq, membersSnapshot)
	if not g or not allyId or allyId == 0 then
		return false, "invalid"
	end
	local seq = eventSeq or g.captureSeq or 1
	local rwKey = "gate:" .. tostring(g.id) .. ":ev:" .. tostring(seq) .. ":" .. tostring(allyId)
	if Gates.rewarded[rwKey] then
		Gates.pendingRewards[rwKey] = nil
		return false, "already_paid"
	end
	local pend = Gates.pendingRewards[rwKey]
	local rw = (pend and pend.rw) or makeGateReward(g)
	local members = membersSnapshot or (pend and pend.members) or snapshotAllianceMembers(socialRef, allyId)
	if not socialRef or not socialRef.payMembers then
		Gates.pendingRewards[rwKey] = {
			gateId = g.id,
			allyId = allyId,
			seq = seq,
			rw = cloneReward(rw),
			members = members,
			attempts = (pend and pend.attempts or 0) + 1,
		}
		return false, "no_social"
	end
	local opts = (members and #members > 0) and { members = members } or nil
	local okCall, okPay, status = pcall(socialRef.payMembers, allyId, cloneReward(rw), rwKey, opts)
	if not okCall then
		okPay, status = false, "error"
	end
	if okPay or status == "already_paid" then
		Gates.rewarded[rwKey] = true
		Gates.pendingRewards[rwKey] = nil
		return okPay == true, status or (okPay and "paid" or "already_paid")
	end
	-- Временный сбой DataStore/payMembers: сохраняем в очередь повтора с тем же rwKey и снимком участников!
	Gates.pendingRewards[rwKey] = {
		gateId = g.id,
		allyId = allyId,
		seq = seq,
		rw = cloneReward(rw),
		members = members,
		attempts = (pend and pend.attempts or 0) + 1,
		lastStatus = status or "error",
	}
	return false, status or "error"
end

-- Повторная доставка отложенных наград за захват ворот после временного сбоя DataStore.
function Gates.retryPendingRewards(socialRef)
	if not socialRef or not socialRef.payMembers then
		return 0
	end
	local keys = {}
	for rwKey in pairs(Gates.pendingRewards) do
		keys[#keys + 1] = rwKey
	end
	table.sort(keys)
	local delivered = 0
	for _, rwKey in ipairs(keys) do
		local job = Gates.pendingRewards[rwKey]
		if job then
			local g = Gates.byId[job.gateId] or { id = job.gateId, tier = 1 }
			local okPay, status = Gates.payCaptureReward(g, job.allyId, socialRef, job.seq, job.members)
			if okPay or status == "already_paid" then
				delivered = delivered + 1
			end
		end
	end
	return delivered
end

-- Внутренняя функция фиксации смены владельца. Вызывается ТОЛЬКО после полного непрерывного таймера.
local function commitCapture(g, allyId, socialRef, eventSeq)
	if not g then
		return false, "Проход не найден"
	end
	if not allyId or allyId == 0 then
		return false, "Для захвата прохода нужен альянс"
	end
	Gates.syncGuard(g)
	if g.guard > 0 then
		return false, "Сначала разбейте нейтральную охрану прохода"
	end
	if Gates.garrisonCount(g) > 0 then
		return false, "Сначала разбейте защитный гарнизон владельца"
	end
	if g.contested then
		return false, "Проход оспаривается двумя альянсами"
	end
	local need = g.needTime or (Config.GateCaptureTime or 45)
	if g.captureAlly ~= allyId or (g.progress or 0) < need then
		return false, "capture_timer_required"
	end
	if g.ownerAlly == allyId then
		return false, "already_owner"
	end
	local prevAlly = g.ownerAlly
	local seq = eventSeq or ((g.captureSeq or 0) + 1)
	local rwKey = "gate:" .. tostring(g.id) .. ":ev:" .. tostring(seq) .. ":" .. tostring(allyId)
	if Gates.rewarded[rwKey] then
		return false, "already_paid"
	end
	g.captureSeq = math.max(g.captureSeq or 0, seq)
	g.ownerAlly = allyId
	resetHoldTimer(g)
	g.cumProgress = 0
	g.contested = false
	g.state = "owned"
	Gates.syncMap()

	local members = snapshotAllianceMembers(socialRef, allyId)
	local okPay, status = Gates.payCaptureReward(g, allyId, socialRef, seq, members)
	return true, {
		gate = g,
		prevAlly = prevAlly,
		eventSeq = seq,
		rewardPaid = okPay,
		rewardStatus = status,
	}
end

-- Публичная проверка: смена владельца происходит ИСКЛЮЧИТЕЛЬНО внутри Gates.tick
-- после непрерывного удержания Config.GateCaptureTime без спора.
-- Прямой вызов Gates.finishCapture НИКОГДА не меняет владельца.
function Gates.finishCapture(g, allyId, socialRef, eventSeq)
	if not g then
		return false, "Проход не найден"
	end
	if not allyId or allyId == 0 then
		return false, "Для захвата прохода нужен альянс"
	end
	if eventSeq ~= nil then
		local rwKey = "gate:" .. tostring(g.id) .. ":ev:" .. tostring(eventSeq) .. ":" .. tostring(allyId)
		if Gates.rewarded[rwKey] then
			return false, "already_paid"
		end
	end
	Gates.syncGuard(g)
	if g.guard > 0 then
		return false, "Сначала разбейте нейтральную охрану прохода"
	end
	if Gates.garrisonCount(g) > 0 then
		return false, "Сначала разбейте защитный гарнизон владельца"
	end
	if g.contested then
		return false, "Проход оспаривается двумя альянсами"
	end
	if g.ownerAlly == allyId and allyId ~= 0 then
		return false, "already_owner"
	end
	return false, "capture_timer_required"
end

-- Публичная проверка захвата: НИ ОДИН внешний вызов не может сменить владельца напрямую.
-- Фактический захват фиксируется ТОЛЬКО через внутренний commitCapture внутри Gates.tick
-- по истечении непрерывного удержания Config.GateCaptureTime.
function Gates.capture(gateId, allyId, socialRef, eventSeq)
	local g = Gates.byId[gateId]
	if not g then
		return false, "Проход не найден"
	end
	return Gates.finishCapture(g, allyId, socialRef, eventSeq)
end

-- Проверка, есть ли среди присутствующих альянсов пара НЕ союзников (спор за проход).
local function hasHostilePair(allies, isAllied)
	for i = 1, #allies do
		for j = i + 1, #allies do
			if not canCoalition(allies[i], allies[j], isAllied) then
				return true
			end
		end
	end
	return false
end

-- Детерминированный выбор победителя коалиции дипломатических союзников:
-- 1) если текущий g.captureAlly всё ещё в списке — сохраняем его (чтобы непрерывный таймер шёл без сброса);
-- 2) иначе выбираем альянс с наибольшей численностью войск у ворот;
-- 3) при точном равенстве — с наименьшим числовым allyId (независимо от порядка pairs()).
local function pickCoalitionLeader(allies, pres, currentCaptureAlly)
	for _, aid in ipairs(allies) do
		if aid == currentCaptureAlly then
			return aid
		end
	end
	local bestAid = allies[1]
	local bestCnt = (pres and pres[bestAid]) or 0
	for i = 2, #allies do
		local aid = allies[i]
		local cnt = (pres and pres[aid]) or 0
		if cnt > bestCnt or (cnt == bestCnt and aid < bestAid) then
			bestAid = aid
			bestCnt = cnt
		end
	end
	return bestAid
end

-- Тик непрерывного таймера захвата всех 30 ворот Tarveld30 и повтора отложенных выплат.
-- presenceByGate[gateId] = { [allyId] = troopCount }
function Gates.tick(dt, presenceByGate, socialRef, isAllied)
	-- Сначала пытаемся доставить любые ранее невыплаченные награды (идемпотентно, без дублей).
	Gates.retryPendingRewards(socialRef)

	local events = {}
	local need = Config.GateCaptureTime or 45
	for _, g in ipairs(Gates.list) do
		g.needTime = need
		Gates.syncGuard(g)
		if g.guard > 0 then
			g.state = "guard"
			g.contested = false
			resetHoldTimer(g)
			g.cumProgress = 0
		else
			local garCount = Gates.garrisonCount(g)
			local pres = presenceByGate and presenceByGate[g.id] or nil
			local allies = {}
			if pres then
				for aid, cnt in pairs(pres) do
					if aid ~= 0 and cnt and cnt > 0.5 then
						allies[#allies + 1] = aid
					end
				end
			end
			table.sort(allies)

			if garCount > 0 then
				-- Живой гарнизон владельца полностью блокирует захват и сбрасывает непрерывный таймер.
				local hostileAtGate = false
				for _, aid in ipairs(allies) do
					if not canCoalition(aid, g.ownerAlly, isAllied) then
						hostileAtGate = true
						break
					end
				end
				g.contested = hostileAtGate
				resetHoldTimer(g)
				g.state = hostileAtGate and "contested" or "owned"
			elseif #allies == 0 then
				-- Захват прерван / захватчики ушли: НЕПРЕРЫВНЫЙ таймер сбрасывается в 0, владение СОХРАНЯЕТСЯ.
				g.contested = false
				resetHoldTimer(g)
				g.state = (g.ownerAlly ~= 0) and "owned" or "free"
			elseif hasHostilePair(allies, isAllied) then
				-- Спор двух несоюзных альянсов (или разрыв союза во время захвата):
				-- непрерывный таймер СБРАСЫВАЕТСЯ в 0, никто не захватывает ворота!
				g.contested = true
				resetHoldTimer(g)
				g.state = "contested"
			else
				-- Присутствует ровно один альянс либо устойчивая коалиция дипломатических союзников.
				local ownerPresent = (g.ownerAlly ~= 0) and canCoalition(allies[1], g.ownerAlly, isAllied)
				if ownerPresent then
					-- Только владелец или его союзники: непрерывный враждебный таймер сбрасывается, владение сохраняется.
					g.contested = false
					resetHoldTimer(g)
					g.state = "owned"
				else
					local leadAid = pickCoalitionLeader(allies, pres, g.captureAlly)
					if g.captureAlly ~= leadAid then
						g.captureAlly = leadAid
						g.progress = 0
						g.holdTime = 0
					end
					g.contested = false
					g.state = "capturing"
					g.progress = math.min(need, g.progress + dt)
					g.holdTime = g.progress
					g.cumProgress = (g.cumProgress or 0) + dt
					if g.progress >= need then
						local okCap, info = commitCapture(g, leadAid, socialRef)
						if okCap and info then
							events[#events + 1] = {
								kind = "captured",
								id = g.id,
								tier = g.tier,
								ally = leadAid,
								prevAlly = info.prevAlly,
								eventSeq = info.eventSeq,
								rewardPaid = info.rewardPaid,
								rewardStatus = info.rewardStatus,
							}
						end
					end
				end
			end
		end
	end
	return events
end

function Gates.snapshot()
	local out = {}
	for _, g in ipairs(Gates.list) do
		local garCnt = Gates.garrisonCount(g)
		out[#out + 1] = {
			id = g.id,
			kind = g.kind,
			tier = g.tier,
			a = g.a,
			b = g.b,
			x = math.floor(g.x + 0.5),
			z = math.floor(g.z + 0.5),
			angle = g.angle,
			ownerAlly = g.ownerAlly,
			captureAlly = g.captureAlly,
			captureSeq = g.captureSeq or 0,
			progress = math.floor((g.progress or 0) + 0.5),
			holdTime = math.floor((g.holdTime or g.progress or 0) + 0.5),
			cumProgress = math.floor((g.cumProgress or 0) + 0.5),
			needTime = g.needTime or (Config.GateCaptureTime or 45),
			contested = g.contested == true,
			guard = g.guard,
			guardMax = g.guardMax,
			garrison = garCnt,
			garrisonCap = Gates.garrisonCap(g),
			garrisonArmies = #(g.garrison or {}),
			garrisonMaxArmies = Gates.garrisonMaxArmies(),
			state = g.state,
		}
	end
	return out
end

return Gates
