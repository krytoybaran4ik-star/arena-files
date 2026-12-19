--[[
	Blockdoms — расчёт боя (ReplicatedStorage/Shared/Battle). Чистая математика.

	Участник боя — таблица:
	  troops   — войска { inf, arc, cav, siege } (меняются на месте: это и есть потери)
	  mulAtk   — множитель урона (командир, академия, альянс, навык)
	  mulTaken — множитель получаемого урона (навык защиты)
	  wallMul  — множитель урона по стенам (навык осадного залпа)

	Один шаг боя (Battle.step) считает урон обеих сторон за dt секунд одновременно.
	Урон учитывает таблицу контрпик: пехота сильна против кавалерии, лучники — против пехоты и т.д.
]]
local Battle = {}
local Config = require(script.Parent.Config)

local TYPES = Config.TroopOrder
local TROOPS = Config.Troops
local COUNTER = Config.Counter

function Battle.zero()
	return { inf = 0, arc = 0, cav = 0, siege = 0 }
end

function Battle.count(t)
	local n = 0
	for _, k in ipairs(TYPES) do
		n = n + (t[k] or 0)
	end
	return n
end

-- Суммарное здоровье отряда
function Battle.hp(t)
	local h = 0
	for _, k in ipairs(TYPES) do
		h = h + (t[k] or 0) * TROOPS[k].hp
	end
	return h
end

function Battle.comp(list)
	local c = Battle.zero()
	for _, p in ipairs(list) do
		for _, k in ipairs(TYPES) do
			c[k] = c[k] + (p.troops[k] or 0)
		end
	end
	return c
end

-- Урон участника p по составу enemy за секунду: обычный (melee), осадный и по стенам
local function rawOut(p, enemy, enemyN, mul)
	local melee, siege, siegeWall = 0, 0, 0
	if enemyN <= 0 then
		return 0, 0, 0
	end
	for _, k in ipairs(TYPES) do
		local c = p.troops[k] or 0
		if c > 0 then
			local avg = 0
			for _, d in ipairs(TYPES) do
				avg = avg + (enemy[d] or 0) * COUNTER[k][d]
			end
			avg = avg / enemyN
			local v = c * TROOPS[k].atk * mul * avg
			if k == "siege" then
				siege = siege + v
				siegeWall = siegeWall + c * TROOPS[k].atk * mul * Config.SiegeWall * (p.wallMul or 1)
			else
				melee = melee + v
			end
		end
	end
	return melee, siege, siegeWall
end

-- Наносит hp-урон отряду: доля каждого типа уменьшается пропорционально
local function applyHp(troops, dmg)
	if dmg <= 0 then
		return
	end
	local hp = Battle.hp(troops)
	if hp <= 0 then
		return
	end
	local f = math.min(1, dmg / hp)
	for _, k in ipairs(TYPES) do
		troops[k] = (troops[k] or 0) * (1 - f)
	end
end

-- Распределяет входящий урон между участниками стороны пропорционально их здоровью
local function distribute(list, total)
	if total <= 0 then
		return
	end
	local weights, all = {}, 0
	for i, p in ipairs(list) do
		local w = Battle.hp(p.troops) * (p.mulTaken or 1)
		weights[i] = w
		all = all + w
	end
	if all <= 0 then
		return
	end
	for i, p in ipairs(list) do
		if weights[i] > 0 then
			applyHp(p.troops, total * weights[i] / all)
		end
	end
end

local function counts(list)
	local out = {}
	for i, p in ipairs(list) do
		out[i] = Battle.count(p.troops)
	end
	return out
end

--[[
	Шаг боя длиной dt секунд.
	A, B — массивы участников. o: wall (прочность стены защиты), tower (урон башен по атакующим, в сек),
	defMul (общий множитель защиты).
	Возвращает отчёт: wall (новая прочность стены), dealtA/dealtB (урон по участникам),
	killsA/killsB (потери по участникам), wallDmg.
]]
function Battle.step(A, B, dt, o)
	local K = Config.BattleK
	o = o or {}
	local wall0 = o.wall or 0
	local r = { wall = wall0, wallDmg = 0, dealtA = {}, dealtB = {}, killsA = {}, killsB = {} }
	local cA, cB = Battle.comp(A), Battle.comp(B)
	local nA, nB = Battle.count(cA), Battle.count(cB)
	if nA <= 0 then
		return r
	end
	if nB <= 0 then
		-- защитников нет, но стена ещё стоит: атакующие бьют только по ней
		local beforeA = counts(A)
		if (o.tower or 0) > 0 then
			-- башни продолжают обстреливать атакующих, пока стоит стена
			distribute(A, (o.tower or 0) * K * dt)
		end
		if wall0 > 0 then
			local wd = 0
			for i, p in ipairs(A) do
				local base = 0
				for _, k in ipairs(TYPES) do
					local c = p.troops[k] or 0
					if c > 0 then
						local mul = k == "siege" and Config.SiegeWall * (p.wallMul or 1) or 1
						base = base + c * TROOPS[k].atk * (p.mulAtk or 1) * mul
					end
				end
				r.dealtA[i] = base * K * dt
				wd = wd + base
			end
			r.wallDmg = wd * K * dt
			r.wall = math.max(0, wall0 - r.wallDmg)
		end
		local afterA = counts(A)
		for i = 1, #A do
			r.killsA[i] = beforeA[i] - afterA[i]
		end
		return r
	end

	local wallUp = wall0 > 0
	local beforeA, beforeB = counts(A), counts(B)

	-- урон атакующих: при стене часть уходит в неё, осадные орудия бьют по стене
	local unitA, wallDmg = 0, 0
	for i, p in ipairs(A) do
		local m, s, sw = rawOut(p, cB, nB, p.mulAtk or 1)
		if wallUp then
			unitA = unitA + m * (1 - Config.WallSplit) + s * 0.25
			wallDmg = wallDmg + m * Config.WallSplit + sw
		else
			unitA = unitA + m + s
		end
		r.dealtA[i] = (m + s + sw) * K * dt
	end

	-- урон защитников (стена и башни усиливают оборону)
	local defMul = (o.defMul or 1) * (wallUp and Config.WallDefMul or 1)
	local unitB = 0
	for i, q in ipairs(B) do
		local m, s = rawOut(q, cA, nA, (q.mulAtk or 1) * defMul)
		unitB = unitB + m + s
		r.dealtB[i] = (m + s) * K * dt
	end

	distribute(B, unitA * K * dt)
	distribute(A, unitB * K * dt + (o.tower or 0) * K * dt)

	if wallUp then
		r.wallDmg = wallDmg * K * dt
		r.wall = math.max(0, wall0 - r.wallDmg)
	end

	local afterA, afterB = counts(A), counts(B)
	for i = 1, #A do
		r.killsA[i] = beforeA[i] - afterA[i]
	end
	for i = 1, #B do
		r.killsB[i] = beforeB[i] - afterB[i]
	end
	return r
end

-- Сила отряда для сравнения (закон Ланчестера: атака × здоровье). Используется интерфейсом для подсказок.
function Battle.strength(c, extraAtk, extraHp)
	local atk, hp = extraAtk or 0, extraHp or 0
	for _, k in ipairs(TYPES) do
		atk = atk + (c[k] or 0) * TROOPS[k].atk
		hp = hp + (c[k] or 0) * TROOPS[k].hp
	end
	return atk * hp
end

return Battle
