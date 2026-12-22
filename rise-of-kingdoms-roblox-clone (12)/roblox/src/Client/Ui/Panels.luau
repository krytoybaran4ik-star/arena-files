--[[
	Blockdoms — окна игры (StarterPlayerScripts/Client/Ui/Panels).
	Строительство, поход (с оценкой силы), командиры, задания, альянсы, рейтинг, магазин, настройки, помощь.
	Строки создаются один раз и обновляются при каждом ответе сервера (без пересоздания кнопок под курсором).
]]
local Players = game:GetService("Players")
local MPS = game:GetService("MarketplaceService")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Battle = require(Shared:WaitForChild("Battle"))
local Util = require(Shared:WaitForChild("Util"))
local Kit = require(script.Parent:WaitForChild("Kit"))
local Sfx = require(script.Parent.Parent:WaitForChild("Sfx"))
local App = require(script.Parent.Parent:WaitForChild("App"))

local C = Kit.C
local Hud
local function hudRef()
	Hud = Hud or require(script.Parent:WaitForChild("Hud"))
	return Hud
end
local LP = Players.LocalPlayer
local Panels = {}
local buildCat = "city"
local buildRows = {}
local tabBtns = {}
local marchUi = { cmds = {}, troops = {}, targets = {} }
local heroRows = {}
local questRows = {}
local priceCache = {}
local lastAllySig = ""
local lastRankSig = ""

local function rgb(c)
	return Color3.fromRGB(c[1], c[2], c[3])
end

local function costText(cost)
	local parts = {}
	for _, k in ipairs(Config.Res) do
		if cost[k] and cost[k] > 0 then
			table.insert(parts, Kit.resLabel(k, true) .. " " .. Util.fmt(cost[k]))
		end
	end
	return table.concat(parts, " · ")
end

local function canPay(cost)
	local me = App.me
	if not me then
		return false
	end
	for k, v in pairs(cost) do
		if (me.res[k] or 0) < v then
			return false
		end
	end
	return true
end

local function ownCity()
	local me, w = App.me, App.world
	if not me or not w then
		return nil
	end
	for _, c in ipairs(w.cities) do
		if c.uid == me.uid then
			return c
		end
	end
	return nil
end

local function cmdOf(id)
	for _, c in ipairs(App.me and App.me.cmds or {}) do
		if c.id == id then
			return c
		end
	end
	return nil
end

local function busyBuilders()
	local c = ownCity()
	local n = 0
	if c then
		for _, b in ipairs(c.blds) do
			if b.left > 0 then
				n = n + 1
			end
		end
	end
	return n
end

local function fmtSec(s)
	return Util.time(s)
end

---------------------------------------------------------------- строительство

local function buildPanel()
	local m = Kit.modal("build", "Строительство", 820, 640)
	local tabs = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 36), LayoutOrder = 0 }, m.body)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6) }, tabs)
	for _, cat in ipairs(Config.Categories) do
		tabBtns[cat.id] = Kit.button(tabs, cat.name, function()
			buildCat = cat.id
			Panels.refresh()
		end, { Size = UDim2.fromOffset(160, 34), TextSize = 13 })
	end
	for i, t in ipairs(Config.BuildOrder) do
		local def = Config.Buildings[t]
		local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 100), LayoutOrder = i, BackgroundColor3 = C.card })
		local name = Kit.label(card, def.name, 15, { Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -220, 0, 20), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		local status = Kit.label(card, "", 12, { Position = UDim2.fromOffset(12, 28), Size = UDim2.new(1, -220, 0, 16), TextColor3 = C.sub })
		Kit.label(card, def.desc, 12, { Position = UDim2.fromOffset(12, 46), Size = UDim2.new(1, -220, 0, 16) })
		local cost = Kit.label(card, "", 12, { Position = UDim2.fromOffset(12, 68), Size = UDim2.new(1, -220, 0, 18), TextColor3 = C.goldHi })
		local act = Kit.button(card, "Построить", function()
			local b = nil
			local c = ownCity()
			for _, x in ipairs(c and c.blds or {}) do
				if x.t == t then
					b = x
				end
			end
			if b then
				App.cmd("upgrade", t)
			else
				App.cmd("build", t)
			end
		end, { Size = UDim2.fromOffset(158, 34), Position = UDim2.new(1, -170, 0, 10), TextSize = 13 })
		local tr = nil
		if def.trains then
			tr = Kit.button(card, "Обучить 50", function()
				App.cmd("train", t, def.trains, 50)
			end, { Size = UDim2.fromOffset(158, 30), Position = UDim2.new(1, -170, 0, 52), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
		end
		buildRows[t] = { card = card, name = name, status = status, cost = cost, act = act, tr = tr, cat = def.cat }
	end
end

local function refreshBuild()
	local c, me = ownCity(), App.me
	if not c or not me then
		return
	end
	for id, b in pairs(tabBtns) do
		Kit.setEnabled(b, true)
		b.BackgroundColor3 = id == buildCat and Color3.fromRGB(255, 220, 120) or Color3.fromRGB(70, 110, 180)
		b.TextColor3 = id == buildCat and Color3.fromRGB(60, 34, 0) or C.text
	end
	local free = busyBuilders() < me.builders
	for _, t in ipairs(Config.BuildOrder) do
		local r = buildRows[t]
		local def = Config.Buildings[t]
		r.card.Visible = r.cat == buildCat
		local b = nil
		for _, x in ipairs(c.blds) do
			if x.t == t then
				b = x
			end
		end
		local lv = b and b.lv or 0
		local enabled = false
		if b and b.left > 0 then
			r.status.Text = "Строится: " .. fmtSec(b.left) .. " (до уровня " .. b.to .. ")"
			r.cost.Text = ""
			r.act.Text = "Идёт стройка"
		elseif not b then
			if c.hall < def.req then
				r.status.Text = "Откроется при Ратуше ур. " .. def.req
				r.cost.Text = ""
				r.act.Text = "Заблокировано"
			else
				local cost = Config.buildCost(t, 1)
				r.status.Text = "Новое здание"
				r.cost.Text = costText(cost) .. "   · " .. fmtSec(Config.buildTime(t, 1))
				enabled = free and canPay(cost)
				r.act.Text = "Построить"
			end
		elseif lv >= Config.maxLevel(t, c.hall) then
			r.status.Text = "Уровень " .. lv .. " (максимум для Ратуши ур. " .. c.hall .. ")"
			r.cost.Text = ""
			r.act.Text = "Максимум"
		else
			local cost = Config.buildCost(t, lv + 1)
			r.status.Text = "Уровень " .. lv .. " → " .. (lv + 1) .. " · " .. (def.res and ("+" .. string.format("%.1f", Config.rate(t, lv)) .. "/с") or def.desc)
			r.cost.Text = costText(cost) .. "   · " .. fmtSec(Config.buildTime(t, lv + 1))
			enabled = free and canPay(cost)
			r.act.Text = "Улучшить"
		end
		Kit.setEnabled(r.act, enabled)
		if r.tr then
			local canTrain = b and lv > 0 and b.left <= 0
			r.tr.Visible = canTrain and true or false
			if canTrain then
				local queued = b.qn or 0
				r.tr.Text = "Обучить 50 (очередь " .. queued .. "/" .. Config.QueueMax .. ")"
				Kit.setEnabled(r.tr, queued < Config.QueueMax and canPay(Config.troopCost(def.trains, 50)))
			end
		end
	end
end

---------------------------------------------------------------- поход

local function marchCapFor(cmd)
	local me = App.me
	return me and cmd and Config.marchCap(me.hall, cmd.lv) or 0
end

local function totalDraft()
	local d = App.draft
	local n = 0
	for _, k in ipairs(Config.TroopOrder) do
		n = n + (d and d.req[k] or 0)
	end
	return n
end

local function targetInfo()
	local d, w = App.draft, App.world
	if not d or not d.kind or not w then
		return nil
	end
	if d.kind == "camp" then
		for _, c in ipairs(w.camps) do
			if c.id == d.tid then
				return { name = (c.post and ("Региональная крепость, регион " .. c.region) or ("Лагерь варваров ур. " .. c.lv)), troops = c.troopsEst or { inf = c.n, arc = 0, cav = 0, siege = 0 }, wall = c.wall, tower = 0, x = c.x, z = c.z }
			end
		end
	elseif d.kind == "city" then
		for _, c in ipairs(w.cities) do
			if c.uid == d.tid then
				return { name = "Город " .. c.name .. (c.tag ~= "" and (" [" .. c.tag .. "]") or ""), troops = nil, wall = c.wallHp, tower = c.tower, city = true, x = c.x, z = c.z }
			end
		end
	elseif d.kind == "fort" and w.fort then
		local f = w.fort
		return { name = "Цитадель мира ур. " .. f.lv, troops = { inf = f.n, arc = 0, cav = 0, siege = 0 }, wall = f.wall, tower = f.tower, x = f.x, z = f.z }
	elseif d.kind == "node" then
		for _, nd in ipairs(w.nodes) do
			if nd.id == d.tid then
				return { name = "Ресурс: " .. Config.ResName[nd.t] .. " (" .. Util.fmt(nd.a) .. ")", node = true, troops = nil, wall = 0, tower = 0, x = nd.x, z = nd.z }
			end
		end
	elseif d.kind == "altar" then
		for _, al in ipairs(w.altars or {}) do
			if al.id == d.tid then
				return { name = tostring(al.name or al.id) .. (al.guard and al.guard > 0 and (" · охрана " .. Util.fmt(al.guard)) or ""), troops = al.guard and al.guard > 0 and { inf = al.guard, arc = 0, cav = 0, siege = 0 } or nil, wall = 0, tower = 0, x = al.x, z = al.z }
			end
		end
	end
	return nil
end

local function rebuildTargets()
	local w = App.world
	for _, b in ipairs(marchUi.targets) do
		b:Destroy()
	end
	marchUi.targets = {}
	if not w then
		return
	end
	local list = {}
	for _, c in ipairs(w.camps) do
		local label = c.post and ("Крепость рег." .. (c.region or "?")) or ("Лагерь ур." .. c.lv)
		table.insert(list, { kind = "camp", tid = c.id, text = label, col = c.post and Color3.fromRGB(160, 68, 36) or C.red })
	end
	if w.fort then
		table.insert(list, { kind = "fort", tid = w.fort.id, text = "Цитадель", col = Color3.fromRGB(150, 40, 40) })
	end
	local me = App.me
	local addedFoe = {}
	for _, x in ipairs(w.wars or {}) do
		local foe = nil
		if me and x.a == me.uid then
			foe = x.b
		elseif me and x.b == me.uid then
			foe = x.a
		end
		if foe and not addedFoe[foe] then
			addedFoe[foe] = true
			local name = "Город"
			for _, c in ipairs(w.cities) do
				if c.uid == foe then
					name = c.name:sub(1, 8)
				end
			end
			table.insert(list, { kind = "city", tid = foe, text = "Осада: " .. name, col = Color3.fromRGB(180, 60, 150) })
		end
	end
	if me and me.ally and me.ally.id ~= 0 then
		local warAllies = {}
		for _, aw in ipairs(me.allyWars or {}) do
			local oid = aw.other or aw.otherId
			if oid then
				warAllies[oid] = true
			end
		end
		for _, c in ipairs(w.cities) do
			if c.uid ~= me.uid and (c.allyId or 0) ~= 0 and warAllies[c.allyId] and not addedFoe[c.uid] then
				addedFoe[c.uid] = true
				table.insert(list, { kind = "city", tid = c.uid, text = "Враг: " .. c.name:sub(1, 8), col = Color3.fromRGB(180, 60, 150) })
			end
		end
	end
	for _, nd in ipairs(w.nodes) do
		if nd.a > 0 then
			table.insert(list, { kind = "node", tid = nd.id, text = Config.ResLetter[nd.t] .. " " .. Util.fmt(nd.a), col = rgb(Config.ResColor[nd.t]) })
		end
	end
	for i, e in ipairs(list) do
		local b = Kit.button(marchUi.targetBox, e.text, function()
			App.draft.kind = e.kind
			App.draft.tid = e.tid
			Panels.refresh()
		end, { Size = UDim2.fromOffset(120, 30), TextSize = 12, BackgroundColor3 = e.col, TextColor3 = C.text, LayoutOrder = i })
		table.insert(marchUi.targets, b)
	end
end

local function marchPanel()
	local m = Kit.modal("march", "Поход", 680, 640)
	marchUi.target = Kit.label(m.body, "", 14, { Size = UDim2.new(1, -6, 0, 40), LayoutOrder = 1, Font = Enum.Font.GothamBold })
	marchUi.verdict = Kit.label(m.body, "", 13, { Size = UDim2.new(1, -6, 0, 36), LayoutOrder = 2, TextWrapped = true })
	marchUi.targetBox = Kit.new("ScrollingFrame", { BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.new(1, -6, 0, 104), ScrollBarThickness = 4, CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, LayoutOrder = 3 }, m.body)
	local grid = Kit.new("UIGridLayout", { CellSize = UDim2.fromOffset(120, 30), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder }, marchUi.targetBox)
	local _ = grid
	local cmdRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 62), LayoutOrder = 4 }, m.body)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6) }, cmdRow)
	for _, c in ipairs(Config.Commanders) do
		marchUi.cmds[c.id] = Kit.button(cmdRow, c.name, function()
			local cmd = cmdOf(c.id)
			if cmd and not cmd.busy then
				App.draft.cmd = c.id
				Panels.refresh()
			end
		end, { Size = UDim2.new(0.2, -6, 1, 0), TextSize = 12 })
	end
	for i, k in ipairs(Config.TroopOrder) do
		local row = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 46), LayoutOrder = 5 + i, BackgroundColor3 = C.card })
		local name = Kit.label(row, Config.Troops[k].name, 14, { Position = UDim2.fromOffset(12, 4), Size = UDim2.new(0, 170, 0, 20), Font = Enum.Font.GothamBold })
		local avail = Kit.label(row, "", 12, { Position = UDim2.fromOffset(12, 24), Size = UDim2.new(0, 170, 0, 16), TextColor3 = C.sub })
		local minus = Kit.button(row, "-10", function()
			Panels.setTroop(k, App.draft.req[k] - 10)
		end, { Size = UDim2.fromOffset(56, 32), Position = UDim2.new(0, 196, 0.5, -16), TextSize = 13, BackgroundColor3 = Color3.fromRGB(70, 110, 180), TextColor3 = C.text })
		local val = Kit.label(row, "0", 16, { Position = UDim2.new(0, 258, 0, 0), Size = UDim2.new(0, 80, 1, 0), TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		local plus = Kit.button(row, "+10", function()
			Panels.setTroop(k, App.draft.req[k] + 10)
		end, { Size = UDim2.fromOffset(56, 32), Position = UDim2.new(0, 344, 0.5, -16), TextSize = 13, BackgroundColor3 = Color3.fromRGB(70, 110, 180), TextColor3 = C.text })
		local max = Kit.button(row, "Макс", function()
			Panels.setTroop(k, 999999)
		end, { Size = UDim2.fromOffset(64, 32), Position = UDim2.new(0, 408, 0.5, -16), TextSize = 12, BackgroundColor3 = C.green, TextColor3 = C.text })
		marchUi.troops[k] = { avail = avail, val = val, minus = minus, plus = plus, max = max }
	end
	marchUi.count = Kit.label(m.body, "", 14, { Size = UDim2.new(1, -6, 0, 26), LayoutOrder = 12, Font = Enum.Font.GothamBold })
	local bottom = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 44), LayoutOrder = 13 }, m.body)
	marchUi.send = Kit.button(bottom, "В поход!", function()
		local d = App.draft
		if not d or not d.kind or not d.cmd then
			return
		end
		App.cmd("march", d.cmd, d.req, d.kind, d.tid)
		d.req = { inf = 0, arc = 0, cav = 0, siege = 0 }
		Kit.close("march")
	end, { Size = UDim2.new(0, 200, 1, 0), Position = UDim2.new(1, -200, 0, 0), TextSize = 16 })
end

function Panels.setTroop(k, v)
	local d, me = App.draft, App.me
	if not d or not me then
		return
	end
	local cmd = cmdOf(d.cmd)
	local cap = marchCapFor(cmd)
	local others = totalDraft() - d.req[k]
	local limit = math.min(math.floor(me.home[k]), cap - others)
	d.req[k] = math.max(0, math.min(math.floor(v), limit))
	Panels.refresh()
end

function Panels.openMarch(preset)
	local me = App.me
	if not me then
		return
	end
	App.draft = App.draft or { req = { inf = 0, arc = 0, cav = 0, siege = 0 } }
	local d = App.draft
	if preset then
		d.kind = preset.kind
		d.tid = preset.tid
		d.req = { inf = 0, arc = 0, cav = 0, siege = 0 }
	end
	local cur = cmdOf(d.cmd)
	if not cur or cur.busy then
		d.cmd = nil
		for _, c in ipairs(me.cmds) do
			if not c.busy then
				d.cmd = c.id
				break
			end
		end
	end
	rebuildTargets()
	Kit.open("march")
	Panels.refresh()
end

local function refreshMarch()
	local me, w = App.me, App.world
	local d = App.draft
	if not me or not w or not d then
		return
	end
	local info = targetInfo()
	marchUi.target.Text = info and ("Цель: " .. info.name) or "Выберите цель: лагерь, ресурс или цитадель"
	local cmd = cmdOf(d.cmd)
	for _, c in ipairs(me.cmds) do
		local b = marchUi.cmds[c.id]
		local sel = c.id == d.cmd
		b.Text = c.name .. "\nур. " .. c.lv .. (c.busy and " · в походе" or "")
		b.BackgroundColor3 = sel and Color3.fromRGB(255, 220, 120) or (c.busy and C.btnOff or Color3.fromRGB(70, 110, 180))
		b.TextColor3 = sel and Color3.fromRGB(60, 34, 0) or C.text
		b:SetAttribute("Col", b.BackgroundColor3)
		Kit.setEnabled(b, not c.busy)
	end
	local cap = marchCapFor(cmd)
	local n = totalDraft()
	for _, k in ipairs(Config.TroopOrder) do
		local t = marchUi.troops[k]
		t.avail.Text = "в городе " .. Util.fmt(me.home[k])
		t.val.Text = tostring(d.req[k])
		Kit.setEnabled(t.plus, n < cap and me.home[k] > d.req[k])
		Kit.setEnabled(t.minus, d.req[k] > 0)
	end
	marchUi.count.Text = "Бойцов: " .. Util.fmt(n) .. " / " .. Util.fmt(cap) .. "   ·   походов " .. #(function()
		local out = {}
		for _, mm in ipairs(w.marches) do
			if mm.uid == me.uid then
				table.insert(out, mm)
			end
		end
		return out
	end)() .. "/" .. me.slots
	local ok = info ~= nil and n > 0 and cmd ~= nil and not cmd.busy
	Kit.setEnabled(marchUi.send, ok)
	if info and info.city then
		marchUi.verdict.Text = "Гарнизон города скрыт: разведки нет. Больше войск и осадных орудий — выше шанс взять стену и Ратушу."
		marchUi.verdict.TextColor3 = C.sub
	elseif info and info.troops and n > 0 then
		local ours = Battle.strength(d.req, 0, 0)
		local theirs = Battle.strength(info.troops, 0, info.wall * 0.5 + info.tower * 10)
		local ratio = ours / math.max(1, theirs)
		if ratio >= 1.4 then
			marchUi.verdict.Text = "Победа почти гарантирована. Потери будут небольшими."
			marchUi.verdict.TextColor3 = C.good
		elseif ratio >= 0.9 then
			marchUi.verdict.Text = "Исход спорный. Лучше добавить войск или союзников."
			marchUi.verdict.TextColor3 = C.goldHi
		else
			marchUi.verdict.Text = "Сил пока недостаточно: поход скорее всего отступит с большими потерями."
			marchUi.verdict.TextColor3 = C.warn
		end
	elseif info and info.node then
		marchUi.verdict.Text = "Ресурс: если там уже собирает другой игрок, начнётся дуэль за добычу."
		marchUi.verdict.TextColor3 = C.sub
	else
		marchUi.verdict.Text = ""
	end
end

---------------------------------------------------------------- командиры

local function heroesPanel()
	local m = Kit.modal("heroes", "Командиры", 700, 560)
	for i, c in ipairs(Config.Commanders) do
		local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 92), LayoutOrder = i, BackgroundColor3 = C.card })
		Kit.stroke(card, rgb(c.color), 1.5)
		local name = Kit.label(card, "", 15, { Position = UDim2.fromOffset(12, 6), Size = UDim2.new(1, -24, 0, 20), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		local skill = Kit.label(card, "", 12, { Position = UDim2.fromOffset(12, 28), Size = UDim2.new(1, -24, 0, 34), TextYAlignment = Enum.TextYAlignment.Top })
		local xpBg, xpFill = Kit.bar(card, 0, rgb(c.color))
		xpBg.Position = UDim2.fromOffset(12, 66)
		xpBg.Size = UDim2.new(1, -24, 0, 12)
		local xpText = Kit.label(card, "", 11, { Position = UDim2.fromOffset(12, 80), Size = UDim2.new(1, -24, 0, 12), TextColor3 = C.sub })
		heroRows[c.id] = { name = name, skill = skill, xpFill = xpFill, xpText = xpText, card = card }
	end
end

local function refreshHeroes()
	local me = App.me
	if not me then
		return
	end
	for _, c in ipairs(me.cmds) do
		local r = heroRows[c.id]
		local def = nil
		for _, d in ipairs(Config.Commanders) do
			if d.id == c.id then
				def = d
			end
		end
		local sk = Config.Skills[c.skill]
		r.name.Text = c.name .. " · " .. def.title .. " · ур. " .. c.lv .. (c.busy and " · в походе" or "")
		local spec = c.spec == "all" and "все войска" or Config.Troops[c.spec].name:lower()
		r.skill.Text = "Усиливает: " .. spec .. " (+3% за уровень).  Навык «" .. sk.name .. "»: " .. sk.desc
		r.xpFill.Size = UDim2.new(c.lv >= 10 and 1 or math.clamp(c.xp / math.max(1, c.need), 0, 1), 0, 1, 0)
		r.xpText.Text = c.lv >= 10 and "Максимальный уровень" or ("Опыт " .. Util.fmt(c.xp) .. " / " .. Util.fmt(c.need))
	end
end

---------------------------------------------------------------- задания

local function tasksPanel()
	local m = Kit.modal("tasks", "Задания и награды", 700, 600)
	Kit.label(m.body, "Ежедневные задания обновляются каждый день по UTC.", 12, { Size = UDim2.new(1, -6, 0, 18), LayoutOrder = 0, TextColor3 = C.sub })
	Panels.loginLabel = Kit.label(m.body, "", 14, { Size = UDim2.new(1, -6, 0, 40), LayoutOrder = 1, Font = Enum.Font.GothamBold })
	for i = 1, 4 do
		local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 10 + i, BackgroundColor3 = C.card })
		Kit.pad(card, 10)
		local text = Kit.label(card, "", 13, { Position = UDim2.fromOffset(0, 0), Size = UDim2.new(1, -158, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true })
		local bg, fill = Kit.bar(card, 0, C.green)
		bg.Position = UDim2.fromOffset(0, 28)
		bg.Size = UDim2.new(1, -158, 0, 10)
		local reward = Kit.label(card, "", 11, { Position = UDim2.fromOffset(0, 42), Size = UDim2.new(1, -158, 0, 18), TextWrapped = true, TextColor3 = C.goldHi })
		local claim = Kit.button(card, "Забрать", function()
			App.cmd("claim", i)
		end, { Size = UDim2.fromOffset(140, 36), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), TextSize = 13 })
		questRows[i] = { card = card, text = text, fill = fill, reward = reward, claim = claim }
	end
end

local function refreshTasks()
	local me = App.me
	if not me then
		return
	end
	local today = me.login.today and "сегодня награда получена" or "награда дня готова"
	Panels.loginLabel.Text = "Серия входа: " .. me.login.streak .. " дн. · " .. today
	for i = 1, 4 do
		local r = questRows[i]
		local q = me.quests[i]
		r.card.Visible = q ~= nil
		if q then
			local icon = q.claimed and "✔ " or ((q.p >= q.target) and "★ " or "• ")
			r.text.Text = icon .. q.text .. " — " .. q.p .. "/" .. q.target
			r.fill.Size = UDim2.new(math.clamp(q.p / q.target, 0, 1), 0, 1, 0)
			r.fill.BackgroundColor3 = q.claimed and C.green or ((q.p >= q.target) and C.gold or C.blue)
			local parts = {}
			for _, k in ipairs(Config.Res) do
				if q.reward[k] then
					table.insert(parts, Kit.resLabel(k, true) .. " " .. Util.fmt(q.reward[k]))
				end
			end
			if q.reward.xp then
				table.insert(parts, "опыт " .. q.reward.xp)
			end
			r.reward.Text = "Награда: " .. table.concat(parts, " · ")
			if q.claimed then
				r.claim.Text = "Получено"
				Kit.setEnabled(r.claim, false)
			else
				r.claim.Text = "Забрать"
				Kit.setEnabled(r.claim, q.p >= q.target)
			end
		end
	end
end

---------------------------------------------------------------- альянсы

local function allyPanel()
	local m = Kit.modal("ally", "Альянсы и дипломатия", 680, 640)
	local maxMem = Config.AllyMaxMembers or 15
	Kit.label(m.body, "Альянс объединяет до " .. maxMem .. " игроков (сохраняется между серверами). Союзники в одном бою получают +4% урона за каждого.", 12, { Size = UDim2.new(1, -6, 0, 34), LayoutOrder = 0, TextColor3 = C.sub, TextWrapped = true })
	Panels.allyStatus = Kit.label(m.body, "", 14, { Size = UDim2.new(1, -6, 0, 24), LayoutOrder = 1, Font = Enum.Font.GothamBold })
	local createRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 38), LayoutOrder = 2 }, m.body)
	local box = Kit.new("TextBox", {
		BackgroundColor3 = Color3.fromRGB(8, 20, 46),
		PlaceholderText = "Название нового альянса (3–18 символов)",
		PlaceholderColor3 = C.sub,
		Text = "",
		TextColor3 = C.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		ClearTextOnFocus = false,
		Size = UDim2.new(1, -160, 1, 0),
	}, createRow)
	Kit.corner(box, 8)
	Kit.button(createRow, "Создать", function()
		local len = utf8.len(box.Text) or #box.Text
		if len >= 3 then
			App.cmd("ally_create", box.Text)
			box.Text = ""
		else
			Kit.toast("Введите не менее 3 символов", "warn")
		end
	end, { Size = UDim2.fromOffset(146, 38), Position = UDim2.new(1, -146, 0, 0), TextSize = 14 })

	-- межсерверное приглашение по имени или UserId (для лидера)
	Panels.inviteRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 36), LayoutOrder = 3, Visible = false }, m.body)
	local invBox = Kit.new("TextBox", {
		BackgroundColor3 = Color3.fromRGB(8, 20, 46),
		PlaceholderText = "Пригласить игрока на любом сервере (имя или UserId)",
		PlaceholderColor3 = C.sub,
		Text = "",
		TextColor3 = C.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		ClearTextOnFocus = false,
		Size = UDim2.new(1, -160, 1, 0),
	}, Panels.inviteRow)
	Kit.corner(invBox, 8)
	Kit.button(Panels.inviteRow, "Пригласить", function()
		if #invBox.Text > 0 then
			App.cmd("ally_invite", invBox.Text)
			invBox.Text = ""
		end
	end, { Size = UDim2.fromOffset(146, 36), Position = UDim2.new(1, -146, 0, 0), TextSize = 13, BackgroundColor3 = C.green, TextColor3 = C.text })

	Panels.allyInvites = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 4 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.allyInvites)
	Panels.allyMine = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 5 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.allyMine)
	Panels.allyDiplo = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 6 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.allyDiplo)

	-- межсерверный поиск и пагинация каталога альянсов
	local searchRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 36), LayoutOrder = 7 }, m.body)
	local sBox = Kit.new("TextBox", {
		BackgroundColor3 = Color3.fromRGB(8, 20, 46),
		PlaceholderText = "Поиск альянса по названию или тегу (все серверы)",
		PlaceholderColor3 = C.sub,
		Text = "",
		TextColor3 = C.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		ClearTextOnFocus = false,
		Size = UDim2.new(1, -210, 1, 0),
	}, searchRow)
	Kit.corner(sBox, 8)
	Panels.allyPage = 1
	Panels.allyQuery = ""
	Kit.button(searchRow, "Найти", function()
		Panels.allyPage = 1
		Panels.allyQuery = sBox.Text
		App.cmd("ally_list", 1, Panels.allyQuery)
	end, { Size = UDim2.fromOffset(96, 36), Position = UDim2.new(1, -200, 0, 0), TextSize = 13, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.button(searchRow, "Сброс", function()
		sBox.Text = ""
		Panels.allyPage = 1
		Panels.allyQuery = ""
		Panels.allyInspected = nil
		App.cmd("ally_list", 1, "")
	end, { Size = UDim2.fromOffset(96, 36), Position = UDim2.new(1, -96, 0, 0), TextSize = 13, BackgroundColor3 = C.btnOff, TextColor3 = C.text })

	Panels.allyInspectBox = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 8 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.allyInspectBox)
	Panels.allyList = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 9 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.allyList)
end

local function clearChildren(f)
	for _, ch in ipairs(f:GetChildren()) do
		if not ch:IsA("UIListLayout") then
			ch:Destroy()
		end
	end
end

local function refreshAlly()
	local me = App.me
	if not me then
		return
	end
	if me.ally and (Panels.allyDetail == nil or os.clock() - (Panels.detailAt or 0) > 6) then
		Panels.detailAt = os.clock()
		App.cmd("ally_detail", me.ally.id)
	end
	if Panels.allyDir == nil or os.clock() - (Panels.dirAt or 0) > 8 then
		Panels.dirAt = os.clock()
		App.cmd("ally_list", Panels.allyPage or 1, Panels.allyQuery or "")
	end
	Panels.inviteRow.Visible = (me.ally ~= nil and me.ally.role == "leader")

	local dirItems = (Panels.allyDir and Panels.allyDir.items) or me.allies or {}
	local dirPage = (Panels.allyDir and Panels.allyDir.page) or (Panels.allyPage or 1)
	local dirMore = Panels.allyDir and Panels.allyDir.hasMore or false

	-- сбрасываем устаревшие детали при выходе или смене альянса
	if not me.ally or (Panels.allyDetail and Panels.allyDetail.id and Panels.allyDetail.id ~= me.ally.id) then
		Panels.allyDetail = nil
	end

	local sig = (me.ally and ("in" .. me.ally.id .. me.ally.role) or "out") .. "|p" .. dirPage .. (dirMore and "+" or "-")
	for _, inv in ipairs(me.invites or {}) do
		sig = sig .. "|i" .. inv.id .. ":" .. (inv.left or 0)
	end
	if Panels.allyDetail then
		for _, d in ipairs(Panels.allyDetail.diplo or {}) do
			sig = sig .. "|d" .. d.id .. d.state .. d.mine .. ":" .. d.theirs
		end
		for _, mm in ipairs(Panels.allyDetail.members or {}) do
			sig = sig .. "|m" .. mm.uid .. mm.role .. mm.score
		end
		sig = sig .. "|h" .. #(Panels.allyDetail.history or {})
	end
	if Panels.allyInspected then
		sig = sig .. "|ins" .. Panels.allyInspected.id .. ":" .. #(Panels.allyInspected.members or {})
	end
	for _, a in ipairs(dirItems) do
		sig = sig .. "|" .. a.id .. ":" .. a.n .. ":" .. a.score
	end
	if sig == lastAllySig then
		return
	end
	lastAllySig = sig
	clearChildren(Panels.allyInvites)
	clearChildren(Panels.allyMine)
	clearChildren(Panels.allyDiplo)
	clearChildren(Panels.allyInspectBox)
	clearChildren(Panels.allyList)

	if me.ally then
		local roleTxt = me.ally.role == "leader" and "лидер" or (me.ally.role == "officer" and "офицер" or "участник")
		Panels.allyStatus.Text = "Ваш альянс: [" .. me.ally.tag .. "] " .. me.ally.name .. " · роль: " .. roleTxt
		local tr = me.territory
		if tr then
			Panels.allyStatus.Text = Panels.allyStatus.Text .. string.format(" · регионов альянса %d · ваш бонус территорий +%d%%", tr.allyRegions or 0, tr.pct or 0)
		end
		Kit.button(Panels.allyMine, "Покинуть альянс", function()
			App.cmd("ally_leave")
		end, { Size = UDim2.fromOffset(200, 34), BackgroundColor3 = C.red, TextColor3 = C.text, LayoutOrder = 0 })
	else
		Panels.allyStatus.Text = "Вы не состоите в альянсе"
	end

	-- входящие межсерверные приглашения
	if #(me.invites or {}) > 0 then
		Kit.label(Panels.allyInvites, "Приглашения", 14, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi })
		for i, inv in ipairs(me.invites) do
			local card = Kit.card(Panels.allyInvites, { Size = UDim2.new(1, 0, 0, 44), LayoutOrder = i, BackgroundColor3 = Color3.fromRGB(60, 44, 20) })
			local leftStr = inv.left and (" · " .. fmtSec(inv.left)) or ""
			Kit.label(card, "[" .. inv.tag .. "] " .. inv.name .. leftStr, 14, { Position = UDim2.fromOffset(12, 4), Size = UDim2.new(1, -260, 0, 20), Font = Enum.Font.GothamBold })
			Kit.button(card, "Принять", function()
				App.cmd("ally_accept", inv.id)
			end, { Size = UDim2.fromOffset(110, 30), Position = UDim2.new(1, -240, 0.5, -15), TextSize = 13 })
			Kit.button(card, "Отклонить", function()
				App.cmd("ally_decline", inv.id)
			end, { Size = UDim2.fromOffset(110, 30), Position = UDim2.new(1, -122, 0.5, -15), TextSize = 13, BackgroundColor3 = C.btnOff, TextColor3 = C.text })
		end
	end

	-- состав своего альянса, казна, флаги, алтари, полевые бои и история войн
	if me.ally and Panels.allyDetail then
		local isLeader = me.ally.role == "leader"
		local strat = me.allyStrategy
		local maxM = (strat and strat.maxMembers) or (me.ally.max) or (Config.AllyMaxMembers or 15)
		local offMap = {}
		for _, oid in ipairs((strat and strat.officers) or me.ally.officers or {}) do
			offMap[oid] = true
		end
		Kit.label(Panels.allyMine, "Участники (" .. #(Panels.allyDetail.members or {}) .. "/" .. maxM .. ")", 14, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi, LayoutOrder = 1 })
		for i, mm in ipairs(Panels.allyDetail.members or {}) do
			local row = Kit.card(Panels.allyMine, { Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 1 + i, BackgroundColor3 = C.card })
			local isOff = offMap[mm.uid] == true
			local role = mm.role == "leader" and " · лидер" or (isOff and " · офицер" or "")
			local online = mm.online and "" or " · другой сервер / офлайн"
			Kit.label(row, mm.name .. role .. " · очки " .. Util.fmt(mm.score) .. online, 13, { Position = UDim2.fromOffset(10, 6), Size = UDim2.new(1, -300, 0, 22), Font = Enum.Font.GothamBold })
			if isLeader and mm.uid ~= me.uid then
				Kit.button(row, isOff and "Снять оф." or "Офицер", function()
					App.cmd("set_officer", mm.uid, not isOff)
				end, { Size = UDim2.fromOffset(88, 26), Position = UDim2.new(1, -292, 0.5, -13), TextSize = 11, BackgroundColor3 = C.gold, TextColor3 = C.bg })
				Kit.button(row, "Лидер", function()
					App.cmd("ally_transfer", mm.uid)
				end, { Size = UDim2.fromOffset(84, 26), Position = UDim2.new(1, -198, 0.5, -13), TextSize = 11, BackgroundColor3 = C.blue, TextColor3 = C.text })
				Kit.button(row, "Исключить", function()
					App.cmd("ally_kick", mm.uid)
				end, { Size = UDim2.fromOffset(100, 26), Position = UDim2.new(1, -108, 0.5, -13), TextSize = 11, BackgroundColor3 = C.red, TextColor3 = C.text })
			end
		end

		if strat then
			local tr = strat.treasury or {}
			local alB = strat.altars or {}
			local stCard = Kit.card(Panels.allyMine, { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 60, BackgroundColor3 = Color3.fromRGB(22, 48, 88) })
			Kit.pad(stCard, 8)
			Kit.new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, stCard)
			Kit.label(stCard, string.format("Казна текущего сервера: Еда %s · Дерево %s · Камень %s · Золото %s", Util.fmt(tr.food or 0), Util.fmt(tr.wood or 0), Util.fmt(tr.stone or 0), Util.fmt(tr.gold or 0)), 12, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi, TextWrapped = true })
			local dRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 28) }, stCard)
			local dKeys = { { "food", "+100 Еда" }, { "wood", "+100 Дер." }, { "stone", "+100 Кам." }, { "gold", "+100 Зол." } }
			for idx, pair in ipairs(dKeys) do
				Kit.button(dRow, pair[2], function()
					App.cmd("donate_ally", pair[1], 100)
				end, { Size = UDim2.new(0.24, -4, 0, 26), Position = UDim2.new((idx - 1) * 0.25, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.green, TextColor3 = C.text })
			end
			Kit.label(stCard, string.format("Территория (текущий сервер): флаги %d/%d · Алтари: Сбор +%d%% · Атака +%d%% · Защита +%d%% · Произв. +%d%%", strat.flags or 0, strat.flagLimit or 0, alB.gather or 0, alB.atk or 0, alB.def or 0, alB.prod or 0), 11, { Size = UDim2.new(1, 0, 0, 24), TextColor3 = C.text, TextWrapped = true })
			local canBuild = (me.ally.role == "leader" or me.ally.role == "officer")
			if canBuild then
				local bRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 28) }, stCard)
				Kit.button(bRow, "Поставить штаб", function()
					local Vis = require(script.Parent.Parent:WaitForChild("Visuals"))
					Kit.closeAll()
					Vis.beginPlacement("hq")
				end, { Size = UDim2.new(0.35, -4, 0, 26), Position = UDim2.new(0, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.blue, TextColor3 = C.text })
				Kit.button(bRow, "Поставить флаг", function()
					local Vis = require(script.Parent.Parent:WaitForChild("Visuals"))
					Kit.closeAll()
					Vis.beginPlacement("flag")
				end, { Size = UDim2.new(0.35, -4, 0, 26), Position = UDim2.new(0.36, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.blue, TextColor3 = C.text })
				Kit.button(bRow, "Отмена", function()
					local Vis = require(script.Parent.Parent:WaitForChild("Visuals"))
					Vis.cancelPlacement()
				end, { Size = UDim2.new(0.28, -2, 0, 26), Position = UDim2.new(0.72, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.btnOff, TextColor3 = C.text })
			end
			if #(strat.log or {}) > 0 then
				local last = strat.log[#strat.log]
				Kit.label(stCard, "Последний вклад: " .. tostring(last.name or "?") .. " · " .. Util.fmt((last.food or 0) + (last.wood or 0) + (last.stone or 0) + (last.gold or 0)), 11, { Size = UDim2.new(1, 0, 0, 16), TextColor3 = C.sub })
			end
			local wAlts = (App.world and App.world.altars) or {}
			if #wAlts > 0 then
				local parts = {}
				for _, al in ipairs(wAlts) do
					local pct = math.floor(100 * (al.progress or 0) / math.max(1, al.needTime or 1))
					local st
					if al.guard and al.guard > 0 then
						st = string.format("охрана %d/%d", al.guard, al.guardMax or al.guard)
					elseif al.state == "contested" or al.contested then
						st = "спор!"
					elseif al.ownerAlly and al.ownerAlly ~= 0 then
						st = "владелец #" .. tostring(al.ownerAlly)
					elseif pct > 0 then
						st = "захват " .. pct .. "%"
					else
						st = "свободен"
					end
					local bon = al.bonus and math.floor(al.bonus * 100 + 0.5) or 0
					parts[#parts + 1] = string.format("%s (+%d%%): %s", tostring(al.name or al.id), bon, st)
				end
				Kit.label(stCard, "Алтари мира: " .. table.concat(parts, " · "), 11, { Size = UDim2.new(1, 0, 0, 42), TextColor3 = C.goldHi, TextWrapped = true })
			end
			local fbs = (App.world and App.world.fieldBattles) or {}
			if #fbs > 0 then
				local fb = fbs[1]
				Kit.label(stCard, string.format("Полевой бой #%s: %d vs %d (%d/%d с · %d актив.)", tostring(fb.id), fb.nA or 0, fb.nB or 0, fb.age or 0, fb.maxDur or (Config.FieldMaxDuration or 120), #fbs), 11, { Size = UDim2.new(1, 0, 0, 18), TextColor3 = Color3.fromRGB(255, 190, 120), TextWrapped = true })
				local fRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 26) }, stCard)
				Kit.button(fRow, "Подкрепить", function()
					local h = hudRef()
					local fm = h.pickFreeMarch()
					if fm then
						App.cmd("reinforce_battle", fb.id, fm.id)
					elseif #h.redirectableMarches() > 0 then
						h.openRedirect("Подкрепление полевого боя #" .. tostring(fb.id), function(rm)
							App.cmd("reinforce_battle", fb.id, rm.id, true)
						end)
					else
						App.emit("notify", { text = "Нет свободных или перенаправляемых армий", kind = "warn" })
					end
				end, { Size = UDim2.new(0.49, -4, 0, 24), Position = UDim2.new(0, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.green, TextColor3 = C.text })
				Kit.button(fRow, "Отступить", function()
					for _, mm in ipairs((App.world and App.world.marches) or {}) do
						if mm.uid == me.uid then App.cmd("retreat_march", mm.id) break end
					end
				end, { Size = UDim2.new(0.49, -4, 0, 24), Position = UDim2.new(0.51, 0, 0, 1), TextSize = 11, BackgroundColor3 = C.red, TextColor3 = C.text })
			end
		end

		Kit.label(Panels.allyMine, "История войн альянса", 14, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi, LayoutOrder = 90 })
		if #(Panels.allyDetail.history or {}) == 0 then
			Kit.label(Panels.allyMine, "Войн ещё не было.", 12, { Size = UDim2.new(1, 0, 0, 18), TextColor3 = C.sub, LayoutOrder = 91 })
		end
		for i, h in ipairs(Panels.allyDetail.history or {}) do
			Kit.label(Panels.allyMine, "• " .. h.text, 12, { Size = UDim2.new(1, 0, 0, 30), TextWrapped = true, LayoutOrder = 100 + i })
		end
	end

	-- дипломатия альянса
	if me.ally and Panels.allyDetail and me.ally.role == "leader" then
		Kit.label(Panels.allyDiplo, "Дипломатия (только лидер)", 14, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi })
		for i, d in ipairs(Panels.allyDetail.diplo or {}) do
			local card = Kit.card(Panels.allyDiplo, { Size = UDim2.new(1, 0, 0, 44), LayoutOrder = i, BackgroundColor3 = C.card })
			local state = d.state == "allied" and "союз" or d.state == "war" and ("война " .. d.mine .. ":" .. d.theirs .. " · " .. fmtSec(d.left)) or "нейтралитет"
			Kit.label(card, "[" .. d.tag .. "] " .. d.name .. " · " .. state, 14, { Position = UDim2.fromOffset(12, 4), Size = UDim2.new(1, -320, 0, 20), Font = Enum.Font.GothamBold })
			Kit.button(card, "Союз", function()
				App.cmd("diplo", d.id, "allied")
			end, { Size = UDim2.fromOffset(90, 30), Position = UDim2.new(1, -300, 0.5, -15), TextSize = 12, BackgroundColor3 = C.green, TextColor3 = C.text })
			Kit.button(card, "Война", function()
				App.cmd("diplo", d.id, "war")
			end, { Size = UDim2.fromOffset(90, 30), Position = UDim2.new(1, -200, 0.5, -15), TextSize = 12, BackgroundColor3 = C.red, TextColor3 = C.text })
			Kit.button(card, "Мир", function()
				App.cmd("diplo", d.id, "neutral")
			end, { Size = UDim2.fromOffset(90, 30), Position = UDim2.new(1, -100, 0.5, -15), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
		end
	end

	-- карточка просмотра выбранного альянса из каталога
	if Panels.allyInspected then
		local ins = Panels.allyInspected
		local boxCard = Kit.card(Panels.allyInspectBox, { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = Color3.fromRGB(22, 48, 92) })
		Kit.pad(boxCard, 10)
		Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, boxCard)
		local head = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = 1 }, boxCard)
		Kit.label(head, "Состав [" .. ins.tag .. "] " .. ins.name .. " · очки " .. Util.fmt(ins.score or 0), 14, { Size = UDim2.new(1, -34, 1, 0), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		Kit.button(head, "X", function()
			Panels.allyInspected = nil
			lastAllySig = ""
			Panels.refresh()
		end, { Size = UDim2.fromOffset(26, 22), Position = UDim2.new(1, -26, 0, 1), TextSize = 11, BackgroundColor3 = C.red, TextColor3 = C.text })
		for idx, mm in ipairs(ins.members or {}) do
			local rText = mm.role == "leader" and " (лидер)" or ""
			Kit.label(boxCard, idx .. ". " .. mm.name .. rText .. " — очки " .. Util.fmt(mm.score), 12, { Size = UDim2.new(1, 0, 0, 18), LayoutOrder = 1 + idx })
		end
		if me.ally and me.ally.role == "leader" and me.ally.id ~= ins.id then
			local actRow = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 20 }, boxCard)
			Kit.button(actRow, "Союз", function()
				App.cmd("diplo", ins.id, "allied")
			end, { Size = UDim2.fromOffset(90, 28), Position = UDim2.fromOffset(0, 1), TextSize = 12, BackgroundColor3 = C.green, TextColor3 = C.text })
			Kit.button(actRow, "Война", function()
				App.cmd("diplo", ins.id, "war")
			end, { Size = UDim2.fromOffset(90, 28), Position = UDim2.fromOffset(98, 1), TextSize = 12, BackgroundColor3 = C.red, TextColor3 = C.text })
			Kit.button(actRow, "Мир", function()
				App.cmd("diplo", ins.id, "neutral")
			end, { Size = UDim2.fromOffset(90, 28), Position = UDim2.fromOffset(196, 1), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
		end
	end

	-- межсерверный каталог альянсов с сортировкой по рейтингу и пагинацией
	Kit.label(Panels.allyList, string.format("Рейтинг альянсов (все серверы · стр. %d)", dirPage), 14, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBold, TextColor3 = C.goldHi, LayoutOrder = 0 })
	if #dirItems == 0 then
		Kit.label(Panels.allyList, "Альянсы не найдены.", 12, { Size = UDim2.new(1, 0, 0, 22), TextColor3 = C.sub, LayoutOrder = 1 })
	end
	for i, a in ipairs(dirItems) do
		local card = Kit.card(Panels.allyList, { Size = UDim2.new(1, 0, 0, 48), LayoutOrder = i, BackgroundColor3 = C.card })
		Kit.label(card, "[" .. a.tag .. "] " .. a.name, 14, { Position = UDim2.fromOffset(12, 6), Size = UDim2.new(1, -250, 0, 20), Font = Enum.Font.GothamBold })
		local mx = a.max or (Config.AllyMaxMembers or 15)
		Kit.label(card, a.n .. "/" .. mx .. " · регионы " .. (a.regions or 0) .. " · рейтинг " .. Util.fmt(a.score), 12, { Position = UDim2.fromOffset(12, 26), Size = UDim2.new(1, -250, 0, 16), TextColor3 = C.sub })
		Kit.button(card, "Состав", function()
			App.cmd("ally_inspect", a.id)
		end, { Size = UDim2.fromOffset(92, 32), Position = UDim2.new(1, -234, 0.5, -16), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
		local join = Kit.button(card, me.ally and "Занят" or "Вступить", function()
			App.cmd("ally_join", a.id)
		end, { Size = UDim2.fromOffset(120, 32), Position = UDim2.new(1, -132, 0.5, -16), TextSize = 13 })
		Kit.setEnabled(join, (not me.ally) and a.n < mx)
	end
	local nav = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = 100 }, Panels.allyList)
	local prevBtn = Kit.button(nav, "◀ Пред.", function()
		if dirPage > 1 then
			Panels.allyPage = dirPage - 1
			App.cmd("ally_list", Panels.allyPage, Panels.allyQuery or "")
		end
	end, { Size = UDim2.fromOffset(110, 30), Position = UDim2.fromOffset(0, 2), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.setEnabled(prevBtn, dirPage > 1)
	local nextBtn = Kit.button(nav, "След. ▶", function()
		if dirMore then
			Panels.allyPage = dirPage + 1
			App.cmd("ally_list", Panels.allyPage, Panels.allyQuery or "")
		end
	end, { Size = UDim2.fromOffset(110, 30), Position = UDim2.fromOffset(120, 2), TextSize = 12, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.setEnabled(nextBtn, dirMore)
end

---------------------------------------------------------------- рейтинг

local function rankPanel()
	local m = Kit.modal("rank", "Рейтинг", 520, 560)
	Panels.rankBody = Kit.new("Frame", { BackgroundTransparency = 1, AutomaticSize = Enum.AutomaticSize.Y, Size = UDim2.new(1, -6, 0, 0), LayoutOrder = 1 }, m.body)
	Kit.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.rankBody)
end

local function renderRank(data)
	clearChildren(Panels.rankBody)
	local sig = ""
	for _, e in ipairs(data.data) do
		sig = sig .. e.name .. e.score
	end
	lastRankSig = sig
	Kit.label(Panels.rankBody, "Лучшие игроки (все время)", 15, { Size = UDim2.new(1, 0, 0, 22), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
	if #data.data == 0 then
		Kit.label(Panels.rankBody, "Пока нет результатов. Таблица обновляется раз в несколько минут.", 12, { Size = UDim2.new(1, 0, 0, 30), TextColor3 = C.sub })
	end
	for i, e in ipairs(data.data) do
		local card = Kit.card(Panels.rankBody, { Size = UDim2.new(1, 0, 0, 36), LayoutOrder = i, BackgroundColor3 = i <= 3 and Color3.fromRGB(70, 56, 20) or C.card })
		Kit.label(card, "#" .. i .. "  " .. e.name, 14, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -120, 1, 0), Font = Enum.Font.GothamBold })
		Kit.label(card, Util.fmt(e.score), 14, { Position = UDim2.new(1, -110, 0, 0), Size = UDim2.fromOffset(98, 36), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = C.goldHi, Font = Enum.Font.GothamBlack })
	end
	if data.you then
		Kit.label(Panels.rankBody, "Ваши очки: " .. Util.fmt(data.you), 13, { Size = UDim2.new(1, 0, 0, 24), TextColor3 = C.sub })
	end
end

---------------------------------------------------------------- магазин

local function productPrice(id, infoType)
	local key = tostring(id) .. tostring(infoType)
	if priceCache[key] ~= nil then
		return priceCache[key]
	end
	local ok, info = pcall(function()
		return MPS:GetProductInfo(id, infoType)
	end)
	local text = "—"
	if ok and info and info.PriceInRobux then
		text = info.PriceInRobux .. " R$"
	end
	priceCache[key] = text
	return text
end

local function shopPanel()
	local m = Kit.modal("shop", "Магазин", 640, 600)
	Kit.label(m.body, "Покупки за Robux. Товары выдаются один раз и сохраняются в вашем профиле.", 12, { Size = UDim2.new(1, -6, 0, 30), TextColor3 = C.sub, LayoutOrder = 0 })
	Panels.shopRows = {}
	for i, prod in ipairs(Config.Products) do
		local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 66), LayoutOrder = i, BackgroundColor3 = C.card })
		Kit.label(card, prod.name, 15, { Position = UDim2.fromOffset(12, 6), Size = UDim2.new(1, -200, 0, 22), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		Kit.label(card, prod.desc, 12, { Position = UDim2.fromOffset(12, 30), Size = UDim2.new(1, -200, 0, 30), TextColor3 = C.sub, TextWrapped = true })
		local buy = Kit.button(card, "Купить", function()
			if prod.id == 0 then
				Kit.toast("Товар ещё не настроен: укажите ID в Config.Products", "warn")
				return
			end
			MPS:PromptProductPurchase(LP, prod.id)
		end, { Size = UDim2.fromOffset(170, 38), Position = UDim2.new(1, -182, 0.5, -19), TextSize = 14 })
		Panels.shopRows[prod.key] = { buy = buy, prod = prod }
	end
	local vipCard = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 76), LayoutOrder = 50, BackgroundColor3 = Color3.fromRGB(64, 36, 100) })
	Kit.label(vipCard, "VIP: +25% производства, +1 строитель, +1 поход, +20% склад", 14, { Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -200, 0, 40), Font = Enum.Font.GothamBlack, TextWrapped = true })
	Panels.vipBuy = Kit.button(vipCard, "Получить VIP", function()
		if Config.Vip.id == 0 then
			Kit.toast("VIP ещё не настроен: укажите ID в Config.Vip", "warn")
			return
		end
		MPS:PromptGamePassPurchase(LP, Config.Vip.id)
	end, { Size = UDim2.fromOffset(170, 38), Position = UDim2.new(1, -182, 0.5, -19), TextSize = 14, BackgroundColor3 = Color3.fromRGB(190, 110, 255), TextColor3 = C.text })
end

local function refreshShop()
	local me = App.me
	for key, r in pairs(Panels.shopRows or {}) do
		local configured = type(r.prod.id) == "number" and r.prod.id > 0
		local owned = key == "starter" and me and me.starter
		if not configured then
			r.buy.Text = "Не настроено"
			Kit.setEnabled(r.buy, false)
		elseif owned then
			r.buy.Text = "Получено"
			Kit.setEnabled(r.buy, false)
		else
			local price = productPrice(r.prod.id, Enum.InfoType.Product)
			r.buy.Text = "Купить · " .. price
			Kit.setEnabled(r.buy, true)
		end
	end
	if Panels.vipBuy then
		local configured = type(Config.Vip.id) == "number" and Config.Vip.id > 0
		local owned = me and me.vip
		if owned then
			Panels.vipBuy.Text = "VIP активен"
			Kit.setEnabled(Panels.vipBuy, false)
		elseif not configured then
			Panels.vipBuy.Text = "Не настроено"
			Kit.setEnabled(Panels.vipBuy, false)
		else
			Panels.vipBuy.Text = "Получить · " .. productPrice(Config.Vip.id, Enum.InfoType.GamePass)
			Kit.setEnabled(Panels.vipBuy, true)
		end
	end
end

---------------------------------------------------------------- настройки, помощь, приветствие

local function mapPanel()
	local m = Kit.modal("map", "Карта регионов", 720, 600)
	Kit.label(m.body, "Разрушьте крепость региона — и он перейдёт к вам. Каждый регион даёт бонус к производству.", 12, { Size = UDim2.new(1, -6, 0, 36), LayoutOrder = 1, TextColor3 = C.sub, TextWrapped = true })
	Panels.mapStatus = Kit.label(m.body, "", 15, { Size = UDim2.new(1, -6, 0, 26), LayoutOrder = 2, Font = Enum.Font.GothamBold, TextColor3 = C.goldHi })
	Panels.mapGrid = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 320), LayoutOrder = 3 }, m.body)
	Kit.new("UIGridLayout", { CellSize = UDim2.fromOffset(196, 92), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder }, Panels.mapGrid)
	Panels.mapCells = {}
end

local function refreshMap()
	local w, me = App.world, App.me
	if not w or not me or not Panels.mapGrid then
		return
	end
	local mine, posts = 0, 0
	for _, r in ipairs(w.regions or {}) do
		if r.owner == me.uid then
			mine = mine + 1
		end
		if r.postAlive then
			posts = posts + 1
		end
	end
	local bonus = me.territory and math.floor((me.territory.mult - 1) * 100 + 0.5) or 0
	local tr = me.territory or { pct = 0, own = 0, ally = 0, maxPct = 20, captures = 0 }
	Panels.mapStatus.Text = string.format("Бонус производства +%d%% (максимум %d%%): свои регионы %d, регионы альянса %d · захватов: %d · крепостей: %d",
		tr.pct or bonus, tr.maxPct or 20, tr.own or mine, tr.ally or 0, tr.captures or 0, posts)
	for i = 1, 9 do
		local cell = Panels.mapCells[i]
		if not cell then
			cell = Kit.card(Panels.mapGrid, { Size = UDim2.fromOffset(196, 92), LayoutOrder = i, BackgroundColor3 = C.card })
			Panels.mapCells[i] = cell
		end
		clearChildren(cell)
		local reg = nil
		for _, r in ipairs(w.regions or {}) do
			if r.id == i then
				reg = r
			end
		end
		local col = C.card
		local who = "Нейтральная земля"
		local status = "Крепость: нет данных"
		if reg then
			if reg.owner == me.uid then
				col = Color3.fromRGB(40, 96, 60)
				who = "Ваша территория"
			elseif reg.owner ~= 0 then
				col = Color3.fromRGB(96, 52, 96)
				who = reg.ownerName .. (reg.allyTag ~= "" and (" [" .. reg.allyTag .. "]") or "")
			end
			status = reg.postAlive and "Крепость стоит" or ("Крепость возродится через " .. fmtSec(reg.respawnIn))
		end
		cell.BackgroundColor3 = col
		Kit.stroke(cell, C.gold, 1.2)
		Kit.label(cell, "Регион " .. i, 14, { Position = UDim2.fromOffset(10, 6), Size = UDim2.new(1, -20, 0, 20), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		Kit.label(cell, who, 12, { Position = UDim2.fromOffset(10, 28), Size = UDim2.new(1, -20, 0, 18), TextWrapped = true })
		Kit.label(cell, status, 11, { Position = UDim2.fromOffset(10, 48), Size = UDim2.new(1, -20, 0, 16), TextColor3 = C.sub })
		local myAlly = me.ally and me.ally.id or 0
		local mineRegion = reg and reg.owner == me.uid
		local allyRegion = reg and myAlly ~= 0 and reg.ally == myAlly
		local canAttack = reg ~= nil and reg.postAlive and not mineRegion and not allyRegion
		local label = mineRegion and "Ваша земля" or (allyRegion and "Земля альянса" or "Атаковать крепость")
		local btn = Kit.button(cell, label, function()
			if canAttack then
				Kit.close("map")
				Panels.openMarch({ kind = "camp", tid = reg.postId })
			end
		end, { Size = UDim2.fromOffset(150, 26), Position = UDim2.new(0, 10, 1, -34), TextSize = 11, BackgroundColor3 = C.blue, TextColor3 = C.text })
		Kit.setEnabled(btn, canAttack)
	end
end

local function settingsPanel()
	local m = Kit.modal("settings", "Настройки", 460, 460)
	local function toggle(title, get, set)
		local b
		b = Kit.button(m.body, "", function()
			set(not get())
			b.Text = title .. ": " .. (get() and "вкл" or "выкл")
		end, { Size = UDim2.new(1, -6, 0, 40), TextSize = 14, BackgroundColor3 = Color3.fromRGB(70, 110, 180), TextColor3 = C.text })
		b.Text = title .. ": " .. (get() and "вкл" or "выкл")
	end
	toggle("Подписи над объектами", function()
		return App.settings.labels
	end, function(v)
		App.settings.labels = v
		App.emit("labels", v)
	end)
	toggle("Эффекты боя", function()
		return App.settings.fx
	end, function(v)
		App.settings.fx = v
	end)
	toggle("Музыка", function()
		return App.settings.music ~= false
	end, function(v)
		App.settings.music = v
		Sfx.music(v)
	end)
	local function qualityLabel(q)
		if q == "low" then
			return "низкая (слабые устройства)"
		elseif q == "medium" then
			return "средняя (стандартные устройства)"
		end
		return "высокая (мощные устройства)"
	end
	local qBtn
	qBtn = Kit.button(m.body, "", function()
		local cur = App.settings.quality or "high"
		local nxt = cur == "high" and "medium" or (cur == "medium" and "low" or "high")
		App.settings.quality = nxt
		qBtn.Text = "Графика: " .. qualityLabel(nxt)
		App.emit("quality")
	end, { Size = UDim2.new(1, -6, 0, 40), TextSize = 14, BackgroundColor3 = Color3.fromRGB(70, 110, 180), TextColor3 = C.text })
	qBtn.Text = "Графика: " .. qualityLabel(App.settings.quality or "high")
	App.on("quality", function()
		qBtn.Text = "Графика: " .. qualityLabel(App.settings.quality or "high")
	end)
	Kit.button(m.body, "Как играть", function()
		Kit.open("help")
	end, { Size = UDim2.new(1, -6, 0, 40), TextSize = 14 })
	Kit.button(m.body, "Пропустить обучение", function()
		App.cmd("skip_tutorial")
		Kit.close("settings")
	end, { Size = UDim2.new(1, -6, 0, 40), TextSize = 14, BackgroundColor3 = C.btnOff, TextColor3 = C.text })
end

local function helpPanel()
	local m = Kit.modal("help", "Как играть", 720, 620)
	local blocks = {
		{ "Цель", "Стройте город, обучайте войска и отправляйте походы. Разрушайте лагеря варваров, собирайте ресурсы и штурмуйте цитадель мира вместе с другими игроками. Побеждает тот, кто сильнее растёт и держит оборону." },
		{ "Экономика", "Фермы, лесопилки, каменоломни и шахты производят ресурсы каждую секунду. Склад ограничен уровнем Ратуши. Два строителя (третий — в VIP) одновременно строят и улучшают здания." },
		{ "Армия", "Пехота сильна против кавалерии, кавалерия — против лучников, лучники — против пехоты, осадные орудия ломают стены. Бойцы из госпиталя возвращаются после боя." },
		{ "Походы", "Выберите командира, войска и цель. Союзники в одном бою получают бонус. Походы на один ресурс с чужим игроком начинают дуэль за добычу." },
		{ "Налёты", "Из цитадели идут отряды врага к городам игроков. Стена и башни помогают гарнизону. Перед налётом появится предупреждение." },
		{ "Управление ПК", "WASD или стрелки — камера, Q/E — поворот, колесо — приближение, ПКМ + движение — поворот, ЛКМ — выбор. B — строить, M — поход, H — командиры, T — задания, L — альянс, R — рейтинг, O — магазин, 1–5 — свой поход, X — отозвать, Пробел — к городу, Esc — закрыть." },
		{ "Управление на телефоне", "Перетаскивание пальцем — камера. Нажатие — выбор. Два пальца — масштаб и поворот. Кнопки внизу — основные действия." },
	}
	for i, b in ipairs(blocks) do
		local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = i, BackgroundColor3 = C.card })
		Kit.pad(card, 10)
		Kit.label(card, b[1], 15, { Size = UDim2.new(1, 0, 0, 20), Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
		Kit.label(card, b[2], 13, { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true })
	end
end

local function introPanel()
	local m = Kit.modal("intro", "Добро пожаловать в Blockdoms", 560, 420)
	Kit.label(m.body, "Вы правитель блочного королевства. Ваш город уже стоит на карте — пора расширять его.", 15, { Size = UDim2.new(1, -6, 0, 50), TextWrapped = true, LayoutOrder = 1 })
	Kit.label(m.body, "Короткое обучение проведёт шаг за шагом: постройте Казарму, обучите войска, разрушьте лагерь варваров. За каждый шаг — награда.", 13, { Size = UDim2.new(1, -6, 0, 60), TextWrapped = true, TextColor3 = C.sub, LayoutOrder = 2 })
	Kit.button(m.body, "Начать обучение", function()
		App.cmd("intro")
		Kit.close("intro")
	end, { Size = UDim2.new(1, -6, 0, 46), TextSize = 16, LayoutOrder = 3 })
	Kit.button(m.body, "Пропустить обучение", function()
		App.cmd("skip_tutorial")
		App.cmd("intro")
		Kit.close("intro")
	end, { Size = UDim2.new(1, -6, 0, 40), TextSize = 14, BackgroundColor3 = C.btnOff, TextColor3 = C.text, LayoutOrder = 4 })
end

local function profilePanel()
	local m = Kit.modal("profile", "Профиль игрока", 480, 500)
	Panels.profileHead = Kit.label(m.body, "", 16, { Size = UDim2.new(1, -6, 0, 26), LayoutOrder = 1, Font = Enum.Font.GothamBlack, TextColor3 = C.goldHi })
	Panels.profileMeta = Kit.label(m.body, "", 13, { Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2, TextColor3 = C.sub })
	local card = Kit.card(m.body, { Size = UDim2.new(1, -6, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 3, BackgroundColor3 = C.card })
	Kit.pad(card, 10)
	Panels.profileStats = Kit.label(card, "", 13, { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true })
	local row = Kit.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -6, 0, 38), LayoutOrder = 4 }, m.body)
	Kit.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), HorizontalAlignment = Enum.HorizontalAlignment.Center }, row)
	Kit.button(row, "Рейтинг", function()
		App.cmd("rank")
		Kit.open("rank")
	end, { Size = UDim2.new(0.5, -4, 1, 0), TextSize = 13, BackgroundColor3 = C.blue, TextColor3 = C.text })
	Kit.button(row, "Настройки", function()
		Kit.open("settings")
	end, { Size = UDim2.new(0.5, -4, 1, 0), TextSize = 13, BackgroundColor3 = Color3.fromRGB(54, 72, 112), TextColor3 = C.text })
end

local function refreshProfile()
	local me, w = App.me, App.world
	if not me or not Panels.profileHead then
		return
	end
	local tag = (me.ally and me.ally.tag and me.ally.tag ~= "") and (" [" .. me.ally.tag .. "]") or ""
	Panels.profileHead.Text = tostring(me.name or "Игрок") .. tag
	local meta = {
		"Очки: <b>" .. Util.fmt(me.score or 0) .. "</b> (лучший: " .. Util.fmt(me.best or 0) .. ")",
		"Ратуша ур. " .. tostring(me.hall or 1) .. " · Прочность: " .. Util.fmt(me.hallHp or 0) .. "/" .. Util.fmt(me.hallMax or 0),
		"Мир ур. " .. tostring(w and w.wl or 1) .. (me.vip and " · VIP активен" or ""),
	}
	if me.ally then
		table.insert(meta, "Альянс: " .. tostring(me.ally.name or me.ally.tag))
	end
	if me.territory and (me.territory.pct or 0) > 0 then
		table.insert(meta, "Бонус территорий: +" .. tostring(me.territory.pct) .. "%")
	end
	Panels.profileMeta.Text = table.concat(meta, "\n")
	local st = me.stats or {}
	local statLines = {
		"Построено / улучшено зданий: " .. Util.fmt(st.built or 0),
		"Обучено бойцов: " .. Util.fmt(st.trained or 0),
		"Собрано ресурсов: " .. Util.fmt(st.gathered or 0),
		"Побед над лагерями: " .. Util.fmt(st.camps or 0) .. " · Цитаделей: " .. Util.fmt(st.forts or 0),
		"Отбито налётов: " .. Util.fmt(st.raids or 0),
		"Войны: побед " .. Util.fmt(st.warWins or 0) .. " · поражений " .. Util.fmt(st.warLosses or 0),
		"Повержено врагов: " .. Util.fmt(st.kills or 0) .. " · Потери: " .. Util.fmt(st.dead or 0),
	}
	Panels.profileStats.Text = table.concat(statLines, "\n")
end

---------------------------------------------------------------- публичное API

function Panels.build()
	buildPanel()
	marchPanel()
	mapPanel()
	heroesPanel()
	tasksPanel()
	allyPanel()
	rankPanel()
	shopPanel()
	profilePanel()
	settingsPanel()
	helpPanel()
	introPanel()

	App.on("rank", function(data)
		if data.kind == "top" then
			renderRank(data)
		elseif data.kind == "ally" then
			Panels.allyDetail = data.data
			lastAllySig = ""
			Panels.refresh()
		elseif data.kind == "ally_list" then
			Panels.allyDir = data.data
			if data.data and data.data.page then
				Panels.allyPage = data.data.page
			end
			lastAllySig = ""
			Panels.refresh()
		elseif data.kind == "ally_inspect" then
			Panels.allyInspected = data.data
			lastAllySig = ""
			Panels.refresh()
		end
	end)
	App.on("me", Panels.refresh)
	App.on("world", Panels.refresh)
	App.on("modal", function()
		Panels.refresh()
	end)
end

function Panels.refresh()
	if Kit.isOpen("build") then
		refreshBuild()
	end
	if Kit.isOpen("march") then
		refreshMarch()
	end
	if Kit.isOpen("heroes") then
		refreshHeroes()
	end
	if Kit.isOpen("tasks") then
		refreshTasks()
	end
	if Kit.isOpen("ally") then
		refreshAlly()
	end
	if Kit.isOpen("shop") then
		refreshShop()
	end
	if Kit.isOpen("map") then
		refreshMap()
	end
	if Kit.isOpen("profile") then
		refreshProfile()
	end
end

-- Открыть приветствие для новичков один раз
function Panels.maybeIntro(me)
	if not me.intro and me.tut > 0 then
		Kit.open("intro")
	end
end

return Panels
