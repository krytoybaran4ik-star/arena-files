--[[
	Blockdoms 6.5.0 — локальная территория, штабы, флаги, казна и ресурсные точки альянсов
	(ServerScriptService/Server/AllianceTerritory).

	ВАЖНО по архитектуре:
	• Членство и надёжные награды межсерверны (Server/Social.luau).
	• Карта, штабы, флаги, связность территории и казна стройки относятся к ТЕКУЩЕМУ серверу.
	• Связность вычисляется строгим обходом графа (BFS) ОТ ШТАБА — не просто по близости к любому флагу.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))

local AllianceTerritory = {
	hqs = {}, -- [allyId] = { id, ally, x, z, hp, maxHp, buildLeft, built, active, burning, color }
	flags = {}, -- [flagId] = { id, ally, x, z, hp, maxHp, buildLeft, built, active, burning, color }
	treasury = {}, -- [allyId] = { food, wood, stone, gold, log = {} }
	allyNodes = {}, -- массив из 8 особых точек (по 2 на каждый ресурс)
	nextId = 1,
	map = nil,
	plots = nil,
	altarsRef = nil,
}

local RES = Config.Res

local function dist(ax, az, bx, bz)
	local dx, dz = ax - bx, az - bz
	return math.sqrt(dx * dx + dz * dz)
end

local function finitePos(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v > 0
end

local function newId()
	local id = AllianceTerritory.nextId
	AllianceTerritory.nextId = id + 1
	return id
end

local function ensureTreasury(aid)
	local tr = AllianceTerritory.treasury[aid]
	if not tr then
		tr = { food = 0, wood = 0, stone = 0, gold = 0, log = {} }
		AllianceTerritory.treasury[aid] = tr
	end
	return tr
end

function AllianceTerritory.reset(map, rng, plots, altarsRef)
	AllianceTerritory.map = map
	AllianceTerritory.plots = plots or {}
	AllianceTerritory.altarsRef = altarsRef
	AllianceTerritory.hqs = {}
	AllianceTerritory.flags = {}
	AllianceTerritory.treasury = {}
	AllianceTerritory.allyNodes = {}
	AllianceTerritory.nextId = 1
	AllianceTerritory._populateAllyNodes(map)
end

-- Повторный вызов init на той же активной карте НЕ очищает уже накопленную казну/штабы/флаги текущего сервера.
-- Территория и казна намеренно локальны для текущего игрового сервера (см. заголовок модуля).
function AllianceTerritory.init(map, rng, plots, altarsRef)
	if AllianceTerritory.map == map and (next(AllianceTerritory.hqs) ~= nil or next(AllianceTerritory.flags) ~= nil or next(AllianceTerritory.treasury) ~= nil) then
		AllianceTerritory.plots = plots or AllianceTerritory.plots
		AllianceTerritory.altarsRef = altarsRef or AllianceTerritory.altarsRef
		return
	end
	AllianceTerritory.reset(map, rng, plots, altarsRef)
end

function AllianceTerritory._populateAllyNodes(map)
	AllianceTerritory.allyNodes = {}

	-- 8 особых ресурсных точек альянсов (по Config.AllyNodePerType = 2 на каждый ресурс)
	local mr = map.n * map.tile / 2
	local perType = Config.AllyNodePerType or 2
	local idx = 0
	for _ = 1, perType do
		for _, rk in ipairs(RES) do
			idx = idx + 1
			local baseAngle = ((idx - 1) / (perType * #RES)) * math.pi * 2 + 0.25
			local r
			if map.profile == "tarveld30" and map.layout then
				-- На Tarveld30 особые точки альянсов находятся в срединном поясе и в кратере (ценные спорные зоны)
				local midR = (map.layout.R1 + map.layout.R2) * 0.5
				r = (idx % 4 == 0) and (map.layout.R1 * 0.58) or (midR + ((idx % 2 == 0) and 28 or -28))
			else
				r = mr * (idx % 2 == 1 and 0.46 or 0.64)
			end
			local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
			local tx, tz = cx + math.cos(baseAngle) * r, cz + math.sin(baseAngle) * r
			local px, pz = nil, nil
			-- пробуем сдвиг в радиусе 10 клеток, чтобы не попасть в воду/скалу/город/дорогу/ворота
			local i0, j0 = MapData.worldToCell(map, tx, tz)
			for rad = 0, 12 do
				for dj = -rad, rad do
					for di = -rad, rad do
						local ii, jj = i0 + di, j0 + dj
						if MapData.passable(map, ii, jj, { ignoreGates = true })
							and MapData.tileAt(map, ii, jj) ~= MapData.ROAD
							and not (map.gateByCell and map.gateByCell[(jj - 1) * map.n + ii]) then
							local wx, wz = MapData.cellToWorld(map, ii, jj)
							local bad = false
							for _, pl in ipairs(AllianceTerritory.plots) do
								if dist(wx, wz, pl.x, pl.z) < 50 then
									bad = true
									break
								end
							end
							if not bad then
								for _, an in ipairs(AllianceTerritory.allyNodes) do
									if dist(wx, wz, an.x, an.z) < 70 then
										bad = true
										break
									end
								end
							end
							if not bad then
								px, pz = wx, wz
								break
							end
						end
					end
					if px then break end
				end
				if px then break end
			end
			if px then
				AllianceTerritory.allyNodes[#AllianceTerritory.allyNodes + 1] = {
					id = idx,
					t = rk,
					x = px,
					z = pz,
					ownerAlly = 0,
					ratePerMin = (Config.AllyNodeIncomePerMin and Config.AllyNodeIncomePerMin[rk]) or 120,
				}
			end
		end
	end
end

---------------------------------------------------------------- КАЗНА АЛЬЯНСА

function AllianceTerritory.getTreasury(aid)
	local tr = ensureTreasury(aid)
	return {
		food = math.floor(tr.food),
		wood = math.floor(tr.wood),
		stone = math.floor(tr.stone),
		gold = math.floor(tr.gold),
		log = tr.log,
	}
end

function AllianceTerritory.donate(aid, uid, name, resTable)
	if not aid or aid == 0 or type(resTable) ~= "table" then
		return false, "Некорректные данные вклада"
	end
	local tr = ensureTreasury(aid)
	local maxOne = Config.AllyDonateMaxPerCmd or 50000
	local added = {}
	local any = false
	for _, k in ipairs(RES) do
		local v = resTable[k]
		if v ~= nil then
			if not finitePos(v) then
				return false, "Недопустимая сумма пожертвования"
			end
			local amt = math.min(maxOne, math.floor(v))
			if amt > 0 then
				added[k] = amt
				any = true
			end
		end
	end
	if not any then
		return false, "Укажите положительное количество ресурсов"
	end
	for k, amt in pairs(added) do
		tr[k] = tr[k] + amt
	end
	table.insert(tr.log, 1, { uid = uid, name = name or ("#" .. tostring(uid)), res = added, t = os.time() })
	while #tr.log > 20 do
		table.remove(tr.log)
	end
	return true, added
end

function AllianceTerritory.canAfford(aid, cost)
	local tr = ensureTreasury(aid)
	for k, v in pairs(cost or {}) do
		if (tr[k] or 0) < v then
			return false
		end
	end
	return true
end

function AllianceTerritory.spend(aid, cost)
	if not AllianceTerritory.canAfford(aid, cost) then
		return false
	end
	local tr = ensureTreasury(aid)
	for k, v in pairs(cost or {}) do
		tr[k] = math.max(0, (tr[k] or 0) - v)
	end
	return true
end

---------------------------------------------------------------- ГРАФ СВЯЗНОСТИ ТЕРРИТОРИИ (BFS ОТ ШТАБА)

function AllianceTerritory.recompute(aid)
	local hq = AllianceTerritory.hqs[aid]
	local allyFlags = {}
	for _, fl in pairs(AllianceTerritory.flags) do
		if fl.ally == aid then
			fl.active = false
			allyFlags[#allyFlags + 1] = fl
		end
	end
	if not hq or not hq.built or hq.hp <= 0 then
		if hq then
			hq.active = false
		end
		return 0
	end
	hq.active = true
	local linkDist = Config.FlagMaxLinkDist or 190
	local queue = { hq }
	local head = 1
	local activeCount = 0
	while head <= #queue do
		local cur = queue[head]
		head = head + 1
		for _, fl in ipairs(allyFlags) do
			if not fl.active and fl.built and fl.hp > 0 then
				if dist(cur.x, cur.z, fl.x, fl.z) <= linkDist then
					fl.active = true
					activeCount = activeCount + 1
					queue[#queue + 1] = fl
				end
			end
		end
	end
	return activeCount
end

-- Проверяет, касается ли точка (с допуском extraR) активной территории альянса
function AllianceTerritory.covers(aid, x, z, extraR)
	if not aid or aid == 0 then
		return false
	end
	local pad = extraR or 0
	local hq = AllianceTerritory.hqs[aid]
	if hq and hq.active and hq.hp > 0 then
		if dist(hq.x, hq.z, x, z) <= (Config.HqRadius or 128) + pad then
			return true
		end
	end
	local fr = Config.FlagRadius or 96
	for _, fl in pairs(AllianceTerritory.flags) do
		if fl.ally == aid and fl.active and fl.hp > 0 then
			if dist(fl.x, fl.z, x, z) <= fr + pad then
				return true
			end
		end
	end
	return false
end

-- Детерминированное определение владельца точки при пересечении зон влияния:
-- побеждает ближайший активный центр (HQ или флаг); при равенстве расстояний — меньший allyId.
function AllianceTerritory.ownerAt(x, z, extraR)
	local pad = extraR or 0
	local hqR = (Config.HqRadius or 128) + pad
	local flR = (Config.FlagRadius or 96) + pad
	local bestAid, bestD = 0, math.huge
	for aid, hq in pairs(AllianceTerritory.hqs) do
		if hq.active and hq.hp > 0 then
			local d = dist(hq.x, hq.z, x, z)
			if d <= hqR and (d < bestD - 1e-4 or (math.abs(d - bestD) <= 1e-4 and aid < bestAid)) then
				bestAid, bestD = aid, d
			end
		end
	end
	for _, fl in pairs(AllianceTerritory.flags) do
		if fl.active and fl.hp > 0 then
			local d = dist(fl.x, fl.z, x, z)
			if d <= flR and (d < bestD - 1e-4 or (math.abs(d - bestD) <= 1e-4 and fl.ally < bestAid)) then
				bestAid, bestD = fl.ally, d
			end
		end
	end
	return bestAid
end

---------------------------------------------------------------- РАЗМЕЩЕНИЕ ШТАБА И ФЛАГОВ

function AllianceTerritory.flagsOf(aid)
	local out = {}
	for _, fl in pairs(AllianceTerritory.flags) do
		if fl.ally == aid then
			out[#out + 1] = fl
		end
	end
	return out
end

function AllianceTerritory.totalFlagCount()
	local n = 0
	for _ in pairs(AllianceTerritory.flags) do
		n = n + 1
	end
	return n
end

function AllianceTerritory.flagLimit(memberCount)
	local base = Config.FlagMaxBase or 4
	local per = Config.FlagPerMember or 0.6
	local cap = Config.FlagMaxPerAlly or 12
	return math.min(cap, base + math.floor((memberCount or 1) * per))
end

local function validateSpot(x, z, isFlag)
	local map = AllianceTerritory.map
	if not map then
		return "Карта не инициализирована"
	end
	local half = map.n * map.tile / 2 - 24
	if type(x) ~= "number" or type(z) ~= "number" or x ~= x or z ~= z then
		return "Некорректные координаты"
	end
	if math.abs(x) > half or math.abs(z) > half then
		return "Точка за пределами карты"
	end
	local i, j = MapData.worldToCell(map, x, z)
	if not MapData.passable(map, i, j) then
		return "Нельзя строить на воде или скале"
	end
	if MapData.tileAt(map, i, j) == MapData.ROAD then
		return "Нельзя строить прямо на дороге"
	end
	local cityClear = Config.FlagPlaceCityClear or 52
	for _, pl in ipairs(AllianceTerritory.plots or {}) do
		if dist(x, z, pl.x, pl.z) < cityClear then
			return "Слишком близко к городу"
		end
	end
	local minSpace = Config.FlagMinSpacing or 54
	for _, hq in pairs(AllianceTerritory.hqs) do
		if dist(x, z, hq.x, hq.z) < minSpace then
			return "Слишком близко к другому штабу"
		end
	end
	for _, fl in pairs(AllianceTerritory.flags) do
		if dist(x, z, fl.x, fl.z) < minSpace then
			return "Слишком близко к другому флагу"
		end
	end
	if AllianceTerritory.altarsRef then
		for _, al in ipairs(AllianceTerritory.altarsRef.list or {}) do
			if dist(x, z, al.x, al.z) < (Config.FlagPlaceObjClear or 26) + 12 then
				return "Нельзя ставить флаг прямо на алтарь"
			end
		end
	end
	return nil
end

function AllianceTerritory.validateSpot(x, z, isFlag)
	return validateSpot(x, z, isFlag)
end

function AllianceTerritory.buildHq(aid, x, z, color, instant)
	if not aid or aid == 0 then
		return nil, "Нужен альянс"
	end
	if AllianceTerritory.hqs[aid] then
		return nil, "Штаб альянса уже построен"
	end
	local err = validateSpot(x, z, false)
	if err then
		return nil, err
	end
	local cost = Config.HqCost or { food = 1000, wood = 1400, stone = 1200, gold = 500 }
	if not AllianceTerritory.spend(aid, cost) then
		return nil, "Не хватает ресурсов в казне альянса"
	end
	local hp = Config.HqHp or 3200
	local hq = {
		id = newId(),
		kind = "hq",
		ally = aid,
		x = x,
		z = z,
		hp = hp,
		maxHp = hp,
		buildLeft = instant and 0 or (Config.HqBuildTime or 120),
		built = instant == true,
		active = instant == true,
		burning = false,
		color = color or 1,
	}
	AllianceTerritory.hqs[aid] = hq
	if hq.built then
		AllianceTerritory.recompute(aid)
	end
	return hq, nil
end

function AllianceTerritory.buildFlag(aid, x, z, memberCount, color, instant)
	if not aid or aid == 0 then
		return nil, "Нужен альянс"
	end
	local hq = AllianceTerritory.hqs[aid]
	if not hq or not hq.built or hq.hp <= 0 then
		return nil, "Сначала постройте штаб альянса"
	end
	if #AllianceTerritory.flagsOf(aid) >= AllianceTerritory.flagLimit(memberCount) then
		return nil, "Достигнут лимит флагов альянса"
	end
	if AllianceTerritory.totalFlagCount() >= (Config.FlagGlobalMax or 64) then
		return nil, "Достигнут общий лимит флагов на сервере"
	end
	local err = validateSpot(x, z, true)
	if err then
		return nil, err
	end
	-- Проверка связности: новый флаг обязан быть рядом с АКТИВНЫМ штабом или АКТИВНЫМ флагом
	local linkDist = Config.FlagMaxLinkDist or 190
	local linked = dist(hq.x, hq.z, x, z) <= linkDist
	if not linked then
		for _, fl in pairs(AllianceTerritory.flags) do
			if fl.ally == aid and fl.active and fl.hp > 0 and dist(fl.x, fl.z, x, z) <= linkDist then
				linked = true
				break
			end
		end
	end
	if not linked then
		return nil, "Флаг должен быть связан с активной территорией альянса"
	end
	local cost = Config.FlagCost or { food = 600, wood = 900, stone = 700, gold = 300 }
	if not AllianceTerritory.spend(aid, cost) then
		return nil, "Не хватает ресурсов в казне альянса"
	end
	local hp = Config.FlagHp or 1200
	local fl = {
		id = newId(),
		kind = "flag",
		ally = aid,
		x = x,
		z = z,
		hp = hp,
		maxHp = hp,
		buildLeft = instant and 0 or (Config.FlagBuildTime or 90),
		built = instant == true,
		active = false,
		burning = false,
		color = color or hq.color or 1,
	}
	AllianceTerritory.flags[fl.id] = fl
	if fl.built then
		AllianceTerritory.recompute(aid)
	end
	return fl, nil
end

function AllianceTerritory.repairFlag(aid, flagId)
	local fl = AllianceTerritory.flags[flagId]
	if not fl or fl.ally ~= aid then
		return false, "Флаг не принадлежит вашему альянсу"
	end
	if fl.hp >= fl.maxHp then
		return false, "Флаг не повреждён"
	end
	local cost = Config.FlagRepairCost or { wood = 150, stone = 120 }
	if not AllianceTerritory.spend(aid, cost) then
		return false, "Не хватает ресурсов в казне на ремонт"
	end
	fl.hp = math.min(fl.maxHp, fl.hp + (Config.FlagRepairAmt or 400))
	fl.burning = fl.hp < fl.maxHp * (Config.FlagBurnPct or 0.45)
	return true, nil
end

function AllianceTerritory.damageFlag(flagId, dmg, attackerAlly, isWarring)
	local fl = AllianceTerritory.flags[flagId]
	if not fl or fl.destroyed then
		return false, "Флаг не найден"
	end
	if fl.ally == attackerAlly then
		return false, "Нельзя атаковать флаг своего альянса"
	end
	if not isWarring then
		return false, "Между альянсами нет войны"
	end
	if type(dmg) ~= "number" or dmg ~= dmg or dmg <= 0 then
		return false, "Некорректный урон"
	end
	fl.hp = math.max(0, fl.hp - dmg)
	fl.burning = fl.hp > 0 and fl.hp < fl.maxHp * (Config.FlagBurnPct or 0.45)
	if fl.hp <= 0 then
		fl.destroyed = true
		local aid = fl.ally
		AllianceTerritory.flags[flagId] = nil
		AllianceTerritory.recompute(aid)
		return true, "destroyed"
	end
	return true, fl.burning and "burning" or "damaged"
end

function AllianceTerritory.damageHq(allyId, dmg, attackerAlly, isWarring)
	local hq = AllianceTerritory.hqs[allyId]
	if not hq or hq.destroyed then
		return false, "Штаб не найден"
	end
	if allyId == attackerAlly then
		return false, "Нельзя атаковать свой штаб"
	end
	if not isWarring then
		return false, "Между альянсами нет войны"
	end
	if type(dmg) ~= "number" or dmg ~= dmg or dmg <= 0 then
		return false, "Некорректный урон"
	end
	hq.hp = math.max(0, hq.hp - dmg)
	hq.burning = hq.hp > 0 and hq.hp < hq.maxHp * (Config.FlagBurnPct or 0.45)
	if hq.hp <= 0 then
		hq.destroyed = true
		AllianceTerritory.hqs[allyId] = nil
		AllianceTerritory.recompute(allyId)
		return true, "destroyed"
	end
	return true, hq.burning and "burning" or "damaged"
end

---------------------------------------------------------------- ШАГ СИМУЛЯЦИИ

function AllianceTerritory.tick(dt)
	local needRecompute = {}
	for aid, hq in pairs(AllianceTerritory.hqs) do
		if not hq.built then
			hq.buildLeft = math.max(0, hq.buildLeft - dt)
			if hq.buildLeft <= 0 then
				hq.built = true
				needRecompute[aid] = true
			end
		end
	end
	for _, fl in pairs(AllianceTerritory.flags) do
		if not fl.built then
			fl.buildLeft = math.max(0, fl.buildLeft - dt)
			if fl.buildLeft <= 0 then
				fl.built = true
				needRecompute[fl.ally] = true
			end
		end
	end
	for aid in pairs(needRecompute) do
		AllianceTerritory.recompute(aid)
	end

	-- Доход особых ресурсных точек альянса в локальную казну
	local pad = Config.AllyNodeRadius or 24
	for _, an in ipairs(AllianceTerritory.allyNodes) do
		local owner = AllianceTerritory.ownerAt(an.x, an.z, pad)
		an.ownerAlly = owner
		if owner ~= 0 then
			local tr = ensureTreasury(owner)
			tr[an.t] = tr[an.t] + (an.ratePerMin / 60) * dt
		end
	end
end

function AllianceTerritory.snapshot()
	local hqs, flags, allyNodes = {}, {}, {}
	for _, hq in pairs(AllianceTerritory.hqs) do
		hqs[#hqs + 1] = {
			id = hq.id,
			ally = hq.ally,
			x = hq.x,
			z = hq.z,
			hp = math.floor(hq.hp + 0.5),
			maxHp = hq.maxHp,
			buildLeft = math.floor(hq.buildLeft + 0.5),
			built = hq.built,
			active = hq.active,
			burning = hq.burning,
			color = hq.color,
			r = Config.HqRadius or 128,
		}
	end
	for _, fl in pairs(AllianceTerritory.flags) do
		flags[#flags + 1] = {
			id = fl.id,
			ally = fl.ally,
			x = fl.x,
			z = fl.z,
			hp = math.floor(fl.hp + 0.5),
			maxHp = fl.maxHp,
			buildLeft = math.floor(fl.buildLeft + 0.5),
			built = fl.built,
			active = fl.active,
			burning = fl.burning,
			color = fl.color,
			r = Config.FlagRadius or 96,
		}
	end
	for _, an in ipairs(AllianceTerritory.allyNodes) do
		allyNodes[#allyNodes + 1] = {
			id = an.id,
			t = an.t,
			x = an.x,
			z = an.z,
			ownerAlly = an.ownerAlly,
			ratePerMin = an.ratePerMin,
		}
	end
	return { hqs = hqs, flags = flags, allyNodes = allyNodes }
end

return AllianceTerritory
