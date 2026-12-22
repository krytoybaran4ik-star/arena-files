--[[
	Blockdoms — мировая симуляция (ServerScriptService/Server/Match).
	Все игроки делят одну карту: цитадель мира, лагеря варваров, ресурсы, налёты, события и войны.
	• Походы: выход из города → прибытие → бой / сбор / возвращение.
	• Войны: игроки объявляют войну друг другу; походы на чужой город бьются с гарнизоном, стеной и башнями.
	  Победа: добыча (часть ресурсов) и урон Ратуше. Очки войны решают, кто выиграл за срок войны.
	• Совместный штурм: походы на одну цель бьются вместе, союзники получают бонус урона.
	• Дуэли за ресурсы: чужой поход приходит к тому же ресурсу → бой за добычу.
	• Налёты: отряды врага из цитадели к городам игроков.
	• Учёт потерь: дробные потери копятся и переходят в целые без потерь (carry), см. settleLoss.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Battle = require(Shared:WaitForChild("Battle"))
local City = require(Shared:WaitForChild("City"))
local MapData = require(Shared:WaitForChild("MapData"))
local Session = require(script.Parent:WaitForChild("Session"))
local Progress = require(script.Parent:WaitForChild("Progress"))
local Social = require(script.Parent:WaitForChild("Social"))
local Territory = require(script.Parent:WaitForChild("Territory"))
local AllianceTerritory = require(script.Parent:WaitForChild("AllianceTerritory"))
local Altars = require(script.Parent:WaitForChild("Altars"))
local FieldBattles = require(script.Parent:WaitForChild("FieldBattles"))
local Gates = require(script.Parent:WaitForChild("Gates"))

local Match = {}
Match.AllianceTerritory = AllianceTerritory
Match.Altars = Altars
Match.FieldBattles = FieldBattles
Match.Gates = Gates
local TYPES = Config.TroopOrder
local RES = Config.Res
local NODE_KINDS = { "food", "wood", "stone", "gold", "food", "wood", "stone", "gold", "food", "wood", "stone", "gold", "food", "wood" }

local S = {
	t = 0,
	wl = 1,
	nextId = 1,
	map = nil,
	camps = {},
	campRespawn = {},
	postRespawn = {},
	nodes = {},
	marches = {},
	raids = {},
	battles = {},
	defending = {}, -- uid -> true, если город сейчас под ударом (стены и Ратуша не восстанавливаются)
	wars = {},
	fx = {},
	fort = nil,
	fortRespawn = nil,
	event = nil,
	forgeOn = false,
	nextEvent = 420,
	nextRaid = 260,
}
Match.S = S
local rng
local retreat, homeMarch, killMarch, endBattle, arrive, endWar

---------------------------------------------------------------- помощники

local function newId()
	S.nextId = S.nextId + 1
	return S.nextId
end

local function dist(ax, az, bx, bz)
	return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

local function count(t)
	return Battle.count(t)
end

local function zero()
	return Battle.zero()
end

local function copyCounts(t)
	return { inf = t.inf or 0, arc = t.arc or 0, cav = t.cav or 0, siege = t.siege or 0 }
end

local function copyList(list)
	local out = {}
	for i, v in ipairs(list) do
		out[i] = v
	end
	return out
end

local function emptyRes()
	return { food = 0, wood = 0, stone = 0, gold = 0 }
end

local function sumRes(r)
	local n = 0
	for _, k in ipairs(RES) do
		n = n + (r[k] or 0)
	end
	return n
end

local function mix(total, shares)
	local t = zero()
	for k, v in pairs(shares) do
		t[k] = math.floor(total * v)
	end
	return t
end

local function diffCounts(pre, now)
	local out = zero()
	for _, k in ipairs(TYPES) do
		out[k] = math.max(0, (pre[k] or 0) - (now[k] or 0))
	end
	return out
end

local function addLost(e, lost)
	e.lost = e.lost or zero()
	for _, k in ipairs(TYPES) do
		e.lost[k] = e.lost[k] + (lost[k] or 0)
	end
end

local function fxPush(e)
	if #S.fx < 150 then
		S.fx[#S.fx + 1] = e
	end
end

local function eventOn(key)
	return S.event ~= nil and S.event.key == key
end

local function removeFrom(list, v)
	for i = #list, 1, -1 do
		if list[i] == v then
			table.remove(list, i)
			return true
		end
	end
	return false
end

local function findById(list, id)
	for _, o in ipairs(list) do
		if o.id == id then
			return o
		end
	end
	return nil
end

local function findCmd(id)
	for _, c in ipairs(Config.Commanders) do
		if c.id == id then
			return c
		end
	end
	return nil
end

local function homeOf(uid)
	local rt = Session.rtOf(uid)
	return rt and Session.plots[rt.plot] or nil
end

local function marchesOf(uid)
	local out = {}
	for _, m in ipairs(S.marches) do
		if m.uid == uid then
			out[#out + 1] = m
		end
	end
	return out
end

function Match.busy(uid, cmdId)
	for _, m in ipairs(S.marches) do
		if m.uid == uid and m.cmd == cmdId then
			return true
		end
	end
	return false
end

local function nearCity(x, z, r)
	for _, pl in ipairs(Session.plots) do
		if dist(pl.x, pl.z, x, z) < r then
			return true
		end
	end
	if S.fort and dist(S.fort.x, S.fort.z, x, z) < r then
		return true
	end
	return false
end

local function weight(kind)
	if kind == "fort" then
		return 2
	elseif kind == "pvp" then
		return 1.5
	end
	return 1
end

-- Очки войны: w.pts[uid]
-- Сколько активных войн у игрока (как атакующий и как защитник)
local function warCount(uid)
	local n = 0
	for _, w in ipairs(S.wars) do
		if w.a == uid or w.b == uid then
			n = n + 1
		end
	end
	return n
end

local function warOf(a, b)
	for _, w in ipairs(S.wars) do
		if (w.a == a and w.b == b) or (w.a == b and w.b == a) then
			return w
		end
	end
	return nil
end

--[[
	Можно ли нападать на город игрока b с города игрока a. Решает дипломатия:
	• союзники (один альянс или союз) — нападать нельзя никогда;
	• личная война игроков — можно;
	• война альянсов (любой участник атакует любого участника вражеского альянса) — можно;
	• иначе — нельзя.
]]
-- fresh = true требует прямого подтверждения дипломатии в DataStore (при отправке и начале боя)
function Match.canAttack(a, b, fresh)
	if a == b then
		return false
	end
	local target = Session.get(b)
	if target and os.time() < (target.protectUntil or 0) then
		return false
	end
	local okRel, state = Social.confirmPlayers(a, b, fresh)
	if not okRel then
		return false
	end
	if state == "allied" then
		return false
	end
	if warOf(a, b) then
		return true
	end
	return state == "war"
end

--[[
	Можно ли атаковать региональную крепость (лагерь с флагом post).
	• нейтральная крепость — может любой;
	• своя крепость или крепость своего альянса — нельзя;
	• крепость союзного альянса — нельзя;
	• крепость вражеского альянса — только при подтверждённой активной войне альянсов (или личной войне с владельцем);
	• крепость одиночки (без альянса) — только при личной войне с владельцем.
	При невозможности подтвердить дипломатию (сбой DataStore) новое нападение безопасно отклоняется.
]]
function Match.canAttackPost(uid, c, fresh)
	if not c or not c.post then
		return true, nil
	end
	local reg = Territory.region(c.region)
	if not reg or reg.owner == 0 then
		return true, nil
	end
	if reg.owner == uid then
		return false, "Это ваша собственная крепость"
	end
	local myA = Social.allyOf(uid)
	if reg.ally ~= 0 then
		if myA == reg.ally then
			return false, "Это крепость вашего альянса"
		end
		if myA ~= 0 then
			local okRel, rel = Social.confirmRelation(myA, reg.ally, fresh)
			if not okRel then
				return false, "Не удалось подтвердить дипломатию: сервер занят, попробуйте позже"
			end
			if rel == "allied" then
				return false, "Это крепость союзного альянса"
			end
			if rel == "war" then
				return true, nil
			end
		end
		if warOf(uid, reg.owner) then
			return true, nil
		end
		return false, "Для нападения на крепость альянса нужна активная война альянсов"
	end
	local okP, relP = Social.confirmPlayers(uid, reg.owner, fresh)
	if not okP then
		return false, "Не удалось подтвердить дипломатию: сервер занят, попробуйте позже"
	end
	if relP == "allied" then
		return false, "Это крепость вашего союзника"
	end
	if warOf(uid, reg.owner) then
		return true, nil
	end
	return false, "Крепость принадлежит игроку: нужна личная война с владельцем"
end

function Match.attackRefusal(a, b, fresh)
	local okRel, state = Social.confirmPlayers(a, b, fresh)
	if not okRel then
		return "Не удалось подтвердить дипломатию: сервер занят, попробуйте позже"
	end
	if state == "allied" then
		return "Союзников нельзя атаковать"
	end
	local atWar = warOf(a, b) or state == "war"
	if not atWar then
		return "Нападать можно только на врага: объявите войну игроку или альянсу"
	end
	local target = Session.get(b)
	if target and os.time() < (target.protectUntil or 0) then
		return "Этот город под защитой новичка"
	end
	return "Нападать можно только на врага: объявите войну игроку или альянсу"
end

local function warPoints(a, b, n)
	local w = warOf(a, b)
	if w then
		w.pts[a] = (w.pts[a] or 0) + n
	end
end

-- Сохраняет потери с учётом дробей: целые части уходят в госпиталь/гибель, остаток — в carry профиля
local function settleLoss(p, lost)
	if not p then
		return
	end
	p.carry = p.carry or zero()
	local whole = zero()
	for _, k in ipairs(TYPES) do
		local v = (lost[k] or 0) + (p.carry[k] or 0)
		whole[k] = math.floor(v)
		p.carry[k] = v - whole[k]
	end
	City.applyLosses(p, whole)
end

local function pendOf(p)
	p.pend = p.pend or zero()
	return p.pend
end

local function flushPending(p)
	if p and p.pend then
		settleLoss(p, p.pend)
		p.pend = zero()
	end
end

-- Множитель урона марша: командир, навык, академия, союзники, алтарь войны
local function marchMul(m, allies)
	local p = Session.get(m.uid)
	local lv = p and p.cmds[m.cmd] and p.cmds[m.cmd].lv or 1
	local acad = p and City.academyMul(p) or 1
	local sk = m.skillId and Config.Skills[m.skillId]
	local skAtk = sk and sk.atk or 1
	local altarAtk = Altars.bonusFor(Social.allyOf(m.uid)).atk
	return (1 + 0.03 * lv) * skAtk * acad * (1 + Config.allyBonus(allies)) * (1 + altarAtk)
end

local function alliesIn(list, e)
	local al = Social.info(e.uid)
	if not al then
		return 1
	end
	local uids = {}
	for _, x in ipairs(list) do
		if x.uid then
			uids[#uids + 1] = x.uid
		end
	end
	return math.max(1, Social.countIn(uids, al.id))
end

local function mulFor(list, e)
	if e.home then
		return City.academyMul(e)
	end
	if e.role == "march" then
		return marchMul(e, alliesIn(list, e))
	end
	return e.mulAtk or 1
end

local function takenMulFor(e)
	local base = e.mulTaken or 1
	if e.uid then
		local defB = Altars.bonusFor(Social.allyOf(e.uid)).def or 0
		if defB > 0 then
			return base / (1 + defB)
		end
	end
	return base
end

-- Участники для Battle.step: { troops, mulAtk, mulTaken, wallMul, ref }
local function sideOf(list)
	local out = {}
	for _, e in ipairs(list) do
		local tr = e.troops or e.home
		if tr and (count(tr) > 0.5 or (e.wall or 0) > 0.5) then
			out[#out + 1] = { troops = tr, mulAtk = mulFor(list, e), mulTaken = takenMulFor(e), wallMul = e.wallMul or 1, ref = e }
		end
	end
	return out
end

local function speedOf(m)
	local n = math.max(1, count(m.troops))
	return Config.MarchSpeed * (1 - 0.3 * m.troops.siege / n)
end

local function moveAlong(o, dt, speed)
	local step = speed * dt
	while step > 0 and o.pi <= #o.path do
		local pt = o.path[o.pi]
		local dx, dz = pt.x - o.x, pt.z - o.z
		local d = math.sqrt(dx * dx + dz * dz)
		if d <= step then
			o.x, o.z = pt.x, pt.z
			o.pi = o.pi + 1
			step = step - d
		else
			o.x = o.x + dx / d * step
			o.z = o.z + dz / d * step
			step = 0
		end
	end
	return o.pi > #o.path
end

---------------------------------------------------------------- спавн мира

local function spawnFort()
	local n = math.max(1, Session.count())
	local troops = mix(Config.fortTroops(S.wl, n), { inf = 0.35, arc = 0.25, cav = 0.2, siege = 0.2 })
	local wall = Config.fortWall(S.wl, n)
	if eventOn("forge") then
		wall = math.floor(wall * 1.5)
		S.forgeOn = true
	else
		S.forgeOn = false
	end
	local cx, cz = MapData.cellToWorld(S.map, S.map.center.i, S.map.center.j)
	S.fort = {
		id = newId(),
		role = "fort",
		lv = S.wl,
		troops = troops,
		init = copyCounts(troops),
		wall = wall,
		wallMax = wall,
		tower = Config.fortTower(S.wl),
		x = cx,
		z = cz,
		idle = 0,
		mulAtk = 1,
		mulTaken = 1,
		wallMul = 1,
	}
end

local function mapRadius()
	return S.map.n * S.map.tile / 2
end

local function spawnCamp()
	local mr = mapRadius()
	local rmin = math.floor(mr * 0.20)
	local rmax = math.floor(mr * 0.84)
	local x, z = MapData.randomSpot(S.map, rng, rmin, rmax, function(px, pz)
		return nearCity(px, pz, 76)
	end)
	if not x then
		return
	end
	local lv = Util.clamp(S.wl + rng:NextInteger(-1, 1), 1, 99)
	local troops = mix(Config.campTroops(lv), { inf = 0.5, arc = 0.3, cav = 0.2 })
	local wall = Config.campWall(lv)
	S.camps[#S.camps + 1] = {
		id = newId(),
		role = "camp",
		lv = lv,
		troops = troops,
		init = copyCounts(troops),
		wall = wall,
		wallMax = wall,
		tower = 0,
		x = x,
		z = z,
		idle = 0,
		mulAtk = 1,
		mulTaken = 1,
		wallMul = 1,
	}
end

-- Выбор уровня богатства узла (common / rich / rare) по весам из Config.NodeTiers
local function rollNodeTier()
	local tiers = Config.NodeTiers
	if not tiers then
		return "common", 1.0, 1.0, Config.NodeRespawn or 150
	end
	local wC = tiers.common.weight or 60
	local wR = tiers.rich.weight or 28
	local wRa = tiers.rare.weight or 12
	local roll = rng:NextInteger(1, wC + wR + wRa)
	local key = roll <= wC and "common" or (roll <= wC + wR and "rich" or "rare")
	local d = tiers[key]
	return key, d.mul or 1.0, d.rateMul or 1.0, d.respawn or 150
end

local function nodeTooClose(px, pz, minSpacing)
	local s2 = minSpacing * minSpacing
	for _, nd in ipairs(S.nodes) do
		local dx, dz = px - nd.x, pz - nd.z
		if dx * dx + dz * dz < s2 then
			return true
		end
	end
	return false
end

local function spawnNode(kind, sectorIdx, sectorTotal)
	local mr = mapRadius()
	local rmin = math.floor(mr * 0.16)
	local rmax = math.floor(mr * 0.88)
	local cityClear = Config.NodeCityClear or 48
	local minSpace = Config.NodeMinSpacing or 44
	local x, z = nil, nil
	-- Если задан сектор — равномерно распределяем по 16 углам/регионам без пустых зон
	if sectorIdx and sectorTotal and sectorTotal > 0 then
		local cx, cz = MapData.cellToWorld(S.map, S.map.center.i, S.map.center.j)
		local a0 = ((sectorIdx - 1) / sectorTotal) * math.pi * 2
		local aSpan = (math.pi * 2) / sectorTotal
		for _ = 1, 60 do
			local a = a0 + rng:NextNumber() * aSpan
			local r = rmin + rng:NextNumber() * (rmax - rmin)
			local tx, tz = cx + math.cos(a) * r, cz + math.sin(a) * r
			local i, j = MapData.worldToCell(S.map, tx, tz)
			if MapData.passable(S.map, i, j) and MapData.tileAt(S.map, i, j) ~= MapData.ROAD then
				local wx, wz = MapData.cellToWorld(S.map, i, j)
				if not nearCity(wx, wz, cityClear) and not nodeTooClose(wx, wz, minSpace) then
					x, z = wx, wz
					break
				end
			end
		end
	end
	if not x then
		x, z = MapData.randomSpot(S.map, rng, rmin, rmax, function(px, pz)
			local i, j = MapData.worldToCell(S.map, px, pz)
			if MapData.tileAt(S.map, i, j) == MapData.ROAD then
				return true
			end
			return nearCity(px, pz, cityClear) or nodeTooClose(px, pz, minSpace * 0.85)
		end)
	end
	if not x then
		return
	end
	local tier, amtMul, rateMul, respawn = rollNodeTier()
	local amount = math.floor(Config.nodeAmount(kind, S.wl) * amtMul)
	S.nodes[#S.nodes + 1] = {
		id = newId(),
		t = kind,
		tier = tier,
		rateMul = rateMul,
		respawn = respawn,
		x = x,
		z = z,
		a = amount,
		m = amount,
		cool = 0,
	}
end

-- Крепость региона: усиленный лагерь, за захват которого даётся территория
local function spawnPostCamp(level, regionId)
	local post = Territory.spawnPost(S.map, rng, Util.clamp(level, 1, 99), regionId, Session.plots)
	if not post then
		return nil
	end
	local campId = newId()
	post.id = campId
	local lv = post.lv
	local troops = mix(Config.campTroops(lv) * Config.PostTroopMul, { inf = 0.4, arc = 0.3, cav = 0.2, siege = 0.1 })
	local wall = math.floor(Config.campWall(lv) * Config.PostWallMul)
	local camp = {
		id = campId,
		role = "camp",
		post = true,
		region = post.region,
		lv = lv,
		troops = troops,
		init = copyCounts(troops),
		wall = wall,
		wallMax = wall,
		tower = Config.towerDps(math.max(1, lv - 2)),
		x = post.x,
		z = post.z,
		idle = 0,
		mulAtk = 1,
		mulTaken = 1,
		wallMul = 1,
	}
	S.camps[#S.camps + 1] = camp
	return camp
end

function Match.init(map, random)
	S.map = map
	rng = random
	S.fx = {}
	spawnFort()
	-- Масштабируем число лагерей, жил и крепостей под размер карты
	-- На Tarveld30: 18 лагерей / 80 жил (40 равных стартовых + 30 богатых срединных + 10 редких в кратере) / 8 крепостей / 30 проходов
	local isLarge = #map.cities >= 20
	local isTarveld = (map.profile == "tarveld30")
	local campCount = isLarge and 18 or 6
	local postCount = isLarge and 8 or 4
	if isTarveld then
		Gates.init(map)
	else
		Gates.list = {}
		Gates.byId = {}
	end
	for _ = 1, campCount do
		spawnCamp()
	end
	if isTarveld then
		-- Вспомогательный спавнер узла внутри конкретной провинции Tarveld30
		local function spawnNodeInProvince(kind, pid, forcedTier)
			local tiers = Config.NodeTiers or {}
			local tierKey = forcedTier or "common"
			local d = tiers[tierKey] or { mul = 1.0, rateMul = 1.0, respawn = 150 }
			local prov = map.provincesById and map.provincesById[pid]
			if not prov then return end
			local cityClear = Config.NodeCityClear or 48
			local minSpace = Config.NodeMinSpacing or 44
			local rmin, rmax, a0, aSpan
			if prov.ring == 1 then
				rmin, rmax = map.layout.R2 + 28, map.layout.R_EDGE - 60
				a0, aSpan = math.rad(prov.angle - 14), math.rad(28)
			elseif prov.ring == 2 then
				rmin, rmax = map.layout.R1 + 28, map.layout.R2 - 28
				a0, aSpan = math.rad(prov.angle - 28), math.rad(56)
			else
				rmin, rmax = 42, map.layout.R1 - 28
				a0, aSpan = 0, math.pi * 2
			end
			local x, z = nil, nil
			for attempt = 1, 140 do
				local a = a0 + rng:NextNumber() * aSpan
				local r = rmin + rng:NextNumber() * (rmax - rmin)
				local tx, tz = math.cos(a) * r, math.sin(a) * r
				local i, j = MapData.worldToCell(map, tx, tz)
				local k = (j - 1) * map.n + i
				local spacing = (attempt > 90) and (minSpace * 0.65) or minSpace
				if MapData.passable(map, i, j, { ignoreGates = true })
					and MapData.tileAt(map, i, j) ~= MapData.ROAD
					and not (map.gateByCell and map.gateByCell[k])
					and (not map.provCells or map.provCells[k] == pid) then
					local wx, wz = MapData.cellToWorld(map, i, j)
					if not nearCity(wx, wz, cityClear) and not nodeTooClose(wx, wz, spacing) then
						x, z = wx, wz
						break
					end
				end
			end
			if not x then return end
			local amount = math.floor(Config.nodeAmount(kind, S.wl) * (d.mul or 1.0))
			S.nodes[#S.nodes + 1] = {
				id = newId(),
				t = kind,
				tier = tierKey,
				rateMul = d.rateMul or 1.0,
				respawn = d.respawn or 150,
				provinceId = pid,
				x = x,
				z = z,
				a = amount,
				m = amount,
				cool = 0,
			}
		end
		-- 10 стартовых провинций: ровно по 1 еде, 1 дереву, 1 камню, 1 золоту (40 честных узлов!)
		for pid = 0, 9 do
			for _, kind in ipairs(RES) do
				spawnNodeInProvince(kind, pid, "common")
			end
		end
		-- 5 срединных провинций: по 6 более ценных узлов с биомным уклоном (30 узлов rich/rare!)
		local midBonus = { [10] = "stone", [11] = "gold", [12] = "food", [13] = "wood", [14] = "wood" }
		for pid = 10, 14 do
			local seq = { "food", "wood", "stone", "gold", midBonus[pid] or "gold", "gold" }
			for idx, kind in ipairs(seq) do
				spawnNodeInProvince(kind, pid, idx >= 5 and "rare" or "rich")
			end
		end
		-- Центральный кратер: 10 редких/богатых призовых узлов!
		for idx = 1, 10 do
			local kind = RES[((idx - 1) % #RES) + 1]
			spawnNodeInProvince(kind, 15, idx <= 6 and "rare" or "rich")
		end
	elseif isLarge then
		local perType = Config.NodeCountPerTypeLarge or 18
		for round = 1, perType do
			for _, kind in ipairs(RES) do
				local sector = ((round - 1) % 16) + 1
				spawnNode(kind, sector, 16)
			end
		end
	else
		for _, kind in ipairs(NODE_KINDS) do
			spawnNode(kind)
		end
	end
	Territory.init(map, rng)
	Altars.init(map)
	AllianceTerritory.init(map, rng, Session.plots, Altars)
	for _ = 1, postCount do
		spawnPostCamp(S.wl + 2)
	end
	Session.territory = {
		ofAlliance = function(allyId)
			return Territory.ofAlliance(allyId)
		end,
	}
end

---------------------------------------------------------------- события и возрождение

-- Запуск мирового события (используется и таймером, и тестами)
local function startEvent(def)
	S.event = { key = def.key, name = def.name, text = def.text, left = def.dur }
	if def.key == "forge" and S.fort and not S.forgeOn then
		S.fort.wall = S.fort.wall * 1.5
		S.fort.wallMax = S.fort.wallMax * 1.5
		S.forgeOn = true
	end
	Session.announce("Событие: " .. def.name .. ". " .. def.text, "warn")
	S.nextEvent = S.t + def.dur + rng:NextInteger(200, 360)
end

function Match.startEvent(key)
	for _, def in ipairs(Config.WorldEvents) do
		if def.key == key then
			startEvent(def)
			return true
		end
	end
	return false
end

local function endEvent()
	local ev = S.event
	S.event = nil
	-- закалка цитадели действует только на время события: возвращаем стену к базовой прочности
	if S.forgeOn and S.fort then
		S.fort.wallMax = S.fort.wallMax / 1.5
		S.fort.wall = math.min(S.fort.wall, S.fort.wallMax)
	end
	S.forgeOn = false
	Session.announce("Событие «" .. ev.name .. "» завершилось", "info")
end

local function updateEvents(dt)
	local ev = S.event
	if ev then
		ev.left = ev.left - dt
		if ev.left <= 0 then
			endEvent()
		end
		return
	end
	if S.t >= S.nextEvent and Session.count() > 0 then
		startEvent(Config.WorldEvents[rng:NextInteger(1, #Config.WorldEvents)])
	end
end

local function respawns()
	if not S.fort and S.fortRespawn and S.t >= S.fortRespawn then
		S.fortRespawn = nil
		spawnFort()
		Session.announce("Цитадель мира восстановлена: уровень " .. S.wl, "warn")
	end
	for i = #S.campRespawn, 1, -1 do
		if S.t >= S.campRespawn[i] then
			table.remove(S.campRespawn, i)
			spawnCamp()
		end
	end
	for i = #S.postRespawn, 1, -1 do
		local e = S.postRespawn[i]
		if S.t >= e.t then
			table.remove(S.postRespawn, i)
			Territory.respawnAt[e.region] = nil
			spawnPostCamp(S.wl + 2, e.region)
			Session.announce("Крепость региона восстановлена — её можно захватить снова", "info")
		end
	end
	for _, nd in ipairs(S.nodes) do
		if nd.a <= 0 and S.t >= nd.cool then
			nd.a = nd.m
		end
	end
end

-- Цитадель медленно восстанавливает гарнизон и стену, если её не штурмуют
local function fortRegen(dt)
	local f = S.fort
	if not f then
		return
	end
	f.idle = f.idle + dt
	if f.idle < 20 then
		return
	end
	local k = 0.01 * dt / 10
	for _, t in ipairs(TYPES) do
		f.troops[t] = math.min(f.init[t], f.troops[t] + f.init[t] * k)
	end
	f.wall = math.min(f.wallMax, f.wall + f.wallMax * 0.03 * dt / 10)
end

---------------------------------------------------------------- экономика игроков

local function economy(dt)
	for _, p in ipairs(Session.online()) do
		for _, ev in ipairs(City.tick(p, dt)) do
			local msgs = {}
			if ev.k == "built" then
				Session.notify(p.uid, Config.Buildings[ev.t].name .. " готово: уровень " .. ev.lv, "good")
				msgs = Progress.onBuilt(p, ev)
			elseif ev.k == "trained" then
				Session.notify(p.uid, "Обучено: " .. ev.n .. " " .. Config.Troops[ev.troop].name, "info")
				msgs = Progress.onTrained(p, ev.n)
			end
			for _, m in ipairs(msgs) do
				Session.notify(p.uid, m.text, m.kind)
			end
		end
		-- бонус за захваченные регионы и алтарь процветания
		local allyId = Social.allyOf(p.uid)
		local tb = Territory.bonusFor(p.uid, allyId)
		local ab = Altars.bonusFor(allyId)
		local extraMul = (tb.mult - 1) + (ab.prod or 0)
		if extraMul > 0 then
			local cap = City.cap(p)
			local rates = City.rates(p)
			for _, k in ipairs(RES) do
				if rates[k] > 0 and p.res[k] < cap then
					p.res[k] = math.min(cap, p.res[k] + rates[k] * extraMul * dt)
				end
			end
		end
		-- во время осады стены и Ратуша не восстанавливаются
		if not S.defending[p.uid] then
			local maxHp = Config.hallHp(City.hall(p))
			if p.hallHp < maxHp then
				p.hallHp = math.min(maxHp, p.hallHp + maxHp * 0.002 * dt)
			end
			local wmax = Config.wallHp(City.wallLv(p))
			if wmax > 0 and p.wallHp < wmax then
				p.wallHp = math.min(wmax, p.wallHp + wmax * 0.01 * dt)
			end
		end
	end
end

---------------------------------------------------------------- походы: возвращение и потери

local function removeMarch(m)
	removeFrom(S.marches, m)
end

homeMarch = function(m)
	removeMarch(m)
	local p = Session.get(m.uid)
	if not p then
		return
	end
	for _, k in ipairs(TYPES) do
		p.home[k] = p.home[k] + m.troops[k]
	end
	settleLoss(p, m.lost or zero())
	City.addRes(p, m.cargo)
	local got = sumRes(m.cargo)
	if got >= 1 then
		Session.notify(m.uid, "Добыча с похода: +" .. Util.fmt(got), "good")
	end
end

killMarch = function(m)
	removeMarch(m)
	local p = Session.get(m.uid)
	if p then
		settleLoss(p, m.lost or zero())
	end
	local cmd = findCmd(m.cmd)
	Session.notify(m.uid, "Поход «" .. (cmd and cmd.name or "?") .. "» погиб в бою", "warn")
end

retreat = function(m)
	m.st = "back"
	m.battle = nil
	m.interceptId = nil
	m.reinforceBattleId = nil
	m.siegeFlagId = nil
	m.siegeHqId = nil
	m.altarId = nil
	if m.garrisonGateId then
		local gg = Gates.find(m.garrisonGateId)
		if gg then Gates.removeGarrison(gg, m) end
		m.garrisonGateId = nil
	end
	m.captureGateId = nil
	local pl = homeOf(m.uid)
	local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(m.uid), alliesByAid) or nil
	local path = pl and MapData.path(S.map, m.x, m.z, pl.x, pl.z, gateCtx)
	if not path and pl and S.map and S.map.profile == "tarveld30" then
		-- Аварийный возврат домой, если ворота закрылись за спиной отступающего отряда
		path = MapData.path(S.map, m.x, m.z, pl.x, pl.z, { ignoreGates = true })
	end
	if not path then
		homeMarch(m)
		return
	end
	m.path = path
	m.pi = 2
end

local function setFight(m, b)
	m.st = "fight"
	m.battle = b
	m.dealt = 0
	m.rage = m.rage or 0
end

---------------------------------------------------------------- бои: общие правила

-- Цель боя: лагерь/цитадель/алтарь/проход/гарнизон ворот — сама сущность; город/налёт — профиль защитника
local function defenderOf(b)
	if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" or b.kind == "gate_garrison" then
		return b.ent
	end
	return Session.get(b.defUid)
end

local function wallOf(b, def)
	if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" or b.kind == "gate_garrison" then
		return def.wall or 0
	end
	return def.wallHp or 0
end

local function setWall(b, def, v)
	if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" or b.kind == "gate_garrison" then
		def.wall = v
	else
		def.wallHp = v
	end
end

local function towerOf(b, def)
	if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" or b.kind == "gate_garrison" then
		return def.tower or 0
	end
	return Config.towerDps(City.towerLv(def))
end

local function defTroops(def)
	return def.troops or def.home
end

local function findBattle(kind, key)
	for _, b in ipairs(S.battles) do
		if b.kind == kind and b.key == key then
			return b
		end
	end
	return nil
end

local function joinOrStart(kind, key, ent, m, pos)
	local b = findBattle(kind, key)
	if b then
		b.A[#b.A + 1] = m
	else
		b = {
			id = newId(),
			kind = kind,
			key = key,
			ent = ent,
			defUid = (kind == "city") and key or nil,
			A = { m },
			B = {},
			x = pos.x,
			z = pos.z,
			t = 0,
			fxClock = 0,
			limit = Config.Limit[kind] or Config.Limit.gate or 150,
			spoil = emptyRes(),
			done = false,
		}
		S.battles[#S.battles + 1] = b
	end
	setFight(m, b)
end

-- Оценка окончания боя по состоянию защитника и атакующих
local function evaluate(b, def)
	local defN = count(defTroops(def))
	local wall = wallOf(b, def)
	if defN <= 0.5 and wall <= 0.5 then
		if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" then
			return "destroyed"
		end
		return "breached"
	end
	if #b.A == 0 then
		if b.kind == "camp" or b.kind == "fort" or b.kind == "altar" or b.kind == "gate" then
			return "failed"
		end
		return "repelled"
	end
	if b.t >= b.limit then
		return "timeout"
	end
	return nil
end

-- Удаляет погибших атакующих и помечает налётчиков
local function removeDead(b)
	for i = #b.A, 1, -1 do
		local a = b.A[i]
		if count(a.troops) <= 0.5 then
			table.remove(b.A, i)
			a.battle = nil
			if a.role == "march" then
				killMarch(a)
			else
				a.dead = true
			end
		end
	end
end

-- Единая функция начисления вклада, убийств, очков, опыта (xpMul) и ярости навыков командира.
-- Используется и обычными сражениями (xpMul = 1), и открытыми полевыми боями (xpMul = Config.FieldXpPerKill).
local function alliesByAid(a, b)
	return a ~= 0 and b ~= 0 and Social.relation(a, b) == "allied"
end

local function rewardSide(A, dealtArr, killedB, dt, kind, xpMul)
	local dealtSum = 0
	for _, v in ipairs(dealtArr or {}) do
		dealtSum = dealtSum + v
	end
	local xm = xpMul or 1
	for i, a in ipairs(A) do
		local e = a.ref
		local dealt = (dealtArr and dealtArr[i]) or 0
		local share = dealtSum > 0 and dealt / dealtSum or 0
		e.dealt = (e.dealt or 0) + dealt
		if e.role == "march" or e.cmd then
			local owner = Session.get(e.uid)
			local kills = killedB * share
			e.kills = (e.kills or 0) + kills
			if owner then
				owner.stats.kills = (owner.stats.kills or 0) + kills
				owner.score = owner.score + kills * weight(kind)
				Progress.addCmdXp(owner, e.cmd, kills * xm)
			end
			if not e.skillId then
				e.rage = (e.rage or 0) + dt * (4 + 20 * share)
				if e.rage >= 100 then
					Match.castSkill(e)
				end
			end
		end
	end
end

local function rewardKills(A, r, killedB, dt, kind)
	rewardSide(A, r.dealtA, killedB, dt, kind, 1)
end

-- Шаг боя с укреплениями: лагерь, цитадель, город игрока, налёт
local function stepSiege(b, dt)
	b.t = b.t + dt
	b.fxClock = b.fxClock + dt
	local def = defenderOf(b)
	if not def then
		endBattle(b, "gone")
		return
	end
	if b.kind == "city" and b.A[1] then
		b.atkUid = b.A[1].uid
	end
	if b.kind == "city" then
		-- война могла закончиться: атакующие без войны отступают
		local hadAtk = #b.A > 0
		local revoked = false
		for i = #b.A, 1, -1 do
			local a = b.A[i]
			if not Match.canAttack(a.uid, b.key) then
				table.remove(b.A, i)
				a.battle = nil
				revoked = true
				retreat(a)
			end
		end
		if hadAtk and revoked and #b.A == 0 then
			endBattle(b, "cancelled")
			return
		end
		S.defending[b.key] = true
	end
	if b.kind == "camp" and b.ent and b.ent.post then
		-- война могла закончиться или заключён союз: незаконное нападение прекращается
		local hadAtk = #b.A > 0
		local revoked = false
		for i = #b.A, 1, -1 do
			local a = b.A[i]
			local okPost = Match.canAttackPost(a.uid, b.ent)
			if not okPost then
				table.remove(b.A, i)
				a.battle = nil
				revoked = true
				Session.notify(a.uid, "Штурм крепости прекращён: право на нападение утрачено", "warn")
				retreat(a)
			end
		end
		if hadAtk and revoked and #b.A == 0 then
			endBattle(b, "cancelled")
			return
		end
	end
	-- пока по цели идёт бой, она не восстанавливает войска и стены
	if b.kind == "camp" or b.kind == "fort" then
		b.ent.idle = 0
	end
	local A = sideOf(b.A)
	local B = sideOf({ def })
	if #A > 0 then
		local wall0 = wallOf(b, def)
		local tower = towerOf(b, def)
		local pre, preB = {}, {}
		for i, a in ipairs(A) do
			pre[i] = copyCounts(a.troops)
		end
		for i, d in ipairs(B) do
			preB[i] = copyCounts(d.troops)
		end
		local r = Battle.step(A, B, dt, { wall = wall0, tower = tower })
		if b.kind == "altar" then
			Altars.syncGuard(def)
		elseif b.kind == "gate" then
			Gates.syncGuard(def)
		end
		setWall(b, def, r.wall)
		if wall0 > 0.5 and r.wall <= 0.5 then
			fxPush({ k = "boom", x = b.x, z = b.z, s = 2 })
		end
		for i, a in ipairs(A) do
			addLost(a.ref, diffCounts(pre[i], a.troops))
		end
		for i, d in ipairs(B) do
			local lost = diffCounts(preB[i], d.troops)
			if def.home then
				local pend = pendOf(def)
				for _, k in ipairs(TYPES) do
					pend[k] = pend[k] + lost[k]
				end
			end
		end
		local killedB = 0
		for _, k in ipairs(r.killsB) do
			killedB = killedB + k
		end
		rewardKills(A, r, killedB, dt, b.kind)
		if b.fxClock >= Config.FxRate then
			b.fxClock = 0
			fxPush({ k = "hit", x = b.x, z = b.z, n = math.floor(killedB + 0.5) })
			if tower > 0 then
				fxPush({ k = "bolt", ax = b.x, az = b.z, bx = b.A[1] and b.A[1].x or b.x, bz = b.A[1] and b.A[1].z or b.z })
			end
		end
	end
	removeDead(b)
	local reason = evaluate(b, def)
	if reason then
		endBattle(b, reason)
	end
end

-- Бой за ресурс: походы игроков против походов соперников
local function stepPvp(b, dt)
	b.t = b.t + dt
	b.fxClock = b.fxClock + dt
	local A = sideOf(b.A)
	local B = sideOf(b.B)
	if #A > 0 and #B > 0 then
		local preA, preB = {}, {}
		for i, a in ipairs(A) do
			preA[i] = copyCounts(a.troops)
		end
		for i, d in ipairs(B) do
			preB[i] = copyCounts(d.troops)
		end
		local r = Battle.step(A, B, dt, { wall = 0, tower = 0 })
		for i, a in ipairs(A) do
			addLost(a.ref, diffCounts(preA[i], a.troops))
		end
		for i, d in ipairs(B) do
			addLost(d.ref, diffCounts(preB[i], d.troops))
		end
		local killedB = 0
		for _, k in ipairs(r.killsB) do
			killedB = killedB + k
		end
		rewardKills(A, r, killedB, dt, "pvp")
	end
	-- погибшие походы: защитники отдают добычу победителям
	for i = #b.B, 1, -1 do
		local d = b.B[i]
		if count(d.troops) <= 0.5 then
			table.remove(b.B, i)
			for _, k in ipairs(RES) do
				b.spoil[k] = b.spoil[k] + (d.cargo[k] or 0)
			end
			d.cargo = emptyRes()
			d.battle = nil
			killMarch(d)
		end
	end
	removeDead(b)
	if #b.A == 0 then
		endBattle(b, "b_wins")
	elseif #b.B == 0 then
		endBattle(b, "a_wins")
	elseif b.t >= b.limit then
		endBattle(b, "draw")
	end
end

-- Бой за стратегические ворота против РЕАЛЬНОГО защитного гарнизона владельца (Tarveld30).
-- Учитывает дипломатию, выход из альянса, башни ворот и НЕ меняет владельца мгновенно.
local function stepGateGarrison(b, dt)
	local g = b.ent
	if not g then
		endBattle(b, "cancelled")
		return
	end
	b.t = b.t + dt
	b.fxClock = b.fxClock + dt

	-- Актуализируем гарнизон (выход из альянса / разрыв союза / гибель)
	local evictedDef = Gates.pruneGarrison(g, function(u) return Social.allyOf(u) end, alliesByAid)
	for _, em in ipairs(evictedDef) do
		em.battle = nil
		Session.notify(em.uid, "Ваша армия покинула гарнизон прохода #" .. tostring(g.id), "info")
		retreat(em)
	end

	-- Актуализируем атакующих (если вступили в союз / вышли из альянса / стали владельцами)
	for i = #b.A, 1, -1 do
		local a = b.A[i]
		local aid = Social.allyOf(a.uid)
		local stillHostile = (aid ~= 0) and (g.ownerAlly == 0 or (aid ~= g.ownerAlly and not alliesByAid(aid, g.ownerAlly)))
		if not stillHostile or count(a.troops) <= 0.5 then
			table.remove(b.A, i)
			a.battle = nil
			if count(a.troops) <= 0.5 then
				killMarch(a)
			else
				Session.notify(a.uid, "Штурм прохода #" .. tostring(g.id) .. " прекращён: статус альянса изменился", "info")
				retreat(a)
			end
		end
	end

	if #b.A == 0 then
		endBattle(b, "defended")
		return
	end
	if #g.garrison == 0 then
		endBattle(b, "garrison_broken")
		return
	end

	local A = sideOf(b.A)
	local B = sideOf(g.garrison)
	local preA, preB = {}, {}
	for i, a in ipairs(A) do preA[i] = copyCounts(a.troops) end
	for i, d in ipairs(B) do preB[i] = copyCounts(d.troops) end

	local tower = (g.ownerAlly ~= 0 and (g.tower or 0)) or 0
	local r = Battle.step(A, B, dt, { wall = 0, tower = tower })
	for i, a in ipairs(A) do addLost(a.ref, diffCounts(preA[i], a.troops)) end
	for i, d in ipairs(B) do addLost(d.ref, diffCounts(preB[i], d.troops)) end

	local killedB, killedA = 0, 0
	for _, k in ipairs(r.killsB) do killedB = killedB + k end
	for _, k in ipairs(r.killsA) do killedA = killedA + k end
	rewardSide(A, r.dealtA, killedB, dt, "gate", 1)
	rewardSide(B, r.dealtB, killedA, dt, "gate", 1)

	if b.fxClock >= Config.FxRate then
		b.fxClock = 0
		fxPush({ k = "hit", x = g.x, z = g.z, n = math.floor(killedB + killedA + 0.5) })
		if tower > 0 and b.A[1] then
			fxPush({ k = "bolt", ax = g.x, az = g.z, bx = b.A[1].x, bz = b.A[1].z })
		end
	end

	-- Удаляем полностью разбитые армии с обеих сторон
	removeDead(b)
	for i = #g.garrison, 1, -1 do
		local d = g.garrison[i]
		if count(d.troops) <= 0.5 then
			table.remove(g.garrison, i)
			d.garrisonGateId = nil
			d.battle = nil
			killMarch(d)
		end
	end

	if #g.garrison == 0 then
		endBattle(b, "garrison_broken")
	elseif #b.A == 0 then
		endBattle(b, "defended")
	elseif b.t >= b.limit then
		endBattle(b, "timeout")
	end
end

---------------------------------------------------------------- бои: создание

local function setFightMarch(list, b)
	for _, m in ipairs(list) do
		setFight(m, b)
	end
end

local function startPvp(nd, m, rivals)
	local b = {
		id = newId(),
		kind = "pvp",
		key = nd.id,
		node = nd,
		A = { m },
		B = rivals,
		x = nd.x,
		z = nd.z,
		t = 0,
		fxClock = 0,
		limit = Config.Limit.pvp,
		spoil = emptyRes(),
		done = false,
	}
	S.battles[#S.battles + 1] = b
	setFight(m, b)
	setFightMarch(rivals, b)
end

local function startRaid(r)
	local owner = Session.get(r.uid)
	local pl = homeOf(r.uid)
	if not owner or not pl then
		r.dead = true
		return
	end
	local b = {
		id = newId(),
		kind = "raid",
		key = r.id,
		defUid = r.uid,
		A = { r },
		B = {},
		x = pl.x,
		z = pl.z,
		t = 0,
		fxClock = 0,
		limit = Config.Limit.raid,
		spoil = emptyRes(),
		done = false,
	}
	S.battles[#S.battles + 1] = b
	r.st = "fight"
	r.battle = b
	S.defending[r.uid] = true
end

---------------------------------------------------------------- бои: исходы

-- Взятие города: добыча (ограничена вместимостью отрядов), урон Ратуше, очки войны
local function cityFalls(b, def, attackers)
	local avail = zero()
	for _, k in ipairs(RES) do
		avail[k] = def.res[k] * Config.CityLootPct
	end
	local total = sumRes(avail)
	local carry = 0
	for _, m in ipairs(attackers) do
		carry = carry + count(m.init) * 10
	end
	local f = total > 0 and math.min(1, carry / total) or 0
	local dealtSum = 0
	for _, m in ipairs(attackers) do
		dealtSum = dealtSum + (m.dealt or 0)
	end
	local defAlly = Social.allyOf(def.uid)
	local scoredAllies = {}
	for _, m in ipairs(attackers) do
		local share = dealtSum > 0 and (m.dealt or 0) / dealtSum or 1 / #attackers
		local myLoot = 0
		for _, k in ipairs(RES) do
			local take = avail[k] * f * share
			m.cargo[k] = m.cargo[k] + take
			def.res[k] = def.res[k] - take
			myLoot = myLoot + take
		end
		m._lootMsg = myLoot
		local owner = Session.get(m.uid)
		if owner then
			owner.stats.cityHits = owner.stats.cityHits + 1
			owner.score = owner.score + 250 * S.wl
		end
		warPoints(m.uid, def.uid, Config.WarPointsWin)
		local aa = Social.allyOf(m.uid)
		if aa ~= 0 and defAlly ~= 0 and aa ~= defAlly and not scoredAllies[aa] then
			scoredAllies[aa] = true
			Social.addPoints(aa, defAlly, Config.AllyPtsWin)
		end
	end
	local hallMax = Config.hallHp(City.hall(def))
	def.hallHp = math.max(1, def.hallHp - hallMax * Config.CityHallPct)
	def.stats.cityLost = def.stats.cityLost + 1
	local got = sumRes(avail) * f
	Session.notify(def.uid, "Ваш город разорён! Потеряно ресурсов: " .. Util.fmt(got) .. ", Ратуша повреждена", "warn")
	for _, m in ipairs(attackers) do
		Session.notify(m.uid, "Город «" .. (Session.rtOf(def.uid) and Session.rtOf(def.uid).name or "?") .. "» взят! Добыча в походе: " .. Util.fmt(m._lootMsg or 0), "good")
		m._lootMsg = nil
	end
	fxPush({ k = "boom", x = b.x, z = b.z, s = 3 })
end

local function destroyCamp(c, b)
	if c.post then
		-- крепость: добыча больше, регион переходит сильнейшему участнику штурма
		Territory.removePost(c.id)
		Territory.respawnAt[c.region] = S.t + Config.PostRespawn
		S.postRespawn[#S.postRespawn + 1] = { t = S.t + Config.PostRespawn, region = c.region }
		local total = 0
		for _, m in ipairs(b.A) do
			total = total + (m.dealt or 0)
		end
		local loot = Config.campLoot(c.lv) * Config.PostLootMul
		for _, m in ipairs(b.A) do
			local share = total > 0 and (m.dealt or 0) / total or 0
			local p = Session.get(m.uid)
			if p and share > 0 then
				City.addRes(p, { food = loot * 0.4 * share, wood = loot * 0.35 * share, stone = loot * 0.15 * share, gold = loot * 0.1 * share })
				p.score = p.score + 400 * c.lv * share
				Session.notify(m.uid, "Крепость взята! Добыча: +" .. Util.fmt(loot * share), "good")
			end
		end
		local best, bestD = nil, -1
		for _, m in ipairs(b.A) do
			if (m.dealt or 0) > bestD then
				bestD = m.dealt or 0
				best = m.uid
			end
		end
		if best then
			local ally = Social.info(best)
			local res = Territory.capture(c.region, best, ally and ally.id or 0)
			if res and res.changed then
				local taker = Session.get(best)
				if taker then
					taker.stats.regionsTaken = (taker.stats.regionsTaken or 0) + 1
				end
				local rt = Session.rtOf(best)
				Session.announce(
					"Крепость пала! Регион " .. res.id .. " переходит " .. (rt and rt.name or "?") .. (ally and (" [" .. ally.tag .. "]") or ""),
					"warn"
				)
				fxPush({ k = "capture", x = c.x, z = c.z, text = "Регион " .. res.id .. " захвачен" })
			end
		end
		fxPush({ k = "boom", x = c.x, z = c.z, s = 3 })
		removeFrom(S.camps, c)
		return
	end
	removeFrom(S.camps, c)
	S.campRespawn[#S.campRespawn + 1] = S.t + Config.CampRespawn
	local total = 0
	for _, m in ipairs(b.A) do
		total = total + (m.dealt or 0)
	end
	local loot = Config.campLoot(c.lv)
	for _, m in ipairs(b.A) do
		local share = total > 0 and (m.dealt or 0) / total or 0
		local p = Session.get(m.uid)
		if p and share > 0 then
			City.addRes(p, { food = loot * 0.4 * share, wood = loot * 0.35 * share, stone = loot * 0.15 * share, gold = loot * 0.1 * share })
			p.stats.camps = p.stats.camps + 1
			p.score = p.score + 200 * c.lv * share
			Session.notify(m.uid, "Лагерь ур. " .. c.lv .. " разрушен! Добыча: +" .. Util.fmt(loot * share), "good")
			for _, msg in ipairs(Progress.onCamp(p)) do
				Session.notify(m.uid, msg.text, msg.kind)
			end
		end
	end
	fxPush({ k = "boom", x = c.x, z = c.z, s = 2 })
end

local function destroyFort(f, b)
	S.fort = nil
	S.fortRespawn = S.t + Config.FortRespawn
	local total = 0
	for _, m in ipairs(b.A) do
		total = total + (m.dealt or 0)
	end
	for _, m in ipairs(b.A) do
		local share = total > 0 and (m.dealt or 0) / total or 0
		local p = Session.get(m.uid)
		if p and share > 0 then
			City.addRes(p, { food = 800 * S.wl * share, wood = 800 * S.wl * share, stone = 500 * S.wl * share, gold = 400 * S.wl * share })
			p.stats.forts = p.stats.forts + 1
			p.score = p.score + 1000 * S.wl * share
			Session.notify(m.uid, "Цитадель пала! Ваша награда получена", "good")
			for _, msg in ipairs(Progress.onFort(p)) do
				Session.notify(m.uid, msg.text, msg.kind)
			end
		end
	end
	fxPush({ k = "boom", x = f.x, z = f.z, s = 4 })
	Session.announce("Цитадель мира пала! Мировой уровень повышен до " .. math.min(99, S.wl + 1) .. " — враги сильнее", "good")
	S.wl = math.min(99, S.wl + 1)
end

local function endPvp(b, reason)
	local node = b.node
	local alive = findById(S.nodes, node.id) and node.a > 0.5
	if reason == "a_wins" then
		local n = #b.A
		for _, m in ipairs(b.A) do
			m.battle = nil
			for _, k in ipairs(RES) do
				m.cargo[k] = m.cargo[k] + b.spoil[k] / math.max(1, n)
			end
			if alive then
				m.st = "gather"
			else
				retreat(m)
			end
			Session.notify(m.uid, "Дуэль за ресурс выиграна! Добыча захвачена", "good")
		end
	elseif reason == "b_wins" then
		for _, g in ipairs(b.B) do
			g.battle = nil
			if alive then
				g.st = "gather"
			else
				retreat(g)
			end
		end
	else
		for _, m in ipairs(b.A) do
			m.battle = nil
			retreat(m)
		end
		for _, g in ipairs(b.B) do
			g.battle = nil
			retreat(g)
		end
	end
end

endBattle = function(b, reason)
	if b.done then
		return
	end
	b.done = true
	removeFrom(S.battles, b)
	if b.kind == "pvp" then
		endPvp(b, reason)
		return
	end
	local def = defenderOf(b)
	if b.kind == "camp" then
		if reason == "destroyed" and def then
			destroyCamp(def, b)
		end
	elseif b.kind == "fort" then
		if reason == "destroyed" and def then
			destroyFort(def, b)
		end
	elseif b.kind == "altar" then
		if def then
			Altars.syncGuard(def)
			if reason == "destroyed" then
				def.guard = 0
				for _, k in ipairs(TYPES) do def.troops[k] = 0 end
				Session.announce("Охрана алтаря повержена: " .. tostring(def.name) .. "! Можно начинать захват.", "good")
				-- Победившие армии остаются дежурить на алтаре для начала захвата!
				for _, m in ipairs(b.A) do
					m.battle = nil
					m.st = "wait"
					m.altarId = def.id
				end
				return
			end
		end
	elseif b.kind == "gate" then
		if def then
			Gates.syncGuard(def)
			if reason == "destroyed" then
				def.guard = 0
				for _, k in ipairs(TYPES) do def.troops[k] = 0 end
				-- БЕЗ мгновенного захвата! Победители остаются у ворот и начинают таймер захвата.
				def.state = (def.ownerAlly ~= 0) and "owned" or "free"
				Session.announce(string.format("Охрана прохода #%d (ур. %d) разбита! Удержите проход %d с для захвата.", def.id, def.tier or 1, Config.GateCaptureTime or 45), "good")
				for _, m in ipairs(b.A) do
					m.battle = nil
					m.st = "wait"
					m.captureGateId = def.id
					m.x, m.z = def.x, def.z
				end
				return
			end
		end
	elseif b.kind == "gate_garrison" then
		if def then
			-- Освобождаем выживших защитников от ссылки на завершённый бой; они ОСТАЮТСЯ в гарнизоне!
			for _, d in ipairs(def.garrison or {}) do
				if d.battle == b then
					d.battle = nil
					d.st = "garrison"
				end
			end
			if reason == "garrison_broken" then
				-- БЕЗ мгновенного захвата! Владение пока СОХРАНЯЕТСЯ; атакующие начинают таймер захвата.
				Session.announce(string.format("Гарнизон прохода #%d прорван! Удержите ворота %d с для перехвата.", def.id, Config.GateCaptureTime or 45), "warn")
				for _, m in ipairs(b.A) do
					m.battle = nil
					m.st = "wait"
					m.captureGateId = def.id
					m.x, m.z = def.x, def.z
				end
				return
			else
				-- Победа защитников / таймаут / отмена штурма: владение проходом ПОЛНОСТЬЮ СОХРАНЯЕТСЯ!
				def.progress = 0
				def.captureAlly = 0
				def.contested = false
				if def.ownerAlly ~= 0 then
					def.state = "owned"
				end
				for _, m in ipairs(b.A) do
					m.battle = nil
					retreat(m)
				end
				return
			end
		end
	elseif b.kind == "city" then
		if def then
			flushPending(def)
			if reason == "breached" then
				local attackers = {}
				for _, m in ipairs(b.A) do
					attackers[#attackers + 1] = m
				end
				if #attackers > 0 then
					cityFalls(b, def, attackers)
				end
			elseif reason == "repelled" or reason == "timeout" then
				-- срок штурма вышел, а город устоял — это победа защитника
				Session.notify(def.uid, "Нападение отбито! Гарнизон и стена выдержали", "good")
				warPoints(def.uid, b.key, Config.WarPointsDef)
				if b.atkUid then
					Social.addPoints(Social.allyOf(def.uid), Social.allyOf(b.atkUid), Config.AllyPtsDef)
				end
				def.stats.raids = def.stats.raids + 1
			end
		end
		S.defending[b.key] = nil
	elseif b.kind == "raid" then
		if def then
			flushPending(def)
			if reason == "breached" then
				local hit = math.floor(Config.hallHp(City.hall(def)) * 0.25)
				def.hallHp = math.max(1, def.hallHp - hit)
				for _, k in ipairs(RES) do
					def.res[k] = math.floor(def.res[k] * 0.7)
				end
				Session.notify(def.uid, "Город разграблен! Ратуша повреждена, часть запасов потеряна", "warn")
			else
				def.stats.raids = def.stats.raids + 1
				def.score = def.score + 150 * S.wl
				Session.notify(def.uid, "Налёт отбит! +" .. (150 * S.wl) .. " очков", "good")
				for _, msg in ipairs(Progress.onDefend(def)) do
					Session.notify(def.uid, msg.text, msg.kind)
				end
			end
		end
		S.defending[b.defUid] = nil
		for _, a in ipairs(b.A) do
			a.dead = true
			a.battle = nil
		end
		return
	end
	-- общий исход для атакующих походов
	for _, m in ipairs(b.A) do
		m.battle = nil
		if m.role == "march" then
			retreat(m)
		end
	end
end

---------------------------------------------------------------- прибытие, сбор, налёты

arrive = function(m)
	if m.st == "back" then
		homeMarch(m)
		return
	end
	if m.st ~= "out" then
		return
	end
	if m.interceptId then
		local target = nil
		for _, o in ipairs(S.marches) do
			if o.id == m.interceptId then target = o break end
		end
		if not target or target.st == "back" or target.fieldBattleId or not Match.canAttack(m.uid, target.uid, false) then
			m.interceptId = nil
			Session.notify(m.uid, "Перехват отменён: цель ушла или стала недоступной", "info")
			retreat(m)
			return
		end
		local rng = Config.FieldInterceptRange or 22
		if dist(m.x, m.z, target.x, target.z) <= rng then
			m.interceptId = nil
			FieldBattles.start(m, target, Social.allyOf(m.uid), Social.allyOf(target.uid))
		else
			local np = MapData.path(S.map, m.x, m.z, target.x, target.z)
			if np then m.path, m.pi = np, 2 else m.interceptId = nil; retreat(m) end
		end
		return
	end
	if m.reinforceBattleId then
		local okR, resR = FieldBattles.reinforce(m.reinforceBattleId, m, Social.allyOf(m.uid), alliesByAid)
		if okR then
			Session.notify(m.uid, "Подкрепление вступило в полевой бой", "good")
			return
		elseif resR == "too_far" then
			local fb = FieldBattles.list[m.reinforceBattleId]
			if fb and not fb.done then
				local np = MapData.path(S.map, m.x, m.z, fb.x, fb.z)
				if np then m.path, m.pi = np, 2 return end
			end
		end
		m.reinforceBattleId = nil
		Session.notify(m.uid, "Подкрепление отменено: " .. tostring(resR), "info")
		retreat(m)
		return
	end
	if m.siegeFlagId then
		local fl = AllianceTerritory.flags[m.siegeFlagId]
		local aid = Social.allyOf(m.uid)
		if fl and not fl.destroyed and aid ~= 0 and fl.ally ~= aid and Social.relation(aid, fl.ally) == "war" then
			m.st = "wait"
			m.flagHitAt = S.t - (Config.FlagAttackCooldown or 3.0)
			return
		end
		m.siegeFlagId = nil
		retreat(m)
		return
	end
	if m.siegeHqId then
		local hq = AllianceTerritory.hqs[m.siegeHqId]
		local aid = Social.allyOf(m.uid)
		if hq and not hq.destroyed and aid ~= 0 and hq.ally ~= aid and Social.relation(aid, hq.ally) == "war" then
			m.st = "wait"
			m.hqHitAt = S.t - (Config.FlagAttackCooldown or 3.0)
			return
		end
		m.siegeHqId = nil
		retreat(m)
		return
	end
	if m.kind == "camp" then
		local c = findById(S.camps, m.tid)
		local okPost, why = Match.canAttackPost(m.uid, c, true)
		if c and okPost then
			joinOrStart("camp", c.id, c, m, c)
		else
			if c and why then
				Session.notify(m.uid, "Поход отменён: " .. why, "warn")
			end
			retreat(m)
		end
	elseif m.kind == "fort" then
		if S.fort then
			joinOrStart("fort", S.fort.id, S.fort, m, S.fort)
		else
			retreat(m)
		end
	elseif m.kind == "altar" then
		local al = Altars.find(m.tid)
		if not al then
			retreat(m)
			return
		end
		local aid = Social.allyOf(m.uid)
		if aid == 0 then
			Session.notify(m.uid, "Захват алтаря доступен только альянсам", "warn")
			retreat(m)
			return
		end
		Altars.syncGuard(al)
		if al.guard > 0 then
			joinOrStart("altar", al.id, al, m, al)
		else
			m.st = "wait"
			m.altarId = al.id
		end
	elseif m.kind == "gate" then
		local g = Gates.find(m.tid)
		if not g then
			retreat(m)
			return
		end
		local aid = Social.allyOf(m.uid)
		if aid == 0 then
			Session.notify(m.uid, "Захват и защита прохода доступны только альянсам", "warn")
			retreat(m)
			return
		end
		Gates.syncGuard(g)
		if g.guard > 0 then
			joinOrStart("gate", g.id, g, m, g)
		elseif g.ownerAlly ~= 0 and (g.ownerAlly == aid or (Config.GateOpenToAllies ~= false and alliesByAid(aid, g.ownerAlly))) then
			local okG, errG = Gates.addGarrison(g, m, aid, alliesByAid)
			if okG then
				Session.notify(m.uid, "Армия размещена в гарнизоне прохода #" .. tostring(g.id), "good")
			else
				Session.notify(m.uid, errG or "Гарнизон прохода заполнен", "warn")
				retreat(m)
			end
		elseif Gates.garrisonCount(g) > 0 then
			-- В проходе стоит реальный гарнизон владельца — начинаем настоящий бой!
			joinOrStart("gate_garrison", g.id, g, m, g)
		else
			-- Пустые ворота (после охраны или прорыва гарнизона): БЕЗ мгновенного захвата, ждём таймер!
			m.st = "wait"
			m.captureGateId = g.id
			m.x, m.z = g.x, g.z
			Session.notify(m.uid, string.format("Начат захват прохода #%d (%d с)", g.id, Config.GateCaptureTime or 45), "info")
		end
	elseif m.kind == "city" then
		local pl = homeOf(m.tid)
		if pl and Session.get(m.tid) and Match.canAttack(m.uid, m.tid, true) then
			joinOrStart("city", m.tid, nil, m, pl)
		else
			if Session.get(m.tid) then
				Session.notify(m.uid, "Штурм города отменён: " .. Match.attackRefusal(m.uid, m.tid, true), "warn")
			end
			retreat(m)
		end
	else
		local nd = findById(S.nodes, m.tid)
		if not nd or nd.a <= 0.5 then
			retreat(m)
			return
		end
		local rivals = {}
		for _, o in ipairs(S.marches) do
			if o ~= m and o.st == "gather" and o.tid == nd.id and o.uid ~= m.uid then
				local okRel, st = Social.confirmPlayers(o.uid, m.uid, true)
				if not okRel then
					Session.notify(m.uid, "Сбор отменён: не удалось подтвердить дипломатию для дуэли", "warn")
					retreat(m)
					return
				end
				if st ~= "allied" then
					rivals[#rivals + 1] = o
				end
			end
		end
		if #rivals > 0 then
			startPvp(nd, m, rivals)
		else
			m.st = "gather"
		end
	end
end

local function gatherTick(m, dt)
	local nd = findById(S.nodes, m.tid)
	if not nd or nd.a <= 0.5 then
		retreat(m)
		return
	end
	local n0 = count(m.init)
	local capLeft = n0 * 10 - sumRes(m.cargo)
	local boost = (nd.t == "gold" and eventOn("gold")) and 2 or 1
	local forge = eventOn("forge") and 1.5 or 1
	local tierRate = nd.rateMul or 1
	local altarGather = 1 + Altars.bonusFor(Social.allyOf(m.uid)).gather
	local take = math.min(nd.a, capLeft, n0 * 0.1 * boost * forge * tierRate * altarGather * dt)
	if take <= 0 then
		retreat(m)
		return
	end
	nd.a = nd.a - take
	m.cargo[nd.t] = m.cargo[nd.t] + take
	local p = Session.get(m.uid)
	if p then
		for _, msg in ipairs(Progress.onGather(p, take)) do
			Session.notify(m.uid, msg.text, msg.kind)
		end
	end
	if nd.a <= 0.5 then
		nd.a = 0
		nd.cool = S.t + (nd.respawn or Config.NodeRespawn)
		retreat(m)
	elseif capLeft - take <= 0.5 then
		retreat(m)
	end
end

local function spawnRaid(target)
	local f = S.fort
	local pl = homeOf(target.uid)
	if not f or not pl then
		return
	end
	local path = MapData.path(S.map, f.x, f.z, pl.x, pl.z)
	if not path then
		return
	end
	local troops = mix(Config.raidTroops(S.wl, Session.count()), { inf = 0.4, arc = 0.3, cav = 0.2, siege = 0.1 })
	S.raids[#S.raids + 1] = {
		id = newId(),
		role = "raid",
		uid = target.uid,
		troops = troops,
		init = copyCounts(troops),
		x = f.x,
		z = f.z,
		path = path,
		pi = 2,
		st = "march",
		speed = 6,
		mulAtk = 1,
		mulTaken = 1,
		wallMul = 1,
		lost = zero(),
	}
	Session.notify(target.uid, "Отряд врага выступил к вашему городу!", "warn")
end

---------------------------------------------------------------- войны

-- Объявляет войну: оба игрока становятся противниками на срок Config.WarDur
function Match.declareWar(p, tid)
	if tid == p.uid then
		return "Нельзя воевать с собой"
	end
	local other = Session.get(tid)
	if not other then
		return "Игрок сейчас не в игре"
	end
	if warOf(p.uid, tid) then
		return "Вы уже воюете с этим игроком"
	end
	local okRel, relState = Social.confirmPlayers(p.uid, tid, true)
	if not okRel then
		return "Сервер занят, попробуйте позже"
	end
	if relState == "allied" then
		return "Союзников нельзя атаковать"
	end
	-- повторная проверка после yield DataStore (защита от одновременных запросов)
	other = Session.get(tid)
	if not other or Session.get(p.uid) ~= p then
		return "Игрок сейчас не в игре"
	end
	if warOf(p.uid, tid) then
		return "Вы уже воюете с этим игроком"
	end
	if os.time() < (other.protectUntil or 0) then
		return "Этот город под защитой новичка"
	end
	if os.time() < (p.protectUntil or 0) then
		return "Ваша собственная защита новичка ещё действует"
	end
	if #S.wars >= Config.WarServerMax then
		return "На сервере слишком много войн, попробуйте позже"
	end
	local mine = warCount(p.uid)
	if mine >= Config.WarMax then
		return "Лимит войн: " .. Config.WarMax
	end
	if warCount(tid) >= Config.WarMaxDef then
		return "У этого игрока уже " .. Config.WarMaxDef .. " войн — он не может защищаться"
	end
	local rtA, rtB = Session.rtOf(p.uid), Session.rtOf(tid)
	local w = { id = newId(), a = p.uid, b = tid, tEnd = S.t + Config.WarDur, pts = { [p.uid] = 0, [tid] = 0 }, na = rtA and rtA.name or "?", nb = rtB and rtB.name or "?" }
	S.wars[#S.wars + 1] = w
	Session.announce("Война! " .. w.na .. " объявил войну " .. w.nb, "warn")
	return nil
end

-- Мирный договор: война заканчивается без победителя
function Match.peace(p, tid)
	local w = warOf(p.uid, tid)
	if not w then
		return "Вы не воюете с этим игроком"
	end
	endWar(w, "peace")
	return nil
end

endWar = function(w, reason)
	removeFrom(S.wars, w)
	local winner = nil
	if reason ~= "peace" then
		local pa, pb = w.pts[w.a] or 0, w.pts[w.b] or 0
		if pa > pb then
			winner = w.a
		elseif pb > pa then
			winner = w.b
		end
	end
	for _, uid in ipairs({ w.a, w.b }) do
		local p = Session.get(uid)
		if p then
			if winner == uid then
				p.stats.warWins = p.stats.warWins + 1
				p.score = p.score + 500
				Session.notify(uid, "Вы победили в войне! +500 очков", "good")
			elseif winner then
				p.stats.warLosses = p.stats.warLosses + 1
				Session.notify(uid, "Война окончена поражением", "warn")
			else
				Session.notify(uid, "Война окончена без победителя", "info")
			end
		end
	end
	local text = winner and ("Война окончена: победил " .. (winner == w.a and w.na or w.nb)) or "Война окончена без победителя"
	Session.announce(text, "info")
end

-- Список войн для снимка мира
function Match.warList()
	local out = {}
	for _, w in ipairs(S.wars) do
		out[#out + 1] = { id = w.id, a = w.a, b = w.b, na = w.na, nb = w.nb, left = math.max(0, math.floor(w.tEnd - S.t)), pa = w.pts[w.a] or 0, pb = w.pts[w.b] or 0 }
	end
	return out
end

-- Есть ли война между двумя игроками (для клиента)
function Match.atWar(a, b)
	return warOf(a, b) ~= nil
end

local function checkWars()
	for i = #S.wars, 1, -1 do
		local w = S.wars[i]
		if S.t >= w.tEnd then
			endWar(w, "time")
		elseif not Session.get(w.a) or not Session.get(w.b) then
			endWar(w, "left")
		end
	end
end

---------------------------------------------------------------- шаг симуляции

local function raidsTick(dt)
	for _, r in ipairs(copyList(S.raids)) do
		if r.st == "march" and not r.dead then
			if moveAlong(r, dt, r.speed) then
				startRaid(r)
			end
		end
	end
end

local function cleanup()
	for i = #S.raids, 1, -1 do
		if S.raids[i].dead then
			table.remove(S.raids, i)
		end
	end
	for i = #S.marches, 1, -1 do
		if not Session.get(S.marches[i].uid) then
			table.remove(S.marches, i)
		end
	end
end

-- Единая производственная обработка отчёта полевого боя (используется и Match.tick, и тестами).
-- Начисляет XP по Config.FieldXpPerKill пропорционально вкладу, очки, ярость и активирует навыки.
function Match.applyFieldReport(sA, sB, rep, lossA, lossB, stepDt)
	if not rep or rep._fieldRewarded then return false end
	rep._fieldRewarded = true
	local xpMul = Config.FieldXpPerKill or 0.5
	if sA and #sA > 0 then
		rewardSide(sA, rep.dealtA, math.max(0, lossB or 0), stepDt, "pvp", xpMul)
	end
	if sB and #sB > 0 then
		rewardSide(sB, rep.dealtB, math.max(0, lossA or 0), stepDt, "pvp", xpMul)
	end
	return true
end

function Match.tick(dt)
	S.t = S.t + dt
	S.defending = {}
	for _, b in ipairs(S.battles) do
		if b.kind == "city" or b.kind == "raid" then
			S.defending[b.defUid or b.key] = true
		end
	end
	updateEvents(dt)
	respawns()
	economy(dt)
	S.allyAcc = (S.allyAcc or 0) + dt
	if S.allyAcc >= 10 then
		local step = S.allyAcc
		S.allyAcc = 0
		local okS, errS = pcall(Social.tick, step)
		if not okS then
			warn("[Blockdoms] ошибка Social.tick: " .. tostring(errS))
		end
	end

	for _, m in ipairs(copyList(S.marches)) do
		if m.skillT and m.skillT > 0 then
			m.skillT = m.skillT - dt
			if m.skillT <= 0 then
				m.skillT = 0
				m.skillId = nil
				m.mulTaken = 1
				m.wallMul = 1
			end
		end
		if m.st == "out" or m.st == "back" then
			if moveAlong(m, dt, speedOf(m)) then
				arrive(m)
			end
		elseif m.st == "gather" then
			gatherTick(m, dt)
		end
	end

	-- 6.5.1: перехват, подкрепление в пути и временная осада флагов
	for _, m in ipairs(copyList(S.marches)) do
		if m.st == "out" and m.interceptId then
			local target = nil
			for _, o in ipairs(S.marches) do
				if o.id == m.interceptId then target = o break end
			end
			if not target or target.st == "back" or target.fieldBattleId or not Match.canAttack(m.uid, target.uid, false) then
				m.interceptId = nil
				retreat(m)
			elseif dist(m.x, m.z, target.x, target.z) <= (Config.FieldInterceptRange or 22) then
				m.interceptId = nil
				FieldBattles.start(m, target, Social.allyOf(m.uid), Social.allyOf(target.uid))
			end
		elseif m.st == "out" and m.reinforceBattleId then
			local fb = FieldBattles.list[m.reinforceBattleId]
			if not fb or fb.done then
				m.reinforceBattleId = nil
				retreat(m)
			elseif dist(m.x, m.z, fb.x, fb.z) <= (Config.FieldReinforceRange or 28) then
				local okR = FieldBattles.reinforce(m.reinforceBattleId, m, Social.allyOf(m.uid), alliesByAid)
				if not okR then
					m.reinforceBattleId = nil
					retreat(m)
				end
			end
		elseif m.siegeFlagId and (m.st == "wait" or m.st == "out") and not m.fieldBattleId and not m.battle then
			local fl = AllianceTerritory.flags[m.siegeFlagId]
			local aid = Social.allyOf(m.uid)
			if not fl or fl.destroyed or aid == 0 or fl.ally == aid or Social.relation(aid, fl.ally) ~= "war" then
				m.siegeFlagId = nil
				if m.st == "wait" then retreat(m) end
			elseif dist(m.x, m.z, fl.x, fl.z) <= (Config.FlagAttackRange or 42) then
				local cd = Config.FlagAttackCooldown or 3.0
				if S.t - (m.flagHitAt or -cd) >= cd then
					m.flagHitAt = S.t
					local total = count(m.troops)
					local siege = m.troops and (m.troops.siege or 0) or 0
					local dmg = math.max(5, total * (Config.FlagSiegeDmgPerTroop or 0.35) + siege * (Config.FlagSiegeBonus or 2.4))
					local okD, status = AllianceTerritory.damageFlag(fl.id, dmg, aid, true)
					if okD and status == "destroyed" then
						m.siegeFlagId = nil
						Session.notify(m.uid, "Вражеский флаг разрушен!", "good")
						retreat(m)
					elseif okD and status == "burning" then
						fxPush({ k = "boom", x = fl.x, z = fl.z, s = 1 })
					end
				end
			end
		elseif m.siegeHqId and (m.st == "wait" or m.st == "out") and not m.fieldBattleId and not m.battle then
			local hq = AllianceTerritory.hqs[m.siegeHqId]
			local aid = Social.allyOf(m.uid)
			if not hq or hq.destroyed or aid == 0 or hq.ally == aid or Social.relation(aid, hq.ally) ~= "war" then
				m.siegeHqId = nil
				if m.st == "wait" then retreat(m) end
			elseif dist(m.x, m.z, hq.x, hq.z) <= (Config.FlagAttackRange or 42) + 8 then
				local cd = Config.FlagAttackCooldown or 3.0
				if S.t - (m.hqHitAt or -cd) >= cd then
					m.hqHitAt = S.t
					local total = count(m.troops)
					local siege = m.troops and (m.troops.siege or 0) or 0
					local dmg = math.max(5, total * (Config.FlagSiegeDmgPerTroop or 0.35) + siege * (Config.FlagSiegeBonus or 2.4))
					local okD, status = AllianceTerritory.damageHq(hq.ally, dmg, aid, true)
					if okD and status == "destroyed" then
						m.siegeHqId = nil
						Session.announce("Штаб вражеского альянса разрушен! Отключены флаги без связи.", "good")
						fxPush({ k = "boom", x = hq.x, z = hq.z, s = 3 })
						retreat(m)
					elseif okD and status == "burning" then
						fxPush({ k = "boom", x = hq.x, z = hq.z, s = 1.5 })
					end
				end
			end
		end
	end

	-- 6.5.2: локальная территория альянсов (флаги/штабы/особые точки) и алтари
	AllianceTerritory.tick(dt)
	local altarPresence, altarUids = {}, {}
	for _, m in ipairs(S.marches) do
		local aid = Social.allyOf(m.uid)
		if aid ~= 0 and count(m.troops) > 0 and (m.st == "wait" or m.st == "out" or m.st == "fight") then
			for _, al in ipairs(Altars.list) do
				if dist(m.x, m.z, al.x, al.z) <= (Config.AltarTouchRadius or 68) then
					altarPresence[al.id] = altarPresence[al.id] or {}
					altarPresence[al.id][aid] = (altarPresence[al.id][aid] or 0) + count(m.troops)
					altarUids[al.id] = altarUids[al.id] or {}
					altarUids[al.id][aid] = altarUids[al.id][aid] or {}
					altarUids[al.id][aid][m.uid] = true
				end
			end
		end
	end
	local altarEvents = Altars.tick(dt, AllianceTerritory, altarPresence, Social, nil, altarUids, alliesByAid)
	for _, ev in ipairs(altarEvents) do
		if ev.kind == "captured" then
			Session.announce("Алтарь захвачен: " .. ev.name .. "!", "good")
		end
	end

	-- 6.6.0: стратегические ворота Tarveld30 — гарнизоны, дипломатия и таймер захвата
	if #Gates.list > 0 then
		for _, g in ipairs(Gates.list) do
			local evicted = Gates.pruneGarrison(g, function(u) return Social.allyOf(u) end, alliesByAid)
			for _, em in ipairs(evicted) do
				if em.battle then
					removeFrom(em.battle.A, em)
					em.battle = nil
				end
				Session.notify(em.uid, "Армия выведена из гарнизона прохода #" .. tostring(g.id), "info")
				retreat(em)
			end
		end
		local gatePresence = {}
		local touchR = Config.GateTouchRadius or 38
		for _, m in ipairs(S.marches) do
			local aid = Social.allyOf(m.uid)
			local cnt = count(m.troops)
			if m.captureGateId then
				local g = Gates.find(m.captureGateId)
				if not g or aid == 0 or cnt <= 0.5 then
					m.captureGateId = nil
					if m.st == "wait" and not m.battle then
						retreat(m)
					end
				elseif g.guard == 0 and Gates.garrisonCount(g) > 0 and g.ownerAlly ~= aid and not (Config.GateOpenToAllies ~= false and alliesByAid(aid, g.ownerAlly)) then
					-- Если гарнизон владельца успел зайти на пустые ворота, враг обязан вступить с ним в бой!
					if not m.battle then
						m.captureGateId = nil
						joinOrStart("gate_garrison", g.id, g, m, g)
					end
				elseif g.guard == 0 and g.ownerAlly ~= 0 and (g.ownerAlly == aid or (Config.GateOpenToAllies ~= false and alliesByAid(aid, g.ownerAlly))) then
					-- Альянс захватил ворота (или стал союзником владельца): переводим стоящую армию в гарнизон!
					m.captureGateId = nil
					if not m.battle then
						local okG = Gates.addGarrison(g, m, aid, alliesByAid)
						if not okG then
							retreat(m)
						end
					end
				elseif m.st == "wait" and dist(m.x, m.z, g.x, g.z) <= touchR + 8 then
					gatePresence[g.id] = gatePresence[g.id] or {}
					gatePresence[g.id][aid] = (gatePresence[g.id][aid] or 0) + cnt
				end
			elseif m.st == "wait" and aid ~= 0 and cnt > 0.5 and not m.altarId and not m.siegeFlagId and not m.siegeHqId then
				for _, g in ipairs(Gates.list) do
					if dist(m.x, m.z, g.x, g.z) <= touchR then
						gatePresence[g.id] = gatePresence[g.id] or {}
						gatePresence[g.id][aid] = (gatePresence[g.id][aid] or 0) + cnt
					end
				end
			end
		end
		local gateEvents = Gates.tick(dt, gatePresence, Social, alliesByAid)
		for _, ev in ipairs(gateEvents) do
			if ev.kind == "captured" then
				local verb = (ev.prevAlly and ev.prevAlly ~= 0) and "перехвачен" or "захвачен"
				Session.announce(string.format("Проход #%d (ур. %d) %s альянсом #%d!", ev.id, ev.tier or 1, verb, ev.ally), "good")
				-- Переводим победившие армии из ожидания захвата прямо в защитный гарнизон ворот (до лимита)!
				local g = Gates.find(ev.id)
				if g then
					for _, m in ipairs(S.marches) do
						if m.captureGateId == g.id and m.st == "wait" then
							local mAid = Social.allyOf(m.uid)
							if mAid == ev.ally or (Config.GateOpenToAllies ~= false and alliesByAid(mAid, ev.ally)) then
								m.captureGateId = nil
								local okG = Gates.addGarrison(g, m, mAid, alliesByAid)
								if not okG then
									retreat(m)
								end
							end
						end
					end
				end
			end
		end
	end

	-- 6.5.2: сначала подключаем свободные марши к уже идущим рядом групповым полевым боям
	for _, m in ipairs(S.marches) do
		m.online = Session.get(m.uid) ~= nil
		if m.online then
			FieldBattles.tryJoinNearby(m, Social.allyOf(m.uid), alliesByAid, S.t, Session.plots)
		end
	end

	-- Пространственный поиск пар вражеских маршей (в пути out и на позиции wait, включая охрану алтарей)
	local detected = FieldBattles.detectPairs(S.marches, Session.plots, function(m1, m2)
		if m1.uid == m2.uid then return false end
		local a1, a2 = Social.allyOf(m1.uid), Social.allyOf(m2.uid)
		if a1 ~= 0 and a1 == a2 then return false end
		if a1 ~= 0 and a2 ~= 0 and alliesByAid(a1, a2) then return false end
		return Match.canAttack(m1.uid, m2.uid, false)
	end, S.t)
	for _, pr in ipairs(detected) do
		local m1, m2 = pr[1], pr[2]
		FieldBattles.start(m1, m2, Social.allyOf(m1.uid), Social.allyOf(m2.uid))
	end
	FieldBattles.tick(dt, {
		maxDuration = Config.FieldMaxDuration or 120,
		mulFor = function(list, m)
			return mulFor(list, m), takenMulFor(m)
		end,
		onReport = Match.applyFieldReport,
		onOutcome = function(fb, winner, reason)
			local msg = (reason == "timeout")
				and "Полевой бой завершён по лимиту времени"
				or (winner == "draw" and "Полевой бой завершился ничьей" or "Полевой бой завершён")
			Session.notify(fb.ownerA, msg, "info")
			Session.notify(fb.ownerB, msg, "info")
		end,
	})
	for _, m in ipairs(copyList(S.marches)) do
		if m.fieldDead then
			m.fieldDead = nil
			m.fieldNeedHome = nil
			killMarch(m)
		elseif m.fieldNeedHome and not m.fieldBattleId then
			m.fieldNeedHome = nil
			retreat(m)
		end
	end

	raidsTick(dt)
	if S.fort and S.t >= S.nextRaid and Session.count() > 0 then
		local online = Session.online()
		local target = online[rng:NextInteger(1, #online)]
		spawnRaid(target)
		local mul = eventOn("raids") and 0.5 or 1
		S.nextRaid = S.t + Config.raidInterval(S.wl) * mul
	end

	for _, b in ipairs(copyList(S.battles)) do
		if not b.done then
			if b.kind == "pvp" then
				stepPvp(b, dt)
			elseif b.kind == "gate_garrison" then
				stepGateGarrison(b, dt)
			else
				stepSiege(b, dt)
			end
		end
	end
	fortRegen(dt)
	checkWars()
	cleanup()
end

---------------------------------------------------------------- команды игроков

-- Цель похода: лагерь, цитадель, ресурс или город игрока (только в состоянии войны)
local function targetFor(p, kind, tid)
	if kind == "camp" then
		local c = findById(S.camps, tid)
		return c, Config.ArriveRange.camp
	elseif kind == "fort" then
		return S.fort, Config.ArriveRange.fort
	elseif kind == "node" then
		return findById(S.nodes, tid), Config.ArriveRange.node
	elseif kind == "altar" then
		return Altars.find(tid), Config.ArriveRange.altar or 18
	elseif kind == "gate" then
		return Gates.find(tid), Config.ArriveRange.gate or 20
	elseif kind == "city" then
		local pl = homeOf(tid)
		if pl and Session.get(tid) and tid ~= p.uid then
			return { x = pl.x, z = pl.z, id = tid }, Config.ArriveRange.city
		end
	end
	return nil, nil
end

-- Отправить поход. Возвращает текст ошибки или nil и созданный поход.
function Match.dispatch(p, cmdId, req, kind, tid)
	local def = findCmd(cmdId)
	local cmd = p.cmds[cmdId]
	if not def or not cmd then
		return "Нет такого командира"
	end
	if type(req) ~= "table" then
		return "Выберите войска"
	end
	if Match.busy(p.uid, cmdId) then
		return "Командир уже в походе"
	end
	if #marchesOf(p.uid) >= City.slots(p) then
		return "Все походы заняты"
	end
	local troops = zero()
	local total = 0
	for _, k in ipairs(TYPES) do
		local raw = tonumber(req[k]) or 0
		if type(raw) ~= "number" or raw ~= raw or raw == math.huge or raw == -math.huge then
			return "Некорректное число войск"
		end
		local v = math.floor(raw)
		if v < 0 or v > math.floor(p.home[k]) then
			return "Недостаточно войск в городе"
		end
		troops[k] = v
		total = total + v
	end
	if total <= 0 then
		return "Выберите войска"
	end
	if total > Config.marchCap(City.hall(p), cmd.lv) then
		return "Слишком много войск для этого командира"
	end
	if kind == "city" then
		if type(tid) ~= "number" or tid ~= tid or tid == math.huge or tid == p.uid then
			return "Неверная цель"
		end
		-- одна проверка дипломатии вместо двух последовательных GetAsync
		local okRel, relState = Social.confirmPlayers(p.uid, tid, true)
		if not okRel then
			return "Не удалось подтвердить дипломатию: сервер занят, попробуйте позже"
		end
		if relState == "allied" then
			return "Союзников нельзя атаковать"
		end
		local atWar = warOf(p.uid, tid) or relState == "war"
		if not atWar then
			return "Нападать можно только на врага: объявите войну игроку или альянсу"
		end
		local targetPlayer = Session.get(tid)
		if targetPlayer and os.time() < (targetPlayer.protectUntil or 0) then
			return "Этот город под защитой новичка"
		end
	elseif kind == "altar" then
		if Social.allyOf(p.uid) == 0 then
			return "Захват алтаря доступен только альянсам"
		end
		local al = Altars.find(tid)
		if not al then
			return "Алтарь не найден"
		end
	elseif kind == "gate" then
		local aid = Social.allyOf(p.uid)
		if aid == 0 then
			return "Захват и защита прохода доступны только альянсам"
		end
		local g = Gates.find(tid)
		if not g then
			return "Проход не найден"
		end
		Gates.syncGuard(g)
		if g.guard == 0 and g.ownerAlly ~= 0 and (g.ownerAlly == aid or (Config.GateOpenToAllies ~= false and alliesByAid(aid, g.ownerAlly))) then
			Gates.garrisonCount(g)
			if #(g.garrison or {}) >= Gates.garrisonMaxArmies() then
				return "Гарнизон прохода заполнен (максимум армий)"
			end
		end
	elseif kind ~= "camp" and kind ~= "fort" and kind ~= "node" then
		return "Неизвестная цель"
	end
	local target, range = targetFor(p, kind, tid)
	if not target then
		return "Цель уже недоступна"
	end
	if kind == "camp" and target.post then
		local okPost, why = Match.canAttackPost(p.uid, target, true)
		if not okPost then
			return why
		end
	end
	if kind == "node" and target.a <= 0.5 then
		return "Ресурс уже истощён"
	end
	local pl = homeOf(p.uid)
	if not pl then
		return "Город не найден"
	end
	local dx, dz = pl.x - target.x, pl.z - target.z
	local d = math.max(1, math.sqrt(dx * dx + dz * dz))
	local sx, sz = target.x + dx / d * range, target.z + dz / d * range
	local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(p.uid), alliesByAid, kind == "gate" and tid or nil) or nil
	local path = MapData.path(S.map, pl.x, pl.z, sx, sz, gateCtx)
	if not path then
		if S.map and S.map.profile == "tarveld30" then
			return "Нет пути к цели: проход закрыт или принадлежит другому альянсу"
		end
		return "Нет пути к цели"
	end

	-- повторная проверка после yield DataStore (защита от двойной отправки войск/командира)
	if Session.get(p.uid) ~= p then
		return "Игрок вышел из игры"
	end
	if Match.busy(p.uid, cmdId) then
		return "Командир уже в походе"
	end
	if #marchesOf(p.uid) >= City.slots(p) then
		return "Все походы заняты"
	end
	for _, k in ipairs(TYPES) do
		if troops[k] > math.floor(p.home[k]) then
			return "Недостаточно войск в городе"
		end
	end
	if kind == "city" then
		-- нападающий теряет собственную защиту новичка только когда поход действительно вышел
		p.protectUntil = 0
	end

	for _, k in ipairs(TYPES) do
		p.home[k] = p.home[k] - troops[k]
	end
	local m = {
		id = newId(),
		role = "march",
		uid = p.uid,
		cmd = cmdId,
		troops = troops,
		init = copyCounts(troops),
		kind = kind,
		tid = target.id or tid,
		st = "out",
		x = pl.x,
		z = pl.z,
		path = path,
		pi = 2,
		cargo = emptyRes(),
		lost = zero(),
		dealt = 0,
		kills = 0,
		rage = 0,
		mulTaken = 1,
		wallMul = 1,
		skillT = 0,
	}
	S.marches[#S.marches + 1] = m
	p.stats.marches = p.stats.marches + 1
	return nil, m
end

-- Вернуть поход домой (если он не отступает уже)
function Match.recall(p, mid)
	local m = findById(S.marches, mid)
	if not m or m.uid ~= p.uid then
		return "Поход не найден"
	end
	if m.st == "back" then
		return "Поход уже возвращается"
	end
	if m.battle then
		removeFrom(m.battle.A, m)
		removeFrom(m.battle.B, m)
	end
	if m.garrisonGateId then
		local gg = Gates.find(m.garrisonGateId)
		if gg then Gates.removeGarrison(gg, m) end
		m.garrisonGateId = nil
	end
	m.captureGateId = nil
	m.battle = nil
	retreat(m)
	return nil
end

-- Игрок вышел или исключён из альянса: выводим его армии из гарнизонов ворот и сбрасываем его захваты.
function Match.onAllyChange(uid)
	local evicted = Gates.evictUser(uid, function(u) return Social.allyOf(u) end, alliesByAid)
	for _, m in ipairs(evicted) do
		if m.battle then
			removeFrom(m.battle.A, m)
			m.battle = nil
		end
		Session.notify(uid, "Армия выведена из гарнизона ворот: изменилось членство в альянсе", "info")
		retreat(m)
	end
	for _, m in ipairs(marchesOf(uid)) do
		if m.captureGateId then
			local g = Gates.find(m.captureGateId)
			local aid = Social.allyOf(uid)
			if not g or aid == 0 or (g.ownerAlly ~= 0 and (g.ownerAlly == aid or alliesByAid(aid, g.ownerAlly))) then
				m.captureGateId = nil
				if m.st == "wait" and not m.battle then
					retreat(m)
				end
			end
		end
	end
end

-- Пересчёт гарнизонов после изменения дипломатии между альянсами.
function Match.onDiplomacyChange()
	for _, g in ipairs(Gates.list) do
		local evicted = Gates.pruneGarrison(g, function(u) return Social.allyOf(u) end, alliesByAid)
		for _, em in ipairs(evicted) do
			if em.battle then
				removeFrom(em.battle.A, em)
				em.battle = nil
			end
			Session.notify(em.uid, "Армия покинула гарнизон прохода #" .. tostring(g.id) .. ": союз расторгнут", "info")
			retreat(em)
		end
	end
end

-- Игрок выходит: его походы возвращаются домой, а налёты против него заканчиваются.
-- Повторный вызов безопасен; сбой на одном марше не прерывает очистку остальных.
function Match.onLeave(uid)
	for _, m in ipairs(marchesOf(uid)) do
		local okM, errM = pcall(function()
			if m.battle then
				removeFrom(m.battle.A, m)
				removeFrom(m.battle.B, m)
				m.battle = nil
			end
			-- Безопасно удаляем армию из полевого боя (даже если fieldBattleId уже снят)
			FieldBattles.leave(m)
			m.siegeFlagId = nil
			m.siegeHqId = nil
			m.interceptId = nil
			m.reinforceBattleId = nil
			m.altarId = nil
			if m.garrisonGateId then
				local gg = Gates.find(m.garrisonGateId)
				if gg then Gates.removeGarrison(gg, m) end
				m.garrisonGateId = nil
			end
			m.captureGateId = nil
			m.kind = nil
			m.tid = nil
			homeMarch(m)
		end)
		if not okM then
			warn("[Blockdoms] Match.onLeave ошибка очистки марша " .. tostring(m and m.id) .. ": " .. tostring(errM))
		end
	end
	for _, r in ipairs(S.raids) do
		if r.uid == uid then
			r.dead = true
		end
	end
	local p = Session.get(uid)
	if p then
		pcall(flushPending, p)
	end
	-- регионы одиночки без альянса освобождаются: воевать с владельцем, которого нет на сервере, нельзя
	for _, reg in pairs(Territory.regions) do
		if reg.owner == uid and reg.ally == 0 then
			Territory.capture(reg.id, 0, 0)
			Session.announce("Регион " .. reg.id .. " стал нейтральным: владелец покинул сервер", "info")
		end
	end
end

-- Навык командира: лечение и множители на время действия
function Match.castSkill(m)
	local cmd = nil
	for _, c in ipairs(Config.Commanders) do
		if c.id == m.cmd then
			cmd = c
		end
	end
	if not cmd then
		return
	end
	local sk = Config.Skills[cmd.skill]
	m.rage = 0
	m.skillId = cmd.skill
	m.skillT = sk.dur
	m.mulTaken = sk.taken
	m.wallMul = sk.wall
	if sk.heal > 0 then
		for _, k in ipairs(TYPES) do
			m.troops[k] = math.min(m.init[k], m.troops[k] + m.init[k] * sk.heal)
		end
	end
	fxPush({ k = "skill", x = m.x, z = m.z, text = sk.name })
	Session.notify(m.uid, cmd.name .. ": " .. sk.name, "good")
end

function Match.raidEta()
	return math.max(0, math.floor(S.nextRaid - S.t))
end

---------------------------------------------------------------- 6.5.1: ПЕРЕХВАТ, ПОДКРЕПЛЕНИЕ, ОСАДА ФЛАГОВ

-- Ручной перехват вражеского марша (без телепорта — строит маршрут MapData.path и бьёт при сближении)
function Match.interceptMarch(p, myMarchId, targetMarchId, redirect)
	local m1, m2 = nil, nil
	for _, m in ipairs(S.marches) do
		if m.id == myMarchId and m.uid == p.uid then m1 = m end
		if m.id == targetMarchId then m2 = m end
	end
	if not m1 or not m2 then
		return "Цель не найдена или уже вернулась"
	end
	if not Match.isMarchAvailable(m1) and not (redirect == true and Match.canRedirectMarch(m1)) then
		return "Ваша армия занята или возвращается"
	end
	if m2.fieldBattleId or m2.st == "back" then
		return "Цель уже в бою или возвращается"
	end
	if m1.uid == m2.uid or (Social.allyOf(m1.uid) ~= 0 and Social.allyOf(m1.uid) == Social.allyOf(m2.uid)) then
		return "Нельзя атаковать союзников"
	end
	if not Match.canAttack(m1.uid, m2.uid, false) then
		return "Нужно состояние войны для атаки"
	end
	local rng = Config.FieldInterceptRange or 22
	if dist(m1.x, m1.z, m2.x, m2.z) <= rng then
		m1.siegeFlagId, m1.siegeHqId, m1.interceptId, m1.reinforceBattleId, m1.altarId, m1.kind, m1.tid = nil, nil, nil, nil, nil, nil, nil
		local fb, err = FieldBattles.start(m1, m2, Social.allyOf(m1.uid), Social.allyOf(m2.uid))
		if not fb then return err end
		return nil, "Полевой бой начат!"
	end
	local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(p.uid), alliesByAid) or nil
	local path = MapData.path(S.map, m1.x, m1.z, m2.x, m2.z, gateCtx)
	if not path then
		return "Нет маршрута к вражеской армии"
	end
	m1.siegeFlagId, m1.siegeHqId, m1.reinforceBattleId, m1.altarId, m1.kind, m1.tid = nil, nil, nil, nil, nil, nil
	m1.interceptId = m2.id
	m1.st = "out"
	m1.path = path
	m1.pi = 2
	return nil, "Армия идёт на перехват цели"
end

-- Подкрепление существующего полевого боя: рядом вступает сразу, далеко — идёт маршрутом MapData.path
function Match.reinforceFieldBattle(p, battleId, marchId, redirect)
	local fb = FieldBattles.list[battleId]
	if not fb or fb.done then
		return "Сражение уже завершено"
	end
	local m = nil
	for _, x in ipairs(S.marches) do
		if x.id == marchId and x.uid == p.uid then
			m = x
			break
		end
	end
	if not m then
		return "Армия не найдена"
	end
	if not Match.isMarchAvailable(m) and not (redirect == true and Match.canRedirectMarch(m)) then
		return "Армия занята или возвращается"
	end
	local ok, res = FieldBattles.reinforce(battleId, m, Social.allyOf(p.uid), alliesByAid)
	if ok then
		m.siegeFlagId, m.siegeHqId, m.interceptId, m.reinforceBattleId, m.altarId, m.kind, m.tid = nil, nil, nil, nil, nil, nil, nil
		return nil, "Подкрепление вступило в бой"
	end
	if res == "too_far" then
		local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(p.uid), alliesByAid) or nil
		local path = MapData.path(S.map, m.x, m.z, fb.x, fb.z, gateCtx)
		if not path then
			return "Нет маршрута к месту боя"
		end
		m.siegeFlagId, m.siegeHqId, m.interceptId, m.altarId, m.kind, m.tid = nil, nil, nil, nil, nil, nil
		m.reinforceBattleId = battleId
		m.st = "out"
		m.path = path
		m.pi = 2
		return nil, "Подкрепление движется к полю боя"
	end
	return res
end

-- Временная осада вражеского флага: армия подходит, встаёт рядом и бьёт по таймеру Config.FlagAttackCooldown
function Match.siegeFlag(p, marchId, flagId, redirect)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс для атаки на флаг"
	end
	local m = nil
	for _, x in ipairs(S.marches) do
		if x.id == marchId and x.uid == p.uid then
			m = x
			break
		end
	end
	if not Match.isMarchAvailable(m) and not (redirect == true and Match.canRedirectMarch(m)) then
		return "Свободная армия не найдена или занята"
	end
	local fl = AllianceTerritory.flags[flagId]
	if not fl or fl.destroyed then
		return "Флаг не найден"
	end
	if fl.ally == aid then
		return "Нельзя атаковать флаг своего альянса"
	end
	if Social.relation(aid, fl.ally) ~= "war" then
		return "Между альянсами нет войны"
	end
	-- Проверяем наличие живых войск по правильному списку Config.TroopOrder
	local total = 0
	if m.troops then
		for _, k in ipairs(Config.TroopOrder) do
			total = total + (m.troops[k] or 0)
		end
	end
	if total <= 0 then
		return "Армия пуста"
	end
	local cd = Config.FlagAttackCooldown or 3.0
	local reach = Config.FlagAttackRange or 42
	if dist(m.x, m.z, fl.x, fl.z) <= reach then
		if m.siegeFlagId == flagId and S.t - (m.flagHitAt or -cd) < cd then
			return "Орудия перезаряжаются, следующая атака через несколько секунд"
		end
		m.siegeHqId, m.interceptId, m.reinforceBattleId, m.altarId, m.kind, m.tid = nil, nil, nil, nil, nil, nil
		m.siegeFlagId = flagId
		m.st = "wait"
		m.flagHitAt = S.t
		local siege = m.troops.siege or 0
		local dmg = math.max(5, total * (Config.FlagSiegeDmgPerTroop or 0.35) + siege * (Config.FlagSiegeBonus or 2.4))
		local okD, status = AllianceTerritory.damageFlag(flagId, dmg, aid, true)
		if not okD then return status end
		if status == "destroyed" then
			m.siegeFlagId = nil
			retreat(m)
			return nil, "Вражеский флаг разрушен!"
		end
		return nil, status == "burning" and "Вражеский флаг горит! Осада продолжается" or "Осада флага начата!"
	end
	local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(p.uid), alliesByAid) or nil
	local path = MapData.path(S.map, m.x, m.z, fl.x, fl.z, gateCtx)
	if not path then
		return "Нет маршрута к вражескому флагу"
	end
	m.siegeHqId, m.interceptId, m.reinforceBattleId, m.altarId, m.kind, m.tid = nil, nil, nil, nil, nil, nil
	m.siegeFlagId = flagId
	m.st = "out"
	m.path = path
	m.pi = 2
	return nil, "Армия движется на осаду флага"
end

-- Единая строгая серверная проверка: армия считается СВОБОДНОЙ только в ожидании без активных заданий.
-- Походы на ресурс (out/gather), лагерь, крепость, алтарь, осады, перехваты, подкрепления и бои — заняты!
function Match.isMarchAvailable(m)
	if not m then return false end
	if m.st ~= "wait" then return false end
	if m.fieldBattleId or m.battle or m.interceptId or m.reinforceBattleId or m.siegeFlagId or m.siegeHqId or m.altarId or m.garrisonGateId or m.captureGateId then
		return false
	end
	if m.kind ~= nil or m.tid ~= nil then
		return false
	end
	return count(m.troops) > 0
end

-- Можно ли ЯВНО (осознанно) перенаправить занятую армию на новую боевую цель:
-- нельзя дёргать возвращающуюся домой армию или армию, запертую в активном бою.
function Match.canRedirectMarch(m)
	if not m then return false end
	if m.st == "back" or m.st == "fight" then return false end
	if m.fieldBattleId or m.battle then return false end
	return count(m.troops) > 0
end

-- Очистка предыдущего задания при явном перенаправлении.
-- Собранные ресурсы (m.cargo) СОХРАНЯЮТСЯ на армии и будут зачислены по возвращении домой!
local function clearTaskForRedirect(m)
	if not m then return end
	if m.garrisonGateId then
		local gg = Gates.find(m.garrisonGateId)
		if gg then Gates.removeGarrison(gg, m) end
		m.garrisonGateId = nil
	end
	m.captureGateId = nil
	m.siegeFlagId = nil
	m.siegeHqId = nil
	m.interceptId = nil
	m.reinforceBattleId = nil
	m.altarId = nil
	m.kind = nil
	m.tid = nil
end

local function canUseMarch(m, redirect)
	if Match.isMarchAvailable(m) then
		return true
	end
	if redirect == true and Match.canRedirectMarch(m) then
		return true
	end
	return false
end

-- Временная осада вражеского штаба альянса (война, маршрут MapData.path, cooldown, Config.TroopOrder)
function Match.siegeHq(p, marchId, targetAllyId, redirect)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс для атаки на штаб"
	end
	local m = nil
	for _, x in ipairs(S.marches) do
		if x.id == marchId and x.uid == p.uid then
			m = x
			break
		end
	end
	if not canUseMarch(m, redirect) then
		return "Свободная армия не найдена или занята"
	end
	local hq = AllianceTerritory.hqs[targetAllyId]
	if not hq or hq.destroyed then
		return "Штаб не найден"
	end
	if hq.ally == aid then
		return "Нельзя атаковать собственный штаб"
	end
	if Social.relation(aid, hq.ally) ~= "war" then
		return "Между альянсами нет войны"
	end
	local total = 0
	for _, k in ipairs(Config.TroopOrder) do
		total = total + (m.troops[k] or 0)
	end
	if total <= 0 then
		return "Армия пуста"
	end
	local cd = Config.FlagAttackCooldown or 3.0
	local reach = (Config.FlagAttackRange or 42) + 8
	if dist(m.x, m.z, hq.x, hq.z) <= reach then
		if m.siegeHqId == targetAllyId and S.t - (m.hqHitAt or -cd) < cd then
			return "Орудия перезаряжаются, следующая атака через несколько секунд"
		end
		clearTaskForRedirect(m)
		m.siegeHqId = targetAllyId
		m.st = "wait"
		m.hqHitAt = S.t
		local siege = m.troops.siege or 0
		local dmg = math.max(5, total * (Config.FlagSiegeDmgPerTroop or 0.35) + siege * (Config.FlagSiegeBonus or 2.4))
		local okD, status = AllianceTerritory.damageHq(targetAllyId, dmg, aid, true)
		if not okD then return status end
		if status == "destroyed" then
			m.siegeHqId = nil
			Session.announce("Штаб вражеского альянса разрушен! Отключены флаги без связи.", "good")
			retreat(m)
			return nil, "Вражеский штаб разрушен!"
		end
		return nil, status == "burning" and "Вражеский штаб горит! Осада продолжается" or "Осада вражеского штаба начата!"
	end
	local gateCtx = (S.map and S.map.profile == "tarveld30") and Gates.pathCtx(Social.allyOf(p.uid), alliesByAid) or nil
	local path = MapData.path(S.map, m.x, m.z, hq.x, hq.z, gateCtx)
	if not path then
		return "Нет маршрута к вражескому штабу"
	end
	clearTaskForRedirect(m)
	m.siegeHqId = targetAllyId
	m.st = "out"
	m.path = path
	m.pi = 2
	return nil, "Армия движется на осаду штаба"
end

function Match.drainFx()
	local out = S.fx
	S.fx = {}
	return out
end

return Match
