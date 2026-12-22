--[[
	Blockdoms — экспериментальный профиль стартовой карты Tarveld30.
	Это порт планировки из архива detailed-cartoonish-roblox-map (2), а НЕ замена
	текущему MapData.generate / World.setup. Модуль хранит геометрию провинций,
	30 стартовых участков и топологию 30 проходов в координатах текущей карты Blockdoms.

	Исходная карта: 1600 layout units × 2 studs = 3200 × 3200 studs.
	Текущий Blockdoms: 192 × 8 = 1536 × 1536 studs.
	Масштаб переноса: 1536 / 3200 = 0.48; итоговый коэффициент layout unit -> stud = 0.96.

	Все координаты намеренно симметричные и не включают авторское шумовое искажение
	границ из TypeScript-генератора. Это безопасная геометрическая основа для интеграции.
	Перед активацией в World/Match необходима проверка проходимости и коллизий на Terrain.
]]
local Layout = {}

Layout.Name = "Tarveld30"
Layout.SourceSize = 1600
Layout.SourceStud = 2
Layout.SourceCenter = 800
Layout.SourceWorldStuds = 3200
Layout.WorldSize = 1536
Layout.WorldHalf = 768
Layout.Grid = 192
Layout.Tile = 8
Layout.Scale = 0.48
Layout.UnitToStud = Layout.SourceStud * Layout.Scale -- 0.96
Layout.R1 = 172 * Layout.UnitToStud
Layout.R2 = 425 * Layout.UnitToStud
Layout.R_EDGE = 792 * Layout.UnitToStud
Layout.PlayerProvinceCount = 10
Layout.MiddleProvinceCount = 5
Layout.ProvinceCount = 16
Layout.PlayerCount = 30
Layout.SlotsPerProvince = 3
Layout.GateCount = 30
Layout.GateTierCounts = { [1] = 10, [2] = 15, [3] = 5 }

-- id в исходном плане 0-based: 0..9 — стартовые земли, 10..14 — срединные, 15 — кратер.
Layout.Provinces = {
	{ id = 0, key = "ash", name = "Пепельный Рог", ring = 1, angle = 18 },
	{ id = 1, key = "desert", name = "Янтарные Пески", ring = 1, angle = 54 },
	{ id = 2, key = "tropic", name = "Коралловый Берег", ring = 1, angle = 90 },
	{ id = 3, key = "swamp", name = "Сонные Топи", ring = 1, angle = 126 },
	{ id = 4, key = "vine", name = "Оливковые Холмы", ring = 1, angle = 162 },
	{ id = 5, key = "meadow", name = "Долина Мельниц", ring = 1, angle = 198 },
	{ id = 6, key = "autumn", name = "Рыжий Лес", ring = 1, angle = 234 },
	{ id = 7, key = "snow", name = "Белая Тишь", ring = 1, angle = 270 },
	{ id = 8, key = "sakura", name = "Розовые Террасы", ring = 1, angle = 306 },
	{ id = 9, key = "heath", name = "Вересковая Пустошь", ring = 1, angle = 342 },
	{ id = 10, key = "karst", name = "Каменный Лес", ring = 2, angle = 0 },
	{ id = 11, key = "steppe", name = "Степь Менгиров", ring = 2, angle = 72 },
	{ id = 12, key = "lakes", name = "Озёрный Венец", ring = 2, angle = 144 },
	{ id = 13, key = "giants", name = "Лес Исполинов", ring = 2, angle = 216 },
	{ id = 14, key = "pines", name = "Сосновый Кряж", ring = 2, angle = 288 },
	{ id = 15, key = "crater", name = "Звёздный Кратер", ring = 3, angle = 0 },
}

Layout.TownNames = {
	{ "Тёплый Пепел", "Медный Горн", "Искра" },
	{ "Золотой Бархан", "Ключ Оазиса", "Караванный Двор" },
	{ "Попутный Ветер", "Ракушечник", "Кокосовый Мыс" },
	{ "Сухая Кочка", "Лягушачий Брод", "Светляки" },
	{ "Белая Терраса", "Старая Лоза", "Оливковый Двор" },
	{ "Ясный Жёрнов", "Спелый Колос", "Речной Луг" },
	{ "Кленовый Двор", "Рыжая Поляна", "Медовый Склон" },
	{ "Снежный Покой", "Вьюжный Дом", "Инеевый Очаг" },
	{ "Вишнёвый Порог", "Сад Тишины", "Лепестковый Двор" },
	{ "Вересковый Холм", "Серый Камень", "Туманный Гребень" },
}

Layout.Slots = {
	{ key = "coast", label = "приморский", radius = 676, angleOffset = 0 },
	{ key = "left", label = "левый фланг", radius = 618.6, angleOffset = -11.56 },
	{ key = "right", label = "правый фланг", radius = 618.6, angleOffset = 11.56 },
}

local function rad(deg)
	return deg * math.pi / 180
end

local atan2 = math.atan2 or function(y, x)
	return math.atan(y, x)
end

function Layout.polarPoint(radiusInSourceUnits, angleDeg)
	local r = radiusInSourceUnits * Layout.UnitToStud
	local a = rad(angleDeg)
	return math.cos(a) * r, math.sin(a) * r
end

function Layout.sourceToWorld(x, z)
	return (x - Layout.SourceCenter) * Layout.UnitToStud,
		(z - Layout.SourceCenter) * Layout.UnitToStud
end

function Layout.outerProvinceAt(angleDeg)
	local a = angleDeg % 360
	return math.floor(a / 36) % 10
end

function Layout.middleProvinceAt(angleDeg)
	local a = angleDeg % 360
	return 10 + math.floor(((a + 36) % 360) / 72)
end

function Layout.provinceAt(x, z)
	local r = math.sqrt(x * x + z * z)
	local a = math.deg(atan2(z, x)) % 360
	if r < Layout.R1 then
		return 15
	elseif r < Layout.R2 then
		return Layout.middleProvinceAt(a)
	end
	return Layout.outerProvinceAt(a)
end

-- Возвращает стабильный массив из 30 участков в масштабе текущего мира Blockdoms.
function Layout.buildPlayerSlots()
	local out = {}
	for provinceId = 0, Layout.PlayerProvinceCount - 1 do
		local centerAngle = 18 + provinceId * 36
		for slotIndex = 1, Layout.SlotsPerProvince do
			local slot = Layout.Slots[slotIndex]
			local angle = centerAngle + slot.angleOffset
			local x, z = Layout.polarPoint(slot.radius, angle)
			out[#out + 1] = {
				id = provinceId * Layout.SlotsPerProvince + slotIndex,
				provinceId = provinceId,
				provinceName = Layout.Provinces[provinceId + 1].name,
				slotIndex = slotIndex,
				slotKey = slot.key,
				townName = Layout.TownNames[provinceId + 1][slotIndex],
				x = x,
				z = z,
				radius = slot.radius * Layout.UnitToStud,
				angle = angle,
			}
		end
	end
	return out
end

-- Структура проходов из исходного плана. Координаты приблизительные до применения
-- noise-warp и геометрической подгонки проходов по реальному Terrain.
function Layout.buildGatePlan()
	local out = {}
	for i = 0, 9 do
		out[#out + 1] = { id = i, kind = "side", tier = 1, a = (i + 9) % 10, b = i, radius = 520, angle = i * 36 }
	end
	for i = 0, 9 do
		out[#out + 1] = { id = 10 + i, kind = "inner", tier = 2, a = Layout.middleProvinceAt(18 + i * 36), b = i, radius = 425, angle = 18 + i * 36 }
	end
	for i = 0, 4 do
		out[#out + 1] = { id = 20 + i, kind = "middle", tier = 2, a = 10 + i, b = 10 + ((i + 1) % 5), radius = 300, angle = 36 + i * 72 }
	end
	for i = 0, 4 do
		out[#out + 1] = { id = 25 + i, kind = "crater", tier = 3, a = 15, b = 10 + i, radius = 172, angle = i * 72 }
	end
	for _, gate in ipairs(out) do
		gate.x, gate.z = Layout.polarPoint(gate.radius, gate.angle)
	end
	return out
end

function Layout.worldToCell(x, z)
	local i = math.floor((x + Layout.WorldHalf) / Layout.Tile) + 1
	local j = math.floor((z + Layout.WorldHalf) / Layout.Tile) + 1
	return i, j
end

return Layout
