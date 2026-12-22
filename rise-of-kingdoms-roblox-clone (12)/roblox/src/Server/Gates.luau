--[[
	Blockdoms 6.6.0 — стратегические проходы Tarveld30 (ServerScriptService/Server/Gates).
	• 30 проходов (10 уровня 1, 15 уровня 2, 5 уровня 3), соединяющих 16 провинций.
	• Каждый проход имеет реальную нейтральную охрану (Battle.step), блокирует проход
	  через горный хребет (MapData.passable / MapData.path), захватывается альянсом и
	  открывается только для альянса-владельца и его дипломатических союзников.
	• Серверная проверка маршрутов, захвата, прав доступа и наград (через Social.payMembers).
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Battle = require(Shared:WaitForChild("Battle"))

local Gates = {
	list = {},
	byId = {},
	rewarded = {}, -- "gate:<id>:<aid>" = true (страховка от дубля)
	map = nil,
}

local function makeGuardTroops(total)
	local mix = Config.GateGuardMix or { inf = 0.45, arc = 0.25, cav = 0.20, siege = 0.10 }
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

function Gates.init(map)
	Gates.list = {}
	Gates.byId = {}
	Gates.rewarded = {}
	Gates.map = map
	if not map or not map.gates then
		return
	end
	local troopsByTier = Config.GateGuardTroops or { [1] = 600, [2] = 1100, [3] = 1900 }
	local lvByTier = Config.GateGuardLv or { [1] = 4, [2] = 6, [3] = 8 }
	for _, gm in ipairs(map.gates) do
		local tier = gm.tier or 1
		local guardMax = math.floor(troopsByTier[tier] or 600)
		local lv = lvByTier[tier] or 4
		local g = {
			id = gm.id,
			kind = gm.kind,
			tier = tier,
			a = gm.a,
			b = gm.b,
			x = gm.x,
			z = gm.z,
			nx = gm.nx or 1,
			nz = gm.nz or 0,
			angle = gm.angle or 0,
			ownerAlly = 0,
			state = "guard", -- guard | owned
			guard = guardMax,
			guardMax = guardMax,
			troops = makeGuardTroops(guardMax),
			wall = 0,
			tower = 0,
			lv = lv,
			mulAtk = 1 + 0.03 * lv,
			cells = gm.cells or {},
		}
		gm.open = false
		gm.ownerAlly = 0
		Gates.list[#Gates.list + 1] = g
		Gates.byId[g.id] = g
	end
end

function Gates.find(id)
	return Gates.byId[id]
end

function Gates.syncGuard(g)
	if not g then return 0 end
	if g.troops then
		local n = Battle.count(g.troops)
		g.guard = n <= 0.5 and 0 or math.floor(n + 0.5)
	end
	return g.guard
end

-- Серверная проверка, может ли армия альянса allyId пройти через проход gateId.
-- Закрытый или вражеский проход всегда возвращает false.
function Gates.canPass(gateId, allyId, isAllied)
	local g = Gates.byId[gateId]
	if not g then
		return false
	end
	if g.ownerAlly == 0 then
		return false
	end
	if not allyId or allyId == 0 then
		return false
	end
	if allyId == g.ownerAlly then
		return true
	end
	if Config.GateOpenToAllies ~= false and isAllied and isAllied(allyId, g.ownerAlly) then
		return true
	end
	return false
end

-- Контекст проходимости для MapData.path(map, x1, z1, x2, z2, ctx).
-- При необходимости разрешает подойти к целевому проходу (targetGateId), чтобы атаковать его охрану.
function Gates.pathCtx(allyId, isAllied, targetGateId)
	return {
		canPassGate = function(gid)
			if targetGateId ~= nil and gid == targetGateId then
				return true
			end
			return Gates.canPass(gid, allyId, isAllied)
		end,
	}
end

function Gates.syncMap(map)
	map = map or Gates.map
	if not map or not map.gatesById then return end
	for _, g in ipairs(Gates.list) do
		local gm = map.gatesById[g.id]
		if gm then
			gm.ownerAlly = g.ownerAlly
			gm.open = (g.ownerAlly ~= 0)
		end
	end
end

-- Захват прохода альянсом после уничтожения нейтральной охраны.
function Gates.capture(gateId, allyId, socialRef)
	local g = Gates.byId[gateId]
	if not g then
		return false, "Проход не найден"
	end
	if not allyId or allyId == 0 then
		return false, "Для захвата прохода нужен альянс"
	end
	Gates.syncGuard(g)
	if g.guard > 0 then
		return false, "Сначала разбейте охрану прохода"
	end
	g.ownerAlly = allyId
	g.state = "owned"
	Gates.syncMap()

	local rwKey = "gate:" .. tostring(g.id) .. ":" .. tostring(allyId)
	if not Gates.rewarded[rwKey] and socialRef and socialRef.payMembers then
		local base = Config.GateReward or { score = 450, gold = 500, food = 800, wood = 800, stone = 600 }
		local mul = g.tier == 3 and 1.8 or (g.tier == 2 and 1.3 or 1.0)
		local rw = {
			score = math.floor((base.score or 450) * mul),
			gold = math.floor((base.gold or 500) * mul),
			food = math.floor((base.food or 800) * mul),
			wood = math.floor((base.wood or 800) * mul),
			stone = math.floor((base.stone or 600) * mul),
		}
		local okPay = socialRef.payMembers(allyId, rw, rwKey)
		if okPay then
			Gates.rewarded[rwKey] = true
		end
	end
	return true, g
end

function Gates.snapshot()
	local out = {}
	for _, g in ipairs(Gates.list) do
		out[#out + 1] = {
			id = g.id,
			kind = g.kind,
			tier = g.tier,
			a = g.a,
			b = g.b,
			x = math.floor(g.x + 0.5),
			z = math.floor(g.z + 0.5),
			angle = g.angle,
			ownerAlly = g.ownerAlly,
			guard = g.guard,
			guardMax = g.guardMax,
			state = g.state,
		}
	end
	return out
end

return Gates
