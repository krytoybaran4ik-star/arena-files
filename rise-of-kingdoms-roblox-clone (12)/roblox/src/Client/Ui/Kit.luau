--[[
	Blockdoms — набор интерфейсных элементов (StarterPlayerScripts/Client/Ui/Kit).
	Единый стиль: тёмно-синие панели, золотые рамки, кнопки с подсветкой. Модальные окна и уведомления.
]]
local TweenService = game:GetService("TweenService")
local Sfx = require(script.Parent.Parent:WaitForChild("Sfx"))

local Kit = {}

Kit.C = {
	panel = Color3.fromRGB(22, 52, 110),
	dark = Color3.fromRGB(10, 24, 54),
	card = Color3.fromRGB(16, 40, 86),
	gold = Color3.fromRGB(232, 195, 106),
	goldHi = Color3.fromRGB(255, 226, 150),
	btn = Color3.fromRGB(245, 166, 35),
	btnOff = Color3.fromRGB(92, 100, 120),
	text = Color3.fromRGB(240, 246, 255),
	sub = Color3.fromRGB(176, 196, 232),
	good = Color3.fromRGB(150, 235, 120),
	warn = Color3.fromRGB(255, 150, 130),
	red = Color3.fromRGB(190, 50, 50),
	blue = Color3.fromRGB(70, 120, 210),
	green = Color3.fromRGB(70, 170, 90),
	eventBlue = Color3.fromRGB(24, 62, 128),
	eventBlueStroke = Color3.fromRGB(130, 190, 255),
	threatRed = Color3.fromRGB(168, 42, 24),
	threatOrange = Color3.fromRGB(184, 88, 24),
	threatStroke = Color3.fromRGB(255, 190, 130),
}

local RES_LABELS = {
	food = "Еда",
	wood = "Дерево",
	stone = "Камень",
	gold = "Золото",
}

local RES_SHORT = {
	food = "Еда",
	wood = "Дер.",
	stone = "Кам.",
	gold = "Зол.",
}

function Kit.resLabel(k, short)
	if short then
		return RES_SHORT[k] or tostring(k)
	end
	return RES_LABELS[k] or tostring(k)
end

function Kit.resText(tbl, order, short)
	if not tbl then
		return ""
	end
	local keys = order or { "food", "wood", "stone", "gold" }
	local out = {}
	for _, k in ipairs(keys) do
		local v = tbl[k]
		if v and v > 0 then
			local num = v >= 1000 and string.format("%.1fк", v / 1000) or tostring(math.floor(v + 0.5))
			table.insert(out, Kit.resLabel(k, short) .. " " .. num)
		end
	end
	return table.concat(out, " · ")
end

Kit.screen = nil
Kit.layer = nil
Kit.toastBox = nil
local modals = {}

function Kit.new(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props or {}) do
		o[k] = v
	end
	if parent then
		o.Parent = parent
	end
	return o
end

function Kit.corner(o, r)
	return Kit.new("UICorner", { CornerRadius = UDim.new(0, r or 10) }, o)
end

function Kit.stroke(o, col, th)
	return Kit.new("UIStroke", { Color = col or Kit.C.gold, Thickness = th or 1.5 }, o)
end

function Kit.pad(o, p)
	return Kit.new("UIPadding", { PaddingLeft = UDim.new(0, p), PaddingRight = UDim.new(0, p), PaddingTop = UDim.new(0, p), PaddingBottom = UDim.new(0, p) }, o)
end

function Kit.frame(parent, props)
	local f = Kit.new("Frame", { BackgroundColor3 = Kit.C.panel, BorderSizePixel = 0 }, parent)
	Kit.corner(f, 12)
	Kit.stroke(f, Kit.C.gold, 1.4)
	for k, v in pairs(props or {}) do
		f[k] = v
	end
	return f
end

function Kit.card(parent, props)
	local f = Kit.new("Frame", { BackgroundColor3 = Kit.C.card, BorderSizePixel = 0 }, parent)
	Kit.corner(f, 10)
	for k, v in pairs(props or {}) do
		f[k] = v
	end
	return f
end

function Kit.label(parent, text, size, props)
	local t = Kit.new("TextLabel", {
		BackgroundTransparency = 1,
		Text = text or "",
		TextColor3 = Kit.C.text,
		Font = Enum.Font.GothamMedium,
		TextSize = size or 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		TextWrapped = true,
		RichText = true,
	}, parent)
	for k, v in pairs(props or {}) do
		t[k] = v
	end
	return t
end

-- Кнопка. Выключенная кнопка серая и не реагирует.
function Kit.setEnabled(b, on)
	b:SetAttribute("On", on and true or false)
	local col = on and (b:GetAttribute("Col") or Kit.C.btn) or Kit.C.btnOff
	b.BackgroundColor3 = col
	b.TextTransparency = on and 0 or 0.35
end

function Kit.button(parent, text, onClick, props)
	local b = Kit.new("TextButton", {
		BackgroundColor3 = Kit.C.btn,
		Text = text or "",
		TextColor3 = Color3.fromRGB(60, 34, 0),
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		AutoButtonColor = false,
		Size = UDim2.fromOffset(120, 36),
	}, parent)
	Kit.corner(b, 9)
	b:SetAttribute("Col", Kit.C.btn)
	for k, v in pairs(props or {}) do
		if k == "BackgroundColor3" then
			b:SetAttribute("Col", v)
		end
		b[k] = v
	end
	b:SetAttribute("On", true)
	b.MouseEnter:Connect(function()
		if b:GetAttribute("On") then
			TweenService:Create(b, TweenInfo.new(0.12), { BackgroundColor3 = b:GetAttribute("Col"):Lerp(Color3.new(1, 1, 1), 0.14) }):Play()
		end
	end)
	b.MouseLeave:Connect(function()
		if b:GetAttribute("On") then
			TweenService:Create(b, TweenInfo.new(0.12), { BackgroundColor3 = b:GetAttribute("Col") }):Play()
		end
	end)
	b.Activated:Connect(function()
		if b:GetAttribute("On") and onClick then
			Sfx.play("click")
			onClick()
		end
	end)
	return b
end

-- Полоса прогресса; возвращает фон и заполнение
function Kit.bar(parent, frac, col)
	local bg = Kit.new("Frame", { BackgroundColor3 = Color3.fromRGB(8, 18, 40), BorderSizePixel = 0 }, parent)
	Kit.corner(bg, 4)
	local fill = Kit.new("Frame", { BackgroundColor3 = col or Kit.C.blue, BorderSizePixel = 0, Size = UDim2.new(math.clamp(frac or 0, 0, 1), 0, 1, 0) }, bg)
	Kit.corner(fill, 4)
	return bg, fill
end

-- Значок ресурса или войска: кружок с буквой
function Kit.badge(parent, letter, col, size)
	local f = Kit.new("Frame", { BackgroundColor3 = col, BorderSizePixel = 0, Size = UDim2.fromOffset(size or 24, size or 24) }, parent)
	Kit.corner(f, 99)
	Kit.stroke(f, Color3.fromRGB(255, 255, 255), 1)
	Kit.label(f, letter, (size or 24) * 0.5, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBlack, TextColor3 = Color3.fromRGB(30, 22, 10) })
	return f
end

function Kit.setToastOffset(y)
	if Kit.toastBox then
		Kit.toastBox.Position = UDim2.new(0.5, 0, 0, math.max(56, math.floor(y or 62)))
	end
end

function Kit.init(screen)
	Kit.screen = screen
	Kit.layer = Kit.new("Frame", { Name = "Modals", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 20 }, screen)
	Kit.toastBox = Kit.new("Frame", {
		Name = "Toasts",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 108),
		Size = UDim2.new(0.92, 0, 0, 240),
		ZIndex = 30,
	}, screen)
	Kit.new("UISizeConstraint", { MaxSize = Vector2.new(560, 260), MinSize = Vector2.new(220, 40) }, Kit.toastBox)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 6), HorizontalAlignment = Enum.HorizontalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder }, Kit.toastBox)
end

---------------------------------------------------------------- модальные окна

-- Окно с заголовком, кнопкой закрытия и прокручиваемым содержимым
function Kit.modal(name, title, maxW, maxH)
	local frame = Kit.frame(Kit.layer, {
		Name = name,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.92, 0, 0.88, 0),
		Visible = false,
		ZIndex = 21,
	})
	Kit.new("UISizeConstraint", { MaxSize = Vector2.new(maxW or 760, maxH or 600), MinSize = Vector2.new(300, 240) }, frame)
	Kit.label(frame, title, 20, { Position = UDim2.fromOffset(18, 10), Size = UDim2.new(1, -70, 0, 32), TextColor3 = Kit.C.goldHi, Font = Enum.Font.GothamBlack, ZIndex = 22 })
	Kit.button(frame, "X", function()
		Kit.close(name)
	end, { Size = UDim2.fromOffset(34, 34), Position = UDim2.new(1, -44, 0, 8), BackgroundColor3 = Kit.C.red, TextColor3 = Kit.C.text, ZIndex = 23 })
	local body = Kit.new("ScrollingFrame", {
		Name = "Body",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Position = UDim2.fromOffset(14, 50),
		Size = UDim2.new(1, -28, 1, -62),
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = Kit.C.gold,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ZIndex = 22,
	}, frame)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, body)
	modals[name] = { frame = frame, body = body }
	return modals[name]
end

function Kit.open(name)
	for k, m in pairs(modals) do
		m.frame.Visible = (k == name)
	end
	local App = require(script.Parent.Parent:WaitForChild("App"))
	App.emit("modal", name)
end

function Kit.close(name)
	if modals[name] then
		modals[name].frame.Visible = false
	end
end

function Kit.closeAll()
	for _, m in pairs(modals) do
		m.frame.Visible = false
	end
end

function Kit.isOpen(name)
	return modals[name] ~= nil and modals[name].frame.Visible
end

function Kit.anyOpen()
	for _, m in pairs(modals) do
		if m.frame.Visible then
			return true
		end
	end
	return false
end

function Kit.body(name)
	return modals[name] and modals[name].body
end

---------------------------------------------------------------- уведомления

function Kit.toast(text, kind)
	if not Kit.toastBox then
		return
	end
	local col = Kit.C.text
	if kind == "good" then
		col = Kit.C.good
	elseif kind == "warn" then
		col = Kit.C.warn
	elseif kind == "event" then
		col = Kit.C.goldHi
	end
	local t = Kit.new("Frame", { BackgroundColor3 = Color3.fromRGB(8, 22, 48), BackgroundTransparency = 0.08, Size = UDim2.fromOffset(0, 34), AutomaticSize = Enum.AutomaticSize.X, BorderSizePixel = 0, ZIndex = 31 }, Kit.toastBox)
	Kit.corner(t, 17)
	Kit.stroke(t, col, 1.2)
	Kit.pad(t, 4)
	Kit.new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14) }, t)
	local l = Kit.label(t, text, 14, { Size = UDim2.new(0, 0, 1, 0), AutomaticSize = Enum.AutomaticSize.X, TextColor3 = col, TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamMedium, ZIndex = 32 })
	local _ = l
	task.delay(4.5, function()
		if t.Parent then
			TweenService:Create(t, TweenInfo.new(0.4), { BackgroundTransparency = 1 }):Play()
			task.wait(0.45)
			if t.Parent then
				t:Destroy()
			end
		end
	end)
end

return Kit
