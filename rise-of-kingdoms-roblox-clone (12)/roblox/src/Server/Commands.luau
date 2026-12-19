--[[
	Blockdoms — команды игроков (ServerScriptService/Server/Commands).
	Все действия проверяются на сервере: клиент присылает только намерения (что построить, куда отправить).
	Антиспам: не больше 15 команд в секунду на игрока.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local City = require(Shared:WaitForChild("City"))
local Session = require(script.Parent:WaitForChild("Session"))
local Progress = require(script.Parent:WaitForChild("Progress"))
local Social = require(script.Parent:WaitForChild("Social"))
local Match = require(script.Parent:WaitForChild("Match"))
local Store = require(script.Parent:WaitForChild("Store"))

local Commands = {}
local rate = {}
local lookupCache = {} -- "u:<uid>" / "n:<lower>" -> { val, t }
local lookupRate = {} -- uid -> lastApiCallClock
local LOOKUP_TTL = 120
local LOOKUP_COOLDOWN = 1.5

local function finiteInt(v)
	local n = tonumber(v)
	if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then
		return nil
	end
	return math.floor(n)
end

local function allowLookup(uid)
	local now = os.clock()
	local prev = lookupRate[uid]
	if prev and (now - prev) < LOOKUP_COOLDOWN then
		return false
	end
	lookupRate[uid] = now
	return true
end

function Commands.onLeave(uid)
	rate[uid] = nil
	lookupRate[uid] = nil
end

local function allowed(uid)
	local now = os.clock()
	local r = rate[uid]
	if not r or now - r.t > 1 then
		rate[uid] = { t = now, n = 1 }
		return true
	end
	r.n = r.n + 1
	return r.n <= 15
end

local function isStr(v, max)
	return type(v) == "string" and #v > 0 and #v <= (max or 40)
end

local handlers = {}

handlers.build = function(p, _, t)
	if not isStr(t) or not Config.Buildings[t] then
		return "Неизвестное здание"
	end
	local b, why = City.build(p, t)
	if not b then
		return why
	end
	p.stats.built = p.stats.built + 1
	for _, m in ipairs(Progress.add(p, "build", 1)) do
		Session.notify(p.uid, m.text, m.kind)
	end
	return nil, "Строительство начато: " .. Config.Buildings[t].name
end

handlers.upgrade = function(p, _, t)
	if not isStr(t) or not Config.Buildings[t] then
		return "Неизвестное здание"
	end
	local b, why = City.upgrade(p, t)
	if not b then
		return why
	end
	for _, m in ipairs(Progress.add(p, "build", 1)) do
		Session.notify(p.uid, m.text, m.kind)
	end
	return nil, "Улучшение начато: " .. Config.Buildings[t].name .. " до уровня " .. b.to
end

handlers.train = function(p, _, t, troop, n)
	if not isStr(t) or not isStr(troop) or not Config.Troops[troop] then
		return "Неверный приказ обучения"
	end
	local count = finiteInt(n)
	if not count then
		return "Укажите от 1 до 500 бойцов"
	end
	local b, why = City.train(p, t, troop, count)
	if not b then
		return why
	end
	-- задание «обучите войска» засчитывается по готовым бойцам (Progress.onTrained), без двойного счёта
	return nil, "В очередь: " .. count .. " " .. Config.Troops[troop].name
end

handlers.march = function(p, _, cmdId, req, kind, tid)
	if not isStr(cmdId) or type(req) ~= "table" or not isStr(kind) then
		return "Неверный приказ похода"
	end
	local id = finiteInt(tid)
	local err = Match.dispatch(p, cmdId, req, kind, id)
	if err then
		return err
	end
	for _, m in ipairs(Progress.add(p, "march", 1)) do
		Session.notify(p.uid, m.text, m.kind)
	end
	return nil, "Войска выступили в поход"
end

handlers.recall = function(p, _, mid)
	local id = finiteInt(mid)
	if not id then
		return "Неверный приказ отзыва"
	end
	local err = Match.recall(p, id)
	if err then
		return err
	end
	return nil, "Войска возвращаются домой"
end

handlers.claim = function(p, _, idx)
	local i = finiteInt(idx)
	if not i or i < 1 then
		return "Неверное задание"
	end
	local ok, text = Progress.claim(p, i)
	if not ok then
		return text
	end
	return nil, text
end

handlers.ally_create = function(p, _, name)
	if not isStr(name, 40) then
		return "Введите название"
	end
	local err = Social.create(p.uid, name)
	if err then
		return err
	end
	return nil, "Альянс создан"
end

handlers.ally_join = function(p, _, id)
	local aid = finiteInt(id)
	if not aid or aid <= 0 then
		return "Неверный альянс"
	end
	local err = Social.join(p.uid, aid)
	if err then
		return err
	end
	return nil, "Вы вступили в альянс"
end

handlers.ally_leave = function(p)
	local err = Social.leave(p.uid)
	if err then
		return err
	end
	return nil, "Вы вышли из альянса"
end

handlers.ally_detail = function(p, player, id)
	local aid = finiteInt(id)
	if not aid or aid <= 0 then
		return nil
	end
	local d = Social.detail(aid, true)
	if d and player and Session.remotes then
		Session.remotes.Rank:FireClient(player, { kind = "ally", data = d })
	end
	return nil
end

handlers.ally_inspect = function(p, player, id)
	local aid = finiteInt(id)
	if not aid or aid <= 0 then
		return "Альянс не найден"
	end
	local d = Social.detail(aid, true)
	if not d then
		return "Альянс не найден"
	end
	if player and Session.remotes then
		Session.remotes.Rank:FireClient(player, { kind = "ally_inspect", data = d })
	end
	return nil
end

handlers.ally_list = function(p, player, page, query)
	local q = type(query) == "string" and string.sub(query, 1, 40) or ""
	local pg = finiteInt(page) or 1
	local res = Social.directory({ page = math.max(1, pg), query = q })
	if player and Session.remotes then
		Session.remotes.Rank:FireClient(player, { kind = "ally_list", data = res })
	end
	return nil
end

handlers.rank = function(p, player)
	if not allowLookup(p.uid) then
		return "Подождите секунду перед обновлением рейтинга"
	end
	local list = {}
	local now = os.clock()
	local fetched = 0
	for i, e in ipairs(Store.top(10)) do
		local name = "Игрок " .. tostring(e.uid)
		local rt = Session.rtOf(e.uid)
		if rt and rt.name then
			name = rt.name
		else
			local ck = "u:" .. tostring(e.uid)
			local cached = lookupCache[ck]
			if cached and (now - cached.t) < LOOKUP_TTL then
				name = cached.val
			elseif fetched < 5 then
				fetched = fetched + 1
				local ok, n = pcall(function()
					return game:GetService("Players"):GetNameFromUserIdAsync(e.uid)
				end)
				if ok and n then
					name = n
				end
				lookupCache[ck] = { val = name, t = now }
			end
		end
		list[i] = { name = name, score = e.score, uid = e.uid }
	end
	if player then
		Session.remotes.Rank:FireClient(player, { kind = "top", data = list, you = p.score })
	end
	return nil
end

handlers.ally_invite = function(p, _, target)
	local toUid = finiteInt(target)
	if not toUid and type(target) == "string" and #target > 0 and #target <= 40 then
		-- сперва ищем среди онлайн на этом сервере, затем — глобально через сервис Players (с кэшем и троттлингом)
		local cleanName = target:match("^%s*(.-)%s*$") or ""
		if #cleanName == 0 then
			return "Игрок не найден"
		end
		for _, op in ipairs(Session.online()) do
			local rt = Session.rtOf(op.uid)
			if rt and string.lower(rt.name) == string.lower(cleanName) then
				toUid = op.uid
				break
			end
		end
		if not toUid then
			local ck = "n:" .. string.lower(cleanName)
			local now = os.clock()
			local cached = lookupCache[ck]
			if cached and (now - cached.t) < LOOKUP_TTL then
				toUid = cached.val
			else
				if not allowLookup(p.uid) then
					return "Подождите секунду перед новым поиском игрока"
				end
				local ok, resolved = pcall(function()
					return game:GetService("Players"):GetUserIdFromNameAsync(cleanName)
				end)
				if ok and finiteInt(resolved) and finiteInt(resolved) > 0 then
					toUid = finiteInt(resolved)
					lookupCache[ck] = { val = toUid, t = now }
				end
			end
		end
		if not toUid then
			return "Игрок не найден"
		end
	end
	if not toUid or toUid <= 0 then
		return "Укажите корректный ID игрока"
	end
	local err = Social.invite(p.uid, toUid)
	if err then
		return err
	end
	return nil, "Приглашение отправлено"
end

handlers.ally_accept = function(p, _, id)
	local aid = finiteInt(id)
	if not aid or aid <= 0 then
		return "Неверный альянс"
	end
	local err = Social.accept(p.uid, aid)
	if err then
		return err
	end
	return nil, "Вы вступили в альянс"
end

handlers.ally_decline = function(p, _, id)
	local aid = finiteInt(id)
	if not aid or aid <= 0 then
		return "Неверный альянс"
	end
	local err = Social.decline(p.uid, aid)
	if err then
		return err
	end
	return nil, "Приглашение отклонено"
end

-- Дипломатия: лидер меняет отношение между своим альянсом и другим
handlers.diplo = function(p, _, otherId, state)
	local oid = finiteInt(otherId)
	if not oid or oid <= 0 then
		return "Неверный альянс"
	end
	if state ~= "war" and state ~= "allied" and state ~= "neutral" then
		return "Некорректный статус дипломатии"
	end
	local err = Social.diplomacy(p.uid, oid, state)
	if err then
		return err
	end
	local msg = state == "war" and "Война альянсов объявлена" or state == "allied" and "Союз заключён" or "Мир подписан"
	return nil, msg
end

handlers.ally_kick = function(p, _, uid)
	local tid = finiteInt(uid)
	if not tid or tid <= 0 then
		return "Неверный игрок"
	end
	local err = Social.kick(p.uid, tid)
	if err then
		return err
	end
	return nil, "Участник исключён из альянса"
end

handlers.ally_transfer = function(p, _, uid)
	local tid = finiteInt(uid)
	if not tid or tid <= 0 then
		return "Неверный игрок"
	end
	local err = Social.transfer(p.uid, tid)
	if err then
		return err
	end
	return nil, "Лидерство передано"
end

handlers.war_declare = function(p, _, tid)
	local id = finiteInt(tid)
	if not id or id <= 0 then
		return "Неверная цель"
	end
	local err = Match.declareWar(p, id)
	if err then
		return err
	end
	return nil, "Война объявлена"
end

handlers.war_peace = function(p, _, tid)
	local id = finiteInt(tid)
	if not id or id <= 0 then
		return "Неверная цель"
	end
	local err = Match.peace(p, id)
	if err then
		return err
	end
	return nil, "Мирный договор подписан"
end

handlers.intro = function(p)
	p.intro = true
	return nil
end

handlers.skip_tutorial = function(p)
	p.tutDone = true
	p.tut = #Config.Tutorial + 1
	return nil, "Обучение пропущено"
end

---------------------------------------------------------------- 6.5.0: КАЗНА, РОЛИ, ФЛАГИ, ПОЛЕВЫЕ БОИ

handlers.donate_ally = function(p, _, resKey, amount)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Вы не состоите в альянсе"
	end
	if not isStr(resKey) or not Config.ResName[resKey] then
		return "Неизвестный ресурс"
	end
	local n = finiteInt(amount)
	if not n or n <= 0 then
		return "Укажите положительную сумму"
	end
	n = math.min(n, Config.AllyDonateMaxPerCmd or 50000)
	if (p.res[resKey] or 0) < n then
		return "Не хватает ресурса: " .. Config.ResName[resKey]
	end
	local ok, added = Match.AllianceTerritory.donate(aid, p.uid, Session.rtOf(p.uid) and Session.rtOf(p.uid).name or nil, { [resKey] = n })
	if not ok then
		return added
	end
	City.pay(p, { [resKey] = n })
	return nil, "Внесено в казну альянса: " .. Config.ResName[resKey] .. " " .. n
end

handlers.set_officer = function(p, _, targetUid, promote)
	local tid = finiteInt(targetUid)
	if not tid or tid <= 0 then
		return "Неверный игрок"
	end
	local err = Social.setOfficer(p.uid, tid, promote == true)
	if err then
		return err
	end
	return nil, promote and "Назначен офицер альянса" or "Офицер снят с должности"
end

handlers.build_hq = function(p, _, x, z)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс"
	end
	if not Social.canManageTerritory(p.uid) then
		return "Нужна роль лидера или офицера"
	end
	local rt = Session.rtOf(p.uid)
	local hq, err = Match.AllianceTerritory.buildHq(aid, tonumber(x), tonumber(z), rt and rt.color or 1, false)
	if not hq then
		return err
	end
	return nil, "Строительство штаба альянса начато"
end

handlers.build_flag = function(p, _, x, z)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс"
	end
	if not Social.canManageTerritory(p.uid) then
		return "Нужна роль лидера или офицера"
	end
	local al = Social.info(p.uid)
	local rt = Session.rtOf(p.uid)
	local fl, err = Match.AllianceTerritory.buildFlag(aid, tonumber(x), tonumber(z), al and al.n or 1, rt and rt.color or 1, false)
	if not fl then
		return err
	end
	return nil, "Строительство флага альянса начато"
end

handlers.repair_flag = function(p, _, flagId)
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс"
	end
	local fid = finiteInt(flagId)
	if not fid then
		return "Неверный флаг"
	end
	local ok, err = Match.AllianceTerritory.repairFlag(aid, fid)
	if not ok then
		return err
	end
	return nil, "Флаг отремонтирован"
end

handlers.reinforce_battle = function(p, _, battleId, marchId)
	local bid, mid = finiteInt(battleId), finiteInt(marchId)
	if not bid or not mid then
		return "Неверные данные подкрепления"
	end
	local found = nil
	for _, m in ipairs(Match.S.marches) do
		if m.id == mid and m.uid == p.uid then
			found = m
			break
		end
	end
	if not found then
		return "Армия не найдена"
	end
	local ok, res = Match.FieldBattles.reinforce(bid, found, Social.allyOf(p.uid))
	if not ok then
		return res
	end
	return nil, "Подкрепление вступило в бой"
end

handlers.retreat_march = function(p, _, marchId)
	local mid = finiteInt(marchId)
	if not mid then
		return "Неверная армия"
	end
	for _, m in ipairs(Match.S.marches) do
		if m.id == mid and m.uid == p.uid then
			Match.FieldBattles.retreat(m, Match.S.t)
			return nil, "Армия отступает"
		end
	end
	return "Армия не найдена"
end

handlers.attack_march = function(p, _, myMarchId, targetMarchId)
	local mid, tid = finiteInt(myMarchId), finiteInt(targetMarchId)
	if not mid or not tid or mid == tid then
		return "Неверные армии"
	end
	local m1, m2 = nil, nil
	for _, m in ipairs(Match.S.marches) do
		if m.id == mid and m.uid == p.uid then m1 = m end
		if m.id == tid then m2 = m end
	end
	if not m1 or not m2 then
		return "Цель не найдена или уже вернулась"
	end
	if m1.fieldBattleId or m2.fieldBattleId then
		return "Одна из армий уже в бою"
	end
	if m1.uid == m2.uid or (Social.allyOf(m1.uid) ~= 0 and Social.allyOf(m1.uid) == Social.allyOf(m2.uid)) then
		return "Нельзя атаковать союзников"
	end
	if not Match.canAttack(m1.uid, m2.uid, false) then
		return "Нужно состояние войны для атаки"
	end
	local dx, dz = m1.x - m2.x, m1.z - m2.z
	local maxRange = (Config.FieldAttackOrderRange or ((Config.FieldDetectRadius or 20) * 3))
	if dx * dx + dz * dz > maxRange * maxRange then
		return "Вражеская армия слишком далеко для перехвата"
	end
	local fb, err = Match.FieldBattles.start(m1, m2, Social.allyOf(m1.uid), Social.allyOf(m2.uid))
	if not fb then
		return err
	end
	return nil, "Полевой бой начат!"
end

handlers.attack_flag = function(p, _, marchId, flagId)
	local mid, fid = finiteInt(marchId), finiteInt(flagId)
	if not mid or not fid then
		return "Неверные данные атаки на флаг"
	end
	local aid = Social.allyOf(p.uid)
	if aid == 0 then
		return "Нужен альянс для атаки на флаг"
	end
	local m = nil
	for _, x in ipairs(Match.S.marches) do
		if x.id == mid and x.uid == p.uid then
			m = x
			break
		end
	end
	if not m or m.fieldBattleId or m.battle or m.st == "back" then
		return "Свободная армия не найдена"
	end
	local fl = Match.AllianceTerritory.flags[fid]
	if not fl then
		return "Флаг не найден"
	end
	if fl.ally == aid then
		return "Нельзя атаковать флаг своего альянса"
	end
	local isWarring = Social.warring and Social.warring(aid, fl.ally) or false
	if not isWarring then
		return "Между альянсами нет войны"
	end
	local dx, dz = m.x - fl.x, m.z - fl.z
	local reach = Config.FlagAttackRange or 42
	if dx * dx + dz * dz > reach * reach then
		return "Армия слишком далеко от флага"
	end
	-- Урон считается строго на сервере (с учётом осадных орудий), никаких значений урона от клиента
	local siege = m.troops and (m.troops.siege or 0) or 0
	local total = 0
	if m.troops then
		for _, k in ipairs(Config.Troops) do total = total + (m.troops[k] or 0) end
	end
	if total <= 0 then
		return "Армия пуста"
	end
	local dmg = math.max(5, total * 0.4 + siege * 2.5)
	local ok, status = Match.AllianceTerritory.damageFlag(fid, dmg, aid, isWarring)
	if not ok then
		return status
	end
	return nil, (status == "destroyed" and "Вражеский флаг разрушен!") or (status == "burning" and "Вражеский флаг горит!") or "Вражеский флаг атакован"
end

function Commands.init(remotes)
	remotes.Cmd.OnServerEvent:Connect(function(player, action, a, b, c, d)
		local uid = player.UserId
		local p = Session.get(uid)
		if not p or type(action) ~= "string" or not allowed(uid) then
			return
		end
		local h = handlers[action]
		if not h then
			return
		end
		local ok, err, okText = pcall(h, p, player, a, b, c, d)
		if not ok then
			warn("[Blockdoms] команда " .. action .. " завершилась ошибкой: " .. tostring(err))
			return
		end
		if err then
			Session.notify(uid, err, "warn")
		elseif okText then
			Session.notify(uid, okText, "good")
		end
	end)
end

return Commands
