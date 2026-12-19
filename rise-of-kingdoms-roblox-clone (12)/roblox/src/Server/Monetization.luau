--[[
	Blockdoms — донаты (ServerScriptService/Server/Monetization).
	Защита покупок:
	• Товар выдаётся только если профиль сохраняется (нельзя потерять покупку при сбое записи).
	• Каждый чек (PurchaseId) учитывается один раз; повторная доставка Roblox ничего не выдаёт.
	• Если запись не удалась — выдача откатывается, Roblox повторит чек позже (NotProcessedYet).
	• Одноразовый товар, купленный повторно, компенсируется золотом (игрок не остаётся без ничего).
	• Геймпасс VIP проверяется при входе и при покупке; клиент никогда не выдаёт награды сам.
]]
local MPS = game:GetService("MarketplaceService")
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local City = require(Shared:WaitForChild("City"))
local Util = require(Shared:WaitForChild("Util"))
local Session = require(script.Parent:WaitForChild("Session"))
local Progress = require(script.Parent:WaitForChild("Progress"))

local Monetization = {}
local byId = {}
local inFlight = {} -- uid -> true: защита от одновременной обработки чеков одного игрока
Monetization.REPEAT_GOLD = 400 -- компенсация за повторную покупку одноразового товара
Monetization.MAX_RECEIPTS = 200

function Monetization.index()
	byId = {}
	for _, prod in ipairs(Config.Products) do
		if type(prod.id) == "number" and prod.id > 0 then
			byId[prod.id] = prod
		end
	end
end

function Monetization.checkVip(uid)
	if type(Config.Vip.id) ~= "number" or Config.Vip.id <= 0 then
		return false
	end
	local ok, owns = pcall(function()
		return MPS:UserOwnsGamePassAsync(uid, Config.Vip.id)
	end)
	return ok and owns == true
end

-- Применяет товар к профилю и сохраняет точный журнал отката на случай сбоя DataStore.
local function apply(p, prod)
	local g = prod.grant
	local undo = { res = nil, troops = nil, cmds = nil, blds = nil, hallHp = nil, starter = nil }
	if prod.once and p.starter then
		undo.res = Util.copy(p.res)
		City.addRes(p, { gold = Monetization.REPEAT_GOLD })
		return "repeat", undo
	end
	if g.res then
		undo.res = Util.copy(p.res)
		City.addRes(p, g.res)
	end
	if g.troops then
		undo.troops = Util.copy(p.home)
		for k, v in pairs(g.troops) do
			p.home[k] = p.home[k] + v
		end
	end
	if g.xp then
		undo.cmds = Util.copy(p.cmds)
		Progress.addXp(p, g.xp)
	end
	if g.instant then
		undo.blds = Util.copy(p.blds)
		undo.hallHp = p.hallHp
		undo.troops = undo.troops or Util.copy(p.home)
		City.instant(p)
	end
	if prod.once then
		undo.starter = p.starter
		p.starter = true
	end
	return "granted", undo
end

local function revert(p, undo, pid)
	if undo.res then
		p.res = undo.res
	end
	if undo.troops then
		p.home = undo.troops
	end
	if undo.cmds then
		p.cmds = undo.cmds
	end
	if undo.blds then
		p.blds = undo.blds
	end
	if undo.hallHp ~= nil then
		p.hallHp = undo.hallHp
	end
	if undo.starter ~= nil then
		p.starter = undo.starter
	end
	for i = #p.receipts, 1, -1 do
		if p.receipts[i] == pid then
			table.remove(p.receipts, i)
			break
		end
	end
end

-- Обработка одного чека. Возвращает decision Roblox и текст для игрока.
function Monetization.process(receipt)
	if type(receipt) ~= "table" then
		return Enum.ProductPurchaseDecision.NotProcessedYet, nil
	end
	local prod = byId[receipt.ProductId]
	if not prod then
		return Enum.ProductPurchaseDecision.NotProcessedYet, nil
	end
	local uid = receipt.PlayerId
	local p = Session.get(uid)
	local rt = Session.rtOf(uid)
	if not p or not rt then
		return Enum.ProductPurchaseDecision.NotProcessedYet, nil
	end
	if rt.noSave then
		-- без сохранения покупку нельзя зафиксировать: попросим Roblox повторить позже
		return Enum.ProductPurchaseDecision.NotProcessedYet, "Покупка отложена: сохранение сейчас недоступно"
	end
	local pid = tostring(receipt.PurchaseId)
	for _, r in ipairs(p.receipts) do
		if r == pid then
			return Enum.ProductPurchaseDecision.PurchaseGranted, nil
		end
	end
	if inFlight[uid] then
		return Enum.ProductPurchaseDecision.NotProcessedYet, nil
	end
	inFlight[uid] = true

	local how, undo = apply(p, prod)
	table.insert(p.receipts, pid)
	while #p.receipts > Monetization.MAX_RECEIPTS do
		table.remove(p.receipts, 1)
	end
	local okCall, okSave = pcall(Session.save, uid, false)
	inFlight[uid] = nil
	if not okCall or not okSave then
		revert(p, undo, pid)
		return Enum.ProductPurchaseDecision.NotProcessedYet, "Покупка отложена: повторим запись позже"
	end
	if how == "repeat" then
		return Enum.ProductPurchaseDecision.PurchaseGranted, "Набор уже был получен — вместо него начислено " .. Monetization.REPEAT_GOLD .. " золота"
	end
	return Enum.ProductPurchaseDecision.PurchaseGranted, "Покупка получена: " .. prod.name
end

function Monetization.init(notify)
	Monetization.index()
	MPS.ProcessReceipt = function(receipt)
		local decision, text = Monetization.process(receipt)
		if text then
			notify(receipt.PlayerId, text, decision == Enum.ProductPurchaseDecision.PurchaseGranted and "good" or "warn")
		end
		return decision
	end

	MPS.PromptGamePassPurchaseFinished:Connect(function(player, passId, purchased)
		if not purchased or type(Config.Vip.id) ~= "number" or Config.Vip.id <= 0 or passId ~= Config.Vip.id then
			return
		end
		local p = Session.get(player.UserId)
		if p and not p.vip then
			p.vip = true
			local saved = Session.save(player.UserId, false)
			if not saved then
				warn("[Blockdoms] VIP активирован для " .. tostring(player.UserId) .. ", но сохранение отложено")
			end
			notify(player.UserId, "VIP активирован: +25% производства, дополнительный строитель и поход", "good")
		end
	end)
end

return Monetization
