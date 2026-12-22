--[[
	Blockdoms — сессии игроков (ServerScriptService/Server/Session).
	Вход: загрузка профиля с блокировкой, выдача города (участка на карте), ежедневная награда.
	Выход: возврат походов, сохранение и освобождение участка.
	Профиль — чистые данные (сохраняются в DataStore). Служебные поля — в Session.rt.
]]
local RS = game:GetService("ReplicatedStorage")
local RunService = nil
pcall(function()
	RunService = game:GetService("RunService")
end)
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))
local Util = require(Shared:WaitForChild("Util"))
local City = require(Shared:WaitForChild("City"))
local Store = require(script.Parent:WaitForChild("Store"))
local Progress = require(script.Parent:WaitForChild("Progress"))

local Session = {
	pending = {}, -- uid -> { p, tries }: профили, которые не удалось сохранить при выходе (повтор записи)
	pendingLockRelease = {}, -- uid -> true: блокировки текущего сервера, которые не удалось снять при прерванном входе
	profiles = {}, -- uid -> профиль
	rt = {}, -- uid -> { plot, name, player, color, noSave }
	plots = {}, -- участки городов: { x, z, uid, index }
	remotes = nil,
	ready = false,
	vipCheck = nil, -- функция(uid) -> boolean, задаётся при запуске
	errorRetries = 2, -- дополнительные попытки при временном сбое загрузки профиля
	allowStudioOffline = true, -- отдельный тестовый режим в Roblox Studio без DataStore
	isStudio = nil, -- переопределяется в тестах; nil -> проверка RunService:IsStudio()
}

local function isStudioMode()
	if not Session.allowStudioOffline then
		return false
	end
	if Session.isStudio ~= nil then
		return Session.isStudio == true
	end
	if RunService and RunService.IsStudio then
		local ok, res = pcall(function()
			return RunService:IsStudio()
		end)
		return ok and res == true
	end
	return false
end

function Session.init(map, remotes)
	Session.remotes = remotes
	Session.plots = {}
	for i, c in ipairs(map.cities) do
		local x, z = MapData.cellToWorld(map, c.i, c.j)
		Session.plots[i] = {
			x = x,
			z = z,
			uid = nil,
			index = i,
			provinceId = c.provinceId,
			provinceName = c.provinceName,
			townName = c.townName,
			slotKey = c.slotKey,
			biome = c.biome,
		}
	end
end

function Session.defaultProfile(uid)
	local p = {
		v = Config.Schema,
		uid = uid,
		res = { food = 300, wood = 300, stone = 150, gold = 100 },
		blds = { { t = "hall", s = 13, lv = 1, to = 1, left = 0, q = {} } },
		home = { inf = 40, arc = 0, cav = 0, siege = 0 },
		wounded = { inf = 0, arc = 0, cav = 0, siege = 0 },
		hallHp = Config.hallHp(1),
		wallHp = 0,
		healAcc = 0,
		cmds = {},
		score = 0,
		best = 0,
		stats = { kills = 0, dead = 0, camps = 0, forts = 0, raids = 0, gathered = 0, trained = 0, built = 0, marches = 0, cityHits = 0, cityLost = 0, warWins = 0, warLosses = 0 },
		quests = { day = 0, list = {} },
		login = { day = 0, streak = 0 },
		tut = 1,
		tutDone = false,
		receipts = {},
		claimedRewards = {}, -- rewardId -> timestamp: постоянный журнал уже начисленных наград (защита от дублей)
		protectUntil = 0,
		carry = { inf = 0, arc = 0, cav = 0, siege = 0 },
		pend = { inf = 0, arc = 0, cav = 0, siege = 0 },
		starter = false,
		intro = false,
		vip = false,
	}
	for _, c in ipairs(Config.Commanders) do
		p.cmds[c.id] = { lv = 1, xp = 0 }
	end
	return p
end

function Session.get(uid)
	return Session.profiles[uid]
end

function Session.rtOf(uid)
	return Session.rt[uid]
end

function Session.playerOf(uid)
	local r = Session.rt[uid]
	return r and r.player or nil
end

function Session.count()
	local n = 0
	for _ in pairs(Session.profiles) do
		n = n + 1
	end
	return n
end

-- Игроки онлайн в порядке участков
function Session.online()
	local out = {}
	for _, pl in ipairs(Session.plots) do
		local p = pl.uid and Session.profiles[pl.uid]
		if p then
			table.insert(out, p)
		end
	end
	return out
end

function Session.notify(uid, text, kind)
	local pl = Session.playerOf(uid)
	if pl and Session.remotes then
		Session.remotes.Notify:FireClient(pl, text, kind or "info")
	end
end

function Session.announce(text, kind)
	if Session.remotes then
		Session.remotes.Notify:FireAllClients(text, kind or "info")
	end
end

function Session.kick(player, msg)
	pcall(function()
		player:Kick(msg)
	end)
end

-- Сохраняет профиль; release = true снимает блокировку. Возвращает (ok, status).
function Session.save(uid, release)
	local p = Session.profiles[uid]
	local rt = Session.rt[uid]
	if not p or not rt then
		return false, "offline"
	end
	if rt.noSave then
		return true, "nosave"
	end
	local ok, status = Store.save(uid, p, release)
	if ok then
		Store.setScore(uid, p.score)
		return true, "ok"
	end
	if status == "lost" and rt.player then
		Session.kick(rt.player, "Профиль открыт на другом сервере. Зайдите снова.")
	end
	return false, status
end

function Session.saveAll(release)
	for uid in pairs(Session.profiles) do
		Session.save(uid, release)
	end
end

local function hideHumanoidOverhead(char)
	local function apply(hum)
		pcall(function()
			if Enum and Enum.HumanoidDisplayDistanceType then
				hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
			end
			if Enum and Enum.HumanoidHealthDisplayType then
				hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
			end
			hum.NameDisplayDistance = 0
			hum.HealthDisplayDistance = 0
		end)
	end
	if not char then
		return
	end
	local ok, hum = pcall(function()
		return char:FindFirstChildOfClass("Humanoid")
	end)
	if ok and hum then
		apply(hum)
		return
	end
	if char.ChildAdded and char.ChildAdded.Connect then
		local conn
		conn = char.ChildAdded:Connect(function(child)
			local isHum = false
			pcall(function()
				isHum = child:IsA("Humanoid")
			end)
			if isHum then
				apply(child)
				if conn and conn.Disconnect then
					conn:Disconnect()
				end
			end
		end)
	end
end

local function placeCharacter(player, uid)
	local rt = Session.rt[uid]
	local pl = rt and Session.plots[rt.plot]
	if not pl then
		return
	end
	local function place(char)
		-- Сразу отключаем имя и полосу здоровья над головой для всех клиентов на сервере
		hideHumanoidOverhead(char)
		task.wait(0.2)
		if char.Parent and pl then
			local hrp = (char.WaitForChild and char:WaitForChild("HumanoidRootPart", 5)) or char:FindFirstChild("HumanoidRootPart")
			if not char.Parent then
				return
			end
			-- Ставим персонажа над ровной площадкой города и фиксируем HumanoidRootPart,
			-- чтобы он не проваливался и не мешал RTS-камере.
			if hrp then
				hrp.Anchored = true
			end
			char:PivotTo(CFrame.new(pl.x, 6, pl.z + 18))
		end
	end
	if player.Character then
		task.spawn(place, player.Character)
	end
	player.CharacterAdded:Connect(place)
end

-- Загрузка профиля с ограниченными повторами при блокировке и временном сбое DataStore
local function loadProfile(player)
	local uid = player.UserId
	local data, status
	local lockTries = 0
	local errTries = 0
	local maxErr = math.max(1, tonumber(Session.errorRetries) or 2)
	while true do
		data, status = Store.load(uid)
		if status == "locked" then
			lockTries = lockTries + 1
			if lockTries >= 8 then
				break
			end
			task.wait(3)
		elseif status == "error" then
			errTries = errTries + 1
			if errTries >= maxErr then
				break
			end
			local delay = math.min(3, 0.5 * (2 ^ (errTries - 1))) + math.random() * 0.25
			task.wait(delay)
		else
			break
		end
		if not player.Parent then
			return nil, "gone"
		end
	end
	return data, status
end

-- Приводит загруженный профиль к безопасному виду: чинит типы, обрезает отрицательные значения,
-- возвращает список исправлений. Ничего не выбрасывает: сохранённый прогресс игрока не теряется.
function Session.validate(p)
	local fixes = {}
	local num = function(v, def)
		if type(v) ~= "number" or v ~= v or v == math.huge or v < 0 then
			return def
		end
		return v
	end
	-- Сначала чиним здания, чтобы City.cap(p) безопасно вычислил вместимость склада
	if type(p.blds) ~= "table" or #p.blds == 0 then
		p.blds = { { t = "hall", s = 13, lv = 1, to = 1, left = 0, q = {} } }
		table.insert(fixes, "blds")
	else
		local hall = false
		for i = #p.blds, 1, -1 do
			local b = p.blds[i]
			if type(b) ~= "table" or type(b.t) ~= "string" or not Config.Buildings[b.t] then
				table.remove(p.blds, i)
				table.insert(fixes, "blds[" .. i .. "]")
			else
				b.lv = math.floor(num(b.lv, 0))
				b.to = math.floor(num(b.to, b.lv))
				b.left = num(b.left, 0)
				if type(b.q) ~= "table" then
					b.q = {}
				end
				if b.t == "hall" then
					hall = true
				end
			end
		end
		if not hall then
			table.insert(p.blds, { t = "hall", s = 13, lv = 1, to = 1, left = 0, q = {} })
			table.insert(fixes, "blds.hall")
		end
	end
	if type(p.res) ~= "table" then
		p.res = {}
		table.insert(fixes, "res")
	end
	local cap = City.cap(p)
	for _, k in ipairs(Config.Res) do
		local v = num(p.res[k], 0)
		if v > cap then
			v = cap
		end
		if v ~= p.res[k] then
			table.insert(fixes, "res." .. k)
		end
		p.res[k] = v
	end
	for _, name in ipairs({ "home", "wounded", "carry", "pend" }) do
		if type(p[name]) ~= "table" then
			p[name] = { inf = 0, arc = 0, cav = 0, siege = 0 }
			table.insert(fixes, name)
		end
		for _, t in ipairs(Config.TroopOrder) do
			local v = math.floor(num(p[name][t], 0))
			if v ~= p[name][t] then
				table.insert(fixes, name .. "." .. t)
			end
			p[name][t] = v
		end
	end
	p.hallHp = num(p.hallHp, Config.hallHp(City.hall(p)))
	if p.hallHp <= 0 then
		p.hallHp = Config.hallHp(City.hall(p))
		table.insert(fixes, "hallHp")
	end
	p.wallHp = num(p.wallHp, 0)
	local defStats = { kills = 0, dead = 0, camps = 0, forts = 0, raids = 0, gathered = 0, trained = 0, built = 0, marches = 0, cityHits = 0, cityLost = 0, warWins = 0, warLosses = 0 }
	if type(p.stats) ~= "table" then
		p.stats = defStats
		table.insert(fixes, "stats")
	else
		for k, dv in pairs(defStats) do
			if p.stats[k] ~= nil and (type(p.stats[k]) ~= "number" or p.stats[k] ~= p.stats[k] or p.stats[k] == math.huge or p.stats[k] < 0) then
				p.stats[k] = dv
				table.insert(fixes, "stats." .. k)
			elseif p.stats[k] == nil then
				p.stats[k] = dv
			end
		end
	end
	if type(p.cmds) ~= "table" then
		p.cmds = {}
		table.insert(fixes, "cmds")
	end
	for _, c in ipairs(Config.Commanders) do
		local st = p.cmds[c.id]
		if type(st) ~= "table" then
			p.cmds[c.id] = { lv = 1, xp = 0 }
			table.insert(fixes, "cmds." .. c.id)
		else
			st.lv = Util.clamp(math.floor(num(st.lv, 1)), 1, 10)
			st.xp = math.floor(num(st.xp, 0))
		end
	end
	if type(p.receipts) ~= "table" then
		p.receipts = {}
		table.insert(fixes, "receipts")
	else
		for i = #p.receipts, 1, -1 do
			if type(p.receipts[i]) ~= "string" then
				table.remove(p.receipts, i)
			end
		end
	end
	if type(p.claimedRewards) ~= "table" then
		p.claimedRewards = {}
		table.insert(fixes, "claimedRewards")
	else
		for k, v in pairs(p.claimedRewards) do
			if type(k) ~= "string" or k == "" then
				p.claimedRewards[k] = nil
			elseif v ~= true and type(v) ~= "number" then
				p.claimedRewards[k] = true
			end
		end
	end
	if type(p.quests) ~= "table" then
		p.quests = { day = 0, list = {} }
		table.insert(fixes, "quests")
	else
		p.quests.day = math.floor(num(p.quests.day, 0))
		if type(p.quests.list) ~= "table" then
			p.quests.list = {}
		end
	end
	if type(p.login) ~= "table" then
		p.login = { day = 0, streak = 0 }
		table.insert(fixes, "login")
	else
		p.login.day = math.floor(num(p.login.day, 0))
		p.login.streak = math.floor(num(p.login.streak, 0))
	end
	p.score = math.floor(num(p.score, 0))
	p.best = math.floor(math.max(num(p.best, 0), p.score))
	p.healAcc = num(p.healAcc, 0)
	p.protectUntil = math.floor(num(p.protectUntil, 0))
	p.tut = math.floor(Util.clamp(num(p.tut, 1), 1, #Config.Tutorial + 1))
	p.tutDone = p.tutDone == true
	p.starter = p.starter == true
	p.intro = p.intro == true
	p.vip = p.vip == true
	return fixes
end

function Session.join(player)
	local uid = player.UserId
	while not Session.ready do
		task.wait(0.5)
		if not player.Parent then
			return
		end
	end
	if Session.profiles[uid] or not player.Parent then
		return
	end

	-- профиль, не сохранённый при прошлом выходе (сбой DataStore), — самая свежая копия: берём её
	local pend = Session.pending[uid]
	local data, status
	local acquiredLock = false
	if pend then
		Session.pending[uid] = nil
		data, status = pend.p, "ok"
	else
		data, status = loadProfile(player)
		acquiredLock = (status == "ok" or status == "new")
	end

	local function abortJoin(kickMsg)
		if pend then
			Session.pending[uid] = pend
		end
		if acquiredLock then
			acquiredLock = false
			local relOk, relStatus = Store.releaseLock(uid)
			if not relOk and relStatus == "error" then
				Session.pendingLockRelease[uid] = true
				warn("[Blockdoms] не удалось снять блокировку профиля " .. tostring(uid) .. " — поставлено в очередь повтора")
			end
		end
		if kickMsg then
			Session.kick(player, kickMsg)
		end
	end

	if not player.Parent then
		abortJoin(nil)
		return
	end
	if status == "locked" then
		abortJoin("Профиль открыт на другом сервере. Попробуйте через минуту.")
		return
	end
	if status == "corrupt" then
		warn("[Blockdoms] вход " .. tostring(uid) .. " отклонён: повреждённый профиль не перезаписан")
		abortJoin("Ошибка чтения профиля. Ваш прогресс сохранён — попробуйте зайти позже или обратитесь в поддержку.")
		return
	end
	if status == "error" then
		warn("[Blockdoms] вход " .. tostring(uid) .. " отклонён: DataStore временно недоступен")
		abortJoin("Сервис сохранений временно недоступен. Ваш прогресс в безопасности — попробуйте зайти позже.")
		return
	end
	if status == "offline" and not isStudioMode() then
		warn("[Blockdoms] вход " .. tostring(uid) .. " отклонён: DataStore отключён на игровом сервере")
		abortJoin("Сервис сохранений недоступен. Попробуйте зайти позже.")
		return
	end

	-- Сохраняем привязку игрока к его городскому участку при повторном входе (homePlot)
	local preferredPlot = (status == "ok" and type(data) == "table" and tonumber(data.homePlot)) or nil
	local slot = nil
	if preferredPlot then
		local pf = math.floor(preferredPlot)
		if pf >= 1 and pf <= #Session.plots and not Session.plots[pf].uid then
			slot = pf
		end
	end
	if not slot then
		for i, pl in ipairs(Session.plots) do
			if not pl.uid then
				slot = i
				break
			end
		end
	end
	if not slot then
		abortJoin("Все города заняты. Попробуйте другой сервер.")
		return
	end

	local p
	local noSave = false
	local okInit, initErr = pcall(function()
		if status == "ok" then
			p = Util.defaults(data, Session.defaultProfile(uid))
			local fixes = Session.validate(p)
			if #fixes > 0 then
				warn("[Blockdoms] профиль " .. uid .. " исправлен: " .. table.concat(fixes, ", "))
			end
		elseif status == "new" then
			p = Session.defaultProfile(uid)
			-- новый игрок защищён от нападений первые Config.Protect секунд
			p.protectUntil = os.time() + Config.Protect
		elseif status == "offline" and isStudioMode() then
			-- отдельный тестовый режим ТОЛЬКО для Roblox Studio без DataStore
			p = Session.defaultProfile(uid)
			noSave = true
		else
			error("unexpected_status:" .. tostring(status))
		end
		p.uid = uid
		p.vip = Session.vipCheck and Session.vipCheck(uid) or false
	end)
	if not okInit then
		warn("[Blockdoms] ошибка инициализации профиля " .. tostring(uid) .. ": " .. tostring(initErr))
		abortJoin("Не удалось загрузить профиль. Попробуйте зайти позже.")
		return
	end

	-- повторная проверка: игрок мог отключиться во время инициализации или уже войти параллельно
	if not player.Parent or Session.profiles[uid] or Session.plots[slot].uid then
		abortJoin(nil)
		return
	end

	Session.pendingLockRelease[uid] = nil
	p.homePlot = slot
	Session.profiles[uid] = p
	Session.rt[uid] = { plot = slot, name = player.Name, player = player, color = slot, noSave = noSave }
	Session.plots[slot].uid = uid
	placeCharacter(player, uid)

	for _, msg in ipairs(Progress.dailyLogin(p)) do
		Session.notify(uid, msg.text, msg.kind)
	end
	for _, msg in ipairs(Progress.ensureQuests(p) and { { text = "Новые ежедневные задания открыты", kind = "info" } } or {}) do
		Session.notify(uid, msg.text, msg.kind)
	end
	if noSave then
		Session.notify(uid, "Тестовый режим Studio: сохранения недоступны (включите Enable Studio Access to API Services)", "warn")
	else
		Session.notify(uid, "Добро пожаловать в Blockdoms! Ваш город ждёт.", "good")
	end
end

function Session.leave(player)
	local uid = player.UserId
	local p = Session.profiles[uid]
	if not p then
		return
	end
	local rt = Session.rt[uid]
	if rt and not rt.noSave then
		local ok = Session.save(uid, true)
		if not ok then
			-- DataStore недоступен: профиль остаётся в памяти и будет записан при следующей попытке
			Session.pending[uid] = { p = p, tries = 1 }
			warn("[Blockdoms] профиль " .. uid .. " не сохранён при выходе — повтор записи поставлен в очередь")
		end
	end
	if rt and Session.plots[rt.plot] then
		Session.plots[rt.plot].uid = nil
	end
	Session.profiles[uid] = nil
	Session.rt[uid] = nil
end

-- Повтор записи профилей, не сохранённых при выходе. Возвращает число успешно записанных.
function Session.retryPending()
	local done = 0
	for uid, e in pairs(Session.pending) do
		local ok, status = Store.save(uid, e.p, true)
		if ok then
			Session.pending[uid] = nil
			Store.setScore(uid, e.p.score)
			done = done + 1
		elseif status == "lost" or status == "corrupt" then
			Session.pending[uid] = nil
			warn("[Blockdoms] повтор записи профиля " .. tostring(uid) .. " остановлен: " .. tostring(status))
		else
			e.tries = e.tries + 1
		end
	end
	for uid in pairs(Session.pendingLockRelease) do
		if Session.profiles[uid] then
			Session.pendingLockRelease[uid] = nil
		else
			local ok, status = Store.releaseLock(uid)
			if ok or status == "not_owned" or status == "missing" then
				Session.pendingLockRelease[uid] = nil
				done = done + 1
			end
		end
	end
	return done
end

-- Награда за альянсовую войну, алтарь или системная награда: очки, золото и ресурсы (идемпотентно по c.id)
function Session.credit(uid, c)
	local p = Session.get(uid)
	if not p or type(c) ~= "table" then
		return false, "offline"
	end
	local rid = (type(c.id) == "string" and c.id ~= "") and c.id or nil
	if rid then
		p.claimedRewards = p.claimedRewards or {}
		if p.claimedRewards[rid] then
			return true, "duplicate"
		end
	end
	if type(c.score) == "number" and c.score == c.score and c.score ~= math.huge and c.score > 0 then
		p.score = p.score + c.score
		p.best = math.max(p.best or 0, p.score)
	end
	local resAdd = {}
	local hasRes = false
	for _, rk in ipairs({ "food", "wood", "stone", "gold" }) do
		local v = c[rk]
		if type(v) == "number" and v == v and v ~= math.huge and v > 0 then
			resAdd[rk] = v
			hasRes = true
		end
	end
	if hasRes then
		City.addRes(p, resAdd)
	end
	if rid then
		p.claimedRewards[rid] = os.time()
	end
	return true, "applied"
end

-- Единая производственная последовательность выхода игрока (используется и Main.server.luau, и тестами).
-- Каждый этап обёрнут в xpcall: сбой одного этапа НЕ пропускает следующие.
function Session.runPlayerRemoving(player, hooks)
	local uid = player and player.UserId
	local h = hooks or {}
	local stages = {
		{ "Match.onLeave", function() if h.onMatchLeave then h.onMatchLeave(uid) end end },
		{ "Commands.onLeave", function() if h.onCommandsLeave then h.onCommandsLeave(uid) end end },
		{ "Session.leave", function()
			if h.onSessionLeave then
				h.onSessionLeave(player)
			else
				Session.leave(player)
			end
		end },
		{ "Social.offline", function() if h.onSocialOffline then h.onSocialOffline(uid) end end },
	}
	local results = {}
	for _, st in ipairs(stages) do
		local ok, err = xpcall(st[2], debug.traceback)
		results[#results + 1] = { name = st[1], ok = ok, err = ok and nil or tostring(err) }
		if not ok then
			warn(string.format("[Blockdoms] PlayerRemoving этап %s (uid=%s) завершился ошибкой: %s", st[1], tostring(uid), tostring(err)))
		end
	end
	return results
end

return Session
