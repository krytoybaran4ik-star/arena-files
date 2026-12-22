--[[
	Blockdoms — камера стратегии (StarterPlayerScripts/Client/Camera).
	Камера смотрит сверху под углом, двигается по карте, приближается и вращается.
	Все команды сглажены: резкие действия (фокус на цель) плавно доезжают.
]]
local Camera = {}

local cam = workspace.CurrentCamera
local st = {
	focus = Vector3.new(0, 0, 0),
	tfocus = Vector3.new(0, 0, 0),
	yaw = 0.7,
	tyaw = 0.7,
	dist = 205,
	tdist = 205,
	half = 440,
	pitch = math.rad(56),
}

local MIN_DIST, MAX_DIST = 60, 460

function Camera.setBounds(half)
	st.half = half
end

function Camera.focusOn(x, z, dist)
	st.tfocus = Vector3.new(x, 0, z)
	if dist then
		st.tdist = dist
	end
end

function Camera.snap()
	st.focus = st.tfocus
	st.dist = st.tdist
	st.yaw = st.tyaw
end

function Camera.getFocus()
	return st.tfocus
end

-- Сдвиг по экрану: dx — вправо, dz — вперёд (в единицах экрана)
function Camera.pan(dx, dz)
	local k = st.tdist * 0.0028
	local fwd = Vector3.new(-math.sin(st.tyaw), 0, -math.cos(st.tyaw))
	local right = Vector3.new(math.cos(st.tyaw), 0, -math.sin(st.tyaw))
	st.tfocus = st.tfocus + (right * dx + fwd * dz) * k
end

function Camera.rotate(d)
	st.tyaw = st.tyaw + d
end

function Camera.zoom(factor)
	st.tdist = math.clamp(st.tdist * factor, MIN_DIST, MAX_DIST)
end

function Camera.getYaw()
	return st.tyaw
end

-- Точка на земле (y = 0) под экранной позицией; nil, если луч уходит в небо
function Camera.groundAt(screenPos)
	local ray = cam:ViewportPointToRay(screenPos.X, screenPos.Y)
	local dy = ray.Direction.Y
	if math.abs(dy) < 1e-4 then
		return nil
	end
	local t = -ray.Origin.Y / dy
	if t < 0 then
		return nil
	end
	return ray.Origin + ray.Direction * t
end

function Camera.step(dt)
	if not cam then
		cam = workspace.CurrentCamera
		if not cam then
			return
		end
	end
	local a = 1 - math.exp(-dt * 9)
	st.focus = st.focus:Lerp(st.tfocus, a)
	st.dist = st.dist + (st.tdist - st.dist) * a
	st.yaw = st.yaw + (st.tyaw - st.yaw) * a
	local lim = st.half
	st.tfocus = Vector3.new(math.clamp(st.tfocus.X, -lim, lim), 0, math.clamp(st.tfocus.Z, -lim, lim))
	local off = Vector3.new(math.sin(st.yaw) * math.cos(st.pitch), math.sin(st.pitch), math.cos(st.yaw) * math.cos(st.pitch)) * st.dist
	cam.CFrame = CFrame.new(st.focus + off, st.focus)
end

function Camera.init()
	cam = workspace.CurrentCamera or workspace:WaitForChild("Camera", 5)
	if not cam then
		warn("[BOOT] ERROR: workspace.CurrentCamera unavailable")
		return
	end
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = 55
end

return Camera
