--[[
	Blockdoms — точка входа сервера (ServerScriptService/Server/Main).
	Порядок запуска: удалённые события → карта → мир → симуляция → команды → донаты → игроки → циклы.
]]
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local MapData = require(Shared:WaitForChild("MapData"))

local Modules = script.Parent
local World = require(Modules:WaitForChild("World"))
local Session = require(Modules:WaitForChild("Session"))
local Match = require(Modules:WaitForChild("Match"))
local Snapshot = require(Modules:WaitForChild("Snapshot"))
local Commands = require(Modules:WaitForChild("Commands"))
local Monetization = require(Modules:WaitForChild("Monetization"))
local Social = require(Modules:WaitForChild("Social"))

-- Удалённые события: клиент ждёт их в ReplicatedStorage/Remotes
local folder = Instance.new("Folder")
folder.Name = "Remotes"
folder.Parent = RS
local R = {}
for _, name in ipairs(Config.Remotes) do
	local ev = Instance.new("RemoteEvent")
	ev.Name = name
	ev.Parent = folder
	R[name] = ev
end

local seed = (os.time() % 1000000) + math.random(1, 999999)
local map = MapData.generate(seed, Config.MapSize, Config.Tile, Config.MaxPlayers)
Session.init(map, R)
Session.vipCheck = Monetization.checkVip
Social.init()
World.setup(map)
Match.init(map, Random.new(seed))
Commands.init(R)
Monetization.init(function(uid, text, kind)
	Session.notify(uid, text, kind)
end)
Session.ready = true

local function enter(player)
	task.spawn(function()
		Session.join(player)
		if not Session.get(player.UserId) then
			return
		end
		-- членство подгружается из DataStore (переживает рестарт сервера), затем — отложенные награды
		Social.loadFor(player.UserId)
		local rt = Session.rtOf(player.UserId)
		if rt and not rt.noSave then
			Social.drainCredits(player.UserId, function(c)
				return Session.credit(player.UserId, c)
			end)
		end
	end)
end

Players.PlayerAdded:Connect(enter)
for _, player in ipairs(Players:GetPlayers()) do
	enter(player)
end
Players.PlayerRemoving:Connect(function(player)
	-- Выход из игры НЕ удаляет из альянса: членство снимается только по «Покинуть» или исключению лидером
	Match.onLeave(player.UserId)
	Commands.onLeave(player.UserId)
	Session.leave(player)
	Social.offline(player.UserId)
end)

-- Симуляция мира с фиксированным шагом
task.spawn(function()
	while true do
		local dt = task.wait(Config.TickStep)
		local ok, err = pcall(Match.tick, dt)
		if not ok then
			warn("[Blockdoms] ошибка симуляции: " .. tostring(err))
		end
	end
end)

-- Мир и личные данные: раз в секунду
task.spawn(function()
	while true do
		task.wait(1)
		local okW, world = pcall(Snapshot.world)
		if okW then
			R.World:FireAllClients(world)
		end
		for _, p in ipairs(Session.online()) do
			local pl = Session.playerOf(p.uid)
			if pl then
				local okM, me = pcall(Snapshot.me, p)
				if okM then
					R.Me:FireClient(pl, me)
				end
			end
		end
	end
end)

-- Движение походов: 5 раз в секунду
task.spawn(function()
	while true do
		task.wait(Config.MoveRate)
		local ok, moves = pcall(Snapshot.moves)
		if ok and #moves > 0 then
			R.Moves:FireAllClients(moves)
		end
	end
end)

-- Визуальные эффекты боя: пакетами
task.spawn(function()
	while true do
		task.wait(Config.FxRate)
		local list = Match.drainFx()
		if #list > 0 then
			R.Fx:FireAllClients(list)
		end
	end
end)

-- Автосохранение
task.spawn(function()
	while true do
		task.wait(Config.SaveEvery)
		Session.saveAll(false)
		Session.retryPending()
	end
end)

game:BindToClose(function()
	local deadline = os.clock() + 25
	pcall(Social.flushPending)
	Session.saveAll(true)
	for _ = 1, 6 do
		if os.clock() >= deadline then
			break
		end
		local hasPending = next(Session.pending) ~= nil
			or next(Session.pendingLockRelease) ~= nil
			or next(Social.pendingCredits) ~= nil
			or next(Social.pendingCreditRem) ~= nil
			or #Social.pendingPayouts > 0
			or next(Social.pendingPayoutJournal) ~= nil
		pcall(Social.flushPending)
		if not hasPending then
			break
		end
		Session.retryPending()
		task.wait(0.25)
	end
end)

print("[Blockdoms] Сервер запущен. Карта " .. Config.MapSize .. "×" .. Config.MapSize .. ", игроков до " .. Config.MaxPlayers)
