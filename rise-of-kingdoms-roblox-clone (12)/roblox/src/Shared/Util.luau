-- Blockdoms — вспомогательные функции (чистые, без сервисов Roblox).
local Util = {}

function Util.copy(t)
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for k, v in pairs(t) do
		out[k] = Util.copy(v)
	end
	return out
end

-- Дописывает в dst поля из def, которых там нет (рекурсивно). Существующие значения не меняются.
function Util.defaults(dst, def)
	for k, v in pairs(def) do
		if dst[k] == nil then
			dst[k] = Util.copy(v)
		elseif type(v) == "table" and type(dst[k]) == "table" and v[1] == nil then
			Util.defaults(dst[k], v)
		end
	end
	return dst
end

function Util.clamp(v, a, b)
	if v < a then
		return a
	end
	if v > b then
		return b
	end
	return v
end

-- 1234 -> "1234", 15000 -> "15K", 2300000 -> "2.3M"
function Util.fmt(n)
	n = math.floor(n or 0)
	if n >= 1000000 then
		return string.format("%.1fM", n / 1000000)
	end
	if n >= 10000 then
		return string.format("%dK", math.floor(n / 1000))
	end
	return tostring(n)
end

-- 75 -> "1:15"
function Util.time(sec)
	sec = math.max(0, math.ceil(sec or 0))
	local m = math.floor(sec / 60)
	return string.format("%d:%02d", m, sec - m * 60)
end

-- Номер игрового дня (UTC). Используется для ежедневных заданий и входа.
function Util.dayNum()
	return math.floor(os.time() / 86400)
end

function Util.sum(t)
	local n = 0
	for _, v in pairs(t) do
		n = n + v
	end
	return n
end

return Util
