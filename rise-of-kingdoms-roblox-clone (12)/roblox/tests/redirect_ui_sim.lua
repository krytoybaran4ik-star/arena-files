--[[
	Blockdoms 6.5.5 — проверки настоящего модального окна перенаправления (Hud.openRedirect),
	всех 4 боевых действий (attack_march, attack_flag, attack_hq, reinforce_battle),
	кнопки «Подкрепить» в Panels.luau и адаптивной геометрии на 5 разрешениях.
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
	if f then f:close(); return "src/" end
	return "rise-of-kingdoms-roblox-clone (12)/roblox/src/"
end
local ROOT = detectRoot()

local function readFile(path)
	local f = assert(io.open(path, "r"), "cannot open " .. path)
	local s = f:read("*a")
	f:close()
	return s
end

-- Минимальные Roblox-типы
local function vec2(x, y) return { X = x or 0, Y = y or 0 } end
local function vec3(x, y, z) return { X = x or 0, Y = y or 0, Z = z or 0 } end
local function udim(s, o) return { Scale = s or 0, Offset = o or 0 } end
local function udim2(xs, xo, ys, yo) return { X = udim(xs, xo), Y = udim(ys, yo) } end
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
		return setmetatable({}, { __index = function(_, k) return g .. "." .. k end })
	end,
})

local function makeSignal()
	local fns = {}
	return {
		Connect = function(_, fn)
			fns[#fns + 1] = fn
			return { Disconnect = function() end }
		end,
		_fire = function(_, ...)
			for _, fn in ipairs(fns) do fn(...) end
		end,
	}
end

local function makeInst(className)
	local children = {}
	local props = {
		ClassName = className,
		Name = className,
		Text = "",
		Visible = true,
		Size = udim2(0, 0, 0, 0),
		Position = udim2(0, 0, 0, 0),
		AbsoluteSize = vec2(100, 100),
		AbsolutePosition = vec2(0, 0),
		CanvasSize = udim2(0, 0, 0, 0),
		TextBounds = vec2(40, 14),
	}
	local obj = {}
	local mt = {
		__index = function(self, k)
			if k == "Activated" or k == "Ended" or k == "MouseButton1Click" or k == "MouseEnter" or k == "MouseLeave" or k == "MouseButton1Down" or k == "MouseButton1Up" or k == "InputBegan" or k == "InputChanged" or k == "InputEnded" or k == "FocusLost" or k == "TextChanged" then
				if not rawget(props, k) then rawset(props, k, makeSignal()) end
				return rawget(props, k)
			end
			if k == "Play" or k == "Stop" or k == "AddItem" then
				return function() end
			end
			if k == "GetChildren" then
				return function()
					local out = {}
					for _, ch in ipairs(children) do out[#out + 1] = ch end
					return out
				end
			end
			if k == "FindFirstChild" then
				return function(_, name, rec)
					for _, ch in ipairs(children) do
						if ch.Name == name then return ch end
						if rec then
							local sub = ch:FindFirstChild(name, true)
							if sub then return sub end
						end
					end
					return nil
				end
			end
			if k == "IsA" then
				return function(_, cls)
					if cls == className then return true end
					if cls == "GuiObject" and (className == "Frame" or className == "TextLabel" or className == "TextButton" or className == "ScrollingFrame" or className == "TextBox" or className == "ImageLabel") then return true end
					if cls == "Instance" then return true end
					return false
				end
			end
			if k == "Destroy" then
				return function()
					local p = rawget(props, "Parent")
					if p and p._removeChild then p:_removeChild(self) end
					rawset(props, "Parent", nil)
					rawset(props, "_destroyed", true)
				end
			end
			if k == "_addChild" then return function(_, ch) children[#children + 1] = ch end end
			if k == "_removeChild" then
				return function(_, ch)
					for i = #children, 1, -1 do
						if children[i] == ch then table.remove(children, i) end
					end
				end
			end
			if k == "_children" then return children end
			if k == "_props" then return props end
			if k == "_click" then
				return function()
					local sig = rawget(props, "Activated")
					if sig then sig:_fire() end
					local m = rawget(props, "MouseButton1Click")
					if m then m:_fire() end
				end
			end
			if k == "GetPropertyChangedSignal" then
				return function() return makeSignal() end
			end
			if k == "SetAttribute" then
				return function(_, ak, av)
					if not rawget(props, "_attrs") then rawset(props, "_attrs", {}) end
					rawget(props, "_attrs")[ak] = av
				end
			end
			if k == "GetAttribute" then
				return function(_, ak)
					local a = rawget(props, "_attrs")
					return a and a[ak] or nil
				end
			end
			return rawget(props, k)
		end,
		__newindex = function(self, k, v)
			if k == "Parent" then
				local old = rawget(props, "Parent")
				if old and old._removeChild then old:_removeChild(self) end
				rawset(props, "Parent", v)
				if v and v._addChild then v:_addChild(self) end
				return
			end
			rawset(props, k, v)
		end,
	}
	return setmetatable(obj, mt)
end

local function makeEnv(vpW, vpH, topInset)
	local cam = { ViewportSize = vec2(vpW or 1280, vpH or 720) }
	local workspace = { CurrentCamera = cam }
	local guiService = {
		GetGuiInset = function() return vec2(0, topInset or 0), vec2(0, 0) end,
	}
	local services = {
		ReplicatedStorage = {
			WaitForChild = function(_, n) return { Name = n, WaitForChild = function(_, n2) return { Name = n2 } end } end,
		},
		GuiService = guiService,
		UserInputService = { TouchEnabled = false, KeyboardEnabled = true, InputBegan = makeSignal(), InputChanged = makeSignal(), InputEnded = makeSignal() },
		TweenService = { Create = function() return { Play = function() end, Cancel = function() end } end },
		Players = { LocalPlayer = { UserId = 1, PlayerGui = makeInst("PlayerGui") } },
	}
	local env = setmetatable({}, { __index = _G })
	env.Vector2 = { new = vec2 }
	env.Vector3 = { new = vec3 }
	env.UDim = { new = udim }
	env.UDim2 = {
		new = udim2,
		fromOffset = function(x, y) return udim2(0, x, 0, y) end,
		fromScale = function(x, y) return udim2(x, 0, y, 0) end,
	}
	env.Color3 = { fromRGB = color3rgb, new = color3rgb }
	env.ColorSequence = { new = function(...) return { ... } end }
	env.ColorSequenceKeypoint = { new = function(...) return { ... } end }
	env.NumberSequence = { new = function(...) return { ... } end }
	env.NumberSequenceKeypoint = { new = function(...) return { ... } end }
	env.Enum = EnumMock
	env.Instance = { new = makeInst }
	env.TweenInfo = { new = function(...) return { ... } end }
	env.workspace = workspace
	env.game = { GetService = function(_, s) return services[s] or makeInst(s) end }
	env.task = { spawn = function() end, delay = function() end, wait = function() return 0 end }
	env.warn = function() end
	env.math = setmetatable({
		clamp = function(x, a, b) return math.max(a, math.min(b, x)) end,
	}, { __index = math })
	return env, cam, guiService
end

local function loadAll(vpW, vpH, topInset)
	local env, cam, gs = makeEnv(vpW, vpH, topInset)
	local cache = {}
	local sent = {}
	local notices = {}

	local function loadFile(rel)
		if cache[rel] then return cache[rel] end
		local src = readFile(ROOT .. rel)
		local fn, err = load(src, "@" .. rel, "t", env)
		assert(fn, err)
		local mod = fn()
		cache[rel] = mod
		return mod
	end

	local fakeNodes = {}
	local function node(name, rel)
		local n = { Name = name, _rel = rel }
		n.WaitForChild = function(_, k)
			return fakeNodes[k] or node(k, "Client/Ui/" .. k .. ".luau")
		end
		return n
	end
	fakeNodes.Config = node("Config", "Shared/Config.luau")
	fakeNodes.Util = node("Util", "Shared/Util.luau")
	fakeNodes.City = node("City", "Shared/City.luau")
	fakeNodes.Battle = node("Battle", "Shared/Battle.luau")
	fakeNodes.App = node("App", "Client/App.luau")
	fakeNodes.Kit = node("Kit", "Client/Ui/Kit.luau")
	fakeNodes.Hud = node("Hud", "Client/Ui/Hud.luau")
	fakeNodes.Camera = node("Camera", "Client/Camera.luau")
	fakeNodes.Visuals = node("Visuals", "Client/Visuals.luau")
	fakeNodes.Panels = node("Panels", "Client/Ui/Panels.luau")
	local rsNode = {
		WaitForChild = function(_, k)
			return { WaitForChild = function(_, k2) return fakeNodes[k2] or node(k2, "Shared/" .. k2 .. ".luau") end }
		end,
	}
	local origGetSvc = env.game.GetService
	env.game = {
		GetService = function(self, s)
			if s == "ReplicatedStorage" then return rsNode end
			return origGetSvc(self, s)
		end,
	}

	env.script = {
		Parent = {
			Parent = { WaitForChild = function(_, k) return fakeNodes[k] or node(k, "Client/" .. k .. ".luau") end },
			WaitForChild = function(_, k) return fakeNodes[k] or node(k, "Client/Ui/" .. k .. ".luau") end,
		},
	}
	env.require = function(target)
		if target and target._rel then
			if target.Name == "Camera" then
				return { focusOn = function() end, setBounds = function() end, snap = function() end }
			end
			if target.Name == "Visuals" then
				return { beginPlacement = function() end, cancelPlacement = function() end }
			end
			return loadFile(target._rel)
		end
		return {}
	end

	local App = loadFile("Client/App.luau")
	App.cmd = function(...)
		sent[#sent + 1] = { ... }
	end
	local origEmit = App.emit
	App.emit = function(ev, payload)
		if ev == "notify" then notices[#notices + 1] = payload end
		if origEmit then pcall(origEmit, ev, payload) end
	end
	local Hud = loadFile("Client/Ui/Hud.luau")
	local screen = makeInst("ScreenGui")
	Hud.build(screen)
	return Hud, App, screen, sent, notices, cam, gs, loadFile
end

local function makeTestWorld()
	return {
		marches = {
			-- Занятая армия на сборе ресурсов с грузом (перенаправляемая)
			{
				id = 101, uid = 1, owner = "Игрок1", color = 1, cmd = "s", cn = "Сципион",
				st = "gather", kind = "node", tid = 1, n = 420, free = false, redirectable = true,
				cargo = { food = 180, wood = 45, stone = 0, gold = 12 },
			},
			-- Занятая армия на атаке лагеря (перенаправляемая)
			{
				id = 102, uid = 1, owner = "Игрок1", color = 1, cmd = "b", cn = "Боудикка",
				st = "out", kind = "camp", tid = 4, n = 310, free = false, redirectable = true,
			},
			-- Возвращающаяся армия (НЕЛЬЗЯ перенаправлять)
			{
				id = 103, uid = 1, owner = "Игрок1", color = 1, cmd = "c", cn = "Шарль",
				st = "back", n = 150, free = false, redirectable = false,
			},
			-- Армия в активном бою (НЕЛЬЗЯ перенаправлять)
			{
				id = 104, uid = 1, owner = "Игрок1", color = 1, cmd = "d", cn = "Ганнибал",
				st = "fight", fieldBattleId = 77, n = 220, free = false, redirectable = false,
			},
			-- Вражеский марш (цель атаки)
			{
				id = 201, uid = 2, owner = "Враг", color = 2, cmd = "s", cn = "Цезарь",
				st = "out", n = 300, free = false, redirectable = false,
			},
		},
		flags = {
			{ id = 501, ally = 2, hp = 800, maxHp = 1200, built = true, active = true, burning = false },
		},
		hqs = {
			{ id = 601, ally = 2, hp = 2400, maxHp = 3200, built = true, active = true, burning = false },
		},
		fieldBattles = {
			{ id = 77, nA = 300, nB = 250, armiesA = 1, armiesB = 1, age = 12, maxDur = 120 },
		},
	}
end

print("== 6.5.5 Реальное модальное окно Hud.openRedirect (все 11 проверок)")
do
	local Hud, App, screen, sent = loadAll(1280, 720, 0)
	App.me = { uid = 1, ally = { id = 1, name = "Север" } }
	App.world = makeTestWorld()

	-- 1. Окно появляется, когда свободных армий нет, но есть перенаправляемые
	check("UI #1: свободных армий 0, перенаправляемых ровно 2",
		#Hud.freeMarches() == 0 and #Hud.redirectableMarches() == 2)
	local modal = Hud.openRedirect("Осада штаба врага", function(m)
		App.cmd("attack_hq", m.id, 2, true)
	end)
	check("UI #1: настоящее модальное окно создано в ScreenGui", modal ~= nil and screen:FindFirstChild("RedirectModal") ~= nil)

	-- 2. Список содержит ТОЛЬКО перенаправляемые армии игрока (101 и 102; нет 103 back, 104 fight, 201 enemy)
	local list = modal:FindFirstChild("MarchList", true)
	check("UI #2: список показывает ровно армии 101 и 102",
		list ~= nil
		and list:FindFirstChild("Row_101") ~= nil
		and list:FindFirstChild("Row_102") ~= nil
		and list:FindFirstChild("Row_103") == nil
		and list:FindFirstChild("Row_104") == nil
		and list:FindFirstChild("Row_201") == nil)

	-- 3. Отображаются командир, количество войск, текущее задание и собранный груз
	local row101 = list:FindFirstChild("Row_101")
	local t1 = row101:FindFirstChild("RowTitle").Text
	local t2 = row101:FindFirstChild("RowSub").Text
	check("UI #3: отображаются командир, войска, задание и собранный груз",
		t1:find("Сципион", 1, true) ~= nil
		and t1:find("420", 1, true) ~= nil
		and t2:find("Сбор ресурсов", 1, true) ~= nil
		and t2:find("Еда 180", 1, true) ~= nil
		and t2:find("Дерево 45", 1, true) ~= nil
		and t2:find("Золото 12", 1, true) ~= nil,
		t1 .. " | " .. t2)

	-- 4. Выбор армии НЕ отправляет команду
	row101:FindFirstChild("PickBtn_101"):_click()
	check("UI #4: простое нажатие «Выбрать» НЕ отправляет команду", #sent == 0)

	-- 5. Появляется экран подтверждения с предупреждением и грузом
	local confirmText = modal:FindFirstChild("ConfirmText", true)
	local confirmBtn = modal:FindFirstChild("ConfirmBtn", true)
	local backBtn = modal:FindFirstChild("BackBtn", true)
	check("UI #5: экран подтверждения показывает предупреждение и сохранность груза",
		confirmText ~= nil and confirmBtn ~= nil and backBtn ~= nil
		and confirmText.Text:find("Предыдущее задание будет прекращено", 1, true) ~= nil
		and confirmText.Text:find("Еда 180", 1, true) ~= nil)

	-- 6. Кнопка «Назад» возвращает к списку без отправки команды
	backBtn:_click()
	local modalBack = screen:FindFirstChild("RedirectModal")
	check("UI #6: «Назад» возвращает к списку армий без отправки",
		#sent == 0 and modalBack ~= nil and modalBack:FindFirstChild("MarchList", true) ~= nil)

	-- 7. Кнопка закрытия «✕» отменяет действие
	modalBack:FindFirstChild("CloseBtn", true):_click()
	check("UI #7: «✕» закрывает окно и отменяет действие",
		#sent == 0 and screen:FindFirstChild("RedirectModal") == nil)

	-- 8, 9, 10, 11. Все 4 настоящих действия из Hud.describeSelection() с ПРОВЕРКОЙ ВСЕХ АРГУМЕНТОВ
	local cases = {
		{ label = "attack_march", sel = { kind = "march", id = 201 }, expectAction = "attack_march", expectArg2 = 102, expectArg3 = 201, expectArg4 = true },
		{ label = "attack_flag", sel = { kind = "flag", id = 501 }, expectAction = "attack_flag", expectArg2 = 102, expectArg3 = 501, expectArg4 = true },
		{ label = "attack_hq", sel = { kind = "hq", id = 601 }, expectAction = "attack_hq", expectArg2 = 102, expectArg3 = 2, expectArg4 = true },
		{ label = "reinforce_battle", sel = { kind = "fb", id = 77 }, expectAction = "reinforce_battle", expectArg2 = 77, expectArg3 = 102, expectArg4 = true },
	}
	for _, cs in ipairs(cases) do
		local log = {}
		App.cmd = function(...) log[#log + 1] = { ... } end
		local _, _, btn1 = Hud.describeSelection(cs.sel)
		local opened = false
		if btn1 and btn1.text == "Перенаправить..." then
			btn1.fn()
			opened = screen:FindFirstChild("RedirectModal") ~= nil
		end
		local noImmediate = (#log == 0)
		local mEl = screen:FindFirstChild("RedirectModal")
		if mEl then
			-- Проверка: закрытие до подтверждения не отправляет команду
			mEl:FindFirstChild("CloseBtn", true):_click()
			local closedClean = (#log == 0 and screen:FindFirstChild("RedirectModal") == nil)
			-- Снова открываем и идём до подтверждения
			btn1.fn()
			mEl = screen:FindFirstChild("RedirectModal")
			local noAfterReopen = (#log == 0)
			mEl:FindFirstChild("PickBtn_102", true):_click()
			local stillNone = (#log == 0)
			mEl:FindFirstChild("ConfirmBtn", true):_click()
			local cmd = log[1]
			local exactArgs = cmd ~= nil
				and cmd[1] == cs.expectAction
				and cmd[2] == cs.expectArg2
				and cmd[3] == cs.expectArg3
				and cmd[4] == cs.expectArg4
				and #log == 1
			check("UI #8-11 (" .. cs.label .. "): все 4 аргумента + 0 до подтверждения + 1 после + отмена 0",
				opened and noImmediate and closedClean and noAfterReopen and stillNone and exactArgs,
				cmd and string.format("got=%s(%s,%s,%s) count=%d exp=%s(%s,%s,%s)",
					tostring(cmd[1]), tostring(cmd[2]), tostring(cmd[3]), tostring(cmd[4]), #log,
					tostring(cs.expectAction), tostring(cs.expectArg2), tostring(cs.expectArg3), tostring(cs.expectArg4)) or "nil")
		else
			check("UI #8-11 (" .. cs.label .. "): окно не открылось", false)
		end
	end

	-- РЕАЛЬНЫЙ runtime-тест кнопки «Подкрепить» в Panels.luau (не поиск строки!)
	local function findButtonByText(root, txt)
		for _, ch in ipairs(root:GetChildren()) do
			if ch.ClassName == "TextButton" and ch.Text == txt then return ch end
			local sub = findButtonByText(ch, txt)
			if sub then return sub end
		end
		return nil
	end
	local pHud, pApp, pScreen, _, _, _, _, pLoad = loadAll(1280, 720, 0)
	local pKit = pLoad("Client/Ui/Kit.luau")
	local Panels = pLoad("Client/Ui/Panels.luau")
	pApp.me = {
		uid = 1,
		ally = { id = 1, name = "Север", tag = "SVR", role = "leader" },
		allyStrategy = {
			flags = 0,
			flagLimit = 5,
			hq = { hp = 1000, maxHp = 1000, x = 0, z = 0, alive = true },
			treasury = { food = 0, wood = 0, stone = 0, gold = 0 },
			altars = { gather = 0, atk = 0, def = 0, prod = 0 },
			log = {},
			officers = {},
			maxMembers = 15,
		},
		allies = {}, invites = {}, cmds = {},
		res = { food = 0, wood = 0, stone = 0, gold = 0 },
	}
	pApp.world = makeTestWorld()
	pKit.init(pScreen)
	Panels.build(pScreen)
	Panels.allyDetail = {
		id = 1, name = "Север", tag = "SVR", members = {}, wars = {}, allies = {}, history = {},
	}
	Panels.allyDir = { items = {}, page = 1, hasMore = false }
	Panels.detailAt = os.clock()
	Panels.dirAt = os.clock()
	local pLog = {}
	pApp.cmd = function(...) pLog[#pLog + 1] = { ... } end
	pKit.open("ally")
	Panels.refresh()
	local reinfBtn = Panels.allyMine and findButtonByText(Panels.allyMine, "Подкрепить") or nil
	check("UI Panels.luau: реальная кнопка «Подкрепить» создана в панели альянса", reinfBtn ~= nil)
	if reinfBtn then
		local beforeClick = #pLog
		reinfBtn:_click()
		local pModal = pScreen:FindFirstChild("RedirectModal")
		local afterOpen = (#pLog == beforeClick)
		if pModal then
			pModal:FindFirstChild("PickBtn_102", true):_click()
			local afterPick = (#pLog == beforeClick)
			pModal:FindFirstChild("ConfirmBtn", true):_click()
			local pCmd = pLog[beforeClick + 1]
			local okPanelCmd = pCmd ~= nil
				and pCmd[1] == "reinforce_battle"
				and pCmd[2] == 77
				and pCmd[3] == 102
				and pCmd[4] == true
				and (#pLog - beforeClick) == 1
			check("UI Panels.luau: «Подкрепить» -> реальное окно -> reinforce_battle(77,102,true)",
				afterOpen and afterPick and okPanelCmd,
				pCmd and string.format("%s(%s,%s,%s) count=%d", tostring(pCmd[1]), tostring(pCmd[2]), tostring(pCmd[3]), tostring(pCmd[4]), #pLog - beforeClick) or "nil")
		else
			check("UI Panels.luau: модальное окно перенаправления не открылось", false)
		end
	end
end

print("== 6.5.5 Адаптивная геометрия окна перенаправления (5 разрешений + notch)")
do
	local sizes = {
		{ w = 320, h = 568, inset = 0 },
		{ w = 360, h = 640, inset = 36 },
		{ w = 390, h = 844, inset = 44 },
		{ w = 768, h = 1024, inset = 0 },
		{ w = 1280, h = 720, inset = 0 },
	}
	for _, s in ipairs(sizes) do
		local Hud, App, screen = loadAll(s.w, s.h, s.inset)
		App.me = { uid = 1, ally = { id = 1, name = "Север" } }
		App.world = makeTestWorld()
		local geo = Hud.computeRedirectRect(s.w, s.h, s.inset)
		local modal = Hud.openRedirect("Проверка экрана", function() end)
		local box = modal and modal:FindFirstChild("RedirectBox")
		local fits = geo.x >= 0 and geo.y >= s.inset
			and (geo.x + geo.w) <= s.w and (geo.y + geo.h) <= s.h
			and geo.btnH >= 34
			and box ~= nil
			and box.Size.X.Offset == geo.w and box.Size.Y.Offset == geo.h
		check(string.format("Geo %dx%d (inset=%d): помещается и не перекрывает системные области", s.w, s.h, s.inset),
			fits, string.format("box=%dx%d @(%d,%d) btnH=%d", geo.w, geo.h, geo.x, geo.y, geo.btnH))
		-- Проверяем длинный список из 12 армий — ScrollingFrame должен включать прокрутку
		for i = 1, 10 do
			App.world.marches[#App.world.marches + 1] = {
				id = 300 + i, uid = 1, owner = "Игрок1", color = 1, cmd = "s", cn = "Командир" .. i,
				st = "gather", kind = "node", tid = i, n = 100 + i, free = false, redirectable = true,
			}
		end
		local modalLong = Hud.openRedirect("Длинный список", function() end)
		local sc = modalLong:FindFirstChild("MarchList", true)
		check(string.format("Geo %dx%d: длинный список (12 армий) имеет CanvasSize > высоты окна", s.w, s.h),
			sc ~= nil and sc.CanvasSize.Y.Offset > geo.h)
	end
end

print(string.format("\nИТОГ redirect_ui_sim: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	os.exit(1)
end
