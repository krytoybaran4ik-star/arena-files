--[[
	Blockdoms — звуки (StarterPlayerScripts/Client/Sfx).
	Звуки берутся из Config.Sounds. Чтобы не забивать слух, каждый звук имеет паузу (gap),
	а высота тона немного меняется от раза к раза — бой звучит живее, а не однообразно.
	Звук можно выключить в настройках (App.settings.sound).
]]
local Debris = game:GetService("Debris")
local SoundService = game:GetService("SoundService")
local RS = game:GetService("ReplicatedStorage")
local Config = require(RS:WaitForChild("Shared"):WaitForChild("Config"))
local App = require(script.Parent:WaitForChild("App"))

local Sfx = {}
local folder = Instance.new("Folder")
folder.Name = "BlockdomsSfx"
folder.Parent = SoundService
local lastAt = {}
local MAX_ACTIVE = 24
local active = 0

-- Воспроизводит звук по имени из Config.Sounds. vol — множитель громкости (0..1.5).
function Sfx.play(name, vol)
	if App.settings.sound == false then
		return
	end
	local def = Config.Sounds[name]
	if not def or active >= MAX_ACTIVE then
		return
	end
	local now = os.clock()
	if lastAt[name] and now - lastAt[name] < def.gap then
		return
	end
	lastAt[name] = now
	local s = Instance.new("Sound")
	s.SoundId = def.id
	s.Volume = def.vol * (vol or 1)
	s.PlaybackSpeed = def.pitch * (1 + (math.random() - 0.5) * 0.12)
	s.Parent = folder
	active = active + 1
	local released = false
	local function release()
		if released then
			return
		end
		released = true
		active = math.max(0, active - 1)
	end
	s.Ended:Connect(release)
	if s.Destroying then
		s.Destroying:Connect(release)
	end
	s:Play()
	Debris:AddItem(s, 6)
end

local music = nil

-- Фоновая музыка: один зацикленный источник, включается и выключается в настройках
function Sfx.music(on)
	if on == nil then
		on = App.settings.music ~= false
	end
	if on and not music then
		local def = Config.Music
		if not def then
			return
		end
		music = Instance.new("Sound")
		music.SoundId = def.id
		music.Volume = def.vol
		music.Looped = true
		music.Parent = folder
		music:Play()
	elseif not on and music then
		music:Destroy()
		music = nil
	end
end

-- Звук по типу уведомления сервера
function Sfx.forKind(kind)
	if kind == "good" then
		Sfx.play("done", 0.8)
	elseif kind == "warn" then
		Sfx.play("warn", 0.8)
	elseif kind == "info" then
		Sfx.play("click", 0.6)
	end
end

return Sfx
