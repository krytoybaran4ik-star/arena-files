--[[
	Blockdoms — точка входа сервера (ServerScriptService/Server/Main).
	Порядок запуска: удалённые события → карта → мир → симуляция → команды → донаты → игроки → циклы.
]]
local bootStart = os.clock()
local function bootLog(msg)
	print(string.format("%s [%.3fs]", msg, os.clock() - bootStart))
end

local function bootError(stage, err)
	warn(string.format("[BOOT] ERROR at %s [%.3fs]: %s", stage, os.clock() - bootStart, tostring(err)))
end

bootLog("[BOOT] Server Main started")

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
bootLog("[BOOT] Modules loaded")

-- Безопасная стартовая площадка создаётся ДО генерации карты и инициализации сервисов,
-- чтобы игрок никогда не оказывался над пустотой при раннем входе или сбое генерации.
local okLobby, lobbyErr = xpcall(World.ensureLobby, debug.traceback)
if not okLobby then
	bootError("ensureLobby", lobbyErr)
end

-- Удалённые события: клиент ждёт их в ReplicatedStorage/Remotes
local folder = RS:FindFirstChild("Remotes")
if not folder then
	folder = Instance.new("Folder")
	folder.Name = "Remotes"
	folder.Parent = RS
end
local R = {}
for _, name in ipairs(Config.Remotes) do
	local ev = folder:FindFirstChild(name)
	if not ev then
		ev = Instance.new("RemoteEvent")
		ev.Name = name
		ev.Parent = folder
	end
	R[name] = ev
end
bootLog("[BOOT] Remotes created")

local seed = (os.time() % 1000000) + math.random(1, 999999)
local tMap = os.clock()
local okMap, mapOrErr = xpcall(function()
	return MapData.generate(seed, Config.MapSize, Config.Tile, Config.MaxPlayers)
end, debug.traceback)
if not okMap or not mapOrErr then
	bootError("MapData.generate", mapOrErr)
	error("[BOOT] Map generation failed: " .. tostring(mapOrErr))
end
local map = mapOrErr
bootLog(string.format("[BOOT] Map generated (dt=%.3fs)", os.clock() - tMap))

local okSess, sessErr = xpcall(function()
	Session.init(map, R)
	Session.vipCheck = Monetization.checkVip
end, debug.traceback)
if not okSess then
	bootError("Session.init", sessErr)
	error("[BOOT] Session initialization failed: " .. tostring(sessErr))
end
bootLog("[BOOT] Session initialized")

local tWorld = os.clock()
local okWorld, worldErr = World.setup(map)
if not okWorld then
	bootError("World.setup", worldErr)
end
bootLog(string.format("[BOOT] World.setup returned (ok=%s, dt=%.3fs)", tostring(okWorld), os.clock() - tWorld))

local tMatch = os.clock()
local okMatch, matchErr = xpcall(function()
	Match.init(map, Random.new(seed))
end, debug.traceback)
if not okMatch then
	bootError("Match.init", matchErr)
	error("[BOOT] Match initialization failed: " .. tostring(matchErr))
end
bootLog(string.format("[BOOT] Match initialized (dt=%.3fs)", os.clock() - tMatch))

local okCmd, cmdErr = xpcall(function()
	Commands.init(R)
end, debug.traceback)
if not okCmd then
	bootError("Commands.init", cmdErr)
end

local okMon, monErr = xpcall(function()
	Monetization.init(function(uid, text, kind)
		Session.notify(uid, text, kind)
	end)
end, debug.traceback)
if not okMon then
	bootError("Monetization.init", monErr)
end

Session.ready = true

local function sendInitialSnapshot(player)
	local okW, world = xpcall(Snapshot.world, debug.traceback)
	if okW then
		R.World:FireClient(player, world)
	else
		warn("[Blockdoms] ошибка Snapshot.world (вход): " .. tostring(world))
	end
	local p = Session.get(player.UserId)
	if p then
		local okM, me = xpcall(function()
			return Snapshot.me(p)
		end, debug.traceback)
		if okM then
			R.Me:FireClient(player, me)
		else
			warn("[Blockdoms] ошибка Snapshot.me (вход): " .. tostring(me))
		end
	end
end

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
		sendInitialSnapshot(player)
	end)
end

Players.PlayerAdded:Connect(enter)
for _, player in ipairs(Players:GetPlayers()) do
	enter(player)
end
Players.PlayerRemoving:Connect(function(player)
	-- Выход из игры НЕ удаляет из альянса: членство снимается только по «Покинуть» или исключению лидером.
	-- Каждый этап защищён xpcall, чтобы сбой одного этапа гарантированно НЕ пропускал следующие.
	local uid = player and player.UserId
	local stages = {
		{ "Match.onLeave", function() Match.onLeave(uid) end },
		{ "Commands.onLeave", function() Commands.onLeave(uid) end },
		{ "Session.leave", function() Session.leave(player) end },
		{ "Social.offline", function() Social.offline(uid) end },
	}
	for _, st in ipairs(stages) do
		local ok, err = xpcall(st[2], debug.traceback)
		if not ok then
			warn(string.format("[Blockdoms] PlayerRemoving этап %s (uid=%s) завершился ошибкой: %s", st[1], tostring(uid), tostring(err)))
		end
	end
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
		local okW, world = xpcall(Snapshot.world, debug.traceback)
		if okW then
			R.World:FireAllClients(world)
		else
			warn("[Blockdoms] ошибка Snapshot.world: " .. tostring(world))
		end
		for _, p in ipairs(Session.online()) do
			local pl = Session.playerOf(p.uid)
			if pl then
				local okM, me = xpcall(function()
					return Snapshot.me(p)
				end, debug.traceback)
				if okM then
					R.Me:FireClient(pl, me)
				else
					warn("[Blockdoms] ошибка Snapshot.me: " .. tostring(me))
				end
			end
		end
	end
end)

-- Движение походов: 5 раз в секунду
task.spawn(function()
	while true do
		task.wait(Config.MoveRate)
		local ok, moves = xpcall(Snapshot.moves, debug.traceback)
		if ok and #moves > 0 then
			R.Moves:FireAllClients(moves)
		elseif not ok then
			warn("[Blockdoms] ошибка Snapshot.moves: " .. tostring(moves))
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

-- Инициализация межсерверной дипломатии (MessagingService) НЕ должна блокировать запуск мира:
-- SubscribeAsync может надолго приостанавливаться или быть недоступен в Roblox Studio.
bootLog("[BOOT] Social initialization scheduled")
task.spawn(function()
	bootLog("[BOOT] Social.init started")
	local okCall, initOk, initErr = xpcall(Social.init, debug.traceback)
	if not okCall then
		warn(string.format("[BOOT] WARNING: Social.init failed: %s [%.3fs]", tostring(initOk), os.clock() - bootStart))
	elseif initOk == false then
		warn(string.format("[BOOT] WARNING: Social.init failed: %s [%.3fs]", tostring(initErr or "MessagingService unavailable"), os.clock() - bootStart))
	else
		bootLog("[BOOT] Social.init completed")
	end
end)

bootLog("[BOOT] Server ready")
print("[Blockdoms] Сервер запущен. Карта " .. Config.MapSize .. "×" .. Config.MapSize .. ", игроков до " .. Config.MaxPlayers)
