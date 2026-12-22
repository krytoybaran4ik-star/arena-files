--[[
	Blockdoms 6.5.1 — 4 стратегических алтаря по сторонам света (ServerScriptService/Server/Altars).
	• Алтарь изобилия (N): +15% сбор ресурсов
	• Алтарь войны (E): +10% атака войск альянса
	• Алтарь защиты (S): +10% защита войск альянса
	• Алтарь процветания (W): +12% производство ресурсов городами
	Условия захвата:
	  1) сначала уничтожить реальный отряд нейтральной охраны (через Match/Battle.step);
	  2) физический контакт с активной территорией альянса;
	  3) минимум Config.AltarMinMembers разных игроков альянса;
	  4) непрерывный неспорный контроль Config.AltarCaptureTime (180 с).
	Дипломатические союзники не блокируют друг друга. При отсутствии захватчиков прогресс убывает.
	Награда выдаётся всем участникам через Social.payMembers (с суточным лимитом на пару алтарь+альянс).
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))
local Battle = require(Shared:WaitForChild("Battle"))

local Altars = {
	list = {}, -- массив из 4 алтарей
	dailyPaid = {}, -- локальная страховка "altar:<id>:<aid>:<day>" = true
}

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

local function makeGuardTroops(total)
	local mix = Config.AltarGuardMix or { inf = 0.45, arc = 0.25, cav = 0.20, siege = 0.10 }
	local t = {
		inf = math.floor(total * (mix.inf or 0.45)),
		arc = math.floor(total * (mix.arc or 0.25)),
		cav = math.floor(total * (mix.cav or 0.20)),
		siege = math.floor(total * (mix.siege or 0.10)),
	}
	local sum = t.inf + t.arc + t.cav + t.siege
	if sum < total then
		t.inf = t.inf + (total - sum)
	end
	return t
end

function Altars.syncGuard(al)
	if not al then return 0 end
	if al.troops then
		local n = Battle.count(al.troops)
		al.guard = n <= 0.5 and 0 or math.floor(n + 0.5)
	end
	return al.guard
end

function Altars.init(map)
	Altars.list = {}
	Altars.dailyPaid = {}
	local half = map.n * map.tile / 2
	local r = half * 0.56
	local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
	local guardBase = math.floor(Config.AltarGuardTroops or 1400)
	local guardLv = Config.AltarGuardLv or 6
	for idx, def in ipairs(Config.Altars or {}) do
		local tx, tz
		if map.profile == "tarveld30" and map.provinces then
			-- На карте Tarveld30 размещаем 4 алтаря в безопасных внутренних зонах срединных провинций (10..13)
			local prov = map.provincesById and map.provincesById[9 + idx]
			local ang = prov and math.rad(prov.angle) or (idx - 1) * math.pi * 0.5
			local ar = (map.layout and map.layout.R1 and map.layout.R2)
				and ((map.layout.R1 + map.layout.R2) * 0.52) or (half * 0.39)
			tx, tz = cx + math.cos(ang) * ar, cz + math.sin(ang) * ar
		else
			local dx, dz = dirVec(def.dir)
			tx, tz = cx + dx * r, cz + dz * r
		end
		local x, z = snapPassable(map, tx, tz)
		local troops = makeGuardTroops(guardBase)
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
			state = "guard", -- guard | free | capturing | contested | owned
			distinct = 0,
			guard = guardBase,
			guardMax = guardBase,
			troops = troops,
			wall = 0,
			tower = 0,
			lv = guardLv,
			mulAtk = 1 + 0.03 * guardLv,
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

local function countKeys(t)
	if type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

-- Есть ли среди присутствующих альянсов пара НЕ союзников (вражда / нейтралитет)
local function hasHostilePair(allies, areAllied)
	for i = 1, #allies do
		for j = i + 1, #allies do
			local a, b = allies[i], allies[j]
			if not (areAllied and areAllied(a, b)) then
				return true
			end
		end
	end
	return false
end

-- Шаг захвата алтарей.
-- presentAlliesByAltar[id] = { [allyId] = totalTroops }
-- presentUidsByAltar[id]   = { [allyId] = { [uid] = true } } (опционально — для проверки мин. числа участников)
-- areAllied(a, b)          = true, если два альянса дипломатически союзны
function Altars.tick(dt, territory, presentAlliesByAltar, social, nowSec, presentUidsByAltar, areAllied)
	local needTime = Config.AltarCaptureTime or 180
	local decay = Config.AltarCaptureDecay or 0.5
	local minMembers = Config.AltarMinMembers or 2
	local touchR = Config.AltarTouchRadius or 68
	local events = {}
	for _, al in ipairs(Altars.list) do
		Altars.syncGuard(al)
		-- 1. Пока охрана жива — захват невозможен
		if al.guard > 0 then
			al.state = "guard"
			al.contested = false
			al.captureAlly = 0
			al.progress = 0
			al.distinct = 0
		else
			local present = presentAlliesByAltar and presentAlliesByAltar[al.id] or nil
			local uidsMap = presentUidsByAltar and presentUidsByAltar[al.id] or nil
			local allPresent = {}
			local eligible = {}
			local distinctByAlly = {}
			if present then
				for aid, n in pairs(present) do
					if aid ~= 0 and n > 0 then
						allPresent[#allPresent + 1] = aid
						local dCount = uidsMap and countKeys(uidsMap[aid]) or minMembers
						distinctByAlly[aid] = dCount
						if territory.covers(aid, al.x, al.z, touchR) and dCount >= minMembers then
							eligible[#eligible + 1] = aid
						end
					end
				end
			end
			table.sort(allPresent)
			table.sort(eligible)

			if #allPresent > 1 and hasHostilePair(allPresent, areAllied) then
				-- Спор: враждебные/несоюзные альянсы одновременно на точке — прогресс остановлен
				al.contested = true
				al.state = "contested"
			elseif #eligible >= 1 then
				-- Если на точке только союзные альянсы — не блокируют друг друга;
				-- захват продолжает текущий captureAlly (если он среди eligible) или первый eligible.
				al.contested = false
				local aid = eligible[1]
				if al.captureAlly ~= 0 then
					for _, e in ipairs(eligible) do
						if e == al.captureAlly then
							aid = e
							break
						end
					end
				end
				al.distinct = distinctByAlly[aid] or 0
				if al.ownerAlly == aid then
					al.captureAlly = aid
					al.progress = needTime
					al.state = "owned"
				else
					if al.captureAlly ~= aid then
						al.captureAlly = aid
						al.progress = 0
					end
					al.progress = math.min(needTime, al.progress + dt)
					al.state = "capturing"
					if al.progress >= needTime then
						local prevOwner = al.ownerAlly
						al.ownerAlly = aid
						al.captureAlly = aid
						al.state = "owned"
						local rewardKey = Altars.dailyRewardKey(al.id, aid, nowSec)
						local paidFull = false
						if not Altars.dailyPaid[rewardKey] and social and social.payMembers then
							local okPay, stPay = social.payMembers(aid, Config.AltarReward, rewardKey)
							paidFull = okPay == true or stPay == "already_paid"
							if paidFull then
								Altars.dailyPaid[rewardKey] = true
							end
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
				-- Никого нет (или одиночка без альянса / мало участников / нет касания территории):
				-- прогресс непрерывно убывает!
				al.contested = false
				al.distinct = 0
				al.progress = math.max(0, al.progress - dt * decay)
				if al.progress <= 0 then
					al.captureAlly = 0
				end
				al.state = (al.ownerAlly ~= 0) and "owned" or ((al.progress > 0) and "capturing" or "free")
			end
		end
	end
	return events
end

function Altars.snapshot()
	local needTime = Config.AltarCaptureTime or 180
	local out = {}
	for _, al in ipairs(Altars.list) do
		Altars.syncGuard(al)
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
			state = al.state,
			distinct = al.distinct or 0,
			guard = al.guard,
			guardMax = al.guardMax,
		}
	end
	return out
end

return Altars
