--[[
	Blockdoms — территории и региональные крепости (ServerScriptService/Server/Territory).

	• Карта делится на 3×3 = 9 регионов (Config.RegionGrid).
	• В регионах стоят региональные крепости (усиленные лагеря с флагом post). Крепость всегда ставится
	  на проходимую землю с запасом в одну клетку (MapData.snapPassable) и не ближе POST_MIN_CITY к городам.
	• Разрушенная крепость переходит к захватившему игроку и его альянсу; регион сохраняет владельца до
	  нового захвата. Крепость возрождается в том же регионе через Config.PostRespawn секунд.
	• Владелец региона получает бонус производства: +REGION_BONUS за регион, не больше MAX_BONUS.
	• Журнал захватов (log) хранит последние смены владельцев.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local MapData = require(Shared:WaitForChild("MapData"))

local Territory = {
	grid = Config.RegionGrid or 3,
	regions = {}, -- id -> { id, i, j, cx, cz, owner, ally }
	posts = {}, -- живые крепости: { id (id лагеря), region, lv, x, z }
	respawnAt = {}, -- регион -> игровое время возрождения крепости
	log = {}, -- журнал смен владельца
}
Territory.REGION_BONUS = 0.04
Territory.MAX_BONUS = 0.2
Territory.POST_MIN_CITY = 70
Territory.POST_MIN_POST = 40
Territory.LOG_MAX = 50

function Territory.init(map, random)
	Territory.regions = {}
	Territory.posts = {}
	Territory.respawnAt = {}
	Territory.log = {}
	local n = map.n
	local step = n / Territory.grid
	for r = 1, Territory.grid do
		for c = 1, Territory.grid do
			local id = (r - 1) * Territory.grid + c
			local i = math.floor((c - 0.5) * step + 0.5)
			local j = math.floor((r - 0.5) * step + 0.5)
			local cx, cz = MapData.cellToWorld(map, i, j)
			Territory.regions[id] = { id = id, i = i, j = j, cx = cx, cz = cz, owner = 0, ally = 0 }
		end
	end
	local _ = random
	return Territory.regions
end

-- Регион по точке мира
function Territory.regionAt(map, x, z)
	local n = map.n
	local step = n / Territory.grid
	local i, j = MapData.worldToCell(map, x, z)
	local c = Util.clamp(math.ceil(i / step), 1, Territory.grid)
	local r = Util.clamp(math.ceil(j / step), 1, Territory.grid)
	return (r - 1) * Territory.grid + c
end

function Territory.region(id)
	return Territory.regions[id]
end

function Territory.alivePosts()
	return Territory.posts
end

local function hasPost(regionId)
	for _, p in ipairs(Territory.posts) do
		if p.region == regionId then
			return true
		end
	end
	return false
end

-- Случайный регион без живой крепости
function Territory.freeRegion(random)
	local free = {}
	for id = 1, Territory.grid * Territory.grid do
		local r = Territory.regions[id]
		if r and not hasPost(id) then
			table.insert(free, r)
		end
	end
	if #free == 0 then
		return nil
	end
	return free[random:NextInteger(1, #free)]
end

-- Можно ли поставить крепость в точке: далеко от городов и от других крепостей
local function spotOk(x, z, avoid)
	for _, pl in ipairs(avoid or {}) do
		if math.sqrt((pl.x - x) ^ 2 + (pl.z - z) ^ 2) < Territory.POST_MIN_CITY then
			return false
		end
	end
	for _, p in ipairs(Territory.posts) do
		if math.sqrt((p.x - x) ^ 2 + (p.z - z) ^ 2) < Territory.POST_MIN_POST then
			return false
		end
	end
	return true
end

-- Запасной поиск: перебираем клетки региона и берём первую подходящую проходимую
local function scanRegion(map, reg, avoid)
	local half = (map.n / Territory.grid) / 2
	for dj = -half, half do
		for di = -half, half do
			local x, z = MapData.cellToWorld(map, math.floor(reg.i + di), math.floor(reg.j + dj))
			local sx, sz = MapData.snapPassable(map, x, z, 1)
			if sx and spotOk(sx, sz, avoid) then
				return { x = sx, z = sz }
			end
		end
	end
	return nil
end

--[[
	Создаёт запись крепости в регионе (regionId или случайном свободном) и возвращает её.
	Координаты всегда на проходимой земле с запасом в клетку. Возвращает nil, если места нет.
	Вызывающий код присваивает post.id (id лагеря) сразу после создания.
]]
function Territory.spawnPost(map, random, level, regionId, avoid)
	local reg = (regionId and Territory.regions[regionId]) or Territory.freeRegion(random)
	if not reg then
		return nil
	end
	local span = map.n * map.tile / Territory.grid
	local spot = nil
	for _ = 1, 300 do
		local a = random:NextNumber() * math.pi * 2
		local r = span * (0.12 + 0.28 * random:NextNumber())
		local sx, sz = MapData.snapPassable(map, reg.cx + math.cos(a) * r, reg.cz + math.sin(a) * r, 1)
		if sx and spotOk(sx, sz, avoid) then
			spot = { x = sx, z = sz }
			break
		end
	end
	if not spot then
		spot = scanRegion(map, reg, avoid)
	end
	if not spot then
		return nil
	end
	local post = { id = 0, region = reg.id, lv = level, x = spot.x, z = spot.z }
	table.insert(Territory.posts, post)
	return post
end

-- Убрать живую крепость по id лагеря
function Territory.removePost(id)
	for i, p in ipairs(Territory.posts) do
		if p.id == id then
			table.remove(Territory.posts, i)
			return true
		end
	end
	return false
end

function Territory.postIn(regionId)
	for _, p in ipairs(Territory.posts) do
		if p.region == regionId then
			return p
		end
	end
	return nil
end

--[[
	Смена владельца региона. Возвращает { id, prev, prevAlly, changed }.
	Владелец и альянс меняются вместе; смена фиксируется в журнале.
]]
function Territory.capture(regionId, uid, allyId)
	local reg = Territory.regions[regionId]
	if not reg then
		return nil
	end
	local prev, prevAlly = reg.owner, reg.ally
	reg.owner = uid or 0
	reg.ally = allyId or 0
	local changed = prev ~= reg.owner or prevAlly ~= reg.ally
	table.insert(Territory.log, { region = regionId, from = prev, to = reg.owner, ally = reg.ally, prevAlly = prevAlly })
	while #Territory.log > Territory.LOG_MAX do
		table.remove(Territory.log, 1)
	end
	return { id = regionId, prev = prev, prevAlly = prevAlly, region = reg, changed = changed }
end

function Territory.ofPlayer(uid)
	local n = 0
	for _, r in pairs(Territory.regions) do
		if r.owner == uid then
			n = n + 1
		end
	end
	return n
end

function Territory.ofAlliance(allyId)
	if not allyId or allyId == 0 then
		return 0
	end
	local n = 0
	for _, r in pairs(Territory.regions) do
		if r.ally == allyId then
			n = n + 1
		end
	end
	return n
end

--[[
	Бонус производства игрока.
	• Свои регионы: owner == uid.
	• Регионы альянса: ally == allyId (бонус получают ВСЕ участники альянса, контролирующего регион).
	Каждый регион засчитывается один раз, даже если он одновременно свой и альянсовый.
	Итог ограничен MAX_BONUS. Потеря региона снимает бонус сразу: бонус считается заново каждый шаг.
]]
function Territory.bonusFor(uid, allyId)
	allyId = allyId or 0
	local own, ally, total = 0, 0, 0
	for _, r in pairs(Territory.regions) do
		local mine = r.owner == uid and uid ~= 0
		local ours = allyId ~= 0 and r.ally == allyId
		if mine or ours then
			total = total + 1
			if mine then
				own = own + 1
			else
				ally = ally + 1
			end
		end
	end
	local bonus = math.min(Territory.MAX_BONUS, total * Territory.REGION_BONUS)
	return { mult = 1 + bonus, regions = total, own = own, ally = ally, capped = total * Territory.REGION_BONUS > Territory.MAX_BONUS }
end

-- Сколько регионов захватил игрок за всё время на этом сервере (по журналу)
function Territory.capturesBy(uid)
	local n = 0
	for _, e in ipairs(Territory.log) do
		if e.to == uid and e.from ~= uid then
			n = n + 1
		end
	end
	return n
end

-- Список регионов для снимка клиенту
function Territory.list()
	local out = {}
	for _, r in pairs(Territory.regions) do
		out[#out + 1] = { id = r.id, cx = r.cx, cz = r.cz, owner = r.owner, ally = r.ally }
	end
	table.sort(out, function(a, b)
		return a.id < b.id
	end)
	return out
end

return Territory
