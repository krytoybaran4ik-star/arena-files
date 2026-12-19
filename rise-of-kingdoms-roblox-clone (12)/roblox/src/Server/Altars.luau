--[[
	Blockdoms 6.5.0 — 4 стратегических алтаря по сторонам света (ServerScriptService/Server/Altars).
	• Алтарь изобилия (N): +15% сбор ресурсов
	• Алтарь войны (E): +10% атака войск альянса
	• Алтарь защиты (S): +10% защита войск альянса
	• Алтарь процветания (W): +12% производство ресурсов городами
	Условия захвата: только альянс, физический контакт с активной территорией альянса,
	устранение охраны, непрерывный неспорный контроль Config.AltarCaptureTime (180 с).
	Награда выдаётся всем участникам через Social.payMembers (с суточным лимитом на пару алтарь+альянс).
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))

local Altars = {
	list = {}, -- массив из 4 алтарей
	dailyPaid = {}, -- локальная страховка "altar:<id>:<aid>:<day>" = true
}

local function dist(ax, az, bx, bz)
	local dx, dz = ax - bx, az - bz
	return math.sqrt(dx * dx + dz * dz)
end

local function dirVec(dir)
	if dir == "N" then return 0, -1 end
	if dir == "E" then return 1, 0 end
	if dir == "S" then return 0, 1 end
	return -1, 0
end

local function snapPassable(map, tx, tz)
	local i0, j0 = MapData.worldToCell(map, tx, tz)
	for rad = 0, 12 do
		for dj = -rad, rad do
			for di = -rad, rad do
				local ii, jj = i0 + di, j0 + dj
				if MapData.passable(map, ii, jj) then
					return MapData.cellToWorld(map, ii, jj)
				end
			end
		end
	end
	return MapData.cellToWorld(map, map.center.i, map.center.j)
end

function Altars.init(map)
	Altars.list = {}
	Altars.dailyPaid = {}
	local half = map.n * map.tile / 2
	local r = half * 0.56
	local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
	local guardBase = Config.AltarGuardTroops or 1400
	for _, def in ipairs(Config.Altars or {}) do
		local dx, dz = dirVec(def.dir)
		local x, z = snapPassable(map, cx + dx * r, cz + dz * r)
		Altars.list[#Altars.list + 1] = {
			id = def.id,
			name = def.name,
			dir = def.dir,
			stat = def.stat,
			bonus = def.bonus,
			color = def.color,
			desc = def.desc,
			x = x,
			z = z,
			ownerAlly = 0,
			captureAlly = 0,
			progress = 0, -- 0..Config.AltarCaptureTime
			contested = false,
			guard = math.floor(guardBase),
			guardMax = math.floor(guardBase),
		}
	end
end

function Altars.find(id)
	for _, al in ipairs(Altars.list) do
		if al.id == id then
			return al
		end
	end
	return nil
end

-- Возвращает накопленные бонусы альянса (с общим потолком Config.AltarMaxBonusCap)
function Altars.bonusFor(allyId)
	local out = { gather = 0, atk = 0, def = 0, prod = 0 }
	if not allyId or allyId == 0 then
		return out
	end
	local cap = Config.AltarMaxBonusCap or 0.25
	for _, al in ipairs(Altars.list) do
		if al.ownerAlly == allyId and out[al.stat] ~= nil then
			out[al.stat] = math.min(cap, out[al.stat] + al.bonus)
		end
	end
	return out
end

-- Глобальный суточный ключ полной награды на пару (алтарь, альянс)
function Altars.dailyRewardKey(altarId, allyId, nowSec)
	local day = math.floor((nowSec or os.time()) / (Config.AltarDailySec or 86400))
	return "altar:" .. tostring(altarId) .. ":" .. tostring(allyId) .. ":" .. tostring(day)
end

-- Шаг захвата алтарей. presentAlliesByAltar[id] = { [allyId] = totalTroops }
function Altars.tick(dt, territory, presentAlliesByAltar, social, nowSec)
	local needTime = Config.AltarCaptureTime or 180
	local touchR = Config.AltarTouchRadius or 68
	local events = {}
	for _, al in ipairs(Altars.list) do
		local present = presentAlliesByAltar and presentAlliesByAltar[al.id] or nil
		-- Охрана ещё жива — захват не идёт
		if al.guard > 0 then
			al.contested = false
			al.captureAlly = 0
			al.progress = 0
		elseif present then
			-- Собираем все альянсы с войсками на точке, чья территория касается алтаря
			local eligible = {}
			local allPresent = {}
			for aid, n in pairs(present) do
				if aid ~= 0 and n > 0 then
					allPresent[#allPresent + 1] = aid
					if territory.covers(aid, al.x, al.z, touchR) then
						eligible[#eligible + 1] = aid
					end
				end
			end
			if #allPresent > 1 then
				-- Спор: вражеские альянсы одновременно на точке — прогресс остановлен
				al.contested = true
			elseif #eligible == 1 then
				al.contested = false
				local aid = eligible[1]
				if al.ownerAlly == aid then
					-- уже владеет этот альянс
					al.captureAlly = aid
					al.progress = needTime
				else
					if al.captureAlly ~= aid then
						al.captureAlly = aid
						al.progress = 0
					end
					al.progress = math.min(needTime, al.progress + dt)
					if al.progress >= needTime then
						local prevOwner = al.ownerAlly
						al.ownerAlly = aid
						al.captureAlly = aid
						local rewardKey = Altars.dailyRewardKey(al.id, aid, nowSec)
						local paidFull = false
						if not Altars.dailyPaid[rewardKey] and social and social.payMembers then
							Altars.dailyPaid[rewardKey] = true
							local okPay, stPay = social.payMembers(aid, Config.AltarReward, rewardKey)
							paidFull = okPay == true or stPay == "already_paid"
						end
						events[#events + 1] = {
							kind = "captured",
							altarId = al.id,
							name = al.name,
							from = prevOwner,
							to = aid,
							rewardKey = rewardKey,
							paidFull = paidFull,
						}
					end
				end
			else
				-- Нет подходящих альянсов (например, одиночка без альянса или нет касания территории)
				al.contested = false
				al.progress = math.max(0, al.progress - dt * 0.5)
				if al.progress <= 0 then
					al.captureAlly = 0
				end
			end
		end
	end
	return events
end

function Altars.snapshot()
	local needTime = Config.AltarCaptureTime or 180
	local out = {}
	for _, al in ipairs(Altars.list) do
		out[#out + 1] = {
			id = al.id,
			name = al.name,
			dir = al.dir,
			stat = al.stat,
			bonus = al.bonus,
			color = al.color,
			desc = al.desc,
			x = al.x,
			z = al.z,
			ownerAlly = al.ownerAlly,
			captureAlly = al.captureAlly,
			progress = math.floor(al.progress + 0.5),
			needTime = needTime,
			contested = al.contested,
			guard = math.floor(al.guard + 0.5),
			guardMax = al.guardMax,
		}
	end
	return out
end

return Altars
