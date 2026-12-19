--[[
	Blockdoms 6.3.6 — проверки адаптивного UI, навигации, баннеров, заданий и индикаторов прогресса.
	Загружает НАСТОЯЩИЕ src/Client/Ui/Kit.luau и src/Client/Ui/Hud.luau.
]]
local okCount, failCount = 0, 0
local function check(name, cond, info)
	if cond then
		okCount = okCount + 1
		print("  OK   " .. name .. (info and (" — " .. tostring(info)) or ""))
	else
		failCount = failCount + 1
		print("  FAIL " .. name .. (info and (" — " .. tostring(info)) or ""))
	end
end

local function detectRoot()
	local f = io.open("src/Client/Ui/Hud.luau", "r")
	if f then
		f:close()
		return "src/"
	end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
local ROOT = detectRoot()

local function readFile(path)
	local f = assert(io.open(path, "r"), "cannot open " .. path)
	local s = f:read("*a")
	f:close()
	return s
end

-- Минимальные Roblox-типы для UI
local function vec2(x, y) return { X = x or 0, Y = y or 0 } end
local function vec3(x, y, z) return { X = x or 0, Y = y or 0, Z = z or 0 } end
local function udim(s, o) return { Scale = s or 0, Offset = o or 0 } end
local function udim2(xs, xo, ys, yo)
	return { X = udim(xs, xo), Y = udim(ys, yo) }
end
local Color3MT = {}
Color3MT.__index = Color3MT
function Color3MT:Lerp(other, t)
	return setmetatable({
		R = self.R + (other.R - self.R) * t,
		G = self.G + (other.G - self.G) * t,
		B = self.B + (other.B - self.B) * t,
	}, Color3MT)
end
Color3MT.__eq = function(a, b)
	return math.abs(a.R - b.R) < 1e-4 and math.abs(a.G - b.G) < 1e-4 and math.abs(a.B - b.B) < 1e-4
end
local function color3rgb(r, g, b)
	return setmetatable({ R = r / 255, G = g / 255, B = b / 255 }, Color3MT)
end

local EnumMock = setmetatable({}, {
	__index = function(_, g)
		return setmetatable({}, {
			__index = function(_, k)
				return g .. "." .. k
			end,
		})
	end,
})

local function makeSig()
	local conns = {}
	return {
		Connect = function(_, fn)
			table.insert(conns, fn)
			return { Disconnect = function() end }
		end,
		Fire = function(_, ...)
			for _, fn in ipairs(conns) do
				fn(...)
			end
		end,
	}
end

local function makeUiInst(cls)
	local children = {}
	local attrs = {}
	local inst = {
		ClassName = cls,
		Name = cls,
		Visible = true,
		Text = "",
		TextWrapped = false,
		Size = udim2(0, 0, 0, 0),
		Position = udim2(0, 0, 0, 0),
		BackgroundTransparency = 0,
		_children = children,
		MouseEnter = makeSig(),
		MouseLeave = makeSig(),
		Activated = makeSig(),
		SetAttribute = function(_, k, v) attrs[k] = v end,
		GetAttribute = function(_, k) return attrs[k] end,
		IsA = function(_, c) return cls == c end,
		GetChildren = function() return children end,
		FindFirstChild = function(_, n)
			for _, ch in ipairs(children) do
				if ch.Name == n then return ch end
			end
			return nil
		end,
		WaitForChild = function(self, n) return self:FindFirstChild(n) end,
		Destroy = function(self)
			if self._parent then
				local pc = self._parent._children
				for i = #pc, 1, -1 do
					if pc[i] == self then table.remove(pc, i) end
				end
			end
		end,
	}
	return setmetatable(inst, {
		__newindex = function(self, k, v)
			if k == "Parent" then
				rawset(self, "_parent", v)
				if v and v._children then
					table.insert(v._children, self)
				end
			else
				rawset(self, k, v)
			end
		end,
		__index = function(self, k)
			if k == "Parent" then return rawget(self, "_parent") end
			return nil
		end,
	})
end

local function loadHudEnv(keyboardEnabled, vpW, vpH, insetY)
	local openedModals = {}
	local marchOpened = 0
	local cmds = {}

	local guiService = {
		GetGuiInset = function() return vec2(0, insetY or 58), vec2(0, 0) end,
	}
	local uis = { KeyboardEnabled = keyboardEnabled }
	local workspaceMock = {
		CurrentCamera = { ViewportSize = vec2(vpW or 1280, vpH or 720) },
	}
	local tweenService = {
		Create = function() return { Play = function() end } end,
	}

	local modCache = {}
	local env
	env = setmetatable({
		Enum = EnumMock,
		Vector2 = { new = vec2 },
		Vector3 = { new = vec3 },
		UDim = { new = udim },
		UDim2 = {
			new = udim2,
			fromOffset = function(x, y) return udim2(0, x, 0, y) end,
			fromScale = function(x, y) return udim2(x, 0, y, 0) end,
		},
		Color3 = {
			fromRGB = color3rgb,
			new = function(r, g, b) return setmetatable({ R = r, G = g, B = b }, Color3MT) end,
		},
		ColorSequence = { new = function(...) return { ... } end },
		TweenInfo = { new = function(...) return { ... } end },
		Instance = { new = makeUiInst },
		workspace = workspaceMock,
		task = { delay = function() end, wait = function() end },
		game = {
			GetService = function(_, name)
				if name == "GuiService" then return guiService
				elseif name == "UserInputService" then return uis
				elseif name == "TweenService" then return tweenService
				elseif name == "ReplicatedStorage" then
					return {
						WaitForChild = function(_, n)
							return { WaitForChild = function(_, sub) return { _modName = sub } end }
						end,
					}
				end
				return {}
			end,
		},
		script = {
			Parent = {
				WaitForChild = function(_, n) return { _modName = n } end,
				Parent = {
					WaitForChild = function(_, n) return { _modName = n } end,
				},
			},
		},
		math = setmetatable({
			clamp = function(x, a, b)
				if x < a then return a end
				if x > b then return b end
				return x
			end,
		}, { __index = math }),
		table = table,
		string = string,
		pairs = pairs,
		ipairs = ipairs,
		tostring = tostring,
		tonumber = tonumber,
		type = type,
		pcall = pcall,
	}, { __index = _G })

	local function loadShared(rel)
		local src = readFile(ROOT .. rel)
		local fn = assert(load(src, "@" .. rel, "t", env))
		return fn()
	end

	local Config = loadShared("Shared/Config.luau")
	local Util = loadShared("Shared/Util.luau")
	local Sfx = { play = function() end }
	local App = {
		me = nil,
		world = nil,
		sel = nil,
		settings = { labels = true },
		_ev = {},
		on = function(n, fn)
			modCache.App._ev[n] = modCache.App._ev[n] or {}
			table.insert(modCache.App._ev[n], fn)
		end,
		emit = function(n, ...)
			for _, fn in ipairs(modCache.App._ev[n] or {}) do fn(...) end
		end,
		cmd = function(a, ...) table.insert(cmds, { a, ... }) end,
	}
	local Camera = { focusOn = function() end }
	local Visuals = { select = function() end }
	local Panels = {
		openMarch = function() marchOpened = marchOpened + 1 end,
	}
	modCache.Config = Config
	modCache.Util = Util
	modCache.Sfx = Sfx
	modCache.App = App
	modCache.Camera = Camera
	modCache.Visuals = Visuals
	modCache.Panels = Panels

	env.require = function(ref)
		local name = ref._modName
		if name == "Kit" and not modCache.Kit then
			modCache.Kit = loadShared("Client/Ui/Kit.luau")
			local origOpen = modCache.Kit.open
			modCache.Kit.open = function(m)
				table.insert(openedModals, m)
				return origOpen(m)
			end
		end
		return modCache[name]
	end

	local Hud = loadShared("Client/Ui/Hud.luau")
	local screen = makeUiInst("ScreenGui")
	Hud.build(screen)
	return {
		Hud = Hud,
		Kit = modCache.Kit,
		App = App,
		screen = screen,
		openedModals = openedModals,
		cmds = cmds,
		getMarchOpened = function() return marchOpened end,
	}
end

print("== Blockdoms 6.3.6: адаптивный UI, баннеры, задания и навигация")

-- 1. Проверка геометрии на ПК, ноутбуке, планшете и телефоне с GuiService:GetGuiInset() = 58
do
	local t = loadHudEnv(true, 1280, 720, 58)
	local d = t.Hud.applyLayout(1280, 720, 58)
	check("1. Desktop 1280×720: TopBar учитывает GetGuiInset (58)", d.topInset == 58 and d.topTotal == 114)
	check("1. Desktop 1280×720: Dock без скролла и горячие клавиши видны", not d.dockScroll and d.showHotkeys)
	check("1. Desktop 1280×720: все 9 кнопок Dock помещаются в ширину экрана", (d.dockBtnW * 9 + d.dockGap * 8 + d.dockMargin * 2) <= 1280)

	local l = t.Hud.applyLayout(1024, 600, 58)
	check("1. Laptop 1024×600: все 9 кнопок Dock помещаются без обрезания", not l.dockScroll and (l.dockBtnW * 9 + l.dockGap * 8 + l.dockMargin * 2) <= 1024)

	local tab = t.Hud.applyLayout(768, 1024, 58)
	check("1. Tablet 768×1024: все 9 кнопок Dock помещаются без обрезания", not tab.dockScroll and (tab.dockBtnW * 9 + tab.dockGap * 8 + tab.dockMargin * 2) <= 768)

	local ph = t.Hud.applyLayout(390, 844, 58)
	check("1. Phone 390×844: компактный режим, скролл слева и без хоткеев", ph.phone and ph.dockScroll and not ph.showHotkeys)
	local dockRow = t.screen:FindFirstChild("Dock"):FindFirstChild("DockRow")
	local dockLayout = dockRow._children[1]
	check("1. Phone 390×844: DockRow выровнен по левому краю (без обрезания первой кнопки)", dockLayout.HorizontalAlignment == "HorizontalAlignment.Left")
end

-- 2. Отсутствие дублирования кнопок в TopBar и Dock + сохранение действий всех кнопок
do
	local t = loadHudEnv(true, 1280, 720, 58)
	local topRight = t.screen:FindFirstChild("TopBar"):FindFirstChild("Content"):FindFirstChild("Right")
	local hasProfile = topRight:FindFirstChild("ProfileBtn") ~= nil
	local hasMenu = topRight:FindFirstChild("MenuBtn") ~= nil
	check("2. TopBar содержит ProfileBtn (Очки) и MenuBtn (Меню), без дублей Альянс/Рейтинг", hasProfile and hasMenu and #topRight:GetChildren() == 3) -- UIListLayout + 2 кнопки

	for _, id in ipairs({ "build", "heroes", "tasks", "ally", "map", "rank", "shop", "help", "profile", "settings" }) do
		t.Hud.open(id)
	end
	t.Hud.open("march")
	check("2. Все 11 разделов (9 Dock + profile + settings) открывают свои обработчики", #t.openedModals == 10 and t.getMarchOpened() == 1, tostring(#t.openedModals) .. "+" .. t.getMarchOpened())
end

-- 3. Ресурсы: понятные названия, скрытие +0.0/с, показ реального дохода
do
	local t = loadHudEnv(true, 1280, 720, 58)
	t.App.me = {
		uid = 1, name = "Hero", color = 1, score = 123, hall = 2, hallHp = 800, hallMax = 1000,
		res = { food = 500, wood = 300, stone = 200, gold = 50 },
		rate = { food = 0, wood = 2.5, stone = 0, gold = 1.2 },
		cap = 5000, quests = {}, vip = false,
	}
	t.App.world = { wl = 1, cities = {}, camps = {}, nodes = {}, marches = {}, raids = {}, wars = {} }
	t.Hud.refresh()
	local resRow = t.screen:FindFirstChild("TopBar"):FindFirstChild("Content"):FindFirstChild("Resources")
	local foodChip = resRow:FindFirstChild("Res_food")
	local woodChip = resRow:FindFirstChild("Res_wood")
	local foodRateVis, woodRateText = false, ""
	for _, ch in ipairs(foodChip:GetChildren()) do
		if ch.ClassName == "TextLabel" and ch.Text == "" then foodRateVis = ch.Visible end
	end
	for _, ch in ipairs(woodChip:GetChildren()) do
		if ch.ClassName == "TextLabel" and ch.Text:find("+2.5", 1, true) then woodRateText = ch.Text end
	end
	check("3. При доходе 0 строка +0.0/с скрыта", not foodRateVis)
	check("3. При доходе 2.5 показан реальный доход +2.5/с", woodRateText == "+2.5/с", woodRateText)
	check("3. Значок ресурса содержит понятное название и векторную иконку", #foodChip:GetChildren() >= 5)
end

-- 4. Вертикальный стек баннеров и цветовое разделение событий (синий = разведка/нейтр., красно-оранжевый = угрозы)
do
	local t = loadHudEnv(true, 1280, 720, 58)
	local stack = t.screen:FindFirstChild("BannerStack")
	local alert = stack:FindFirstChild("Alert")
	local ev = stack:FindFirstChild("Event")
	local layoutFound = false
	for _, ch in ipairs(stack:GetChildren()) do
		if ch.ClassName == "UIListLayout" and ch.FillDirection == "FillDirection.Vertical" then
			layoutFound = true
		end
	end
	check("4. Оба баннера находятся в вертикальном BannerStack с UIListLayout", layoutFound and alert ~= nil and ev ~= nil)

	-- Разведка + нейтральное событие = синие
	t.App.me = { uid = 1, res = { food = 0, wood = 0, stone = 0, gold = 0 }, rate = { food = 0, wood = 0, stone = 0, gold = 0 }, cap = 1000, score = 0, raidEta = 20, quests = {} }
	t.App.world = { wl = 1, cities = {}, camps = {}, nodes = {}, marches = {}, raids = {}, wars = {}, ev = { key = "harvest", name = "Урожай", text = "+20%", left = 60 } }
	t.Hud.refresh()
	check("4. Разведка и нейтральное событие окрашены в синий", alert.Visible and alert.BackgroundColor3 == t.Kit.C.eventBlue and ev.Visible and ev.BackgroundColor3 == t.Kit.C.eventBlue)

	-- Налёт + угроза-событие (forge) = красно-оранжевые
	t.App.world.raids = { { id = 1, uid = 1, st = "out", n = 500 } }
	t.App.world.ev = { key = "forge", name = "Закалка", text = "Стена +50%", left = 60 }
	t.Hud.refresh()
	check("4. Налёт и событие-угроза окрашены в красно-оранжевый", alert.BackgroundColor3 == t.Kit.C.threatOrange and ev.BackgroundColor3 == t.Kit.C.threatOrange)
end

-- 5. Задания: TextWrapped, AutomaticSize, реальный прогресс, галочки и награды
do
	local t = loadHudEnv(true, 1280, 720, 58)
	t.App.me = {
		uid = 1, res = { food = 0, wood = 0, stone = 0, gold = 0 }, rate = { food = 0, wood = 0, stone = 0, gold = 0 }, cap = 1000, score = 0,
		quests = {
			{ key = "b", text = "Постройте или улучшите здание", target = 3, p = 1, claimed = false, reward = { food = 200, xp = 20 } },
			{ key = "c", text = "Победите лагерь", target = 1, p = 1, claimed = false, reward = { gold = 150 } },
			{ key = "g", text = "Соберите ресурсы", target = 100, p = 100, claimed = true, reward = { wood = 300 } },
		},
	}
	t.App.world = { wl = 1, cities = {}, camps = {}, nodes = {}, marches = {}, raids = {}, wars = {} }
	t.Hud.refresh()
	local body = t.screen:FindFirstChild("Tasks"):FindFirstChild("Body")
	local q1 = body:FindFirstChild("QuestRow_11")
	local q2 = body:FindFirstChild("QuestRow_12")
	local q3 = body:FindFirstChild("QuestRow_13")
	local q1Txt, q1Fill, q1Rew
	for _, ch in ipairs(q1:GetChildren()) do
		if ch.ClassName == "TextLabel" and ch.Text:find("Постройте", 1, true) then q1Txt = ch end
		if ch.ClassName == "TextLabel" and ch.Text:find("Награда:", 1, true) then q1Rew = ch end
		if ch.ClassName == "Frame" and ch._children and ch._children[2] then q1Fill = ch._children[2] end
	end
	local q2Ready, q3Done = false, false
	for _, ch in ipairs(q2:GetChildren()) do
		if ch.ClassName == "TextLabel" and ch.Text:find("★", 1, true) then q2Ready = true end
	end
	for _, ch in ipairs(q3:GetChildren()) do
		if ch.ClassName == "TextLabel" and ch.Text:find("✔", 1, true) then q3Done = true end
	end
	check("5. Текст задания переносится (TextWrapped + AutomaticSize.Y)", q1Txt ~= nil and q1Txt.TextWrapped and q1Txt.AutomaticSize == "AutomaticSize.Y")
	check("5. Прогресс-бар задания заполнен реально (1/3)", q1Fill ~= nil and math.abs(q1Fill.Size.X.Scale - 1 / 3) < 0.01)
	check("5. Награда показана понятными словами", q1Rew ~= nil and q1Rew.Text:find("Еда 200", 1, true) ~= nil, q1Rew and q1Rew.Text or "nil")
	check("5. Индикаторы готовности (★) и выполнения (✔) работают", q2Ready and q3Done)
end

-- 6. Карточка выбранного объекта: реальный прогресс прочности/ресурса
do
	local t = loadHudEnv(true, 1280, 720, 58)
	t.App.me = { uid = 1, res = { food = 0, wood = 0, stone = 0, gold = 0 }, rate = { food = 0, wood = 0, stone = 0, gold = 0 }, cap = 1000, score = 0, quests = {} }
	t.App.world = {
		wl = 1,
		cities = {
			{
				uid = 1, name = "Alpha", tag = "", hall = 2, hallHp = 450, hallMax = 1000, wall = 1, tower = 1, score = 10, x = 0, z = 0,
				blds = { { t = "farm", lv = 1, to = 2, left = 3, q = {}, qn = 0 } },
				enemies = {},
			},
		},
		camps = {}, nodes = { { id = 7, t = "wood", a = 250, m = 1000, x = 10, z = 10 } }, marches = {}, raids = {}, wars = {},
	}
	t.Hud.select({ kind = "city", uid = 1 })
	local info = t.screen:FindFirstChild("Info")
	local bar = nil
	for _, ch in ipairs(info:GetChildren()) do
		if ch.ClassName == "Frame" and ch.Size.Y.Offset == 8 then bar = ch end
	end
	check("6. При выборе города видна реальная полоса прочности (45%)", info.Visible and bar ~= nil and bar.Visible and math.abs(bar._children[2].Size.X.Scale - 0.45) < 0.01)
	t.Hud.select({ kind = "bld", uid = 1, t = "farm" })
	check("6. При выборе строящегося здания видна реальная полоса стройки", bar.Visible and bar._children[2].Size.X.Scale > 0 and bar._children[2].Size.X.Scale < 1, string.format("%.2f", bar._children[2].Size.X.Scale))
	t.Hud.select({ kind = "node", id = 7 })
	check("6. При выборе ресурса видна реальная полоса остатка (25%)", bar.Visible and math.abs(bar._children[2].Size.X.Scale - 0.25) < 0.01)
end

-- 7. BillboardGui и World окружение (статическая проверка реальных исходников)
do
	local visualsSrc = readFile(ROOT .. "Client/Visuals.luau")
	local worldSrc = readFile(ROOT .. "Server/World.luau")
	check("7. BillboardGui использует AlwaysOnTop = false и лимиты MaxDistance", visualsSrc:find("bb.AlwaysOnTop = false", 1, true) ~= nil and visualsSrc:find("bb.MaxDistance = spec.dist", 1, true) ~= nil)
	check("7. Visuals реагирует на переключение App.settings.labels", visualsSrc:find('App.on("labels"', 1, true) ~= nil)
	check("7. Подпись ресурса использует Config.ResName вместо одиночной буквы", visualsSrc:find("Config.ResName[nd.t]", 1, true) ~= nil)
	check("7. World.luau настраивает GlobalShadows, FogStart, ColorCorrection и buildCenterPlaza", worldSrc:find("Lighting.GlobalShadows = true", 1, true) ~= nil and worldSrc:find("Lighting.FogStart", 1, true) ~= nil and worldSrc:find("ColorCorrectionEffect", 1, true) ~= nil and worldSrc:find("buildCenterPlaza", 1, true) ~= nil)
end

print(string.format("\nИТОГ ui_layout: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("ui_layout failed: " .. failCount)
end
