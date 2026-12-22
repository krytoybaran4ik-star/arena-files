--[[
	Тесты графики Blockdoms без Roblox: загружает НАСТОЯЩИЙ src/Client/Visuals.luau (и Sfx, App)
	в имитации экземпляров Roblox (иерархия Parent/Destroy/атрибуты, CFrame/Vector3, отложенные вызовы).
	Проверяет бюджет деталей: точность учёта (детали в мире == учёт), отсутствие утечек при пересборках,
	соблюдение пределов мира и объекта, сохранение силуэтов при нехватке бюджета, лимит временных эффектов.

	Запуск из папки roblox/:   lua5.4 tests/visual_sim.lua
]]
local passed, failed = 0, 0
local function check(name, cond, detail)
	if cond then
		passed = passed + 1
		print("  ок   " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	else
		failed = failed + 1
		print("  FAIL " .. name .. (detail and ("  [" .. detail .. "]") or ""))
	end
end

---------------------------------------------------------------- имитация Roblox

local V3 = {}
V3.__index = function(v, k)
	if k == "Unit" then
		local m = math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
		if m < 1e-9 then
			return V3.new(0, 0, 0)
		end
		return V3.new(v.X / m, v.Y / m, v.Z / m)
	elseif k == "Magnitude" then
		return math.sqrt(v.X * v.X + v.Y * v.Y + v.Z * v.Z)
	elseif k == "Lerp" then
		return function(a, b, t)
			return V3.new(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, a.Z + (b.Z - a.Z) * t)
		end
	end
	return nil
end
function V3.new(x, y, z)
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, V3)
end
V3.__add = function(a, b)
	return V3.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end
V3.__sub = function(a, b)
	return V3.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end
V3.__mul = function(a, b)
	if type(a) == "number" then
		return V3.new(b.X * a, b.Y * a, b.Z * a)
	elseif type(b) == "number" then
		return V3.new(a.X * b, a.Y * b, a.Z * b)
	end
	return V3.new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end
V3.__div = function(a, b)
	return V3.new(a.X / b, a.Y / b, a.Z / b)
end
V3.__unm = function(a)
	return V3.new(-a.X, -a.Y, -a.Z)
end

local CF = {}
CF.__index = function(c, k)
	if k == "Position" then
		return c.p
	elseif k == "X" then
		return c.p.X
	elseif k == "Y" then
		return c.p.Y
	elseif k == "Z" then
		return c.p.Z
	end
	return nil
end
local function cf(p)
	return setmetatable({ p = p }, CF)
end
CF.__mul = function(a, b)
	if getmetatable(b) == CF then
		return cf(a.p + b.p)
	end
	return a.p + b
end
local CFrame = {
	new = function(x, y, z)
		if type(x) == "table" then
			return cf(x)
		end
		return cf(V3.new(x, y, z))
	end,
	Angles = function()
		return cf(V3.new(0, 0, 0))
	end,
	lookAt = function(a)
		return cf(a)
	end,
}

local C3 = {}
C3.__index = { Lerp = function(a)
	return a
end }
local Color3 = {
	fromRGB = function(r, g, b)
		return setmetatable({ r = r, g = g, b = b }, C3)
	end,
	new = function(r, g, b)
		return setmetatable({ r = r, g = g, b = b }, C3)
	end,
}

local Enum = setmetatable({}, {
	__index = function(t, k)
		local v = setmetatable({}, { __index = function(_, k2)
			return k .. "." .. k2
		end })
		rawset(t, k, v)
		return v
	end,
})

-- Экземпляры
local Inst = {}
local methods = {}
local createdParts = 0
local function newInst(class)
	if class == "Part" then
		createdParts = createdParts + 1
	end
	return setmetatable({ __class = class, __children = {}, __props = {}, __attrs = {}, __parent = nil, __dead = false }, Inst)
end
Inst.__index = function(o, k)
	if k == "Parent" then
		return rawget(o, "__parent")
	elseif k == "ClassName" then
		return rawget(o, "__class")
	elseif methods[k] then
		return methods[k]
	elseif k == "Ended" or k == "Destroying" then
		return { Connect = function() end }
	elseif k == "Position" then
		-- как в Roblox: позиция детали выводится из CFrame
		local props = rawget(o, "__props")
		return props.Position or (props.CFrame and props.CFrame.Position) or V3.new(0, 0, 0)
	end
	local v = rawget(o, "__props")[k]
	if v == nil and k == "Name" then
		return rawget(o, "__class")
	end
	return v
end
Inst.__newindex = function(o, k, v)
	if k == "Parent" then
		local old = rawget(o, "__parent")
		if old then
			old.__children[o] = nil
		end
		rawset(o, "__parent", v)
		if v then
			v.__children[o] = true
		end
	else
		rawget(o, "__props")[k] = v
	end
end
function methods.Destroy(o)
	o.Parent = nil
	rawset(o, "__dead", true)
	for ch in pairs(o.__children) do
		methods.Destroy(ch)
	end
end
function methods.ClearAllChildren(o)
	local list = {}
	for ch in pairs(o.__children) do
		list[#list + 1] = ch
	end
	for _, ch in ipairs(list) do
		methods.Destroy(ch)
	end
end
function methods.SetAttribute(o, k, v)
	o.__attrs[k] = v
end
function methods.GetAttribute(o, k)
	return o.__attrs[k]
end
function methods.GetPivot(o)
	return o.__props.CFrame or CFrame.new(0, 0, 0)
end
function methods.PivotTo(o, c)
	o.__props.CFrame = c
end
function methods.Play() end
function methods.IsA(o, c)
	return o.__class == c
end
local Instance = { new = newInst }

-- Планировщик (task.delay, Debris)
local now = 0
local sched = {}
local function schedule(t, fn)
	sched[#sched + 1] = { at = now + t, fn = fn }
end
local function runDue()
	local i = 1
	while i <= #sched do
		local e = sched[i]
		if e.at <= now then
			table.remove(sched, i)
			e.fn()
		else
			i = i + 1
		end
	end
end
local task = {
	delay = function(t, fn)
		schedule(t, fn)
	end,
	wait = function()
		return 0
	end,
	spawn = function(fn)
		fn()
	end,
}

local Workspace = newInst("Workspace")
local services = {
	Workspace = Workspace,
	Debris = { AddItem = function(_, o, t)
		schedule(t or 0, function()
			methods.Destroy(o)
		end)
	end },
	TweenService = { Create = function(_, o, _, props)
		return { Play = function()
			for k, v in pairs(props) do
				o[k] = v
			end
		end }
	end },
	SoundService = newInst("SoundService"),
}

local NodeMT = {}
local function node(path)
	return setmetatable({ __path = path }, NodeMT)
end
NodeMT.__index = function(self, k)
	if k == "WaitForChild" then
		return function(s, name)
			return node(s.__path .. "/" .. name)
		end
	end
	return node(self.__path .. "/" .. k)
end
services.ReplicatedStorage = node("src")
local game = { GetService = function(_, n)
	return services[n]
end }

local function readFile(p)
	local f = assert(io.open(p, "r"))
	local s = f:read("a")
	f:close()
	return s
end
local function toLua(src)
	return (src:gsub("([%w_%.%[%]\"']+)%s*([%+%-%*/])=%s*([^\n]-)%s*\n", function(l, op, r)
		return l .. " = " .. l .. " " .. op .. " (" .. r .. ")\n"
	end))
end

local cache = {}
local function loadModule(path)
	if cache[path] then
		return cache[path]
	end
	local env = setmetatable({}, { __index = _G })
	env.game, env.task, env.Enum, env.Instance = game, task, Enum, Instance
	env.Vector3, env.CFrame, env.Color3 = V3, CFrame, Color3
	env.UDim2 = { fromOffset = function()
		return {}
	end, fromScale = function()
		return {}
	end, new = function()
		return {}
	end }
	env.UDim = { new = function()
		return {}
	end }
	env.TweenInfo = { new = function()
		return {}
	end }
	env.script = { Parent = node(path:match("^(.*)/[^/]+$")) }
	env.require = function(o)
		return loadModule(o.__path)
	end
	local chunk = assert(load(toLua(readFile(path .. ".luau")), "@" .. path, "t", env))
	cache[path] = true
	cache[path] = chunk()
	return cache[path]
end

-- Новый экземпляр клиента графики (с заданными пределами бюджета)
local function freshVisuals(worldCap, perCap, fxCap)
	cache = {}
	sched = {}
	for ch in pairs(Workspace.__children) do
		methods.Destroy(ch)
	end
	local Config = loadModule("src/Shared/Config")
	Config.WorldPartBudget = worldCap
	Config.PartsPerModel = perCap
	Config.FxBudget = fxCap or 120
	local App = loadModule("src/Client/App")
	local Visuals = loadModule("src/Client/Visuals")
	return Visuals, App, Config
end

local function advance(V, dt)
	now = now + dt
	V.step(dt)
	runDue()
end

---------------------------------------------------------------- тестовый мир

local ORDER = { "hall", "farm", "lumber", "quarry", "mine", "barracks", "archery", "stable", "siege", "academy", "hospital" }
local function makeCity(uid, lv, x, z)
	local blds = {}
	for i, t in ipairs(ORDER) do
		blds[#blds + 1] = { t = t, s = i, lv = lv, to = lv, left = 0, qn = 0, q = {} }
	end
	blds[#blds + 1] = { t = "wall", s = "wall", lv = lv, to = lv, left = 0, qn = 0, q = {} }
	blds[#blds + 1] = { t = "tower", s = "tower", lv = lv, to = lv, left = 0, qn = 0, q = {} }
	return { uid = uid, name = "Игрок" .. uid, x = x, z = z, color = (uid - 1) % 8 + 1, tag = "", hall = lv, wall = lv, tower = lv, enemies = {}, protected = false, blds = blds }
end

local function makeWorld(lv, cities)
	local w = { cities = {}, camps = {}, nodes = {}, marches = {}, raids = {}, regions = {}, wars = {} }
	for uid = 1, cities do
		local a = uid / cities * math.pi * 2
		w.cities[uid] = makeCity(uid, lv, math.cos(a) * 200, math.sin(a) * 200)
	end
	for k = 1, 6 do
		w.camps[#w.camps + 1] = { id = 100 + k, lv = 3, n = 80, wall = 300, wallMax = 300, x = k * 30, z = -150, post = false, region = 0 }
	end
	for k = 1, 4 do
		w.camps[#w.camps + 1] = { id = 200 + k, lv = 5, n = 200, wall = 900, wallMax = 900, x = -k * 40, z = 150, post = true, region = k }
	end
	w.fort = { id = 300, lv = 4, n = 900, wall = 4000, wallMax = 4000, x = 0, z = 0 }
	for k = 1, 14 do
		w.nodes[#w.nodes + 1] = { id = 400 + k, t = ({ "food", "wood", "stone", "gold" })[(k - 1) % 4 + 1], a = 500, m = 900, x = k * 20, z = 60 }
	end
	for k = 1, 16 do
		w.marches[#w.marches + 1] = { id = 500 + k, uid = (k - 1) % cities + 1, owner = "x", color = (k - 1) % 8 + 1, cmd = "bran", cn = "Бран", st = "out", kind = (k % 3 == 0) and "city" or "camp", tid = 1, n = 300, tr = { inf = 120, arc = 80, cav = 60, siege = 40 }, x = k * 10, z = -40 }
	end
	for r = 1, 9 do
		w.regions[r] = { id = r, cx = (r % 3) * 100, cz = math.floor(r / 3) * 100, owner = (r <= 4) and r or 0, ally = 0, ownerName = "x", ownerColor = (r <= 4) and r or 0, allyTag = "", postId = 200 + r, postAlive = r <= 4, respawnIn = 0 }
	end
	return w
end

-- Детали, реально размещённые в мире внутри объектов (модели с атрибутом Key)
local function countPlaced(model)
	local n = 0
	for ch in pairs(model.__children) do
		if ch.__class == "Part" then
			n = n + 1
		end
		n = n + countPlaced(ch)
	end
	return n
end

local function worldStats()
	local root
	for ch in pairs(Workspace.__children) do
		if ch.__props.Name == "BlockdomsWorld" then
			root = ch
		end
	end
	local total, perModel, maxModel = 0, {}, 0
	for ch in pairs(root.__children) do
		if ch.__class == "Model" and ch.__attrs.Key then
			local n = countPlaced(ch)
			perModel[ch.__attrs.Key] = n
			total = total + n
			if n > maxModel then
				maxModel = n
			end
		end
	end
	return { total = total, perModel = perModel, maxModel = maxModel, root = root }
end

-- Каждая модель здания (атрибут Bld) содержит хотя бы minParts размещённых деталей
local function buildingSilhouettes(root, minParts)
	local models, ok = 0, 0
	local function walk(o)
		for ch in pairs(o.__children) do
			if ch.__class == "Model" and ch.__attrs.Bld then
				models = models + 1
				local n = 0
				for g in pairs(ch.__children) do
					if g.__class == "Part" then
						n = n + 1
					end
				end
				if n >= minParts then
					ok = ok + 1
				end
			end
			walk(ch)
		end
	end
	walk(root)
	return models, ok
end

---------------------------------------------------------------- сценарии

print("== Графика: полный мир, высокое качество (настройки проекта)")
local Vfull, AppFull, Cfg = freshVisuals(nil, nil)
do
	local Config = loadModule("src/Shared/Config")
	local _ = Config
end
-- повторно загружаем с реальными значениями Config (freshVisuals перезаписывает пределы)
cache = {}
local ConfigReal = loadModule("src/Shared/Config")
local WORLD, PER = ConfigReal.WorldPartBudget, ConfigReal.PartsPerModel
Vfull, AppFull, Cfg = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
local maxW = makeWorld(10, 8)
Vfull.applyWorld(maxW)
local st = worldStats()
local b = Vfull.budget()
print(string.format("       деталей в мире %d (пик %d), крупнейший объект %d, отказано: силуэт %d, декор %d",
	st.total, b.peak, st.maxModel, b.refusedCore, b.refusedDecor))
check("учёт совпадает с деталями в мире", st.total == b.total, st.total .. " / " .. b.total)
check("сверка владельцев без расхождений", b.audit and b.anon == 0)
check("полный мир помещается без упрощения графики", b.refusedCore == 0 and b.refusedDecor == 0,
	string.format("силуэт %d, декор %d", b.refusedCore, b.refusedDecor))
check("предел мира соблюдён", b.total <= WORLD, b.total .. " ≤ " .. WORLD)
check("предел объекта соблюдён", st.maxModel <= PER, st.maxModel .. " ≤ " .. PER)

print("== Графика: 20 последовательных пересборок зданий")
do
	local first = nil
	local okEq, okAudit, okCap, okLeak = true, true, true, true
	for k = 1, 20 do
		local lv = (k % 10) + 1
		local w = makeWorld(lv, 8)
		Vfull.applyWorld(w)
		local s1 = worldStats()
		local bb = Vfull.budget()
		if s1.total ~= bb.total then
			okEq = false
		end
		if not bb.audit or bb.anon ~= 0 then
			okAudit = false
		end
		if bb.total > WORLD or s1.maxModel > PER then
			okCap = false
		end
		if k == 10 then
			first = bb.total -- уровень 1 (k % 10 == 0 → lv 1)
		end
		if k == 20 and first and bb.total ~= first then
			okLeak = false
		end
	end
	check("после каждой пересборки учёт == детали в мире", okEq)
	check("после каждой пересборки нет записей без владельца", okAudit)
	check("пределы соблюдены на всех пересборках", okCap)
	check("одинаковое состояние после 10 пересборок даёт тот же счёт (нет утечек)", okLeak)
	-- многократная пересборка одного и того же города (улучшение и откат уровня)
	local base = makeWorld(5, 8)
	Vfull.applyWorld(base)
	local t0 = Vfull.budget().total
	for k = 1, 20 do
		local w = makeWorld(5, 8)
		w.cities[1].blds[1].lv = 5 + (k % 2)
		w.cities[1].hall = 5 + (k % 2)
		Vfull.applyWorld(w)
	end
	Vfull.applyWorld(makeWorld(5, 8))
	local t1 = Vfull.budget().total
	check("20 улучшений и откатов одного здания: счёт вернулся к исходному", t0 == t1, t0 .. " → " .. t1)
end

print("== Графика: удаление всех объектов освобождает бюджет")
do
	Vfull.applyWorld({ cities = {}, camps = {}, nodes = {}, marches = {}, raids = {}, regions = {}, wars = {} })
	local bb = Vfull.budget()
	local s1 = worldStats()
	check("после удаления мира учёт обнулён", bb.total == 0 and bb.audit and s1.total == 0, tostring(bb.total))
end

print("== Графика: бюджет мира меньше потребности — декор упрощается, силуэты сохраняются")
do
	local CAP = 3000 -- полному миру нужно ~4100 деталей
	local V = freshVisuals(CAP, PER)
	V.applyWorld(makeWorld(10, 8))
	local s1 = worldStats()
	local bb = V.budget()
	local models, ok = buildingSilhouettes(s1.root, 3)
	print(string.format("       деталей %d из %d, отказано: силуэт %d, декор %d; здания с силуэтом %d из %d",
		bb.total, CAP, bb.refusedCore, bb.refusedDecor, ok, models))
	check("бюджет мира не превышен", bb.total <= CAP and s1.total == bb.total, tostring(bb.total))
	check("при нехватке сначала упрощается декор", bb.refusedDecor > 0)
	check("каждое здание сохранило силуэт (≥3 детали)", models > 0 and ok == models, ok .. "/" .. models)
	local armies = 0
	for key, n in pairs(s1.perModel) do
		if key:match("^march:") and n >= 3 then
			armies = armies + 1
		end
	end
	check("все отряды сохранили фигуры", armies == 16, tostring(armies))
end

print("== Графика: крайне малый бюджет — ни одна модель не исчезает целиком")
do
	local CAP = 900
	local V = freshVisuals(CAP, PER)
	V.applyWorld(makeWorld(10, 8))
	local s1 = worldStats()
	local bb = V.budget()
	local empty, objects = 0, 0
	for _, n in pairs(s1.perModel) do
		objects = objects + 1
		if n < 3 then
			empty = empty + 1
		end
	end
	print(string.format("       деталей %d из %d, объектов %d, без силуэта %d", bb.total, CAP, objects, empty))
	check("крайний бюджет не превышен", bb.total <= CAP and s1.total == bb.total, tostring(bb.total))
	check("у каждого объекта мира сохранился силуэт (≥3 детали)", empty == 0, empty .. " из " .. objects)
	check("учёт без расхождений при крайнем бюджете", bb.audit)
end

print("== Графика: жёсткий предел на объект")
do
	local V = freshVisuals(WORLD, 80)
	V.applyWorld(makeWorld(10, 8))
	local s1 = worldStats()
	local bb = V.budget()
	check("ни один объект не превышает 80 деталей", s1.maxModel <= 80, tostring(s1.maxModel))
	check("учёт совпадает с миром при пределе объекта", s1.total == bb.total and bb.audit)
end

print("== Графика: низкое качество уменьшает число деталей")
do
	local V, App = freshVisuals(WORLD, PER)
	V.applyWorld(makeWorld(8, 8))
	local high = V.budget().total
	App.settings.quality = "low"
	local V2 = freshVisuals(WORLD, PER)
	loadModule("src/Client/App").settings.quality = "low"
	V2.applyWorld(makeWorld(8, 8))
	local low = V2.budget().total
	check("низкое качество: меньше деталей", low < high, low .. " < " .. high)
	loadModule("src/Client/App").settings.quality = "high"
end

print("== Графика: лимит временных эффектов боя")
do
	local FX = 12
	local V = freshVisuals(WORLD, PER, FX)
	V.applyWorld(makeWorld(3, 2))
	local list = {}
	for k = 1, 30 do
		list[#list + 1] = { k = "boom", x = k, z = 0, s = 2 }
		list[#list + 1] = { k = "hit", x = k, z = 0, n = 5 }
	end
	for k = 1, 200 do
		list[#list + 1] = { k = "arrow", ax = 0, az = 0, bx = k, bz = 5, c = 1 }
	end
	local peak = 0
	for _ = 1, 10 do
		V.fx(list)
		local f = V.budget().fx
		if f > peak then
			peak = f
		end
		advance(V, 0.1)
	end
	local bb = V.budget()
	check("одновременных эффектов не больше лимита", peak <= FX and peak > 0, peak .. " ≤ " .. FX)
	check("лишние эффекты отклонены", bb.refusedFx > 0, tostring(bb.refusedFx))
	for _ = 1, 40 do
		advance(V, 0.25)
	end
	check("после боя эффекты освобождают лимит", V.budget().fx == 0, tostring(V.budget().fx))
	check("эффекты не учитываются в бюджете деталей объектов", V.budget().audit)
end

-- Все экземпляры Part во всём дереве BlockdomsWorld (модели + невидимые Anchor + Selection + активные FX)
local function countAllRootParts(root)
	local n = 0
	local function walk(o)
		for ch in pairs(o.__children) do
			if ch.__class == "Part" then
				n = n + 1
			end
			walk(ch)
		end
	end
	if root then
		walk(root)
	end
	return n
end

print("== 6.2 Графика: 100 пересозданий моделей и проверка сброса groupCount")
do
	local V = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
	local wBase = makeWorld(6, 8)
	V.applyWorld(wBase)
	local baseTotal = V.budget().total
	local baseAnchors = V.budget().anchors
	local campModel = V.itemModel("camp:101")
	local fortModel = V.itemModel("fort:300")
	local armyModel = V.itemModel("march:501")
	local gcCamp0 = V.groupCountOf(campModel)
	local gcFort0 = V.groupCountOf(fortModel)
	local gcArmy0 = V.groupCountOf(armyModel)
	for i = 1, 100 do
		local lv = (i % 2 == 1) and 7 or 6
		local w = makeWorld(lv, 8)
		w.camps[1].wall = (i % 2 == 1) and 0 or 300
		w.fort.wall = (i % 2 == 1) and 0 or 4000
		w.marches[1].tr.inf = (i % 2 == 1) and 140 or 120
		w.marches[1].st = (i % 2 == 1) and "fight" or "out"
		V.applyWorld(w)
		if i % 10 == 0 then
			advance(V, 0.1)
		end
	end
	local bb = V.budget()
	local s1 = worldStats()
	check("100 пересозданий: счёт деталей стабилен (нет утечек)", bb.total == baseTotal and s1.total == baseTotal, bb.total .. " == " .. baseTotal)
	check("100 пересозданий: счёт опорных Anchor стабилен", bb.anchors == baseAnchors, tostring(bb.anchors))
	check("100 пересозданий: groupCount сброшен и равен одиночной сборке",
		gcCamp0 > 0 and V.groupCountOf(campModel) == gcCamp0 and V.groupCountOf(fortModel) == gcFort0 and V.groupCountOf(armyModel) == gcArmy0,
		string.format("camp %d/%d, fort %d/%d, army %d/%d", V.groupCountOf(campModel), gcCamp0, V.groupCountOf(fortModel), gcFort0, V.groupCountOf(armyModel), gcArmy0))
	check("100 пересозданий: аудит владельцев и опор без расхождений", bb.audit and bb.anon == 0)
end

print("== 6.2 Графика: запрет создания Part при отказе бюджета и полная сверка с Anchor")
do
	cache = {}
	sched = {}
	for ch in pairs(Workspace.__children) do
		methods.Destroy(ch)
	end
	local Config = loadModule("src/Shared/Config")
	Config.WorldPartBudget = 900
	Config.PartsPerModel = 90
	Config.AnchorBudget = 25
	Config.FxBudget = 10
	local V = loadModule("src/Client/Visuals")
	createdParts = 0
	local w = makeWorld(10, 8)
	for _, m in ipairs(w.marches) do
		m.st = "fight"
	end
	V.applyWorld(w)
	local s1 = worldStats()
	local bb = V.budget()
	local allInRoot = countAllRootParts(s1.root)
	check("отказы сработали по деталям и по Anchor", bb.refusedCore > 0 and bb.refusedDecor > 0 and bb.refusedAnchors > 0,
		string.format("core=%d, decor=%d, anchors=%d", bb.refusedCore, bb.refusedDecor, bb.refusedAnchors))
	check("не создано ни одного лишнего Part при отказе бюджета", createdParts == allInRoot, createdParts .. " == " .. allInRoot)
	check("все созданные Part в мире == геометрия + Anchor", allInRoot == bb.total + bb.anchors,
		string.format("%d == %d + %d", allInRoot, bb.total, bb.anchors))
	check("лимит Anchor соблюдён", bb.anchors == 25, tostring(bb.anchors))
	-- анимации и эффекты при отклонённых деталях работают без ошибок
	local fxPack = {}
	for k = 1, 30 do
		fxPack[#fxPack + 1] = { k = "arrow", ax = 0, az = 0, bx = 10, bz = 10, c = 1 }
		fxPack[#fxPack + 1] = { k = "boom", x = k, z = 0, s = 2 }
	end
	V.fx(fxPack)
	for _ = 1, 30 do
		advance(V, 0.1)
	end
	check("анимации и эффекты после отказов в создании деталей отработали без сбоев", V.budget().fx == 0 and V.budget().audit)
	-- проверка учёта кольца выбора (Selection) в Anchor-бюджете при наличии места
	local Vsel = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
	Vsel.applyWorld(makeWorld(2, 2))
	local a0 = Vsel.budget().anchors
	Vsel.select("city:1")
	advance(Vsel, 0.05)
	local a1 = Vsel.budget().anchors
	local sSel = worldStats()
	check("кольцо выбора учитывается в Anchor-бюджете", a1 == a0 + 1 and countAllRootParts(sSel.root) == Vsel.budget().total + a1)
	Vsel.select(nil)
	local a2 = Vsel.budget().anchors
	check("снятие выбора освобождает Anchor-бюджет", a2 == a0 and countAllRootParts(sSel.root) == Vsel.budget().total + a2)
end

print("== 6.2 Графика: три режима качества LOW, MEDIUM и HIGH")
do
	local V = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
	local w = makeWorld(10, 8)
	V.setQuality("high")
	V.applyWorld(w)
	local sHigh, bHigh = worldStats(), V.budget()

	V.setQuality("medium")
	local sMed, bMed = worldStats(), V.budget()
	local mMed, okMed = buildingSilhouettes(sMed.root, 3)

	V.setQuality("low")
	local sLow, bLow = worldStats(), V.budget()
	local mLow, okLow = buildingSilhouettes(sLow.root, 3)

	V.setQuality("high")
	local sBack, bBack = worldStats(), V.budget()

	print(string.format("       HIGH=%d (max %d), MEDIUM=%d (max %d), LOW=%d (max %d)",
		bHigh.total, sHigh.maxModel, bMed.total, sMed.maxModel, bLow.total, sLow.maxModel))
	check("LOW < MEDIUM < HIGH по числу деталей", bLow.total < bMed.total and bMed.total < bHigh.total,
		string.format("%d < %d < %d", bLow.total, bMed.total, bHigh.total))
	check("режим LOW соблюдает лимиты (≤3600 мир, ≤190 объект)", bLow.total <= 3600 and sLow.maxModel <= 190 and bLow.anchors <= 120)
	check("режим MEDIUM соблюдает лимиты (≤6800 мир, ≤320 объект)", bMed.total <= 6800 and sMed.maxModel <= 320 and bMed.anchors <= 160)
	check("режим HIGH соблюдает лимиты (≤11000 мир, ≤440 объект)", bHigh.total <= 11000 and sHigh.maxModel <= 440 and bHigh.anchors <= 200)
	check("силуэты зданий сохранены в MEDIUM и LOW", okMed == mMed and okLow == mLow and mLow == 88, okLow .. "/" .. mLow)
	check("возврат LOW → HIGH восстанавливает точную сцену без утечек",
		bBack.total == bHigh.total and bBack.audit and countAllRootParts(sBack.root) == bBack.total + bBack.anchors,
		bBack.total .. " == " .. bHigh.total)
end

print("== 6.3.1 Двухфазное переключение качества: 60 циклов, стены в LOW, выбор, нулевой снаряд")
do
	local V = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
	local w = makeWorld(8, 8)
	V.setQuality("high")
	V.applyWorld(w)
	local bHigh0 = V.budget()
	V.select("city:1")
	advance(V, 0.05)

	-- 60 переключений подряд по циклу HIGH → LOW → MEDIUM → HIGH
	local seq = { "low", "medium", "high" }
	local okAll = true
	for i = 1, 60 do
		local m = seq[((i - 1) % 3) + 1]
		local ok = V.setQuality(m)
		advance(V, 0.02)
		local b = V.budget()
		local st = worldStats()
		if not ok or not b.audit or b.activeQuality ~= m or countAllRootParts(st.root) ~= b.total + b.anchors then
			okAll = false
		end
	end
	local bAfter = V.budget()
	local sAfter = worldStats()
	check("60 переключений качества: ноль утечек, audit OK, части == total + anchors",
		okAll and bAfter.total == bHigh0.total and countAllRootParts(sAfter.root) == bAfter.total + bAfter.anchors,
		string.format("%d == %d, anchors=%d", bAfter.total, bHigh0.total, bAfter.anchors))
	check("выделение (Selection) сохраняется после переключения качества", bAfter.anchors == bHigh0.anchors + 1,
		string.format("anchors %d == %d", bAfter.anchors, bHigh0.anchors + 1))

	-- в LOW сохраняются несущие стены города и воротная башня (крупные core-детали)
	V.setQuality("low")
	local cityModel = V.itemModel("city:1")
	local wallParts = 0
	if cityModel then
		for ch in pairs(cityModel.__children) do
			if ch.ClassName == "Part" and ch.Size and math.max(ch.Size.X, ch.Size.Y, ch.Size.Z) >= 6 then
				wallParts = wallParts + 1
			end
		end
	end
	check("в режиме LOW сохраняются основные стены и башня города", wallParts >= 9, tostring(wallParts))

	-- переключение через applyWorld (если App.settings.quality изменился извне) использует двухфазный rebuild
	loadModule("src/Client/App").settings.quality = "medium"
	V.applyWorld(w)
	advance(V, 0.02)
	local bMedExt = V.budget()
	check("applyWorld запускает двухфазный rebuild при смене App.settings.quality",
		bMedExt.activeQuality == "medium" and bMedExt.audit and not V.isRebuilding(),
		tostring(bMedExt.activeQuality))

	-- нулевая дистанция снаряда не даёт NaN
	V.setQuality("high")
	V.fx({ { k = "arrow", ax = 10, az = 10, bx = 10, bz = 10, c = 1 } })
	advance(V, 0.2)
	check("снаряд с совпадающими a и b не роняет Visuals.step", V.budget().audit and V.budget().fx >= 0)
end

print("== 6.5.2 Масштабная иерархия моделей и бюджет деталей после увеличения")
do
	local Vsc, _, CfgSc = freshVisuals(WORLD, PER, ConfigReal.FxBudget)
	local wSc = makeWorld(10, 8)
	wSc.hqs = { { id = 9001, ally = 1, x = -90, z = -90, r = 38, color = 1, hp = 3200, maxHp = 3200, built = true, active = true, burning = false } }
	wSc.flags = { { id = 9002, ally = 1, x = -50, z = -90, r = 34, color = 1, hp = 1200, maxHp = 1200, built = true, active = true, burning = false } }
	wSc.allyNodes = { { id = 9003, t = "gold", x = -70, z = -50, ownerAlly = 1, ratePerMin = 120 } }
	wSc.altars = { { id = "altar_war", name = "Алтарь Войны", kind = "war", stat = "atk", x = 0, z = -120, r = 40, state = "guard", guard = 1400, ownerAlly = 0, color = { 244, 92, 82 }, progress = 0, need = 180 } }
	wSc.fieldBattles = { { id = 9004, x = 40, z = -80, allyA = 1, allyB = 2, countA = 300, countB = 250, armiesA = 1, armiesB = 1 } }
	Vsc.applyWorld(wSc)
	local bb = Vsc.budget()
	check("6.5.2 #14: бюджет деталей соблюдён после добавления штабов/флагов/алтарей/полей боя",
		bb.audit and bb.anon == 0 and bb.total <= WORLD,
		string.format("%d ≤ %d (anon=%d)", bb.total, WORLD, bb.anon))

	local function heightOf(prefix)
		local root
		for ch in pairs(Workspace.__children) do
			if ch.__props and ch.__props.Name == "BlockdomsWorld" then
				root = ch
			end
		end
		if not root then return 0 end
		for ch in pairs(root.__children) do
			local k = ch.__attrs and ch.__attrs.Key
			if k and k:sub(1, #prefix) == prefix then
				local minY, maxY = math.huge, -math.huge
				local function scan(o)
					if o.__class == "Part" and o.__props then
						local sz = o.__props.Size
						local cf = o.__props.CFrame
						local tr = o.__props.Transparency or 0
						if sz and cf and tr < 0.99 then
							local py = cf.Y or (cf.Position and cf.Position.Y) or 0
							local sy = sz.Y * 0.5
							if py - sy < minY then minY = py - sy end
							if py + sy > maxY then maxY = py + sy end
						end
					end
					if o.__children then
						for c2 in pairs(o.__children) do scan(c2) end
					end
				end
				scan(ch)
				return (maxY > minY) and (maxY - minY) or 0
			end
		end
		return 0
	end

	local hCity = heightOf("city:")
	local hCamp = heightOf("camp:")
	local hFort = heightOf("fort:")
	local hNode = heightOf("node:")
	local hHq = heightOf("hq:")
	local hFlag = heightOf("flag:")
	local hAltar = heightOf("altar:")
	local hMarch = heightOf("march:")
	print(string.format("       высоты: node=%.1f camp=%.1f march=%.1f city=%.1f flag=%.1f hq=%.1f altar=%.1f fort=%.1f",
		hNode, hCamp, hMarch, hCity, hFlag, hHq, hAltar, hFort))
	check("6.5.2: города и узлы заметно увеличены (node ≥ 3.8, city ≥ 15)", hNode >= 3.8 and hCity >= 15,
		string.format("node=%.1f city=%.1f", hNode, hCity))
	check("6.5.2: стратегические объекты крупнее обычных (hq ≥ 18, flag ≥ 16, altar ≥ 24)",
		hHq >= 18 and hFlag >= 16 and hAltar >= 24,
		string.format("hq=%.1f flag=%.1f altar=%.1f", hHq, hFlag, hAltar))
	check("6.5.2: армии и командиры читаемы (march ≥ 6.0 студов)", hMarch >= 6.0,
		string.format("march=%.1f", hMarch))
	check("6.5.2: алтарь и штаб выше обычных ресурсных точек", hAltar > hNode and hHq > hNode)
	local _ = CfgSc
end

print(string.format("\nИтого проверок графики: %d ок, %d ошибок", passed, failed))
if failed > 0 then
	os.exit(1)
end
