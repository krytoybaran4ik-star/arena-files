--[[
	Blockdoms — общее состояние клиента (StarterPlayerScripts/Client/App).
	Здесь живут последние данные сервера, выбор на карте и настройки. Модули обмениваются событиями через App.on / App.emit.
]]
local App = {
	me = nil, -- личные данные (сервер, раз в секунду)
	world = nil, -- общий мир (сервер, раз в секунду)
	sel = nil, -- выбранный объект: { kind, id, t }
	draft = nil, -- черновик похода
	settings = { labels = true, fx = true, quality = "high", sound = true, music = true },
	remotes = nil,
}

local listeners = {}

function App.on(name, fn)
	listeners[name] = listeners[name] or {}
	table.insert(listeners[name], fn)
end

function App.emit(name, ...)
	for _, fn in ipairs(listeners[name] or {}) do
		local ok, err = pcall(fn, ...)
		if not ok then
			warn("[Blockdoms UI] " .. tostring(err))
		end
	end
end

-- Отправка команды серверу. Сервер сам проверяет каждое действие.
function App.cmd(action, ...)
	if App.remotes then
		App.remotes.Cmd:FireServer(action, ...)
	end
end

return App
