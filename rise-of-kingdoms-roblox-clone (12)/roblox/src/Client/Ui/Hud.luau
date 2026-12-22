--[[
	Blockdoms — основной экран (StarterPlayerScripts/Client/Ui/Hud).
	Адаптивный интерфейс с учётом GuiService:GetGuiInset(), единая навигация без дублей,
	вертикальный стек баннеров событий, задания с реальным прогрессом и наградами,
	карточка выбранного объекта с полосой прочности/строительства.
]]
local GuiService = game:GetService("GuiService")
local UIS = game:GetService("UserInputService")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Kit = require(script.Parent:WaitForChild("Kit"))
local App = require(script.Parent.Parent:WaitForChild("App"))
local Camera = require(script.Parent.Parent:WaitForChild("Camera"))
local Visuals = require(script.Parent.Parent:WaitForChild("Visuals"))

local Hud = {}
local R = {
	dockBtns = {},
	hotkeyBadges = {},
	questRows = {},
	tasksCollapsed = false,
	lastMetrics = nil,
}
local C = Kit.C

local function rgb(c)
	return Color3.fromRGB(c[1], c[2], c[3])
end

local DOCK = {
	{ id = "build", text = "Строить", key = "B" },
	{ id = "march", text = "Поход", key = "M" },
	{ id = "heroes", text = "Герои", key = "H" },
	{ id = "tasks", text = "Задания", key = "T" },
	{ id = "ally", text = "Альянс", key = "L" },
	{ id = "map", text = "Карта", key = "K" },
	{ id = "rank", text = "Рейтинг", key = "R" },
	{ id = "shop", text = "Магазин", key = "O" },
	{ id = "help", text = "Помощь", key = "F1" },
}

local THREAT_EVENT_KEYS = {
	forge = true,
	raid = true,
	siege = true,
	war = true,
	storm = true,
	ambush = true,
}

local function hasKeyboard()
	local ok, res = pcall(function()
		return UIS.KeyboardEnabled == true
	end)
	return ok and res == true
end

local function readTopInset()
	local ok, inset = pcall(function()
		return GuiService:GetGuiInset()
	end)
	if ok and inset then
		return math.max(0, math.floor((inset.Y or 0) + 0.5))
	end
	return 0
end

local function readViewport()
	local cam = workspace.CurrentCamera
	if cam and cam.ViewportSize and cam.ViewportSize.X > 0 and cam.ViewportSize.Y > 0 then
		return cam.ViewportSize.X, cam.ViewportSize.Y
	end
	return 1280, 720
end

-- Чистый расчёт геометрии под любое разрешение и безопасный отступ Roblox
function Hud.computeMetrics(vpW, vpH, topInset)
	vpW = math.max(320, vpW or 1280)
	vpH = math.max(320, vpH or 720)
	topInset = math.max(0, topInset or 0)

	local phone = vpW < 640
	local tablet = vpW >= 640 and vpW < 1024
	local topBarH = phone and 84 or 56
	local topTotal = topInset + topBarH
	local sidePad = phone and 6 or 10

	local dockGap = phone and 4 or 6
	local dockMargin = phone and 6 or 10
	local dockAvail = vpW - dockMargin * 2
	local dockCount = #DOCK
	local fitBtnW = math.floor((dockAvail - dockGap * (dockCount - 1)) / dockCount)
	local dockScroll = fitBtnW < 62
	local dockBtnW = dockScroll and 72 or math.clamp(fitBtnW, 64, 108)
	local dockBtnH = phone and 42 or 48
	local dockBottom = phone and 6 or 10

	local tasksW = phone and math.min(220, vpW - 16) or (tablet and 228 or 252)
	local resChipW = phone and math.clamp(math.floor((vpW - sidePad * 2 - 12) / 4), 70, 96) or (tablet and 104 or 122)

	return {
		vpW = vpW,
		vpH = vpH,
		topInset = topInset,
		phone = phone,
		tablet = tablet,
		topBarH = topBarH,
		topTotal = topTotal,
		sidePad = sidePad,
		dockGap = dockGap,
		dockMargin = dockMargin,
		dockBtnW = dockBtnW,
		dockBtnH = dockBtnH,
		dockBottom = dockBottom,
		dockScroll = dockScroll,
		dockTextSize = phone and 11 or (dockBtnW < 82 and 11 or 12),
		trayBottom = dockBottom + dockBtnH + 6,
		tasksW = tasksW,
		resChipW = resChipW,
		showHotkeys = hasKeyboard() and not phone,
		bannerMaxW = math.min(540, math.max(220, vpW - (phone and 24 or (tasksW * 2 + 40)))),
		infoW = phone and math.min(280, vpW - 16) or 300,
	}
end

-- Компактные векторные иконки ресурсов (работают на всех устройствах без шрифтовых проблем)
local function makeResBadge(parent, key, col, size)
	local f = Kit.new("Frame", {
		BackgroundColor3 = Color3.fromRGB(16, 36, 76),
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(size, size),
		ZIndex = 7,
	}, parent)
	Kit.corner(f, 7)
	Kit.stroke(f, col, 1.3)
	if key == "food" then
		-- Колос / сноп еды
		Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 0.84, 0), Size = UDim2.fromScale(0.18, 0.62), ZIndex = 8 }, f)
		Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.32, 0, 0.42, 0), Size = UDim2.fromScale(0.26, 0.16), Rotation = -32, ZIndex = 8 }, f)
		Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.68, 0, 0.42, 0), Size = UDim2.fromScale(0.26, 0.16), Rotation = 32, ZIndex = 8 }, f)
		Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.32, 0, 0.62, 0), Size = UDim2.fromScale(0.24, 0.14), Rotation = -32, ZIndex = 8 }, f)
		Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.68, 0, 0.62, 0), Size = UDim2.fromScale(0.24, 0.14), Rotation = 32, ZIndex = 8 }, f)
	elseif key == "wood" then
		-- Дерево: ствол + две ярусные кроны
		Kit.new("Frame", { BackgroundColor3 = Color3.fromRGB(145, 96, 52), BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 0.86, 0), Size = UDim2.fromScale(0.22, 0.30), ZIndex = 8 }, f)
		local c1 = Kit.new("Frame", { BackgroundColor3 = Color3.fromRGB(92, 186, 86), BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.52, 0), Size = UDim2.fromScale(0.66, 0.28), ZIndex = 9 }, f)
		Kit.corner(c1, 4)
		local c2 = Kit.new("Frame", { BackgroundColor3 = Color3.fromRGB(118, 214, 108), BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.30, 0), Size = UDim2.fromScale(0.46, 0.26), ZIndex = 9 }, f)
		Kit.corner(c2, 4)
	elseif key == "stone" then
		-- Каменный блок (грань)
		local r1 = Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.46, 0, 0.58, 0), Size = UDim2.fromScale(0.58, 0.44), Rotation = -12, ZIndex = 8 }, f)
		Kit.corner(r1, 3)
		local r2 = Kit.new("Frame", { BackgroundColor3 = col:Lerp(Color3.new(1, 1, 1), 0.28), BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.60, 0, 0.40, 0), Size = UDim2.fromScale(0.38, 0.30), Rotation = 18, ZIndex = 9 }, f)
		Kit.corner(r2, 3)
	else
		-- Золотая монета
		local coin = Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 0), Size = UDim2.fromScale(0.68, 0.68), ZIndex = 8 }, f)
		Kit.corner(coin, 99)
		local inner = Kit.new("Frame", { BackgroundColor3 = col:Lerp(Color3.fromRGB(160, 100, 10), 0.45), BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 0), Size = UDim2.fromScale(0.44, 0.44), ZIndex = 9 }, coin)
		Kit.corner(inner, 99)
	end
	return f
end

local function buildTop(screen)
	local bar = Kit.new("Frame", {
		Name = "TopBar",
		BackgroundColor3 = Color3.fromRGB(8, 20, 46),
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, 0, 0, 56),
		ZIndex = 5,
	}, screen)
	Kit.new("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(16, 40, 88), Color3.fromRGB(6, 16, 36)), Rotation = 90 }, bar)
	Kit.new("Frame", {
		Name = "GoldLine",
		BackgroundColor3 = C.gold,
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 1.5),
		ZIndex = 6,
	}, bar)
	R.topBar = bar

	local content = Kit.new("Frame", {
		Name = "Content",
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, 0, 0, 56),
		ZIndex = 6,
	}, bar)
	R.topContent = content

	local brand = Kit.new("Frame", { Name = "Brand", BackgroundTransparency = 1, Position = UDim2.fromOffset(10, 6), Size = UDim2.fromOffset(132, 42), ZIndex = 6 }, content)
	R.logo = Kit.label(brand, "BLOCKDOMS", 15, { Position = UDim2.fromOffset(0, 0), Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi, TextWrapped = false, ZIndex = 7 })
	R.worldLv = Kit.label(brand, "Мир ур. 1", 11, { Position = UDim2.fromOffset(0, 22), Size = UDim2.new(1, 0, 0, 18), TextColor3 = C.sub, TextWrapped = false, ZIndex = 7 })
	R.brand = brand

	-- Верхний правый угол освобождён под профиль (очки) и меню/настройки — без дублей нижнего меню
	local right = Kit.new("Frame", { Name = "Right", BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 9), Size = UDim2.fromOffset(224, 38), ZIndex = 6 }, content)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Right, VerticalAlignment = Enum.VerticalAlignment.Center }, right)
	R.scoreBtn = Kit.button(right, "Очки 0", function()
		Kit.open("profile")
	end, { Name = "ProfileBtn", Size = UDim2.fromOffset(134, 36), TextSize = 12, ZIndex = 7, BackgroundColor3 = C.card, TextColor3 = C.goldHi })
	Kit.stroke(R.scoreBtn, C.gold, 1.3)
	R.menuBtn = Kit.button(right, "Меню", function()
		Kit.open("settings")
	end, { Name = "MenuBtn", Size = UDim2.fromOffset(80, 36), TextSize = 12, ZIndex = 7, BackgroundColor3 = Color3.fromRGB(36, 56, 98), TextColor3 = C.text })
	Kit.stroke(R.menuBtn, C.gold, 1.1)
	R.right = right

	local resRow = Kit.new("ScrollingFrame", {
		Name = "Resources",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(146, 6),
		Size = UDim2.new(1, -384, 0, 44),
		ScrollBarThickness = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ZIndex = 6,
	}, content)
	R.resLayout = Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 5), HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center }, resRow)
	R.resRow = resRow
	R.res = {}
	for _, k in ipairs(Config.Res) do
		local chip = Kit.card(resRow, { Name = "Res_" .. k, Size = UDim2.fromOffset(122, 40), BackgroundColor3 = Color3.fromRGB(10, 26, 60), ZIndex = 6 })
		Kit.stroke(chip, rgb(Config.ResColor[k]), 1.2)
		local badge = makeResBadge(chip, k, rgb(Config.ResColor[k]), 24)
		badge.Position = UDim2.fromOffset(6, 8)
		local nameLbl = Kit.label(chip, Kit.resLabel(k, false), 9, { Position = UDim2.fromOffset(34, 1), Size = UDim2.new(1, -38, 0, 11), TextColor3 = C.sub, TextWrapped = false, ZIndex = 7 })
		local amount = Kit.label(chip, "0", 12, { Position = UDim2.fromOffset(34, 12), Size = UDim2.new(1, -38, 0, 15), Font = Enum.Font.GothamBold, TextWrapped = false, ZIndex = 7 })
		local rate = Kit.label(chip, "", 9, { Position = UDim2.fromOffset(34, 27), Size = UDim2.new(1, -38, 0, 11), TextColor3 = C.good, TextWrapped = false, Visible = false, ZIndex = 7 })
		R.res[k] = { name = nameLbl, amount = amount, rate = rate, chip = chip, badge = badge }
	end
end

local function buildDock(screen)
	local dock = Kit.new("Frame", {
		Name = "Dock",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -10),
		Size = UDim2.new(1, -20, 0, 52),
		BackgroundTransparency = 1,
		ZIndex = 6,
	}, screen)
	local row = Kit.new("ScrollingFrame", {
		Name = "DockRow",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		ScrollBarThickness = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.X,
		ScrollingDirection = Enum.ScrollingDirection.X,
		ZIndex = 6,
	}, dock)
	local layout = Kit.new("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 6),
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, row)
	R.dock = dock
	R.dockRow = row
	R.dockLayout = layout
	R.dockBtns = {}
	R.hotkeyBadges = {}
	for i, d in ipairs(DOCK) do
		local b = Kit.button(row, d.text, function()
			Hud.open(d.id)
		end, {
			Name = "Dock_" .. d.id,
			LayoutOrder = i,
			Size = UDim2.fromOffset(102, 46),
			TextSize = 12,
			TextWrapped = false,
			ZIndex = 7,
			BackgroundColor3 = Color3.fromRGB(22, 54, 114),
			TextColor3 = C.text,
		})
		Kit.stroke(b, C.gold, 1.2)
		-- Компактный бейдж горячей клавиши (виден только при подключённой клавиатуре)
		local hk = Kit.new("TextLabel", {
			Name = "Hotkey",
			BackgroundColor3 = Color3.fromRGB(10, 24, 54),
			BackgroundTransparency = 0.15,
			BorderSizePixel = 0,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, -3, 0, 3),
			Size = UDim2.fromOffset(d.key == "F1" and 20 or 16, 13),
			Text = d.key,
			TextColor3 = C.goldHi,
			Font = Enum.Font.GothamBold,
			TextSize = 8,
			Visible = hasKeyboard(),
			ZIndex = 8,
		}, b)
		Kit.corner(hk, 4)
		R["dock_" .. d.id] = b
		R.dockBtns[d.id] = b
		R.hotkeyBadges[d.id] = hk
	end
end

local function makeTaskRow(parent, idx)
	local row = Kit.card(parent, {
		Name = "QuestRow_" .. idx,
		LayoutOrder = idx,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = Color3.fromRGB(12, 30, 68),
		Visible = false,
		ZIndex = 7,
	})
	Kit.pad(row, 6)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, row)
	local text = Kit.label(row, "", 12, {
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		ZIndex = 8,
	})
	local barBg, barFill = Kit.bar(row, 0, C.blue)
	barBg.LayoutOrder = 2
	barBg.Size = UDim2.new(1, 0, 0, 6)
	barBg.ZIndex = 8
	barFill.ZIndex = 9
	local reward = Kit.label(row, "", 10, {
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		TextColor3 = C.goldHi,
		Visible = false,
		ZIndex = 8,
	})
	return { card = row, text = text, barBg = barBg, barFill = barFill, reward = reward }
end

local function buildPanels(screen)
	-- лента походов над меню
	R.tray = Kit.new("Frame", {
		Name = "Tray",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -66),
		Size = UDim2.new(1, -20, 0, 56),
		BackgroundTransparency = 1,
		ZIndex = 6,
	}, screen)
	local trayRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 6 }, R.tray)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center }, trayRow)
	R.trayRow = trayRow

	-- вертикальный стек баннеров событий и тревог (без наложения друг на друга)
	local banners = Kit.new("Frame", {
		Name = "BannerStack",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 64),
		Size = UDim2.fromOffset(520, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		ZIndex = 8,
	}, screen)
	Kit.new("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, 6),
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, banners)
	R.bannerStack = banners

	R.alert = Kit.card(banners, {
		Name = "Alert",
		LayoutOrder = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.threatRed,
		Visible = false,
		ZIndex = 8,
	})
	Kit.pad(R.alert, 6)
	R.alertStroke = Kit.stroke(R.alert, C.threatStroke, 1.4)
	R.alertText = Kit.label(R.alert, "", 12, {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextWrapped = true,
		Font = Enum.Font.GothamBold,
		ZIndex = 9,
	})

	R.event = Kit.card(banners, {
		Name = "Event",
		LayoutOrder = 2,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = C.eventBlue,
		Visible = false,
		ZIndex = 8,
	})
	Kit.pad(R.event, 5)
	R.eventStroke = Kit.stroke(R.event, C.eventBlueStroke, 1.2)
	R.eventText = Kit.label(R.event, "", 11, {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextWrapped = true,
		Font = Enum.Font.GothamMedium,
		ZIndex = 9,
	})

	-- карточка заданий слева (адаптивная высота по содержимому, без обрезания текста)
	R.tasks = Kit.frame(screen, {
		Name = "Tasks",
		Position = UDim2.fromOffset(10, 66),
		Size = UDim2.fromOffset(252, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		ZIndex = 6,
	})
	Kit.pad(R.tasks, 8)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, R.tasks)

	local header = Kit.new("Frame", { Name = "Header", LayoutOrder = 1, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 22), ZIndex = 7 }, R.tasks)
	R.tasksTitle = Kit.label(header, "Задания дня", 13, {
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, -28, 1, 0),
		Font = Enum.Font.GothamBlack,
		TextColor3 = C.goldHi,
		TextWrapped = false,
		ZIndex = 8,
	})
	R.tasksToggle = Kit.button(header, "–", function()
		R.tasksCollapsed = not R.tasksCollapsed
		R.tasksToggle.Text = R.tasksCollapsed and "+" or "–"
		if R.tasksBody then
			R.tasksBody.Visible = not R.tasksCollapsed
		end
	end, {
		Name = "TasksToggle",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(22, 20),
		TextSize = 13,
		BackgroundColor3 = Color3.fromRGB(30, 56, 108),
		TextColor3 = C.goldHi,
		ZIndex = 9,
	})

	R.tasksBody = Kit.new("Frame", {
		Name = "Body",
		LayoutOrder = 2,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		ZIndex = 7,
	}, R.tasks)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, R.tasksBody)

	-- Текст обучения (используется только во время туториала)
	R.tasksText = Kit.label(R.tasksBody, "", 12, {
		LayoutOrder = 0,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		Visible = false,
		ZIndex = 8,
	})
	R.tasksBar, R.tasksFill = Kit.bar(R.tasksBody, 0, C.green)
	R.tasksBar.LayoutOrder = 1
	R.tasksBar.Size = UDim2.new(1, 0, 0, 7)
	R.tasksBar.Visible = false

	R.questRows = {}
	for i = 1, 4 do
		R.questRows[i] = makeTaskRow(R.tasksBody, 10 + i)
	end

	R.tasksOpenBtn = Kit.button(R.tasksBody, "Открыть задания", function()
		Kit.open("tasks")
	end, {
		Name = "OpenTasksBtn",
		LayoutOrder = 20,
		Size = UDim2.new(1, 0, 0, 26),
		TextSize = 11,
		BackgroundColor3 = Color3.fromRGB(32, 72, 146),
		TextColor3 = C.text,
		Visible = false,
		ZIndex = 8,
	})

	-- карточка выбранного объекта (с полосой реального прогресса строительства / прочности)
	R.info = Kit.frame(screen, {
		Name = "Info",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -10, 1, -124),
		Size = UDim2.fromOffset(300, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		ZIndex = 9,
	})
	Kit.pad(R.info, 12)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 7), SortOrder = Enum.SortOrder.LayoutOrder }, R.info)

	local infoHdr = Kit.new("Frame", { LayoutOrder = 1, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 26), ZIndex = 10 }, R.info)
	R.infoTitle = Kit.label(infoHdr, "", 15, {
		Position = UDim2.fromOffset(0, 0),
		Size = UDim2.new(1, -34, 1, 0),
		TextColor3 = C.goldHi,
		Font = Enum.Font.GothamBlack,
		TextWrapped = true,
		ZIndex = 10,
	})
	R.infoClose = Kit.button(infoHdr, "X", function()
		Hud.select(nil)
	end, {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 0),
		Size = UDim2.fromOffset(26, 26),
		BackgroundColor3 = C.red,
		TextColor3 = C.text,
		TextSize = 12,
		ZIndex = 11,
	})

	R.infoBar, R.infoFill = Kit.bar(R.info, 0, C.green)
	R.infoBar.LayoutOrder = 2
	R.infoBar.Size = UDim2.new(1, 0, 0, 8)
	R.infoBar.Visible = false
	R.infoBar.ZIndex = 10
	R.infoFill.ZIndex = 11

	R.infoText = Kit.label(R.info, "", 12, {
		LayoutOrder = 3,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		ZIndex = 10,
	})

	local infoBtns = Kit.new("Frame", { LayoutOrder = 4, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 36), ZIndex = 10 }, R.info)
	R.infoA = Kit.button(infoBtns, "", function()
		Hud.infoAction("A")
	end, { Size = UDim2.new(0.5, -4, 1, 0), Position = UDim2.fromOffset(0, 0), TextSize = 12, ZIndex = 11 })
	R.infoB = Kit.button(infoBtns, "", function()
		Hud.infoAction("B")
	end, { Size = UDim2.new(0.5, -4, 1, 0), Position = UDim2.new(0.5, 4, 0, 0), BackgroundColor3 = C.blue, TextColor3 = C.text, TextSize = 12, ZIndex = 11 })
end

-- Применяет адаптивную геометрию с учётом ViewportSize и GuiService:GetGuiInset()
function Hud.applyLayout(vpW, vpH, topInset)
	local m = Hud.computeMetrics(vpW, vpH, topInset)
	R.lastMetrics = m
	if not R.topBar then
		return m
	end

	R.topBar.Size = UDim2.new(1, 0, 0, m.topTotal)
	R.topContent.Position = UDim2.fromOffset(0, m.topInset)
	R.topContent.Size = UDim2.new(1, 0, 0, m.topBarH)

	if m.phone then
		R.brand.Position = UDim2.fromOffset(m.sidePad, 4)
		R.brand.Size = UDim2.fromOffset(118, 34)
		R.logo.TextSize = 13
		R.worldLv.TextSize = 10
		R.right.Position = UDim2.new(1, -m.sidePad, 0, 4)
		R.right.Size = UDim2.fromOffset(194, 34)
		R.scoreBtn.Size = UDim2.fromOffset(116, 32)
		R.menuBtn.Size = UDim2.fromOffset(68, 32)
		R.resRow.Position = UDim2.fromOffset(m.sidePad, 40)
		R.resRow.Size = UDim2.new(1, -m.sidePad * 2, 0, 40)
	else
		R.brand.Position = UDim2.fromOffset(m.sidePad, 6)
		R.brand.Size = UDim2.fromOffset(132, 42)
		R.logo.TextSize = 15
		R.worldLv.TextSize = 11
		R.right.Position = UDim2.new(1, -m.sidePad, 0, 9)
		R.right.Size = UDim2.fromOffset(224, 38)
		R.scoreBtn.Size = UDim2.fromOffset(134, 36)
		R.menuBtn.Size = UDim2.fromOffset(80, 36)
		R.resRow.Position = UDim2.fromOffset(146, 6)
		R.resRow.Size = UDim2.new(1, -384, 0, 44)
	end

	for _, k in ipairs(Config.Res) do
		local r = R.res[k]
		if r then
			r.chip.Size = UDim2.fromOffset(m.resChipW, m.phone and 36 or 40)
			r.name.Text = Kit.resLabel(k, m.phone or m.tablet)
			if m.phone then
				r.badge.Size = UDim2.fromOffset(20, 20)
				r.badge.Position = UDim2.fromOffset(4, 8)
				r.name.Position = UDim2.fromOffset(27, 1)
				r.amount.Position = UDim2.fromOffset(27, 12)
				r.rate.Position = UDim2.fromOffset(27, 24)
			else
				r.badge.Size = UDim2.fromOffset(24, 24)
				r.badge.Position = UDim2.fromOffset(6, 8)
				r.name.Position = UDim2.fromOffset(34, 1)
				r.amount.Position = UDim2.fromOffset(34, 12)
				r.rate.Position = UDim2.fromOffset(34, 27)
			end
		end
	end

	-- Нижнее меню: выравнивание по центру когда всё помещается, и по левому краю при скролле на узких телефонах
	R.dock.Position = UDim2.new(0.5, 0, 1, -m.dockBottom)
	R.dock.Size = UDim2.new(1, -m.dockMargin * 2, 0, m.dockBtnH + 4)
	R.dockLayout.Padding = UDim.new(0, m.dockGap)
	R.dockLayout.HorizontalAlignment = m.dockScroll and Enum.HorizontalAlignment.Left or Enum.HorizontalAlignment.Center
	for id, b in pairs(R.dockBtns) do
		b.Size = UDim2.fromOffset(m.dockBtnW, m.dockBtnH)
		b.TextSize = m.dockTextSize
		local hk = R.hotkeyBadges[id]
		if hk then
			hk.Visible = m.showHotkeys
		end
	end

	R.tray.Position = UDim2.new(0.5, 0, 1, -m.trayBottom)
	R.bannerStack.Position = UDim2.new(0.5, 0, 0, m.topTotal + 6)
	R.bannerStack.Size = UDim2.fromOffset(m.bannerMaxW, 0)

	local tasksTop = m.topTotal + (m.phone and 54 or 8)
	R.tasks.Position = UDim2.fromOffset(m.sidePad, tasksTop)
	R.tasks.Size = UDim2.fromOffset(m.tasksW, 0)

	R.info.Position = UDim2.new(1, -m.sidePad, 1, -(m.trayBottom + 60))
	R.info.Size = UDim2.fromOffset(m.infoW, 0)

	Kit.setToastOffset(m.topTotal + 88)
	return m
end

function Hud.updateLayout()
	local vpW, vpH = readViewport()
	return Hud.applyLayout(vpW, vpH, readTopInset())
end

function Hud.getLayoutMetrics()
	return R.lastMetrics
end

function Hud.build(screen)
	R.screen = screen
	buildTop(screen)
	buildPanels(screen)
	buildDock(screen)
	-- Панель режима размещения штаба / флага (работает на ПК и телефоне)
	local pBar = Kit.card(screen, {
		Name = "PlacementBar",
		Size = UDim2.fromOffset(320, 44),
		Position = UDim2.new(0.5, -160, 0, 74),
		BackgroundColor3 = Color3.fromRGB(20, 38, 72),
		Visible = false,
		ZIndex = 20,
	})
	local pLbl = Kit.label(pBar, "Выберите место на карте", 13, {
		Position = UDim2.fromOffset(10, 0),
		Size = UDim2.new(1, -104, 1, 0),
		Font = Enum.Font.GothamBold,
		TextColor3 = C.goldHi,
		ZIndex = 21,
	})
	Kit.button(pBar, "Отмена", function()
		require(script.Parent.Parent:WaitForChild("Visuals")).cancelPlacement()
	end, {
		Size = UDim2.fromOffset(82, 30),
		Position = UDim2.new(1, -90, 0.5, -15),
		TextSize = 12,
		BackgroundColor3 = C.red,
		TextColor3 = C.text,
		ZIndex = 22,
	})
	R.placeBar = pBar
	R.placeLbl = pLbl
	App.on("placement", function(st)
		if not st then
			pBar.Visible = false
			return
		end
		pBar.Visible = true
		local name = st.kind == "hq" and "штаба" or "флага"
		if st.valid then
			pLbl.Text = "Нажмите для постройки " .. name
			pLbl.TextColor3 = C.green
		else
			pLbl.Text = tostring(st.reason or ("Место для " .. name .. " занято"))
			pLbl.TextColor3 = C.red
		end
	end)
	Kit.init(screen)
	Hud.updateLayout()
end

-- Открыть панель из нижнего меню (или по клавише)
function Hud.open(id)
	if id == "march" then
		require(script.Parent:WaitForChild("Panels")).openMarch()
	elseif id == "build" then
		Kit.open("build")
	elseif id == "heroes" then
		Kit.open("heroes")
	elseif id == "tasks" then
		Kit.open("tasks")
	elseif id == "ally" then
		Kit.open("ally")
	elseif id == "map" then
		Kit.open("map")
	elseif id == "rank" then
		App.cmd("rank")
		Kit.open("rank")
	elseif id == "shop" then
		Kit.open("shop")
	elseif id == "help" then
		Kit.open("help")
	elseif id == "profile" then
		Kit.open("profile")
	elseif id == "settings" then
		Kit.open("settings")
	end
end

---------------------------------------------------------------- выбор объекта

local function fmtSec(s)
	return Util.time(s)
end

local function cityOf(uid)
	for _, c in ipairs(App.world and App.world.cities or {}) do
		if c.uid == uid then
			return c
		end
	end
	return nil
end

local function findIn(list, id)
	for _, o in ipairs(list or {}) do
		if o.id == id then
			return o
		end
	end
	return nil
end

local function hpColor(frac)
	if frac >= 0.6 then
		return C.green
	elseif frac >= 0.3 then
		return C.gold
	end
	return C.red
end

-- Строгая клиентская проверка доступности марша: полностью совпадает с Match.isMarchAvailable на сервере.
-- Занятые армии (gather, out с заданием, fight, back, осады, перехваты, подкрепления, алтарь, бой) не считаются свободными.
local function isClientMarchFree(m, uid)
	if not m or m.uid ~= uid then return false end
	if m.free == false then return false end
	if m.st ~= "wait" then return false end
	if m.fieldBattleId or m.interceptId or m.reinforceBattleId or m.siegeFlagId or m.siegeHqId or m.altarId then
		return false
	end
	if m.kind ~= nil or m.tid ~= nil then
		return false
	end
	return (m.n or 0) > 0
end

local function isClientMarchRedirectable(m, uid)
	if not m or m.uid ~= uid then return false end
	if m.redirectable == false then return false end
	if m.st == "back" or m.st == "fight" then return false end
	if m.fieldBattleId then return false end
	return (m.n or 0) > 0
end

local selectedFreeIdx = 1

function Hud.freeMarches()
	local out = {}
	local me, w = App.me, App.world
	if not me or not w then return out end
	for _, m in ipairs(w.marches or {}) do
		if isClientMarchFree(m, me.uid) then
			out[#out + 1] = m
		end
	end
	return out
end

function Hud.redirectableMarches()
	local out = {}
	local me, w = App.me, App.world
	if not me or not w then return out end
	for _, m in ipairs(w.marches or {}) do
		if isClientMarchRedirectable(m, me.uid) then
			out[#out + 1] = m
		end
	end
	return out
end

function Hud.pickFreeMarch()
	local list = Hud.freeMarches()
	if #list == 0 then return nil, 0 end
	local idx = ((selectedFreeIdx - 1) % #list) + 1
	return list[idx], #list
end

local function cycleBtnSpec()
	local m, n = Hud.pickFreeMarch()
	if n < 2 or not m then return nil end
	return {
		text = "Армия: " .. tostring(m.cn or ("#" .. m.id)) .. " (" .. n .. ")",
		fn = function()
			selectedFreeIdx = selectedFreeIdx + 1
			Hud.refresh()
		end,
	}
end

local function describeMarchTask(m)
	if m.siegeHqId then return "Осада штаба" end
	if m.siegeFlagId then return "Осада флага" end
	if m.reinforceBattleId then return "Подкрепление боя #" .. tostring(m.reinforceBattleId) end
	if m.interceptId then return "Перехват армии #" .. tostring(m.interceptId) end
	if m.st == "gather" then return "Сбор ресурсов" end
	if m.altarId or m.kind == "altar" then
		return (m.st == "wait") and "Охрана алтаря" or "Поход к алтарю"
	end
	if m.kind == "node" then return "Поход за ресурсами" end
	if m.kind == "camp" then return "Атака лагеря" end
	if m.kind == "post" then return "Атака крепости" end
	if m.kind == "fort" then return "Штурм цитадели" end
	if m.kind == "city" then return "Осада города" end
	if m.st == "back" then return "Возвращается домой" end
	if m.st == "fight" or m.fieldBattleId then return "В активном бою" end
	if m.st == "wait" then return "Ожидание" end
	return "В пути"
end

local function formatCargo(cargo)
	if type(cargo) ~= "table" then return nil end
	local names = { { "food", "Еда" }, { "wood", "Дерево" }, { "stone", "Камень" }, { "gold", "Золото" } }
	local out = {}
	for _, pair in ipairs(names) do
		local v = math.floor(cargo[pair[1]] or 0)
		if v > 0 then
			out[#out + 1] = pair[2] .. " " .. Util.fmt(v)
		end
	end
	return (#out > 0) and table.concat(out, " · ") or nil
end

local function closeRedirectModal()
	if R.redirectModal then
		R.redirectModal:Destroy()
		R.redirectModal = nil
	end
end

-- Адаптивный расчёт геометрии модального окна перенаправления (ПК, планшеты, узкие телефоны, safe topInset).
function Hud.computeRedirectRect(vpW, vpH, topInset)
	vpW = math.max(300, vpW or 1280)
	vpH = math.max(360, vpH or 720)
	topInset = math.max(0, topInset or 0)
	local marginX = (vpW < 420) and 10 or 20
	local marginBot = (vpH < 640) and 12 or 20
	local marginTop = topInset + ((vpH < 640) and 10 or 18)
	local availW = math.max(260, vpW - marginX * 2)
	local availH = math.max(220, vpH - marginTop - marginBot)
	local w = math.min(400, availW)
	local h = math.min(400, availH)
	local x = math.floor((vpW - w) * 0.5)
	local y = marginTop + math.floor((availH - h) * 0.5)
	local phone = vpW < 460
	return {
		x = x, y = y, w = w, h = h,
		phone = phone,
		btnH = phone and 38 or 34,
		rowH = phone and 70 or 62,
		pad = phone and 10 or 14,
	}
end

-- Модальный выбор занятой армии с ОБЯЗАТЕЛЬНЫМ вторым шагом подтверждения перенаправления
function Hud.openRedirect(title, onConfirmFn)
	local list = Hud.redirectableMarches()
	if #list == 0 then
		App.emit("notify", { text = "Нет армий, доступных для перенаправления (все в бою или возвращаются)", kind = "warn" })
		return nil
	end
	closeRedirectModal()
	if not R.screen then
		return nil
	end
	local vpW, vpH = readViewport()
	local topInset = 0
	pcall(function()
		local gs = game:GetService("GuiService")
		if gs and gs.GetGuiInset then
			local tl = gs:GetGuiInset()
			topInset = tl and tl.Y or 0
		end
	end)
	local geo = Hud.computeRedirectRect(vpW, vpH, topInset)

	local dim = Kit.new("Frame", {
		Name = "RedirectModal",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(4, 10, 24),
		BackgroundTransparency = 0.45,
		ZIndex = 40,
		Active = true,
	}, R.screen)
	R.redirectModal = dim

	local box = Kit.card(dim, {
		Name = "RedirectBox",
		Size = UDim2.fromOffset(geo.w, geo.h),
		Position = UDim2.fromOffset(geo.x, geo.y),
		BackgroundColor3 = Color3.fromRGB(16, 36, 78),
		ZIndex = 41,
	})
	Kit.stroke(box, C.gold, 2)

	local pad = geo.pad
	local btnH = geo.btnH

	local function renderConfirm(m)
		for _, ch in ipairs(box:GetChildren()) do
			if not ch:IsA("UIStroke") and not ch:IsA("UICorner") then ch:Destroy() end
		end
		Kit.label(box, "<b>Подтвердить перенаправление</b>", geo.phone and 14 or 15, {
			Name = "ConfirmTitle",
			Position = UDim2.fromOffset(pad, 10),
			Size = UDim2.new(1, -pad * 2 - 34, 0, 24),
			TextColor3 = C.goldHi,
			ZIndex = 42,
		})
		Kit.button(box, "✕", closeRedirectModal, {
			Name = "CloseBtn",
			Position = UDim2.new(1, -pad - 30, 0, 8),
			Size = UDim2.fromOffset(30, 28),
			BackgroundColor3 = Color3.fromRGB(54, 72, 112),
			TextColor3 = C.text,
			TextSize = 12,
			ZIndex = 43,
		})
		local taskTxt = describeMarchTask(m)
		local cargoTxt = formatCargo(m.cargo)
		local warnLines = {
			"Цель: " .. tostring(title or "новая боевая задача"),
			"Армия: " .. tostring(m.cn or ("#" .. m.id)) .. " · " .. Util.fmt(m.n) .. " войск",
			"Текущее задание: " .. taskTxt,
			"",
			"Предыдущее задание будет прекращено, и армия сразу выступит к новой цели.",
		}
		if cargoTxt then
			warnLines[#warnLines + 1] = "Собранный груз (" .. cargoTxt .. ") сохранится на армии и будет доставлен домой после возвращения."
		end
		local warnText = table.concat(warnLines, "\n")
		local bodyH = math.max(80, geo.h - 46 - btnH - 22)
		local msgScroll = Kit.new("ScrollingFrame", {
			Name = "ConfirmScroll",
			Position = UDim2.fromOffset(pad, 42),
			Size = UDim2.new(1, -pad * 2, 0, bodyH),
			CanvasSize = UDim2.fromOffset(0, math.max(bodyH, 190)),
			ScrollBarThickness = 5,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ZIndex = 42,
		}, box)
		Kit.label(msgScroll, warnText, 12, {
			Name = "ConfirmText",
			Position = UDim2.fromOffset(0, 0),
			Size = UDim2.new(1, -8, 0, math.max(bodyH, 180)),
			TextColor3 = C.text,
			TextWrapped = true,
			TextYAlignment = Enum.TextYAlignment.Top,
			ZIndex = 43,
		})
		Kit.button(box, "Назад", function()
			closeRedirectModal()
			Hud.openRedirect(title, onConfirmFn)
		end, {
			Name = "BackBtn",
			Position = UDim2.new(0, pad, 1, -btnH - 12),
			Size = UDim2.new(0.48, -pad, 0, btnH),
			BackgroundColor3 = Color3.fromRGB(54, 72, 112),
			TextColor3 = C.text,
			TextSize = 12,
			ZIndex = 43,
		})
		Kit.button(box, "Подтвердить", function()
			closeRedirectModal()
			if onConfirmFn then
				onConfirmFn(m)
			end
		end, {
			Name = "ConfirmBtn",
			Position = UDim2.new(0.52, 0, 1, -btnH - 12),
			Size = UDim2.new(0.48, -pad, 0, btnH),
			BackgroundColor3 = C.red,
			TextColor3 = C.text,
			TextSize = 12,
			ZIndex = 43,
		})
	end

	Kit.label(box, "<b>Перенаправить армию</b>", geo.phone and 14 or 15, {
		Name = "ListTitle",
		Position = UDim2.fromOffset(pad, 10),
		Size = UDim2.new(1, -pad * 2 - 34, 0, 24),
		TextColor3 = C.goldHi,
		ZIndex = 42,
	})
	Kit.button(box, "✕", closeRedirectModal, {
		Name = "CloseBtn",
		Position = UDim2.new(1, -pad - 30, 0, 8),
		Size = UDim2.fromOffset(30, 28),
		BackgroundColor3 = Color3.fromRGB(54, 72, 112),
		TextColor3 = C.text,
		TextSize = 12,
		ZIndex = 43,
	})
	Kit.label(box, "Свободных армий нет. Выберите занятую армию для задачи «" .. tostring(title or "") .. "»:", 11, {
		Position = UDim2.fromOffset(pad, 36),
		Size = UDim2.new(1, -pad * 2, 0, 34),
		TextColor3 = C.sub,
		TextWrapped = true,
		ZIndex = 42,
	})
	local scroll = Kit.new("ScrollingFrame", {
		Name = "MarchList",
		Position = UDim2.fromOffset(pad, 74),
		Size = UDim2.new(1, -pad * 2, 1, -86),
		CanvasSize = UDim2.fromOffset(0, #list * (geo.rowH + 6)),
		ScrollBarThickness = 5,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ZIndex = 42,
	}, box)
	local selBtnW = geo.phone and 76 or 84
	for idx, m in ipairs(list) do
		local cargoTxt = formatCargo(m.cargo)
		local row = Kit.card(scroll, {
			Name = "Row_" .. tostring(m.id),
			Position = UDim2.fromOffset(0, (idx - 1) * (geo.rowH + 6)),
			Size = UDim2.new(1, -6, 0, geo.rowH),
			BackgroundColor3 = Color3.fromRGB(24, 52, 108),
			ZIndex = 43,
		})
		local line2 = describeMarchTask(m) .. (cargoTxt and (" · Груз: " .. cargoTxt) or "")
		Kit.label(row, "<b>" .. tostring(m.cn or ("#" .. m.id)) .. "</b> · " .. Util.fmt(m.n) .. " войск", 12, {
			Name = "RowTitle",
			Position = UDim2.fromOffset(8, 5),
			Size = UDim2.new(1, -selBtnW - 18, 0, 18),
			TextWrapped = false,
			ZIndex = 44,
		})
		Kit.label(row, line2, 10, {
			Name = "RowSub",
			Position = UDim2.fromOffset(8, 25),
			Size = UDim2.new(1, -selBtnW - 18, 0, geo.rowH - 29),
			TextColor3 = cargoTxt and C.goldHi or C.sub,
			TextWrapped = true,
			ZIndex = 44,
		})
		Kit.button(row, "Выбрать", function()
			renderConfirm(m)
		end, {
			Name = "PickBtn_" .. tostring(m.id),
			Position = UDim2.new(1, -selBtnW - 6, 0.5, -16),
			Size = UDim2.fromOffset(selBtnW, 32),
			BackgroundColor3 = C.gold,
			TextColor3 = Color3.fromRGB(48, 26, 0),
			TextSize = 11,
			ZIndex = 44,
		})
	end
	return dim
end

local function actionBtnSpec(freeLabel, title, buildCmdFn)
	local fm = Hud.pickFreeMarch()
	if fm then
		return {
			text = freeLabel,
			fn = function() buildCmdFn(fm, false) end,
		}, cycleBtnSpec()
	end
	if #Hud.redirectableMarches() > 0 then
		return {
			text = "Перенаправить...",
			fn = function()
				Hud.openRedirect(title, function(m) buildCmdFn(m, true) end)
			end,
		}, nil
	end
	return {
		text = freeLabel,
		fn = function()
			App.emit("notify", { text = "Нет свободных армий (все в бою или возвращаются)", kind = "warn" })
		end,
	}, nil
end

local function runWithFreeMarch(fn)
	local m = Hud.pickFreeMarch()
	if not m then
		local redir = Hud.redirectableMarches()
		if #redir > 0 then
			App.emit("notify", { text = "Нет свободных армий (все заняты задачами: сбор/поход/осада). Выберите армию для явного перенаправления.", kind = "warn" })
		else
			App.emit("notify", { text = "Нет свободных армий (все в бою или возвращаются)", kind = "warn" })
		end
		return
	end
	fn(m)
end

local function describe(sel)
	local w, me = App.world, App.me
	if not w or not me then
		return nil
	end
	if sel.kind == "city" then
		local c = cityOf(sel.uid)
		if not c then
			return nil
		end
		local own = sel.uid == me.uid
		local lines = { "Ратуша ур. " .. c.hall, "Прочность: " .. Util.fmt(c.hallHp) .. " / " .. Util.fmt(c.hallMax) }
		if c.wall > 0 then
			table.insert(lines, "Стена ур. " .. c.wall .. " · башня ур. " .. c.tower)
		end
		local hpFrac = (c.hallMax and c.hallMax > 0) and math.clamp(c.hallHp / c.hallMax, 0, 1) or nil
		local prog = hpFrac and { frac = hpFrac, col = hpColor(hpFrac) } or nil
		if own then
			return c.name .. " (ваш город)", table.concat(lines, "\n"), { text = "Строить", fn = function() Kit.open("build") end }, { text = "Поход", fn = function() Hud.open("march") end }, prog
		end
		local title = c.name .. (c.tag ~= "" and (" [" .. c.tag .. "]") or "")
		local text = table.concat(lines, "\n") .. "\nСчёт: " .. Util.fmt(c.score)
		local war = nil
		for _, x in ipairs(w.wars or {}) do
			if (x.a == me.uid and x.b == c.uid) or (x.b == me.uid and x.a == c.uid) then
				war = x
			end
		end
		if war then
			local mine = war.a == me.uid and war.pa or war.pb
			local theirs = war.a == me.uid and war.pb or war.pa
			text = text .. "\nВойна: очки " .. mine .. ":" .. theirs .. " · до конца " .. fmtSec(war.left)
			return title, text, { text = "Атаковать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "city", tid = c.uid }) end }, { text = "Мир", fn = function() App.cmd("war_peace", c.uid) end }, prog
		end
		local allyWar = nil
		local myAllyId = me.ally and me.ally.id or 0
		if myAllyId ~= 0 and (c.allyId or 0) ~= 0 and c.allyId ~= myAllyId then
			for _, aw in ipairs(me.allyWars or {}) do
				if aw.other == c.allyId or aw.otherId == c.allyId then
					allyWar = aw
					break
				end
			end
		end
		if allyWar then
			text = text .. "\nВойна альянсов: [" .. tostring(allyWar.tag or c.tag) .. "] · до конца " .. fmtSec(allyWar.left or 0)
			return title, text, { text = "Атаковать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "city", tid = c.uid }) end }, nil, prog
		end
		if myAllyId ~= 0 and c.allyId == myAllyId then
			return title, text .. "\nГород вашего альянса", nil, nil, prog
		end
		if c.protected then
			return title, text .. "\nЗащита новичка: войну объявить нельзя", nil, nil, prog
		end
		return title, text, { text = "Объявить войну", fn = function() App.cmd("war_declare", c.uid) end }, nil, prog
	elseif sel.kind == "bld" then
		local c = cityOf(sel.uid)
		local def = Config.Buildings[sel.t]
		if not c or not def then
			return nil
		end
		local b
		for _, x in ipairs(c.blds) do
			if x.t == sel.t then
				b = x
			end
		end
		if not b then
			return nil
		end
		local lines = {}
		local prog = nil
		if b.left > 0 then
			table.insert(lines, "Строится: " .. fmtSec(b.left) .. " (уровень " .. b.to .. ")")
			local okT, totalT = pcall(function()
				return Config.buildTime and Config.buildTime(sel.t, b.to) or nil
			end)
			if okT and type(totalT) == "number" and totalT > 0 then
				prog = { frac = math.clamp(1 - b.left / totalT, 0, 1), col = C.gold }
			end
		else
			table.insert(lines, "Уровень " .. b.lv .. " из " .. Config.maxLevel(sel.t, c.hall))
		end
		if def.res and b.lv > 0 then
			table.insert(lines, "Производит: " .. Kit.resLabel(def.res) .. " +" .. string.format("%.1f", Config.rate(sel.t, b.lv)) .. "/с")
		end
		if def.trains then
			table.insert(lines, "Очередь обучения: " .. (b.qn or 0) .. " из " .. Config.QueueMax)
			if b.q[1] then
				table.insert(lines, "Сейчас: " .. Config.Troops[b.q[1].k].name .. " — " .. fmtSec(b.q[1].left))
			end
		end
		table.insert(lines, def.desc)
		local ownBld = sel.uid == me.uid
		local a = nil
		if ownBld and b.lv < Config.maxLevel(sel.t, c.hall) and b.left <= 0 then
			a = { text = "Улучшить", fn = function() App.cmd("upgrade", sel.t) end }
		end
		local bb = nil
		if ownBld and def.trains and b.lv > 0 and b.left <= 0 then
			bb = { text = "Обучить 50", fn = function() App.cmd("train", sel.t, def.trains, 50) end }
		end
		return (ownBld and def.name or (def.name .. " (" .. c.name .. ")")), table.concat(lines, "\n"), a, bb, prog
	elseif sel.kind == "camp" then
		local c = findIn(w.camps, sel.id)
		if not c then
			return nil
		end
		local frac = c.wallMax > 0 and math.clamp(c.wall / c.wallMax, 0, 1) or 0
		local pct = math.floor(100 * frac + 0.5)
		local text = "Войск: " .. Util.fmt(c.n) .. "\nСтена: " .. pct .. "%\nДобыча: еда, дерево, камень, золото"
		local atk = { text = "Атаковать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "camp", tid = c.id }) end }
		if c.post then
			for _, r in ipairs(w.regions or {}) do
				if r.id == c.region then
					local myAlly = me.ally and me.ally.id or 0
					if r.owner == me.uid or (myAlly ~= 0 and r.ally == myAlly) then
						text = text .. "\nВаша крепость (защищает регион)"
						atk = nil
					end
					break
				end
			end
		end
		return (c.post and ("Региональная крепость · регион " .. c.region) or ("Лагерь варваров ур. " .. c.lv)), text, atk, nil, c.wallMax > 0 and { frac = frac, col = hpColor(frac) } or nil
	elseif sel.kind == "fort" then
		local f = w.fort
		if not f or f.id ~= sel.id then
			return nil
		end
		local frac = f.wallMax > 0 and math.clamp(f.wall / f.wallMax, 0, 1) or 0
		local pct = math.floor(100 * frac + 0.5)
		local text = "Уровень мира: " .. f.lv .. "\nГарнизон: " .. Util.fmt(f.n) .. "\nСтена: " .. pct .. "%\nПобедите вместе с союзниками: походы бьются вместе."
		return "Цитадель мира", text, { text = "Штурм", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "fort", tid = f.id }) end }, nil, f.wallMax > 0 and { frac = frac, col = hpColor(frac) } or nil
	elseif sel.kind == "node" then
		local nd = findIn(w.nodes, sel.id)
		if not nd then
			return nil
		end
		local rName = Kit.resLabel(nd.t)
		local frac = (nd.m and nd.m > 0) and math.clamp(nd.a / nd.m, 0, 1) or nil
		local text = rName .. ": " .. Util.fmt(nd.a) .. " из " .. Util.fmt(nd.m) .. "\nЧужой поход на этот ресурс начнёт дуэль."
		return "Ресурс: " .. rName, text, { text = "Собирать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "node", tid = nd.id }) end }, nil, frac and { frac = frac, col = rgb(Config.ResColor[nd.t] or { 70, 170, 90 }) } or nil
	elseif sel.kind == "altar" then
		local al = findIn(w.altars or {}, sel.id)
		if not al then
			return nil
		end
		local pct = math.floor(100 * (al.progress or 0) / math.max(1, al.needTime or 1))
		local stTxt = (al.guard and al.guard > 0) and ("Охрана: " .. Util.fmt(al.guard) .. "/" .. Util.fmt(al.guardMax or al.guard))
			or (al.state == "contested" or al.contested) and "Спор (захват остановлен)"
			or (al.ownerAlly and al.ownerAlly ~= 0) and ("Владелец: альянс #" .. tostring(al.ownerAlly))
			or ("Свободен · прогресс " .. pct .. "%")
		local frac = (al.guard and al.guard > 0) and math.clamp(al.guard / math.max(1, al.guardMax or 1), 0, 1) or math.clamp((al.progress or 0) / math.max(1, al.needTime or 1), 0, 1)
		local col = (al.guard and al.guard > 0) and C.red or (al.contested and C.gold or C.green)
		local text = stTxt .. "\nБонус: " .. tostring(al.desc or "") .. "\nДля захвата победите охрану, подведите территорию альянса и минимум " .. tostring(Config.AltarMinMembers or 2) .. " игроков."
		local act = (me.ally ~= nil) and { text = (al.guard and al.guard > 0) and "Штурм охраны" or "К алтарю", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "altar", tid = al.id }) end } or nil
		return tostring(al.name or al.id), text, act, nil, { frac = frac, col = col }
	elseif sel.kind == "gate" then
		local g = findIn(w.gates or {}, sel.id)
		if not g then
			return nil
		end
		local myAlly = me.ally and me.ally.id or 0
		local isOwner = myAlly ~= 0 and g.ownerAlly == myAlly
		local pct = math.floor(100 * (g.progress or 0) / math.max(1, g.needTime or 1))
		local st
		local frac = 1
		if (g.guard or 0) > 0 then
			st = string.format("Охрана: %d/%d (закрыт)", g.guard, g.guardMax or g.guard)
			frac = math.clamp((g.guard or 0) / math.max(1, g.guardMax or 1), 0, 1)
		elseif g.contested or g.state == "contested" then
			st = string.format("СПОР ЗА ПРОХОД · Прогресс: %d%%", pct)
			frac = math.clamp((g.progress or 0) / math.max(1, g.needTime or 1), 0, 1)
		elseif g.state == "capturing" then
			st = string.format("Захват альянсом #%d: %d%% (%d/%d с)", g.captureAlly or 0, pct, g.progress or 0, g.needTime or 1)
			frac = math.clamp((g.progress or 0) / math.max(1, g.needTime or 1), 0, 1)
		elseif (g.ownerAlly or 0) ~= 0 then
			st = string.format("Владелец: альянс #%d\nГарнизон: %d/%d · Армий: %d/%d", g.ownerAlly, g.garrison or 0, g.garrisonCap or 0, g.garrisonArmies or 0, g.garrisonMaxArmies or 4)
			frac = math.clamp((g.garrison or 0) / math.max(1, g.garrisonCap or 1), 0, 1)
		else
			st = "Свободен (ожидает захвата)"
		end
		local text = string.format("Уровень %d · Провинции %d ↔ %d\n%s", g.tier or 1, g.a or 0, g.b or 0, st)
		local act = nil
		if myAlly ~= 0 then
			if (g.guard or 0) > 0 then
				act = {
					text = "Штурм охраны",
					fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "gate", tid = g.id }) end,
				}
			elseif isOwner then
				if (g.garrisonArmies or 0) < (g.garrisonMaxArmies or 4) then
					act = {
						text = "В гарнизон",
						fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "gate", tid = g.id }) end,
					}
				end
			else
				act = {
					text = ((g.garrison or 0) > 0) and "Штурм гарнизона" or "Захватить проход",
					fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "gate", tid = g.id }) end,
				}
			end
		end
		local col = (g.contested or g.state == "contested") and C.red or ((g.state == "capturing") and C.gold or (isOwner and C.green or C.gold))
		return "Проход #" .. tostring(g.id), text, act, nil, { frac = frac > 0 and frac or 1, col = col }
	elseif sel.kind == "flag" then
		local fl = findIn(w.flags or {}, sel.id)
		if not fl then
			return nil
		end
		local myAlly = me.ally and me.ally.id or 0
		local frac = math.clamp((fl.hp or 0) / math.max(1, fl.maxHp or 1), 0, 1)
		local st = (not fl.built) and ("Строится: " .. tostring(fl.buildLeft or 0) .. " с")
			or (fl.active and "Активен (связан со штабом)" or "Отключён (нет связи со штабом)")
		if fl.burning then st = st .. " · ГОРИТ!" end
		local text = st .. "\nПрочность: " .. Util.fmt(fl.hp or 0) .. "/" .. Util.fmt(fl.maxHp or 1)
		if myAlly ~= 0 and fl.ally == myAlly and (fl.hp or 0) < (fl.maxHp or 0) then
			return "Флаг альянса", text, { text = "Починить", fn = function() App.cmd("repair_flag", fl.id) end }, nil, { frac = frac, col = hpColor(frac) }
		elseif myAlly ~= 0 and fl.ally ~= myAlly then
			local b1, b2 = actionBtnSpec("Атаковать флаг", "Осада чужого флага", function(m, redir)
				App.cmd("attack_flag", m.id, fl.id, redir and true or nil)
			end)
			return "Чужой флаг", text, b1, b2, { frac = frac, col = hpColor(frac) }
		end
		return "Флаг альянса", text, nil, nil, { frac = frac, col = hpColor(frac) }
	elseif sel.kind == "hq" then
		local hq = findIn(w.hqs or {}, sel.id)
		if not hq then
			return nil
		end
		local myAlly = me.ally and me.ally.id or 0
		local frac = math.clamp((hq.hp or 0) / math.max(1, hq.maxHp or 1), 0, 1)
		local st = (not hq.built) and ("Строится: " .. tostring(hq.buildLeft or 0) .. " с") or "Активен"
		if hq.burning then st = st .. " · ГОРИТ!" end
		local text = st .. "\nПрочность: " .. Util.fmt(hq.hp or 0) .. "/" .. Util.fmt(hq.maxHp or 1)
		if myAlly ~= 0 and hq.ally ~= myAlly then
			local b1, b2 = actionBtnSpec("Атаковать штаб", "Осада штаба врага", function(m, redir)
				App.cmd("attack_hq", m.id, hq.ally, redir and true or nil)
			end)
			return "Штаб врага", text, b1, b2, { frac = frac, col = hpColor(frac) }
		end
		return "Штаб альянса", text, nil, nil, { frac = frac, col = hpColor(frac) }
	elseif sel.kind == "fb" then
		local fb = findIn(w.fieldBattles or {}, sel.id)
		if not fb then
			return nil
		end
		local text = string.format("Сторона A: %d (%d арм.)\nСторона B: %d (%d арм.)\nВремя: %d/%d с", fb.nA or 0, fb.armiesA or 0, fb.nB or 0, fb.armiesB or 0, fb.age or 0, fb.maxDur or (Config.FieldMaxDuration or 120))
		local b1, b2 = actionBtnSpec("Подкрепить", "Подкрепление полевого боя #" .. tostring(fb.id), function(m, redir)
			App.cmd("reinforce_battle", fb.id, m.id, redir and true or nil)
		end)
		return "Полевой бой", text, b1, b2, nil
	elseif sel.kind == "march" then
		local m = findIn(w.marches, sel.id)
		if not m then
			return nil
		end
		local own = m.uid == me.uid
		local st = ({ out = "В пути", fight = "В бою", gather = "Сбор ресурсов", back = "Возвращается", wait = "На позиции" })[m.st] or ""
		local text = "Войск: " .. Util.fmt(m.n) .. "\nСостояние: " .. st .. "\nВладелец: " .. m.owner
		if own and m.st ~= "back" then
			return m.cn, text, { text = "Отозвать", fn = function() App.cmd("recall", m.id) end }, nil, nil
		elseif not own and m.st ~= "back" then
			local b1, b2 = actionBtnSpec("Атаковать", "Атака вражеского марша", function(fm, redir)
				App.cmd("attack_march", fm.id, m.id, redir and true or nil)
			end)
			return m.cn, text, b1, b2, nil
		end
		return m.cn, text, nil, nil, nil
	elseif sel.kind == "raid" then
		local r = findIn(w.raids, sel.id)
		if not r then
			return nil
		end
		return "Отряд врага", "Войск: " .. Util.fmt(r.n) .. "\nИдёт к городу игрока. Оборону держит гарнизон и стена.", nil, nil, nil
	end
	return nil
end

local function setBtn(b, spec)
	if spec then
		b.Text = spec.text
		b.Visible = true
		Kit.setEnabled(b, true)
	else
		b.Visible = false
	end
end

local function fillInfo()
	local sel = App.sel
	if not sel then
		R.info.Visible = false
		return
	end
	local title, text, a, b, prog = describe(sel)
	if not title then
		App.sel = nil
		R.info.Visible = false
		Visuals.select(nil)
		return
	end
	R.info.Visible = true
	R.infoTitle.Text = title
	R.infoText.Text = text
	if prog and prog.frac ~= nil then
		R.infoBar.Visible = true
		R.infoFill.Size = UDim2.new(math.clamp(prog.frac, 0, 1), 0, 1, 0)
		R.infoFill.BackgroundColor3 = prog.col or C.green
	else
		R.infoBar.Visible = false
	end
	setBtn(R.infoA, a)
	setBtn(R.infoB, b)
	R.actA = a and a.fn or nil
	R.actB = b and b.fn or nil
end

function Hud.select(sel)
	App.sel = sel
	if sel == nil then
		Visuals.select(nil)
		R.info.Visible = false
		return
	end
	local key = sel.kind == "bld" and ("city:" .. sel.uid) or sel.kind == "city" and ("city:" .. sel.uid) or (sel.kind .. ":" .. tostring(sel.id))
	Visuals.select(key)
	local w = App.world
	if w then
		if sel.kind == "city" or sel.kind == "bld" then
			local c = cityOf(sel.uid)
			if c then
				Camera.focusOn(c.x, c.z, 132)
			end
		elseif sel.kind == "camp" then
			local c = findIn(w.camps, sel.id)
			if c then
				Camera.focusOn(c.x, c.z, 110)
			end
		elseif sel.kind == "node" then
			local n = findIn(w.nodes, sel.id)
			if n then
				Camera.focusOn(n.x, n.z, 110)
			end
		elseif sel.kind == "altar" then
			local al = findIn(w.altars or {}, sel.id)
			if al then
				Camera.focusOn(al.x, al.z, 128)
			end
		elseif sel.kind == "gate" then
			local g = findIn(w.gates or {}, sel.id)
			if g then
				Camera.focusOn(g.x, g.z, 122)
			end
		elseif sel.kind == "flag" then
			local fl = findIn(w.flags or {}, sel.id)
			if fl then
				Camera.focusOn(fl.x, fl.z, 115)
			end
		elseif sel.kind == "hq" then
			local hq = findIn(w.hqs or {}, sel.id)
			if hq then
				Camera.focusOn(hq.x, hq.z, 130)
			end
		elseif sel.kind == "fb" then
			local fb = findIn(w.fieldBattles or {}, sel.id)
			if fb then
				Camera.focusOn(fb.x, fb.z, 115)
			end
		elseif sel.kind == "fort" and w.fort then
			Camera.focusOn(w.fort.x, w.fort.z, 145)
		end
	end
	fillInfo()
end

function Hud.infoAction(which)
	local fn = which == "A" and R.actA or R.actB
	if fn then
		fn()
	end
end

---------------------------------------------------------------- обновление

local function refreshTop()
	local me, w = App.me, App.world
	if not me then
		return
	end
	for _, k in ipairs(Config.Res) do
		local r = R.res[k]
		r.amount.Text = Util.fmt(me.res[k]) .. "/" .. Util.fmt(me.cap)
		local rateVal = tonumber(me.rate and me.rate[k]) or 0
		if rateVal > 0.01 then
			r.rate.Visible = true
			r.rate.Text = "+" .. string.format("%.1f", rateVal) .. "/с"
		else
			r.rate.Visible = false
			r.rate.Text = ""
		end
	end
	R.scoreBtn.Text = "Очки " .. Util.fmt(me.score)
	if w then
		local meta = "Мир ур. " .. w.wl
		if me.vip then
			meta = meta .. " · VIP"
		end
		if me.territory and me.territory.pct > 0 then
			meta = meta .. " · +" .. me.territory.pct .. "%"
		end
		R.worldLv.Text = meta
	end
end

local function refreshAlerts()
	local me, w = App.me, App.world
	if not me or not w then
		return
	end
	local mine = nil
	local inbound = false
	for _, r in ipairs(w.raids) do
		if r.uid == me.uid then
			mine = r
			inbound = true
		end
	end
	if inbound then
		-- Налёты и активные атаки: красно-оранжевые оттенки
		R.alert.Visible = true
		R.alertText.Text = mine.st == "fight" and "НАЛЁТ У ВАШИХ ВОРОТ! Оборона держит бой" or ("ОТРЯД ВРАГА ИДЁТ К ГОРОДУ: " .. Util.fmt(mine.n) .. " бойцов")
		R.alert.BackgroundColor3 = mine.st == "fight" and C.threatRed or C.threatOrange
		R.alertStroke.Color = C.threatStroke
	elseif me.raidEta and me.raidEta <= 30 then
		-- Разведка: синие оттенки
		R.alert.Visible = true
		R.alertText.Text = "Разведка: следующий налёт через " .. fmtSec(me.raidEta)
		R.alert.BackgroundColor3 = C.eventBlue
		R.alertStroke.Color = C.eventBlueStroke
	else
		local war = nil
		for _, x in ipairs(w.wars or {}) do
			if x.a == me.uid or x.b == me.uid then
				war = x
			end
		end
		if war then
			local myPts = war.a == me.uid and war.pa or war.pb
			local foePts = war.a == me.uid and war.pb or war.pa
			local foe = war.a == me.uid and war.nb or war.na
			R.alert.Visible = true
			R.alertText.Text = "ВОЙНА с " .. foe .. " · очки " .. myPts .. ":" .. foePts .. " · до конца " .. fmtSec(war.left)
			R.alert.BackgroundColor3 = C.threatOrange
			R.alertStroke.Color = C.threatStroke
		else
			local aw = nil
			if me.ally then
				for _, x in ipairs(me.allyWars or {}) do
					aw = x
				end
			end
			if aw then
				R.alert.Visible = true
				R.alertText.Text = "ВОЙНА АЛЬЯНСОВ с [" .. aw.enemy .. "] · очки " .. aw.mine .. ":" .. aw.theirs .. " · " .. fmtSec(aw.left)
				R.alert.BackgroundColor3 = C.threatRed
				R.alertStroke.Color = C.threatStroke
			else
				R.alert.Visible = false
			end
		end
	end
	if w.ev then
		local isThreat = THREAT_EVENT_KEYS[tostring(w.ev.key or "")] == true
		R.event.Visible = true
		R.eventText.Text = "СОБЫТИЕ: " .. w.ev.name .. " — " .. w.ev.text .. " (" .. fmtSec(w.ev.left) .. ")"
		R.event.BackgroundColor3 = isThreat and C.threatOrange or C.eventBlue
		R.eventStroke.Color = isThreat and C.threatStroke or C.eventBlueStroke
	else
		R.event.Visible = false
	end
end

local function refreshTasks()
	local me = App.me
	if not me then
		return
	end
	if me.tut and me.tut > 0 and me.tutText then
		R.tasksTitle.Text = "Обучение · шаг " .. me.tut .. "/" .. me.tutTotal
		R.tasksText.Text = me.tutText
		R.tasksText.Visible = true
		local frac = me.tutTotal > 0 and math.clamp((me.tut - 1) / me.tutTotal, 0, 1) or 0
		R.tasksBar.Visible = frac > 0
		R.tasksFill.Size = UDim2.new(frac, 0, 1, 0)
		R.tasksFill.BackgroundColor3 = C.gold
		for i = 1, 4 do
			R.questRows[i].card.Visible = false
		end
		R.tasksOpenBtn.Visible = false
	else
		R.tasksText.Visible = false
		R.tasksBar.Visible = false
		local done, readyCount, total = 0, 0, #me.quests
		for i = 1, 4 do
			local row = R.questRows[i]
			local q = me.quests[i]
			row.card.Visible = q ~= nil
			if q then
				local p = math.min(q.target, math.floor(q.p or 0))
				local frac = q.target > 0 and math.clamp(p / q.target, 0, 1) or 0
				local isReady = (p >= q.target) and not q.claimed
				if q.claimed then
					done = done + 1
				elseif isReady then
					readyCount = readyCount + 1
				end
				local icon = q.claimed and "✔ " or (isReady and "★ " or "• ")
				local txtCol = q.claimed and C.good or (isReady and C.goldHi or C.text)
				row.text.Text = icon .. q.text .. "  <b>" .. p .. "/" .. q.target .. "</b>"
				row.text.TextColor3 = txtCol
				row.barBg.Visible = q.target > 0
				row.barFill.Size = UDim2.new(frac, 0, 1, 0)
				row.barFill.BackgroundColor3 = q.claimed and C.green or (isReady and C.gold or C.blue)

				local rParts = {}
				if q.reward then
					local rt = Kit.resText(q.reward, Config.Res, true)
					if rt ~= "" then
						table.insert(rParts, rt)
					end
					if q.reward.xp and q.reward.xp > 0 then
						table.insert(rParts, "опыт " .. q.reward.xp)
					end
				end
				if q.claimed then
					row.reward.Visible = true
					row.reward.Text = "Награда получена"
					row.reward.TextColor3 = C.good
				elseif isReady then
					row.reward.Visible = true
					row.reward.Text = "Готово! " .. (#rParts > 0 and table.concat(rParts, " · ") or "Заберите награду")
					row.reward.TextColor3 = C.goldHi
				elseif #rParts > 0 then
					row.reward.Visible = true
					row.reward.Text = "Награда: " .. table.concat(rParts, " · ")
					row.reward.TextColor3 = C.sub
				else
					row.reward.Visible = false
				end
			end
		end
		R.tasksTitle.Text = "Задания дня · " .. done .. "/" .. total
		R.tasksOpenBtn.Visible = total > 0
		R.tasksOpenBtn.Text = readyCount > 0 and ("Забрать награды (" .. readyCount .. ")") or "Открыть задания"
		R.tasksOpenBtn.BackgroundColor3 = readyCount > 0 and C.btn or Color3.fromRGB(32, 72, 146)
		R.tasksOpenBtn.TextColor3 = readyCount > 0 and Color3.fromRGB(50, 28, 0) or C.text
	end
end

function Hud.describeSelection(sel)
	return describe(sel)
end

local function refreshTray()
	local me, w = App.me, App.world
	if not me or not w then
		return
	end
	local shown = {}
	for _, m in ipairs(w.marches) do
		if m.uid == me.uid then
			table.insert(shown, m)
		end
	end
	for _, child in ipairs(R.trayRow:GetChildren()) do
		if child:IsA("Frame") and child.Name:sub(1, 2) == "M_" then
			child:Destroy()
		end
	end
	for _, m in ipairs(shown) do
		local card = Kit.card(R.trayRow, { Name = "M_" .. m.id, Size = UDim2.fromOffset(172, 50), BackgroundColor3 = Color3.fromRGB(18, 44, 96), ZIndex = 7 })
		Kit.stroke(card, rgb(Config.Palette[me.color] or Config.Palette[1]), 1.5)
		local st = ({ out = "В пути", fight = "В бою", gather = "Сбор", back = "Возврат" })[m.st] or ""
		Kit.label(card, "<b>" .. m.cn .. "</b> · " .. Util.fmt(m.n), 12, { Position = UDim2.fromOffset(8, 5), Size = UDim2.new(1, -16, 0, 18), TextWrapped = false, ZIndex = 8 })
		Kit.label(card, st, 10, { Position = UDim2.fromOffset(8, 25), Size = UDim2.new(1, -60, 0, 16), TextColor3 = C.sub, TextWrapped = false, ZIndex = 8 })
		local btn = Kit.button(card, m.st == "back" and "..." or "Домой", function()
			if m.st ~= "back" then
				App.cmd("recall", m.id)
			end
		end, { Size = UDim2.fromOffset(50, 22), Position = UDim2.new(1, -56, 1, -28), TextSize = 10, ZIndex = 9, BackgroundColor3 = C.blue, TextColor3 = C.text })
		Kit.setEnabled(btn, m.st ~= "back")
		Kit.button(card, "", function()
			Hud.select({ kind = "march", id = m.id })
		end, { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", ZIndex = 8 })
	end
end

-- Обновление всех частей интерфейса (раз в секунду и при событиях)
function Hud.refresh()
	if not App.me or not App.world then
		return
	end
	refreshTop()
	refreshAlerts()
	refreshTasks()
	refreshTray()
	fillInfo()
	local me = App.me
	local dock = R.dock_tasks
	if dock and me then
		local ready = 0
		for _, q in ipairs(me.quests) do
			if q.p >= q.target and not q.claimed then
				ready = ready + 1
			end
		end
		dock.Text = ready > 0 and ("Задания (" .. ready .. ")") or "Задания"
	end
end

App.on("me", function()
	Hud.refresh()
end)

App.on("world", function()
	Hud.refresh()
end)

return Hud
