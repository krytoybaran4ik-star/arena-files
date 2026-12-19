--[[
	Blockdoms — точка входа клиента (StarterPlayerScripts/Client/Main).
	Собирает интерфейс, принимает данные сервера, управляет камерой и выбором объектов.
	Ввод: клавиатура и мышь (ПК), касания и жесты (телефон и планшет).
]]
print("[BOOT] Client Main started")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local LP = Players.LocalPlayer
local Client = script.Parent
local CharacterHider = require(Client:WaitForChild("CharacterHider"))
-- Скрываем персонажей ВСЕХ игроков сразу (до ожидания Remotes и построения UI),
-- чтобы исключить даже кратковременное мерцание на экране при входе и Reset.
CharacterHider.init(Players)

local App = require(Client:WaitForChild("App"))
local Camera = require(Client:WaitForChild("Camera"))
local Visuals = require(Client:WaitForChild("Visuals"))
local Ui = Client:WaitForChild("Ui")
local Kit = require(Ui:WaitForChild("Kit"))
local Hud = require(Ui:WaitForChild("Hud"))
local Panels = require(Ui:WaitForChild("Panels"))
local Config = require(RS:WaitForChild("Shared"):WaitForChild("Config"))
local Sfx = require(Client:WaitForChild("Sfx"))
local Remotes = RS:WaitForChild("Remotes")
print("[BOOT] Client Remotes ready")

-- Управление персонажем отключаем: игрок управляет камерой и интерфейсом
pcall(function()
	require(LP:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule")):GetControls():Disable()
end)

local gui = Instance.new("ScreenGui")
gui.Name = "Blockdoms"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = LP:WaitForChild("PlayerGui")

App.remotes = Remotes
Hud.build(gui)
Panels.build()
Camera.init()
Camera.setBounds(Config.MapSize * Config.Tile / 2 - 24)

-- Адаптация HUD при изменении размера экрана или системного отступа Roblox (TopbarInset)
local function bindLayoutEvents()
	pcall(function()
		local GS = game:GetService("GuiService")
		GS:GetPropertyChangedSignal("TopbarInset"):Connect(function()
			Hud.updateLayout()
		end)
	end)
	local camConn
	local function hookCam(cam)
		if camConn then
			pcall(function()
				camConn:Disconnect()
			end)
			camConn = nil
		end
		if cam then
			pcall(function()
				camConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
					Hud.updateLayout()
				end)
			end)
		end
	end
	hookCam(workspace.CurrentCamera)
	pcall(function()
		workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
			hookCam(workspace.CurrentCamera)
			Hud.updateLayout()
		end)
	end)
end
bindLayoutEvents()

---------------------------------------------------------------- данные сервера

local focused = false

local function focusOwnCity()
	local me, w = App.me, App.world
	if not me or not w then
		return
	end
	for _, c in ipairs(w.cities) do
		if c.uid == me.uid then
			Camera.focusOn(c.x, c.z, 136)
			return
		end
	end
end

local firstWorldLogged = false
Remotes.World.OnClientEvent:Connect(function(w)
	if not firstWorldLogged then
		firstWorldLogged = true
		print("[BOOT] Client received first World snapshot")
	end
	App.world = w
	local ok, err = xpcall(Visuals.applyWorld, debug.traceback, w)
	if not ok then
		warn("[Blockdoms] мир: " .. tostring(err))
	end
	if not focused and App.me then
		focused = true
		focusOwnCity()
		Camera.snap()
	end
	App.emit("world", w)
end)

task.delay(6, function()
	if not firstWorldLogged then
		warn("[BOOT] Client has not received Remotes.World after 6s — check Server Output for [BOOT] errors")
	end
end)

Remotes.Me.OnClientEvent:Connect(function(me)
	local first = App.me == nil
	App.me = me
	if first then
		Panels.maybeIntro(me)
	end
	if not focused and App.world then
		focused = true
		focusOwnCity()
		Camera.snap()
	end
	App.emit("me", me)
end)

Remotes.Moves.OnClientEvent:Connect(function(list)
	Visuals.applyMoves(list)
end)

Remotes.Fx.OnClientEvent:Connect(function(list)
	Visuals.fx(list)
end)

Remotes.Notify.OnClientEvent:Connect(function(text, kind)
	Kit.toast(text, kind)
	Sfx.forKind(kind)
end)

Remotes.Rank.OnClientEvent:Connect(function(data)
	App.emit("rank", data)
end)

---------------------------------------------------------------- выбор объектов

local function pick(pos)
	local cam = workspace.CurrentCamera
	local ray = cam:ViewportPointToRay(pos.X, pos.Y)
	-- В режиме размещения штаба/флага клик или касание ставит объект в точку земли (сервер всё перепроверяет)
	if Visuals.placementKind() then
		if math.abs(ray.Direction.Y) > 1e-4 then
			local t = -ray.Origin.Y / ray.Direction.Y
			if t > 0 then
				local gp = ray.Origin + ray.Direction * t
				Visuals.updatePlacement(gp.X, gp.Z)
				local ok, err = Visuals.confirmPlacement()
				if not ok and err then
					App.emit("notify", { text = err, kind = "warn" })
				end
			end
		end
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = CharacterHider.getCharacters()
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 2000, params)
	local key, bt = nil, nil
	if hit then
		key, bt = Visuals.pick(hit.Instance)
	end
	if not key then
		Hud.select(nil)
		return
	end
	local kind, idText = key:match("^(%a+):([%w_]+)$")
	if not kind then
		Hud.select(nil)
		return
	end
	local id = tonumber(idText) or idText
	if bt then
		Hud.select({ kind = "bld", t = bt, uid = id })
	elseif kind == "city" then
		Hud.select({ kind = "city", uid = id })
	else
		Hud.select({ kind = kind, id = id })
	end
end

local function myMarches()
	local out = {}
	local me, w = App.me, App.world
	if me and w then
		for _, m in ipairs(w.marches) do
			if m.uid == me.uid then
				table.insert(out, m)
			end
		end
	end
	return out
end

local function onKey(code)
	if code == Enum.KeyCode.B then
		Hud.open("build")
	elseif code == Enum.KeyCode.M then
		Hud.open("march")
	elseif code == Enum.KeyCode.H then
		Hud.open("heroes")
	elseif code == Enum.KeyCode.T then
		Hud.open("tasks")
	elseif code == Enum.KeyCode.L then
		Hud.open("ally")
	elseif code == Enum.KeyCode.R then
		Hud.open("rank")
	elseif code == Enum.KeyCode.O then
		Hud.open("shop")
	elseif code == Enum.KeyCode.K then
		Hud.open("map")
	elseif code == Enum.KeyCode.F1 then
		Hud.open("help")
	elseif code == Enum.KeyCode.Escape then
		if Visuals.placementKind() then
			Visuals.cancelPlacement()
		elseif Kit.anyOpen() then
			Kit.closeAll()
		else
			Hud.select(nil)
		end
	elseif code == Enum.KeyCode.Space or code == Enum.KeyCode.F then
		focusOwnCity()
	elseif code == Enum.KeyCode.X then
		if App.sel and App.sel.kind == "march" then
			App.cmd("recall", App.sel.id)
		end
	elseif code == Enum.KeyCode.Tab then
		local list = myMarches()
		if #list > 0 then
			local idx = 0
			for i, m in ipairs(list) do
				if App.sel and App.sel.kind == "march" and App.sel.id == m.id then
					idx = i
				end
			end
			local nxt = list[idx % #list + 1]
			Hud.select({ kind = "march", id = nxt.id })
		end
	elseif code == Enum.KeyCode.Minus then
		Camera.zoom(1.15)
	elseif code == Enum.KeyCode.Equals then
		Camera.zoom(0.87)
	else
		local digit = ({ [Enum.KeyCode.One] = 1, [Enum.KeyCode.Two] = 2, [Enum.KeyCode.Three] = 3, [Enum.KeyCode.Four] = 4, [Enum.KeyCode.Five] = 5 })[code]
		if digit then
			local m = myMarches()[digit]
			if m then
				Hud.select({ kind = "march", id = m.id })
			end
		end
	end
end

---------------------------------------------------------------- ввод: указатели и жесты

local ptrs = {} -- ключ: "mouse" или InputObject касания -> { x, y, moved, ui }
local rotating = false
local pinchPrev = nil

local function pointerDown(key, pos, onUi)
	ptrs[key] = { x = pos.X, y = pos.Y, moved = false, ui = onUi }
end

local function movePointer(key, delta, pos)
	local p = ptrs[key]
	if not p then
		return
	end
	p.x, p.y = pos.X, pos.Y
	if delta.Magnitude > 6 then
		p.moved = true
	end
	if p.moved and not p.ui then
		Camera.pan(-delta.X, -delta.Y)
	end
	if Visuals.placementKind() then
		local cam = workspace.CurrentCamera
		if cam then
			local ray = cam:ViewportPointToRay(pos.X, pos.Y)
			if math.abs(ray.Direction.Y) > 1e-4 then
				local t = -ray.Origin.Y / ray.Direction.Y
				if t > 0 then
					local gp = ray.Origin + ray.Direction * t
					Visuals.updatePlacement(gp.X, gp.Z)
				end
			end
		end
	end
end

local function pointerUp(key)
	local p = ptrs[key]
	ptrs[key] = nil
	if p and not p.moved and not p.ui then
		pick(Vector2.new(p.x, p.y))
	end
end

local function touchesList()
	local list = {}
	for k, v in pairs(ptrs) do
		if k ~= "mouse" then
			table.insert(list, v)
		end
	end
	return list
end

UIS.InputBegan:Connect(function(input, gp)
	local ut = input.UserInputType
	if ut == Enum.UserInputType.MouseButton1 then
		pointerDown("mouse", input.Position, gp)
	elseif ut == Enum.UserInputType.MouseButton2 then
		rotating = true
	elseif ut == Enum.UserInputType.Touch then
		pointerDown(input, input.Position, gp)
	elseif ut == Enum.UserInputType.Keyboard and not gp then
		onKey(input.KeyCode)
	end
end)

UIS.InputEnded:Connect(function(input)
	local ut = input.UserInputType
	if ut == Enum.UserInputType.MouseButton1 then
		pointerUp("mouse")
	elseif ut == Enum.UserInputType.MouseButton2 then
		rotating = false
	elseif ut == Enum.UserInputType.Touch then
		pointerUp(input)
		pinchPrev = nil
	end
end)

UIS.InputChanged:Connect(function(input)
	local ut = input.UserInputType
	if ut == Enum.UserInputType.MouseWheel then
		Camera.zoom(input.Position.Z > 0 and 0.88 or 1.13)
	elseif ut == Enum.UserInputType.MouseMovement then
		if rotating then
			Camera.rotate(-input.Delta.X * 0.006)
		end
		movePointer("mouse", input.Delta, input.Position)
	elseif ut == Enum.UserInputType.Touch then
		movePointer(input, input.Delta, input.Position)
		local list = touchesList()
		if #list >= 2 then
			local a, b = list[1], list[2]
			local d = math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
			local ang = math.atan2(b.y - a.y, b.x - a.x)
			if pinchPrev and d > 10 then
				Camera.zoom(pinchPrev.d / d)
				local da = ang - pinchPrev.a
				if da > math.pi then
					da = da - 2 * math.pi
				elseif da < -math.pi then
					da = da + 2 * math.pi
				end
				Camera.rotate(-da)
			end
			pinchPrev = { d = d, a = ang }
			for _, p in ipairs(list) do
				p.moved = true
			end
		end
	end
end)

---------------------------------------------------------------- кадр

RunService:BindToRenderStep("BlockdomsCamera", Enum.RenderPriority.Camera.Value + 1, function(dt)
	local typing = UIS:GetFocusedTextBox() ~= nil
	if not typing then
		local px, py = 0, 0
		if UIS:IsKeyDown(Enum.KeyCode.W) or UIS:IsKeyDown(Enum.KeyCode.Up) then
			py = py + 1
		end
		if UIS:IsKeyDown(Enum.KeyCode.S) or UIS:IsKeyDown(Enum.KeyCode.Down) then
			py = py - 1
		end
		if UIS:IsKeyDown(Enum.KeyCode.D) or UIS:IsKeyDown(Enum.KeyCode.Right) then
			px = px + 1
		end
		if UIS:IsKeyDown(Enum.KeyCode.A) or UIS:IsKeyDown(Enum.KeyCode.Left) then
			px = px - 1
		end
		if px ~= 0 or py ~= 0 then
			Camera.pan(px * dt * 120, py * dt * 120)
		end
		if UIS:IsKeyDown(Enum.KeyCode.Q) then
			Camera.rotate(dt * 1.5)
		end
		if UIS:IsKeyDown(Enum.KeyCode.E) then
			Camera.rotate(-dt * 1.5)
		end
	end
	Camera.step(dt)
	Visuals.step(dt)
end)

-- музыка и качество графики
Sfx.music(App.settings.music ~= false)
local function applyQuality()
	local q = App.settings.quality or "high"
	local presets = Config.QualityPresets or {}
	local pr = presets[q] or {}
	pcall(function()
		game:GetService("Lighting").GlobalShadows = pr.shadows ~= false
	end)
	pcall(function()
		workspace.StreamingMinRadius = pr.streamMin or (q == "low" and 512 or 1024)
		workspace.StreamingTargetRadius = pr.streamTarget or (q == "low" and 1024 or 2048)
	end)
end
applyQuality()
App.on("quality", applyQuality)

print("[BOOT] Client ready")
print("[Blockdoms] Клиент готов")
