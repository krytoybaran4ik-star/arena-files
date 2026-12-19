--[[
	Blockdoms — хранение профилей (ServerScriptService/Server/Store).
	• Сессионная блокировка: профиль открыт только на одном сервере (UpdateAsync + метка времени).
	• Повторные попытки записи с паузой; при неудаче профиль не теряется — сохранение повторится.
	• Повреждённые данные не перезаписываются (статус "corrupt"), чтобы не стереть прогресс игрока.
	• Таблица рейтинга (OrderedDataStore) по суммарным очкам.
]]
local DataStoreService = game:GetService("DataStoreService")
local HttpService = nil
pcall(function()
	HttpService = game:GetService("HttpService")
end)
local RS = game:GetService("ReplicatedStorage")
local Config = require(RS:WaitForChild("Shared"):WaitForChild("Config"))

local function makeSessionId()
	if HttpService then
		local ok, guid = pcall(function()
			return HttpService:GenerateGUID(false)
		end)
		if ok and type(guid) == "string" and guid ~= "" then
			return "studio-" .. guid
		end
	end
	return "studio-" .. tostring(os.time()) .. "-" .. tostring(math.random(1, 1000000000))
end

local function backoff(attempt)
	local base = math.min(4, 0.4 * (2 ^ (attempt - 1)))
	task.wait(base + math.random() * 0.35)
end

local Store = {}
-- Идентификатор сессии: в тестах его меняют, чтобы имитировать второй сервер
Store.session = (game.JobId ~= "" and game.JobId) or makeSessionId()
Store.retries = 3
Store.loadRetries = 3

local profiles, board
Store.enabled = pcall(function()
	profiles = DataStoreService:GetDataStore(Config.DataStoreName)
	board = DataStoreService:GetOrderedDataStore(Config.BoardName)
end)

local function locked(old)
	return old and old.lock and old.lock.id ~= Store.session and os.time() - old.lock.t < Config.LockStale
end

local function isCorrupt(old)
	return old and old.data ~= nil and type(old.data) ~= "table"
end

-- Возвращает данные и статус: "ok" | "new" | "locked" | "corrupt" | "error" | "offline"
function Store.load(uid)
	if not Store.enabled or not profiles then
		return nil, "offline"
	end
	local key = "p_" .. uid
	for attempt = 1, Store.loadRetries do
		local status = "ok"
		local ok, rec = pcall(function()
			return profiles:UpdateAsync(key, function(old)
				status = "ok"
				if locked(old) then
					status = "locked"
					return nil
				end
				if isCorrupt(old) then
					status = "corrupt"
					return nil
				end
				return { data = old and old.data or nil, lock = { id = Store.session, t = os.time() } }
			end)
		end)
		if ok then
			if status ~= "ok" then
				return nil, status
			end
			if rec == nil or rec.data == nil then
				return nil, "new"
			end
			return rec.data, "ok"
		end
		if attempt < Store.loadRetries then
			backoff(attempt)
		end
	end
	return nil, "error"
end

-- Сохраняет профиль. release = true снимает блокировку (при выходе игрока).
function Store.save(uid, data, release)
	if not Store.enabled or not profiles then
		return false, "offline"
	end
	local key = "p_" .. uid
	for attempt = 1, Store.retries do
		local lost = false
		local corrupt = false
		local ok = pcall(function()
			profiles:UpdateAsync(key, function(old)
				lost = false
				corrupt = false
				if locked(old) then
					lost = true
					return nil
				end
				if isCorrupt(old) then
					corrupt = true
					return nil
				end
				return { data = data, lock = (not release) and { id = Store.session, t = os.time() } or nil }
			end)
		end)
		if lost then
			return false, "lost"
		end
		if corrupt then
			return false, "corrupt"
		end
		if ok then
			return true, "ok"
		end
		if attempt < Store.retries then
			backoff(attempt)
		end
	end
	return false, "error"
end

-- Безопасно снимает только блокировку текущего сервера, не затрагивая данные профиля и чужие блокировки.
-- Возвращает (ok, status): "released" | "not_owned" | "missing" | "offline" | "error"
function Store.releaseLock(uid)
	if not Store.enabled or not profiles then
		return false, "offline"
	end
	local key = "p_" .. uid
	for attempt = 1, Store.retries do
		local status = "released"
		local ok = pcall(function()
			profiles:UpdateAsync(key, function(old)
				status = "released"
				if type(old) ~= "table" then
					status = "missing"
					return nil
				end
				if not old.lock then
					status = "released"
					return nil
				end
				if old.lock.id ~= Store.session then
					status = "not_owned"
					return nil
				end
				return { data = old.data, lock = nil }
			end)
		end)
		if ok then
			if status == "not_owned" then
				return false, "not_owned"
			end
			return true, status
		end
		if attempt < Store.retries then
			backoff(attempt)
		end
	end
	return false, "error"
end

function Store.setScore(uid, score)
	if not Store.enabled or not board then
		return
	end
	if type(score) ~= "number" or score ~= score or score == math.huge or score < 0 then
		return
	end
	pcall(function()
		board:SetAsync(tostring(uid), math.floor(score))
	end)
end

-- Топ игроков: массив { uid, score }
function Store.top(n)
	local out = {}
	if not Store.enabled or not board then
		return out
	end
	local ok, list = pcall(function()
		return board:GetSortedAsync(false, n):GetCurrentPage()
	end)
	if not ok then
		return out
	end
	for _, e in ipairs(list) do
		table.insert(out, { uid = tonumber(e.key), score = e.value })
	end
	return out
end

return Store
