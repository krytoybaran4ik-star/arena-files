--[[
	Blockdoms — учёт бюджета деталей графики (ReplicatedStorage/Shared/PartBudget).

	Каждая деталь принадлежит владельцу (объекту мира: городу, отряду, крепости…).
	Три раздельных явно ограниченных бюджета:
	• core (обязательная геометрия) — силуэт здания или бойца: фундамент, корпус, крыша, торс, голова,
	  крупные стены. Допускается, пока не достигнут ЖЁСТКИЙ предел: perCap деталей на объект и cap на мир.
	• decor (второстепенные детали) — окна, флаги, факелы, зубцы, оружие, мелкие предметы. Допускается
	  только ниже порога decorShare от обоих пределов. Так при нехватке бюджета сначала упрощаются детали,
	  а запас под силуэты сохраняется и модель не исчезает.
	• anchors (невидимые опорные детали подписей и кольца выбора) — отдельный жёсткий лимит anchorCap.
	• fx (временные боевые эффекты: стрелы, обломки, вспышки, надписи) — отдельный жёсткий лимит fxCap.

	API:
	• admit(ledger, owner, kind) — допустить одну деталь ("core" | "decor"). true = деталь учтена и может
	  быть создана; false = предел исчерпан, деталь НЕ создаётся. Пределы никогда не превышаются.
	• release(ledger, owner)     — освободить все детали геометрии владельца.
	• anchorAcquire / anchorRelease — учёт невидимой опорной детали владельца в пределах anchorCap.
	• fxAcquire / fxRelease      — временные боевые эффекты в пределах fxCap.
	• configure(ledger, ...)     — смена лимитов при переключении режима качества (LOW / MEDIUM / HIGH).
	• audit(ledger)              — сверка: сумма деталей владельцев == total и сумма опор == anchors.
	• setExpected(ledger, n)     — резерв минимального силуэта (opts.floor) для ожидаемых объектов мира.
]]
local PartBudget = {}

function PartBudget.newLedger(worldCap, perModelCap, opts)
	opts = opts or {}
	local decorShare = 1.0
	if opts.decorShare ~= nil then
		decorShare = opts.decorShare
	end
	return {
		total = 0,
		cap = worldCap,
		perCap = perModelCap,
		decorShare = decorShare,
		over = false,
		owners = {}, -- владелец -> true, пока у него есть учтённые детали
		anchors = 0,
		anchorCap = opts.anchorCap or 200,
		anchorOwners = {}, -- владелец -> true, пока за ним числится Anchor Part
		fx = 0,
		fxCap = opts.fxCap or 120,
		refusedCore = 0,
		refusedDecor = 0,
		refusedAnchors = 0,
		refusedFx = 0,
		peak = 0,
		floor = opts.floor or 0,
		expected = 0,
	}
end

-- Перенастройка лимитов (при переключении режима качества графики LOW / MEDIUM / HIGH)
function PartBudget.configure(ledger, worldCap, perModelCap, opts)
	opts = opts or {}
	if worldCap ~= nil then
		ledger.cap = worldCap
	end
	if perModelCap ~= nil then
		ledger.perCap = perModelCap
	end
	if opts.decorShare ~= nil then
		ledger.decorShare = opts.decorShare
	end
	if opts.fxCap ~= nil then
		ledger.fxCap = opts.fxCap
	end
	if opts.anchorCap ~= nil then
		ledger.anchorCap = opts.anchorCap
	end
	if opts.floor ~= nil then
		ledger.floor = opts.floor
	end
	ledger.over = ledger.total > ledger.cap
end

function PartBudget.setExpected(ledger, n)
	ledger.expected = math.max(0, n or 0)
end

-- Действующий минимальный силуэт: не больше половины бюджета мира на все объекты
local function floorOf(ledger)
	if ledger.floor <= 0 or ledger.expected <= 0 then
		return 0
	end
	return math.min(ledger.floor, math.floor(ledger.cap * 0.5 / ledger.expected))
end

-- Резерв: незанятая часть минимальных силуэтов всех ожидаемых объектов
local function pendingFloor(ledger, f)
	if f <= 0 then
		return 0
	end
	local used = 0
	for owner in pairs(ledger.owners) do
		used = used + math.min(owner.parts or 0, f)
	end
	return math.max(0, ledger.expected * f - used)
end

local function track(ledger, owner)
	if (owner.parts or 0) > 0 then
		ledger.owners[owner] = true
	else
		ledger.owners[owner] = nil
	end
	if ledger.total > ledger.peak then
		ledger.peak = ledger.total
	end
end

-- Низкоуровневый учёт без проверки пределов (совместимость). Графика использует admit().
function PartBudget.reserve(ledger, owner, n)
	n = n or 1
	owner.parts = (owner.parts or 0) + n
	ledger.total = ledger.total + n
	if ledger.total > ledger.cap then
		ledger.over = true
	end
	track(ledger, owner)
	return owner.parts
end

function PartBudget.release(ledger, owner)
	if not owner then
		return 0
	end
	local n = owner.parts or 0
	ledger.total = ledger.total - n
	if ledger.total < 0 then
		ledger.total = 0
	end
	owner.parts = 0
	ledger.owners[owner] = nil
	if ledger.total <= ledger.cap then
		ledger.over = false
	end
	return n
end

function PartBudget.canCore(ledger, owner)
	if ledger.total >= ledger.cap then
		return false
	end
	local parts = owner and (owner.parts or 0) or 0
	if parts >= ledger.perCap then
		return false
	end
	local f = floorOf(ledger)
	if f > 0 and parts >= f then
		return ledger.total + pendingFloor(ledger, f) < ledger.cap
	end
	return true
end

function PartBudget.canDecor(ledger, owner)
	local worldDecor = math.floor(ledger.cap * ledger.decorShare)
	if ledger.total >= worldDecor then
		return false
	end
	if owner and (owner.parts or 0) >= math.floor(ledger.perCap * ledger.decorShare) then
		return false
	end
	local f = floorOf(ledger)
	if f > 0 then
		return ledger.total + pendingFloor(ledger, f) < worldDecor
	end
	return true
end

-- Допуск одной детали с соблюдением пределов. kind = "core" | "decor".
function PartBudget.admit(ledger, owner, kind)
	local ok
	if kind == "decor" then
		ok = PartBudget.canDecor(ledger, owner)
		if not ok then
			ledger.refusedDecor = ledger.refusedDecor + 1
		end
	else
		ok = PartBudget.canCore(ledger, owner)
		if not ok then
			ledger.refusedCore = ledger.refusedCore + 1
		end
	end
	if ok then
		owner.parts = (owner.parts or 0) + 1
		ledger.total = ledger.total + 1
		track(ledger, owner)
	end
	return ok
end

-- Учёт невидимой опорной детали (Anchor / Selection) в отдельном бюджете anchorCap
function PartBudget.anchorAcquire(ledger, owner)
	if not owner then
		return false
	end
	if owner.hasAnchor then
		return true
	end
	if ledger.anchors >= ledger.anchorCap then
		ledger.refusedAnchors = ledger.refusedAnchors + 1
		return false
	end
	owner.hasAnchor = true
	ledger.anchorOwners[owner] = true
	ledger.anchors = ledger.anchors + 1
	return true
end

function PartBudget.anchorRelease(ledger, owner)
	if not owner or not owner.hasAnchor then
		return 0
	end
	owner.hasAnchor = false
	ledger.anchorOwners[owner] = nil
	if ledger.anchors > 0 then
		ledger.anchors = ledger.anchors - 1
	end
	return 1
end

function PartBudget.fxAcquire(ledger)
	if ledger.fx >= ledger.fxCap then
		ledger.refusedFx = ledger.refusedFx + 1
		return false
	end
	ledger.fx = ledger.fx + 1
	return true
end

function PartBudget.fxRelease(ledger)
	if ledger.fx > 0 then
		ledger.fx = ledger.fx - 1
	end
end

-- Сверка учёта: сумма деталей владельцев == total И сумма опор == anchors.
function PartBudget.audit(ledger)
	local sum, n = 0, 0
	for owner in pairs(ledger.owners) do
		sum = sum + (owner.parts or 0)
		n = n + 1
	end
	local aSum = 0
	for owner in pairs(ledger.anchorOwners) do
		if owner.hasAnchor then
			aSum = aSum + 1
		end
	end
	return (sum == ledger.total and aSum == ledger.anchors), sum, n, aSum
end

-- Сводка для интерфейса и тестов
function PartBudget.stats(ledger)
	return {
		total = ledger.total,
		cap = ledger.cap,
		perCap = ledger.perCap,
		peak = ledger.peak,
		anchors = ledger.anchors,
		anchorCap = ledger.anchorCap,
		fx = ledger.fx,
		fxCap = ledger.fxCap,
		refusedCore = ledger.refusedCore,
		refusedDecor = ledger.refusedDecor,
		refusedAnchors = ledger.refusedAnchors,
		refusedFx = ledger.refusedFx,
	}
end

function PartBudget.total(ledger)
	return ledger.total
end

return PartBudget
