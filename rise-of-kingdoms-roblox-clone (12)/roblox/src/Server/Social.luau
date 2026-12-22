--[[
	Blockdoms — альянсы, дипломатия, межсерверный каталог и альянсовые войны (ServerScriptService/Server/Social).

	Хранение в DataStore (Blockdoms_Alliances_v1) и OrderedDataStore (Blockdoms_AllianceRank_v1):
	• a_<id>      — документ альянса: название, тег, лидер, состав (members), карточки участников (memberInfo),
	                активные войны (activeWars), дипломатические партнёры (partners), история (history),
	                отметки выданных наград (rewardedWars) и журнал объявлений войн (warDecls).
	• m_<uid>     — членство игрока: id альянса или 0 (атомарный захват через UpdateAsync).
	• inv_<uid>   — межсерверные приглашения игрока с одноразовым токеном и сроком expiresAt.
	• r_<lo>_<hi> — дипломатическое отношение пары альянсов: neutral | allied | war.
	• wars_index  — список ключей активных войн; защищён ретраями и авто-восстановлением recoverWarIndex().
	• pc_<uid>    — отложенные награды за войну для участников на других серверах или офлайн.
	• OrderedDataStore (Blockdoms_AllianceRank_v1) — межсерверный рейтинг альянсов с пагинацией без гигантского документа.
]]
local DataStoreService = game:GetService("DataStoreService")
local HttpService = nil
pcall(function()
	HttpService = game:GetService("HttpService")
end)
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Session = require(script.Parent:WaitForChild("Session"))

local function generateGuid(prefix)
	if HttpService then
		local ok, guid = pcall(function()
			return HttpService:GenerateGUID(false)
		end)
		if ok and type(guid) == "string" and guid ~= "" then
			return guid
		end
	end
	return tostring(prefix or "id") .. "-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
end

local function jitterWait(attempt)
	local base = math.min(2.5, 0.25 * (2 ^ (attempt - 1)))
	task.wait(base + math.random() * 0.25)
end

local Social = {
	alliances = {}, -- id -> альянс (кэш)
	byUid = {}, -- uid -> id альянса (кэш членства)
	invites = {}, -- uid -> кэш активных приглашений игрока
	relCache = {}, -- ключ пары -> { doc, t }
	knownWars = {}, -- ключ пары -> документ активной войны
	pendingIndexAdd = {}, -- ключ пары -> warId (ожидает добавления в wars_index после сбоя DataStore)
	pendingIndexRem = {}, -- ключ пары -> true (ожидает удаления из wars_index)
	pendingRankSync = {}, -- id -> rating (ожидает обновления в OrderedDataStore)
	pendingRelease = {}, -- uid -> allianceId (ожидает снятия m_<uid> после сбоя DataStore)
	pendingInviteRem = {}, -- uid -> { { id, token }... } (ожидает удаления погашенного приглашения)
	pendingPayouts = {}, -- { aid, credit, warId } (ожидает повторной выдачи наград после сбоя DataStore)
	pendingPayoutJournal = {}, -- intentId -> intent (кэш повтора записи в постоянный журнал war_payouts_index)
	localPayoutJournal = {}, -- intentId -> intent (журнал выплат в офлайн-режиме без DataStore)
	pendingCredits = {}, -- uid -> { [rewardId] = payload } (не сохранённые в pc_<uid> награды из-за сбоя DataStore)
	pendingCreditRem = {}, -- uid -> { [rewardId] = true } (подтверждённые награды, ожидающие удаления из pc_<uid>)
	localCredits = {}, -- uid -> { payload... } (очередь наград в офлайн-режиме без DataStore)
	draining = {}, -- uid -> true (защита от повторного входа в drainCredits)
	seenMsgs = {}, -- msgKey -> t (дедупликация повторно доставленных сообщений MessagingService)
	dirCache = nil, -- короткий кэш первой страницы каталога для Snapshot
	nextId = 1,
	now = function()
		return os.time()
	end,
}
Social.MAX_MEMBERS = Config.AllyMaxMembers or 15
Social.INVITE_TTL = Config.InviteTTL or 300
Social.PENDING_INVITE_TTL = 60
Social.REL_TTL = 15
Social.ALLY_TTL = 10
Social.DIR_TTL = 10
Social.HISTORY_MAX = 20
Social.INDEX_KEY = "wars_index"
Social.PAYOUT_INDEX_KEY = "war_payouts_index"
Social.REVALIDATE_EVERY = 30
Social.origin = tostring(game.JobId) .. ":" .. generateGuid("srv")
Social.stats = {
	published = 0,
	publishFailed = 0,
	received = 0,
	resynced = 0,
	revalidated = 0,
	indexRecovered = 0,
}

local ds = nil
local rankDs = nil
Social.enabled = false
do
	local ok, store = pcall(function()
		return DataStoreService:GetDataStore(Config.AllianceStoreName or "Blockdoms_Alliances_v1")
	end)
	if ok and store then
		ds = store
		Social.enabled = true
	end
	local okR, rStore = pcall(function()
		return DataStoreService:GetOrderedDataStore(Config.AllianceRankStoreName or "Blockdoms_AllianceRank_v1")
	end)
	if okR and rStore then
		rankDs = rStore
	end
end

local messaging = nil
pcall(function()
	messaging = game:GetService("MessagingService")
end)

---------------------------------------------------------------- служебное

local function trim(s)
	return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

local function now()
	return Social.now()
end

local function clone(t)
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for k, v in pairs(t) do
		out[k] = clone(v)
	end
	return out
end

-- Регистронезависимое приведение к нижнему регистру (ASCII + русская кириллица UTF-8)
local CYR_UPPER = {
	["А"] = "а", ["Б"] = "б", ["В"] = "в", ["Г"] = "г", ["Д"] = "д", ["Е"] = "е", ["Ё"] = "ё",
	["Ж"] = "ж", ["З"] = "з", ["И"] = "и", ["Й"] = "й", ["К"] = "к", ["Л"] = "л", ["М"] = "м",
	["Н"] = "н", ["О"] = "о", ["П"] = "п", ["Р"] = "р", ["С"] = "с", ["Т"] = "т", ["У"] = "у",
	["Ф"] = "ф", ["Х"] = "х", ["Ц"] = "ц", ["Ч"] = "ч", ["Ш"] = "ш", ["Щ"] = "щ", ["Ъ"] = "ъ",
	["Ы"] = "ы", ["Ь"] = "ь", ["Э"] = "э", ["Ю"] = "ю", ["Я"] = "я",
}
local CYR_LOWER_TO_UPPER = {}
for u, l in pairs(CYR_UPPER) do
	CYR_LOWER_TO_UPPER[l] = u
end

local function lowerUtf8(s)
	s = string.lower(s or "")
	return (string.gsub(s, "[\208-\209][\128-\191]", function(ch)
		return CYR_UPPER[ch] or ch
	end))
end

local function upperUtf8(s)
	s = string.upper(s or "")
	return (string.gsub(s, "[\208-\209][\128-\191]", function(ch)
		return CYR_LOWER_TO_UPPER[ch] or ch
	end))
end

local function dsCall(method, ...)
	if not ds then
		return false, nil
	end
	local args = { ... }
	local ok, res = pcall(function()
		return ds[method](ds, table.unpack(args))
	end)
	return ok, res
end

local function rankCall(method, ...)
	if not rankDs then
		return false, nil
	end
	local args = { ... }
	local ok, res = pcall(function()
		return rankDs[method](rankDs, table.unpack(args))
	end)
	return ok, res
end

function Social.filter(uid, text)
	local ok, out = pcall(function()
		local TextService = game:GetService("TextService")
		local result = TextService:FilterStringAsync(text, uid)
		return result:GetNonChatStringForBroadcastAsync()
	end)
	if ok then
		return out
	end
	return nil
end

local warSeq = 0
function Social.newWarId()
	if HttpService then
		local ok, guid = pcall(function()
			return HttpService:GenerateGUID(false)
		end)
		if ok and type(guid) == "string" and guid ~= "" then
			return guid
		end
	end
	warSeq = warSeq + 1
	return tostring(Social.origin) .. "-" .. tostring(math.floor(now())) .. "-" .. tostring(warSeq) .. "-" .. tostring(math.random(100000, 999999))
end

local function relKey(a, b)
	local lo, hi = math.min(a, b), math.max(a, b)
	return lo .. "_" .. hi
end

local function isActiveWarDoc(doc, t)
	if type(doc) ~= "table" or doc.state ~= "war" or doc.status ~= "active" then
		return false
	end
	if doc.endsAt and t >= doc.endsAt then
		return false
	end
	return true
end

---------------------------------------------------------------- рейтинг и межсерверный индекс альянсов

local function computeAllianceScore(a)
	local score = 0
	local info = a.memberInfo or {}
	for _, u in ipairs(a.members or {}) do
		local p = Session.get(u)
		if p then
			score = score + math.floor(p.score or 0)
		else
			local mi = info[tostring(u)]
			if mi and mi.score then
				score = score + math.floor(mi.score)
			end
		end
	end
	return math.floor(score)
end

local function computeRankValue(a)
	local score = computeAllianceScore(a)
	local regions = Session.territory and Session.territory.ofAlliance(a.id) or 0
	-- +1 чтобы альянс с 0 очков тоже присутствовал в OrderedDataStore (> 0)
	return math.max(1, score + regions * 200 + 1)
end

local function syncRank(a)
	if not a or not a.id then
		return false
	end
	Social.dirCache = nil
	if not Social.enabled or not rankDs then
		return true
	end
	local val = computeRankValue(a)
	local ok = rankCall("SetAsync", tostring(a.id), val)
	if ok then
		Social.pendingRankSync[a.id] = nil
	else
		Social.pendingRankSync[a.id] = val
	end
	return ok
end

local function removeRank(id)
	Social.dirCache = nil
	Social.pendingRankSync[id] = nil
	if not Social.enabled or not rankDs then
		return true
	end
	return (rankCall("RemoveAsync", tostring(id)))
end

local function playerSummary(uid, prev)
	local rt = Session.rtOf(uid)
	local p = Session.get(uid)
	local name = (rt and rt.name) or (prev and prev.name)
	if not name or name == "" then
		local ok, resolved = pcall(function()
			return game:GetService("Players"):GetNameFromUserIdAsync(uid)
		end)
		if ok and type(resolved) == "string" and resolved ~= "" then
			name = resolved
		else
			name = "Игрок" .. tostring(uid)
		end
	end
	local score = p and math.floor(p.score or 0) or (prev and prev.score or 0)
	return { name = name, score = math.floor(score) }
end

---------------------------------------------------------------- кэш альянсов

local function applyDoc(doc)
	local id = doc.id
	local old = Social.alliances[id]
	local members = {}
	for _, u in ipairs(doc.members or {}) do
		table.insert(members, u)
	end
	if old then
		for _, u in ipairs(old.members) do
			local stillIn = false
			for _, m in ipairs(members) do
				if m == u then
					stillIn = true
					break
				end
			end
			if not stillIn and Social.byUid[u] == id then
				Social.byUid[u] = nil
			end
		end
	end
	local memberSet = {}
	for _, u in ipairs(members) do
		memberSet[u] = true
	end
	local officers, officerSet = {}, {}
	if type(doc.officers) == "table" then
		for _, oid in ipairs(doc.officers) do
			if memberSet[oid] and oid ~= doc.leader and not officerSet[oid] then
				officerSet[oid] = true
				officers[#officers + 1] = oid
			end
		end
	end
	local roles = {}
	local memberInfo = clone(doc.memberInfo or {})
	for _, u in ipairs(members) do
		roles[u] = (u == doc.leader) and "leader" or (officerSet[u] and "officer" or "member")
		Social.byUid[u] = id
		local key = tostring(u)
		if Session.get(u) or not memberInfo[key] then
			memberInfo[key] = playerSummary(u, memberInfo[key])
		end
	end
	if id >= Social.nextId then
		Social.nextId = id + 1
	end
	if #members == 0 then
		Social.alliances[id] = nil
		return nil
	end
	local a = {
		id = id,
		name = doc.name,
		tag = doc.tag,
		leader = doc.leader,
		officers = officers,
		members = members,
		memberInfo = memberInfo,
		roles = roles,
		created = doc.created or 0,
		history = doc.history or {},
		activeWars = doc.activeWars or {},
		partners = doc.partners or {},
		warDecls = doc.warDecls or {},
		rewardedWars = doc.rewardedWars or {},
		warPayouts = doc.warPayouts or {},
		fresh = now(),
	}
	Social.alliances[id] = a
	return a
end

local function dropCache(id)
	local a = Social.alliances[id]
	if a then
		for _, u in ipairs(a.members) do
			if Social.byUid[u] == id then
				Social.byUid[u] = nil
			end
		end
	end
	Social.alliances[id] = nil
end

local function toDoc(a)
	return {
		id = a.id,
		name = a.name,
		tag = a.tag,
		leader = a.leader,
		members = clone(a.members),
		memberInfo = clone(a.memberInfo or {}),
		created = a.created,
		history = clone(a.history or {}),
		activeWars = clone(a.activeWars or {}),
		partners = clone(a.partners or {}),
		warDecls = clone(a.warDecls or {}),
		rewardedWars = clone(a.rewardedWars or {}),
		warPayouts = clone(a.warPayouts or {}),
	}
end

local function fetchDoc(id)
	local ok, doc = dsCall("GetAsync", "a_" .. id)
	if ok and type(doc) == "table" and doc.id then
		return true, doc
	end
	return ok, nil
end

function Social.getAlliance(id, fresh)
	if not id or id == 0 then
		return nil
	end
	local a = Social.alliances[id]
	if a and not fresh and now() - (a.fresh or 0) < Social.ALLY_TTL then
		return a
	end
	if not Social.enabled then
		return a
	end
	local ok, doc = fetchDoc(id)
	if ok and doc then
		return applyDoc(doc)
	end
	if ok and not doc then
		dropCache(id)
		return nil
	end
	return a
end

---------------------------------------------------------------- членство и атомарные изменения

local function claimMember(uid, id)
	if not Social.enabled then
		return true, true
	end
	for attempt = 1, 3 do
		local claimed = false
		local ok = dsCall("UpdateAsync", "m_" .. uid, function(old)
			claimed = false
			if old ~= nil and old ~= 0 and old ~= id then
				return nil
			end
			claimed = true
			return id
		end)
		if ok then
			return true, claimed
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	return false, false
end

local function releaseMember(uid, id)
	if not Social.enabled then
		Social.pendingRelease[uid] = nil
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", "m_" .. uid, function(old)
			if old == id then
				return 0
			end
			return nil
		end)
		if ok then
			if Social.pendingRelease[uid] == id then
				Social.pendingRelease[uid] = nil
			end
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	Social.pendingRelease[uid] = id
	return false
end

local function mutate(id, op)
	if not Social.enabled then
		local a = Social.alliances[id]
		if not a then
			return "Альянс не найден"
		end
		local doc = toDoc(a)
		local err = op(doc)
		if err then
			return err
		end
		applyDoc(doc)
		return nil
	end
	for attempt = 1, 4 do
		local err, result = nil, nil
		local ok = dsCall("UpdateAsync", "a_" .. id, function(old)
			err, result = nil, nil
			if type(old) ~= "table" or not old.id then
				err = "Альянс не найден"
				return nil
			end
			local copy = clone(old)
			copy.memberInfo = copy.memberInfo or {}
			copy.activeWars = copy.activeWars or {}
			copy.partners = copy.partners or {}
			copy.warDecls = copy.warDecls or {}
			copy.rewardedWars = copy.rewardedWars or {}
			copy.warPayouts = copy.warPayouts or {}
			local e = op(copy)
			if e then
				err = e
				return nil
			end
			result = copy
			return copy
		end)
		if ok then
			if err then
				return err
			end
			if result then
				applyDoc(result)
				return nil
			end
			return "Альянс не найден"
		end
		if attempt < 4 then
			jitterWait(attempt)
		end
	end
	return "Сервер занят, попробуйте позже"
end

local function takeId()
	if not Social.enabled then
		local id = Social.nextId
		Social.nextId = id + 1
		return id
	end
	for attempt = 1, 3 do
		local got = nil
		local ok = dsCall("UpdateAsync", "counter", function(old)
			got = (old or 0) + 1
			return got
		end)
		if ok and got then
			return got
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	return nil
end

---------------------------------------------------------------- создание, вступление, выход

local function ensureLoaded(uid)
	if Social.enabled and uid and not Social.byUid[uid] then
		Social.loadFor(uid)
	end
end

function Social.create(uid, name)
	if Social.info(uid) then
		return "Вы уже состоите в альянсе"
	end
	name = trim(name or "")
	local len = utf8.len(name) or #name
	if len < 3 or len > 18 then
		return "Название альянса: от 3 до 18 символов"
	end
	local clean = Social.filter(uid, name)
	clean = trim(clean or "")
	local cleanLen = utf8.len(clean) or #clean
	if clean == "" or cleanLen < 3 then
		return "Название не прошло проверку"
	end
	local id = takeId()
	if not id then
		return "Сервер занят, попробуйте позже"
	end
	local tagRaw = string.sub(clean, 1, (utf8.offset(clean, 4) or (#clean + 1)) - 1)
	local doc = {
		id = id,
		name = clean,
		tag = upperUtf8(tagRaw),
		leader = uid,
		members = { uid },
		memberInfo = { [tostring(uid)] = playerSummary(uid, nil) },
		created = now(),
		history = {},
		activeWars = {},
		partners = {},
		warDecls = {},
		rewardedWars = {},
		warPayouts = {},
	}
	local okC, claimed = claimMember(uid, id)
	if not okC then
		return "Сервер занят, попробуйте позже"
	end
	if not claimed then
		return "Вы уже состоите в альянсе"
	end
	if Social.enabled then
		local ok = dsCall("SetAsync", "a_" .. id, doc)
		if not ok then
			releaseMember(uid, id)
			return "Не удалось создать альянс, попробуйте позже"
		end
	end
	local a = applyDoc(doc)
	syncRank(a)
	Social.publish("ally_sync", { id = id })
	local rt = Session.rtOf(uid)
	Session.announce("Создан альянс [" .. doc.tag .. "] " .. doc.name .. " (" .. (rt and rt.name or "?") .. ")", "good")
	Social.publish("ally_new", { id = id, name = doc.name, tag = doc.tag, who = rt and rt.name or "" })
	return nil
end

function Social.join(uid, id)
	if Social.info(uid) then
		return "Сначала выйдите из текущего альянса"
	end
	local a = Social.getAlliance(id, true)
	if not a then
		return "Альянс не найден"
	end
	if #a.members >= Social.MAX_MEMBERS then
		return "В альянсе нет мест"
	end
	local okJ, claimedJ = claimMember(uid, id)
	if not okJ then
		return "Сервер занят, попробуйте позже"
	end
	if not claimedJ then
		return "Вы уже состоите в другом альянсе"
	end
	local summaryInfo = playerSummary(uid, nil)
	local err = mutate(id, function(doc)
		for _, m in ipairs(doc.members) do
			if m == uid then
				doc.memberInfo[tostring(uid)] = summaryInfo
				return nil
			end
		end
		if #doc.members >= Social.MAX_MEMBERS then
			return "В альянсе нет мест"
		end
		table.insert(doc.members, uid)
		doc.memberInfo[tostring(uid)] = summaryInfo
		return nil
	end)
	if err then
		releaseMember(uid, id)
		return err
	end
	syncRank(Social.alliances[id])
	Social.publish("ally_sync", { id = id })
	return nil
end

-- Проверяет, есть ли незавершённые выплаты для альянса aid (в памяти и в постоянном журнале war_payouts_index).
-- Возвращает (hasPending, checkOk). При сбое чтения DataStore возвращает (true, false) — безопасный отказ от удаления.
local function intentMentionsAlliance(intent, aid)
	if type(intent) ~= "table" then
		return false
	end
	if intent.aid == aid or intent.winner == aid or intent.loser == aid then
		return true
	end
	if type(intent.entries) == "table" then
		for _, entry in ipairs(intent.entries) do
			if type(entry) == "table" and entry.aid == aid then
				return true
			end
		end
	end
	return false
end

local function allianceHasPendingPayout(aid)
	for _, job in ipairs(Social.pendingPayouts) do
		if job.aid == aid then
			return true, true
		end
	end
	for _, intent in pairs(Social.pendingPayoutJournal) do
		if intentMentionsAlliance(intent, aid) then
			return true, true
		end
	end
	if not Social.enabled then
		for _, intent in pairs(Social.localPayoutJournal) do
			if intentMentionsAlliance(intent, aid) then
				return true, true
			end
		end
		local a = Social.alliances[aid]
		if a and a.warPayouts and next(a.warPayouts) ~= nil then
			return true, true
		end
		return false, true
	end
	local ok, map = dsCall("GetAsync", Social.PAYOUT_INDEX_KEY)
	if not ok then
		return true, false
	end
	if type(map) == "table" then
		for _, intent in pairs(map) do
			if intentMentionsAlliance(intent, aid) then
				return true, true
			end
		end
	end
	return false, true
end

function Social.leave(uid)
	ensureLoaded(uid)
	local id = Social.byUid[uid]
	if not id then
		return "Вы не в альянсе"
	end
	local a = Social.alliances[id]
	local tag = a and a.tag or "?"
	-- Если уходит последний участник, сначала проверяем и не допускаем расформирования при незавершённых выплатах
	local isLikelyLast = a and #a.members <= 1
	if isLikelyLast then
		local hasPend = allianceHasPendingPayout(id)
		if hasPend then
			Social.resumePayouts(id)
			Social.recoverPayoutJournal()
			local stillPend, okCheck = allianceHasPendingPayout(id)
			if stillPend or not okCheck then
				return "Нельзя распустить альянс: есть незавершённые выплаты за войны. Попробуйте позже."
			end
		end
	end
	local removed = false
	local err = mutate(id, function(doc)
		local rest = {}
		for _, m in ipairs(doc.members) do
			if m == uid then
				removed = true
			else
				table.insert(rest, m)
			end
		end
		if not removed then
			return "Вы не в альянсе"
		end
		if #rest == 0 and doc.warPayouts and next(doc.warPayouts) ~= nil then
			return "Нельзя распустить альянс: есть незавершённые выплаты за войны. Попробуйте позже."
		end
		doc.members = rest
		doc.memberInfo[tostring(uid)] = nil
		if type(doc.officers) == "table" then
			local kept = {}
			for _, oid in ipairs(doc.officers) do
				if oid ~= uid then
					kept[#kept + 1] = oid
				end
			end
			doc.officers = kept
		end
		if doc.leader == uid and #rest > 0 then
			doc.leader = rest[1]
			if type(doc.officers) == "table" then
				local kept = {}
				for _, oid in ipairs(doc.officers) do
					if oid ~= doc.leader then
						kept[#kept + 1] = oid
					end
				end
				doc.officers = kept
			end
		end
		return nil
	end)
	if err == "Вы не в альянсе" then
		releaseMember(uid, id)
		Social.byUid[uid] = nil
		return err
	end
	if err then
		return err
	end
	releaseMember(uid, id)
	Social.byUid[uid] = nil
	local after = Social.alliances[id]
	if not after then
		-- Дополнительная защита перед удалением документа альянса: при сбое проверки или наличии выплат не удаляем!
		local stillPend, okCheck = allianceHasPendingPayout(id)
		if not stillPend and okCheck then
			if Social.enabled then
				dsCall("RemoveAsync", "a_" .. id)
			end
			removeRank(id)
			Session.announce("Альянс [" .. tag .. "] распущен", "info")
			Social.publish("ally_sync", { id = id, gone = true, uid = uid })
		else
			warn("[Blockdoms] документ альянса " .. tostring(id) .. " сохранён до завершения выплат за войны")
		end
	else
		syncRank(after)
		Social.publish("ally_sync", { id = id, uid = uid })
	end
	return nil
end

function Social.kick(leaderUid, targetUid)
	ensureLoaded(leaderUid)
	local id = Social.byUid[leaderUid]
	if not id then
		return "Вы не в альянсе"
	end
	local err = mutate(id, function(doc)
		if doc.leader ~= leaderUid then
			return "Исключать может только лидер"
		end
		if targetUid == leaderUid then
			return "Лидер не может исключить себя"
		end
		local rest, found = {}, false
		for _, m in ipairs(doc.members) do
			if m == targetUid then
				found = true
			else
				table.insert(rest, m)
			end
		end
		if not found then
			return "Игрок не в вашем альянсе"
		end
		doc.members = rest
		doc.memberInfo[tostring(targetUid)] = nil
		if type(doc.officers) == "table" then
			local kept = {}
			for _, oid in ipairs(doc.officers) do
				if oid ~= targetUid then
					kept[#kept + 1] = oid
				end
			end
			doc.officers = kept
		end
		return nil
	end)
	if err then
		return err
	end
	releaseMember(targetUid, id)
	if Social.byUid[targetUid] == id then
		Social.byUid[targetUid] = nil
	end
	syncRank(Social.alliances[id])
	Session.notify(targetUid, "Вас исключили из альянса", "warn")
	Social.publish("ally_sync", { id = id, uid = targetUid, kicked = true })
	return nil
end

function Social.transfer(leaderUid, targetUid)
	ensureLoaded(leaderUid)
	local id = Social.byUid[leaderUid]
	if not id then
		return "Вы не в альянсе"
	end
	local err = mutate(id, function(doc)
		if doc.leader ~= leaderUid then
			return "Передать лидерство может только лидер"
		end
		for _, m in ipairs(doc.members) do
			if m == targetUid then
				doc.leader = targetUid
				if type(doc.officers) == "table" then
					local kept = {}
					for _, oid in ipairs(doc.officers) do
						if oid ~= targetUid then
							kept[#kept + 1] = oid
						end
					end
					doc.officers = kept
				end
				return nil
			end
		end
		return "Игрок не в вашем альянсе"
	end)
	if err then
		return err
	end
	local rt = Session.rtOf(targetUid)
	local a = Social.alliances[id]
	local mi = a and a.memberInfo and a.memberInfo[tostring(targetUid)]
	local tName = (rt and rt.name) or (mi and mi.name) or "игрок"
	Session.announce("Новый лидер альянса: " .. tName, "info")
	Social.publish("ally_sync", { id = id })
	return nil
end

function Social.info(uid)
	local id = Social.byUid[uid]
	local a = id and Social.alliances[id]
	if not a then
		return nil
	end
	local off = {}
	if type(a.officers) == "table" then
		for i, oid in ipairs(a.officers) do off[i] = oid end
	end
	return {
		id = a.id,
		name = a.name,
		tag = a.tag,
		role = Social.roleOf(uid),
		leader = a.leader,
		n = #a.members,
		max = Social.MAX_MEMBERS,
		officers = off,
	}
end

function Social.allyOf(uid)
	return Social.byUid[uid] or 0
end

-- Роли альянса (лидер / до Config.AllyMaxOfficers офицеров / участник). Проверяется только на сервере.
function Social.roleOf(uid)
	local id = Social.byUid[uid]
	if not id then
		return nil
	end
	local a = Social.alliances[id]
	if not a then
		return nil
	end
	if a.leader == uid then
		return "leader"
	end
	if type(a.officers) == "table" then
		for _, oid in ipairs(a.officers) do
			if oid == uid then
				return "officer"
			end
		end
	end
	return "member"
end

function Social.canManageTerritory(uid)
	local r = Social.roleOf(uid)
	return r == "leader" or r == "officer"
end

function Social.officersOf(aid)
	local a = Social.alliances[aid]
	if not a or type(a.officers) ~= "table" then
		return {}
	end
	return clone(a.officers)
end

-- Назначение или снятие офицера лидером альянса (promote = true/false)
function Social.setOfficer(leaderUid, targetUid, promote)
	local aid = Social.byUid[leaderUid]
	if not aid then
		return "Вы не состоите в альянсе"
	end
	local a = Social.alliances[aid]
	if not a or a.leader ~= leaderUid then
		return "Только лидер может назначать офицеров"
	end
	if targetUid == leaderUid then
		return "Лидер уже имеет полные права"
	end
	local maxOff = Config.AllyMaxOfficers or 2
	local function apply(doc)
		doc.officers = type(doc.officers) == "table" and doc.officers or {}
		local isMember = false
		for _, m in ipairs(doc.members or {}) do
			if m == targetUid then
				isMember = true
				break
			end
		end
		if not isMember then
			return "Игрок не состоит в вашем альянсе"
		end
		local idx = nil
		for i, oid in ipairs(doc.officers) do
			if oid == targetUid then
				idx = i
				break
			end
		end
		if promote then
			if idx then
				return "Игрок уже является офицером"
			end
			if #doc.officers >= maxOff then
				return "Достигнут предел офицеров (" .. maxOff .. ")"
			end
			table.insert(doc.officers, targetUid)
		else
			if not idx then
				return "Игрок не является офицером"
			end
			table.remove(doc.officers, idx)
		end
		return nil
	end
	if Social.enabled then
		return mutate(aid, apply)
	end
	return apply(a)
end

function Social.countIn(uids, id)
	local n = 0
	for _, u in ipairs(uids) do
		if Social.byUid[u] == id then
			n = n + 1
		end
	end
	return n
end

---------------------------------------------------------------- межсерверные приглашения (DataStore + MessagingService)

local function inviteTtl()
	return Social.INVITE_TTL or Config.InviteTTL or 300
end

local function pendingInviteTtl()
	return Social.PENDING_INVITE_TTL or 60
end

local function pruneInvites(list, t)
	local out = {}
	if type(list) ~= "table" then
		return out
	end
	local pTtl = pendingInviteTtl()
	for _, inv in ipairs(list) do
		if type(inv) == "table" and type(inv.id) == "number" then
			local exp = inv.expiresAt or ((inv.t or 0) + inviteTtl())
			if t < exp then
				local pending = inv.pending == true
				local pendingAt = tonumber(inv.pendingAt) or 0
				local pendingBy = inv.pendingBy
				-- автоматически сбрасываем зависшее резервирование (если другой сервер упал в середине вступления)
				if pending and (t - pendingAt) >= pTtl then
					pending = false
					pendingAt = 0
					pendingBy = nil
				end
				table.insert(out, {
					token = inv.token or (tostring(inv.id) .. "_" .. tostring(exp)),
					id = inv.id,
					name = inv.name or "Альянс",
					tag = inv.tag or "?",
					from = inv.from or 0,
					createdAt = inv.createdAt or inv.t or t,
					expiresAt = exp,
					pending = pending or nil,
					pendingAt = pending and pendingAt or nil,
					pendingBy = pending and pendingBy or nil,
				})
			end
		end
	end
	return out
end

local function queueInviteRemoval(uid, id, token)
	Social.pendingInviteRem[uid] = Social.pendingInviteRem[uid] or {}
	table.insert(Social.pendingInviteRem[uid], { id = id, token = token })
end

local function removeInviteFromStore(uid, id, token)
	local t = now()
	if not Social.enabled then
		local clean = pruneInvites(Social.invites[uid] or {}, t)
		for i, inv in ipairs(clean) do
			if inv.id == id and (not token or inv.token == token) then
				table.remove(clean, i)
				break
			end
		end
		Social.invites[uid] = clean
		return true
	end
	for attempt = 1, 3 do
		local afterList = nil
		local ok = dsCall("UpdateAsync", "inv_" .. uid, function(old)
			afterList = nil
			local clean = pruneInvites(old or {}, t)
			local rest = {}
			local removed = false
			for _, inv in ipairs(clean) do
				if not removed and inv.id == id and (not token or inv.token == token) then
					removed = true
				else
					table.insert(rest, inv)
				end
			end
			if not removed and not (type(old) == "table" and #old ~= #clean) then
				afterList = clean
				return nil
			end
			afterList = rest
			return rest
		end)
		if ok then
			if afterList then
				Social.invites[uid] = afterList
			end
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	queueInviteRemoval(uid, id, token)
	return false
end

local function unreserveInvite(uid, id, token)
	local t = now()
	if not Social.enabled then
		for _, inv in ipairs(Social.invites[uid] or {}) do
			if inv.id == id and (not token or inv.token == token) then
				inv.pending = nil
				inv.pendingAt = nil
				inv.pendingBy = nil
				break
			end
		end
		return true
	end
	local afterList = nil
	local ok = dsCall("UpdateAsync", "inv_" .. uid, function(old)
		afterList = nil
		local clean = pruneInvites(old or {}, t)
		local changed = false
		for _, inv in ipairs(clean) do
			if inv.id == id and (not token or inv.token == token) and inv.pending then
				inv.pending = nil
				inv.pendingAt = nil
				inv.pendingBy = nil
				changed = true
				break
			end
		end
		if not changed then
			return nil
		end
		afterList = clean
		return clean
	end)
	if ok and afterList then
		Social.invites[uid] = afterList
	end
	return ok
end

-- Загружает приглашения игрока из DataStore (при входе, переподключении, сверке и приходе события)
function Social.loadInvites(uid)
	local t = now()
	if not Social.enabled then
		Social.invites[uid] = pruneInvites(Social.invites[uid] or {}, t)
		return Social.invites[uid]
	end
	local ok, raw = dsCall("GetAsync", "inv_" .. uid)
	if not ok then
		Social.invites[uid] = pruneInvites(Social.invites[uid] or {}, t)
		return Social.invites[uid]
	end
	local clean = pruneInvites(raw or {}, t)
	-- Восстановление после сбоя удаления уже погашенного приглашения
	local curAlly = Social.byUid[uid]
	if curAlly then
		local rest = {}
		local staleFound = false
		for _, inv in ipairs(clean) do
			if inv.id == curAlly then
				staleFound = true
			else
				table.insert(rest, inv)
			end
		end
		if staleFound then
			clean = rest
			removeInviteFromStore(uid, curAlly, nil)
		end
	end
	Social.invites[uid] = clean
	return clean
end

--[[
	Отправить приглашение игроку toUid (может находиться на ЛЮБОМ сервере или переподключаться).
	Хранится в DataStore (inv_<toUid>) и мгновенно оповещает через MessagingService.
]]
function Social.invite(fromUid, toUid)
	if type(toUid) ~= "number" or toUid ~= toUid or toUid == math.huge or toUid <= 0 or math.floor(toUid) ~= toUid then
		return "Укажите корректный ID игрока"
	end
	if toUid == fromUid then
		return "Нельзя пригласить самого себя"
	end
	ensureLoaded(fromUid)
	local id = Social.byUid[fromUid]
	if not id then
		return "Вы не в альянсе"
	end
	local a = Social.getAlliance(id, true)
	if not a then
		return "Альянс не найден"
	end
	if a.leader ~= fromUid then
		return "Приглашать может только лидер"
	end
	if #a.members >= Social.MAX_MEMBERS then
		return "В альянсе нет мест"
	end
	-- проверяем членство получателя межсерверно через DataStore
	if Social.enabled then
		local okM, ptr = dsCall("GetAsync", "m_" .. toUid)
		if not okM then
			return "Сервер занят, попробуйте позже"
		end
		if type(ptr) == "number" and ptr ~= 0 then
			local existing = Social.getAlliance(ptr, true)
			if existing and existing.roles[toUid] then
				return "Игрок уже в альянсе"
			end
		end
	elseif Social.byUid[toUid] then
		return "Игрок уже в альянсе"
	end

	local t = now()
	local ttl = inviteTtl()
	local entry = {
		token = generateGuid("inv"),
		id = a.id,
		name = a.name,
		tag = a.tag,
		from = fromUid,
		createdAt = t,
		expiresAt = t + ttl,
	}

	if Social.enabled then
		local err, savedList = nil, nil
		local ok = dsCall("UpdateAsync", "inv_" .. toUid, function(old)
			err, savedList = nil, nil
			local clean = pruneInvites(old or {}, t)
			for _, inv in ipairs(clean) do
				if inv.id == a.id then
					err = "Приглашение уже отправлено"
					return nil
				end
			end
			if #clean >= 10 then
				err = "У игрока слишком много активных приглашений"
				return nil
			end
			table.insert(clean, entry)
			savedList = clean
			return clean
		end)
		if not ok then
			return "Сервер занят, попробуйте позже"
		end
		if err then
			return err
		end
		if Session.get(toUid) then
			Social.invites[toUid] = savedList
		end
	else
		local clean = pruneInvites(Social.invites[toUid] or {}, t)
		for _, inv in ipairs(clean) do
			if inv.id == a.id then
				return "Приглашение уже отправлено"
			end
		end
		table.insert(clean, entry)
		Social.invites[toUid] = clean
	end

	if Session.get(toUid) then
		Session.notify(toUid, "Приглашение в альянс [" .. a.tag .. "] " .. a.name .. " — откройте «Альянс»", "good")
	end
	Social.publish("ally_invite", {
		toUid = toUid,
		id = a.id,
		name = a.name,
		tag = a.tag,
		from = fromUid,
		expiresAt = entry.expiresAt,
		token = entry.token,
	})
	return nil
end

function Social.invitesOf(uid)
	local t = now()
	local list = pruneInvites(Social.invites[uid] or {}, t)
	Social.invites[uid] = list
	local out = {}
	for _, inv in ipairs(list) do
		out[#out + 1] = {
			id = inv.id,
			name = inv.name,
			tag = inv.tag,
			left = math.max(0, math.floor(inv.expiresAt - t)),
		}
	end
	return out
end

--[[
	Принять приглашение (безопасный 7-этапный протокол):
	1. Проверка существующего членства игрока.
	2. Проверка существования и срока действия приглашения (без удаления!).
	3. Проверка альянса и свободных мест.
	4. Резервирование приглашения (pending = true с таймаутом для восстановления после сбоев).
	5. Атомарный захват членства m_<uid> (исключает вступление одновременно в два альянса).
	6. Подтверждение членства в документе альянса a_<id> (UpdateAsync, повторная проверка мест).
	7. Удаление приглашения ТОЛЬКО после подтверждённого вступления; при ошибке — откат и сохранение приглашения.
]]
function Social.accept(uid, id)
	-- 1. Проверка существующего членства
	ensureLoaded(uid)
	if Social.info(uid) then
		return "Сначала выйдите из текущего альянса"
	end
	local t = now()
	local token = nil

	-- 2. Проверка наличия и срока действия приглашения (не удаляем!)
	if Social.enabled then
		local okR, raw = dsCall("GetAsync", "inv_" .. uid)
		if not okR then
			return "Сервер занят, попробуйте позже"
		end
		local clean = pruneInvites(raw or {}, t)
		Social.invites[uid] = clean
		local foundInv = nil
		for _, inv in ipairs(clean) do
			if inv.id == id then
				foundInv = inv
				break
			end
		end
		if not foundInv then
			return "Приглашение не найдено или истекло"
		end
		if foundInv.pending and foundInv.pendingBy ~= Social.origin then
			return "Приглашение уже обрабатывается, попробуйте позже"
		end
		token = foundInv.token
	else
		local clean = pruneInvites(Social.invites[uid] or {}, t)
		local foundInv = nil
		for _, inv in ipairs(clean) do
			if inv.id == id then
				foundInv = inv
				break
			end
		end
		Social.invites[uid] = clean
		if not foundInv then
			return "Приглашение не найдено или истекло"
		end
		token = foundInv.token
	end

	-- 3. Проверка существования альянса и свободных мест
	local a = Social.getAlliance(id, true)
	if not a then
		return "Альянс не найден"
	end
	if #a.members >= Social.MAX_MEMBERS then
		return "В альянсе нет мест"
	end

	-- 4. Безопасное резервирование приглашения (не удаляем до подтверждения членства!)
	if Social.enabled then
		local resState = "missing"
		local afterList = nil
		local okRes = dsCall("UpdateAsync", "inv_" .. uid, function(old)
			resState, afterList = "missing", nil
			local clean = pruneInvites(old or {}, t)
			for _, inv in ipairs(clean) do
				if inv.id == id and inv.token == token then
					if inv.pending and inv.pendingBy ~= Social.origin then
						resState = "busy"
						return nil
					end
					inv.pending = true
					inv.pendingAt = t
					inv.pendingBy = Social.origin
					resState = "ok"
					afterList = clean
					return clean
				end
			end
			return nil
		end)
		if not okRes then
			return "Сервер занят, попробуйте позже"
		end
		if afterList then
			Social.invites[uid] = afterList
		end
		if resState == "busy" then
			return "Приглашение уже обрабатывается, попробуйте позже"
		end
		if resState ~= "ok" then
			return "Приглашение не найдено или истекло"
		end
	end

	-- 5. Атомарный захват m_<uid> (защита от двойного членства между серверами)
	local okClaim, claimed = claimMember(uid, id)
	if not okClaim then
		unreserveInvite(uid, id, token)
		return "Сервер занят, попробуйте позже"
	end
	if not claimed then
		unreserveInvite(uid, id, token)
		return "Вы уже состоите в другом альянсе"
	end

	-- 6. Подтверждение членства в DataStore документа альянса a_<id>
	local summaryInfo = playerSummary(uid, nil)
	local err = mutate(id, function(doc)
		for _, m in ipairs(doc.members) do
			if m == uid then
				doc.memberInfo[tostring(uid)] = summaryInfo
				return nil
			end
		end
		if #doc.members >= Social.MAX_MEMBERS then
			return "В альянсе нет мест"
		end
		table.insert(doc.members, uid)
		doc.memberInfo[tostring(uid)] = summaryInfo
		return nil
	end)
	if err then
		-- Откат резервирования: игрок НЕ теряет приглашение при сбое DataStore или заполнении альянса!
		releaseMember(uid, id)
		unreserveInvite(uid, id, token)
		return err
	end

	-- 7. Удаление приглашения ТОЛЬКО ПОСЛЕ подтверждённого вступления
	removeInviteFromStore(uid, id, token)
	syncRank(Social.alliances[id])
	Social.publish("ally_sync", { id = id })

	local joined = Social.alliances[id]
	if joined then
		Session.announce("[" .. joined.tag .. "] " .. joined.name .. ": новый участник — " .. (Session.rtOf(uid) and Session.rtOf(uid).name or "игрок"), "good")
	end
	return nil
end

function Social.decline(uid, id)
	local t = now()
	if Social.enabled then
		local removed, afterList = false, nil
		local ok = dsCall("UpdateAsync", "inv_" .. uid, function(old)
			removed, afterList = false, nil
			local clean = pruneInvites(old or {}, t)
			local rest = {}
			for _, inv in ipairs(clean) do
				if not removed and inv.id == id then
					removed = true
				else
					table.insert(rest, inv)
				end
			end
			if not removed then
				return nil
			end
			afterList = rest
			return rest
		end)
		if not ok then
			return "Сервер занят, попробуйте позже"
		end
		if afterList then
			Social.invites[uid] = afterList
		end
		if not removed then
			return "Приглашение не найдено"
		end
		return nil
	end
	local clean = pruneInvites(Social.invites[uid] or {}, t)
	for i, inv in ipairs(clean) do
		if inv.id == id then
			table.remove(clean, i)
			Social.invites[uid] = clean
			return nil
		end
	end
	return "Приглашение не найдено"
end

-- Очищает только оперативный кэш отключившегося игрока; записи inv_<uid> в DataStore сохраняются!
function Social.offline(uid)
	Social.invites[uid] = nil
end

-- Загрузка членства И приглашений при входе/переподключении игрока
function Social.loadFor(uid)
	if not Social.enabled then
		Social.loadInvites(uid)
		return
	end
	if Social.byUid[uid] then
		local a = Social.getAlliance(Social.byUid[uid], true)
		if a and not a.roles[uid] then
			Social.byUid[uid] = nil
		elseif a then
			if a.warPayouts and next(a.warPayouts) ~= nil then
				Social.resumePayouts(a.id)
			end
			syncRank(a)
		end
		Social.recoverPayoutJournal()
		Social.loadInvites(uid)
		return
	end
	local ok, id = dsCall("GetAsync", "m_" .. uid)
	if not ok or type(id) ~= "number" or id == 0 then
		Social.loadInvites(uid)
		return
	end
	local a = Social.getAlliance(id, true)
	if not a then
		dsCall("UpdateAsync", "m_" .. uid, function(old)
			if old == id then
				return 0
			end
			return nil
		end)
		Social.loadInvites(uid)
		return
	end
	local inside = false
	for _, m in ipairs(a.members) do
		if m == uid then
			inside = true
			break
		end
	end
	if not inside then
		releaseMember(uid, id)
		Social.byUid[uid] = nil
	else
		-- восстановим также известные активные войны этого альянса в индекс при необходимости
		for otherStr in pairs(a.activeWars or {}) do
			local otherId = tonumber(otherStr)
			if otherId then
				Social.pendingIndexAdd[relKey(a.id, otherId)] = true
			end
		end
		-- доиграем незавершённые выплаты из постоянного журнала war_payouts_index и doc.warPayouts
		if a.warPayouts and next(a.warPayouts) ~= nil then
			Social.resumePayouts(a.id)
		end
	end
	Social.recoverPayoutJournal()
	Social.loadInvites(uid)
end

---------------------------------------------------------------- дипломатия: разделение UI и боевых проверок

local finishWarForward

-- Нормализует прочитанный документ отношения: истёкшая война никогда не считается активной
local function normalizeRelDoc(key, doc, t)
	if type(doc) ~= "table" then
		return nil
	end
	if doc.state == "war" then
		if not isActiveWarDoc(doc, t) then
			if doc.status == "active" and doc.id and finishWarForward then
				finishWarForward(key, doc.id)
			end
			return nil
		end
	end
	return doc
end

--[[
	Запрос отношения для ИНТЕРФЕЙСА (панели, списки, снимки):
	• использует короткий кэш REL_TTL (15 с);
	• истёкшая по времени война немедленно трактуется как нейтралитет и закрывается;
	• если кэш устарел, а DataStore недоступен — устаревший кэш НЕ возвращается (безопасный nil).
]]
function Social.loadRelation(aid, bid)
	if aid == bid then
		return { state = "allied" }
	end
	local key = relKey(aid, bid)
	local t = now()
	local c = Social.relCache[key]
	if c and t - c.t < Social.REL_TTL then
		return normalizeRelDoc(key, c.doc, t)
	end
	if not Social.enabled then
		return c and normalizeRelDoc(key, c.doc, t) or nil
	end
	local ok, doc = dsCall("GetAsync", "r_" .. key)
	if not ok then
		-- критическое исправление 6.2: просроченный кэш при ошибке DataStore не используется
		return nil
	end
	if type(doc) ~= "table" then
		doc = nil
	end
	Social.relCache[key] = { doc = doc, t = t }
	return normalizeRelDoc(key, doc, t)
end

function Social.relation(aid, bid)
	if aid == bid then
		return "allied"
	end
	local d = Social.loadRelation(aid, bid)
	return d and d.state or "neutral"
end

--[[
	Критическая проверка отношения для БОЯ и PvP (Social.confirmRelation):
	• fresh == true (при отправке похода и при фактическом начале боя): читает актуальное состояние
	  напрямую из DataStore, игнорируя локальный кэш! Если DataStore недоступен — возвращает false, "unverified",
	  чтобы сервер безопасно отклонил новое нападение.
	• fresh == false (шаги уже идущего боя): допускает только свежий кэш (< REL_TTL) с неистёкшим endsAt;
	  как только кэш устарел, требует подтверждения из DataStore.
]]
function Social.confirmRelation(aid, bid, fresh)
	if not aid or not bid or aid == 0 or bid == 0 then
		return true, "neutral"
	end
	if aid == bid then
		return true, "allied"
	end
	local key = relKey(aid, bid)
	local t = now()
	if not Social.enabled then
		local c = Social.relCache[key]
		local doc = c and normalizeRelDoc(key, c.doc, t) or nil
		return true, (doc and doc.state or "neutral")
	end
	if not fresh then
		local c = Social.relCache[key]
		if c and t - c.t < Social.REL_TTL then
			local doc = normalizeRelDoc(key, c.doc, t)
			return true, (doc and doc.state or "neutral")
		end
	end
	local ok, raw = dsCall("GetAsync", "r_" .. key)
	if not ok then
		return false, "unverified"
	end
	if type(raw) ~= "table" then
		raw = nil
	end
	Social.relCache[key] = { doc = raw, t = t }
	local doc = normalizeRelDoc(key, raw, t)
	return true, (doc and doc.state or "neutral")
end

-- Союзники (для UI / быстрых проверок)
function Social.allied(a, b)
	local aid, bid = Social.byUid[a], Social.byUid[b]
	if not aid or not bid then
		return false
	end
	return Social.relation(aid, bid) == "allied"
end

-- Война альянсов (для UI / быстрых проверок)
function Social.warring(a, b)
	local aid, bid = Social.byUid[a], Social.byUid[b]
	if not aid or not bid or aid == bid then
		return false
	end
	return Social.relation(aid, bid) == "war"
end

-- Критическая боевая проверка пары игроков: возвращает okConfirm, state ("allied" | "war" | "neutral" | "unverified")
function Social.confirmPlayers(a, b, fresh)
	if a == b then
		return true, "allied"
	end
	local aid = Social.byUid[a] or 0
	local bid = Social.byUid[b] or 0
	if aid == 0 or bid == 0 then
		return true, "neutral"
	end
	return Social.confirmRelation(aid, bid, fresh)
end

---------------------------------------------------------------- альянсовые войны: индекс, восстановление, баланс

local function summary(w, reason, t)
	local pa = (w.pts and w.pts[tostring(w.aid)]) or 0
	local pb = (w.pts and w.pts[tostring(w.bid)]) or 0
	local winner = nil
	if reason ~= "peace" then
		if pa > pb then
			winner = w.aid
		elseif pb > pa then
			winner = w.bid
		end
	end
	return { id = w.id, aid = w.aid, bid = w.bid, pa = pa, pb = pb, winner = winner, reason = reason, endedAt = t, declaredBy = w.declaredBy }
end

-- Надёжное обновление wars_index с повторными попытками; при сбое ставит ключ в очередь восстановления
local function indexUpdate(key, add)
	if not Social.enabled then
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", Social.INDEX_KEY, function(old)
			local list = type(old) == "table" and old or {}
			local out, found = {}, false
			for _, k in ipairs(list) do
				if k == key then
					found = true
					if add then
						table.insert(out, k)
					end
				else
					table.insert(out, k)
				end
			end
			if add and not found then
				table.insert(out, key)
			end
			return out
		end)
		if ok then
			if add then
				Social.pendingIndexAdd[key] = nil
			else
				Social.pendingIndexRem[key] = nil
			end
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	if add then
		Social.pendingIndexAdd[key] = true
	else
		Social.pendingIndexRem[key] = true
	end
	return false
end

local function linkAlliancePartner(aid, otherId, warId, addDeclAt)
	mutate(aid, function(doc)
		doc.partners[tostring(otherId)] = true
		if warId then
			doc.activeWars[tostring(otherId)] = warId
		else
			doc.activeWars[tostring(otherId)] = nil
		end
		if addDeclAt then
			table.insert(doc.warDecls, addDeclAt)
			while #doc.warDecls > 16 do
				table.remove(doc.warDecls, 1)
			end
		end
		return nil
	end)
end

local function finitePos(v)
	return type(v) == "number" and v == v and v ~= math.huge and v > 0
end

local function normalizeCreditEntry(raw, fallbackIdx)
	if type(raw) ~= "table" then
		return nil
	end
	local score = finitePos(raw.score) and raw.score or nil
	local gold = finitePos(raw.gold) and raw.gold or nil
	local food = finitePos(raw.food) and raw.food or nil
	local wood = finitePos(raw.wood) and raw.wood or nil
	local stone = finitePos(raw.stone) and raw.stone or nil
	if not score and not gold and not food and not wood and not stone then
		return nil
	end
	local wKey = raw.warId and tostring(raw.warId) or nil
	local createdAt = (type(raw.createdAt) == "number" and raw.createdAt == raw.createdAt) and raw.createdAt or 0
	local id = (type(raw.id) == "string" and raw.id ~= "") and raw.id or nil
	if not id then
		if wKey then
			id = "legacy:" .. wKey .. ":" .. tostring(raw.aid or 0) .. ":" .. tostring(score or 0) .. ":" .. tostring(gold or 0)
		else
			id = "legacy:" .. tostring(fallbackIdx or 0) .. ":" .. tostring(createdAt) .. ":" .. tostring(score or 0) .. ":" .. tostring(gold or 0)
		end
	end
	return {
		id = id,
		warId = wKey,
		aid = raw.aid,
		score = score,
		gold = gold,
		food = food,
		wood = wood,
		stone = stone,
		createdAt = createdAt,
	}
end

local function normalizeCreditList(rawList)
	local out = {}
	if type(rawList) ~= "table" then
		return out
	end
	local seen = {}
	for i, item in ipairs(rawList) do
		local entry = normalizeCreditEntry(item, i)
		if entry and not seen[entry.id] then
			seen[entry.id] = true
			table.insert(out, entry)
		end
	end
	return out
end

local function rememberPendingCredit(uid, payload)
	Social.pendingCredits[uid] = Social.pendingCredits[uid] or {}
	Social.pendingCredits[uid][payload.id] = clone(payload)
end

local function clearPendingCredit(uid, rewardId)
	local bucket = Social.pendingCredits[uid]
	if not bucket then
		return
	end
	bucket[rewardId] = nil
	if next(bucket) == nil then
		Social.pendingCredits[uid] = nil
	end
end

local function rememberCreditRemoval(uid, idMap)
	Social.pendingCreditRem[uid] = Social.pendingCreditRem[uid] or {}
	for id in pairs(idMap) do
		Social.pendingCreditRem[uid][id] = true
	end
end

local function removeCreditsFromStore(uid, idMap)
	if not idMap or next(idMap) == nil then
		return true
	end
	if not Social.enabled then
		local cur = normalizeCreditList(Social.localCredits[uid])
		local rest = {}
		for _, entry in ipairs(cur) do
			if not idMap[entry.id] then
				table.insert(rest, entry)
			end
		end
		Social.localCredits[uid] = (#rest > 0) and rest or nil
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", "pc_" .. uid, function(old)
			local list = normalizeCreditList(old)
			if #list == 0 then
				return nil
			end
			local rest = {}
			local changed = false
			for _, entry in ipairs(list) do
				if idMap[entry.id] then
					changed = true
				else
					table.insert(rest, entry)
				end
			end
			if not changed then
				return nil
			end
			return rest
		end)
		if ok then
			local pend = Social.pendingCreditRem[uid]
			if pend then
				for id in pairs(idMap) do
					pend[id] = nil
				end
				if next(pend) == nil then
					Social.pendingCreditRem[uid] = nil
				end
			end
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	rememberCreditRemoval(uid, idMap)
	return false
end

local function queuePendingPayoutJob(aid, credit, warId, members)
	local wKey = warId and tostring(warId) or ""
	for _, job in ipairs(Social.pendingPayouts) do
		if job.aid == aid and tostring(job.warId or "") == wKey then
			if (not job.members or #job.members == 0) and type(members) == "table" and #members > 0 then
				job.members = clone(members)
			end
			return
		end
	end
	local membersCopy = (type(members) == "table" and #members > 0) and clone(members) or nil
	table.insert(Social.pendingPayouts, { aid = aid, credit = clone(credit), warId = warId, members = membersCopy })
end

-- Надёжная постоянная очередь наград: уникальный ID, без обрезки старых невыплаченных наград.
-- Возвращает (ok, rewardId). При ошибке DataStore награда сохраняется в Social.pendingCredits для повтора.
function Social.queueCredit(uid, credit, warId)
	if type(uid) ~= "number" or uid <= 0 or math.floor(uid) ~= uid or type(credit) ~= "table" then
		return false, nil
	end
	local score = finitePos(credit.score) and credit.score or nil
	local gold = finitePos(credit.gold) and credit.gold or nil
	local food = finitePos(credit.food) and credit.food or nil
	local wood = finitePos(credit.wood) and credit.wood or nil
	local stone = finitePos(credit.stone) and credit.stone or nil
	if not score and not gold and not food and not wood and not stone then
		return false, nil
	end
	local wKey = warId and tostring(warId) or (credit.warId and tostring(credit.warId)) or nil
	local rewardId = (type(credit.id) == "string" and credit.id ~= "") and credit.id or nil
	if not rewardId then
		if wKey then
			rewardId = "war:" .. wKey .. ":" .. tostring(credit.aid or 0) .. ":" .. tostring(uid)
		else
			rewardId = "r:" .. generateGuid("rew")
		end
	end
	local payload = {
		id = rewardId,
		warId = wKey,
		aid = credit.aid,
		score = score,
		gold = gold,
		food = food,
		wood = wood,
		stone = stone,
		createdAt = (type(credit.createdAt) == "number" and credit.createdAt == credit.createdAt) and credit.createdAt or now(),
	}
	if not Social.enabled then
		local list = normalizeCreditList(Social.localCredits[uid])
		for _, existing in ipairs(list) do
			if existing.id == rewardId then
				return true, rewardId
			end
		end
		table.insert(list, payload)
		Social.localCredits[uid] = list
		return true, rewardId
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", "pc_" .. uid, function(old)
			local list = normalizeCreditList(old)
			for _, existing in ipairs(list) do
				if existing.id == rewardId then
					return nil
				end
			end
			table.insert(list, payload)
			if #list > 500 then
				warn("[Blockdoms] большая очередь наград у игрока " .. tostring(uid) .. ": " .. tostring(#list) .. " записей (старые не удаляются)")
			end
			return list
		end)
		if ok then
			clearPendingCredit(uid, rewardId)
			return true, rewardId
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	rememberPendingCredit(uid, payload)
	warn("[Blockdoms] не удалось записать награду " .. tostring(rewardId) .. " в pc_" .. tostring(uid) .. " — поставлена в очередь повтора")
	return false, rewardId
end

-- Размер очереди ожидающих наград (для диагностики и тестов)
function Social.creditQueueSize(uid)
	if not Social.enabled then
		return #normalizeCreditList(Social.localCredits[uid])
	end
	local ok, raw = dsCall("GetAsync", "pc_" .. uid)
	if not ok then
		return nil
	end
	return #normalizeCreditList(raw)
end

local function buildEntryMembersSnapshot(aid)
	local a = Social.alliances[aid]
	if a and type(a.members) == "table" and #a.members > 0 then
		return clone(a.members)
	end
	return nil
end

-- Формирует долговечную запись намерения выплаты за войну (уникальный ID, победитель/проигравший, участники, награды).
local function buildWarPayoutIntent(rec, key)
	if type(rec) ~= "table" or rec.reason == "peace" then
		return nil
	end
	local wKey = rec.id and tostring(rec.id) or nil
	if not wKey or wKey == "" then
		return nil
	end
	local entries = {}
	if rec.winner then
		local loser = (rec.winner == rec.aid) and rec.bid or rec.aid
		if finitePos(Config.AllyWarWinScore) or finitePos(Config.AllyWarWinGold) then
			table.insert(entries, {
				payoutId = "wp:" .. wKey .. ":" .. tostring(rec.winner),
				aid = rec.winner,
				role = "winner",
				credit = {
					score = finitePos(Config.AllyWarWinScore) and Config.AllyWarWinScore or nil,
					gold = finitePos(Config.AllyWarWinGold) and Config.AllyWarWinGold or nil,
				},
				members = buildEntryMembersSnapshot(rec.winner),
			})
		end
		if finitePos(Config.AllyWarLoseScore) then
			table.insert(entries, {
				payoutId = "wp:" .. wKey .. ":" .. tostring(loser),
				aid = loser,
				role = "loser",
				credit = { score = Config.AllyWarLoseScore },
				members = buildEntryMembersSnapshot(loser),
			})
		end
		if #entries == 0 then
			return nil
		end
		return {
			id = "wp:" .. wKey,
			warId = wKey,
			key = key,
			aid = rec.aid,
			bid = rec.bid,
			winner = rec.winner,
			loser = loser,
			reason = rec.reason or "time",
			pa = rec.pa,
			pb = rec.pb,
			endedAt = rec.endedAt or now(),
			createdAt = rec.endedAt or now(),
			entries = entries,
		}
	elseif finitePos(Config.AllyWarLoseScore) then
		table.insert(entries, {
			payoutId = "wp:" .. wKey .. ":" .. tostring(rec.aid),
			aid = rec.aid,
			role = "draw",
			credit = { score = Config.AllyWarLoseScore },
			members = buildEntryMembersSnapshot(rec.aid),
		})
		table.insert(entries, {
			payoutId = "wp:" .. wKey .. ":" .. tostring(rec.bid),
			aid = rec.bid,
			role = "draw",
			credit = { score = Config.AllyWarLoseScore },
			members = buildEntryMembersSnapshot(rec.bid),
		})
		return {
			id = "wp:" .. wKey,
			warId = wKey,
			key = key,
			aid = rec.aid,
			bid = rec.bid,
			winner = nil,
			loser = nil,
			reason = rec.reason or "time",
			pa = rec.pa,
			pb = rec.pb,
			endedAt = rec.endedAt or now(),
			createdAt = rec.endedAt or now(),
			entries = entries,
		}
	end
	return nil
end

local function savePayoutJournal(intent)
	if type(intent) ~= "table" or type(intent.id) ~= "string" or intent.id == "" then
		return false
	end
	if not Social.enabled then
		Social.localPayoutJournal[intent.id] = clone(intent)
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", Social.PAYOUT_INDEX_KEY, function(old)
			local map = type(old) == "table" and old or {}
			local existing = map[intent.id]
			if type(existing) == "table" then
				-- Сохраняем уже накопленный прогресс/снимки участников, не перезаписывая более полную запись
				if type(existing.entries) == "table" and #existing.entries > 0 then
					for i, exE in ipairs(existing.entries) do
						local newE = intent.entries and intent.entries[i]
						if newE and type(exE.members) ~= "table" and type(newE.members) == "table" then
							exE.members = clone(newE.members)
						end
					end
					map[intent.id] = existing
					return map
				end
			end
			map[intent.id] = clone(intent)
			return map
		end)
		if ok then
			Social.pendingPayoutJournal[intent.id] = nil
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	Social.pendingPayoutJournal[intent.id] = clone(intent)
	warn("[Blockdoms] не удалось записать журнал выплат " .. tostring(intent.id) .. " — поставлено в очередь повтора")
	return false
end

local function removePayoutJournal(intentId)
	if type(intentId) ~= "string" or intentId == "" then
		return true
	end
	if not Social.enabled then
		Social.localPayoutJournal[intentId] = nil
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", Social.PAYOUT_INDEX_KEY, function(old)
			if type(old) ~= "table" or old[intentId] == nil then
				return nil
			end
			old[intentId] = nil
			return old
		end)
		if ok then
			Social.pendingPayoutJournal[intentId] = nil
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	return false
end

local function clearRelPendingPayout(key, intentId)
	if type(key) ~= "string" or key == "" then
		return true
	end
	if not Social.enabled then
		local c = Social.relCache[key]
		if c and c.doc and c.doc.pendingPayout and (not intentId or c.doc.pendingPayout.id == intentId) then
			c.doc.pendingPayout = nil
		end
		return true
	end
	for attempt = 1, 3 do
		local ok = dsCall("UpdateAsync", "r_" .. key, function(old)
			if type(old) ~= "table" or type(old.pendingPayout) ~= "table" then
				return nil
			end
			if intentId and old.pendingPayout.id ~= intentId then
				return nil
			end
			old.pendingPayout = nil
			return old
		end)
		if ok then
			Social.relCache[key] = nil
			return true
		end
		if attempt < 3 then
			jitterWait(attempt)
		end
	end
	return false
end

local function buildSinglePayoutIntent(aid, credit, wKey, membersSnap)
	local pid = "wp:" .. tostring(wKey) .. ":" .. tostring(aid)
	return {
		id = pid,
		warId = tostring(wKey),
		key = nil,
		aid = aid,
		reason = "payout",
		createdAt = now(),
		entries = {
			{
				payoutId = pid,
				aid = aid,
				role = "member",
				credit = clone(credit),
				members = membersSnap and clone(membersSnap) or buildEntryMembersSnapshot(aid),
			},
		},
	}
end

-- Резервная выплата по сохранённому снимку участников (если документ альянса уже расформирован/удалён).
-- Использует те же детерминированные rewardId, что гарантирует отсутствие дублей и потерь.
local function paySnapshotMembers(aid, wKey, credit, members)
	if type(members) ~= "table" or #members == 0 then
		return false, "not_found"
	end
	local allOk = true
	local createdAt = now()
	for _, uid in ipairs(members) do
		local uKey = tostring(uid)
		local rewardId = "war:" .. wKey .. ":" .. tostring(aid) .. ":" .. uKey
		local payload = {
			id = rewardId,
			warId = wKey,
			aid = aid,
			score = credit.score,
			gold = credit.gold,
			food = credit.food,
			wood = credit.wood,
			stone = credit.stone,
			createdAt = createdAt,
		}
		local okQ = Social.queueCredit(uid, payload, wKey)
		if okQ then
			local rt = Session.rtOf(uid)
			if Session.get(uid) and rt and not rt.noSave then
				Social.drainCredits(uid)
			end
		else
			allOk = false
		end
	end
	if allOk then
		return true, "paid_snapshot"
	end
	return false, "error"
end

-- Двухфазная выдача наград участникам альянса:
--   1) Сохраняем план выплаты (doc.warPayouts[wKey]) в DataStore альянса (НЕ ставя rewardedWars[wKey]!).
--      Если даже ПЕРВАЯ запись в a_<aid> не удалась, намерение выплаты сохраняется в постоянном журнале war_payouts_index
--      (и для завершённых войн — также атомарно в r_<key>.pendingPayout).
--   2) Для каждого участника (онлайн и офлайн) гарантированно пишем награду с уникальным ID в pc_<uid>.
--      Для онлайн-игроков с сохраняемым профилем сразу вызываем drainCredits (применение → save профиля → удаление из pc_<uid>).
--   3) Помечаем doc.rewardedWars[wKey] = true ТОЛЬКО ПОСЛЕ того, как ВСЕ награды подтверждённо записаны.
-- Возвращает (ok, status): "paid" | "already_paid" | "not_found" | "invalid" | "error".
function Social.payMembers(aid, credit, warId, opts)
	if type(credit) ~= "table" then
		return false, "invalid"
	end
	local score = finitePos(credit.score) and credit.score or nil
	local gold = finitePos(credit.gold) and credit.gold or nil
	local food = finitePos(credit.food) and credit.food or nil
	local wood = finitePos(credit.wood) and credit.wood or nil
	local stone = finitePos(credit.stone) and credit.stone or nil
	if not score and not gold and not food and not wood and not stone then
		return false, "invalid"
	end
	local creditCopy = { score = score, gold = gold, food = food, wood = wood, stone = stone }
	local wKey = warId and tostring(warId) or ("pay:" .. generateGuid("pay"))
	local fromJournal = type(opts) == "table" and opts.fromJournal == true
	local fallbackMembers = (type(opts) == "table" and type(opts.members) == "table" and #opts.members > 0) and clone(opts.members) or nil
	local alreadyPaid = false
	local payout = nil

	-- Фаза 1: проверяем, не завершена ли уже выплата, и фиксируем снимок участников в doc.warPayouts[wKey]
	if Social.enabled then
		local err = mutate(aid, function(doc)
			doc.rewardedWars = doc.rewardedWars or {}
			doc.warPayouts = doc.warPayouts or {}
			if doc.rewardedWars[wKey] then
				alreadyPaid = true
				return nil
			end
			local cur = doc.warPayouts[wKey]
			if type(cur) ~= "table" or type(cur.members) ~= "table" or #cur.members == 0 then
				-- Авторитетный снимок участников на момент события (opts.members) имеет приоритет над текущим doc.members!
				local snap = (fallbackMembers and #fallbackMembers > 0) and clone(fallbackMembers)
					or ((type(doc.members) == "table" and #doc.members > 0) and clone(doc.members) or {})
				cur = {
					warId = wKey,
					aid = aid,
					members = snap,
					credit = clone(creditCopy),
					queued = (type(cur) == "table" and type(cur.queued) == "table") and cur.queued or {},
					createdAt = (type(cur) == "table" and cur.createdAt) or now(),
				}
				doc.warPayouts[wKey] = cur
			else
				cur.queued = type(cur.queued) == "table" and cur.queued or {}
				cur.credit = type(cur.credit) == "table" and cur.credit or clone(creditCopy)
			end
			payout = clone(cur)
			return nil
		end)
		if alreadyPaid then
			return false, "already_paid"
		end
		if err then
			if err == "Альянс не найден" then
				-- Альянс уже удалён: если есть снимок участников, гарантированно выплачиваем им через pc_<uid>!
				if fallbackMembers then
					local okSnap, stSnap = paySnapshotMembers(aid, wKey, clone(creditCopy), fallbackMembers)
					if not okSnap and not fromJournal then
						local singleIntent = buildSinglePayoutIntent(aid, clone(creditCopy), wKey, fallbackMembers)
						savePayoutJournal(singleIntent)
					end
					return okSnap, stSnap
				end
				return false, "not_found"
			end
			-- Не полагаемся только на память: сохраняем одиночное намерение выплаты в постоянный журнал war_payouts_index
			if not fromJournal then
				local singleIntent = buildSinglePayoutIntent(aid, clone(creditCopy), wKey, fallbackMembers)
				savePayoutJournal(singleIntent)
			end
			queuePendingPayoutJob(aid, clone(creditCopy), wKey, fallbackMembers)
			return false, "error"
		end
	else
		local a = Social.getAlliance(aid, false)
		if not a then
			if fallbackMembers then
				return paySnapshotMembers(aid, wKey, clone(creditCopy), fallbackMembers)
			end
			return false, "not_found"
		end
		a.rewardedWars = a.rewardedWars or {}
		a.warPayouts = a.warPayouts or {}
		if a.rewardedWars[wKey] then
			return false, "already_paid"
		end
		local cur = a.warPayouts[wKey]
		if type(cur) ~= "table" or type(cur.members) ~= "table" or #cur.members == 0 then
			-- Режим Social.enabled == false: тот же приоритет снимка opts.members над текущим составом a.members
			local snap = (fallbackMembers and #fallbackMembers > 0) and clone(fallbackMembers)
				or ((type(a.members) == "table" and #a.members > 0) and clone(a.members) or {})
			cur = {
				warId = wKey,
				aid = aid,
				members = snap,
				credit = clone(creditCopy),
				queued = (type(cur) == "table" and type(cur.queued) == "table") and cur.queued or {},
				createdAt = (type(cur) == "table" and cur.createdAt) or now(),
			}
			a.warPayouts[wKey] = cur
		else
			cur.queued = type(cur.queued) == "table" and cur.queued or {}
			cur.credit = type(cur.credit) == "table" and cur.credit or clone(creditCopy)
		end
		payout = clone(cur)
	end

	if not payout then
		return false, "error"
	end

	-- Фаза 2: надёжно ставим награду каждого участника в постоянную очередь pc_<uid> со всеми 5 полями
	local queuedNow = {}
	local allOk = true
	for _, uid in ipairs(payout.members or {}) do
		local uKey = tostring(uid)
		if not payout.queued[uKey] then
			local rewardId = "war:" .. wKey .. ":" .. tostring(aid) .. ":" .. uKey
			local payload = {
				id = rewardId,
				warId = wKey,
				aid = aid,
				score = payout.credit.score,
				gold = payout.credit.gold,
				food = payout.credit.food,
				wood = payout.credit.wood,
				stone = payout.credit.stone,
				createdAt = payout.createdAt or now(),
			}
			local okQ = Social.queueCredit(uid, payload, wKey)
			if okQ then
				queuedNow[uKey] = true
				payout.queued[uKey] = true
				-- если игрок онлайн и его профиль сохраняем — сразу применяем с подтверждённым сохранением
				local rt = Session.rtOf(uid)
				if Session.get(uid) and rt and not rt.noSave then
					Social.drainCredits(uid)
				end
			else
				allOk = false
			end
		end
	end

	-- Фаза 3: сохраняем прогресс; rewardedWars[wKey] = true ставим ТОЛЬКО когда ВСЕ награды гарантированно в очереди!
	if Social.enabled then
		local finErr = mutate(aid, function(doc)
			doc.rewardedWars = doc.rewardedWars or {}
			doc.warPayouts = doc.warPayouts or {}
			if doc.rewardedWars[wKey] then
				return nil
			end
			if allOk then
				doc.rewardedWars[wKey] = true
				doc.warPayouts[wKey] = nil
			else
				local cur = doc.warPayouts[wKey] or clone(payout)
				cur.queued = type(cur.queued) == "table" and cur.queued or {}
				for uKey in pairs(queuedNow) do
					cur.queued[uKey] = true
				end
				doc.warPayouts[wKey] = cur
			end
			return nil
		end)
		if not allOk or finErr then
			if not fromJournal then
				local singleIntent = buildSinglePayoutIntent(aid, payout.credit, wKey, payout.members)
				savePayoutJournal(singleIntent)
			end
			queuePendingPayoutJob(aid, payout.credit, wKey, payout.members)
			return false, "error"
		end
	else
		local a = Social.getAlliance(aid, false)
		if a then
			if allOk then
				a.rewardedWars[wKey] = true
				a.warPayouts[wKey] = nil
			else
				a.warPayouts[wKey] = payout
				if not fromJournal then
					local singleIntent = buildSinglePayoutIntent(aid, payout.credit, wKey, payout.members)
					savePayoutJournal(singleIntent)
				end
				queuePendingPayoutJob(aid, payout.credit, wKey, payout.members)
				return false, "error"
			end
		end
	end

	local aFresh = Social.alliances[aid]
	if aFresh then
		syncRank(aFresh)
	end
	return true, "paid"
end

-- Выполняет одну долговечную запись журнала выплат (всех участников победителя/проигравшего или ничьей).
-- Очищает r_<key>.pendingPayout, war_payouts_index и wars_index ТОЛЬКО ПОСЛЕ подтверждённого завершения всех частей.
function Social.processPayoutIntent(intent)
	if type(intent) ~= "table" or type(intent.id) ~= "string" or type(intent.entries) ~= "table" then
		return false
	end
	local allDone = true
	for _, entry in ipairs(intent.entries) do
		if type(entry) == "table" and entry.aid and type(entry.credit) == "table" then
			local okPay, status = Social.payMembers(entry.aid, entry.credit, intent.warId, {
				members = entry.members,
				fromJournal = true,
			})
			-- НЕ считаем "not_found" успешным завершением: выплата завершена только при реальной постановке
			-- (paid / paid_snapshot) либо подтверждённой прошлой выдаче (already_paid)!
			if not (okPay or status == "already_paid") then
				allDone = false
				if status == "not_found" then
					warn("[Blockdoms] альянс " .. tostring(entry.aid) .. " не найден и нет снимка участников для выплаты " .. tostring(intent.id) .. " — запись сохранена")
				end
			end
		end
	end
	if not allDone then
		-- Гарантируем, что намерение зафиксировано в постоянном журнале для восстановления после рестарта
		savePayoutJournal(intent)
		return false
	end
	local clearedRel = true
	if intent.key then
		clearedRel = clearRelPendingPayout(intent.key, intent.id)
	end
	local removedJournal = removePayoutJournal(intent.id)
	if intent.key and clearedRel and removedJournal then
		Social.knownWars[intent.key] = nil
		Social.pendingIndexAdd[intent.key] = nil
		indexUpdate(intent.key, false)
	end
	return clearedRel and removedJournal
end

-- Восстанавливает незавершённую выплату из r_<key>.pendingPayout (записывает в журнал и пытается завершить).
function Social.recoverPayoutJournalEntry(key, intent)
	if type(intent) ~= "table" or type(intent.id) ~= "string" then
		return false
	end
	if not intent.key and key then
		intent.key = key
	end
	savePayoutJournal(intent)
	return Social.processPayoutIntent(intent)
end

-- Читает постоянный журнал war_payouts_index и доигрывает все незавершённые выплаты (после рестарта / сбоя).
function Social.recoverPayoutJournal()
	local done = 0
	-- Сначала дописываем в DataStore намерения, которые не успели сохраниться в журнал из-за сбоя
	if Social.enabled then
		for _, intent in pairs(clone(Social.pendingPayoutJournal)) do
			savePayoutJournal(intent)
		end
		local ok, map = dsCall("GetAsync", Social.PAYOUT_INDEX_KEY)
		if ok and type(map) == "table" then
			for _, intent in pairs(clone(map)) do
				if Social.processPayoutIntent(intent) then
					done = done + 1
				end
			end
		end
	else
		for _, intent in pairs(clone(Social.localPayoutJournal)) do
			if Social.processPayoutIntent(intent) then
				done = done + 1
			end
		end
	end
	return done
end

-- Доигрывает все незавершённые выплаты в документе альянса (после сбоя/перезапуска сервера)
function Social.resumePayouts(aid)
	local a = Social.getAlliance(aid, true)
	if not a or type(a.warPayouts) ~= "table" then
		return 0
	end
	local done = 0
	for wKey, job in pairs(clone(a.warPayouts)) do
		if type(job) == "table" and type(job.credit) == "table" then
			local opts = (type(job.members) == "table" and #job.members > 0) and { members = clone(job.members) } or nil
			if Social.payMembers(aid, job.credit, wKey, opts) then
				done = done + 1
			end
		end
	end
	return done
end

-- Двухфазное получение наград из очереди pc_<uid>:
--   1) Читает очередь БЕЗ удаления.
--   2) Применяет ещё не выданные награды к профилю (с защитой через p.claimedRewards[id]).
--   3) Сохраняет профиль в DataStore; при сбое сохранения откатывает изменения и НЕ трогает очередь!
--   4) Удаляет из pc_<uid> ТОЛЬКО те ID, которые подтверждённо сохранены в профиле.
-- Возвращает (appliedCount, ok).
function Social.drainCredits(uid, apply)
	local p = Session.get(uid)
	local rt = Session.rtOf(uid)
	if not p or not rt or rt.noSave then
		return 0, false
	end
	if Social.draining[uid] then
		return 0, false
	end
	Social.draining[uid] = true

	-- Сначала дописываем в DataStore локально зависшие награды этого игрока (если раньше упал queueCredit)
	if Social.enabled and Social.pendingCredits[uid] then
		for _, job in pairs(clone(Social.pendingCredits[uid])) do
			Social.queueCredit(uid, job, job.warId)
		end
	end

	local raw = nil
	if Social.enabled then
		local okRead, res = dsCall("GetAsync", "pc_" .. uid)
		if not okRead then
			Social.draining[uid] = nil
			return 0, false
		end
		raw = res
	else
		raw = Social.localCredits[uid]
	end

	local entries = normalizeCreditList(raw)
	if #entries == 0 then
		Social.draining[uid] = nil
		return 0, true
	end

	p.claimedRewards = type(p.claimedRewards) == "table" and p.claimedRewards or {}
	local bestBefore = p.best or 0
	local deltaScore = 0
	local deltaGold = 0
	local deltaFood = 0
	local deltaWood = 0
	local deltaStone = 0
	local bestAfter = bestBefore
	local appliedIds = {}
	local toRemove = {}
	local applyFn = apply or function(c)
		return Session.credit(uid, c)
	end

	-- Точный дельта-откат: вычитаем ТОЛЬКО изменения, внесённые этим вызовом drainCredits,
	-- не затрагивая параллельные начисления игрового мира (Match.tick и др.) во время DataStore-запроса.
	local function rollbackApplied()
		if deltaScore ~= 0 then
			p.score = math.max(0, (p.score or 0) - deltaScore)
		end
		if p.res then
			if deltaGold ~= 0 then p.res.gold = math.max(0, (p.res.gold or 0) - deltaGold) end
			if deltaFood ~= 0 then p.res.food = math.max(0, (p.res.food or 0) - deltaFood) end
			if deltaWood ~= 0 then p.res.wood = math.max(0, (p.res.wood or 0) - deltaWood) end
			if deltaStone ~= 0 then p.res.stone = math.max(0, (p.res.stone or 0) - deltaStone) end
		end
		local curBest = p.best or 0
		if curBest == bestAfter or curBest == (p.score or 0) + deltaScore then
			p.best = math.max(bestBefore, p.score or 0)
		end
		for _, rid in ipairs(appliedIds) do
			p.claimedRewards[rid] = nil
		end
	end

	for _, entry in ipairs(entries) do
		toRemove[entry.id] = true
		if not p.claimedRewards[entry.id] then
			local s0 = p.score or 0
			local g0 = p.res and p.res.gold or 0
			local f0 = p.res and p.res.food or 0
			local w0 = p.res and p.res.wood or 0
			local st0 = p.res and p.res.stone or 0
			local okApply, status = pcall(applyFn, entry)
			local ds = (p.score or 0) - s0
			local dg = (p.res and p.res.gold or 0) - g0
			local df = (p.res and p.res.food or 0) - f0
			local dw = (p.res and p.res.wood or 0) - w0
			local dst = (p.res and p.res.stone or 0) - st0
			if not okApply or status == false then
				deltaScore = deltaScore + ds
				deltaGold = deltaGold + dg
				deltaFood = deltaFood + df
				deltaWood = deltaWood + dw
				deltaStone = deltaStone + dst
				bestAfter = math.max(bestAfter, p.best or 0)
				rollbackApplied()
				Social.draining[uid] = nil
				warn("[Blockdoms] ошибка начисления награды игроку " .. tostring(uid) .. ": " .. tostring(status))
				return 0, false
			end
			if status ~= "duplicate" then
				deltaScore = deltaScore + ds
				deltaGold = deltaGold + dg
				deltaFood = deltaFood + df
				deltaWood = deltaWood + dw
				deltaStone = deltaStone + dst
				bestAfter = math.max(bestAfter, p.best or 0)
				p.claimedRewards[entry.id] = now()
				table.insert(appliedIds, entry.id)
			end
		end
	end

	-- Подтверждённое сохранение профиля ДО удаления наград из pc_<uid>!
	if #appliedIds > 0 and Social.enabled then
		local okSave, saveStatus = Session.save(uid, false)
		if not okSave then
			rollbackApplied()
			Social.draining[uid] = nil
			warn("[Blockdoms] откат наград игроку " .. tostring(uid) .. ": профиль не сохранён (" .. tostring(saveStatus) .. ")")
			return 0, false
		end
	end

	-- Профиль подтверждённо сохранён (или все записи уже были в p.claimedRewards): удаляем ТОЛЬКО эти ID из очереди
	local okRem = removeCreditsFromStore(uid, toRemove)
	if not okRem then
		warn("[Blockdoms] награды игроку " .. tostring(uid) .. " сохранены в профиле, удаление из pc_ поставлено в очередь повтора")
	end

	Social.draining[uid] = nil
	return #appliedIds, true
end

local function addHistoryOnce(aid, entry, warId)
	local wKey = warId and ("h_" .. tostring(warId)) or nil
	return mutate(aid, function(doc)
		doc.history = doc.history or {}
		if wKey then
			if doc.rewardedWars[wKey] then
				return nil
			end
			doc.rewardedWars[wKey] = true
		end
		table.insert(doc.history, entry)
		while #doc.history > Social.HISTORY_MAX do
			table.remove(doc.history, 1)
		end
		return nil
	end)
end

local function recordWar(rec, key, prebuiltIntent)
	linkAlliancePartner(rec.aid, rec.bid, nil, nil)
	linkAlliancePartner(rec.bid, rec.aid, nil, nil)
	local A = Social.getAlliance(rec.aid, true)
	local B = Social.getAlliance(rec.bid, true)
	local tagA = A and A.tag or "?"
	local tagB = B and B.tag or "?"
	local score = rec.pa .. ":" .. rec.pb
	local text, winTag
	if rec.reason == "peace" then
		text = "Мир между [" .. tagA .. "] и [" .. tagB .. "] при счёте " .. score
	elseif rec.winner == rec.aid then
		text = "Война [" .. tagA .. "] и [" .. tagB .. "]: счёт " .. score .. " — победа [" .. tagA .. "]"
		winTag = tagA
	elseif rec.winner == rec.bid then
		text = "Война [" .. tagA .. "] и [" .. tagB .. "]: счёт " .. score .. " — победа [" .. tagB .. "]"
		winTag = tagB
	else
		text = "Война [" .. tagA .. "] и [" .. tagB .. "]: ничья " .. score
	end
	addHistoryOnce(rec.aid, { t = rec.endedAt, text = text, winner = winTag or "", warId = rec.id }, rec.id)
	addHistoryOnce(rec.bid, { t = rec.endedAt, text = text, winner = winTag or "", warId = rec.id }, rec.id)
	local intent = prebuiltIntent or buildWarPayoutIntent(rec, key)
	if intent then
		-- Сохраняем намерение в постоянный журнал ДО попытки записи в a_<aid> и НЕ удаляем key из wars_index,
		-- пока все награды (победитель и проигравший / ничья) не подтверждены.
		local journalSaved = savePayoutJournal(intent)
		local payoutDone = Social.processPayoutIntent(intent)
		if not payoutDone and key then
			-- если ни журнал, ни сама выплата не подтверждены — оставляем key в wars_index для восстановления по r_<key>.pendingPayout
			if not journalSaved then
				Social.pendingIndexAdd[key] = true
			end
		end
	elseif key then
		Social.knownWars[key] = nil
		Social.pendingIndexAdd[key] = nil
		indexUpdate(key, false)
	end
	Session.announce(text, winTag and "good" or "info")
	Social.publish("war_end", { key = key, text = text })
	return text
end

-- Подсчёт активных войн для проверок баланса перед объявлением новой войны
local function checkWarLimits(mine, other, t)
	local window = Config.AllyWarRateWindow or 120
	local rateMax = Config.AllyWarRateMax or 2
	local recent = 0
	for _, ts in ipairs(mine.warDecls or {}) do
		if t - ts < window then
			recent = recent + 1
		end
	end
	if recent >= rateMax then
		return "Слишком частые объявления войн: подождите немного"
	end

	local maxTotal = Config.AllyWarMaxTotal or 16
	local maxPer = Config.AllyWarMaxPerAlliance or 2
	local keys = {}
	for k in pairs(Social.knownWars) do
		keys[k] = true
	end
	for k in pairs(Social.pendingIndexAdd) do
		keys[k] = true
	end
	for otherStr in pairs(mine.activeWars or {}) do
		local oid = tonumber(otherStr)
		if oid then
			keys[relKey(mine.id, oid)] = true
		end
	end
	for otherStr in pairs(other.activeWars or {}) do
		local oid = tonumber(otherStr)
		if oid then
			keys[relKey(other.id, oid)] = true
		end
	end
	if Social.enabled then
		local okI, list = dsCall("GetAsync", Social.INDEX_KEY)
		if not okI then
			return "Сервер занят, попробуйте позже"
		end
		for _, k in ipairs(type(list) == "table" and list or {}) do
			keys[k] = true
		end
	end

	local totalActive, myActive, otherActive = 0, 0, 0
	for k in pairs(keys) do
		local doc = Social.knownWars[k]
		if Social.enabled then
			local okR, raw = dsCall("GetAsync", "r_" .. k)
			if not okR then
				return "Сервер занят, попробуйте позже"
			end
			doc = raw
		end
		if isActiveWarDoc(doc, t) then
			totalActive = totalActive + 1
			if doc.aid == mine.id or doc.bid == mine.id then
				myActive = myActive + 1
			end
			if doc.aid == other.id or doc.bid == other.id then
				otherActive = otherActive + 1
			end
		elseif type(doc) == "table" and doc.state == "war" and doc.status == "active" and doc.id then
			-- истёкшая война не должна блокировать лимиты: сразу завершаем её
			Social.finishWar(k, doc.id)
		end
	end
	if totalActive >= maxTotal then
		return "Достигнут общий лимит активных альянсовых войн (" .. maxTotal .. ")"
	end
	if myActive >= maxPer then
		return "Ваш альянс уже ведёт максимальное число войн (" .. maxPer .. ")"
	end
	if otherActive >= maxPer then
		return "Целевой альянс уже ведёт максимальное число войн (" .. maxPer .. ")"
	end
	return nil
end

function Social.diplomacy(uid, otherId, action)
	ensureLoaded(uid)
	local myId = Social.byUid[uid]
	if not myId then
		return "Вы не в альянсе"
	end
	local mine = Social.getAlliance(myId, true)
	if not mine then
		return "Альянс не найден"
	end
	if mine.leader ~= uid then
		return "Дипломатию ведёт только лидер"
	end
	if otherId == myId then
		return "Нельзя менять отношения с собственным альянсом"
	end
	local other = Social.getAlliance(otherId, true)
	if not other then
		return "Альянс не найден"
	end
	if action ~= "war" and action ~= "allied" and action ~= "neutral" then
		return "Неизвестное отношение"
	end
	local key = relKey(myId, otherId)
	local t = now()
	if action == "war" then
		local limErr = checkWarLimits(mine, other, t)
		if limErr then
			return limErr
		end
	end
	local cooldown = Config.AllyWarCooldown or 120
	local err, started, ended, expiredRec, expiredIntent = nil, nil, nil, nil, nil
	local function applyTx(old)
		err, started, ended, expiredRec, expiredIntent = nil, nil, nil, nil, nil
		local cur = type(old) == "table" and old or { state = "neutral" }
		local state = cur.state or "neutral"
		local carryPayout = cur.pendingPayout
		-- если прежняя война уже истекла по времени, фиксируем её завершение И намерение выплаты атомарно
		if state == "war" and cur.status == "active" and cur.endsAt and t >= cur.endsAt then
			expiredRec = summary(cur, "time", t)
			expiredIntent = buildWarPayoutIntent(expiredRec, key)
			carryPayout = expiredIntent or carryPayout
			cur = { state = "neutral", since = cur.endsAt, last = expiredRec, pendingPayout = carryPayout }
			state = "neutral"
		end
		if action == "war" then
			if state == "war" then
				err = "Война уже идёт"
				return nil
			end
			if state == "allied" then
				err = "Сначала разорвите союз"
				return nil
			end
			if cur.last and cur.last.endedAt and (t - cur.last.endedAt) < cooldown then
				local waitSec = math.ceil(cooldown - (t - cur.last.endedAt))
				err = "Перерыв после прошлой войны ещё не истёк (" .. waitSec .. " с)"
				return nil
			end
			local doc = {
				state = "war",
				id = Social.newWarId(),
				aid = myId,
				bid = otherId,
				startAt = t,
				endsAt = t + Config.AllyWarDur,
				pts = { [tostring(myId)] = 0, [tostring(otherId)] = 0 },
				declaredBy = uid,
				status = "active",
				last = cur.last,
				pendingPayout = carryPayout,
			}
			started = doc
			return doc
		elseif action == "allied" then
			if state == "war" then
				err = "Сначала заключите мир"
				return nil
			end
			if state == "allied" then
				err = "Союз уже заключён"
				return nil
			end
			return { state = "allied", since = t, aid = myId, bid = otherId, last = cur.last, pendingPayout = carryPayout }
		else
			if state == "neutral" then
				err = "Отношения уже нейтральные"
				return nil
			end
			if state == "war" then
				ended = summary(cur, "peace", t)
				return { state = "neutral", since = t, last = ended, pendingPayout = carryPayout }
			end
			return { state = "neutral", since = t, last = cur.last, pendingPayout = carryPayout }
		end
	end

	local finalDoc
	if Social.enabled then
		local ok, res = dsCall("UpdateAsync", "r_" .. key, applyTx)
		if not ok then
			return "Сервер занят, попробуйте позже"
		end
		finalDoc = res
	else
		local cur = Social.relCache[key] and Social.relCache[key].doc or nil
		finalDoc = applyTx(clone(cur))
	end
	if err then
		return err
	end
	if expiredRec then
		recordWar(expiredRec, key, expiredIntent)
	end
	Social.relCache[key] = { doc = finalDoc, t = t }
	if started then
		Social.knownWars[key] = started
		linkAlliancePartner(myId, otherId, started.id, t)
		linkAlliancePartner(otherId, myId, started.id, nil)
		if not indexUpdate(key, true) then
			-- запись войны успешна, но wars_index временно недоступен: ключ гарантированно восстановится в recoverWarIndex()
			Social.pendingIndexAdd[key] = started.id
		end
		Session.announce("ВОЙНА альянсов: [" .. mine.tag .. "] против [" .. other.tag .. "]. Срок " .. math.floor(Config.AllyWarDur / 60) .. " мин", "warn")
		Social.publish("diplo", { key = key, state = "war", a = mine.tag, b = other.tag, aid = myId, bid = otherId })
		return nil
	end
	if ended then
		Social.knownWars[key] = nil
		indexUpdate(key, false)
		recordWar(ended, key)
		Social.publish("diplo", { key = key, state = "neutral", a = mine.tag, b = other.tag, aid = myId, bid = otherId })
		return nil
	end
	linkAlliancePartner(myId, otherId, nil, nil)
	linkAlliancePartner(otherId, myId, nil, nil)
	local label = action == "allied" and "Союз заключён" or "Отношения: нейтралитет"
	Session.announce(label .. ": [" .. mine.tag .. "] и [" .. other.tag .. "]", "info")
	Social.publish("diplo", { key = key, state = action, a = mine.tag, b = other.tag, aid = myId, bid = otherId })
	return nil
end

function Social.addPoints(winnerAid, otherAid, n)
	if not winnerAid or not otherAid or winnerAid == 0 or otherAid == 0 or winnerAid == otherAid then
		return false
	end
	local key = relKey(winnerAid, otherAid)
	local t = now()
	if not Social.enabled then
		local c = Social.relCache[key]
		if c and isActiveWarDoc(c.doc, t) then
			local k = tostring(winnerAid)
			c.doc.pts[k] = (c.doc.pts[k] or 0) + n
			return true
		end
		return false
	end
	local done = false
	dsCall("UpdateAsync", "r_" .. key, function(old)
		done = false
		if not isActiveWarDoc(old, t) then
			return nil
		end
		local k = tostring(winnerAid)
		old.pts[k] = (old.pts[k] or 0) + n
		done = true
		return old
	end)
	Social.relCache[key] = nil
	return done
end

-- Атомарное и идемпотентное завершение войны по сроку:
-- намерение выплаты (pendingPayout) сохраняется В ТОЙ ЖЕ транзакции UpdateAsync("r_" .. key), что и итог войны.
-- Запись из wars_index НЕ удаляется, пока все награды не будут подтверждённо поставлены в постоянные очереди.
function Social.finishWar(key, warId)
	local t = now()
	local rec = nil
	local intent = nil
	if Social.enabled then
		local ok = dsCall("UpdateAsync", "r_" .. key, function(old)
			rec = nil
			intent = nil
			if type(old) ~= "table" or old.state ~= "war" or old.id ~= warId or old.status ~= "active" then
				return nil
			end
			rec = summary(old, "time", t)
			intent = buildWarPayoutIntent(rec, key)
			return { state = "neutral", since = t, last = rec, pendingPayout = intent }
		end)
		if not ok or not rec then
			return false
		end
	else
		local c = Social.relCache[key]
		local old = c and c.doc
		if type(old) ~= "table" or old.state ~= "war" or old.id ~= warId or old.status ~= "active" then
			return false
		end
		rec = summary(old, "time", t)
		intent = buildWarPayoutIntent(rec, key)
		Social.relCache[key] = { doc = { state = "neutral", since = t, last = rec, pendingPayout = intent }, t = t }
	end
	Social.relCache[key] = nil
	if not intent then
		Social.knownWars[key] = nil
		Social.pendingIndexAdd[key] = nil
		indexUpdate(key, false)
	end
	recordWar(rec, key, intent)
	Social.publish("diplo", { key = key, state = "neutral", a = "", b = "" })
	return true
end
finishWarForward = Social.finishWar

-- Восстановление потерянных записей wars_index по локальной очереди и activeWars альянсов
function Social.recoverWarIndex()
	if not Social.enabled then
		return 0
	end
	local recovered = 0
	local candidates = {}
	for key in pairs(Social.pendingIndexAdd) do
		candidates[key] = true
	end
	for key in pairs(Social.knownWars) do
		candidates[key] = true
	end
	for _, a in pairs(Social.alliances) do
		for otherStr in pairs(a.activeWars or {}) do
			local oid = tonumber(otherStr)
			if oid then
				candidates[relKey(a.id, oid)] = true
			end
		end
	end
	for key in pairs(Social.pendingIndexRem) do
		indexUpdate(key, false)
	end
	if next(candidates) == nil then
		return 0
	end
	local okI, list = dsCall("GetAsync", Social.INDEX_KEY)
	if not okI then
		return 0
	end
	local inIndex = {}
	for _, k in ipairs(type(list) == "table" and list or {}) do
		inIndex[k] = true
	end
	local t = now()
	local finished = 0
	for key in pairs(candidates) do
		if not inIndex[key] then
			local okR, doc = dsCall("GetAsync", "r_" .. key)
			if okR then
				if type(doc) == "table" and doc.state == "war" and doc.status == "active" then
					if doc.endsAt and t >= doc.endsAt then
						if Social.finishWar(key, doc.id) then
							finished = finished + 1
						end
						Social.pendingIndexAdd[key] = nil
						recovered = recovered + 1
					elseif indexUpdate(key, true) then
						Social.knownWars[key] = doc
						recovered = recovered + 1
					end
				elseif type(doc) == "table" and type(doc.pendingPayout) == "table" then
					if Social.recoverPayoutJournalEntry(key, doc.pendingPayout) then
						Social.pendingIndexAdd[key] = nil
						recovered = recovered + 1
					end
				else
					Social.pendingIndexAdd[key] = nil
					local aStr, bStr = string.match(key, "^(%d+)_(%d+)$")
					local aid, bid = tonumber(aStr), tonumber(bStr)
					if aid and Social.alliances[aid] and Social.alliances[aid].activeWars[tostring(bid)] then
						linkAlliancePartner(aid, bid, nil, nil)
					end
					if bid and Social.alliances[bid] and Social.alliances[bid].activeWars[tostring(aid)] then
						linkAlliancePartner(bid, aid, nil, nil)
					end
				end
			end
		else
			Social.pendingIndexAdd[key] = nil
		end
	end
	Social.stats.indexRecovered = Social.stats.indexRecovered + recovered
	return recovered, finished
end

function Social.checkWars()
	local t = now()
	if not Social.enabled then
		local finished = 0
		for key, doc in pairs(clone(Social.knownWars)) do
			if doc.endsAt and t >= doc.endsAt and Social.finishWar(key, doc.id) then
				finished = finished + 1
			end
		end
		Social.recoverPayoutJournal()
		return finished
	end
	local _, recFinished = Social.recoverWarIndex()
	local finished = recFinished or 0
	Social.recoverPayoutJournal()
	local ok, list = dsCall("GetAsync", Social.INDEX_KEY)
	if not ok or type(list) ~= "table" then
		return finished
	end
	local seen = {}
	for _, key in ipairs(list) do
		seen[key] = true
		local ok2, doc = dsCall("GetAsync", "r_" .. key)
		if ok2 and type(doc) == "table" and doc.state == "war" and doc.status == "active" then
			if doc.endsAt and t >= doc.endsAt then
				if Social.finishWar(key, doc.id) then
					finished = finished + 1
				end
			else
				Social.knownWars[key] = doc
			end
		elseif ok2 and type(doc) == "table" and type(doc.pendingPayout) == "table" then
			-- Не удаляем key из wars_index, пока все выплаты не завершены!
			Social.recoverPayoutJournalEntry(key, doc.pendingPayout)
		elseif ok2 then
			Social.knownWars[key] = nil
			indexUpdate(key, false)
		end
	end
	for key in pairs(Social.knownWars) do
		if not seen[key] and not Social.pendingIndexAdd[key] then
			Social.knownWars[key] = nil
		end
	end
	return finished
end

function Social.warsOf(aid)
	local out = {}
	local mine = Social.getAlliance(aid)
	if not mine then
		return out
	end
	local targets = {}
	for otherId in pairs(Social.alliances) do
		if otherId ~= aid then
			targets[otherId] = true
		end
	end
	for otherStr in pairs(mine.activeWars or {}) do
		local oid = tonumber(otherStr)
		if oid and oid ~= aid then
			targets[oid] = true
		end
	end
	local t = now()
	for otherId in pairs(targets) do
		local doc = Social.loadRelation(aid, otherId)
		if isActiveWarDoc(doc, t) then
			local other = Social.getAlliance(otherId)
			table.insert(out, {
				aid = aid,
				bid = otherId,
				enemy = other and other.tag or "?",
				enemyName = other and other.name or ("Альянс #" .. otherId),
				mine = doc.pts[tostring(aid)] or 0,
				theirs = doc.pts[tostring(otherId)] or 0,
				left = math.max(0, math.floor(doc.endsAt - t)),
			})
		end
	end
	return out
end

function Social.worldWars()
	local out = {}
	local t = now()
	for _, doc in pairs(Social.knownWars) do
		if isActiveWarDoc(doc, t) then
			local A, B = Social.getAlliance(doc.aid), Social.getAlliance(doc.bid)
			table.insert(out, {
				aid = doc.aid,
				bid = doc.bid,
				tagA = A and A.tag or "?",
				tagB = B and B.tag or "?",
				pa = doc.pts[tostring(doc.aid)] or 0,
				pb = doc.pts[tostring(doc.bid)] or 0,
				left = math.max(0, math.floor(doc.endsAt - t)),
			})
		end
	end
	return out
end

---------------------------------------------------------------- межсерверный каталог, пагинация и состав

local function buildSummaryItem(a)
	local regions = Session.territory and Session.territory.ofAlliance(a.id) or 0
	return {
		id = a.id,
		name = a.name,
		tag = a.tag,
		n = #a.members,
		max = Social.MAX_MEMBERS,
		score = computeAllianceScore(a),
		regions = regions,
		leader = a.leader,
	}
end

local function sortAllianceItems(items)
	table.sort(items, function(x, y)
		if x.score ~= y.score then
			return x.score > y.score
		end
		if x.regions ~= y.regions then
			return x.regions > y.regions
		end
		return x.id < y.id
	end)
end

--[[
	Межсерверный поиск и пагинация альянсов (OrderedDataStore + индивидуальные документы a_<id>):
	opts = { page = 1, pageSize = Config.AllyPageSize, query = "" }.
	Возвращает { items = {...}, page = page, pageSize = pageSize, hasMore = boolean, query = query }.
	Не зависит от локального Social.alliances и не создаёт единый гигантский документ.
]]
function Social.directory(opts)
	opts = opts or {}
	local page = math.max(1, math.floor(tonumber(opts.page) or 1))
	local pageSize = Util.clamp(math.floor(tonumber(opts.pageSize) or Config.AllyPageSize or 8), 1, 25)
	local query = trim(tostring(opts.query or ""))
	local qLower = lowerUtf8(query)

	local function matchesQuery(a)
		if qLower == "" then
			return true
		end
		if tostring(a.id) == query then
			return true
		end
		if string.find(lowerUtf8(a.name), qLower, 1, true) then
			return true
		end
		if string.find(lowerUtf8(a.tag), qLower, 1, true) then
			return true
		end
		return false
	end

	if Social.enabled and rankDs then
		if qLower == "" then
			local okP, pages = rankCall("GetSortedAsync", false, pageSize)
			if okP and pages then
				for _ = 2, page do
					if pages.IsFinished then
						return { items = {}, page = page, pageSize = pageSize, hasMore = false, query = "" }
					end
					local okAdv = pcall(function()
						pages:AdvanceToNextPageAsync()
					end)
					if not okAdv then
						return { items = {}, page = page, pageSize = pageSize, hasMore = false, query = "" }
					end
				end
				local okCur, entries = pcall(function()
					return pages:GetCurrentPage()
				end)
				local items = {}
				if okCur and type(entries) == "table" then
					for _, e in ipairs(entries) do
						local aid = tonumber(e.key)
						if aid then
							local a = Social.getAlliance(aid)
							if a then
								table.insert(items, buildSummaryItem(a))
							else
								-- если альянс удалён, очищаем устаревшую строку индекса
								local okDoc, doc = fetchDoc(aid)
								if okDoc and not doc then
									removeRank(aid)
								end
							end
						end
					end
				end
				sortAllianceItems(items)
				return { items = items, page = page, pageSize = pageSize, hasMore = not pages.IsFinished, query = "" }
			end
		else
			-- Поиск по запросу: сканируем страницы индекса по 25 записей без загрузки всей базы разом
			local okP, pages = rankCall("GetSortedAsync", false, 25)
			if okP and pages then
				local matched = {}
				local needEnd = page * pageSize
				local scannedPages = 0
				while scannedPages < 10 do
					scannedPages = scannedPages + 1
					local okCur, entries = pcall(function()
						return pages:GetCurrentPage()
					end)
					if not okCur or type(entries) ~= "table" then
						break
					end
					for _, e in ipairs(entries) do
						local aid = tonumber(e.key)
						local a = aid and Social.getAlliance(aid)
						if a and matchesQuery(a) then
							table.insert(matched, buildSummaryItem(a))
						end
					end
					if #matched > needEnd or pages.IsFinished then
						break
					end
					local okAdv = pcall(function()
						pages:AdvanceToNextPageAsync()
					end)
					if not okAdv then
						break
					end
				end
				sortAllianceItems(matched)
				local startIdx = (page - 1) * pageSize + 1
				local slice = {}
				for i = startIdx, math.min(#matched, needEnd) do
					table.insert(slice, matched[i])
				end
				return { items = slice, page = page, pageSize = pageSize, hasMore = #matched > needEnd, query = query }
			end
		end
	end

	-- Резервный путь (офлайн Studio без API или временный сбой OrderedDataStore)
	local all = {}
	for _, a in pairs(Social.alliances) do
		if matchesQuery(a) then
			table.insert(all, buildSummaryItem(a))
		end
	end
	sortAllianceItems(all)
	local startIdx = (page - 1) * pageSize + 1
	local needEnd = page * pageSize
	local slice = {}
	for i = startIdx, math.min(#all, needEnd) do
		table.insert(slice, all[i])
	end
	return { items = slice, page = page, pageSize = pageSize, hasMore = #all > needEnd, query = query }
end

-- Первая страница рейтинга альянсов (с коротким кэшем для ежесекундного Snapshot)
function Social.list()
	local t = now()
	if Social.dirCache and t - Social.dirCache.t < Social.DIR_TTL then
		return Social.dirCache.items
	end
	local res = Social.directory({ page = 1, pageSize = Config.AllyPageSize or 8 })
	Social.dirCache = { items = res.items, t = t }
	return res.items
end

-- Просмотр состава, истории и дипломатии любого альянса (в том числе с другого сервера)
function Social.detail(id, fresh)
	local a = Social.getAlliance(id, fresh)
	if not a then
		return nil
	end
	local members = {}
	local infoMap = a.memberInfo or {}
	for _, u in ipairs(a.members) do
		local rt = Session.rtOf(u)
		local p = Session.get(u)
		local saved = infoMap[tostring(u)]
		table.insert(members, {
			uid = u,
			name = (rt and rt.name) or (saved and saved.name) or ("Игрок" .. tostring(u)),
			role = a.roles[u] or "member",
			score = p and math.floor(p.score) or (saved and math.floor(saved.score or 0) or 0),
			online = p ~= nil,
		})
	end
	local otherIds = {}
	for oid in pairs(Social.alliances) do
		if oid ~= id then
			otherIds[oid] = true
		end
	end
	for oStr in pairs(a.partners or {}) do
		local oid = tonumber(oStr)
		if oid and oid ~= id then
			otherIds[oid] = true
		end
	end
	for oStr in pairs(a.activeWars or {}) do
		local oid = tonumber(oStr)
		if oid and oid ~= id then
			otherIds[oid] = true
		end
	end
	for _, item in ipairs(Social.list()) do
		if item.id ~= id then
			otherIds[item.id] = true
		end
	end
	local diplo = {}
	local t = now()
	for oid in pairs(otherIds) do
		local other = Social.getAlliance(oid)
		if other then
			local doc = Social.loadRelation(id, oid)
			local state = doc and doc.state or "neutral"
			local entry = { id = other.id, name = other.name, tag = other.tag, state = state, mine = 0, theirs = 0, left = 0 }
			if isActiveWarDoc(doc, t) then
				entry.mine = doc.pts[tostring(id)] or 0
				entry.theirs = doc.pts[tostring(oid)] or 0
				entry.left = math.max(0, math.floor(doc.endsAt - t))
			end
			table.insert(diplo, entry)
		end
	end
	table.sort(diplo, function(x, y)
		return x.name < y.name
	end)
	local hist = {}
	for i = #a.history, math.max(1, #a.history - 9), -1 do
		table.insert(hist, a.history[i])
	end
	return {
		id = a.id,
		name = a.name,
		tag = a.tag,
		leader = a.leader,
		score = computeAllianceScore(a),
		regions = Session.territory and Session.territory.ofAlliance(a.id) or 0,
		members = members,
		diplo = diplo,
		history = hist,
	}
end

---------------------------------------------------------------- межсерверная связь и периодическая сверка

function Social.publish(kind, data)
	if not messaging then
		Social.stats.publishFailed = Social.stats.publishFailed + 1
		return false
	end
	local ok = pcall(function()
		messaging:PublishAsync(Config.DiploTopic or "BlockdomsDiplo", { kind = kind, data = data, origin = Social.origin })
	end)
	if ok then
		Social.stats.published = Social.stats.published + 1
	else
		Social.stats.publishFailed = Social.stats.publishFailed + 1
	end
	return ok
end

local function forgetAlliance(id)
	dropCache(id)
	Social.dirCache = nil
	for u, aid in pairs(Social.byUid) do
		if aid == id then
			Social.byUid[u] = nil
		end
	end
end

function Social.resync(id)
	if not id or id == 0 then
		return
	end
	Social.stats.resynced = Social.stats.resynced + 1
	Social.dirCache = nil
	local a = Social.getAlliance(id, true)
	if not a and Social.enabled then
		local ok, doc = fetchDoc(id)
		if ok and not doc then
			forgetAlliance(id)
		end
		return
	end
	if a then
		for u, aid in pairs(Social.byUid) do
			if aid == id and not a.roles[u] then
				Social.byUid[u] = nil
			end
		end
	end
end

local function seenMessage(key)
	if not key or key == "" then
		return false
	end
	local t = now()
	local prev = Social.seenMsgs[key]
	if prev and (t - prev) < 300 then
		return true
	end
	Social.seenMsgs[key] = t
	-- ограниченная очистка кэша дедупликации
	local count = 0
	for k, ts in pairs(Social.seenMsgs) do
		count = count + 1
		if (t - ts) >= 300 then
			Social.seenMsgs[k] = nil
			count = count - 1
		end
	end
	if count > 256 then
		Social.seenMsgs = { [key] = t }
	end
	return false
end

function Social.onMessage(body)
	if type(body) ~= "table" or body.origin == Social.origin then
		return
	end
	Social.stats.received = Social.stats.received + 1
	local d = type(body.data) == "table" and body.data or {}
	if body.kind == "ally_sync" then
		if d.gone then
			forgetAlliance(d.id)
		else
			Social.resync(d.id)
		end
		if d.kicked and d.uid then
			local kickKey = "kick:" .. tostring(d.id) .. ":" .. tostring(d.uid)
			if not seenMessage(kickKey) then
				Session.notify(d.uid, "Вас исключили из альянса", "warn")
			end
		end
	elseif body.kind == "ally_invite" then
		local toUid = tonumber(d.toUid)
		if toUid and Session.get(toUid) then
			Social.loadInvites(toUid)
			local invKey = d.token and ("inv:" .. tostring(d.token)) or ("inv:" .. tostring(d.id) .. ":" .. tostring(toUid))
			if not seenMessage(invKey) then
				Session.notify(toUid, "Приглашение в альянс [" .. tostring(d.tag or "?") .. "] " .. tostring(d.name or "") .. " — откройте «Альянс»", "good")
			end
		end
	elseif body.kind == "diplo" then
		if d.key then
			Social.relCache[d.key] = nil
			if d.state ~= "war" then
				Social.knownWars[d.key] = nil
			end
		end
		local ta = trim(tostring(d.a or ""))
		local tb = trim(tostring(d.b or ""))
		if ta ~= "" and tb ~= "" then
			Session.announce("Дипломатия: [" .. ta .. "] и [" .. tb .. "] — " .. tostring(d.state), "info")
		end
	elseif body.kind == "war_end" then
		if d.key then
			Social.relCache[d.key] = nil
			Social.knownWars[d.key] = nil
		end
		local wKey = "wend:" .. tostring(d.key or "") .. ":" .. tostring(d.text or "")
		if not seenMessage(wKey) and d.text and d.text ~= "" then
			Session.announce(tostring(d.text), "info")
		end
	elseif body.kind == "ally_new" then
		Social.dirCache = nil
		local nKey = "anew:" .. tostring(d.id or "")
		if not seenMessage(nKey) then
			Session.announce("На арене новый альянс: [" .. tostring(d.tag) .. "] " .. tostring(d.name), "info")
		end
	end
end

function Social.init()
	if not messaging then
		return false, "MessagingService unavailable"
	end
	local ok, err = pcall(function()
		messaging:SubscribeAsync(Config.DiploTopic or "BlockdomsDiplo", function(msg)
			Social.onMessage(msg and msg.Data)
		end)
	end)
	return ok, err
end

-- Повтор отложенных операций: снятие членства, удаление приглашений, очереди наград, незавершённые выплаты, индекс войн
function Social.flushPending()
	if not Social.enabled then
		return 0
	end
	local done = 0
	for uid, allyId in pairs(clone(Social.pendingRelease)) do
		if releaseMember(uid, allyId) then
			done = done + 1
		end
	end
	for uid, list in pairs(clone(Social.pendingInviteRem)) do
		Social.pendingInviteRem[uid] = nil
		for _, item in ipairs(list) do
			if removeInviteFromStore(uid, item.id, item.token) then
				done = done + 1
			end
		end
	end
	-- повтор не записанных в pc_<uid> наград (при сбое queueCredit)
	for uid, bucket in pairs(clone(Social.pendingCredits)) do
		for _, job in pairs(clone(bucket)) do
			if Social.queueCredit(uid, job, job.warId) then
				done = done + 1
			end
		end
	end
	-- повтор удаления уже подтверждённо сохранённых наград из pc_<uid>
	for uid, idMap in pairs(clone(Social.pendingCreditRem)) do
		if removeCreditsFromStore(uid, idMap) then
			done = done + 1
		end
	end
	-- повтор незавершённых выплат из постоянного журнала war_payouts_index (переживает сбой первой записи в a_<aid> и рестарт!)
	done = done + Social.recoverPayoutJournal()
	-- повтор незавершённых выплат альянсов (включая загруженные из DataStore doc.warPayouts)
	if #Social.pendingPayouts > 0 then
		local batch = Social.pendingPayouts
		Social.pendingPayouts = {}
		for _, job in ipairs(batch) do
			local opts = (type(job.members) == "table" and #job.members > 0) and { members = clone(job.members) } or nil
			if Social.payMembers(job.aid, job.credit, job.warId, opts) then
				done = done + 1
			end
		end
	end
	for aid, a in pairs(clone(Social.alliances)) do
		if a.warPayouts and next(a.warPayouts) ~= nil then
			done = done + Social.resumePayouts(aid)
		end
	end
	for id, val in pairs(clone(Social.pendingRankSync)) do
		if rankCall("SetAsync", tostring(id), val) then
			Social.pendingRankSync[id] = nil
			done = done + 1
		end
	end
	local rec = Social.recoverWarIndex()
	return done + (rec or 0)
end

function Social.revalidate()
	if not Social.enabled then
		return 0
	end
	Social.stats.revalidated = Social.stats.revalidated + 1
	Social.flushPending()
	-- обновляем карточки и рейтинг альянсов онлайн-игроков
	local touchedAllies = {}
	for _, p in ipairs(Session.online()) do
		local aid = Social.byUid[p.uid]
		if aid then
			touchedAllies[aid] = true
		end
	end
	for aid in pairs(touchedAllies) do
		mutate(aid, function(doc)
			for _, u in ipairs(doc.members) do
				if Session.get(u) then
					doc.memberInfo[tostring(u)] = playerSummary(u, doc.memberInfo[tostring(u)])
				end
			end
			return nil
		end)
	end
	local ids = {}
	for id in pairs(Social.alliances) do
		table.insert(ids, id)
	end
	for _, id in ipairs(ids) do
		Social.resync(id)
		if Social.alliances[id] then
			syncRank(Social.alliances[id])
		end
	end
	local fixed = 0
	for _, p in ipairs(Session.online()) do
		local uid = p.uid
		local ok, ptr = dsCall("GetAsync", "m_" .. uid)
		if ok then
			local want = (type(ptr) == "number" and ptr ~= 0) and ptr or nil
			if want ~= Social.byUid[uid] then
				fixed = fixed + 1
				if want then
					local a = Social.getAlliance(want, true)
					if not (a and a.roles[uid]) then
						Social.byUid[uid] = nil
					end
				else
					Social.byUid[uid] = nil
				end
			end
		end
		Social.loadInvites(uid)
		local rt = Session.rtOf(uid)
		if rt and not rt.noSave then
			Social.drainCredits(uid)
		end
	end
	Social.relCache = {}
	Social.dirCache = nil
	Social.recoverWarIndex()
	return fixed
end

function Social.tick(dt)
	Social.revalAcc = (Social.revalAcc or 0) + (dt or 10)
	if Social.revalAcc >= Social.REVALIDATE_EVERY then
		Social.revalAcc = 0
		Social.revalidate()
	end
	return Social.checkWars()
end

return Social
