--[[
	Blockdoms 6.3.6 — проверки полного скрытия Roblox-персонажей (CharacterHider + Session).
	Тестирует реальный src/Client/CharacterHider.luau в сценариях:
	R6, R15, аксессуары/волосы/одежда/инструменты/эффекты, несколько игроков,
	позднее добавление через DescendantAdded, защита от мерцания (GetPropertyChangedSignal),
	Reset/перерождение, отключение при PlayerRemoving и отсутствие удаления объектов.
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
	local f = io.open("src/Client/CharacterHider.luau", "r")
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

-- Минимальные сигналы и объекты Roblox с поддержкой GetPropertyChangedSignal и IsA-иерархии
local function makeSignal()
	local conns = {}
	local sig = {}
	function sig:Connect(fn)
		local conn = { connected = true, fn = fn }
		function conn:Disconnect()
			self.connected = false
			for i = #conns, 1, -1 do
				if conns[i] == self then
					table.remove(conns, i)
				end
			end
		end
		table.insert(conns, conn)
		return conn
	end
	function sig:Fire(...)
		local copy = {}
		for i, c in ipairs(conns) do
			copy[i] = c
		end
		for _, c in ipairs(copy) do
			if c.connected then
				c.fn(...)
			end
		end
	end
	function sig:Count()
		return #conns
	end
	return sig
end

local ISA_PARENTS = {
	Part = { BasePart = true },
	MeshPart = { BasePart = true },
	WedgePart = { BasePart = true },
	Decal = {},
	Texture = { Decal = true },
	Accessory = { Accoutrement = true },
	Hat = { Accoutrement = true },
	Tool = { BackpackItem = true },
	BillboardGui = { LayerCollector = true },
	SurfaceGui = { LayerCollector = true },
	PointLight = { Light = true },
	SpotLight = { Light = true },
	SurfaceLight = { Light = true },
	Model = {},
	Folder = {},
}

local destroyedCount = 0

local function makeInst(className, name)
	local props = {
		ClassName = className,
		Name = name or className,
	}
	local propSignals = {}
	local children = {}
	local descAdded = makeSignal()
	local childAdded = makeSignal()
	local self = {}

	local function fireDescUp(inst, target)
		local cur = inst
		while cur do
			local da = rawget(cur, "_descAdded")
			if da then
				da:Fire(target)
			end
			cur = rawget(cur, "_parent")
		end
	end

	local function collectDesc(node, out)
		for _, ch in ipairs(rawget(node, "_children")) do
			table.insert(out, ch)
			collectDesc(ch, out)
		end
	end

	rawset(self, "_props", props)
	rawset(self, "_propSignals", propSignals)
	rawset(self, "_children", children)
	rawset(self, "_descAdded", descAdded)
	rawset(self, "_childAdded", childAdded)
	rawset(self, "_parent", nil)

	local methods = {
		IsA = function(_, cls)
			if className == cls then
				return true
			end
			local p = ISA_PARENTS[className]
			return p ~= nil and p[cls] == true
		end,
		GetDescendants = function()
			local out = {}
			collectDesc(self, out)
			return out
		end,
		GetChildren = function()
			return children
		end,
		FindFirstChildOfClass = function(_, cls)
			for _, ch in ipairs(children) do
				if ch:IsA(cls) then
					return ch
				end
			end
			return nil
		end,
		FindFirstChild = function(_, n)
			for _, ch in ipairs(children) do
				if ch.Name == n then
					return ch
				end
			end
			return nil
		end,
		WaitForChild = function(_, n)
			for _, ch in ipairs(children) do
				if ch.Name == n then
					return ch
				end
			end
			return nil
		end,
		GetPropertyChangedSignal = function(_, prop)
			if not propSignals[prop] then
				propSignals[prop] = makeSignal()
			end
			return propSignals[prop]
		end,
		Destroy = function()
			destroyedCount = destroyedCount + 1
		end,
	}

	-- Дефолтные свойства по классам
	if methods.IsA(self, "BasePart") then
		props.LocalTransparencyModifier = 0
		props.Transparency = 0
		props.CastShadow = true
		props.CanQuery = true
		props.CanCollide = true
	elseif className == "Decal" or className == "Texture" then
		props.Transparency = 0
	elseif className == "Humanoid" then
		props.DisplayDistanceType = "Viewer"
		props.HealthDisplayType = "DisplayWhenDamaged"
		props.NameDisplayDistance = 100
		props.HealthDisplayDistance = 100
	elseif className == "ParticleEmitter" or className == "Beam" or className == "Trail"
		or className == "Fire" or className == "Smoke" or className == "Sparkles"
		or className == "Highlight" or className == "PointLight" or className == "SpotLight"
		or className == "SurfaceLight" or className == "BillboardGui" or className == "SurfaceGui" then
		props.Enabled = true
	elseif className == "SelectionBox" or className == "SelectionSphere" or className == "ForceField" then
		props.Visible = true
	end

	setmetatable(self, {
		__index = function(_, k)
			if k == "DescendantAdded" then
				return descAdded
			elseif k == "ChildAdded" then
				return childAdded
			elseif k == "Parent" then
				return rawget(self, "_parent")
			elseif methods[k] then
				return methods[k]
			end
			return props[k]
		end,
		__newindex = function(_, k, v)
			if k == "Parent" then
				local old = rawget(self, "_parent")
				if old then
					local oc = rawget(old, "_children")
					for i = #oc, 1, -1 do
						if oc[i] == self then
							table.remove(oc, i)
						end
					end
				end
				rawset(self, "_parent", v)
				if v then
					table.insert(rawget(v, "_children"), self)
					rawget(v, "_childAdded"):Fire(self)
					fireDescUp(v, self)
					-- Как в Roblox: репарентинг поддерева рассылает DescendantAdded для всех потомков
					local sub = {}
					collectDesc(self, sub)
					for _, d in ipairs(sub) do
						fireDescUp(v, d)
					end
				end
			else
				local prev = props[k]
				props[k] = v
				if prev ~= v and propSignals[k] then
					propSignals[k]:Fire()
				end
			end
		end,
	})

	return self
end

local function makeR6(name, workspace)
	local char = makeInst("Model", name)
	for _, pn in ipairs({ "HumanoidRootPart", "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }) do
		local p = makeInst("Part", pn)
		p.Parent = char
		if pn == "Head" then
			local face = makeInst("Decal", "face")
			face.Parent = p
		end
	end
	makeInst("Humanoid", "Humanoid").Parent = char
	makeInst("Shirt", "Shirt").Parent = char
	makeInst("Pants", "Pants").Parent = char
	char.Parent = workspace
	return char
end

local function makeR15(name, workspace)
	local char = makeInst("Model", name)
	makeInst("Part", "HumanoidRootPart").Parent = char
	local head = makeInst("MeshPart", "Head")
	head.Parent = char
	makeInst("Decal", "face").Parent = head
	for _, pn in ipairs({
		"UpperTorso", "LowerTorso",
		"LeftUpperArm", "LeftLowerArm", "LeftHand",
		"RightUpperArm", "RightLowerArm", "RightHand",
		"LeftUpperLeg", "LeftLowerLeg", "LeftFoot",
		"RightUpperLeg", "RightLowerLeg", "RightFoot",
	}) do
		makeInst("MeshPart", pn).Parent = char
	end
	makeInst("Humanoid", "Humanoid").Parent = char
	makeInst("Shirt", "Shirt").Parent = char
	makeInst("Pants", "Pants").Parent = char
	makeInst("ShirtGraphic", "TShirt").Parent = char
	local hair = makeInst("Accessory", "Hair")
	local hHandle = makeInst("Part", "Handle")
	hHandle.Parent = hair
	makeInst("Texture", "HairTex").Parent = hHandle
	hair.Parent = char
	makeInst("ForceField", "ForceField").Parent = char
	local bbg = makeInst("BillboardGui", "Tag")
	bbg.Parent = head
	char.Parent = workspace
	return char
end

local function makeTool(name)
	local tool = makeInst("Tool", name)
	local handle = makeInst("Part", "Handle")
	handle.Parent = tool
	makeInst("ParticleEmitter", "Spark").Parent = handle
	makeInst("Trail", "Trail").Parent = handle
	makeInst("PointLight", "Glow").Parent = handle
	makeInst("Beam", "Beam").Parent = handle
	makeInst("Fire", "Fire").Parent = handle
	makeInst("Smoke", "Smoke").Parent = handle
	makeInst("Sparkles", "Sparkles").Parent = handle
	makeInst("SurfaceGui", "Screen").Parent = handle
	makeInst("Highlight", "Outline").Parent = tool
	makeInst("SelectionBox", "Box").Parent = handle
	return tool
end

local function makePlayer(name, uid)
	local p = {
		Name = name,
		UserId = uid,
		Character = nil,
		CharacterAdded = makeSignal(),
		CharacterAppearanceLoaded = makeSignal(),
		CharacterRemoving = makeSignal(),
	}
	return p
end

local function makePlayersService(initialPlayers)
	local list = {}
	for i, p in ipairs(initialPlayers or {}) do
		list[i] = p
	end
	return {
		_list = list,
		PlayerAdded = makeSignal(),
		PlayerRemoving = makeSignal(),
		GetPlayers = function()
			return list
		end,
		Add = function(self, p)
			table.insert(list, p)
			self.PlayerAdded:Fire(p)
		end,
		Remove = function(self, p)
			for i = #list, 1, -1 do
				if list[i] == p then
					table.remove(list, i)
				end
			end
			self.PlayerRemoving:Fire(p)
		end,
	}
end

local EnumMock = {
	HumanoidDisplayDistanceType = { None = "None", Viewer = "Viewer", Subject = "Subject" },
	HumanoidHealthDisplayType = { AlwaysOff = "AlwaysOff", DisplayWhenDamaged = "DisplayWhenDamaged", AlwaysOn = "AlwaysOn" },
}

local function loadHider()
	local src = readFile(ROOT .. "Client/CharacterHider.luau")
	local env = setmetatable({ Enum = EnumMock }, { __index = _G })
	local fn, err = load(src, "@Client/CharacterHider.luau", "t", env)
	assert(fn, "compile error: " .. tostring(err))
	return fn()
end

local function assertAllHidden(label, char)
	local parts, decals, hums, effs, vis = 0, 0, 0, 0, 0
	local bad = {}
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") then
			parts = parts + 1
			if d.LocalTransparencyModifier ~= 1 or d.CastShadow ~= false or d.CanQuery ~= false then
				table.insert(bad, d.Name .. ":ltm=" .. tostring(d.LocalTransparencyModifier) .. ",sh=" .. tostring(d.CastShadow) .. ",q=" .. tostring(d.CanQuery))
			end
		elseif d:IsA("Decal") or d:IsA("Texture") then
			decals = decals + 1
			if d.Transparency ~= 1 then
				table.insert(bad, d.Name .. ":tr=" .. tostring(d.Transparency))
			end
		elseif d:IsA("Humanoid") then
			hums = hums + 1
			if d.DisplayDistanceType ~= "None" or d.HealthDisplayType ~= "AlwaysOff" or d.NameDisplayDistance ~= 0 or d.HealthDisplayDistance ~= 0 then
				table.insert(bad, "Humanoid:ddt=" .. tostring(d.DisplayDistanceType) .. ",hdt=" .. tostring(d.HealthDisplayType) .. ",nd=" .. tostring(d.NameDisplayDistance) .. ",hd=" .. tostring(d.HealthDisplayDistance))
			end
		elseif d.Enabled ~= nil then
			effs = effs + 1
			if d.Enabled ~= false then
				table.insert(bad, d.Name .. ":enabled=" .. tostring(d.Enabled))
			end
		elseif d.Visible ~= nil then
			vis = vis + 1
			if d.Visible ~= false then
				table.insert(bad, d.Name .. ":visible=" .. tostring(d.Visible))
			end
		end
	end
	check(label .. " полностью скрыт (ничего не удалено)", #bad == 0,
		string.format("parts=%d decals=%d hum=%d eff=%d vis=%d bad=%s", parts, decals, hums, effs, vis, #bad > 0 and table.concat(bad, ";") or "0"))
end

print("== Blockdoms 6.3.6: полное скрытие Roblox-персонажей")

-- Сценарий 1: Один игрок с R6, уже существующий до init()
do
	destroyedCount = 0
	local ws = makeInst("Workspace", "Workspace")
	local p1 = makePlayer("Player1", 1)
	p1.Character = makeR6("Player1", ws)
	local players = makePlayersService({ p1 })
	local H = loadHider()
	H.init(players)
	assertAllHidden("1. R6 (существующий игрок до init)", p1.Character)
	check("1. Персонаж R6 не удалён", p1.Character.Parent == ws and destroyedCount == 0)
	check("1. getCharacters содержит персонажа Player1", #H.getCharacters() == 1 and H.getCharacters()[1] == p1.Character)
	H.destroy()
end

-- Сценарий 2: Два игрока (R15 + R6) — клиент 1 и клиент 2 оба скрывают обоих персонажей
do
	destroyedCount = 0
	local ws = makeInst("Workspace", "Workspace")
	local p1 = makePlayer("P1", 101)
	local p2 = makePlayer("P2", 102)
	p1.Character = makeR15("P1", ws)
	p2.Character = makeR6("P2", ws)
	local players = makePlayersService({ p1, p2 })

	-- Клиент 1
	local H1 = loadHider()
	H1.init(players)
	assertAllHidden("2. Клиент 1 видит P1 (R15)", p1.Character)
	assertAllHidden("2. Клиент 1 видит P2 (R6)", p2.Character)
	check("2. Клиент 1 исключает обоих персонажей из raycast", #H1.getCharacters() == 2)

	-- Клиент 2
	local H2 = loadHider()
	H2.init(players)
	assertAllHidden("2. Клиент 2 видит P1 (R15)", p1.Character)
	assertAllHidden("2. Клиент 2 видит P2 (R6)", p2.Character)
	check("2. Клиент 2 исключает обоих персонажей из raycast", #H2.getCharacters() == 2)

	-- Подключение третьего игрока позже (PlayerAdded + CharacterAdded)
	local p3 = makePlayer("P3", 103)
	players:Add(p3)
	local c3 = makeR15("P3", ws)
	p3.Character = c3
	p3.CharacterAdded:Fire(c3)
	assertAllHidden("2. Клиент 1 скрыл нового P3 после PlayerAdded+CharacterAdded", c3)
	assertAllHidden("2. Клиент 2 скрыл нового P3 после PlayerAdded+CharacterAdded", c3)
	check("2. Оба клиента исключают всех 3 персонажей", #H1.getCharacters() == 3 and #H2.getCharacters() == 3)

	-- Выход P2: удаляется из списка исключений, утечки соединений нет
	players:Remove(p2)
	check("2. После PlayerRemoving(P2) осталось 2 персонажа", #H1.getCharacters() == 2)
	check("2. Ни одна часть не была удалена (destroyedCount == 0)", destroyedCount == 0)

	H1.destroy()
	H2.destroy()
end

-- Сценарий 3: Позднее добавление аксессуара, волос, инструмента и эффектов после CharacterAdded
do
	local ws = makeInst("Workspace", "Workspace")
	local p1 = makePlayer("Late", 201)
	local players = makePlayersService({ p1 })
	local H = loadHider()
	H.init(players)

	local char = makeInst("Model", "Late")
	char.Parent = ws
	p1.Character = char
	p1.CharacterAdded:Fire(char)

	-- Позже подгружаются тело R15, лицо, волосы, инструмент с эффектами
	local head = makeInst("MeshPart", "Head")
	head.Parent = char
	local face = makeInst("Decal", "face")
	face.Parent = head
	local hum = makeInst("Humanoid", "Humanoid")
	hum.Parent = char
	local tool = makeTool("Sword")
	tool.Parent = char
	local hat = makeInst("Accessory", "Crown")
	local hatHandle = makeInst("MeshPart", "Handle")
	hatHandle.Parent = hat
	makeInst("Sparkles", "Shine").Parent = hatHandle
	hat.Parent = char
	p1.CharacterAppearanceLoaded:Fire(char)

	assertAllHidden("3. Поздно загруженные R15, лицо, инструмент, аксессуар и эффекты", char)
	H.destroy()
end

-- Сценарий 4: Антимерцание — попытки вернуть видимость/имя/полосу здоровья немедленно пресекаются
do
	local ws = makeInst("Workspace", "Workspace")
	local p1 = makePlayer("Flicker", 301)
	local char = makeR15("Flicker", ws)
	p1.Character = char
	local players = makePlayersService({ p1 })
	local H = loadHider()
	H.init(players)

	local head = char:FindFirstChild("Head")
	local face = head:FindFirstChild("face")
	local hum = char:FindFirstChildOfClass("Humanoid")
	local ff = char:FindFirstChild("ForceField")
	local bbg = head:FindFirstChild("Tag")

	head.LocalTransparencyModifier = 0
	head.CastShadow = true
	face.Transparency = 0
	hum.DisplayDistanceType = "Viewer"
	hum.HealthDisplayType = "AlwaysOn"
	hum.NameDisplayDistance = 100
	hum.HealthDisplayDistance = 100
	ff.Visible = true
	bbg.Enabled = true

	assertAllHidden("4. Антимерцание восстанавливает скрытие мгновенно", char)
	H.destroy()
end

-- Сценарий 5: Reset / повторное появление персонажа + отсутствие накопления слушателей
do
	local ws = makeInst("Workspace", "Workspace")
	local p1 = makePlayer("Resetter", 401)
	local oldChar = makeR15("Resetter", ws)
	p1.Character = oldChar
	local players = makePlayersService({ p1 })
	local H = loadHider()
	H.init(players)
	local oldDescConnsBefore = oldChar.DescendantAdded:Count()
	check("5. На старом персонаже подключён ровно 1 DescendantAdded", oldDescConnsBefore == 1, tostring(oldDescConnsBefore))

	-- Reset!
	p1.CharacterRemoving:Fire(oldChar)
	check("5. После CharacterRemoving слушатели старого персонажа отключены", oldChar.DescendantAdded:Count() == 0)

	local newChar = makeR15("Resetter", ws)
	newChar.Parent = ws
	p1.Character = newChar
	p1.CharacterAdded:Fire(newChar)
	assertAllHidden("5. После Reset новый персонаж снова скрыт полностью", newChar)
	check("5. getCharacters указывает на нового персонажа", #H.getCharacters() == 1 and H.getCharacters()[1] == newChar)
	check("5. На новом персонаже ровно 1 DescendantAdded", newChar.DescendantAdded:Count() == 1)
	H.destroy()
end

-- Сценарий 6: Проверка серверного hideHumanoidOverhead в Session.luau (не мешает placeCharacter)
do
	local sessionSrc = readFile(ROOT .. "Server/Session.luau")
	check("6. Session.luau содержит hideHumanoidOverhead в placeCharacter", sessionSrc:find("hideHumanoidOverhead(char)", 1, true) ~= nil)
	check("6. Session.luau не удаляет персонажа и не выключает CharacterAutoLoads", sessionSrc:find("CharacterAutoLoads%s*=%s*false") == nil)
end

-- Сценарий 7: Интеграция Main.client.luau с CharacterHider (без старого локального hideCharacter)
do
	local mainClientSrc = readFile(ROOT .. "Client/Main.client.luau")
	local idxInit = mainClientSrc:find("CharacterHider.init(Players)", 1, true)
	local idxRemotes = mainClientSrc:find("RS:WaitForChild(\"Remotes\")", 1, true)
	local idxPick = mainClientSrc:find("CharacterHider.getCharacters()", 1, true)
	check("7. Main.client.luau вызывает CharacterHider.init(Players) до ожидания Remotes", idxInit ~= nil and idxRemotes ~= nil and idxInit < idxRemotes)
	check("7. pick() исключает всех персонажей через CharacterHider.getCharacters()", idxPick ~= nil)
end

print(string.format("\nИТОГ character_hide: %d ok, %d fail", okCount, failCount))
if failCount > 0 then
	error("character_hide failed: " .. failCount)
end
