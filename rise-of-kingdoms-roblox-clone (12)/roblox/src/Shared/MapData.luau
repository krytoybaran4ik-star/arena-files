--[[
	Blockdoms — генерация карты и поиск пути (ReplicatedStorage/Shared/MapData). Чистые функции.
	Карта — сетка n×n клеток. Центр — цитадель мира, по кругу стоят города игроков.
	От центра к каждому городу проложена дорога (дамба через воду, если нужно).
]]
local MapData = {}
local atan2 = math.atan2 or function(y, x)
	return math.atan(y, x)
end

MapData.WATER, MapData.GRASS, MapData.FOREST, MapData.ROCK, MapData.SAND, MapData.ROAD = 1, 2, 3, 4, 5, 6

local _TarveldLayout = nil
local function getTarveldLayout()
	if _TarveldLayout ~= nil then
		return _TarveldLayout
	end
	local ok, mod = pcall(function()
		if script and script.Parent and script.Parent.FindFirstChild then
			local ch = script.Parent:FindFirstChild("Tarveld30Layout") or script.Parent:WaitForChild("Tarveld30Layout", 1)
			if ch then
				return require(ch)
			end
		end
		return require(script.Parent:WaitForChild("Tarveld30Layout"))
	end)
	if ok and mod then
		_TarveldLayout = mod
	end
	return _TarveldLayout
end

function MapData.setTarveldLayout(mod)
	_TarveldLayout = mod
end

local function hash2(x, y, s)
	local v = math.sin(x * 127.1 + y * 311.7 + s * 74.7) * 43758.5453
	return v - math.floor(v)
end

local function vnoise(x, y, s)
	local xi, yi = math.floor(x), math.floor(y)
	local xf, yf = x - xi, y - yi
	local u, v = xf * xf * (3 - 2 * xf), yf * yf * (3 - 2 * yf)
	local a, b = hash2(xi, yi, s), hash2(xi + 1, yi, s)
	local c, d = hash2(xi, yi + 1, s), hash2(xi + 1, yi + 1, s)
	return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v
end

local function fbm(x, y, s)
	return vnoise(x, y, s) * 0.6 + vnoise(x * 2, y * 2, s + 7) * 0.3 + vnoise(x * 4, y * 4, s + 13) * 0.1
end

-- Разбивает карту на прямоугольники одинакового типа и высоты (жадное объединение).
-- Каждая клетка попадает ровно в один прямоугольник. Нужно, чтобы загрузка ландшафта делала
-- сотни заливок вместо тысяч.
function MapData.planRects(map)
	local n = map.n
	local used = {}
	local rects = {}
	for j = 1, n do
		local i = 1
		while i <= n do
			local k = (j - 1) * n + i
			if used[k] then
				i = i + 1
			else
				local t, h = map.tiles[k], map.h[k]
				local w = 1
				while i + w <= n and not used[k + w] and map.tiles[k + w] == t and map.h[k + w] == h do
					w = w + 1
				end
				local hh = 1
				local grow = true
				while grow and j + hh <= n do
					for x = i, i + w - 1 do
						local kk = (j + hh - 1) * n + x
						if used[kk] or map.tiles[kk] ~= t or map.h[kk] ~= h then
							grow = false
							break
						end
					end
					if grow then
						hh = hh + 1
					end
				end
				for y = j, j + hh - 1 do
					for x = i, i + w - 1 do
						used[(y - 1) * n + x] = true
					end
				end
				rects[#rects + 1] = { i = i, j = j, w = w, h = hh, t = t, hh = h }
				i = i + w
			end
		end
	end
	return rects
end

function MapData.index(map, i, j)
	return (j - 1) * map.n + i
end

-- Центр клетки в мировых координатах (карта центрирована в начале координат)
function MapData.cellToWorld(map, i, j)
	local off = map.n * map.tile / 2
	return (i - 0.5) * map.tile - off, (j - 0.5) * map.tile - off
end

function MapData.worldToCell(map, x, z)
	local off = map.n * map.tile / 2
	return math.floor((x + off) / map.tile) + 1, math.floor((z + off) / map.tile) + 1
end

function MapData.tileAt(map, i, j)
	if i < 1 or j < 1 or i > map.n or j > map.n then
		return MapData.WATER
	end
	return map.tiles[(j - 1) * map.n + i]
end

function MapData.gateIdAtCell(map, i, j)
	if not map or not map.gateByCell then
		return nil
	end
	if i < 1 or j < 1 or i > map.n or j > map.n then
		return nil
	end
	return map.gateByCell[(j - 1) * map.n + i]
end

-- Проверка проходимости клетки с учётом стратегических проходов Tarveld30.
-- ctx может быть:
--   nil                          -> закрытые ворота (not open и ownerAlly == 0) НЕПРОХОДИМЫ
--   { ignoreGates = true }       -> проверка связности без учёта состояния ворот
--   { canPassGate = fn(gateId) } -> серверная проверка прав альянса/дипломатии для конкретного игрока
function MapData.passable(map, i, j, ctx)
	local t = MapData.tileAt(map, i, j)
	if t == MapData.WATER or t == MapData.ROCK then
		return false
	end
	if map.gateByCell and not (ctx and ctx.ignoreGates) then
		local gid = map.gateByCell[(j - 1) * map.n + i]
		if gid ~= nil then
			if ctx and ctx.canPassGate then
				return ctx.canPassGate(gid) == true
			end
			local g = map.gatesById and map.gatesById[gid]
			if not g then
				return false
			end
			return g.open == true
		end
	end
	return true
end

-- Делает круг клеток указанного типа (ровный, высота 0)
local function disk(map, ci, cj, r, t)
	for j = cj - r, cj + r do
		for i = ci - r, ci + r do
			if i >= 3 and j >= 3 and i <= map.n - 2 and j <= map.n - 2 and (i - ci) ^ 2 + (j - cj) ^ 2 <= r * r then
				local k = (j - 1) * map.n + i
				map.tiles[k] = t
				map.h[k] = 0
			end
		end
	end
end

local function carveLine(map, i0, j0, i1, j1)
	local steps = math.max(math.abs(i1 - i0), math.abs(j1 - j0))
	for s = 0, steps do
		local i = math.floor(i0 + (i1 - i0) * s / math.max(1, steps) + 0.5)
		local j = math.floor(j0 + (j1 - j0) * s / math.max(1, steps) + 0.5)
		for dj = -1, 1 do
			for di = -1, 1 do
				local ii, jj = i + di, j + dj
				if ii >= 3 and jj >= 3 and ii <= map.n - 2 and jj <= map.n - 2 then
					local k = (jj - 1) * map.n + ii
					if di == 0 and dj == 0 and map.tiles[k] == MapData.WATER and map.bridges then
						map.bridges[#map.bridges + 1] = { i = ii, j = jj }
					end
					map.tiles[k] = MapData.ROAD
					map.h[k] = 0
				end
			end
		end
	end
end

-- Определение биома региона по координатам.
-- На карте Tarveld30 возвращает точный биом одной из 16 провинций;
-- на классической карте — один из 5 процедурных биомов.
local BIOMES = { "meadow", "forest", "highland", "steppe", "tundra" }
function MapData.provinceIdAt(map, x, z)
	if map and map.profile == "tarveld30" then
		local layout = map.layout or getTarveldLayout()
		if layout and layout.provinceAt then
			return layout.provinceAt(x, z)
		end
	end
	return nil
end

function MapData.provinceAt(map, x, z)
	local pid = MapData.provinceIdAt(map, x, z)
	if pid ~= nil and map.provincesById then
		return map.provincesById[pid]
	end
	return nil
end

function MapData.biomeAt(map, x, z)
	if map and map.profile == "tarveld30" then
		local p = MapData.provinceAt(map, x, z)
		if p and p.key then
			return p.key
		end
	end
	local i, j = MapData.worldToCell(map, x, z)
	local seed = map.seed or 1
	local m = fbm(i / 28 + 12, j / 28 + 19, seed + 101)
	local dist = math.sqrt(((i - map.center.i) / (map.n / 2)) ^ 2 + ((j - map.center.j) / (map.n / 2)) ^ 2)
	if dist > 0.78 and j < map.center.j then
		return "tundra"
	elseif m > 0.63 then
		return "forest"
	elseif m < 0.34 then
		return "steppe"
	elseif dist > 0.52 and m > 0.52 then
		return "highland"
	end
	return "meadow"
end

-- Осторожная прокладка дороги внутри одной провинции (не пробивает горные хребты между провинциями!)
local function carveRoadInProvince(map, x0, z0, x1, z1, allowPid)
	local dx, dz = x1 - x0, z1 - z0
	local len = math.sqrt(dx * dx + dz * dz)
	local steps = math.max(1, math.floor(len / (map.tile * 0.45)))
	for s = 0, steps do
		local t = s / steps
		local i, j = MapData.worldToCell(map, x0 + dx * t, z0 + dz * t)
		for dj = -1, 1 do
			for di = -1, 1 do
				local ii, jj = i + di, j + dj
				if ii >= 3 and jj >= 3 and ii <= map.n - 2 and jj <= map.n - 2 then
					local k = (jj - 1) * map.n + ii
					if not map.borderWall[k] and not map.gateByCell[k] then
						if allowPid == nil or map.provCells[k] == allowPid then
							if di == 0 and dj == 0 and map.tiles[k] == MapData.WATER and map.bridges then
								map.bridges[#map.bridges + 1] = { i = ii, j = jj }
							end
							map.tiles[k] = MapData.ROAD
							map.h[k] = 0
						end
					end
				end
			end
		end
	end
end

-- Полноценная генерация карты Tarveld30 (16 провинций, 30 стартовых городов, 30 герметичных проходов)
function MapData.generateTarveld30(seed, n, tile, cityCount)
	local Layout = assert(getTarveldLayout(), "Tarveld30Layout module is required for profile 'tarveld30'")
	n = n or Layout.Grid
	tile = tile or Layout.Tile
	local map = {
		n = n,
		tile = tile,
		tiles = {},
		h = {},
		cities = {},
		bridges = {},
		biomes = {},
		seed = seed or 1,
		profile = "tarveld30",
		layout = Layout,
		provinces = {},
		provincesById = {},
		provCells = {},
		borderWall = {},
		gates = {},
		gatesById = {},
		gateByCell = {},
		landmarks = {},
	}

	for _, p in ipairs(Layout.Provinces) do
		local entry = { id = p.id, key = p.key, name = p.name, ring = p.ring, angle = p.angle }
		map.provinces[#map.provinces + 1] = entry
		map.provincesById[p.id] = entry
	end

	local halfWorld = n * tile / 2
	local R1 = Layout.R1
	local R2 = Layout.R2
	local R_SEA = halfWorld - 24 -- аккуратный морской периметр вокруг острова Tarveld30
	local wallHalf = 11.5 -- толщина горного хребта ~23 студа (≈3 клетки) — исключает диагональные лазейки

	-- 1. Базовый рельеф и биомная принадлежность каждой клетки
	for j = 1, n do
		for i = 1, n do
			local k = (j - 1) * n + i
			local x, z = MapData.cellToWorld(map, i, j)
			local r = math.sqrt(x * x + z * z)
			local pid = Layout.provinceAt(x, z)
			local prov = map.provincesById[pid]
			map.provCells[k] = pid

			local t, hh = MapData.GRASS, 0
			if i <= 2 or j <= 2 or i >= n - 1 or j >= n - 1 or r > R_SEA then
				t = MapData.WATER
			elseif r > R_SEA - 18 then
				t = MapData.SAND
			else
				local m = fbm(i / 14 + 7, j / 14 + 13, (seed or 1) + 41)
				local bk = prov and prov.key or "meadow"
				if bk == "desert" then
					t = (m > 0.78) and MapData.GRASS or MapData.SAND
				elseif bk == "tropic" then
					t = (m > 0.56) and MapData.FOREST or ((r > R_SEA - 72) and MapData.SAND or MapData.GRASS)
				elseif bk == "ash" or bk == "karst" then
					t = (m > 0.62) and MapData.SAND or MapData.GRASS
				elseif bk == "swamp" or bk == "lakes" then
					t = (m > 0.55) and MapData.FOREST or MapData.GRASS
				elseif bk == "autumn" or bk == "giants" or bk == "pines" or bk == "sakura" then
					t = (m > 0.42) and MapData.FOREST or MapData.GRASS
				elseif bk == "snow" then
					t = (m > 0.52) and MapData.FOREST or MapData.GRASS
				elseif bk == "crater" then
					t = (r > R1 - 44 and r < R1 - 24) and MapData.SAND or MapData.GRASS
				else
					t = (m > 0.62) and MapData.FOREST or MapData.GRASS
				end
			end

			-- Непроходимые горные хребты на границах всех 16 провинций
			local isWall = false
			if r <= R_SEA + 6 then
				if math.abs(r - R1) <= wallHalf or math.abs(r - R2) <= wallHalf then
					isWall = true
					hh = (math.abs(r - R1) <= wallHalf) and (14 + math.floor(hash2(i, j, seed + 5) * 6))
						or (10 + math.floor(hash2(i, j, seed + 6) * 6))
				elseif r >= R2 - 4 then
					local ang = (math.deg(atan2(z, x)) % 360)
					local nearestSpoke = math.floor((ang + 18) / 36) * 36
					local diff = math.abs(ang - nearestSpoke)
					if diff > 180 then diff = 360 - diff end
					local perp = r * math.sin(math.rad(diff))
					if perp <= 10.5 then
						isWall = true
						hh = 9 + math.floor(hash2(i, j, seed + 8) * 6)
					end
				elseif r >= R1 - 4 and r <= R2 + 4 then
					local ang = (math.deg(atan2(z, x)) % 360)
					local nearestSpoke = 36 + math.floor(((ang - 36 + 36) % 360) / 72) * 72
					local diff = math.abs(ang - nearestSpoke)
					if diff > 180 then diff = 360 - diff end
					local perp = r * math.sin(math.rad(diff))
					if perp <= 10.5 then
						isWall = true
						hh = 11 + math.floor(hash2(i, j, seed + 9) * 6)
					end
				end
			end
			if isWall then
				t = MapData.ROCK
				map.borderWall[k] = true
			end
			map.tiles[k] = t
			map.h[k] = hh
		end
	end

	-- 2. Герметичная проверка стыков: любая клетка, граничащая с чужой провинцией (4 направления),
	-- принудительно становится частью горной стены (непроходимость без ворот = 100%).
	for j = 3, n - 2 do
		for i = 3, n - 2 do
			local k = (j - 1) * n + i
			if map.tiles[k] ~= MapData.WATER then
				local pid = map.provCells[k]
				if map.provCells[k - 1] ~= pid or map.provCells[k + 1] ~= pid
					or map.provCells[k - n] ~= pid or map.provCells[k + n] ~= pid then
					map.tiles[k] = MapData.ROCK
					if map.h[k] < 10 then map.h[k] = 11 end
					map.borderWall[k] = true
				end
			end
		end
	end

	-- 3. Центральная площадь Звёздного Кратера
	local ci0 = math.floor((n + 1) / 2 + 0.5)
	map.center = { i = ci0, j = ci0 }
	disk(map, ci0, ci0, 7, MapData.GRASS)

	-- 4. 30 стратегических проходов: узкий коридор через хребет + герметичный замок ворот
	local gatePlan = Layout.buildGatePlan()
	for _, g in ipairs(gatePlan) do
		local aRad = math.rad(g.angle)
		local nx, nz, tx, tz
		if g.kind == "inner" or g.kind == "crater" then
			-- переход через кольцо: нормаль вдоль радиуса
			nx, nz = math.cos(aRad), math.sin(aRad)
			tx, tz = -nz, nx
		else
			-- переход через спицу: нормаль по касательной
			tx, tz = math.cos(aRad), math.sin(aRad)
			nx, nz = -tz, tx
		end

		local gateCells = {}
		local gi0, gj0 = MapData.worldToCell(map, g.x, g.z)
		-- Сканируем локальное окно вокруг прохода: прорубаем коридор ±30×±11 студов
		for dj = -5, 5 do
			for di = -5, 5 do
				local ii, jj = gi0 + di, gj0 + dj
				if ii >= 3 and jj >= 3 and ii <= n - 2 and jj <= n - 2 then
					local wx, wz = MapData.cellToWorld(map, ii, jj)
					local dx, dz = wx - g.x, wz - g.z
					local projN = dx * nx + dz * nz -- вдоль пути через ворота
					local projT = dx * tx + dz * tz -- поперёк ворот
					local k = (jj - 1) * n + ii
					if math.abs(projN) <= 28 and math.abs(projT) <= 9.5 then
						map.tiles[k] = MapData.ROAD
						map.h[k] = 0
						map.borderWall[k] = nil
						-- Замок ворот покрывает ВСЮ ширину проёма + запас до скалы по бокам (герметично!)
						if math.abs(projN) <= 10.5 then
							map.gateByCell[k] = g.id
							gateCells[#gateCells + 1] = { i = ii, j = jj }
						end
					elseif math.abs(projN) <= 10.5 and math.abs(projT) > 9.5 and math.abs(projT) <= 18 then
						-- Усиливаем каменные опоры по бокам ворот, чтобы нельзя было обойти по диагонали
						map.tiles[k] = MapData.ROCK
						if map.h[k] < 12 then map.h[k] = 13 end
						map.borderWall[k] = true
						map.gateByCell[k] = nil
					end
				end
			end
		end

		local rec = {
			id = g.id,
			kind = g.kind,
			tier = g.tier,
			a = g.a,
			b = g.b,
			x = g.x,
			z = g.z,
			nx = nx,
			nz = nz,
			angle = g.angle,
			open = false,
			ownerAlly = 0,
			cells = gateCells,
		}
		map.gates[#map.gates + 1] = rec
		map.gatesById[g.id] = rec
	end

	-- 5. 30 стартовых городов (ровно 3 в каждой из 10 внешних провинций)
	local slots = Layout.buildPlayerSlots()
	local maxSlots = cityCount and math.min(#slots, math.max(1, cityCount)) or #slots
	for idx = 1, maxSlots do
		local sl = slots[idx]
		local ci, cj = MapData.worldToCell(map, sl.x, sl.z)
		disk(map, ci, cj, 6, MapData.GRASS)
		for dj = -6, 6 do
			for di = -6, 6 do
				local ii, jj = ci + di, cj + dj
				if ii >= 3 and jj >= 3 and ii <= n - 2 and jj <= n - 2 and di * di + dj * dj <= 36 then
					map.borderWall[(jj - 1) * n + ii] = nil
				end
			end
		end
		local wx, wz = MapData.cellToWorld(map, ci, cj)
		local prov = map.provincesById[sl.provinceId]
		map.cities[#map.cities + 1] = {
			i = ci,
			j = cj,
			x = wx,
			z = wz,
			ring = 1,
			provinceId = sl.provinceId,
			provinceName = sl.provinceName,
			biome = prov and prov.key or "meadow",
			slotIndex = sl.slotIndex,
			slotKey = sl.slotKey,
			townName = sl.townName,
		}
	end

	-- 6. Внутрипровинциальные природные озёра/оазисы (в стороне от городов, дорог и ворот!)
	local function nearProtected(wx, wz)
		for _, c in ipairs(map.cities) do
			if (wx - c.x) ^ 2 + (wz - c.z) ^ 2 < 68 * 68 then return true end
		end
		for _, g in ipairs(map.gates) do
			if (wx - g.x) ^ 2 + (wz - g.z) ^ 2 < 46 * 46 then return true end
		end
		return false
	end
	local waterSpecs = {
		{ pid = 1, r = 560, dAng = 0, rad = 3 },    -- оазис в Янтарных Песках
		{ pid = 2, r = 540, dAng = 8, rad = 4 },    -- лагуна на Коралловом Берегу
		{ pid = 3, r = 550, dAng = -6, rad = 4 },   -- заводь в Сонных Топях
		{ pid = 3, r = 610, dAng = 7, rad = 3 },    -- болотное озерцо
		{ pid = 12, r = 285, dAng = 0, rad = 4 },   -- Озёрный Венец — центральное озеро
		{ pid = 12, r = 325, dAng = 14, rad = 3 },  -- второе озеро
		{ pid = 7, r = 555, dAng = 0, rad = 3 },    -- ледяное озеро в Белой Тиши
	}
	for _, ws in ipairs(waterSpecs) do
		local prov = map.provincesById[ws.pid]
		if prov then
			local a = math.rad(prov.angle + ws.dAng)
			local lx, lz = math.cos(a) * ws.r, math.sin(a) * ws.r
			if not nearProtected(lx, lz) then
				local li, lj = MapData.worldToCell(map, lx, lz)
				for dj = -ws.rad, ws.rad do
					for di = -ws.rad, ws.rad do
						local ii, jj = li + di, lj + dj
						if ii >= 4 and jj >= 4 and ii <= n - 3 and jj <= n - 3 and di * di + dj * dj <= ws.rad * ws.rad then
							local k = (jj - 1) * n + ii
							if not map.borderWall[k] and not map.gateByCell[k] and map.provCells[k] == ws.pid then
								map.tiles[k] = MapData.WATER
								map.h[k] = 0
							end
						end
					end
				end
				map.landmarks[#map.landmarks + 1] = { kind = "water", pid = ws.pid, biome = prov.key, x = lx, z = lz, r = ws.rad * tile }
			end
		end
	end

	-- 7. Дороги внутри каждой провинции к её городам и проходам (не ломают горные стены!)
	for p = 0, 9 do
		local prov = map.provincesById[p]
		local ha = math.rad(prov.angle)
		local hx, hz = math.cos(ha) * 525, math.sin(ha) * 525
		-- К трём городам провинции
		for _, c in ipairs(map.cities) do
			if c.provinceId == p then
				carveRoadInProvince(map, hx, hz, c.x, c.z, p)
			end
		end
		-- К двум боковым проходам и внутреннему проходу
		for _, g in ipairs(map.gates) do
			if g.a == p or g.b == p then
				carveRoadInProvince(map, hx, hz, g.x, g.z, p)
			end
		end
	end
	for p = 10, 14 do
		local prov = map.provincesById[p]
		local ha = math.rad(prov.angle)
		local hx, hz = math.cos(ha) * 290, math.sin(ha) * 290
		for _, g in ipairs(map.gates) do
			if g.a == p or g.b == p then
				carveRoadInProvince(map, hx, hz, g.x, g.z, p)
			end
		end
	end
	for _, g in ipairs(map.gates) do
		if g.kind == "crater" then
			carveRoadInProvince(map, 0, 0, g.x, g.z, 15)
		end
	end

	-- 8. Сводка биомов по городам
	for _, p in ipairs(map.provinces) do
		map.biomes[p.key] = 0
	end
	for _, c in ipairs(map.cities) do
		map.biomes[c.biome] = (map.biomes[c.biome] or 0) + 1
	end
	return map
end

--[[
	Создаёт карту. profile = "tarveld30" | "classic" (по умолчанию "classic" для обратной совместимости
	прямых вызовов; сервер передаёт Config.MapProfile).
]]
function MapData.generate(seed, n, tile, cityCount, profile)
	if profile == "tarveld30" then
		return MapData.generateTarveld30(seed, n, tile, cityCount)
	end
	local map = { n = n, tile = tile, tiles = {}, h = {}, cities = {}, bridges = {}, biomes = {}, seed = seed, profile = "classic" }
	local c = (n + 1) / 2
	local half = n / 2
	local noiseScale = n >= 160 and 14 or 10
	for j = 1, n do
		for i = 1, n do
			local k = (j - 1) * n + i
			local dx, dz = (i - c) / half, (j - c) / half
			local d = math.sqrt(dx * dx + dz * dz)
			local e = fbm(i / noiseScale, j / noiseScale, seed) - d * 0.16
			local m = fbm(i / (noiseScale * 0.9) + 40, j / (noiseScale * 0.9) + 40, seed + 31)
			local t, hh = MapData.GRASS, 0
			if d > 1.1 or i <= 2 or j <= 2 or i >= n - 1 or j >= n - 1 then
				t = MapData.WATER
			elseif e > 0.64 then
				t = MapData.ROCK
				hh = 6 + math.floor(hash2(i, j, seed + 3) * 12)
			elseif e < 0.25 then
				t = MapData.WATER
			elseif e < 0.30 then
				t = MapData.SAND
			elseif m > 0.6 then
				t = MapData.FOREST
			end
			map.tiles[k] = t
			map.h[k] = hh
		end
	end

	local ci0 = math.floor(c + 0.5)
	disk(map, ci0, ci0, 6, MapData.GRASS)
	map.center = { i = ci0, j = ci0 }

	if cityCount <= 12 then
		for p = 1, cityCount do
			local a = (p - 1) / cityCount * math.pi * 2 + 0.35
			local ci = math.floor(c + math.cos(a) * half * 0.42 + 0.5)
			local cj = math.floor(c + math.sin(a) * half * 0.42 + 0.5)
			disk(map, ci, cj, 5, MapData.GRASS)
			map.cities[p] = { i = ci, j = cj, ring = 1 }
		end
		for _, city in ipairs(map.cities) do
			carveLine(map, ci0, ci0, city.i, city.j)
		end
	else
		local innerCount = math.min(12, math.floor(cityCount * 0.4))
		local outerCount = cityCount - innerCount
		local rInner = half * 0.40
		local rOuter = half * 0.72
		local phase0 = (seed % 360) * math.pi / 180
		for p = 1, innerCount do
			local a = (p - 1) / innerCount * math.pi * 2 + phase0
			local ci = math.floor(c + math.cos(a) * rInner + 0.5)
			local cj = math.floor(c + math.sin(a) * rInner + 0.5)
			disk(map, ci, cj, 5, MapData.GRASS)
			map.cities[#map.cities + 1] = { i = ci, j = cj, ring = 1 }
		end
		local outerShift = math.pi / outerCount
		for p = 1, outerCount do
			local a = (p - 1) / outerCount * math.pi * 2 + phase0 + outerShift
			local ci = math.floor(c + math.cos(a) * rOuter + 0.5)
			local cj = math.floor(c + math.sin(a) * rOuter + 0.5)
			disk(map, ci, cj, 5, MapData.GRASS)
			map.cities[#map.cities + 1] = { i = ci, j = cj, ring = 2 }
		end
		-- Радиальные дороги к Цитадели и кольцевые связи между соседями
		for p = 1, innerCount do
			local cur = map.cities[p]
			local nxt = map.cities[p % innerCount + 1]
			carveLine(map, ci0, ci0, cur.i, cur.j)
			carveLine(map, cur.i, cur.j, nxt.i, nxt.j)
		end
		-- Соединяем каждый внешний город с ближайшим внутренним и с соседями по внешнему кольцу
		for p = 1, outerCount do
			local cur = map.cities[innerCount + p]
			local nxt = map.cities[innerCount + (p % outerCount) + 1]
			carveLine(map, cur.i, cur.j, nxt.i, nxt.j)
			local best, bd = nil, math.huge
			for q = 1, innerCount do
				local cand = map.cities[q]
				local d2 = (cand.i - cur.i) ^ 2 + (cand.j - cur.j) ^ 2
				if d2 < bd then
					bd = d2
					best = cand
				end
			end
			if best then
				carveLine(map, cur.i, cur.j, best.i, best.j)
			end
		end
	end

	-- Сохраняем сводку биомов по регионам (4×4 / 3×3)
	for _, b in ipairs(BIOMES) do
		map.biomes[b] = 0
	end
	for _, city in ipairs(map.cities) do
		local x, z = MapData.cellToWorld(map, city.i, city.j)
		local b = MapData.biomeAt(map, x, z)
		map.biomes[b] = (map.biomes[b] or 0) + 1
	end
	return map
end

-- Список клеток рядом с точкой (для проверок)
function MapData.cellsOf(map, t)
	local out = {}
	for k, v in ipairs(map.tiles) do
		if v == t then
			out[#out + 1] = k
		end
	end
	return out
end

-- Случайная проходимая точка в кольце rmin..rmax (студы от центра). reject(x, z) -> true, если точка не подходит.
function MapData.randomSpot(map, rng, rmin, rmax, reject)
	local cx, cz = MapData.cellToWorld(map, map.center.i, map.center.j)
	for _ = 1, 300 do
		local a = rng:NextNumber() * math.pi * 2
		local r = rmin + rng:NextNumber() * (rmax - rmin)
		local x, z = cx + math.cos(a) * r, cz + math.sin(a) * r
		local i, j = MapData.worldToCell(map, x, z)
		if MapData.passable(map, i, j) then
			local wx, wz = MapData.cellToWorld(map, i, j)
			if not reject or not reject(wx, wz) then
				return wx, wz
			end
		end
	end
	return nil
end

local function nearestPassable(map, i, j, ctx)
	if MapData.passable(map, i, j, ctx) then
		return i, j
	end
	for r = 1, 4 do
		for dj = -r, r do
			for di = -r, r do
				if MapData.passable(map, i + di, j + dj, ctx) then
					return i + di, j + dj
				end
			end
		end
	end
	return nil, nil
end

local function lineClear(map, p, q, ctx)
	local dx, dz = q.x - p.x, q.z - p.z
	local len = math.sqrt(dx * dx + dz * dz)
	local steps = math.max(1, math.floor(len / (map.tile * 0.5)))
	for s = 0, steps do
		local t = s / steps
		local i, j = MapData.worldToCell(map, p.x + dx * t, p.z + dz * t)
		if not MapData.passable(map, i, j, ctx) then
			return false
		end
	end
	return true
end

-- Упрощает путь: соединяет точки прямой, если по ней можно пройти
local function smooth(map, pts, ctx)
	local out = { pts[1] }
	local a = 1
	while a < #pts do
		local b = math.min(#pts, a + 60)
		while b > a + 1 and not lineClear(map, pts[a], pts[b], ctx) do
			b = b - 1
		end
		out[#out + 1] = pts[b]
		a = b
	end
	return out
end

--[[
	Путь между двумя точками мира (поиск в ширину по клеткам, 8 направлений).
	ctx — опциональный контекст проходимости ворот ({ canPassGate = fn(gid) } или { ignoreGates = true }).
	Возвращает массив {x, z} или nil, если путь не найден.
]]
function MapData.path(map, x1, z1, x2, z2, ctx)
	local si, sj = MapData.worldToCell(map, x1, z1)
	local gi, gj = MapData.worldToCell(map, x2, z2)
	si, sj = nearestPassable(map, si, sj, ctx)
	gi, gj = nearestPassable(map, gi, gj, ctx)
	if not si or not gi then
		return nil
	end
	local n = map.n
	local start, goal = (sj - 1) * n + si, (gj - 1) * n + gi
	local prev = { [start] = 0 }
	local queue, head = { start }, 1
	local found = start == goal
	while head <= #queue and not found do
		local cur = queue[head]
		head = head + 1
		local ci, cj = (cur - 1) % n + 1, math.floor((cur - 1) / n) + 1
		for dj = -1, 1 do
			for di = -1, 1 do
				if di ~= 0 or dj ~= 0 then
					local ni, nj = ci + di, cj + dj
					local diagOk = di == 0 or dj == 0 or (MapData.passable(map, ci + di, cj, ctx) and MapData.passable(map, ci, cj + dj, ctx))
					if diagOk and MapData.passable(map, ni, nj, ctx) then
						local nk = (nj - 1) * n + ni
						if prev[nk] == nil then
							prev[nk] = cur
							queue[#queue + 1] = nk
							if nk == goal then
								found = true
							end
						end
					end
				end
			end
		end
	end
	if prev[goal] == nil then
		return nil
	end
	local cells = {}
	local k = goal
	while k ~= 0 do
		table.insert(cells, 1, k)
		k = prev[k]
	end
	local pts = {}
	for _, cell in ipairs(cells) do
		local x, z = MapData.cellToWorld(map, (cell - 1) % n + 1, math.floor((cell - 1) / n) + 1)
		pts[#pts + 1] = { x = x, z = z }
	end
	pts[1] = { x = x1, z = z1 }
	pts[#pts] = { x = x2, z = z2 }
	return smooth(map, pts, ctx)
end

-- Ближайшая к точке (x, z) проходимая клетка с запасом margin клеток вокруг (для размещения построек).
-- Возвращает мировые координаты центра клетки или nil, если проходимой земли нет.
function MapData.snapPassable(map, x, z, margin)
	margin = margin or 0
	local ci, cj = MapData.worldToCell(map, x, z)
	local function clearAround(i, j)
		for dj = -margin, margin do
			for di = -margin, margin do
				if not MapData.passable(map, i + di, j + dj) then
					return false
				end
			end
		end
		return true
	end
	for r = 0, map.n do
		for dj = -r, r do
			for di = -r, r do
				if math.max(math.abs(di), math.abs(dj)) == r then
					local i, j = ci + di, cj + dj
					if i >= 1 and j >= 1 and i <= map.n and j <= map.n and clearAround(i, j) then
						return MapData.cellToWorld(map, i, j)
					end
				end
			end
		end
	end
	return nil
end

return MapData
