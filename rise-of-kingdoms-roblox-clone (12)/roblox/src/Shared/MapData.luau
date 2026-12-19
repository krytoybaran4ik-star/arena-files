--[[
	Blockdoms — генерация карты и поиск пути (ReplicatedStorage/Shared/MapData). Чистые функции.
	Карта — сетка n×n клеток. Центр — цитадель мира, по кругу стоят города игроков.
	От центра к каждому городу проложена дорога (дамба через воду, если нужно).
]]
local MapData = {}

MapData.WATER, MapData.GRASS, MapData.FOREST, MapData.ROCK, MapData.SAND, MapData.ROAD = 1, 2, 3, 4, 5, 6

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

function MapData.passable(map, i, j)
	local t = MapData.tileAt(map, i, j)
	return t ~= MapData.WATER and t ~= MapData.ROCK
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

-- Определение биома региона по координатам (5 характерных природных зон)
local BIOMES = { "meadow", "forest", "highland", "steppe", "tundra" }
function MapData.biomeAt(map, x, z)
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

--[[
	Создаёт карту. cityCount — сколько городов расставить.
	При cityCount <= 12 используется одно кольцо (обратная совместимость).
	При cityCount > 12 (например, 30 игроков) используется двухкольцевая секторная схема:
	  • внутреннее кольцо (12 городов, r = 0.40 * half)
	  • внешнее кольцо (остальные, r = 0.72 * half со сдвигом фазы для равномерности)
	Дороги связывают Цитадель с городами и оба кольца между собой; переправы через воду
	фиксируются в map.bridges.
	Возвращает { n, tile, tiles, h, center = {i,j}, cities = { {i,j,ring}... }, bridges = {...}, biomes = {...}, seed }.
]]
function MapData.generate(seed, n, tile, cityCount)
	local map = { n = n, tile = tile, tiles = {}, h = {}, cities = {}, bridges = {}, biomes = {}, seed = seed }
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

local function nearestPassable(map, i, j)
	if MapData.passable(map, i, j) then
		return i, j
	end
	for r = 1, 4 do
		for dj = -r, r do
			for di = -r, r do
				if MapData.passable(map, i + di, j + dj) then
					return i + di, j + dj
				end
			end
		end
	end
	return nil, nil
end

local function lineClear(map, p, q)
	local dx, dz = q.x - p.x, q.z - p.z
	local len = math.sqrt(dx * dx + dz * dz)
	local steps = math.max(1, math.floor(len / (map.tile * 0.5)))
	for s = 0, steps do
		local t = s / steps
		local i, j = MapData.worldToCell(map, p.x + dx * t, p.z + dz * t)
		if not MapData.passable(map, i, j) then
			return false
		end
	end
	return true
end

-- Упрощает путь: соединяет точки прямой, если по ней можно пройти
local function smooth(map, pts)
	local out = { pts[1] }
	local a = 1
	while a < #pts do
		local b = math.min(#pts, a + 60)
		while b > a + 1 and not lineClear(map, pts[a], pts[b]) do
			b = b - 1
		end
		out[#out + 1] = pts[b]
		a = b
	end
	return out
end

--[[
	Путь между двумя точками мира (поиск в ширину по клеткам, 8 направлений).
	Возвращает массив {x, z} или nil, если путь не найден.
]]
function MapData.path(map, x1, z1, x2, z2)
	local si, sj = MapData.worldToCell(map, x1, z1)
	local gi, gj = MapData.worldToCell(map, x2, z2)
	si, sj = nearestPassable(map, si, sj)
	gi, gj = nearestPassable(map, gi, gj)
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
					local diagOk = di == 0 or dj == 0 or (MapData.passable(map, ci + di, cj) and MapData.passable(map, ci, cj + dj))
					if diagOk and MapData.passable(map, ni, nj) then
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
	return smooth(map, pts)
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
