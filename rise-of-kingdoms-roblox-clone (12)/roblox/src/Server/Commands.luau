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
	n = math.floor(tonumber(n) or 0)
	local b, why = City.train(p, t, troop, n)
	if not b then
		return why
	end
	-- задание «обучите войска» засчитывается по готовым бойцам (Progress.onTrained), без двойного счёта
	return nil, "В очередь: " .. n .. " " .. Config.Troops[troop].name
end

handlers.march = function(p, _, cmdId, req, kind, tid)
	if not isStr(cmdId) or type(req) ~= "table" or not isStr(kind) then
		return "Неверный приказ похода"
	end
	local err = Match.dispatch(p, cmdId, req, kind, tonumber(tid))
	if err then
		return err
	end
	for _, m in ipairs(Progress.add(p, "march", 1)) do
		Session.notify(p.uid, m.text, m.kind)
	end
	return nil, "Войска выступили в поход"
end

handlers.recall = function(p, _, mid)
	local err = Match.recall(p, tonumber(mid))
	if err then
		return err
	end
	return nil, "Войска возвращаются домой"
end

handlers.claim = function(p, _, idx)
	local ok, text = Progress.claim(p, math.floor(tonumber(idx) or 0))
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
	local err = Social.join(p.uid, math.floor(tonumber(id) or 0))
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
	local d = Social.detail(math.floor(tonumber(id) or 0), true)
	if d and player and Session.remotes then
		Session.remotes.Rank:FireClient(player, { kind = "ally", data = d })
	end
	return nil
end

handlers.ally_inspect = function(p, player, id)
	local d = Social.detail(math.floor(tonumber(id) or 0), true)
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
	local res = Social.directory({ page = tonumber(page) or 1, query = q })
	if player and Session.remotes then
		Session.remotes.Rank:FireClient(player, { kind = "ally_list", data = res })
	end
	return nil
end

handlers.rank = function(p, player)
	local list = {}
	for i, e in ipairs(Store.top(10)) do
		local name = "Игрок " .. tostring(e.uid)
		local ok, n = pcall(function()
			return game:GetService("Players"):GetNameFromUserIdAsync(e.uid)
		end)
		if ok and n then
			name = n
		end
		list[i] = { name = name, score = e.score, uid = e.uid }
	end
	if player then
		Session.remotes.Rank:FireClient(player, { kind = "top", data = list, you = p.score })
	end
	return nil
end

handlers.ally_invite = function(p, _, target)
	local toUid = tonumber(target)
	if not toUid and type(target) == "string" and #target > 0 and #target <= 40 then
		-- сперва ищем среди онлайн на этом сервере, затем — глобально через сервис Players
		for _, op in ipairs(Session.online()) do
			local rt = Session.rtOf(op.uid)
			if rt and string.lower(rt.name) == string.lower(target) then
				toUid = op.uid
				break
			end
		end
		if not toUid then
			local ok, resolved = pcall(function()
				return game:GetService("Players"):GetUserIdFromNameAsync(target)
			end)
			if ok and tonumber(resolved) then
				toUid = tonumber(resolved)
			end
		end
		if not toUid then
			return "Игрок не найден"
		end
	end
	local err = Social.invite(p.uid, math.floor(toUid or 0))
	if err then
		return err
	end
	return nil, "Приглашение отправлено"
end

handlers.ally_accept = function(p, _, id)
	local err = Social.accept(p.uid, math.floor(tonumber(id) or 0))
	if err then
		return err
	end
	return nil, "Вы вступили в альянс"
end

handlers.ally_decline = function(p, _, id)
	local err = Social.decline(p.uid, math.floor(tonumber(id) or 0))
	if err then
		return err
	end
	return nil, "Приглашение отклонено"
end

-- Дипломатия: лидер меняет отношение между своим альянсом и другим
handlers.diplo = function(p, _, otherId, state)
	local err = Social.diplomacy(p.uid, math.floor(tonumber(otherId) or 0), state)
	if err then
		return err
	end
	local msg = state == "war" and "Война альянсов объявлена" or state == "allied" and "Союз заключён" or "Мир подписан"
	return nil, msg
end

handlers.ally_kick = function(p, _, uid)
	local err = Social.kick(p.uid, math.floor(tonumber(uid) or 0))
	if err then
		return err
	end
	return nil, "Участник исключён из альянса"
end

handlers.ally_transfer = function(p, _, uid)
	local err = Social.transfer(p.uid, math.floor(tonumber(uid) or 0))
	if err then
		return err
	end
	return nil, "Лидерство передано"
end

handlers.war_declare = function(p, _, tid)
	local err = Match.declareWar(p, math.floor(tonumber(tid) or 0))
	if err then
		return err
	end
	return nil, "Война объявлена"
end

handlers.war_peace = function(p, _, tid)
	local err = Match.peace(p, math.floor(tonumber(tid) or 0))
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
