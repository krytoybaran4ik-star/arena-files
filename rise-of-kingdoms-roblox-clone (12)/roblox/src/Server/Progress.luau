--[[
	Blockdoms — прогресс игрока (ServerScriptService/Server/Progress).
	Ежедневные задания, серия входов, опыт командиров, обучение.
	Функции возвращают список сообщений { text, kind }; их отправляет вызывающий код.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local City = require(Shared:WaitForChild("City"))
local Util = require(Shared:WaitForChild("Util"))

local Progress = {}

local function levelUp(c)
	while c.lv < 10 and c.xp >= Config.xpNeed(c.lv) do
		c.xp = c.xp - Config.xpNeed(c.lv)
		c.lv = c.lv + 1
	end
	if c.lv >= 10 then
		c.xp = 0
	end
end

function Progress.addXp(p, amount)
	for _, c in pairs(p.cmds) do
		c.xp = c.xp + amount
		levelUp(c)
	end
end

function Progress.addCmdXp(p, cmdId, amount)
	local c = p.cmds[cmdId]
	if c then
		c.xp = c.xp + amount
		levelUp(c)
	end
end

-- Выдаёт награду: ресурсы и опыт командиров
function Progress.grant(p, rew)
	local res = {}
	for k, v in pairs(rew) do
		if k == "xp" then
			Progress.addXp(p, v)
		else
			res[k] = v
		end
	end
	City.addRes(p, res)
end

-- Новый набор заданий на каждый игровой день (детерминированно от игрока и дня)
function Progress.ensureQuests(p)
	local day = Util.dayNum()
	if p.quests.day == day and #p.quests.list > 0 then
		return false
	end
	local rng = Random.new((p.uid % 2147483647) + day * 7919)
	local pool = {}
	for i = 1, #Config.QuestPool do
		pool[i] = i
	end
	local list = {}
	for n = 1, Config.QuestCount do
		local idx = rng:NextInteger(1, #pool)
		local q = Config.QuestPool[table.remove(pool, idx)]
		list[n] = { key = q.key, text = q.text, target = q.target, p = 0, claimed = false, reward = q.reward }
	end
	p.quests = { day = day, list = list }
	return true
end

-- Вход в игру: продлевает серию и выдаёт награду дня (один раз в сутки)
function Progress.dailyLogin(p)
	local msgs = {}
	Progress.ensureQuests(p)
	local day = Util.dayNum()
	if p.login.day == day then
		return msgs
	end
	if p.login.day == day - 1 then
		p.login.streak = p.login.streak + 1
	else
		p.login.streak = 1
	end
	p.login.day = day
	local idx = (p.login.streak - 1) % #Config.LoginRewards + 1
	Progress.grant(p, Config.LoginRewards[idx])
	table.insert(msgs, { text = "Ежедневная награда получена: день " .. p.login.streak .. " в серии", kind = "good" })
	return msgs
end

function Progress.add(p, key, n)
	local msgs = {}
	for _, q in ipairs(p.quests.list) do
		if q.key == key and not q.claimed and q.p < q.target then
			q.p = math.min(q.target, q.p + n)
			if q.p >= q.target then
				table.insert(msgs, { text = "Задание выполнено: " .. q.text, kind = "good" })
			end
		end
	end
	return msgs
end

-- Забрать награду за задание: возвращает ok, текст
function Progress.claim(p, idx)
	local q = p.quests.list[idx]
	if not q then
		return false, "Задания не найдено"
	end
	if q.claimed then
		return false, "Награда уже получена"
	end
	if q.p < q.target then
		return false, "Задание ещё не выполнено"
	end
	q.claimed = true
	Progress.grant(p, q.reward)
	return true, "Награда за задание получена"
end

-- Шаг обучения: проходит только текущий шаг по порядку
local function tutorial(p, id)
	local msgs = {}
	if p.tutDone then
		return msgs
	end
	local step = Config.Tutorial[p.tut]
	if not step or step.id ~= id then
		return msgs
	end
	p.tut = p.tut + 1
	Progress.grant(p, Config.TutorialReward)
	table.insert(msgs, { text = "Обучение: шаг выполнен, награда получена", kind = "good" })
	if p.tut > #Config.Tutorial then
		p.tutDone = true
		table.insert(msgs, { text = "Обучение завершено. Удачи в походах!", kind = "good" })
	else
		table.insert(msgs, { text = "Дальше: " .. Config.Tutorial[p.tut].text, kind = "info" })
	end
	return msgs
end

function Progress.onBuilt(p, ev)
	local msgs = {}
	if ev.t == "barracks" then
		msgs = tutorial(p, "barracks")
	elseif ev.t == "hall" and ev.lv >= 2 then
		msgs = tutorial(p, "hall2")
	end
	return msgs
end

function Progress.onTrained(p, n)
	p.stats.trained = p.stats.trained + n
	local msgs = Progress.add(p, "train", n)
	if p.stats.trained >= 20 then
		for _, m in ipairs(tutorial(p, "train")) do
			table.insert(msgs, m)
		end
	end
	return msgs
end

function Progress.onCamp(p)
	local msgs = Progress.add(p, "camp", 1)
	for _, m in ipairs(tutorial(p, "camp")) do
		table.insert(msgs, m)
	end
	return msgs
end

function Progress.onGather(p, amount)
	p.stats.gathered = p.stats.gathered + amount
	local msgs = Progress.add(p, "gather", amount)
	if p.stats.gathered >= 100 then
		for _, m in ipairs(tutorial(p, "gather")) do
			table.insert(msgs, m)
		end
	end
	return msgs
end

function Progress.onFort(p)
	local msgs = Progress.add(p, "fort", 1)
	for _, m in ipairs(tutorial(p, "fort")) do
		table.insert(msgs, m)
	end
	return msgs
end

function Progress.onDefend(p)
	return Progress.add(p, "defend", 1)
end

return Progress
