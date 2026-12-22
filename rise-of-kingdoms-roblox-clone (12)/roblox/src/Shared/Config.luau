--[[
	Blockdoms — общая конфигурация (ReplicatedStorage/Shared/Config).
	Все числа баланса находятся здесь. Модуль не обращается к сервисам Roblox,
	поэтому его можно проверять отдельно: см. roblox/tests/run.lua.
	Перед публикацией замените нули в Products и Vip.id на ID из Creator Hub.
]]
local Config = {}

Config.Name = "Blockdoms"
Config.Schema = 2
Config.DataStoreName = "Blockdoms_Profile_v2"
Config.AllianceStoreName = "Blockdoms_Alliances_v1"
Config.DiploTopic = "BlockdomsDiplo"
Config.RegionGrid = 4 -- регионов по каждой оси (4×4 = 16 для карты на 30 игроков)
Config.PostTroopMul = 2.2 -- крепость: во сколько раз сильнее лагеря того же уровня
Config.PostWallMul = 2.5
Config.PostLootMul = 3
Config.PostRespawn = 180
Config.Music = { id = "rbxasset://sounds/unsheath.wav", vol = 0.12, name = "Фоновая музыка" }
Config.BoardName = "Blockdoms_Score_v2"
Config.MaxPlayers = 30
Config.MapProfile = "tarveld30" -- "tarveld30" | "classic" (мгновенный откат на прежнюю карту)
Config.MapSize = 192
Config.Tile = 8
Config.StreamingEnabled = false -- отключено сознательно: Visuals/World/picking работают по всей карте внутри PartBudget
Config.TickStep = 0.25
Config.MoveRate = 0.2
Config.FxRate = 0.5
Config.SaveEvery = 60
Config.LockStale = 120
Config.MarchSpeed = 8
Config.ArriveRange = { camp = 12, fort = 22, node = 6, city = 20, altar = 18, gate = 20 }
Config.Remotes = { "Cmd", "Me", "World", "Moves", "Fx", "Notify", "Rank" }

-- Бой
Config.BattleK = 0.06 -- общий множитель урона (подобран tests/tune.lua)
Config.SiegeWall = 2.5 -- осадные орудия бьют по стенам сильнее
Config.WallSplit = 0.5 -- доля урона обычных войск, уходящая в стену
Config.WallDefMul = 1.15 -- бонус защиты, пока стена цела
Config.Limit = { fort = 150, camp = 90, pvp = 90, raid = 120, city = 150, altar = 120, gate = 150 } -- секунды до отступления

-- Войны между игроками
Config.WarDur = 900 -- сек. игрового времени, сколько длится объявленная война
Config.WarMax = 2 -- одновременных войн на игрока (атакующий)
Config.WarMaxDef = 3 -- сколько войн может вести защитник, чтобы его не «завалили»
Config.WarServerMax = 30 -- общий лимит войн на сервере на 30 игроков: защита производительности
Config.Protect = 900 -- защита новичка от нападений, сек. (только для новых профилей)
Config.CityLootPct = 0.12 -- доля ресурсов, которую можно вывезти из города за победу
Config.CityHallPct = 0.12 -- урон Ратуше за взятие города (доля максимальной прочности)
Config.WarPointsWin = 2 -- очки войны за разорение города
Config.WarPointsDef = 1 -- очки войны за отбитое нападение
Config.FortRespawn = 40
Config.CampRespawn = 60
Config.NodeRespawn = 150

-- Ресурсы
Config.Res = { "food", "wood", "stone", "gold" }
Config.ResName = { food = "Еда", wood = "Дерево", stone = "Камень", gold = "Золото" }
Config.ResLetter = { food = "Е", wood = "Д", stone = "К", gold = "З" }
Config.ResColor = {
	food = { 245, 197, 66 },
	wood = { 160, 110, 60 },
	stone = { 205, 211, 220 },
	gold = { 255, 214, 64 },
}

-- Цвета команд (30 уникальных, хорошо различимых цветов для карты на 30 игроков)
Config.Palette = {
	{ 47, 111, 237 },
	{ 210, 60, 60 },
	{ 60, 170, 90 },
	{ 150, 80, 210 },
	{ 240, 140, 40 },
	{ 40, 170, 170 },
	{ 230, 100, 160 },
	{ 230, 200, 50 },
	{ 96, 152, 255 },
	{ 245, 92, 112 },
	{ 95, 212, 130 },
	{ 188, 120, 240 },
	{ 255, 174, 82 },
	{ 72, 214, 204 },
	{ 255, 146, 198 },
	{ 196, 224, 72 },
	{ 38, 86, 186 },
	{ 168, 42, 42 },
	{ 42, 132, 74 },
	{ 118, 56, 176 },
	{ 196, 102, 28 },
	{ 28, 128, 142 },
	{ 182, 58, 118 },
	{ 188, 160, 36 },
	{ 120, 185, 232 },
	{ 226, 126, 98 },
	{ 126, 186, 102 },
	{ 164, 146, 226 },
	{ 232, 192, 118 },
	{ 108, 152, 168 },
}

-- Войска (каждый ресурс играет свою роль: еда+дерево база, камень — осада и тяжёлая кавалерия, золото — элита)
Config.TroopOrder = { "inf", "arc", "cav", "siege" }
Config.Troops = {
	inf = { name = "Пехота", short = "П", hp = 100, atk = 9, cost = { food = 3, wood = 1 }, time = 0.35, color = { 190, 200, 215 } },
	arc = { name = "Лучники", short = "Л", hp = 60, atk = 12, cost = { wood = 4, food = 1 }, time = 0.4, color = { 120, 190, 90 } },
	cav = { name = "Кавалерия", short = "К", hp = 88, atk = 11.5, cost = { food = 4, stone = 1, gold = 3 }, time = 0.55, color = { 160, 110, 70 } },
	siege = { name = "Осадные", short = "О", hp = 145, atk = 17, cost = { wood = 6, stone = 5, gold = 2 }, time = 0.9, color = { 70, 70, 80 } },
}

-- Множители урона (симметричный треугольник: Пехота > Кавалерия > Лучники > Пехота; Кавалерия > Осада)
Config.Counter = {
	inf = { inf = 1, arc = 0.85, cav = 1.5, siege = 0.85 },
	arc = { inf = 1.5, arc = 1, cav = 0.85, siege = 0.75 },
	cav = { inf = 0.85, arc = 1.5, cav = 1, siege = 1.45 },
	siege = { inf = 0.6, arc = 0.6, cav = 0.6, siege = 1 },
}

-- Командиры: специализация даёт +3% урона за уровень, навык активируется от накопленной ярости
Config.Commanders = {
	{ id = "bran", name = "Бран", title = "Страж Севера", spec = "inf", skill = "wall", color = { 63, 127, 224 } },
	{ id = "roland", name = "Роланд", title = "Рыцарь зари", spec = "cav", skill = "charge", color = { 240, 165, 43 } },
	{ id = "elara", name = "Элара", title = "Соколиный глаз", spec = "arc", skill = "volley", color = { 76, 175, 80 } },
	{ id = "grom", name = "Громобой", title = "Мастер осад", spec = "siege", skill = "barrage", color = { 156, 107, 74 } },
	{ id = "aurel", name = "Аурелий", title = "Верховный король", spec = "all", skill = "decree", color = { 176, 90, 209 } },
}

Config.Skills = {
	wall = { name = "Железная стена", dur = 6, atk = 1, taken = 0.6, heal = 0.08, wall = 1, desc = "Урон по войскам -40%, исцеление 8%." },
	charge = { name = "Сокрушительный натиск", dur = 5, atk = 1.4, taken = 1, heal = 0.12, wall = 1, desc = "Урон +40%, исцеление 12%." },
	volley = { name = "Ливень стрел", dur = 5, atk = 1.6, taken = 1, heal = 0, wall = 1, desc = "Урон +60% на 5 секунд." },
	barrage = { name = "Осадный залп", dur = 5, atk = 1.2, taken = 1, heal = 0, wall = 3, desc = "Урон по стенам ×3." },
	decree = { name = "Королевский приказ", dur = 6, atk = 1.2, taken = 0.85, heal = 0.1, wall = 1, desc = "Урон +20%, защита +15%, исцеление 10%." },
}

-- Здания. cat — раздел меню, special — стена и башня стоят по периметру города.
Config.Categories = {
	{ id = "city", name = "Город" },
	{ id = "econ", name = "Экономика" },
	{ id = "mil", name = "Армия" },
	{ id = "def", name = "Оборона" },
}
Config.Buildings = {
	hall = { name = "Ратуша", cat = "city", req = 0, base = { food = 240, wood = 240, stone = 150, gold = 100 }, time = 10, color = { 235, 235, 235 }, roof = { 47, 111, 237 }, desc = "Сердце города: от уровня зависят армия, склад и прочность." },
	academy = { name = "Академия", cat = "city", req = 2, base = { wood = 180, stone = 140, gold = 80 }, time = 8, color = { 230, 220, 200 }, roof = { 47, 90, 180 }, desc = "+3% к атаке войск и +2.5% к производству ресурсов за уровень." },
	hospital = { name = "Госпиталь", cat = "city", req = 2, base = { wood = 140, stone = 100, food = 80 }, time = 6, color = { 245, 245, 245 }, roof = { 229, 115, 115 }, desc = "Лечит раненых после боёв." },
	farm = { name = "Ферма", cat = "econ", req = 1, base = { wood = 60, food = 30 }, time = 4, res = "food", rate = 4.5, color = { 240, 210, 90 }, roof = { 180, 60, 50 }, desc = "Производит еду для армии и развития." },
	lumber = { name = "Лесопилка", cat = "econ", req = 1, base = { food = 55, wood = 40 }, time = 4, res = "wood", rate = 4.2, color = { 160, 110, 60 }, roof = { 90, 60, 35 }, desc = "Производит дерево для строек, лучников и осады." },
	quarry = { name = "Каменоломня", cat = "econ", req = 1, base = { wood = 95, food = 60 }, time = 5, res = "stone", rate = 3.0, color = { 200, 205, 212 }, roof = { 120, 125, 135 }, desc = "Производит камень для стен, башен, шахт и осадных машин." },
	mine = { name = "Золотая шахта", cat = "econ", req = 1, base = { wood = 120, stone = 85, food = 50 }, time = 6, res = "gold", rate = 2.0, color = { 110, 100, 90 }, roof = { 255, 205, 60 }, desc = "Добывает золото для кавалерии, науки и высоких уровней." },
	barracks = { name = "Казарма", cat = "mil", req = 1, base = { food = 90, wood = 90 }, time = 6, trains = "inf", color = { 200, 70, 60 }, roof = { 120, 30, 30 }, desc = "Обучает пехоту (сильна против кавалерии)." },
	archery = { name = "Стрельбище", cat = "mil", req = 1, base = { wood = 130, food = 60 }, time = 6, trains = "arc", color = { 90, 170, 80 }, roof = { 50, 110, 50 }, desc = "Обучает лучников (сильны против пехоты)." },
	stable = { name = "Конюшня", cat = "mil", req = 2, base = { food = 170, wood = 120, stone = 60, gold = 70 }, time = 8, trains = "cav", color = { 120, 85, 55 }, roof = { 70, 50, 30 }, desc = "Обучает кавалерию (сильна против лучников и осады)." },
	siege = { name = "Осадная мастерская", cat = "mil", req = 3, base = { wood = 260, stone = 220, gold = 120 }, time = 10, trains = "siege", color = { 90, 90, 100 }, roof = { 50, 50, 60 }, desc = "Создаёт катапульты и осадные орудия для штурма стен." },
	wall = { name = "Стена", cat = "def", req = 1, base = { wood = 150, stone = 150 }, time = 8, special = true, color = { 150, 110, 70 }, roof = { 150, 110, 70 }, desc = "Защищает город от налётов и осад." },
	tower = { name = "Башня", cat = "def", req = 2, base = { wood = 130, stone = 120, gold = 55 }, time = 8, special = true, color = { 120, 120, 130 }, roof = { 47, 111, 237 }, desc = "Обстреливает налётчиков и армии у стен." },
}
Config.BuildOrder = { "hall", "farm", "lumber", "quarry", "mine", "barracks", "archery", "stable", "siege", "academy", "hospital", "wall", "tower" }

Config.Builders = { base = 2 }
Config.QueueMax = 6

-- Донаты. id = 0 — товар не настроен (покупка заблокирована с подсказкой).
Config.Vip = { id = 0, name = "VIP", mul = 1.2, builders = 1, slots = 1, storage = 1.2 }
Config.Products = {
	{ key = "gold_bag", id = 0, name = "Мешок золота", desc = "+800 золота", grant = { res = { gold = 800 } } },
	{ key = "res_chest", id = 0, name = "Сундук ресурсов", desc = "Еда и дерево +3000, камень +1800, золото +600", grant = { res = { food = 3000, wood = 3000, stone = 1800, gold = 600 } } },
	{ key = "instant", id = 0, name = "Мгновенная стройка", desc = "Сразу завершает стройки и обучение", grant = { instant = true } },
	{ key = "cmd_pack", id = 0, name = "Пакет командиров", desc = "+800 опыта каждому командиру", grant = { xp = 800 } },
	{ key = "king_pack", id = 0, name = "Королевский набор", desc = "Ресурсы, мгновенная стройка и опыт", grant = { res = { food = 5000, wood = 5000, stone = 3000, gold = 2000 }, instant = true, xp = 400 } },
	{ key = "starter", id = 0, name = "Стартовый набор", desc = "Один раз: ресурсы и 300 бойцов", once = true, grant = { res = { food = 4000, wood = 4000, stone = 2500, gold = 1500 }, troops = { inf = 200, arc = 100 } } },
}

-- Звуки. Используются встроенные ассеты Roblox (rbxasset). Замените id на свои загруженные аудио,
-- если нужен другой звук: Creator Hub → Audio → скопируйте ID и вставьте сюда.
Config.Sounds = {
	click = { id = "rbxasset://sounds/button.wav", vol = 0.5, pitch = 1.2, gap = 0.05 },
	build = { id = "rbxasset://sounds/snap.wav", vol = 0.6, pitch = 0.9, gap = 0.2 },
	done = { id = "rbxasset://sounds/electronicpingshort.wav", vol = 0.7, pitch = 1.0, gap = 0.3 },
	train = { id = "rbxasset://sounds/clickfast.wav", vol = 0.45, pitch = 1.1, gap = 0.15 },
	arrow = { id = "rbxasset://sounds/swoosh.wav", vol = 0.35, pitch = 1.3, gap = 0.12 },
	hit = { id = "rbxasset://sounds/unsheath.wav", vol = 0.4, pitch = 1.1, gap = 0.1 },
	boom = { id = "rbxasset://sounds/impact_water.mp3", vol = 0.9, pitch = 0.7, gap = 0.4 },
	tower = { id = "rbxasset://sounds/swoosh.wav", vol = 0.3, pitch = 0.6, gap = 0.2 },
	skill = { id = "rbxasset://sounds/electronicpingshort.wav", vol = 0.6, pitch = 0.6, gap = 0.5 },
	horn = { id = "rbxasset://sounds/bass.wav", vol = 0.9, pitch = 0.8, gap = 1.5 },
	warn = { id = "rbxasset://sounds/bass.wav", vol = 0.6, pitch = 1.1, gap = 1.0 },
	win = { id = "rbxasset://sounds/victory.wav", vol = 0.8, pitch = 1.0, gap = 2.0 },
	lose = { id = "rbxasset://sounds/impact_water.mp3", vol = 0.6, pitch = 0.5, gap = 2.0 },
	coin = { id = "rbxasset://sounds/electronicpingshort.wav", vol = 0.5, pitch = 1.6, gap = 0.1 },
}

-- Мировые события: случайно включаются на несколько минут
Config.WorldEvents = {
	{ key = "gold", name = "Золотая лихорадка", text = "Добыча золота ×2 на 3 минуты", dur = 180 },
	{ key = "raids", name = "Ночь налётов", text = "Налёты врага вдвое чаще на 2 минуты", dur = 120 },
	{ key = "forge", name = "Закалка цитадели", text = "Стены цитадели ×1.5 и добыча ×1.5 на 3 минуты", dur = 180 },
}

-- Ежедневные задания: в день выпадает QuestCount случайных из пула
Config.QuestCount = 3
Config.QuestPool = {
	{ key = "build", text = "Постройте или улучшите здания", target = 3, reward = { gold = 120, xp = 30 } },
	{ key = "train", text = "Обучите войска", target = 60, reward = { food = 400, wood = 300 } },
	{ key = "march", text = "Отправьте походы", target = 3, reward = { stone = 300, gold = 80 } },
	{ key = "camp", text = "Разрушьте лагеря варваров", target = 2, reward = { gold = 200, food = 300 } },
	{ key = "gather", text = "Соберите ресурсы на карте", target = 600, reward = { food = 500, wood = 500 } },
	{ key = "fort", text = "Участвуйте в штурме цитадели", target = 1, reward = { gold = 300, stone = 300, xp = 60 } },
	{ key = "defend", text = "Отразите налёт врага", target = 1, reward = { gold = 150, xp = 40 } },
}

-- Ежедневный вход: награда по дню серии (7 дней, затем цикл)
Config.LoginRewards = {
	{ food = 300, wood = 300 },
	{ food = 500, wood = 500, stone = 100 },
	{ gold = 100, stone = 200 },
	{ food = 800, wood = 800, gold = 150 },
	{ gold = 250, stone = 400 },
	{ food = 1500, wood = 1500, stone = 600, gold = 300 },
	{ gold = 600, stone = 800, xp = 150 },
}

-- Обучение для новичков: шаги проверяет сервер
Config.Tutorial = {
	{ id = "barracks", text = "Постройте Казарму: откройте «Строить» и выберите Казарму." },
	{ id = "train", text = "Обучите 20 пехотинцев в Казарме." },
	{ id = "camp", text = "Разрушьте лагерь варваров: выберите его на карте и отправьте поход." },
	{ id = "gather", text = "Соберите 100 ресурсов: отправьте поход к ресурсу на карте." },
	{ id = "hall2", text = "Улучшите Ратушу до 2 уровня." },
	{ id = "fort", text = "Участвуйте в штурме цитадели вместе с другими игроками." },
}
Config.TutorialReward = { gold = 100, food = 200, wood = 200 }

-- ---------------------------------------------------------------- формулы

function Config.buildCost(t, lv)
	local out = {}
	local m = 1.42 ^ (lv - 1)
	for k, v in pairs(Config.Buildings[t].base) do
		out[k] = math.floor(v * m + 0.5)
	end
	return out
end

function Config.buildTime(t, lv)
	return math.floor(Config.Buildings[t].time * 1.38 ^ (lv - 1) * 10 + 0.5) / 10
end

function Config.rate(t, lv)
	local b = Config.Buildings[t]
	if not b.res or lv <= 0 then
		return 0
	end
	return b.rate * 1.28 ^ (lv - 1)
end

function Config.maxLevel(t, hall)
	if t == "hall" then
		return 10
	end
	return hall
end

function Config.troopCost(t, n)
	local out = {}
	for k, v in pairs(Config.Troops[t].cost) do
		out[k] = v * n
	end
	return out
end

function Config.troopTime(t, n, barracksLv)
	return n * Config.Troops[t].time / 2 ^ (math.max(1, barracksLv) - 1)
end

function Config.marchCap(hall, cmdLv)
	return math.floor(250 * 1.3 ^ (hall - 1) + 25 * cmdLv)
end

function Config.slotsFor(hall)
	local n = 2 + (hall >= 3 and 1 or 0) + (hall >= 5 and 1 or 0) + (hall >= 8 and 1 or 0)
	return math.min(5, n)
end

function Config.resCap(hall)
	return math.floor(2400 * 1.9 ^ (hall - 1))
end

function Config.hallHp(lv)
	return math.floor(3000 * 1.8 ^ (lv - 1))
end

function Config.wallHp(lv)
	if lv <= 0 then
		return 0
	end
	return math.floor(4000 * 1.5 ^ (lv - 1))
end

function Config.towerDps(lv)
	if lv <= 0 then
		return 0
	end
	return math.floor(20 * lv * 1.3 ^ (lv - 1))
end

function Config.hospitalCap(lv)
	if lv <= 0 then
		return 0
	end
	return math.floor(200 * lv * 1.3 ^ (lv - 1))
end

function Config.healRate(lv)
	if lv <= 0 then
		return 0
	end
	return 0.5 + 0.5 * lv
end

function Config.xpNeed(lv)
	return math.floor(120 * 1.6 ^ (lv - 1))
end

function Config.allyBonus(n)
	return math.min(0.16, 0.04 * math.max(0, n - 1))
end

function Config.campTroops(lv)
	return math.floor(40 * 1.45 ^ (lv - 1))
end

function Config.campWall(lv)
	return math.floor(600 * 1.35 ^ (lv - 1))
end

function Config.campLoot(lv)
	return math.floor(260 * 1.38 ^ (lv - 1))
end

function Config.fortTroops(wl, n)
	return math.floor(520 * 1.35 ^ (wl - 1) * (1 + 0.25 * (n - 1)))
end

function Config.fortWall(wl, n)
	return math.floor(4000 * 1.5 ^ (wl - 1) * (1 + 0.2 * (n - 1)))
end

function Config.fortTower(wl)
	return math.floor(15 * wl * 1.3 ^ (wl - 1))
end

function Config.raidTroops(wl, n)
	return math.floor(120 * 1.3 ^ (wl - 1) * (1 + 0.15 * (n - 1)))
end

function Config.raidInterval(wl)
	return math.max(45, 130 - 7 * wl)
end

local NODE_FACTOR = { food = 1, wood = 1, stone = 0.8, gold = 0.55 }
function Config.nodeAmount(t, wl)
	return math.floor(1100 * NODE_FACTOR[t] * (1 + 0.14 * wl))
end

-- 6.0–6.2: альянсовые войны, межсерверный каталог, приглашения, территории, бюджет графики
Config.AllianceRankStoreName = "Blockdoms_AllianceRank_v1" -- OrderedDataStore рейтинга и пагинации альянсов
Config.AllyPageSize = 8 -- размер страницы межсерверного списка альянсов
Config.InviteTTL = 300 -- срок действия межсерверного приглашения в альянс, сек.

Config.AllyWarDur = 1800 -- длительность альянсовой войны, сек. реального времени
Config.AllyWarMaxTotal = 24 -- максимум одновременно активных альянсовых войн в мире на 30 игроков
Config.AllyWarMaxPerAlliance = 2 -- максимум одновременных войн одного альянса
Config.AllyWarCooldown = 120 -- перерыв между повторными объявлениями войны той же паре, сек.
Config.AllyWarRateWindow = 120 -- окно защиты от массового объявления войн одним альянсом, сек.
Config.AllyWarRateMax = 2 -- максимум объявлений войн одним альянсом за окно AllyWarRateWindow
Config.AllyPtsWin = 3 -- очки альянса за взятый город
Config.AllyPtsDef = 1 -- очки альянса за отбитый штурм
Config.AllyWarWinScore = 500 -- награда участникам победившего альянса (очки)
Config.AllyWarWinGold = 550 -- награда участникам победившего альянса (золото, сбалансировано против инфляции)
Config.AllyWarLoseScore = 150 -- утешительные очки участникам проигравшего альянса

Config.WorldPartBudget = 18000 -- жёсткий предел деталей геометрии на весь мир на 30 игроков (режим HIGH)
Config.PartsPerModel = 460 -- предел деталей на один объект; декор до 80%: город макс. уровня ~355
Config.PartFloor = 12 -- минимальный силуэт каждого объекта мира при нехватке бюджета
Config.FxBudget = 120 -- одновременных временных эффектов боя (стрелы, обломки, вспышки, надписи)
Config.AnchorBudget = 340 -- отдельный жёсткий бюджет невидимых опорных деталей (30 городов + лагеря + жилы + походы)

-- Три режима качества графики: слабые (low), стандартные (medium) и мощные (high) устройства (калибровано на 30 игроков)
Config.QualityPresets = {
	low = {
		world = 5400,
		perModel = 210,
		decorShare = 0.0,
		fx = 30,
		anchors = 180,
		units = 4,
		coneSteps = 1,
		shadows = false,
		lights = false,
		flags = false,
		windows = false,
		projectiles = false,
		debris = 0,
		streamMin = 512,
		streamTarget = 1024,
	},
	medium = {
		world = 10500,
		perModel = 320,
		decorShare = 0.68,
		fx = 70,
		anchors = 260,
		units = 6,
		coneSteps = 2,
		shadows = true,
		lights = false,
		flags = true,
		windows = true,
		projectiles = true,
		debris = 3,
		streamMin = 768,
		streamTarget = 1536,
	},
	high = {
		world = 18000,
		perModel = 460,
		decorShare = 0.80,
		fx = 120,
		anchors = 340,
		units = 8,
		coneSteps = 3,
		shadows = true,
		lights = true,
		flags = true,
		windows = true,
		projectiles = true,
		debris = 5,
		streamMin = 1024,
		streamTarget = 2048,
	},
}

---------------------------------------------------------------- 6.5.0: РЕСУРСЫ, АЛЬЯНСЫ, ФЛАГИ, АЛТАРИ, ПОЛЕВЫЕ БОИ

-- Обычные ресурсные узлы (для большой карты 30 игроков: 18 каждого типа = 72)
Config.NodeCountPerTypeLarge = 18
Config.NodeMinSpacing = 44 -- минимальное расстояние между любыми двумя узлами, студы
Config.NodeCityClear = 48 -- минимальный отступ от центра города
Config.NodeRoadClear = 12 -- не перекрывать центр дороги
Config.NodeTiers = {
	common = { name = "Обычный", mul = 1.0, rateMul = 1.0, respawn = 150, weight = 60 },
	rich = { name = "Богатый", mul = 1.8, rateMul = 1.35, respawn = 210, weight = 28 },
	rare = { name = "Редкий", mul = 3.0, rateMul = 1.75, respawn = 300, weight = 12 },
}

-- Особые ресурсные точки альянсов (2 каждого типа = 8; доход идёт в локальную казну альянса)
Config.AllyNodePerType = 2
Config.AllyNodeIncomePerMin = { food = 180, wood = 180, stone = 130, gold = 90 }
Config.AllyNodeRadius = 24

-- Расширенные альянсы
Config.AllyMaxMembers = 15
Config.AllyMaxOfficers = 2
Config.AllyDonateMaxPerCmd = 50000

-- Штабы и флаги альянса (территория в рамках текущего игрового мира)
Config.HqCost = { food = 1000, wood = 1400, stone = 1200, gold = 500 }
Config.HqBuildTime = 120
Config.HqHp = 3200
Config.HqRadius = 128
Config.HqMaxPerAlly = 1

Config.FlagCost = { food = 600, wood = 900, stone = 700, gold = 300 }
Config.FlagBuildTime = 90
Config.FlagHp = 1200
Config.FlagRadius = 96
Config.FlagMaxLinkDist = 190 -- макс. расстояние между центрами связанных объектов (HQ <-> flag <-> flag)
Config.FlagMinSpacing = 54 -- мин. расстояние между любыми двумя флагами/штабами
Config.FlagMaxBase = 4
Config.FlagPerMember = 0.6 -- доп. флагов за участника: 4 + floor(members * 0.6)
Config.FlagMaxPerAlly = 12
Config.FlagGlobalMax = 64 -- жёсткий лимит на сервер из 30 игроков
Config.FlagBurnPct = 0.45 -- порог возгорания (< 45% прочности)
Config.FlagRepairCost = { wood = 150, stone = 120 }
Config.FlagRepairAmt = 400
Config.FlagPlaceCityClear = 52
Config.FlagPlaceObjClear = 26
Config.FlagAttackRange = 42
Config.FlagAttackCooldown = 3.0 -- сек между осадными ударами по флагу (защита от спама)
Config.FlagSiegeDmgPerTroop = 0.35
Config.FlagSiegeBonus = 2.4 -- бонус осадных орудий по флагам/штабам

-- 4 стратегических алтаря по сторонам света
Config.AltarCaptureTime = 180 -- секунд непрерывного неспорного контроля
Config.AltarCaptureDecay = 0.5 -- скорость сброса прогресса при отсутствии захватчиков
Config.AltarMinMembers = 2 -- мин. число разных игроков альянса для совместного захвата
Config.AltarTouchRadius = 68 -- касание активной территории альянса
Config.AltarGuardLv = 6
Config.AltarGuardTroops = 1400
Config.AltarGuardMix = { inf = 0.45, arc = 0.25, cav = 0.20, siege = 0.10 }
Config.AltarMaxBonusCap = 0.25 -- общий предел усиления, чтобы один альянс не становился непобедимым
Config.AltarDailySec = 86400 -- глобальный суточный цикл полной награды на пару (алтарь, альянс)
Config.AltarReward = { score = 600, gold = 700, food = 1200, wood = 1200, stone = 800 }
Config.Altars = {
	{ id = "abundance", name = "Алтарь изобилия", dir = "N", stat = "gather", bonus = 0.15, color = { 84, 214, 112 }, desc = "+15% к скорости сбора ресурсов" },
	{ id = "war", name = "Алтарь войны", dir = "E", stat = "atk", bonus = 0.10, color = { 240, 82, 74 }, desc = "+10% к атаке войск альянса" },
	{ id = "ward", name = "Алтарь защиты", dir = "S", stat = "def", bonus = 0.10, color = { 76, 152, 248 }, desc = "+10% к защите войск альянса" },
	{ id = "prosperity", name = "Алтарь процветания", dir = "W", stat = "prod", bonus = 0.12, color = { 250, 198, 62 }, desc = "+12% к производству городов" },
}

-- Открытые полевые сражения (пространственная сетка O(N))
Config.FieldDetectRadius = 20
Config.FieldInterceptRange = 22 -- радиус прямого вступления в перехват
Config.FieldReinforceRange = 28 -- радиус прямого подкрепления (дальше армия идёт маршрутом)
Config.FieldGridCell = 40
Config.FieldCitySafeRadius = 56 -- защита от авто-боя вплотную к городам
Config.FieldRetreatImmunity = 12 -- секунд иммунитета от авто-столкновения после отступления
Config.FieldMaxDuration = 120 -- макс. длительность полевого боя, сек (исключает бесконечные ничьи)
Config.FieldXpPerKill = 0.5

-- 6.6.0: Tarveld30 — стратегические проходы и ресурсы
Config.TarveldNodeCountPerType = 20 -- 80 обычных узлов (>= 72) на 16 провинций Tarveld30
Config.GateGuardTroops = { [1] = 600, [2] = 1100, [3] = 1900 }
Config.GateGuardLv = { [1] = 4, [2] = 6, [3] = 8 }
Config.GateGuardMix = { inf = 0.45, arc = 0.25, cav = 0.20, siege = 0.10 }
Config.GateReward = { score = 450, gold = 500, food = 800, wood = 800, stone = 600 }
Config.GateOpenToAllies = true
Config.GateThroatHalfCells = 1 -- узкий проём 3 клетки (~24 студа), герметично перекрываемый воротами
Config.GateCaptureTime = 45 -- секунд непрерывного неспорного удержания пустых ворот для захвата
Config.GateCaptureDecay = 0.75 -- скорость сброса прогресса при отмене/отсутствии захватчиков
Config.GateGarrisonMaxArmies = 4 -- макс. реальных армий альянса в гарнизоне одних ворот
Config.GateGarrisonCap = 4000 -- базовый предел численности гарнизона ворот (× множитель уровня)
Config.GateGarrisonTierMul = { [1] = 1.0, [2] = 1.25, [3] = 1.5 }
Config.GateTowerDps = { [1] = 4, [2] = 8, [3] = 14 } -- оборонительные башни ворот поддерживают гарнизон владельца
Config.GateTouchRadius = 38 -- радиус контроля ворот для боя/захвата

return Config
