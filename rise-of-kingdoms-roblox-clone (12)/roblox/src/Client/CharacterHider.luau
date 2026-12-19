--[[
	Blockdoms — скрытие Roblox-персонажей на клиенте (StarterPlayerScripts/Client/CharacterHider).
	В RTS-режиме стандартные аватары всех игроков не должны быть видны на карте.
	Скрываем локально через LocalTransparencyModifier и свойства отображения:
	• не удаляем персонажей и не отключаем их создание;
	• не мешаем Session.join, размещению у города, камере и интерфейсу;
	• обрабатываем уже существующих игроков, PlayerAdded, CharacterAdded, CharacterAppearanceLoaded,
	  Reset/повторное появление и новые детали/аксессуары/инструменты/эффекты через DescendantAdded.
]]
local CharacterHider = {}

local trackedPlayers = {} -- player -> { conns = {}, charConns = {}, char = Model?, seen = {} }
local activeChars = {} -- player -> Model
local serviceConns = {}
local started = false

local EFFECT_ENABLED_CLASSES = {
	"ParticleEmitter",
	"Beam",
	"Trail",
	"Fire",
	"Smoke",
	"Sparkles",
	"Highlight",
	"PointLight",
	"SpotLight",
	"SurfaceLight",
	"BillboardGui",
	"SurfaceGui",
}

local VISIBLE_CLASSES = {
	"SelectionBox",
	"SelectionSphere",
	"ForceField",
}

local CONTAINER_CLASSES = {
	"Accessory",
	"Hat",
	"Tool",
	"Model",
	"Folder",
}

local function isAny(inst, classList)
	for _, cls in ipairs(classList) do
		if inst:IsA(cls) then
			return true
		end
	end
	return false
end

local function disconnectList(list)
	if not list then
		return
	end
	for i = #list, 1, -1 do
		local conn = list[i]
		list[i] = nil
		if conn and conn.Disconnect then
			pcall(function()
				conn:Disconnect()
			end)
		end
	end
end

local function watchProp(inst, propName, targetValue, conns)
	local ok, sig = pcall(function()
		return inst:GetPropertyChangedSignal(propName)
	end)
	if ok and sig and sig.Connect then
		local conn = sig:Connect(function()
			pcall(function()
				if inst[propName] ~= targetValue then
					inst[propName] = targetValue
				end
			end)
		end)
		if conns then
			table.insert(conns, conn)
		end
	end
end

local function setAndGuard(inst, propName, value, conns)
	pcall(function()
		inst[propName] = value
	end)
	watchProp(inst, propName, value, conns)
end

local function hideHumanoid(hum, conns)
	local noneDist = Enum.HumanoidDisplayDistanceType and Enum.HumanoidDisplayDistanceType.None
	local alwaysOff = Enum.HumanoidHealthDisplayType and Enum.HumanoidHealthDisplayType.AlwaysOff
	if noneDist ~= nil then
		setAndGuard(hum, "DisplayDistanceType", noneDist, conns)
	end
	if alwaysOff ~= nil then
		setAndGuard(hum, "HealthDisplayType", alwaysOff, conns)
	end
	setAndGuard(hum, "NameDisplayDistance", 0, conns)
	setAndGuard(hum, "HealthDisplayDistance", 0, conns)
end

local function hideObject(inst, conns, seen)
	if not inst then
		return
	end
	if seen then
		if seen[inst] then
			return
		end
		seen[inst] = true
	end

	-- Части тела R6/R15, MeshPart, аксессуары, волосы, ручки инструментов и т.п.
	if inst:IsA("BasePart") then
		setAndGuard(inst, "LocalTransparencyModifier", 1, conns)
		setAndGuard(inst, "CastShadow", false, conns)
		setAndGuard(inst, "CanQuery", false, conns)
	elseif inst:IsA("Decal") or inst:IsA("Texture") then
		-- Лицо (face Decal) и накладные текстуры не скрываются через LocalTransparencyModifier
		setAndGuard(inst, "Transparency", 1, conns)
	elseif inst:IsA("Humanoid") then
		hideHumanoid(inst, conns)
	elseif isAny(inst, EFFECT_ENABLED_CLASSES) then
		setAndGuard(inst, "Enabled", false, conns)
	elseif isAny(inst, VISIBLE_CLASSES) then
		setAndGuard(inst, "Visible", false, conns)
	end

	-- Если инструмент/аксессуар/контейнер добавлен с уже готовыми потомками, прячем и их
	if isAny(inst, CONTAINER_CLASSES) and inst.GetDescendants then
		for _, child in ipairs(inst:GetDescendants()) do
			hideObject(child, conns, seen)
		end
	end
end

local function clearCharacter(state, player)
	disconnectList(state.charConns)
	state.charConns = {}
	state.char = nil
	state.seen = setmetatable({}, { __mode = "k" })
	activeChars[player] = nil
end

function CharacterHider.hideCharacter(char, player)
	if not char then
		return
	end
	local state = player and trackedPlayers[player]
	local conns, seen
	if state then
		if state.char ~= char then
			clearCharacter(state, player)
			state.char = char
			activeChars[player] = char
			if char.DescendantAdded and char.DescendantAdded.Connect then
				local conn = char.DescendantAdded:Connect(function(desc)
					hideObject(desc, state.charConns, state.seen)
				end)
				table.insert(state.charConns, conn)
			end
		end
		conns = state.charConns
		seen = state.seen
	else
		conns = {}
		seen = setmetatable({}, { __mode = "k" })
		if char.DescendantAdded and char.DescendantAdded.Connect then
			table.insert(conns, char.DescendantAdded:Connect(function(desc)
				hideObject(desc, conns, seen)
			end))
		end
	end

	if char.GetDescendants then
		for _, d in ipairs(char:GetDescendants()) do
			hideObject(d, conns, seen)
		end
	end
end

local function trackPlayer(player)
	if not player or trackedPlayers[player] then
		return
	end
	local state = {
		conns = {},
		charConns = {},
		char = nil,
		seen = setmetatable({}, { __mode = "k" }),
	}
	trackedPlayers[player] = state

	if player.CharacterAdded and player.CharacterAdded.Connect then
		table.insert(state.conns, player.CharacterAdded:Connect(function(char)
			CharacterHider.hideCharacter(char, player)
		end))
	end
	if player.CharacterAppearanceLoaded and player.CharacterAppearanceLoaded.Connect then
		table.insert(state.conns, player.CharacterAppearanceLoaded:Connect(function(char)
			CharacterHider.hideCharacter(char, player)
		end))
	end
	if player.CharacterRemoving and player.CharacterRemoving.Connect then
		table.insert(state.conns, player.CharacterRemoving:Connect(function(char)
			if state.char == char then
				clearCharacter(state, player)
			end
		end))
	end
	if player.Character then
		CharacterHider.hideCharacter(player.Character, player)
	end
end

local function untrackPlayer(player)
	local state = trackedPlayers[player]
	if not state then
		return
	end
	clearCharacter(state, player)
	disconnectList(state.conns)
	trackedPlayers[player] = nil
end

function CharacterHider.getCharacters()
	local out = {}
	for _, char in pairs(activeChars) do
		if char and char.Parent then
			table.insert(out, char)
		end
	end
	return out
end

function CharacterHider.init(playersService)
	if started then
		return
	end
	started = true
	local players = playersService or game:GetService("Players")
	if players.PlayerAdded and players.PlayerAdded.Connect then
		table.insert(serviceConns, players.PlayerAdded:Connect(trackPlayer))
	end
	if players.PlayerRemoving and players.PlayerRemoving.Connect then
		table.insert(serviceConns, players.PlayerRemoving:Connect(untrackPlayer))
	end
	if players.GetPlayers then
		for _, player in ipairs(players:GetPlayers()) do
			trackPlayer(player)
		end
	end
end

function CharacterHider.destroy()
	disconnectList(serviceConns)
	serviceConns = {}
	for player in pairs(trackedPlayers) do
		untrackPlayer(player)
	end
	activeChars = {}
	started = false
end

return CharacterHider
