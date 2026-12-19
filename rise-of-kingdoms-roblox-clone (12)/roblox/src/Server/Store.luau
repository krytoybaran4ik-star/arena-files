--[[
	Blockdoms — хранение профилей (ServerScriptService/Server/Store).
	• Сессионная блокировка: профиль открыт только на одном сервере (UpdateAsync + метка времени).
	• Повторные попытки записи с паузой; при неудаче профиль не теряется — сохранение повторится.
	• Повреждённые данные не перезаписываются (статус "corrupt"), чтобы не стереть прогресс игрока.
	• Таблица рейтинга (OrderedDataStore) по суммарным очкам.
]]
local DataStoreService = game:GetService("DataStoreService")
local RS = game:GetService("ReplicatedStorage")
local Config = require(RS:WaitForChild("Shared"):WaitForChild("Config"))

local Store = {}
-- Идентификатор сессии: в тестах его меняют, чтобы имитировать второй сервер
Store.session = (game.JobId ~= "" and game.JobId) or ("studio-" .. tostring(math.random(1, 1000000000)))
Store.retries = 3

local profiles, board
Store.enabled = pcall(function()
	profiles = DataStoreService:GetDataStore(Config.DataStoreName)
	board = DataStoreService:GetOrderedDataStore(Config.BoardName)
end)

local function locked(old)
	return old and old.lock and old.lock.id ~= Store.session and os.time() - old.lock.t < Config.LockStale
end

-- Возвращает данные и статус: "ok" | "new" | "locked" | "corrupt" | "error" | "offline"
function Store.load(uid)
	if not Store.enabled or not profiles then
		return nil, "offline"
	end
	local key = "p_" .. uid
	local status = "ok"
	local ok, rec = pcall(function()
		return profiles:UpdateAsync(key, function(old)
			if locked(old) then
				status = "locked"
				return nil
			end
			if old and old.data ~= nil and type(old.data) ~= "table" then
				status = "corrupt"
				return nil
			end
			return { data = old and old.data or nil, lock = { id = Store.session, t = os.time() } }
		end)
	end)
	if not ok then
		return nil, "error"
	end
	if status ~= "ok" then
		return nil, status
	end
	if rec == nil or rec.data == nil then
		return nil, "new"
	end
	return rec.data, "ok"
end

-- Сохраняет профиль. release = true снимает блокировку (при выходе игрока).
function Store.save(uid, data, release)
	if not Store.enabled or not profiles then
		return false, "offline"
	end
	local key = "p_" .. uid
	for attempt = 1, Store.retries do
		local lost = false
		local ok = pcall(function()
			profiles:UpdateAsync(key, function(old)
				if locked(old) then
					lost = true
					return nil
				end
				return { data = data, lock = (not release) and { id = Store.session, t = os.time() } or nil }
			end)
		end)
		if lost then
			return false, "lost"
		end
		if ok then
			return true, "ok"
		end
		task.wait(attempt)
	end
	return false, "error"
end

function Store.setScore(uid, score)
	if not Store.enabled or not board then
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
