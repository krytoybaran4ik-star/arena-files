--[[
	Blockdoms — основной экран (StarterPlayerScripts/Client/Ui/Hud).
	Верхняя панель с ресурсами, нижнее меню, лента походов, карточка выбранного объекта,
	баннеры налётов и событий, подсказки обучения.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Util = require(Shared:WaitForChild("Util"))
local Kit = require(script.Parent:WaitForChild("Kit"))
local App = require(script.Parent.Parent:WaitForChild("App"))
local Camera = require(script.Parent.Parent:WaitForChild("Camera"))
local Visuals = require(script.Parent.Parent:WaitForChild("Visuals"))

local Hud = {}
local R = {}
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

local function buildTop(screen)
	local bar = Kit.new("Frame", { Name = "TopBar", BackgroundColor3 = Color3.fromRGB(8, 20, 46), BackgroundTransparency = 0.1, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 54), ZIndex = 5 }, screen)
	Kit.new("UIGradient", { Color = ColorSequence.new(Color3.fromRGB(14, 36, 80), Color3.fromRGB(6, 16, 36)), Rotation = 90 }, bar)

	local logo = Kit.label(bar, "BLOCKDOMS", 15, { Position = UDim2.fromOffset(10, 6), Size = UDim2.fromOffset(118, 22), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
	R.worldLv = Kit.label(bar, "Мир ур. 1", 11, { Position = UDim2.fromOffset(10, 28), Size = UDim2.fromOffset(118, 18), TextColor3 = C.sub })

	local right = Kit.new("Frame", { BackgroundTransparency = 1, AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -8, 0, 8), Size = UDim2.fromOffset(330, 38), ZIndex = 6 }, bar)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), HorizontalAlignment = Enum.HorizontalAlignment.Right, VerticalAlignment = Enum.VerticalAlignment.Center }, right)
	R.score = Kit.label(right, "Очки 0", 12, { Size = UDim2.fromOffset(96, 36), TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBold, ZIndex = 7 })
	R.score.BackgroundTransparency = 0
	R.score.BackgroundColor3 = Color3.fromRGB(10, 26, 60)
	Kit.corner(R.score, 9)
	R.allyBtn = Kit.button(right, "Альянс", function()
		Kit.open("ally")
	end, { Size = UDim2.fromOffset(82, 36), TextSize = 12, ZIndex = 7, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.button(right, "Рейтинг", function()
		App.cmd("rank")
		Kit.open("rank")
	end, { Size = UDim2.fromOffset(74, 36), TextSize = 12, ZIndex = 7, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.button(right, "Меню", function()
		Kit.open("settings")
	end, { Size = UDim2.fromOffset(58, 36), TextSize = 12, ZIndex = 7, BackgroundColor3 = Color3.fromRGB(60, 72, 100), TextColor3 = C.text })

	local resRow = Kit.new("ScrollingFrame", { BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.fromOffset(132, 6), Size = UDim2.new(1, -478, 0, 42), ScrollBarThickness = 0, CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X, ZIndex = 6 }, bar)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 5), HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center }, resRow)
	R.res = {}
	for _, k in ipairs(Config.Res) do
		local chip = Kit.card(resRow, { Size = UDim2.fromOffset(118, 40), BackgroundColor3 = Color3.fromRGB(10, 26, 60), ZIndex = 6 })
		Kit.stroke(chip, rgb(Config.ResColor[k]), 1.2)
		Kit.badge(chip, Config.ResLetter[k], rgb(Config.ResColor[k]), 24).Position = UDim2.fromOffset(6, 8)
		local amount = Kit.label(chip, "0", 13, { Position = UDim2.fromOffset(34, 2), Size = UDim2.new(1, -38, 0, 19), Font = Enum.Font.GothamBold, ZIndex = 7 })
		local rate = Kit.label(chip, "+0/с", 10, { Position = UDim2.fromOffset(34, 21), Size = UDim2.new(1, -38, 0, 15), TextColor3 = Color3.fromRGB(150, 235, 130), ZIndex = 7 })
		R.res[k] = { amount = amount, rate = rate, chip = chip }
	end
end

local function buildDock(screen)
	local dock = Kit.new("Frame", { Name = "Dock", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -10), Size = UDim2.new(1, -20, 0, 52), BackgroundTransparency = 1, ZIndex = 6 }, screen)
	local row = Kit.new("ScrollingFrame", { BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), ScrollBarThickness = 0, CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.X, ScrollingDirection = Enum.ScrollingDirection.X, ZIndex = 6 }, dock)
	local layout = Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center }, row)
	local _ = layout
	for _, d in ipairs(DOCK) do
		local b = Kit.button(row, d.text .. "  " .. d.key, function()
			Hud.open(d.id)
		end, { Size = UDim2.fromOffset(104, 46), TextSize = 13, ZIndex = 7, BackgroundColor3 = Color3.fromRGB(26, 62, 128), TextColor3 = C.text })
		Kit.stroke(b, C.gold, 1.2)
		R["dock_" .. d.id] = b
	end
	R.dock = dock
end

local function buildPanels(screen)
	-- лента походов над меню
	R.tray = Kit.new("Frame", { Name = "Tray", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -66), Size = UDim2.new(1, -20, 0, 58), BackgroundTransparency = 1, ZIndex = 6 }, screen)
	local trayRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 6 }, R.tray)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center, VerticalAlignment = Enum.VerticalAlignment.Center }, trayRow)
	R.trayRow = trayRow

	-- баннер налёта
	R.alert = Kit.card(screen, { Name = "Alert", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 60), Size = UDim2.new(0.88, 0, 0, 40), BackgroundColor3 = Color3.fromRGB(150, 30, 30), Visible = false, ZIndex = 8 })
	Kit.new("UISizeConstraint", { MaxSize = Vector2.new(520, 40), MinSize = Vector2.new(220, 36) }, R.alert)
	Kit.stroke(R.alert, Color3.fromRGB(255, 180, 170), 1.5)
	R.alertText = Kit.label(R.alert, "", 13, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBold, ZIndex = 9 })

	-- баннер события
	R.event = Kit.card(screen, { Name = "Event", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 106), Size = UDim2.new(0.88, 0, 0, 30), BackgroundColor3 = Color3.fromRGB(96, 70, 16), Visible = false, ZIndex = 8 })
	Kit.new("UISizeConstraint", { MaxSize = Vector2.new(520, 30), MinSize = Vector2.new(220, 28) }, R.event)
	Kit.stroke(R.event, C.goldHi, 1.2)
	R.eventText = Kit.label(R.event, "", 12, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 9 })

	-- карточка заданий слева
	R.tasks = Kit.frame(screen, { Name = "Tasks", Position = UDim2.fromOffset(10, 64), Size = UDim2.fromOffset(250, 150), ZIndex = 6 })
	R.tasksTitle = Kit.label(R.tasks, "Обучение", 13, { Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -24, 0, 18), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi, ZIndex = 7 })
	R.tasksText = Kit.label(R.tasks, "", 13, { Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -24, 0, 80), TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 7 })
	R.tasksBar, R.tasksFill = Kit.bar(R.tasks, 0, C.green)
	R.tasksBar.Position = UDim2.fromOffset(12, 122)
	R.tasksBar.Size = UDim2.new(1, -24, 0, 8)

	-- карточка выбранного объекта
	R.info = Kit.frame(screen, { Name = "Info", AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -10, 1, -118), Size = UDim2.fromOffset(300, 220), Visible = false, ZIndex = 9 })
	Kit.new("UISizeConstraint", { MaxSize = Vector2.new(320, 260), MinSize = Vector2.new(240, 160) }, R.info)
	R.infoTitle = Kit.label(R.info, "", 16, { Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -44, 0, 24), TextColor3 = C.goldHi, Font = Enum.Font.GothamBlack, ZIndex = 10 })
	R.infoText = Kit.label(R.info, "", 13, { Position = UDim2.fromOffset(12, 36), Size = UDim2.new(1, -24, 0, 110), TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 10 })
	R.infoClose = Kit.button(R.info, "X", function()
		Hud.select(nil)
	end, { Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -36, 0, 8), BackgroundColor3 = C.red, TextColor3 = C.text, ZIndex = 11 })
	R.infoA = Kit.button(R.info, "", function()
		Hud.infoAction("A")
	end, { Size = UDim2.new(0.5, -16, 0, 36), Position = UDim2.fromOffset(12, 0), ZIndex = 11 })
	R.infoB = Kit.button(R.info, "", function()
		Hud.infoAction("B")
	end, { Size = UDim2.new(0.5, -16, 0, 36), Position = UDim2.new(0.5, 4, 0, 0), BackgroundColor3 = C.blue, TextColor3 = C.text, ZIndex = 11 })
	R.infoA.AnchorPoint = Vector2.new(0, 1)
	R.infoA.Position = UDim2.new(0, 12, 1, -12)
	R.infoB.AnchorPoint = Vector2.new(0, 1)
	R.infoB.Position = UDim2.new(0.5, 4, 1, -12)
end

function Hud.build(screen)
	buildTop(screen)
	buildPanels(screen)
	buildDock(screen)
	Kit.init(screen)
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

-- Карточка для выбранного объекта: текст и до двух кнопок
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
		if own then
			return c.name .. " (ваш город)", table.concat(lines, "\n"), { text = "Строить", fn = function() Kit.open("build") end }, { text = "Поход", fn = function() Hud.open("march") end }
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
			return title, text, { text = "Атаковать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "city", tid = c.uid }) end }, { text = "Мир", fn = function() App.cmd("war_peace", c.uid) end }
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
			return title, text, { text = "Атаковать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "city", tid = c.uid }) end }, nil
		end
		if myAllyId ~= 0 and c.allyId == myAllyId then
			return title, text .. "\nГород вашего альянса", nil, nil
		end
		if c.protected then
			return title, text .. "\nЗащита новичка: войну объявить нельзя", nil, nil
		end
		return title, text, { text = "Объявить войну", fn = function() App.cmd("war_declare", c.uid) end }, nil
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
		if b.left > 0 then
			table.insert(lines, "Строится: " .. fmtSec(b.left) .. " (уровень " .. b.to .. ")")
		else
			table.insert(lines, "Уровень " .. b.lv .. " из " .. Config.maxLevel(sel.t, c.hall))
		end
		if def.res and b.lv > 0 then
			table.insert(lines, "Производит: " .. Config.ResName[def.res] .. " +" .. string.format("%.1f", Config.rate(sel.t, b.lv)) .. "/с")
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
		return (ownBld and def.name or (def.name .. " (" .. c.name .. ")")), table.concat(lines, "\n"), a, bb
	elseif sel.kind == "camp" then
		local c = findIn(w.camps, sel.id)
		if not c then
			return nil
		end
		local pct = c.wallMax > 0 and math.floor(100 * c.wall / c.wallMax + 0.5) or 0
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
		return (c.post and ("Региональная крепость · регион " .. c.region) or ("Лагерь варваров ур. " .. c.lv)), text, atk, nil
	elseif sel.kind == "fort" then
		local f = w.fort
		if not f or f.id ~= sel.id then
			return nil
		end
		local text = "Уровень мира: " .. f.lv .. "\nГарнизон: " .. Util.fmt(f.n) .. "\nСтена: " .. (f.wallMax > 0 and math.floor(100 * f.wall / f.wallMax + 0.5) or 0) .. "%\nПобедите вместе с союзниками: походы бьются вместе."
		return "Цитадель мира", text, { text = "Штурм", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "fort", tid = f.id }) end }, nil
	elseif sel.kind == "node" then
		local nd = findIn(w.nodes, sel.id)
		if not nd then
			return nil
		end
		local text = Config.ResName[nd.t] .. ": " .. Util.fmt(nd.a) .. " из " .. Util.fmt(nd.m) .. "\nЧужой поход на этот ресурс начнёт дуэль."
		return "Ресурс: " .. Config.ResName[nd.t], text, { text = "Собирать", fn = function() require(script.Parent:WaitForChild("Panels")).openMarch({ kind = "node", tid = nd.id }) end }, nil
	elseif sel.kind == "march" then
		local m = findIn(w.marches, sel.id)
		if not m then
			return nil
		end
		local own = m.uid == me.uid
		local st = ({ out = "В пути", fight = "В бою", gather = "Сбор ресурсов", back = "Возвращается" })[m.st] or ""
		local text = "Войск: " .. Util.fmt(m.n) .. "\nСостояние: " .. st .. "\nВладелец: " .. m.owner
		if own and m.st ~= "back" then
			return m.cn, text, { text = "Отозвать", fn = function() App.cmd("recall", m.id) end }, nil
		end
		return m.cn, text, nil, nil
	elseif sel.kind == "raid" then
		local r = findIn(w.raids, sel.id)
		if not r then
			return nil
		end
		return "Отряд врага", "Войск: " .. Util.fmt(r.n) .. "\nИдёт к городу игрока. Оборону держит гарнизон и стена.", nil, nil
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
	local title, text, a, b = describe(sel)
	if not title then
		App.sel = nil
		R.info.Visible = false
		Visuals.select(nil)
		return
	end
	R.info.Visible = true
	R.infoTitle.Text = title
	R.infoText.Text = text
	setBtn(R.infoA, a)
	setBtn(R.infoB, b)
	R.actA = a and a.fn or nil
	R.actB = b and b.fn or nil
end

-- Выбрать объект (sel = { kind, id | uid, t } или nil)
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
				Camera.focusOn(c.x, c.z, 130)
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
		elseif sel.kind == "fort" and w.fort then
			Camera.focusOn(w.fort.x, w.fort.z, 170)
		end
	end
	fillInfo()
end

-- Кнопки карточки выбора вызывают сохранённые действия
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
		r.rate.Text = "+" .. string.format("%.1f", me.rate[k]) .. "/с"
	end
	R.score.Text = "Очки " .. Util.fmt(me.score)
	R.allyBtn.Text = me.ally and ("[" .. me.ally.tag .. "]") or "Альянс"
	if w then
		R.worldLv.Text = "Мир ур. " .. w.wl .. (me.vip and " · VIP" or "")
		if me.territory and me.territory.pct > 0 then
			R.worldLv.Text = R.worldLv.Text .. " · территории +" .. me.territory.pct .. "%"
		end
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
		R.alert.Visible = true
		R.alertText.Text = mine.st == "fight" and "НАЛЁТ У ВАШИХ ВОРОТ! Оборона держит бой" or ("ОТРЯД ВРАГА ИДЁТ К ГОРОДУ: " .. Util.fmt(mine.n) .. " бойцов")
		R.alert.BackgroundColor3 = mine.st == "fight" and Color3.fromRGB(170, 25, 25) or Color3.fromRGB(150, 60, 20)
	elseif me.raidEta and me.raidEta <= 30 then
		R.alert.Visible = true
		R.alertText.Text = "Разведка: следующий налёт через " .. fmtSec(me.raidEta)
		R.alert.BackgroundColor3 = Color3.fromRGB(120, 80, 20)
	else
		local war = nil
		for _, x in ipairs(w.wars or {}) do
			if x.a == me.uid or x.b == me.uid then
				war = x
			end
		end
		if war then
			local mine = war.a == me.uid and war.pa or war.pb
			local theirs = war.a == me.uid and war.pb or war.pa
			local foe = war.a == me.uid and war.nb or war.na
			R.alert.Visible = true
			R.alertText.Text = "ВОЙНА с " .. foe .. " · очки " .. mine .. ":" .. theirs .. " · до конца " .. fmtSec(war.left)
			R.alert.BackgroundColor3 = Color3.fromRGB(30, 70, 150)
		else
			R.alert.Visible = false
			local aw = nil
			if me.ally then
				for _, x in ipairs(me.allyWars or {}) do
					aw = x
				end
			end
			if aw then
				R.alert.Visible = true
				R.alertText.Text = "ВОЙНА АЛЬЯНСОВ с [" .. aw.enemy .. "] · очки " .. aw.mine .. ":" .. aw.theirs .. " · " .. fmtSec(aw.left)
				R.alert.BackgroundColor3 = Color3.fromRGB(110, 40, 140)
			end
		end
	end
	if w.ev then
		R.event.Visible = true
		R.eventText.Text = "СОБЫТИЕ: " .. w.ev.name .. " — " .. w.ev.text .. " (" .. fmtSec(w.ev.left) .. ")"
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
		R.tasksTitle.Text = "Обучение · шаг " .. me.tut .. " из " .. me.tutTotal
		R.tasksText.Text = me.tutText
		R.tasksFill.Size = UDim2.new((me.tut - 1) / me.tutTotal, 0, 1, 0)
		R.tasksBar.Visible = true
	else
		local done, total = 0, #me.quests
		local lines = {}
		for _, q in ipairs(me.quests) do
			if q.claimed then
				done = done + 1
			end
			table.insert(lines, (q.claimed and "✔ " or "• ") .. q.text .. " " .. q.p .. "/" .. q.target)
		end
		R.tasksTitle.Text = "Задания дня · " .. done .. "/" .. total
		R.tasksText.Text = table.concat(lines, "\n")
		R.tasksFill.Size = UDim2.new(total > 0 and done / total or 0, 0, 1, 0)
		R.tasksBar.Visible = true
	end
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
		local card = Kit.card(R.trayRow, { Name = "M_" .. m.id, Size = UDim2.fromOffset(176, 52), BackgroundColor3 = Color3.fromRGB(18, 44, 96), ZIndex = 7 })
		Kit.stroke(card, rgb(Config.Palette[me.color] or Config.Palette[1]), 1.5)
		local st = ({ out = "В пути", fight = "В бою", gather = "Сбор", back = "Возврат" })[m.st] or ""
		Kit.label(card, "<b>" .. m.cn .. "</b> · " .. Util.fmt(m.n), 13, { Position = UDim2.fromOffset(8, 5), Size = UDim2.new(1, -16, 0, 18), ZIndex = 8 })
		Kit.label(card, st, 11, { Position = UDim2.fromOffset(8, 25), Size = UDim2.new(1, -60, 0, 16), TextColor3 = C.sub, ZIndex = 8 })
		local btn = Kit.button(card, m.st == "back" and "..." or "Домой", function()
			if m.st ~= "back" then
				App.cmd("recall", m.id)
			end
		end, { Size = UDim2.fromOffset(50, 22), Position = UDim2.new(1, -56, 1, -28), TextSize = 11, ZIndex = 9, BackgroundColor3 = C.blue, TextColor3 = C.text })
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
		dock.Text = ready > 0 and ("Задания (" .. ready .. ")  T") or "Задания  T"
	end
end

App.on("me", function()
	Hud.refresh()
end)

App.on("world", function()
	Hud.refresh()
end)

return Hud
