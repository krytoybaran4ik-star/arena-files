--[[
	Blockdoms — визуал мира (StarterPlayerScripts/Client/Visuals).

	Модели:
	• 13 индивидуальных зданий (у каждого свои детали), замки с зубцами, воротами и башнями.
	• Войска: пехота с щитом и мечом, лучник с луком и колчаном, всадник на лошади с пикой,
	  катапульта с колёсами и противовесом; для штурма города — таран и осадная башня.
	• Цитадель: донжон, четыре круглые башни, зубцы, факелы. Лагерь: шатры, частокол, костёр.
	• Ресурсы: поле пшеницы, штабель брёвен, каменный карьер, золотая шахта.

	Анимации: стройка (молоток), подъём здания, флаги, факелы, замах оружия, шаг,
	полёт стрел и камней по дуге, разлёт обломков.

	Оптимизация: учёт деталей по владельцам (Shared/PartBudget): декор ограничен пределом на объект и бюджетом мира,
	пересборка освобождает бюджет старых деталей;
	в режиме «низкая» графика пропускаются декоративные детали и уменьшается число фигурок.
	Каждый объект помечен атрибутом Key — по нему работает выбор кликом.
]]
local Workspace = game:GetService("Workspace")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local App = require(script.Parent:WaitForChild("App"))
local Sfx = require(script.Parent:WaitForChild("Sfx"))

local Visuals = {}
local root = Instance.new("Folder")
root.Name = "BlockdomsWorld"
root.Parent = Workspace

-- Профиль качества графики: low (слабые), medium (стандартные), high (мощные устройства)
local DEFAULT_PRESETS = {
	low = { world = 5400, perModel = 210, decorShare = 0.0, fx = 30, anchors = 180, units = 4, coneSteps = 1, shadows = false, lights = false, flags = false, windows = false, projectiles = false, debris = 0 },
	medium = { world = 10500, perModel = 320, decorShare = 0.68, fx = 70, anchors = 260, units = 6, coneSteps = 2, shadows = true, lights = false, flags = true, windows = true, projectiles = true, debris = 3 },
	high = { world = 18000, perModel = 460, decorShare = 0.80, fx = 120, anchors = 340, units = 8, coneSteps = 3, shadows = true, lights = true, flags = true, windows = true, projectiles = true, debris = 5 },
}

local function presetFor(mode)
	local tablePresets = Config.QualityPresets or DEFAULT_PRESETS
	return tablePresets[mode] or tablePresets.high or DEFAULT_PRESETS.high
end

local function curPreset()
	return presetFor(App.settings.quality or "high")
end

local function limitsFor(mode)
	local pr = presetFor(mode)
	if mode == "high" or mode == nil then
		return Config.WorldPartBudget or pr.world, Config.PartsPerModel or pr.perModel, {
			decorShare = pr.decorShare,
			fxCap = Config.FxBudget or pr.fx,
			anchorCap = Config.AnchorBudget or pr.anchors,
			floor = Config.PartFloor or 12,
		}
	end
	return pr.world, pr.perModel, {
		decorShare = pr.decorShare,
		fxCap = pr.fx,
		anchorCap = pr.anchors,
		floor = Config.PartFloor or 12,
	}
end

-- Учёт деталей: каждый объект владеет своими деталями (ledger/owner), см. Shared/PartBudget
local PB = require(Shared:WaitForChild("PartBudget"))
local activeMode = App.settings.quality or "high"
local initW, initP, initOpts = limitsFor(activeMode)
local ledger = PB.newLedger(initW, initP, initOpts)
Visuals.ledger = ledger

-- Сколько первых деталей каждой группы (здание, боец, машина) считаются силуэтом,
-- и с какого размера деталь всегда считается силуэтом (стены, крупные корпуса, площадки)
local CORE_PER_GROUP = 6
local CORE_MIN_SIZE = 6
local groupCount = setmetatable({}, { __mode = "k" })
local anonOwner = { parts = 0 }
local ringOwner = { hasAnchor = false }

local items = {}
local seen = {}
local lastWorld = nil
local selKey = nil
local ring = nil
local fxCount = 0
local clock = 0
local rebuilding = false
local rebuildGen = 0

local flags, lights, hammers, lifts = {}, {}, {}, {}
local projectiles, debrisBits, ramHits = {}, {}, {}

local SKIN = Color3.fromRGB(246, 204, 146)
local STONE = Color3.fromRGB(224, 218, 206)
local STONE_D = Color3.fromRGB(168, 162, 174)
local SAND = Color3.fromRGB(242, 216, 148)
local WOOD = Color3.fromRGB(168, 112, 62)
local WOOD_D = Color3.fromRGB(116, 76, 42)
local IRON = Color3.fromRGB(206, 216, 232)
local GLOW = Color3.fromRGB(255, 224, 124)
local ROPE = Color3.fromRGB(224, 198, 138)

local function rgb(c)
	return Color3.fromRGB(c[1], c[2], c[3])
end

local curItem = nil

local function budgetLeft()
	return PB.canDecor(ledger, curItem or anonOwner)
end

local function lowDetail()
	return App.settings.quality == "low"
end

-- Сброс счётчика groupCount для модели и всех её вложенных групп перед пересборкой или удалением
local function resetItemGroups(it)
	if it.groups then
		for i = 1, #it.groups do
			groupCount[it.groups[i]] = nil
		end
		it.groups = {}
	end
	if it.model then
		groupCount[it.model] = nil
	end
end

-- Класс детали: силуэт (core) или второстепенная деталь (decor).
-- Силуэт — первые CORE_PER_GROUP деталей группы (фундамент, корпус, крыша; ноги, торс, голова) или крупная деталь.
local function classify(parent, size)
	local n = groupCount[parent]
	if n == nil then
		n = 0
		if curItem and curItem.groups then
			curItem.groups[#curItem.groups + 1] = parent
		end
	end
	groupCount[parent] = n + 1
	if n < CORE_PER_GROUP then
		return "core"
	end
	if math.max(size.X, size.Y, size.Z) >= CORE_MIN_SIZE then
		return "core"
	end
	return "decor"
end

-- Создаёт деталь ТОЛЬКО если PartBudget разрешил размещение; при отказе возвращает nil без создания Part.
local function part(parent, size, cf, color, mat, shape)
	local kind = classify(parent, size)
	if not PB.admit(ledger, curItem or anonOwner, kind) then
		return nil
	end
	local pr = curPreset()
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanTouch = false
	p.CastShadow = size.Y > 0.8 and pr.shadows ~= false
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = mat or Enum.Material.SmoothPlastic
	if shape then
		p.Shape = shape
	end
	p.Parent = parent
	return p
end

local function cyl(parent, r, h, x, y, z, color, mat)
	return part(parent, Vector3.new(h, r * 2, r * 2), CFrame.new(x, y, z) * CFrame.Angles(0, 0, math.pi / 2), color, mat or Enum.Material.Concrete, Enum.PartType.Cylinder)
end

-- Коническая крыша (число ярусов зависит от режима качества: 1 / 2 / 3)
local function cone(parent, r, h, x, y, z, color, mat)
	local steps = curPreset().coneSteps or 3
	for i = 1, steps do
		local k = (i - 1) / steps
		local rr = r * (1 - k * 0.75)
		cyl(parent, rr, h / steps, x, y + h / steps * (i - 0.5), z, color:Lerp(Color3.new(0, 0, 0), k * 0.25), mat)
	end
end

local function window(parent, x, y, z, ry, lit)
	if curPreset().windows == false or not budgetLeft() then
		return nil
	end
	return part(parent, Vector3.new(0.9, 1.1, 0.12), CFrame.new(x, y, z) * CFrame.Angles(0, ry, 0), lit and GLOW or Color3.fromRGB(60, 80, 110), lit and Enum.Material.Neon or Enum.Material.Glass)
end

local function flag(parent, x, y, z, color, ph)
	if curPreset().flags == false or not budgetLeft() then
		return nil
	end
	local pole = part(parent, Vector3.new(0.14, 4.2, 0.14), CFrame.new(x, y + 2.1, z), WOOD_D, Enum.Material.Wood)
	if not pole then
		return nil
	end
	local cf = CFrame.new(x + 0.8, y + 3.6, z)
	local f = part(parent, Vector3.new(1.8, 1.1, 0.08), cf, color, Enum.Material.Fabric)
	if f then
		flags[#flags + 1] = { part = f, base = cf, ph = ph or 0 }
	end
	return f
end

local function torch(parent, x, y, z, ph)
	if lowDetail() or not budgetLeft() then
		return
	end
	local stick = part(parent, Vector3.new(0.25, 1.6, 0.25), CFrame.new(x, y + 0.8, z), WOOD_D, Enum.Material.Wood)
	if not stick then
		return
	end
	local flame = part(parent, Vector3.new(0.5, 0.6, 0.5), CFrame.new(x, y + 1.9, z), Color3.fromRGB(255, 140, 40), Enum.Material.Neon, Enum.PartType.Ball)
	if flame and curPreset().lights ~= false then
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 170, 80)
		light.Range = 9
		light.Brightness = 1.2
		light.Parent = flame
		lights[#lights + 1] = { light = light, ph = ph or 0 }
	end
end

local function anchorAt(x, y, z)
	local a = Instance.new("Part")
	a.Anchored = true
	a.CanCollide = false
	a.CanQuery = false
	a.Transparency = 1
	a.Size = Vector3.new(1, 1, 1)
	a.CFrame = CFrame.new(x, y, z)
	a.Name = "Anchor"
	a.Parent = root
	return a
end

local LABEL_SPEC = {
	fort = { w = 178, h = 32, dist = 650 },
	city = { w = 168, h = 30, dist = 520 },
	region = { w = 156, h = 26, dist = 480 },
	camp = { w = 152, h = 28, dist = 360 },
	raid = { w = 122, h = 26, dist = 340 },
	march = { w = 144, h = 26, dist = 300 },
	node = { w = 112, h = 24, dist = 240 },
}

local function labelOn(anchor, offset, width, kind)
	local spec = LABEL_SPEC[kind] or { w = width or 152, h = 28, dist = 420 }
	local bb = Instance.new("BillboardGui")
	bb.Name = "Label"
	bb.Size = UDim2.fromOffset(width or spec.w, spec.h)
	bb.StudsOffset = Vector3.new(0, offset, 0)
	bb.AlwaysOnTop = false
	bb.MaxDistance = spec.dist
	bb.Enabled = App.settings.labels ~= false
	bb.Adornee = anchor
	bb.Parent = anchor
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1)
	tl.BackgroundColor3 = Color3.fromRGB(10, 26, 56)
	tl.BackgroundTransparency = 0.18
	tl.TextColor3 = Color3.fromRGB(255, 233, 168)
	tl.Font = Enum.Font.GothamBold
	tl.TextSize = 11
	tl.RichText = true
	tl.TextWrapped = true
	tl.Parent = bb
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, 7)
	c.Parent = tl
	local s = Instance.new("UIStroke")
	s.Color = Color3.fromRGB(232, 195, 106)
	s.Thickness = 1
	s.Parent = tl
	return tl
end

App.on("labels", function(on)
	local show = on ~= false
	for _, it in pairs(items) do
		if it.tl and it.tl.Parent then
			pcall(function()
				it.tl.Parent.Enabled = show
			end)
		end
	end
end)

local function getItem(key, kind, x, z, labelOffset)
	local it = items[key]
	if not it then
		local model = Instance.new("Model")
		model.Name = kind
		model:SetAttribute("Key", key)
		model.Parent = root
		it = { model = model, anchor = nil, tl = nil, kind = kind, sig = nil, px = x, pz = z, tx = x, tz = z, yaw = 0, lastLv = {}, parts = 0, hasAnchor = false, groups = {} }
		if PB.anchorAcquire(ledger, it) then
			it.anchor = anchorAt(x, 1, z)
			it.tl = labelOn(it.anchor, labelOffset or 8, nil, kind)
		end
		items[key] = it
	elseif not it.anchor and PB.anchorAcquire(ledger, it) then
		it.anchor = anchorAt(x, 1, z)
		it.tl = labelOn(it.anchor, labelOffset or 8, nil, kind)
	end
	seen[key] = true
	curItem = it
	return it
end

local function removeItem(key)
	local it = items[key]
	if it then
		resetItemGroups(it)
		PB.release(ledger, it)
		PB.anchorRelease(ledger, it)
		if curItem == it then
			curItem = nil
		end
		it.model:Destroy()
		if it.anchor then
			it.anchor:Destroy()
			it.anchor = nil
			it.tl = nil
		end
		items[key] = nil
	end
end

-- Очищает модель объекта, сбрасывает groupCount и освобождает бюджет деталей перед пересборкой
local function clearItem(it)
	curItem = it
	resetItemGroups(it)
	PB.release(ledger, it)
	it.model:ClearAllChildren()
	it.swingers = nil
	it.banner = nil
end

---------------------------------------------------------------- ЗДАНИЯ

-- Замковый элемент: зубчатая стенка поверх блока
local function battlement(m, x, y, z, w, d, col, alongX)
	local n = math.max(2, math.floor((alongX and w or d) / 2.4))
	for k = 0, n - 1 do
		local off = -((alongX and w or d) / 2) + 1.2 + k * 2.4
		local px = alongX and x + off or x
		local pz = alongX and z or z + off
		if budgetLeft() then
			part(m, Vector3.new(0.9, 0.8, 0.9), CFrame.new(px, y, pz), col, Enum.Material.Concrete)
		end
	end
end

local BUILDERS = {}

BUILDERS.hall = function(m, x, z, lv, team)
	local body = Color3.fromRGB(248, 244, 236)
	local roof = rgb(team):Lerp(Color3.fromRGB(48, 122, 246), 0.35)
	local h = 3.2 + lv * 0.35
	-- фэнтези-донжон: светлые стены, яркая крыша, башни с золотыми шпилями
	part(m, Vector3.new(6.4, 0.7, 6.4), CFrame.new(x, 0.75, z), STONE, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(5.0, h, 5.0), CFrame.new(x, 0.7 + h / 2, z), body, Enum.Material.SmoothPlastic)
	for _, sx in ipairs({ -1, 1 }) do
		for _, sz in ipairs({ -1, 1 }) do
			local tx, tz = x + sx * 3.4, z + sz * 3.4
			cyl(m, 1.15, h + 1.6, tx, (h + 1.6) / 2 + 0.7, tz, body, Enum.Material.SmoothPlastic)
			battlement(m, tx, h + 2.6, tz, 2.6, 2.6, body, true)
			battlement(m, tx, h + 2.6, tz, 2.6, 2.6, body, false)
			cone(m, 1.5, 2.2, tx, h + 3.0, tz, roof, Enum.Material.SmoothPlastic)
			flag(m, tx, h + 5.0, tz, rgb(team), sx + sz)
		end
	end
	-- окна и ворота
	window(m, x - 1.3, 0.7 + h * 0.6, z + 2.52, 0, lv >= 2)
	window(m, x + 1.3, 0.7 + h * 0.6, z + 2.52, 0, lv >= 3)
	part(m, Vector3.new(2.0, 2.6, 0.3), CFrame.new(x, 2.0, z + 2.6), WOOD, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(2.2, 0.35, 0.4), CFrame.new(x, 3.4, z + 2.6), Color3.fromRGB(255, 210, 74), Enum.Material.Metal)
	cone(m, 3.2, 1.6, x, 0.7 + h + 0.2, z, roof, Enum.Material.SmoothPlastic)
	flag(m, x, 0.7 + h + 1.6, z, rgb(team), 1.3)
	torch(m, x - 2.2, 0.7, z + 3.2, x)
	torch(m, x + 2.2, 0.7, z + 3.2, z)
end

BUILDERS.farm = function(m, x, z, lv, team)
	local body = rgb(Config.Buildings.farm.color)
	local roof = rgb(Config.Buildings.farm.roof)
	-- амбар
	part(m, Vector3.new(4.6, 0.5, 4.6), CFrame.new(x - 1.4, 0.5, z - 1.0), SAND, Enum.Material.Sand)
	part(m, Vector3.new(3.6, 2.4, 3.2), CFrame.new(x - 1.4, 1.7, z - 1.0), body, Enum.Material.WoodPlanks)
	part(m, Vector3.new(4.0, 0.5, 3.6), CFrame.new(x - 1.4, 3.1, z - 1.0), roof, Enum.Material.Slate)
	part(m, Vector3.new(1.2, 1.6, 0.14), CFrame.new(x - 1.4, 1.5, z + 0.62), WOOD_D, Enum.Material.Wood)
	-- силосная башня
	cyl(m, 1.1, 3.4 + lv * 0.2, x + 2.6, 1.9, z - 1.4, Color3.fromRGB(206, 200, 188), Enum.Material.Concrete)
	cone(m, 1.4, 1.0, x + 2.6, 3.6 + lv * 0.2, z - 1.4, roof, Enum.Material.Slate)
	-- поле пшеницы
	for k = -2, 2 do
		part(m, Vector3.new(1.1, 0.9, 1.1), CFrame.new(x - 2.6 + k * 1.3, 0.75, z + 2.8), Color3.fromRGB(232, 200, 80), Enum.Material.Grass)
		part(m, Vector3.new(0.2, 1.5, 0.2), CFrame.new(x - 2.6 + k * 1.3, 1.5, z + 2.8), Color3.fromRGB(198, 168, 60), Enum.Material.Grass)
	end
	-- ветряная мельница с вращающимися лопастями (анимация через flags-подобный реестр не нужна: лопасти статичны)
	cyl(m, 0.5, 4.4, x + 3.0, 2.4, z + 2.6, body, Enum.Material.Concrete)
	for i = 0, 3 do
		local a = i * math.pi / 2
		part(m, Vector3.new(0.25, 2.6, 0.8), CFrame.new(x + 3.0, 4.6, z + 2.6) * CFrame.Angles(a, 0, 0) * CFrame.new(0, 1.3, 0), Color3.fromRGB(238, 232, 214), Enum.Material.WoodPlanks)
	end
end

BUILDERS.lumber = function(m, x, z, lv, team)
	local body = rgb(Config.Buildings.lumber.color)
	local roof = rgb(Config.Buildings.lumber.roof)
	part(m, Vector3.new(4.6, 0.5, 4.6), CFrame.new(x, 0.5, z - 1.0), SAND, Enum.Material.Sand)
	part(m, Vector3.new(3.8, 2.6, 3.4), CFrame.new(x, 1.8, z - 1.0), body, Enum.Material.WoodPlanks)
	part(m, Vector3.new(4.2, 0.6, 3.8), CFrame.new(x, 3.4, z - 1.0), roof, Enum.Material.Slate)
	part(m, Vector3.new(1.3, 1.8, 0.14), CFrame.new(x, 1.6, z + 0.75), WOOD_D, Enum.Material.Wood)
	-- пилорама: диск пилы и штабель брёвен
	cyl(m, 1.2, 0.18, x + 2.4, 1.6, z + 1.4, IRON, Enum.Material.Metal)
	for k = 0, 2 do
		cyl(m, 0.55, 3.4, x - 3.0, 0.85 + k * 0.9, z + 1.8, WOOD, Enum.Material.Wood)
	end
	-- пень и топор
	cyl(m, 0.5, 0.8, x + 3.2, 0.6, z - 2.6, WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(0.16, 1.2, 0.16), CFrame.new(x + 3.2, 1.4, z - 2.6) * CFrame.Angles(0.5, 0, 0), WOOD, Enum.Material.Wood)
	part(m, Vector3.new(0.5, 0.35, 0.14), CFrame.new(x + 3.2, 1.8, z - 2.35), IRON, Enum.Material.Metal)
end

BUILDERS.quarry = function(m, x, z, lv, team)
	local body = rgb(Config.Buildings.quarry.color)
	part(m, Vector3.new(5.0, 0.4, 5.0), CFrame.new(x, 0.4, z), Color3.fromRGB(186, 180, 172), Enum.Material.Ground)
	-- уступы карьера
	part(m, Vector3.new(3.6, 1.2, 3.6), CFrame.new(x - 0.6, 1.0, z - 0.6), body, Enum.Material.Slate)
	part(m, Vector3.new(2.4, 1.1, 2.4), CFrame.new(x - 1.0, 2.0, z - 1.0), body:Lerp(Color3.new(1, 1, 1), 0.12), Enum.Material.Slate)
	part(m, Vector3.new(1.3, 1.0, 1.3), CFrame.new(x - 1.4, 2.9, z - 1.4), Color3.fromRGB(240, 240, 244), Enum.Material.Slate)
	-- подъёмный кран
	part(m, Vector3.new(0.3, 4.4, 0.3), CFrame.new(x + 2.6, 2.4, z - 2.4), WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(0.3, 0.3, 3.4), CFrame.new(x + 1.2, 4.6, z - 2.4), WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(0.7, 0.7, 0.7), CFrame.new(x + 0.1, 3.6, z - 2.4), body, Enum.Material.Slate)
	-- тележка с камнем
	part(m, Vector3.new(1.6, 0.5, 1.0), CFrame.new(x - 2.8, 0.5, z + 2.6), WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(1.0, 0.8, 0.9), CFrame.new(x - 2.8, 1.1, z + 2.6), body, Enum.Material.Slate)
	cyl(m, 0.28, 0.2, x - 3.3, 0.35, z + 2.6, WOOD_D, Enum.Material.Wood)
	cyl(m, 0.28, 0.2, x - 2.3, 0.35, z + 2.6, WOOD_D, Enum.Material.Wood)
end

BUILDERS.mine = function(m, x, z, lv, team)
	local body = rgb(Config.Buildings.mine.color)
	part(m, Vector3.new(4.8, 0.4, 4.8), CFrame.new(x, 0.4, z), Color3.fromRGB(150, 138, 122), Enum.Material.Ground)
	-- вход в шахту с деревянной обвязкой
	part(m, Vector3.new(3.6, 2.8, 2.6), CFrame.new(x, 1.6, z - 0.6), body, Enum.Material.Rock)
	part(m, Vector3.new(1.8, 2.0, 0.5), CFrame.new(x, 1.2, z + 0.8), Color3.fromRGB(24, 22, 26), Enum.Material.Slate)
	part(m, Vector3.new(0.3, 2.6, 0.3), CFrame.new(x - 1.1, 1.5, z + 0.9), WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(0.3, 2.6, 0.3), CFrame.new(x + 1.1, 1.5, z + 0.9), WOOD_D, Enum.Material.Wood)
	part(m, Vector3.new(2.6, 0.3, 0.3), CFrame.new(x, 2.9, z + 0.9), WOOD_D, Enum.Material.Wood)
	-- рельсы и вагонетка
	for k = -1, 1 do
		part(m, Vector3.new(0.16, 0.14, 3.4), CFrame.new(x - 0.4 + k * 0.8, 0.5, z + 2.6), Color3.fromRGB(90, 92, 100), Enum.Material.Metal)
	end
	part(m, Vector3.new(1.4, 0.7, 1.0), CFrame.new(x, 0.85, z + 3.4), Color3.fromRGB(112, 86, 60), Enum.Material.Wood)
	for _, o in ipairs({ { -0.3, 2.0, 3.4 }, { 0.3, 2.0, 3.4 } }) do
		part(m, Vector3.new(0.9, 0.9, 0.9), CFrame.new(x + o[1], 1.6, z + 3.4), Color3.fromRGB(255, 205, 60), Enum.Material.Neon)
	end
end

local function yard(m, x, z, lv, def, team)
	local body = rgb(def.color)
	local roof = rgb(def.roof)
	part(m, Vector3.new(5.0, 0.5, 5.4), CFrame.new(x, 0.5, z - 0.6), SAND, Enum.Material.Sand)
	part(m, Vector3.new(4.0, 2.8, 3.2), CFrame.new(x, 1.9, z - 1.6), body, Enum.Material.WoodPlanks)
	part(m, Vector3.new(4.4, 0.6, 3.6), CFrame.new(x, 3.5, z - 1.6), roof, Enum.Material.Slate)
	part(m, Vector3.new(1.4, 1.9, 0.14), CFrame.new(x, 1.6, z + 0.05), WOOD_D, Enum.Material.Wood)
	-- навес перед зданием
	for k = -1, 1 do
		part(m, Vector3.new(0.25, 2.0, 0.25), CFrame.new(x + k * 1.4, 1.3, z + 1.6), WOOD_D, Enum.Material.Wood)
	end
	part(m, Vector3.new(4.4, 0.25, 1.6), CFrame.new(x, 2.4, z + 1.6), roof, Enum.Material.WoodPlanks)
	flag(m, x + 2.6, 3.8, z - 1.6, rgb(team), x)
end

BUILDERS.barracks = function(m, x, z, lv, team)
	yard(m, x, z, lv, Config.Buildings.barracks, team)
	-- тренировочные манекены и стойка с копьями
	for k = 0, 1 do
		local px = x - 2.2 + k * 4.4
		part(m, Vector3.new(0.25, 1.8, 0.25), CFrame.new(px, 1.2, z + 3.2), WOOD_D, Enum.Material.Wood)
		part(m, Vector3.new(0.7, 0.7, 0.7), CFrame.new(px, 2.3, z + 3.2), Color3.fromRGB(196, 168, 128), Enum.Material.Fabric)
	end
	part(m, Vector3.new(0.2, 0.2, 2.6), CFrame.new(x + 3.2, 2.0, z + 2.6), WOOD_D, Enum.Material.Wood)
end

BUILDERS.archery = function(m, x, z, lv, team)
	yard(m, x, z, lv, Config.Buildings.archery, team)
	for k = 0, 2 do
		local px = x - 2.4 + k * 2.4
		part(m, Vector3.new(0.2, 2.2, 0.2), CFrame.new(px, 1.4, z + 3.4), WOOD_D, Enum.Material.Wood)
		cyl(m, 0.75, 0.18, px, 2.0, z + 3.4, Color3.fromRGB(240, 240, 240), Enum.Material.Fabric)
		part(m, Vector3.new(0.2, 0.35, 0.2), CFrame.new(px, 2.0, z + 3.15), Color3.fromRGB(200, 60, 50), Enum.Material.Fabric)
	end
end

BUILDERS.stable = function(m, x, z, lv, team)
	yard(m, x, z, lv, Config.Buildings.stable, team)
	-- лошадь у конюшни
	part(m, Vector3.new(1.7, 1.0, 2.4), CFrame.new(x - 2.2, 1.4, z + 2.8), Color3.fromRGB(150, 100, 60), Enum.Material.Fabric)
	part(m, Vector3.new(0.8, 0.8, 0.9), CFrame.new(x - 2.2, 2.1, z + 3.9), Color3.fromRGB(150, 100, 60), Enum.Material.Fabric)
	for _, o in ipairs({ { -0.6, -0.9 }, { 0.6, -0.9 }, { -0.6, 0.9 }, { 0.6, 0.9 } }) do
		part(m, Vector3.new(0.28, 1.0, 0.28), CFrame.new(x - 2.2 + o[1], 0.5, z + 2.8 + o[2]), WOOD_D, Enum.Material.Wood)
	end
	part(m, Vector3.new(0.8, 0.8, 0.8), CFrame.new(x + 2.2, 0.9, z + 2.8), Color3.fromRGB(232, 220, 200), Enum.Material.Fabric)
end

BUILDERS.siege = function(m, x, z, lv, team)
	yard(m, x, z, lv, Config.Buildings.siege, team)
	-- катапульта в сборе у мастерской
	part(m, Vector3.new(2.4, 0.4, 3.0), CFrame.new(x + 2.4, 1.0, z + 2.4), WOOD_D, Enum.Material.Wood)
	for _, o in ipairs({ { -0.9, -1.1 }, { 0.9, -1.1 }, { -0.9, 1.1 }, { 0.9, 1.1 } }) do
		cyl(m, 0.45, 0.3, x + 2.4 + o[1], 0.55, z + 2.4 + o[2], WOOD_D, Enum.Material.Wood)
	end
	part(m, Vector3.new(0.25, 2.6, 0.25), CFrame.new(x + 2.4, 2.0, z + 1.6) * CFrame.Angles(-0.8, 0, 0), WOOD, Enum.Material.Wood)
	part(m, Vector3.new(0.9, 0.9, 0.9), CFrame.new(x + 2.4, 1.9, z + 3.3), STONE, Enum.Material.Slate)
end

BUILDERS.academy = function(m, x, z, lv, team)
	local roof = rgb(Config.Buildings.academy.roof)
	part(m, Vector3.new(5.4, 0.6, 5.4), CFrame.new(x, 0.6, z), Color3.fromRGB(238, 234, 222), Enum.Material.Marble)
	part(m, Vector3.new(4.2, 2.6, 4.2), CFrame.new(x, 2.2, z), Color3.fromRGB(232, 226, 210), Enum.Material.Marble)
	-- колонны и ступени
	for _, o in ipairs({ -1.6, -0.55, 0.55, 1.6 }) do
		cyl(m, 0.32, 2.8, x + o, 2.0, z + 2.3, Color3.fromRGB(244, 240, 230), Enum.Material.Marble)
	end
	part(m, Vector3.new(4.6, 0.25, 1.0), CFrame.new(x, 0.35, z + 2.9), Color3.fromRGB(238, 234, 222), Enum.Material.Marble)
	cone(m, 2.6, 1.8, x, 3.7, z, roof, Enum.Material.Slate)
	part(m, Vector3.new(2.6, 2.6, 2.6), CFrame.new(x, 6.0, z), Color3.fromRGB(120, 170, 255), Enum.Material.Glass, Enum.PartType.Ball)
	flag(m, x, 7.4, z, rgb(team), 0.8)
end

BUILDERS.hospital = function(m, x, z, lv, team)
	local roof = rgb(Config.Buildings.hospital.roof)
	part(m, Vector3.new(4.8, 0.5, 4.8), CFrame.new(x, 0.5, z), SAND, Enum.Material.Sand)
	part(m, Vector3.new(4.0, 2.8, 3.6), CFrame.new(x, 1.9, z - 0.4), Color3.fromRGB(245, 245, 245), Enum.Material.WoodPlanks)
	part(m, Vector3.new(4.4, 0.6, 4.0), CFrame.new(x, 3.5, z - 0.4), roof, Enum.Material.Slate)
	-- красный крест
	part(m, Vector3.new(0.4, 1.6, 0.4), CFrame.new(x, 4.4, z - 0.4), Color3.fromRGB(200, 60, 60), Enum.Material.Neon)
	part(m, Vector3.new(1.6, 0.4, 0.4), CFrame.new(x, 4.4, z - 0.4), Color3.fromRGB(200, 60, 60), Enum.Material.Neon)
	-- носилки и шатёр раненых
	part(m, Vector3.new(1.8, 0.3, 0.9), CFrame.new(x + 2.6, 0.6, z + 2.4), Color3.fromRGB(238, 238, 238), Enum.Material.Fabric)
	part(m, Vector3.new(2.6, 1.8, 2.6), CFrame.new(x - 2.8, 0.9, z + 2.6) * CFrame.Angles(0, 0.6, 0), Color3.fromRGB(238, 238, 238), Enum.Material.Fabric)
end

BUILDERS.wall = function(m, x, z, lv, team)
	part(m, Vector3.new(4.4, 2.2, 4.4), CFrame.new(x, 1.5, z), STONE, Enum.Material.Concrete)
	battlement(m, x, 2.9, z, 4.4, 4.4, STONE, true)
	battlement(m, x, 2.9, z, 4.4, 4.4, STONE, false)
end

BUILDERS.tower = function(m, x, z, lv, team)
	local h = 4.2 + lv * 0.3
	cyl(m, 1.5, h, x, h / 2 + 0.4, z, STONE_D, Enum.Material.Slate)
	battlement(m, x, h + 1.0, z, 3.2, 3.2, STONE_D, true)
	cone(m, 1.9, 1.6, x, h + 1.2, z, rgb(Config.Buildings.tower.roof), Enum.Material.Slate)
	window(m, x, h * 0.6, z + 1.52, 0, true)
end

---------------------------------------------------------------- города, стены, цитадель

-- Стена города: секции с зубцами, стрелковые щели, воротная башня, угловые башни
local function buildWalls(m, cx, cz, wl, tl, it)
	if wl <= 0 then
		return
	end
	local R = 33
	local h = 2.6 + wl * 0.9
	local col = wl <= 2 and Color3.fromRGB(186, 134, 78) or (wl <= 5 and Color3.fromRGB(232, 228, 220) or Color3.fromRGB(250, 246, 236))
	local mat = Enum.Material.SmoothPlastic
	local len = (2 * R - 8) / 2
	for _, sgn in ipairs({ -1, 1 }) do
		local along = sgn * (4 + len / 2)
		local sides = {
			{ CFrame.new(cx + along, h / 2 + 0.2, cz + R), Vector3.new(len, h, 1.8), true },
			{ CFrame.new(cx + along, h / 2 + 0.2, cz - R), Vector3.new(len, h, 1.8), true },
			{ CFrame.new(cx + R, h / 2 + 0.2, cz + along), Vector3.new(1.8, h, len), false },
			{ CFrame.new(cx - R, h / 2 + 0.2, cz + along), Vector3.new(1.8, h, len), false },
		}
		for _, sd in ipairs(sides) do
			-- несущая стена (core) рисуется всегда, в том числе в режиме low; зубцы — декор по бюджету
			part(m, sd[2], sd[1], col, mat)
			if budgetLeft() then
				battlement(m, sd[1].Position.X, h + 0.6, sd[1].Position.Z, sd[2].X, sd[2].Z, col, sd[3])
			end
		end
	end
	-- воротная башня по центру южной стены (корпус и ворота — core; зубцы и факелы — декор)
	part(m, Vector3.new(6.5, h + 2.4, 3.0), CFrame.new(cx, (h + 2.4) / 2, cz + R), col, mat)
	part(m, Vector3.new(3.0, h * 0.7, 0.4), CFrame.new(cx, h * 0.35, cz + R + 1.3), WOOD_D, Enum.Material.Wood)
	if budgetLeft() then
		battlement(m, cx, h + 3.0, cz + R, 6.5, 3.0, col, true)
		torch(m, cx - 2.4, h, cz + R + 1.6, cx)
		torch(m, cx + 2.4, h, cz + R + 1.6, cz)
	end
	if tl > 0 then
		local th = 6 + tl * 1.1
		for _, sx in ipairs({ -1, 1 }) do
			for _, sz in ipairs({ -1, 1 }) do
				local px, pz = cx + sx * 33, cz + sz * 33
				cyl(m, 2.2, th, px, th / 2, pz, Color3.fromRGB(236, 230, 220), Enum.Material.SmoothPlastic)
				battlement(m, px, th + 1.0, pz, 4.4, 4.4, Color3.fromRGB(236, 230, 220), true)
				cone(m, 2.4, 1.8, px, th + 1.4, pz, rgb(Config.Buildings.tower.roof), Enum.Material.SmoothPlastic)
				flag(m, px, th + 3.2, pz, rgb(Config.Buildings.tower.roof), sx + sz)
			end
		end
	end
end

local function citySig(c)
	local parts = { c.wall, c.tower, c.hall }
	for _, b in ipairs(c.blds) do
		parts[#parts + 1] = b.t .. b.lv .. (b.to ~= b.lv and "*" or "")
	end
	return table.concat(parts, "|")
end

-- Стройплощадка: леса, перекрестные распорки и фундамент вместо здания, пока оно строится (уровень 0)
local function buildSite(m, x, z)
	part(m, Vector3.new(4.2, 0.5, 4.2), CFrame.new(x, 0.5, z), SAND, Enum.Material.Sand)
	part(m, Vector3.new(3.0, 0.9, 3.0), CFrame.new(x, 0.95, z), STONE, Enum.Material.Concrete)
	for _, o in ipairs({ { -1.8, -1.8 }, { 1.8, -1.8 }, { -1.8, 1.8 }, { 1.8, 1.8 } }) do
		part(m, Vector3.new(0.3, 4.4, 0.3), CFrame.new(x + o[1], 2.6, z + o[2]), WOOD, Enum.Material.Wood)
	end
	if not lowDetail() then
		part(m, Vector3.new(3.8, 0.22, 0.22), CFrame.new(x, 3.3, z - 1.8) * CFrame.Angles(0, 0, 0.48), WOOD_D, Enum.Material.Wood)
		part(m, Vector3.new(3.8, 0.22, 0.22), CFrame.new(x, 3.3, z + 1.8) * CFrame.Angles(0, 0, -0.48), WOOD_D, Enum.Material.Wood)
	end
end

-- Системное масштабирование Low-Poly модели вокруг (ox, 0, oz) без лишних Part и без смещения игровых координат
local function scaleModelAround(m, ox, oz, s)
	if not m or s == 1 then return end
	local function walk(parent)
		for _, ch in ipairs(parent:GetChildren()) do
			if ch:IsA("BasePart") then
				local sz = ch.Size
				local cf = ch.CFrame
				local p = cf.Position
				ch.Size = Vector3.new(sz.X * s, sz.Y * s, sz.Z * s)
				local okRot, rot = pcall(function() return cf - p end)
				local np = CFrame.new(ox + (p.X - ox) * s, p.Y * s, oz + (p.Z - oz) * s)
				ch.CFrame = (okRot and rot) and (np * rot) or np
			elseif ch.GetChildren then
				walk(ch)
			end
		end
	end
	pcall(walk, m)
end

local function buildCity(it, c)
	local m = it.model
	clearItem(it)
	local team = Config.Palette[c.color] or Config.Palette[1]
	part(m, Vector3.new(68, 0.4, 68), CFrame.new(c.x, 0.2, c.z), Color3.fromRGB(116, 208, 86), Enum.Material.SmoothPlastic)
	part(m, Vector3.new(13, 0.45, 13), CFrame.new(c.x, 0.42, c.z), Color3.fromRGB(236, 226, 204), Enum.Material.Cobblestone)
	local changed = {}
	for _, b in ipairs(c.blds) do
		if type(b.s) == "number" then
			local i = (b.s - 1) % 5 - 2
			local j = math.floor((b.s - 1) / 5) - 2
			local fn = BUILDERS[b.t]
			if fn then
				local bm = Instance.new("Model")
				bm.Name = b.t
				bm:SetAttribute("Bld", b.t)
				bm:SetAttribute("Key", m:GetAttribute("Key"))
				bm.Parent = m
				local bx, bz = c.x + i * 10, c.z + j * 10
				if b.lv == 0 then
					buildSite(bm, bx, bz)
					local hb = CFrame.new(bx + 1.2, 5.4, bz - 1.4)
					local hp = part(bm, Vector3.new(0.4, 0.4, 2.2), hb, Color3.fromRGB(90, 90, 96), Enum.Material.Metal)
					if hp then
						hammers[#hammers + 1] = { part = hp, base = hb, ph = (c.x + c.z) * 0.37 }
					end
				else
					fn(bm, bx, bz, b.lv, team)
				end
				if it.lastLv[b.t] ~= nil and b.lv > it.lastLv[b.t] then
					changed[#changed + 1] = { model = bm, lv = b.lv }
				end
				it.lastLv[b.t] = b.lv
			end
		end
	end
	buildWalls(m, c.x, c.z, c.wall, c.tower, it)
	-- Визуальное состояние повреждений: проломы и завалы у стен/ратуши при осаде
	if c.wallMax and c.wallMax > 0 and c.wallHp < c.wallMax * 0.55 then
		part(m, Vector3.new(3.6, 1.1, 2.2), CFrame.new(c.x + 12, 0.55, c.z + 25), Color3.fromRGB(96, 90, 84), Enum.Material.Slate)
		part(m, Vector3.new(2.2, 0.9, 2.0), CFrame.new(c.x - 14, 0.45, c.z - 25), Color3.fromRGB(108, 102, 94), Enum.Material.Slate)
		if curPreset().lights ~= false then
			part(m, Vector3.new(1.0, 0.9, 1.0), CFrame.new(c.x + 12, 1.35, c.z + 25), Color3.fromRGB(255, 118, 36), Enum.Material.Neon, Enum.PartType.Ball)
		end
	end
	if c.hallMax and c.hallMax > 0 and c.hallHp < c.hallMax * 0.65 then
		part(m, Vector3.new(2.4, 0.8, 2.4), CFrame.new(c.x - 4.8, 0.8, c.z + 4.8), Color3.fromRGB(64, 58, 56), Enum.Material.Slate)
	end
	flag(m, c.x + 5.5, 1, c.z - 5.5, rgb(team), 0.5)
	scaleModelAround(m, c.x, c.z, 1.30)
	return changed
end

local function buildCamp(it, c)
	local m = it.model
	clearItem(it)
	for k = 1, 5 do
		local a = k / 5 * math.pi * 2
		local x, z = c.x + math.cos(a) * 5, c.z + math.sin(a) * 5
		part(m, Vector3.new(3.2, 2.4, 3.2), CFrame.new(x, 1.2, z) * CFrame.Angles(0, -a, 0), Color3.fromRGB(244, 218, 168), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(3.8, 0.6, 3.8), CFrame.new(x, 2.7, z) * CFrame.Angles(0, -a, 0), Color3.fromRGB(228, 84, 72), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(0.3, 1.4, 0.3), CFrame.new(x + 1.2, 2.4, z + 1.2), WOOD_D, Enum.Material.Wood)
	end
	part(m, Vector3.new(1.2, 2.8, 1.2), CFrame.new(c.x, 1.4, c.z), Color3.fromRGB(70, 50, 30), Enum.Material.Wood)
	flag(m, c.x, 2.8, c.z, Color3.fromRGB(143, 58, 46), c.x)
	torch(m, c.x + 1.5, 0, c.z + 2.5, c.x)
	if c.wall > 0 then
		for k = 0, 11 do
			local a = k / 12 * math.pi * 2
			part(m, Vector3.new(0.6, 2.2, 0.6), CFrame.new(c.x + math.cos(a) * 11, 1.1, c.z + math.sin(a) * 11), Color3.fromRGB(120, 85, 50), Enum.Material.Wood)
		end
	end
	local fire = part(m, Vector3.new(1.2, 1.0, 1.2), CFrame.new(c.x - 1.0, 0.6, c.z - 1.2), Color3.fromRGB(255, 120, 40), Enum.Material.Neon, Enum.PartType.Ball)
	if fire and curPreset().lights ~= false then
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 150, 60)
		light.Range = 16
		light.Parent = fire
		lights[#lights + 1] = { light = light, ph = c.x * 0.01 }
	end
	scaleModelAround(m, c.x, c.z, 1.36)
end

-- Региональная крепость: яркий стилизованный донжон со светлыми стенами и башнями цвета владельца
local function buildPost(it, c, teamCol)
	local m = it.model
	clearItem(it)
	local stone = Color3.fromRGB(242, 236, 224)
	local h = 7 + math.min(c.lv, 12) * 0.4
	part(m, Vector3.new(16, 1.2, 16), CFrame.new(c.x, 0.6, c.z), Color3.fromRGB(226, 212, 186), Enum.Material.Cobblestone)
	cyl(m, 5, h, c.x, h / 2 + 0.6, c.z, stone, Enum.Material.SmoothPlastic)
	cone(m, 5.6, 3, c.x, h + 0.6, c.z, teamCol, Enum.Material.SmoothPlastic)
	for _, o in ipairs({ { -6, -6 }, { 6, -6 }, { -6, 6 }, { 6, 6 } }) do
		cyl(m, 1.6, h * 0.7, c.x + o[1], h * 0.35 + 0.6, c.z + o[2], stone, Enum.Material.SmoothPlastic)
		cone(m, 2.2, 1.8, c.x + o[1], h * 0.7 + 0.6, c.z + o[2], teamCol, Enum.Material.SmoothPlastic)
	end
	battlement(m, c.x, h + 0.8, c.z, 12, 12, stone, true)
	flag(m, c.x, h + 3.2, c.z, teamCol, c.x)
	if c.wall > 0 then
		for k = 0, 9 do
			local a = k / 10 * math.pi * 2
			part(m, Vector3.new(0.6, 2.4, 0.6), CFrame.new(c.x + math.cos(a) * 9, 1.2, c.z + math.sin(a) * 9), Color3.fromRGB(214, 198, 174), Enum.Material.SmoothPlastic)
		end
	end
	torch(m, c.x + 3, 0.6, c.z + 3, c.x)
	scaleModelAround(m, c.x, c.z, 1.38)
end

-- Маркер региона: полупрозрачная плита цветом владельца и четыре угловых столба
local REGION_SPAN = Config.MapSize * Config.Tile / (Config.RegionGrid or 3)
local function buildRegion(it, r, col)
	local m = it.model
	clearItem(it)
	local plate = part(m, Vector3.new(REGION_SPAN, 0.3, REGION_SPAN), CFrame.new(r.cx, 0.7, r.cz), col, Enum.Material.SmoothPlastic)
	if plate then
		plate.Transparency = 0.72
	end
	for _, o in ipairs({ { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }) do
		cyl(m, 0.8, 6, r.cx + o[1] * REGION_SPAN / 2, 3, r.cz + o[2] * REGION_SPAN / 2, col, Enum.Material.Neon)
	end
end

local function buildFort(it, f)
	local m = it.model
	clearItem(it)
	-- Грандиозный мультяшный фэнтези-дворец Цитадели: белоснежный камень, королевский кобальт и золото
	local stone = Color3.fromRGB(246, 240, 230)
	local dark = Color3.fromRGB(214, 206, 224)
	local roof = Color3.fromRGB(48, 124, 248)
	local accentRoof = Color3.fromRGB(238, 72, 92)
	local goldTrim = Color3.fromRGB(255, 210, 72)
	local hgt = 7 + math.min(f.lv, 15) * 0.4
	-- Заметный светлый подиум с золотой окантовкой, чтобы Цитадель читалась с любого расстояния
	part(m, Vector3.new(46, 0.7, 46), CFrame.new(f.x, 0.35, f.z), Color3.fromRGB(238, 228, 208), Enum.Material.Cobblestone)
	for _, s in ipairs({ { 0, 23.2, 46.8, 0.6 }, { 0, -23.2, 46.8, 0.6 }, { 23.2, 0, 0.6, 46.8 }, { -23.2, 0, 0.6, 46.8 } }) do
		part(m, Vector3.new(s[3], 0.85, s[4]), CFrame.new(f.x + s[1], 0.45, f.z + s[2]), goldTrim, Enum.Material.Metal)
	end
	part(m, Vector3.new(40, hgt, 40), CFrame.new(f.x, hgt / 2, f.z), stone, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(24, 16, 24), CFrame.new(f.x, hgt + 8, f.z), dark, Enum.Material.SmoothPlastic)
	cone(m, 14, 6, f.x, hgt + 16.5, f.z, accentRoof, Enum.Material.SmoothPlastic)
	-- Золотой маяк-навершие над центральной башней
	part(m, Vector3.new(2.2, 2.2, 2.2), CFrame.new(f.x, hgt + 20.6, f.z) * CFrame.Angles(0, math.pi / 4, 0), goldTrim, Enum.Material.Neon)
	battlement(m, f.x, hgt + 0.9, f.z + 20.6, 40, 1.2, stone, true)
	flag(m, f.x, hgt + 17, f.z, accentRoof, 1.1)
	for _, sx in ipairs({ -1, 1 }) do
		for _, sz in ipairs({ -1, 1 }) do
			local px, pz = f.x + sx * 19, f.z + sz * 19
			cyl(m, 3.6, hgt + 12, px, (hgt + 12) / 2, pz, stone, Enum.Material.SmoothPlastic)
			cone(m, 4.4, 4.0, px, hgt + 13, pz, roof, Enum.Material.SmoothPlastic)
			torch(m, px + 3.5, hgt + 6, pz, px)
			flag(m, px, hgt + 17.5, pz, goldTrim, sx + sz)
		end
	end
	-- ворота с золотой решёткой
	part(m, Vector3.new(6.0, 7.0, 1.0), CFrame.new(f.x, 3.6, f.z + 20.4), Color3.fromRGB(132, 92, 58), Enum.Material.SmoothPlastic)
	for k = -2, 2 do
		part(m, Vector3.new(0.25, 6.0, 0.25), CFrame.new(f.x + k * 1.3, 3.6, f.z + 21.0), goldTrim, Enum.Material.Metal)
	end
	if f.wall > 0 then
		local h = 4
		for _, s in ipairs({ { 0, 19 }, { 0, -19 }, { 19, 0 }, { -19, 0 } }) do
			local size = s[1] ~= 0 and Vector3.new(0.8, h, 38) or Vector3.new(38, h, 0.8)
			part(m, size, CFrame.new(f.x + s[1], h / 2 + 0.2, f.z + s[2]), stone, Enum.Material.SmoothPlastic)
		end
	end
	scaleModelAround(m, f.x, f.z, 1.42)
end

local NODE_BUILDERS = {
	food = function(m, x, z, col)
		part(m, Vector3.new(6.5, 0.4, 6.5), CFrame.new(x, 0.4, z), Color3.fromRGB(142, 212, 92), Enum.Material.SmoothPlastic)
		for r = 0, 2 do
			for k = 0, 3 do
				part(m, Vector3.new(1.05, 1.15, 1.05), CFrame.new(x - 2.0 + k * 1.3, 0.85, z - 1.6 + r * 1.3), Color3.fromRGB(252, 212, 68), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
			end
		end
		part(m, Vector3.new(2.2, 1.6, 2.2), CFrame.new(x + 1.8, 1.0, z + 1.6), Color3.fromRGB(246, 232, 206), Enum.Material.SmoothPlastic)
		cone(m, 1.7, 1.0, x + 1.8, 2.0, z + 1.6, Color3.fromRGB(238, 72, 74), Enum.Material.SmoothPlastic)
	end,
	wood = function(m, x, z, col)
		part(m, Vector3.new(6.5, 0.4, 6.5), CFrame.new(x, 0.4, z), Color3.fromRGB(122, 198, 86), Enum.Material.SmoothPlastic)
		for k = 0, 2 do
			cyl(m, 0.6, 3.6, x - 1.6, 0.9 + k * 1.0, z + 1.4, WOOD, Enum.Material.SmoothPlastic)
		end
		for _, o in ipairs({ { 1.8, -1.6, 1.2 }, { 2.4, 0.6, 0.9 } }) do
			cyl(m, 0.72, 2.2, x + o[1], 2.5, z + o[2], Color3.fromRGB(82, 198, 86), Enum.Material.SmoothPlastic)
			cyl(m, 0.24, 1.8, x + o[1], 0.9, z + o[2], WOOD_D, Enum.Material.SmoothPlastic)
		end
		part(m, Vector3.new(2.6, 0.5, 0.5), CFrame.new(x - 0.4, 0.6, z - 1.9), WOOD, Enum.Material.SmoothPlastic)
	end,
	stone = function(m, x, z, col)
		part(m, Vector3.new(6.5, 0.4, 6.5), CFrame.new(x, 0.4, z), Color3.fromRGB(198, 192, 184), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(2.4, 1.8, 2.0), CFrame.new(x - 1.0, 1.1, z - 0.6) * CFrame.Angles(0, 0.4, 0), Color3.fromRGB(184, 190, 206), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(1.7, 1.3, 1.5), CFrame.new(x + 1.2, 0.9, z + 0.6) * CFrame.Angles(0, -0.5, 0), Color3.fromRGB(214, 220, 232), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(1.0, 0.8, 1.0), CFrame.new(x + 0.4, 0.6, z + 1.8), Color3.fromRGB(168, 174, 192), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(1.4, 0.6, 1.0), CFrame.new(x - 2.2, 0.6, z + 1.6), WOOD, Enum.Material.SmoothPlastic)
	end,
	gold = function(m, x, z, col)
		part(m, Vector3.new(6.5, 0.4, 6.5), CFrame.new(x, 0.4, z), Color3.fromRGB(238, 212, 148), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(2.6, 2.0, 2.2), CFrame.new(x - 0.8, 1.2, z - 0.4), Color3.fromRGB(166, 150, 134), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(1.4, 1.6, 0.4), CFrame.new(x - 0.8, 1.0, z + 0.8), Color3.fromRGB(64, 52, 46), Enum.Material.SmoothPlastic)
		for _, o in ipairs({ { 1.6, 0.85, 1.4 }, { 2.2, 0.75, -0.6 }, { 0.9, 0.8, 2.0 }, { -2.0, 0.75, 1.2 } }) do
			part(m, Vector3.new(0.65, 0.65, 0.65), CFrame.new(x + o[1], o[2], z + o[3]) * CFrame.Angles(0.5, 0.4, 0), Color3.fromRGB(255, 216, 56), Enum.Material.Neon)
		end
	end,
}

local function buildNode(it, nd)
	local m = it.model
	clearItem(it)
	local col = rgb(Config.ResColor[nd.t])
	if nd.a <= 0 then
		col = Color3.fromRGB(110, 110, 116)
	end
	local fn = NODE_BUILDERS[nd.t]
	if fn then
		fn(m, nd.x, nd.z, col)
	end
	if nd.a > 0 then
		local glowCol = nd.tier == "rare" and Color3.fromRGB(255, 112, 244) or (nd.tier == "rich" and Color3.fromRGB(255, 224, 68) or col)
		local sz = nd.tier == "rare" and 1.85 or (nd.tier == "rich" and 1.55 or 1.2)
		part(m, Vector3.new(sz, sz, sz), CFrame.new(nd.x, 3.6, nd.z), glowCol, Enum.Material.Neon, Enum.PartType.Ball)
	end
	scaleModelAround(m, nd.x, nd.z, 1.34)
end

---------------------------------------------------------------- 6.5.2: КРУПНЫЕ ШТАБЫ, ФЛАГИ, АЛТАРИ, ОСОБЫЕ ТОЧКИ, ПОЛЕВЫЕ БОИ

local function buildHq(it, hq, teamCol)
	local m = it.model
	clearItem(it)
	local col = hq.active and teamCol or Color3.fromRGB(150, 154, 162)
	local stone = Color3.fromRGB(248, 242, 230)
	local goldTrim = Color3.fromRGB(246, 204, 68)
	-- Граница территории строго соответствует серверному радиусу hq.r
	local ringP = part(m, Vector3.new(hq.r * 2, 0.28, hq.r * 2), CFrame.new(hq.x, 0.35, hq.z), col, Enum.Material.SmoothPlastic, Enum.PartType.Cylinder)
	if ringP then
		ringP.CFrame = CFrame.new(hq.x, 0.35, hq.z) * CFrame.Angles(0, 0, math.pi / 2)
		ringP.Transparency = 0.85
	end
	-- Крупный штаб альянса (+40% масштаб, башни по углам, золотой герб, большое знамя)
	part(m, Vector3.new(15.5, 2.0, 15.5), CFrame.new(hq.x, 1.0, hq.z), Color3.fromRGB(234, 224, 206), Enum.Material.SmoothPlastic)
	part(m, Vector3.new(11.0, 8.2, 11.0), CFrame.new(hq.x, 5.8, hq.z), stone, Enum.Material.SmoothPlastic)
	cone(m, 8.4, 5.4, hq.x, 12.2, hq.z, col, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(3.2, 4.0, 0.6), CFrame.new(hq.x, 4.2, hq.z + 5.6), goldTrim, Enum.Material.Metal)
	for _, ox in ipairs({ -5.6, 5.6 }) do
		for _, oz in ipairs({ -5.6, 5.6 }) do
			cyl(m, 1.7, 9.4, hq.x + ox, 5.2, hq.z + oz, stone, Enum.Material.SmoothPlastic)
			cone(m, 2.2, 2.6, hq.x + ox, 10.6, hq.z + oz, col, Enum.Material.SmoothPlastic)
		end
	end
	flag(m, hq.x, 15.8, hq.z, col, hq.id)
	if hq.burning then
		part(m, Vector3.new(3.4, 3.4, 3.4), CFrame.new(hq.x, 10.8, hq.z + 3.8), Color3.fromRGB(255, 118, 36), Enum.Material.Neon, Enum.PartType.Ball)
	end
end

local function buildFlag(it, fl, teamCol)
	local m = it.model
	clearItem(it)
	local col = fl.active and teamCol or Color3.fromRGB(142, 146, 156)
	-- Граница территории строго соответствует серверному радиусу fl.r
	local ringP = part(m, Vector3.new(fl.r * 2, 0.22, fl.r * 2), CFrame.new(fl.x, 0.3, fl.z), col, Enum.Material.SmoothPlastic)
	if ringP then
		ringP.Transparency = 0.88
	end
	-- Выразительное знамя альянса (+42% высота, широкий постамент, широкое полотно)
	part(m, Vector3.new(6.4, 1.6, 6.4), CFrame.new(fl.x, 0.8, fl.z), Color3.fromRGB(242, 234, 218), Enum.Material.SmoothPlastic)
	part(m, Vector3.new(4.4, 1.0, 4.4), CFrame.new(fl.x, 2.0, fl.z), Color3.fromRGB(224, 214, 194), Enum.Material.SmoothPlastic)
	cyl(m, 0.65, 14.2, fl.x, 8.8, fl.z, WOOD_D, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(6.2, 3.8, 0.38), CFrame.new(fl.x + 3.1, 13.6, fl.z), col, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(1.5, 1.5, 1.5), CFrame.new(fl.x, 16.4, fl.z), Color3.fromRGB(255, 214, 72), Enum.Material.Neon, Enum.PartType.Ball)
	if fl.burning then
		part(m, Vector3.new(2.8, 2.8, 2.8), CFrame.new(fl.x, 6.2, fl.z), Color3.fromRGB(255, 112, 32), Enum.Material.Neon, Enum.PartType.Ball)
	end
end

local function buildAllyNode(it, an)
	local m = it.model
	clearItem(it)
	local col = rgb(Config.ResColor[an.t] or { 255, 210, 68 })
	part(m, Vector3.new(12.2, 1.3, 12.2), CFrame.new(an.x, 0.65, an.z), Color3.fromRGB(246, 238, 214), Enum.Material.SmoothPlastic)
	part(m, Vector3.new(8.2, 0.9, 8.2), CFrame.new(an.x, 1.65, an.z), Color3.fromRGB(230, 220, 198), Enum.Material.SmoothPlastic)
	cyl(m, 3.4, 5.2, an.x, 4.2, an.z, col, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(2.8, 2.8, 2.8), CFrame.new(an.x, 8.2, an.z) * CFrame.Angles(0.5, 0.7, 0), Color3.fromRGB(255, 218, 72), Enum.Material.Neon)
end

local function buildAltar(it, al)
	local m = it.model
	clearItem(it)
	local col = rgb(type(al.color) == "table" and al.color or (Config.Palette[al.color] or { 250, 198, 62 }))
	local ownerCol = al.ownerAlly ~= 0 and Color3.fromRGB(110, 224, 152) or col
	local stone = Color3.fromRGB(248, 244, 234)
	local trim = Color3.fromRGB(224, 208, 178)
	-- Монументальный храм-алтарь (крупный силуэт, двухъярусный подиум, 4 колоннады, перемычки)
	local aura = part(m, Vector3.new(54, 0.4, 54), CFrame.new(al.x, 0.35, al.z), ownerCol, Enum.Material.SmoothPlastic)
	if aura then
		aura.Transparency = 0.72
	end
	part(m, Vector3.new(36, 3.0, 36), CFrame.new(al.x, 1.5, al.z), stone, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(25, 2.4, 25), CFrame.new(al.x, 4.1, al.z), trim, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(16, 1.4, 16), CFrame.new(al.x, 5.9, al.z), ownerCol, Enum.Material.SmoothPlastic)
	for _, ox in ipairs({ -9.8, 9.8 }) do
		for _, oz in ipairs({ -9.8, 9.8 }) do
			cyl(m, 1.8, 13.5, al.x + ox, 11.2, al.z + oz, stone, Enum.Material.SmoothPlastic)
			part(m, Vector3.new(3.8, 1.5, 3.8), CFrame.new(al.x + ox, 18.2, al.z + oz), trim, Enum.Material.SmoothPlastic)
			part(m, Vector3.new(2.2, 2.2, 2.2), CFrame.new(al.x + ox, 19.9, al.z + oz), ownerCol, Enum.Material.Neon, Enum.PartType.Ball)
		end
	end
	-- Уникальный гигантский символ каждого из 4 алтарей (отлично читается с любого ракурса)
	if al.id == "abundance" then
		cyl(m, 3.2, 16.5, al.x, 12.6, al.z, WOOD, Enum.Material.SmoothPlastic)
		part(m, Vector3.new(17.5, 13.5, 17.5), CFrame.new(al.x, 22.8, al.z), col, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(11.0, 8.8, 11.0), CFrame.new(al.x + 5.2, 20.2, al.z - 4.0), Color3.fromRGB(112, 232, 136), Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(4.8, 4.8, 4.8), CFrame.new(al.x, 30.8, al.z), Color3.fromRGB(168, 255, 186), Enum.Material.Neon, Enum.PartType.Ball)
	elseif al.id == "war" then
		part(m, Vector3.new(8.2, 27.0, 8.2), CFrame.new(al.x, 17.5, al.z) * CFrame.Angles(0, math.pi / 4, 0), col, Enum.Material.SmoothPlastic)
		part(m, Vector3.new(16.0, 2.8, 3.2), CFrame.new(al.x, 19.5, al.z) * CFrame.Angles(0, math.pi / 4, 0), Color3.fromRGB(255, 198, 68), Enum.Material.SmoothPlastic)
		part(m, Vector3.new(5.0, 5.0, 5.0), CFrame.new(al.x, 32.8, al.z), Color3.fromRGB(255, 198, 68), Enum.Material.Neon, Enum.PartType.Ball)
	elseif al.id == "ward" then
		cyl(m, 9.2, 13.5, al.x, 11.2, al.z, stone, Enum.Material.SmoothPlastic)
		part(m, Vector3.new(16.0, 11.5, 16.0), CFrame.new(al.x, 20.6, al.z), col, Enum.Material.SmoothPlastic, Enum.PartType.Ball)
		part(m, Vector3.new(4.8, 4.8, 4.8), CFrame.new(al.x, 28.4, al.z), Color3.fromRGB(132, 206, 255), Enum.Material.Neon, Enum.PartType.Ball)
	else
		cyl(m, 5.6, 21.5, al.x, 14.5, al.z, stone, Enum.Material.SmoothPlastic)
		cone(m, 9.2, 10.5, al.x, 27.8, al.z, col, Enum.Material.SmoothPlastic)
		part(m, Vector3.new(5.4, 5.4, 5.4), CFrame.new(al.x, 35.0, al.z), Color3.fromRGB(255, 224, 84), Enum.Material.Neon, Enum.PartType.Ball)
	end
end

-- Монументальные стратегические врата Tarveld30:
--   T1 — укреплённая пограничная застава, T2 — каменная двойная башня, T3 — цитадельные врата с 4 шпилями.
-- Визуально отражают состояние: guard (закрыто), capturing (янтарный маяк), contested (красный маяк), owned (открытая арка + цвет альянса + гарнизон).
local function buildGate(it, g)
	local m = it.model
	clearItem(it)
	local tier = g.tier or 1
	local isOwned = (g.ownerAlly or 0) ~= 0
	local isContested = g.contested == true or g.state == "contested"
	local isCapturing = g.state == "capturing"
	local hasGarrison = (g.garrison or 0) > 0
	local stone = tier == 3 and Color3.fromRGB(242, 232, 210) or (tier == 2 and Color3.fromRGB(172, 174, 192) or Color3.fromRGB(162, 140, 114))
	local trim = tier == 3 and Color3.fromRGB(248, 206, 86) or (tier == 2 and Color3.fromRGB(218, 214, 226) or Color3.fromRGB(118, 92, 68))
	local accent = isContested and Color3.fromRGB(246, 72, 68)
		or (isCapturing and Color3.fromRGB(255, 198, 56)
		or (isOwned and rgb(Config.Palette[((g.ownerAlly - 1) % #Config.Palette) + 1] or { 96, 214, 132 })
		or (tier == 3 and Color3.fromRGB(248, 198, 62) or (tier == 2 and Color3.fromRGB(236, 132, 62) or Color3.fromRGB(218, 166, 78)))))
	local h = tier == 3 and 24 or (tier == 2 and 19 or 14)
	local span = tier == 3 and 13.5 or (tier == 2 and 11.8 or 10.5)
	local ang = math.rad(g.angle or 0)
	local rot = (g.kind == "inner" or g.kind == "crater") and (-ang + math.pi * 0.5) or (-ang)
	local base = CFrame.new(g.x, 0, g.z) * CFrame.Angles(0, rot, 0)
	-- Каменный фундамент-порог + парные фортификационные башни + зубчатый парапет
	part(m, Vector3.new(span * 2 + 12, 1.4, 8.2), base * CFrame.new(0, 0.7, 0), stone, Enum.Material.Slate)
	part(m, Vector3.new(6.2, h, 6.2), base * CFrame.new(-span, h * 0.5, 0), stone, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(6.2, h, 6.2), base * CFrame.new(span, h * 0.5, 0), stone, Enum.Material.SmoothPlastic)
	-- Кровли/навершия башен
	part(m, Vector3.new(7.4, 2.4, 7.4), base * CFrame.new(-span, h + 1.0, 0), accent, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(7.4, 2.4, 7.4), base * CFrame.new(span, h + 1.0, 0), accent, Enum.Material.SmoothPlastic)
	-- Перемычка-арка и верхний щит
	part(m, Vector3.new(span * 2 + 6.4, 4.4, 5.8), base * CFrame.new(0, h - 1.4, 0), stone, Enum.Material.SmoothPlastic)
	part(m, Vector3.new(span * 2 + 7.0, 1.2, 6.4), base * CFrame.new(0, h + 1.2, 0), trim, Enum.Material.SmoothPlastic)
	-- Полотно ворот: закрытая решётка (guard/contested), приподнятое (capturing), открытая арка (owned)
	local gateClosed = (g.guard or 0) > 0 or (not isOwned and not isCapturing)
	local gateH = gateClosed and (h - 4.4) or (isCapturing and ((h - 4.4) * 0.5) or 2.4)
	local gateY = gateClosed and (gateH * 0.5 + 0.6) or (isCapturing and (h - 4.4 - gateH * 0.5) or (h - 4.6))
	part(m, Vector3.new(span * 2 - 5.4, gateH, 1.6), base * CFrame.new(0, gateY, 0), gateClosed and Color3.fromRGB(92, 62, 42) or accent, Enum.Material.SmoothPlastic)
	-- Центральный маяк состояния (отчётливо виден с высоты стратегии)
	part(m, Vector3.new(4.6, 4.6, 4.6), base * CFrame.new(0, h + 4.2, 0), accent, (isOwned and not isContested and not isCapturing) and Enum.Material.SmoothPlastic or Enum.Material.Neon, Enum.PartType.Ball)
	if hasGarrison then
		-- Выносные знамёна гарнизона, сигнализирующие о реальных защитниках внутри
		part(m, Vector3.new(1.8, 5.2, 1.2), base * CFrame.new(-span + 4.2, 6.2, 3.6), accent, Enum.Material.SmoothPlastic)
		part(m, Vector3.new(1.8, 5.2, 1.2), base * CFrame.new(span - 4.2, 6.2, 3.6), accent, Enum.Material.SmoothPlastic)
	end
	if tier >= 3 then
		-- Золотые шпили цитадельных врат T3
		cone(m, 3.2, 7.6, (base * CFrame.new(-span, h + 5.8, 0)).X, h + 5.8, (base * CFrame.new(-span, h + 5.8, 0)).Z, trim, Enum.Material.SmoothPlastic)
		cone(m, 3.2, 7.6, (base * CFrame.new(span, h + 5.8, 0)).X, h + 5.8, (base * CFrame.new(span, h + 5.8, 0)).Z, trim, Enum.Material.SmoothPlastic)
	end
end

local function buildFieldBattle(it, fb)
	local m = it.model
	clearItem(it)
	part(m, Vector3.new(14.5, 0.45, 14.5), CFrame.new(fb.x, 0.45, fb.z), Color3.fromRGB(255, 108, 72), Enum.Material.Neon)
	part(m, Vector3.new(1.3, 8.4, 1.3), CFrame.new(fb.x, 5.4, fb.z) * CFrame.Angles(0, 0, 0.65), Color3.fromRGB(255, 214, 74), Enum.Material.Neon)
	part(m, Vector3.new(1.3, 8.4, 1.3), CFrame.new(fb.x, 5.4, fb.z) * CFrame.Angles(0, 0, -0.65), Color3.fromRGB(255, 214, 74), Enum.Material.Neon)
end

---------------------------------------------------------------- ВОЙСКА И ОСАДНЫЕ МАШИНЫ

-- Пехотинец: ноги, доспех, шлем с плюмажем, щит, меч в руке (замах)
local function unitInf(m, x, z, tc, sw)
	local g = Instance.new("Model")
	g.Parent = m
	part(g, Vector3.new(0.34, 0.8, 0.34), CFrame.new(x - 0.16, 0.4, z), Color3.fromRGB(44, 40, 48), Enum.Material.Fabric)
	part(g, Vector3.new(0.34, 0.8, 0.34), CFrame.new(x + 0.16, 0.4, z), Color3.fromRGB(44, 40, 48), Enum.Material.Fabric)
	part(g, Vector3.new(0.92, 1.1, 0.62), CFrame.new(x, 1.35, z), tc, Enum.Material.Fabric)
	part(g, Vector3.new(1.0, 0.4, 0.7), CFrame.new(x, 1.75, z), IRON, Enum.Material.Metal)
	part(g, Vector3.new(0.78, 0.78, 0.78), CFrame.new(x, 2.3, z), SKIN)
	part(g, Vector3.new(0.9, 0.42, 0.9), CFrame.new(x, 2.62, z), IRON, Enum.Material.Metal)
	part(g, Vector3.new(0.18, 0.5, 0.18), CFrame.new(x, 2.95, z), Color3.fromRGB(200, 60, 50), Enum.Material.Fabric)
	part(g, Vector3.new(0.9, 1.2, 0.16), CFrame.new(x - 0.72, 1.4, z + 0.1), IRON, Enum.Material.Metal)
	part(g, Vector3.new(0.3, 0.9, 0.3), CFrame.new(x + 0.62, 1.5, z), tc, Enum.Material.Fabric)
	local sword = part(g, Vector3.new(0.14, 1.5, 0.14), CFrame.new(x + 0.86, 1.9, z), IRON, Enum.Material.Metal)
	part(g, Vector3.new(0.4, 0.12, 0.12), CFrame.new(x + 0.86, 1.2, z), WOOD_D, Enum.Material.Wood)
	scaleModelAround(g, x, z, 1.55) -- ~4.8 студа высотой с плюмажем
	if sw and sword then
		sw[#sw + 1] = { w = sword, base = sword.CFrame, ph = (x + z) * 0.9, kind = "inf" }
	end
	return g
end

-- Лучник: капюшон, лук из трёх частей, колчан на спине
local function unitArc(m, x, z, tc, sw)
	local g = Instance.new("Model")
	g.Parent = m
	part(g, Vector3.new(0.32, 0.8, 0.32), CFrame.new(x - 0.16, 0.4, z), Color3.fromRGB(52, 48, 44), Enum.Material.Fabric)
	part(g, Vector3.new(0.32, 0.8, 0.32), CFrame.new(x + 0.16, 0.4, z), Color3.fromRGB(52, 48, 44), Enum.Material.Fabric)
	part(g, Vector3.new(0.86, 1.1, 0.6), CFrame.new(x, 1.35, z), tc, Enum.Material.Fabric)
	part(g, Vector3.new(0.8, 0.8, 0.8), CFrame.new(x, 2.3, z), SKIN)
	part(g, Vector3.new(0.9, 0.3, 0.9), CFrame.new(x, 2.72, z), tc, Enum.Material.Fabric)
	part(g, Vector3.new(0.34, 0.9, 0.3), CFrame.new(x - 0.5, 1.7, z - 0.4), WOOD_D, Enum.Material.Wood)
	local bow = part(g, Vector3.new(0.14, 1.9, 0.14), CFrame.new(x + 0.78, 1.7, z + 0.25) * CFrame.Angles(0, 0, 0.12), WOOD, Enum.Material.Wood)
	part(g, Vector3.new(0.12, 1.7, 0.12), CFrame.new(x + 0.9, 1.7, z + 0.02), ROPE, Enum.Material.Fabric)
	part(g, Vector3.new(0.12, 1.7, 0.12), CFrame.new(x + 0.62, 1.72, z + 0.48), ROPE, Enum.Material.Fabric)
	scaleModelAround(g, x, z, 1.58) -- ~4.6 студа высотой
	if sw and bow then
		sw[#sw + 1] = { w = bow, base = bow.CFrame, ph = (x + z) * 0.9, kind = "arc" }
	end
	return g
end

-- Всадник: лошадь (корпус, шея, голова, грива, хвост, ноги) и седок с пикой
local function unitCav(m, x, z, tc, sw)
	local g = Instance.new("Model")
	g.Parent = m
	local coat = Color3.fromRGB(150, 100, 60)
	part(g, Vector3.new(1.8, 1.15, 2.7), CFrame.new(x, 1.55, z), coat, Enum.Material.Fabric)
	part(g, Vector3.new(0.95, 1.0, 1.0), CFrame.new(x, 2.35, z + 1.45), coat, Enum.Material.Fabric)
	part(g, Vector3.new(0.8, 0.7, 0.85), CFrame.new(x, 3.05, z + 2.05), coat, Enum.Material.Fabric)
	part(g, Vector3.new(0.3, 0.9, 0.5), CFrame.new(x, 2.6, z + 2.6), Color3.fromRGB(60, 44, 30), Enum.Material.Fabric)
	part(g, Vector3.new(0.3, 0.9, 0.35), CFrame.new(x, 1.7, z - 1.5), Color3.fromRGB(60, 44, 30), Enum.Material.Fabric)
	for _, o in ipairs({ { -0.6, -0.95 }, { 0.6, -0.95 }, { -0.6, 0.95 }, { 0.6, 0.95 } }) do
		part(g, Vector3.new(0.3, 1.1, 0.3), CFrame.new(x + o[1], 0.55, z + o[2]), WOOD_D, Enum.Material.Wood)
	end
	part(g, Vector3.new(0.8, 0.9, 0.8), CFrame.new(x, 2.55, z + 0.15), tc, Enum.Material.Fabric)
	part(g, Vector3.new(0.7, 0.7, 0.7), CFrame.new(x, 3.2, z + 0.15), SKIN)
	part(g, Vector3.new(0.8, 0.32, 0.8), CFrame.new(x, 3.5, z + 0.15), IRON, Enum.Material.Metal)
	local lance = part(g, Vector3.new(0.12, 0.12, 3.2), CFrame.new(x + 0.8, 2.9, z + 0.9), WOOD, Enum.Material.Wood)
	part(g, Vector3.new(0.26, 0.26, 0.5), CFrame.new(x + 0.8, 2.9, z + 2.5), IRON, Enum.Material.Metal)
	scaleModelAround(g, x, z, 1.48) -- ~5.4 студа всадник с пикой
	if sw and lance then
		sw[#sw + 1] = { w = lance, base = lance.CFrame, ph = (x + z) * 0.9, kind = "cav" }
	end
	return g
end

-- Катапульта: рама, колёса, рычаг с противовесом и камнем (рычаг анимируется)
local function unitSiege(m, x, z, tc, sw)
	local g = Instance.new("Model")
	g.Parent = m
	part(g, Vector3.new(2.6, 0.35, 3.2), CFrame.new(x, 0.95, z), WOOD_D, Enum.Material.Wood)
	part(g, Vector3.new(0.3, 0.8, 3.0), CFrame.new(x - 1.0, 1.5, z), WOOD_D, Enum.Material.Wood)
	part(g, Vector3.new(0.3, 0.8, 3.0), CFrame.new(x + 1.0, 1.5, z), WOOD_D, Enum.Material.Wood)
	for _, o in ipairs({ { -1.05, -1.15 }, { 1.05, -1.15 }, { -1.05, 1.15 }, { 1.05, 1.15 } }) do
		cyl(g, 0.5, 0.3, x + o[1], 0.55, z + o[2], WOOD_D, Enum.Material.Wood)
	end
	local arm = part(g, Vector3.new(0.3, 3.4, 0.3), CFrame.new(x, 2.0, z - 0.6) * CFrame.Angles(-0.85, 0, 0), WOOD, Enum.Material.Wood)
	part(g, Vector3.new(0.9, 0.9, 0.9), CFrame.new(x, 1.3, z + 1.0), STONE, Enum.Material.Slate)
	part(g, Vector3.new(0.22, 1.3, 0.22), CFrame.new(x, 1.7, z + 1.1), ROPE, Enum.Material.Fabric)
	scaleModelAround(g, x, z, 1.38)
	-- расчёт из двух бойцов
	unitInf(m, x - 3.0, z + 0.8, tc, sw)
	unitInf(m, x + 3.0, z - 0.6, tc, sw)
	if sw and arm then
		sw[#sw + 1] = { w = arm, base = arm.CFrame, ph = (x + z) * 0.7, kind = "siege" }
	end
	return g
end

-- Таран для штурма города: крытая повозка с бревном на цепях
local function siegeRam(m, x, z, tc)
	local g = Instance.new("Model")
	g.Parent = m
	part(g, Vector3.new(3.0, 0.3, 4.4), CFrame.new(x, 0.9, z), WOOD_D, Enum.Material.Wood)
	for _, o in ipairs({ { -1.3, -1.6 }, { 1.3, -1.6 }, { -1.3, 1.6 }, { 1.3, 1.6 } }) do
		cyl(g, 0.55, 0.3, x + o[1], 0.5, z + o[2], WOOD_D, Enum.Material.Wood)
	end
	part(g, Vector3.new(3.2, 0.25, 4.6), CFrame.new(x, 2.6, z) * CFrame.Angles(0, 0, 0), WOOD, Enum.Material.WoodPlanks)
	for _, o in ipairs({ { -1.4, -2.0 }, { 1.4, -2.0 }, { -1.4, 2.0 }, { 1.4, 2.0 } }) do
		part(g, Vector3.new(0.25, 1.8, 0.25), CFrame.new(x + o[1], 1.7, z + o[2]), WOOD_D, Enum.Material.Wood)
	end
	local log = part(g, Vector3.new(0.9, 0.9, 4.2), CFrame.new(x, 1.7, z) * CFrame.Angles(0, 0, math.pi / 2), WOOD, Enum.Material.Wood)
	part(g, Vector3.new(1.0, 1.0, 0.5), CFrame.new(x, 1.7, z + 2.2), IRON, Enum.Material.Metal)
	scaleModelAround(g, x, z, 1.38)
	if log then
		ramHits[#ramHits + 1] = { part = log, base = log.CFrame, ph = x * 0.3 }
	end
	unitInf(m, x - 3.2, z + 1.0, tc, nil)
	unitInf(m, x + 3.2, z - 1.0, tc, nil)
	return g
end

-- Осадная башня: многоярусная конструкция на колёсах
local function siegeTower(m, x, z, tc)
	local g = Instance.new("Model")
	g.Parent = m
	part(g, Vector3.new(3.4, 0.3, 4.4), CFrame.new(x, 0.9, z), WOOD_D, Enum.Material.Wood)
	for _, o in ipairs({ { -1.5, -1.7 }, { 1.5, -1.7 }, { -1.5, 1.7 }, { 1.5, 1.7 } }) do
		cyl(g, 0.6, 0.3, x + o[1], 0.5, z + o[2], WOOD_D, Enum.Material.Wood)
	end
	part(g, Vector3.new(3.2, 5.0, 4.2), CFrame.new(x, 3.5, z), WOOD, Enum.Material.WoodPlanks)
	part(g, Vector3.new(3.6, 0.3, 4.6), CFrame.new(x, 6.1, z), WOOD_D, Enum.Material.Wood)
	part(g, Vector3.new(3.6, 1.2, 0.3), CFrame.new(x, 6.8, z + 2.2), WOOD_D, Enum.Material.Wood)
	scaleModelAround(g, x, z, 1.35)
	unitArc(m, x, z + 1.4, tc, nil)
	unitInf(m, x, z - 1.4, tc, nil)
	return g
end

-- Отряд: смесь фигурок по составу, максимум UNITS_MAX фигурок (меньше в «низкой» графике)
-- Уникальная фигурка командира во главе отряда (плащ, наплечники, гребень, оружие по специализации)
local function unitCommander(m, x, z, tc, cmdId, sw)
	local g = Instance.new("Model")
	g.Parent = m
	local GOLD_TRIM = Color3.fromRGB(238, 196, 68)
	part(g, Vector3.new(0.42, 0.95, 0.42), CFrame.new(x - 0.2, 0.48, z), Color3.fromRGB(38, 34, 42), Enum.Material.Metal)
	part(g, Vector3.new(0.42, 0.95, 0.42), CFrame.new(x + 0.2, 0.48, z), Color3.fromRGB(38, 34, 42), Enum.Material.Metal)
	part(g, Vector3.new(1.2, 1.35, 0.78), CFrame.new(x, 1.62, z), tc, Enum.Material.Metal)
	part(g, Vector3.new(1.45, 0.36, 0.84), CFrame.new(x, 2.22, z), GOLD_TRIM, Enum.Material.Metal)
	part(g, Vector3.new(1.15, 1.6, 0.16), CFrame.new(x, 1.55, z - 0.48), tc, Enum.Material.Fabric)
	part(g, Vector3.new(0.88, 0.88, 0.88), CFrame.new(x, 2.75, z), SKIN)
	part(g, Vector3.new(1.0, 0.48, 1.0), CFrame.new(x, 3.12, z), GOLD_TRIM, Enum.Material.Metal)
	part(g, Vector3.new(0.22, 0.68, 0.56), CFrame.new(x, 3.55, z), Color3.fromRGB(210, 56, 52), Enum.Material.Fabric)
	local wep = nil
	if cmdId == "elara" then
		wep = part(g, Vector3.new(0.16, 2.4, 0.16), CFrame.new(x + 0.95, 2.0, z + 0.22), GOLD_TRIM, Enum.Material.Metal)
	elseif cmdId == "grom" then
		wep = part(g, Vector3.new(0.2, 2.4, 0.2), CFrame.new(x + 1.0, 2.1, z), WOOD_D, Enum.Material.Wood)
		part(g, Vector3.new(0.85, 0.72, 0.18), CFrame.new(x + 1.0, 3.0, z + 0.18), IRON, Enum.Material.Metal)
	elseif cmdId == "aurel" then
		wep = part(g, Vector3.new(0.16, 3.4, 0.16), CFrame.new(x + 0.95, 2.4, z), GOLD_TRIM, Enum.Material.Metal)
		part(g, Vector3.new(1.2, 0.8, 0.12), CFrame.new(x + 1.5, 3.7, z), tc, Enum.Material.Fabric)
	else
		wep = part(g, Vector3.new(0.18, 2.1, 0.18), CFrame.new(x + 1.02, 2.2, z), IRON, Enum.Material.Metal)
		part(g, Vector3.new(1.05, 1.45, 0.18), CFrame.new(x - 0.88, 1.7, z + 0.12), GOLD_TRIM, Enum.Material.Metal)
	end
	scaleModelAround(g, x, z, 1.55) -- ~6.1 студа героический командир с гребнем и плащом
	if sw and wep then
		sw[#sw + 1] = { w = wep, base = wep.CFrame, ph = 0.25, kind = "inf" }
	end
	return g
end

local UNITS_MAX = 8
local function buildArmy(it, tr, team, raid, kind, cmdId)
	local m = it.model
	clearItem(it)
	local total = tr.inf + tr.arc + tr.cav + tr.siege
	local cap = curPreset().units or UNITS_MAX
	local n = math.max(2, math.min(cap, math.floor(total / 12)))
	local bodyCol = raid and Color3.fromRGB(120, 25, 25) or team
	local kinds = {}
	local types = { { "inf", tr.inf }, { "arc", tr.arc }, { "cav", tr.cav }, { "siege", tr.siege } }
	for _, t in ipairs(types) do
		local k = total > 0 and math.floor(n * t[2] / total + 0.5) or 0
		for _ = 1, k do
			kinds[#kinds + 1] = t[1]
		end
	end
	while #kinds < n do
		kinds[#kinds + 1] = "inf"
	end
	local sw = {}
	if cmdId and cmdId ~= "" and not raid and not lowDetail() then
		unitCommander(m, 0, 2.8, bodyCol, cmdId, sw)
	end
	local builders = { inf = unitInf, arc = unitArc, cav = unitCav, siege = unitSiege }
	local col, row = 0, 0
	local siegeUsed = false
	for idx = 1, #kinds do
		local kk = kinds[idx]
		if kk == "siege" and not siegeUsed then
			siegeUsed = true
			-- осадная машина в центре: таран для штурма города, катапульта в остальных случаях
			if kind == "city" then
				siegeRam(m, 0, 2.2, bodyCol)
			else
				unitSiege(m, 0, 2.2, bodyCol, sw)
			end
		else
			local px = (col - 1.5) * 3.2
			local pz = -1.8 - row * 3.2
			builders[kk](m, px, pz, bodyCol, sw)
			col = col + 1
			if col > 3 then
				col = 0
				row = row + 1
			end
		end
	end
	part(m, Vector3.new(0.24, 7.2, 0.24), CFrame.new(0, 3.6, -4.0), WOOD_D, Enum.Material.Wood)
	local banner = part(m, Vector3.new(3.2, 2.0, 0.14), CFrame.new(1.6, 6.2, -4.0), team, Enum.Material.Fabric)
	it.swingers = sw
	it.banner = banner and { part = banner, base = banner.CFrame } or nil
	it.mode = it.mode or "out"
end

local function armySig(tr, team, raid, kind, cmdId)
	return string.format("%d/%d/%d/%d/%s/%s/%s/%s", math.floor(tr.inf / 4), math.floor(tr.arc / 4), math.floor(tr.cav / 4), math.floor(tr.siege / 4), tostring(team), tostring(raid), tostring(kind), tostring(cmdId or ""))
end

local function setLabel(it, text)
	if not it.tl then
		return
	end
	if it.tl.Text ~= text then
		it.tl.Text = text
	end
	it.tl.Parent.Enabled = App.settings.labels
end

local function applyWorldInternal(w)
	lastWorld = w
	seen = {}
	-- сколько объектов будет в мире: под их минимальные силуэты держится резерв бюджета
	local extra650 = #(w.hqs or {}) + #(w.flags or {}) + #(w.allyNodes or {}) + #(w.altars or {}) + #(w.fieldBattles or {})
	PB.setExpected(ledger, #w.cities + #w.camps + (w.fort and 1 or 0) + #w.nodes + #w.marches + #w.raids + #(w.regions or {}) + extra650)
	local me = App.me
	for _, c in ipairs(w.cities) do
		local key = "city:" .. c.uid
		local it = getItem(key, "city", c.x, c.z, 22)
		it.tx, it.tz = c.x, c.z
		local sig = citySig(c)
		if it.sig ~= sig then
			it.sig = sig
			local changed = buildCity(it, c)
			for _, ch in ipairs(changed) do
				lifts[#lifts + 1] = { model = ch.model, base = ch.model:GetPivot(), t = 0 }
				if me and c.uid == me.uid then
					Sfx.play("done", 0.8)
				end
			end
		end
		local war = #c.enemies > 0 and " ⚔" or ""
		local prot = c.protected and " 🛡" or ""
		setLabel(it, string.format('<b>%s</b>%s%s%s · Ратуша %d', c.name, c.tag ~= "" and (" [" .. c.tag .. "]") or "", war, prot, c.hall))
	end
	local regionOf = {}
	for _, r in ipairs(w.regions or {}) do
		regionOf[r.id] = r
	end
	for _, c in ipairs(w.camps) do
		local key = "camp:" .. c.id
		local it = getItem(key, "camp", c.x, c.z, c.post and 34 or 17)
		local owner = c.post and regionOf[c.region] or nil
		local ownerCol = (owner and owner.ownerColor ~= 0) and Config.Palette[owner.ownerColor] or nil
		local sig = c.lv .. ":" .. (c.wall > 0 and "w" or "n") .. (c.post and (":p" .. tostring(owner and owner.owner or 0)) or "")
		if it.sig ~= sig then
			it.sig = sig
			if c.post then
				buildPost(it, c, ownerCol and rgb(ownerCol) or Color3.fromRGB(150, 150, 160))
			else
				buildCamp(it, c)
			end
		end
		if c.post then
			local who = (owner and owner.owner ~= 0) and owner.ownerName or "нейтральна"
			setLabel(it, string.format("<b>Крепость региона %d</b> · %d · %s", c.region, c.n, who))
		else
			setLabel(it, string.format("Лагерь ур. %d · %d", c.lv, c.n))
		end
	end
	for _, r in ipairs(w.regions or {}) do
		local key = "region:" .. r.id
		local it = getItem(key, "region", r.cx, r.cz, 6)
		local col = (r.ownerColor ~= 0) and Config.Palette[r.ownerColor] or { 120, 120, 120 }
		local sig = tostring(r.owner) .. ":" .. tostring(r.ally)
		if it.sig ~= sig then
			it.sig = sig
			buildRegion(it, r, rgb(col))
		end
		local who = (r.owner == 0) and "нейтральный" or (r.ownerName .. (r.allyTag ~= "" and (" [" .. r.allyTag .. "]") or ""))
		setLabel(it, string.format("<b>Регион %d</b> · %s", r.id, who))
	end
	if w.fort then
		local f = w.fort
		local key = "fort:" .. f.id
		local it = getItem(key, "fort", f.x, f.z, 42)
		local sig = f.lv .. ":" .. (f.wall > 0 and "w" or "n")
		if it.sig ~= sig then
			it.sig = sig
			buildFort(it, f)
		end
		local pct = f.wallMax > 0 and math.floor(100 * f.wall / f.wallMax + 0.5) or 0
		setLabel(it, string.format("<b>Цитадель мира ур. %d</b> · %d · стена %d%%", f.lv, f.n, pct))
	end
	for _, nd in ipairs(w.nodes) do
		local key = "node:" .. nd.id
		local it = getItem(key, "node", nd.x, nd.z, 12)
		local sig = (nd.a > 0 and "a" or "d") .. ":" .. tostring(nd.tier or "common")
		if it.sig ~= sig then
			it.sig = sig
			buildNode(it, nd)
		end
		local tierTag = nd.tier == "rare" and " ★Редкий" or (nd.tier == "rich" and " ◆Богатый" or "")
		setLabel(it, string.format("%s%s %d", Config.ResName[nd.t] or Config.ResLetter[nd.t], tierTag, nd.a))
	end
	for _, hq in ipairs(w.hqs or {}) do
		local key = "hq:" .. hq.id
		local it = getItem(key, "hq", hq.x, hq.z, 24)
		local col = rgb(Config.Palette[hq.color] or Config.Palette[1])
		local sig = tostring(hq.active) .. ":" .. tostring(hq.burning) .. ":" .. tostring(hq.built)
		if it.sig ~= sig then
			it.sig = sig
			buildHq(it, hq, col)
		end
		setLabel(it, string.format("<b>Штаб альянса</b> · %d/%d HP%s", hq.hp, hq.maxHp, hq.burning and " 🔥" or ""))
	end
	for _, fl in ipairs(w.flags or {}) do
		local key = "flag:" .. fl.id
		local it = getItem(key, "flag", fl.x, fl.z, 21)
		local col = rgb(Config.Palette[fl.color] or Config.Palette[1])
		local sig = tostring(fl.active) .. ":" .. tostring(fl.burning) .. ":" .. tostring(fl.built)
		if it.sig ~= sig then
			it.sig = sig
			buildFlag(it, fl, col)
		end
		local st = not fl.built and ("Строится " .. fl.buildLeft .. "с") or (fl.active and "Активен" or "Отключён")
		setLabel(it, string.format("<b>Флаг</b> · %s · %d/%d%s", st, fl.hp, fl.maxHp, fl.burning and " 🔥" or ""))
	end
	for _, an in ipairs(w.allyNodes or {}) do
		local key = "anode:" .. an.id
		local it = getItem(key, "anode", an.x, an.z, 14)
		local sig = tostring(an.ownerAlly)
		if it.sig ~= sig then
			it.sig = sig
			buildAllyNode(it, an)
		end
		setLabel(it, string.format("<b>Точка альянса: %s</b> · +%d/мин", Config.ResName[an.t] or an.t, an.ratePerMin))
	end
	for _, al in ipairs(w.altars or {}) do
		local key = "altar:" .. al.id
		local it = getItem(key, "altar", al.x, al.z, 34)
		local sig = tostring(al.ownerAlly) .. ":" .. tostring(al.contested) .. ":" .. tostring(al.state or "")
		if it.sig ~= sig then
			it.sig = sig
			buildAltar(it, al)
		end
		local pct = math.floor(100 * (al.progress or 0) / math.max(1, al.needTime or 1))
		local st = (al.guard and al.guard > 0) and string.format("Охрана: %d/%d", al.guard, al.guardMax or al.guard)
			or (al.state == "contested" or al.contested) and "СПОР!"
			or (al.ownerAlly and al.ownerAlly ~= 0) and ("Владелец #" .. tostring(al.ownerAlly))
			or (pct > 0 and ("Захват: " .. pct .. "%") or "Свободен")
		setLabel(it, string.format("<b>%s</b> · %s · %s", al.name, al.desc, st))
	end
	for _, g in ipairs(w.gates or {}) do
		local key = "gate:" .. g.id
		local it = getItem(key, "gate", g.x, g.z, 28)
		local sig = tostring(g.tier) .. ":" .. tostring(g.ownerAlly) .. ":" .. tostring(g.state or "") .. ":" .. tostring((g.garrison or 0) > 0 and 1 or 0) .. ":" .. tostring(g.contested and 1 or 0)
		if it.sig ~= sig then
			it.sig = sig
			buildGate(it, g)
		end
		local pct = math.floor(100 * (g.progress or 0) / math.max(1, g.needTime or 1))
		local gst = (g.guard and g.guard > 0) and string.format("Охрана: %d/%d", g.guard, g.guardMax or g.guard)
			or (g.contested or g.state == "contested") and "СПОР!"
			or (g.state == "capturing") and string.format("Захват: %d%%", pct)
			or ((g.ownerAlly and g.ownerAlly ~= 0) and string.format("Альянс #%d · Гарнизон: %d", g.ownerAlly, g.garrison or 0) or "Свободен")
		setLabel(it, string.format("<b>Проход #%d (ур.%d)</b> · %s", g.id, g.tier or 1, gst))
	end
	for _, fb in ipairs(w.fieldBattles or {}) do
		local key = "fb:" .. fb.id
		local it = getItem(key, "fb", fb.x, fb.z, 15)
		local sig = tostring(fb.armiesA) .. ":" .. tostring(fb.armiesB)
		if it.sig ~= sig then
			it.sig = sig
			buildFieldBattle(it, fb)
		end
		setLabel(it, string.format("<b>⚔ Полевой бой</b> · %d vs %d армий", fb.armiesA, fb.armiesB))
	end
	for _, m in ipairs(w.marches) do
		local key = "march:" .. m.id
		local it = getItem(key, "march", m.x, m.z, 9)
		local team = rgb(Config.Palette[m.color] or Config.Palette[1])
		local sig = armySig(m.tr, m.color, false, m.kind, m.cmd)
		if it.sig ~= sig then
			it.sig = sig
			buildArmy(it, m.tr, team, false, m.kind, m.cmd)
		end
		it.mode = m.st
		local st = ({ out = "В пути", fight = "В бою", gather = "Сбор", back = "Возвращается", wait = "Ждёт" })[m.st] or ""
		setLabel(it, string.format("<b>%s</b> · %d · %s", m.cn, m.n, st))
	end
	for _, r in ipairs(w.raids) do
		local key = "raid:" .. r.id
		local it = getItem(key, "raid", r.x, r.z, 6)
		local sig = armySig(r.tr, 0, true, nil)
		if it.sig ~= sig then
			it.sig = sig
			buildArmy(it, r.tr, rgb({ 200, 40, 40 }), true, nil)
		end
		it.mode = r.st
		setLabel(it, string.format("<b>Налёт</b> · %d", r.n))
	end
	for key in pairs(items) do
		if not seen[key] then
			removeItem(key)
		end
	end
	curItem = nil
end

function Visuals.applyWorld(w)
	if rebuilding then
		return
	end
	local wantMode = App.settings.quality or "high"
	if wantMode ~= activeMode then
		lastWorld = w
		Visuals.setQuality(wantMode)
		return
	end
	applyWorldInternal(w)
end

function Visuals.applyMoves(list)
	for _, mv in ipairs(list) do
		local key = (mv.r and "raid:" or "march:") .. mv.id
		local it = items[key]
		if it then
			it.tx, it.tz = mv.x, mv.z
			it.mode = mv.st
		end
	end
end

local function spawnProjectile(a, b, dur, arc, color, size)
	if curPreset().projectiles == false or #projectiles > 50 then
		return
	end
	if not PB.fxAcquire(ledger) then
		return
	end
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Size = size
	p.Material = Enum.Material.Neon
	p.Color = color
	p.Parent = root
	projectiles[#projectiles + 1] = { part = p, a = a, b = b, t = 0, dur = dur, arc = arc }
end

local function spawnDebris(x, z, s, color)
	local count = curPreset().debris or 0
	if count <= 0 then
		return
	end
	for _ = 1, count do
		if #debrisBits > 60 or not PB.fxAcquire(ledger) then
			return
		end
		local p = Instance.new("Part")
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Size = Vector3.new(0.7, 0.7, 0.7) * s
		p.Color = color
		p.Material = Enum.Material.Slate
		p.Parent = root
		local v = Vector3.new((math.random() - 0.5) * 18, 10 + math.random() * 10, (math.random() - 0.5) * 18)
		debrisBits[#debrisBits + 1] = { part = p, pos = Vector3.new(x, 3, z), v = v, life = 1.4 }
	end
end

-- Удаляем из реестров анимаций детали, которых больше нет в мире (после пересборки моделей)
local function prune(list)
	local j = 1
	for i = 1, #list do
		local e = list[i]
		local alive = (e.part and e.part.Parent) or (e.light and e.light.Parent)
		if alive then
			list[j] = e
			j = j + 1
		end
	end
	for k = #list, j, -1 do
		list[k] = nil
	end
end

function Visuals.step(dt)
	clock = clock + dt
	prune(flags)
	prune(lights)
	prune(hammers)
	prune(ramHits)
	local now = clock
	local a = math.min(1, dt * 7)
	for _, it in pairs(items) do
		if it.kind == "march" or it.kind == "raid" then
			local dx, dz = it.tx - it.px, it.tz - it.pz
			it.px = it.px + dx * a
			it.pz = it.pz + dz * a
			local moving = dx * dx + dz * dz > 0.25
			if moving then
				local target = math.atan2(dx, dz)
				local diff = (target - it.yaw + math.pi) % (2 * math.pi) - math.pi
				it.yaw = it.yaw + diff * math.min(1, dt * 6)
			end
			local bob = moving and math.abs(math.sin(now * 9)) * 0.3 or 0.05 * math.sin(now * 2 + it.px)
			local lunge = (it.mode == "fight") and (math.sin(now * 4 + it.pz) * 1.2) or 0
			local fwd = Vector3.new(math.sin(it.yaw), 0, math.cos(it.yaw)) * lunge
			it.model:PivotTo(CFrame.new(it.px + fwd.X, bob, it.pz + fwd.Z) * CFrame.Angles(0, it.yaw, 0))
			if it.anchor then
				it.anchor.CFrame = CFrame.new(it.px, 1, it.pz)
			end
			if it.swingers and it.mode == "fight" then
				for i = 1, math.min(#it.swingers, 8) do
					local s = it.swingers[i]
					if s.w and s.w.Parent then
						local ang = math.sin(now * 7 + s.ph) * 0.9
						if s.kind == "siege" then
							ang = math.sin(now * 1.6 + s.ph) * 0.5
						elseif s.kind == "cav" then
							ang = math.sin(now * 5 + s.ph) * 0.4
						end
						s.w.CFrame = s.base * CFrame.Angles(ang, 0, 0)
					end
				end
			end
			if it.banner and it.banner.part and it.banner.part.Parent then
				it.banner.part.CFrame = it.banner.base * CFrame.Angles(0, math.sin(now * 2.5 + it.px) * 0.25, 0)
			end
		end
	end
	for _, f in ipairs(flags) do
		if f.part.Parent then
			f.part.CFrame = f.base * CFrame.Angles(0, math.sin(now * 2.2 + f.ph) * 0.35, 0)
		end
	end
	for _, l in ipairs(lights) do
		if l.light.Parent then
			l.light.Brightness = 1.0 + 0.35 * math.sin(now * 13 + l.ph) + 0.15 * math.sin(now * 29 + l.ph * 3)
		end
	end
	for _, h in ipairs(hammers) do
		if h.part.Parent then
			h.part.CFrame = h.base * CFrame.Angles(math.sin(now * 5 + h.ph) * 0.9, 0, 0)
		end
	end
	for _, r in ipairs(ramHits) do
		if r.part.Parent then
			r.part.CFrame = r.base * CFrame.new(0, 0, math.abs(math.sin(now * 3 + r.ph)) * -1.2)
		end
	end
	for i = #lifts, 1, -1 do
		local pp = lifts[i]
		pp.t = pp.t + dt
		if not pp.model.Parent or pp.t > 1 then
			if pp.model.Parent then
				pp.model:PivotTo(pp.base)
			end
			table.remove(lifts, i)
		else
			local y = math.sin(pp.t * math.pi) * 1.4 * (1 - pp.t * 0.5)
			pp.model:PivotTo(pp.base * CFrame.new(0, y, 0))
		end
	end
	for i = #projectiles, 1, -1 do
		local pr = projectiles[i]
		pr.t = pr.t + dt / pr.dur
		if pr.t >= 1 or not pr.part.Parent then
			pr.part:Destroy()
			PB.fxRelease(ledger)
			table.remove(projectiles, i)
		else
			local p = pr.a:Lerp(pr.b, pr.t)
			local y = math.sin(pr.t * math.pi) * pr.arc
			local diff = pr.b - pr.a
			local dir = diff.Magnitude > 1e-4 and diff.Unit or Vector3.new(0, 0, -1)
			pr.part.CFrame = CFrame.lookAt(p + Vector3.new(0, y, 0), p + Vector3.new(0, y, 0) + dir)
		end
	end
	for i = #debrisBits, 1, -1 do
		local d = debrisBits[i]
		d.life = d.life - dt
		if d.life <= 0 or not d.part.Parent then
			d.part:Destroy()
			PB.fxRelease(ledger)
			table.remove(debrisBits, i)
		else
			d.v = d.v + Vector3.new(0, -32 * dt, 0)
			d.pos = d.pos + d.v * dt
			if d.pos.Y < 0.4 then
				d.pos = Vector3.new(d.pos.X, 0.4, d.pos.Z)
				d.v = Vector3.new(d.v.X * 0.5, -d.v.Y * 0.3, d.v.Z * 0.5)
			end
			d.part.CFrame = CFrame.new(d.pos) * CFrame.Angles(now * 3, now * 2, 0)
		end
	end
	if ring then
		local it = selKey and items[selKey]
		if it then
			local r = it.kind == "city" and 36 or it.kind == "fort" and 26 or it.kind == "camp" and 11 or it.kind == "node" and 6 or 5
			ring.Parent = root
			local px = it.px or (it.anchor and it.anchor.Position.X) or 0
			local pz = it.pz or (it.anchor and it.anchor.Position.Z) or 0
			ring.CFrame = CFrame.new(px, 0.45, pz) * CFrame.Angles(0, 0, math.pi / 2)
			ring.Size = Vector3.new(0.45, r * 2, r * 2)
			ring.Transparency = 0.28 + 0.16 * math.sin(now * 4)
		else
			ring:Destroy()
			ring = nil
			PB.anchorRelease(ledger, ringOwner)
		end
	end
end

function Visuals.select(key)
	selKey = key
	if not key then
		if ring then
			ring:Destroy()
			ring = nil
			PB.anchorRelease(ledger, ringOwner)
		end
		return
	end
	if not ring and PB.anchorAcquire(ledger, ringOwner) then
		ring = Instance.new("Part")
		ring.Shape = Enum.PartType.Cylinder
		ring.Anchored = true
		ring.CanCollide = false
		ring.CanQuery = false
		ring.Material = Enum.Material.Neon
		ring.Color = Color3.fromRGB(255, 226, 120)
		ring.Transparency = 0.4
		ring.Name = "Selection"
	end
end

function Visuals.pick(inst)
	local o = inst
	while o and o ~= Workspace do
		local bt = o:GetAttribute("Bld")
		local key = o:GetAttribute("Key")
		if key then
			return key, bt
		end
		o = o.Parent
	end
	return nil, nil
end

local function floatText(x, y, z, text, color, size)
	if not PB.fxAcquire(ledger) then
		return
	end
	local gen = rebuildGen
	task.delay(1.2, function()
		if gen == rebuildGen then
			PB.fxRelease(ledger)
		end
	end)
	local anchor = anchorAt(x, y, z)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(132, 26)
	bb.AlwaysOnTop = false
	bb.MaxDistance = 320
	bb.Adornee = anchor
	bb.Parent = anchor
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1)
	tl.BackgroundTransparency = 1
	tl.Text = text
	tl.TextColor3 = color
	tl.Font = Enum.Font.GothamBlack
	tl.TextSize = size or 18
	tl.TextStrokeTransparency = 0.2
	tl.Parent = bb
	TweenService:Create(anchor, TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Position = anchor.Position + Vector3.new(0, 5, 0) }):Play()
	TweenService:Create(tl, TweenInfo.new(1.1), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	Debris:AddItem(anchor, 1.2)
end

local function boom(e)
	Sfx.play("boom", 1)
	spawnDebris(e.x, e.z, 0.8 + e.s * 0.2, Color3.fromRGB(150, 140, 120))
	if not PB.fxAcquire(ledger) then
		return
	end
	local gen = rebuildGen
	task.delay(0.7, function()
		if gen == rebuildGen then
			PB.fxRelease(ledger)
		end
	end)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Ball
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.Material = Enum.Material.Neon
	p.Color = Color3.fromRGB(255, 150, 60)
	p.Size = Vector3.new(2, 2, 2)
	p.Position = Vector3.new(e.x, 3, e.z)
	p.Parent = root
	TweenService:Create(p, TweenInfo.new(0.6, Enum.EasingStyle.Quad), { Size = Vector3.new(e.s * 8, e.s * 8, e.s * 8), Transparency = 1 }):Play()
	Debris:AddItem(p, 0.7)
end

function Visuals.fx(list)
	if not App.settings.fx then
		return
	end
	local shots = 0
	for _, e in ipairs(list) do
		if fxCount > 90 then
			return
		end
		fxCount = fxCount + 1
		local gen = rebuildGen
		task.delay(1.2, function()
			if gen == rebuildGen then
				fxCount = math.max(0, fxCount - 1)
			end
		end)
		if e.k == "arrow" and shots < 8 then
			shots = shots + 1
			spawnProjectile(Vector3.new(e.ax, 3.5, e.az), Vector3.new(e.bx, 2.5, e.bz), 0.5 + math.random() * 0.25, 2.4, rgb(Config.Palette[e.c] or Config.Palette[1]), Vector3.new(0.15, 0.15, 2.2))
			Sfx.play("arrow", 0.5)
		elseif e.k == "bolt" then
			spawnProjectile(Vector3.new(e.ax, 9, e.az), Vector3.new(e.bx, 3, e.bz), 0.35, 0.5, Color3.fromRGB(255, 90, 60), Vector3.new(0.3, 0.3, 1.4))
			Sfx.play("tower", 0.7)
		elseif e.k == "stone" then
			spawnProjectile(Vector3.new(e.ax, 5, e.az), Vector3.new(e.bx, 3, e.bz), 0.8, 4.5, Color3.fromRGB(150, 140, 130), Vector3.new(0.8, 0.8, 0.8))
		elseif e.k == "hit" and e.n > 0 then
			floatText(e.x, 5, e.z, "-" .. e.n, Color3.fromRGB(255, 110, 90), 16)
			Sfx.play("hit", 0.6)
		elseif e.k == "boom" then
			boom(e)
		elseif e.k == "skill" then
			floatText(e.x, 9, e.z, e.text .. "!", Color3.fromRGB(127, 227, 255), 18)
			Sfx.play("skill", 0.9)
		elseif e.k == "capture" then
			floatText(e.x, 8, e.z, e.text, Color3.fromRGB(255, 226, 120), 18)
			Sfx.play("win", 0.9)
		end
	end
end

Visuals.floatText = floatText

-- Освобождает все модели, якоря, кольца выделения, активные эффекты и списки анимаций
local function releaseAllVisuals()
	if ring then
		ring:Destroy()
		ring = nil
		PB.anchorRelease(ledger, ringOwner)
	end
	local keys = {}
	for k in pairs(items) do
		keys[#keys + 1] = k
	end
	for i = 1, #keys do
		removeItem(keys[i])
	end
	for i = #projectiles, 1, -1 do
		local pr = projectiles[i]
		if pr.part then
			pr.part:Destroy()
		end
		PB.fxRelease(ledger)
		projectiles[i] = nil
	end
	for i = #debrisBits, 1, -1 do
		local d = debrisBits[i]
		if d.part then
			d.part:Destroy()
		end
		PB.fxRelease(ledger)
		debrisBits[i] = nil
	end
	flags, lights, hammers, lifts, ramHits = {}, {}, {}, {}, {}
	rebuildGen = rebuildGen + 1
	anonOwner.parts = 0
	curItem = nil
	fxCount = 0
	ledger.fx = 0
end

local function configureMode(mode)
	App.settings.quality = mode
	activeMode = mode
	local wCap, pCap, opts = limitsFor(mode)
	PB.configure(ledger, wCap, pCap, opts)
end

-- Смена режима качества ("low" | "medium" | "high"):
-- безопасная двухфазная пересборка:
--   1) приостановка обновлений, сохранение состояния, полное освобождение старых моделей/якорей/счётчиков;
--   2) настройка новых лимитов PartBudget, пересборка мира в pcall и восстановление выделения (с откатом при сбое).
function Visuals.setQuality(mode)
	if mode ~= "low" and mode ~= "medium" and mode ~= "high" then
		mode = "high"
	end
	if rebuilding then
		return false
	end
	rebuilding = true
	local prevMode = activeMode
	local prevSel = selKey
	local w = lastWorld or App.world

	-- Фаза 1: полное освобождение перед изменением лимитов PartBudget
	releaseAllVisuals()

	-- Фаза 2: применение новых лимитов и пересборка в pcall
	configureMode(mode)
	local ok, err = true, nil
	if w then
		ok, err = pcall(applyWorldInternal, w)
	end
	if not ok then
		warn("[Blockdoms] ошибка смены качества на '" .. tostring(mode) .. "', откат на '" .. tostring(prevMode) .. "': " .. tostring(err))
		releaseAllVisuals()
		configureMode(prevMode)
		if w then
			pcall(applyWorldInternal, w)
		end
	end

	-- Восстановление выделения (только если объект снова существует)
	if prevSel and items[prevSel] then
		Visuals.select(prevSel)
	else
		selKey = nil
	end
	rebuilding = false
	return ok, err
end

App.on("quality", function()
	Visuals.setQuality(App.settings.quality)
end)

-- Диагностика для тестов: groupCount модели и ссылка на модель объекта
function Visuals.groupCountOf(m)
	return groupCount[m] or 0
end

function Visuals.itemModel(key)
	local it = items[key]
	return it and it.model or nil
end

function Visuals.activeQuality()
	return activeMode
end

function Visuals.itemPartCount(key)
	local it = items[key]
	return it and (it.parts or 0) or 0
end

function Visuals.isRebuilding()
	return rebuilding
end

---------------------------------------------------------------- 6.5.1: интерактивное размещение штаба/флага

local placeState = { kind = nil, model = nil, core = nil, ring = nil, x = 0, z = 0, valid = false, reason = nil }

local function checkPlaceLocal(wx, wz, kind)
	local w = lastWorld
	if not w then return false, "Мир ещё не загружен" end
	local half = 740
	if math.abs(wx) > half or math.abs(wz) > half then
		return false, "За пределами карты"
	end
	local cityClear = Config.FlagPlaceCityClear or 52
	for _, c in ipairs(w.cities or {}) do
		local dx, dz = wx - c.x, wz - c.z
		if dx * dx + dz * dz < cityClear * cityClear then
			return false, "Слишком близко к городу"
		end
	end
	local minSpace = Config.FlagMinSpacing or 54
	for _, hq in ipairs(w.hqs or {}) do
		local dx, dz = wx - hq.x, wz - hq.z
		if dx * dx + dz * dz < minSpace * minSpace then
			return false, "Слишком близко к штабу"
		end
	end
	for _, fl in ipairs(w.flags or {}) do
		local dx, dz = wx - fl.x, wz - fl.z
		if dx * dx + dz * dz < minSpace * minSpace then
			return false, "Слишком близко к флагу"
		end
	end
	local altarClear = (Config.FlagPlaceObjClear or 26) + 12
	for _, al in ipairs(w.altars or {}) do
		local dx, dz = wx - al.x, wz - al.z
		if dx * dx + dz * dz < altarClear * altarClear then
			return false, "Нельзя ставить на алтарь"
		end
	end
	if kind == "flag" then
		local me = App.me
		local myAlly = me and me.ally and me.ally.id or 0
		local maxLink = Config.FlagMaxLinkDist or 190
		local linked = false
		for _, hq in ipairs(w.hqs or {}) do
			if hq.ally == myAlly and (wx - hq.x) ^ 2 + (wz - hq.z) ^ 2 <= maxLink * maxLink then
				linked = true
				break
			end
		end
		if not linked then
			for _, fl in ipairs(w.flags or {}) do
				if fl.ally == myAlly and (wx - fl.x) ^ 2 + (wz - fl.z) ^ 2 <= maxLink * maxLink then
					linked = true
					break
				end
			end
		end
		if not linked then
			return false, "Нужна связь со штабом или флагом"
		end
	end
	return true, nil
end

function Visuals.checkPlaceValid(wx, wz, kind)
	return checkPlaceLocal(wx, wz, kind)
end

function Visuals.cancelPlacement()
	if placeState.model then
		placeState.model:Destroy()
	end
	placeState.kind = nil
	placeState.model = nil
	placeState.core = nil
	placeState.ring = nil
	placeState.valid = false
	placeState.reason = nil
	App.emit("placement", nil)
end

function Visuals.placementKind()
	return placeState.kind
end

function Visuals.beginPlacement(kind)
	Visuals.cancelPlacement()
	if kind ~= "hq" and kind ~= "flag" then
		return
	end
	placeState.kind = kind
	local mdl = Instance.new("Model")
	mdl.Name = "PlacementGhost"
	local core = Instance.new("Part")
	core.Anchored = true
	core.CanCollide = false
	core.CanQuery = false
	core.Transparency = 0.45
	core.Size = (kind == "hq") and Vector3.new(20, 15, 20) or Vector3.new(7, 16, 7)
	core.Material = Enum.Material.Neon
	core.Parent = mdl
	local r = (kind == "hq") and (Config.HqRadius or 128) or (Config.FlagRadius or 96)
	local ring = Instance.new("Part")
	ring.Shape = Enum.PartType.Cylinder
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.Transparency = 0.78
	ring.Size = Vector3.new(0.4, r * 2, r * 2)
	ring.Material = Enum.Material.Neon
	ring.Parent = mdl
	mdl.Parent = Workspace
	placeState.model = mdl
	placeState.core = core
	placeState.ring = ring
	App.emit("placement", { kind = kind, valid = false })
end

function Visuals.updatePlacement(wx, wz)
	if not placeState.kind then return false end
	placeState.x, placeState.z = wx, wz
	local ok, reason = checkPlaceLocal(wx, wz, placeState.kind)
	placeState.valid = ok
	placeState.reason = reason
	local col = ok and Color3.fromRGB(64, 232, 118) or Color3.fromRGB(240, 68, 68)
	local y = (placeState.kind == "hq") and 6 or 7
	if placeState.core then
		placeState.core.Color = col
		placeState.core.CFrame = CFrame.new(wx, y, wz)
	end
	if placeState.ring then
		placeState.ring.Color = col
		placeState.ring.CFrame = CFrame.new(wx, 0.35, wz) * CFrame.Angles(0, 0, math.pi / 2)
	end
	App.emit("placement", { kind = placeState.kind, valid = ok, reason = reason, x = wx, z = wz })
	return ok, reason
end

function Visuals.confirmPlacement()
	if not placeState.kind then return false end
	local kind = placeState.kind
	local wx, wz = placeState.x, placeState.z
	local ok, reason = checkPlaceLocal(wx, wz, kind)
	if not ok then
		return false, reason
	end
	Visuals.cancelPlacement()
	App.cmd(kind == "hq" and "build_hq" or "build_flag", wx, wz)
	return true, nil
end

-- Сводка бюджета деталей (для диагностики и тестов)
function Visuals.budget()
	local st = PB.stats(ledger)
	local ok = PB.audit(ledger)
	st.audit = ok
	st.anon = anonOwner.parts or 0
	st.quality = App.settings.quality or "high"
	st.activeQuality = activeMode
	return st
end

return Visuals
