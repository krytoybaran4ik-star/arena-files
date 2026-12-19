--[[
	Blockdoms 6.5.0 — открытые полевые сражения между армиями (ServerScriptService/Server/FieldBattles).
	• Пространственное разбиение (grid cell = Config.FieldGridCell = 40 студов) вместо O(N²).
	• Радиус обнаружения столкновения: Config.FieldDetectRadius = 20 студов.
	• Многопользовательские стороны (A и B), подкрепления союзников, отступление с иммунитетом (12 с).
	• Использует существующий Battle.step с wall = 0, tower = 0 — города не получают урон.
	• Гарантирует, что один марш не может участвовать в двух боях одновременно.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Battle = require(Shared:WaitForChild("Battle"))

local FieldBattles = {
	list = {}, -- [battleId] = { id, x, z, sideA = {}, sideB = {}, allyA, allyB, ownerA, ownerB, age, log = {} }
	nextId = 1,
}

local function dist(ax, az, bx, bz)
	local dx, dz = ax - bx, az - bz
	return math.sqrt(dx * dx + dz * dz)
end

local function newId()
	local id = FieldBattles.nextId
	FieldBattles.nextId = id + 1
	return id
end

local function nearAnyCity(x, z, plots, safeR)
	local r2 = safeR * safeR
	for _, pl in ipairs(plots or {}) do
		local dx, dz = x - pl.x, z - pl.z
		if dx * dx + dz * dz < r2 then
			return true
		end
	end
	return false
end

local function keyOf(x, z, cell)
	return math.floor(x / cell) .. ":" .. math.floor(z / cell)
end

-- Пространственный поиск пар вражеских маршей для автоматического столкновения
function FieldBattles.detectPairs(marches, plots, canFight, nowT)
	local cell = Config.FieldGridCell or 40
	local detectR = Config.FieldDetectRadius or 20
	local safeR = Config.FieldCitySafeRadius or 56
	local grid = {}
	for _, m in ipairs(marches) do
		if m.st == "out" and not m.fieldBattleId and (m.retreatImmuneUntil or 0) <= nowT then
			if not nearAnyCity(m.x, m.z, plots, safeR) then
				local k = keyOf(m.x, m.z, cell)
				local bucket = grid[k]
				if not bucket then
					bucket = {}
					grid[k] = bucket
				end
				bucket[#bucket + 1] = m
			end
		end
	end

	local pairsOut = {}
	local paired = {}
	for _, m in ipairs(marches) do
		if m.st == "out" and not m.fieldBattleId and not paired[m.id] and (m.retreatImmuneUntil or 0) <= nowT then
			local ci, cj = math.floor(m.x / cell), math.floor(m.z / cell)
			local found = nil
			for dj = -1, 1 do
				for di = -1, 1 do
					local bucket = grid[(ci + di) .. ":" .. (cj + dj)]
					if bucket then
						for _, other in ipairs(bucket) do
							if other.id ~= m.id and not paired[other.id] and other.uid ~= m.uid then
								if dist(m.x, m.z, other.x, other.z) <= detectR then
									if canFight(m, other) then
										found = other
										break
									end
								end
							end
						end
					end
					if found then break end
				end
				if found then break end
			end
			if found then
				paired[m.id] = true
				paired[found.id] = true
				pairsOut[#pairsOut + 1] = { m, found }
			end
		end
	end
	return pairsOut
end

-- Создаёт новое полевое сражение между маршами m1 (сторона A) и m2 (сторона B)
function FieldBattles.start(m1, m2, ally1, ally2)
	if not m1 or not m2 or m1.id == m2.id then
		return nil, "Некорректные марши"
	end
	if m1.fieldBattleId or m2.fieldBattleId then
		return nil, "Одна из армий уже в бою"
	end
	local id = newId()
	local fb = {
		id = id,
		x = (m1.x + m2.x) / 2,
		z = (m1.z + m2.z) / 2,
		sideA = { m1 },
		sideB = { m2 },
		allyA = ally1 or 0,
		allyB = ally2 or 0,
		ownerA = m1.uid,
		ownerB = m2.uid,
		age = 0,
	}
	m1.fieldBattleId = id
	m2.fieldBattleId = id
	m1.st = "fight"
	m2.st = "fight"
	FieldBattles.list[id] = fb
	return fb, nil
end

-- Подкрепление существующего боя (строго проверяет принадлежность к одной из двух сторон; чужие третьи стороны отклоняются)
function FieldBattles.reinforce(battleId, m, allyId)
	local fb = FieldBattles.list[battleId]
	if not fb then
		return false, "Сражение уже завершено"
	end
	if m.fieldBattleId then
		return false, "Эта армия уже участвует в другом бою"
	end
	local joinA = (m.uid == fb.ownerA) or (fb.allyA ~= 0 and allyId == fb.allyA)
	local joinB = (m.uid == fb.ownerB) or (fb.allyB ~= 0 and allyId == fb.allyB)
	if joinA and not joinB then
		fb.sideA[#fb.sideA + 1] = m
		m.fieldBattleId = battleId
		m.st = "fight"
		return true, "A"
	elseif joinB and not joinA then
		fb.sideB[#fb.sideB + 1] = m
		m.fieldBattleId = battleId
		m.st = "fight"
		return true, "B"
	end
	return false, "Нельзя присоединиться к чужому сражению"
end

-- Отступление одного марша с иммунитетом от авто-столкновений
function FieldBattles.retreat(m, nowT)
	if not m then
		return false
	end
	local bid = m.fieldBattleId
	if bid and FieldBattles.list[bid] then
		local fb = FieldBattles.list[bid]
		for i = #fb.sideA, 1, -1 do
			if fb.sideA[i].id == m.id then table.remove(fb.sideA, i) end
		end
		for i = #fb.sideB, 1, -1 do
			if fb.sideB[i].id == m.id then table.remove(fb.sideB, i) end
		end
	end
	m.fieldBattleId = nil
	m.st = "back"
	m.fieldNeedHome = true
	m.retreatImmuneUntil = (nowT or 0) + (Config.FieldRetreatImmunity or 12)
	return true
end

local function pruneDead(side)
	local dead = {}
	for i = #side, 1, -1 do
		local m = side[i]
		if Battle.count(m.troops) <= 0 or m.st == "back" or not m.online then
			if m.fieldBattleId then
				m.fieldBattleId = nil
				if Battle.count(m.troops) > 0 then
					m.st = "back"
					m.fieldNeedHome = true
				else
					m.st = "back"
					m.fieldDead = true
				end
			end
			dead[#dead + 1] = m
			table.remove(side, i)
		end
	end
	return dead
end

-- Один шаг всех полевых боёв (wall = 0, tower = 0 — города не задеваются)
function FieldBattles.tick(dt, onOutcome)
	local finished = {}
	for id, fb in pairs(FieldBattles.list) do
		fb.age = fb.age + dt
		-- если у обеих сторон ещё есть живые армии — считаем шаг боя через существующий Battle.step
		if #fb.sideA > 0 and #fb.sideB > 0 then
			local rep = Battle.step(fb.sideA, fb.sideB, dt, { wall = 0, tower = 0 })
			local xpPer = Config.FieldXpPerKill or 0.5
			local killsOnB, killsOnA = 0, 0
			for _, k in pairs(rep.killsB or {}) do killsOnB = killsOnB + k end
			for _, k in pairs(rep.killsA or {}) do killsOnA = killsOnA + k end
			if #fb.sideA > 0 and killsOnB > 0 then
				local share = killsOnB * xpPer / #fb.sideA
				for _, m in ipairs(fb.sideA) do m.gainXp = (m.gainXp or 0) + share end
			end
			if #fb.sideB > 0 and killsOnA > 0 then
				local share = killsOnA * xpPer / #fb.sideB
				for _, m in ipairs(fb.sideB) do m.gainXp = (m.gainXp or 0) + share end
			end
		end
		pruneDead(fb.sideA)
		pruneDead(fb.sideB)
		if #fb.sideA == 0 or #fb.sideB == 0 then
			local winner = (#fb.sideA > 0) and "A" or ((#fb.sideB > 0) and "B" or "draw")
			for _, m in ipairs(fb.sideA) do
				m.fieldBattleId = nil
				m.st = "back"
				m.fieldNeedHome = true
			end
			for _, m in ipairs(fb.sideB) do
				m.fieldBattleId = nil
				m.st = "back"
				m.fieldNeedHome = true
			end
			finished[#finished + 1] = { id = id, winner = winner, fb = fb }
			if onOutcome then
				onOutcome(fb, winner)
			end
			FieldBattles.list[id] = nil
		end
	end
	return finished
end

function FieldBattles.snapshot()
	local out = {}
	for _, fb in pairs(FieldBattles.list) do
		local nA, nB = 0, 0
		for _, m in ipairs(fb.sideA) do nA = nA + math.floor(Battle.count(m.troops) + 0.5) end
		for _, m in ipairs(fb.sideB) do nB = nB + math.floor(Battle.count(m.troops) + 0.5) end
		out[#out + 1] = {
			id = fb.id,
			x = fb.x,
			z = fb.z,
			allyA = fb.allyA,
			allyB = fb.allyB,
			armiesA = #fb.sideA,
			armiesB = #fb.sideB,
			troopsA = nA,
			troopsB = nB,
			age = math.floor(fb.age + 0.5),
		}
	end
	return out
end

return FieldBattles
