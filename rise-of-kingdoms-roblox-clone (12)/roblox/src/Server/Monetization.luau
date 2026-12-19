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
Monetization.REPEAT_GOLD = 400 -- компенсация за повторную покупку одноразового товара

function Monetization.index()
	byId = {}
	for _, prod in ipairs(Config.Products) do
		if prod.id ~= 0 then
			byId[prod.id] = prod
		end
	end
end

function Monetization.checkVip(uid)
	if Config.Vip.id == 0 then
		return false
	end
	local ok, owns = pcall(function()
		return MPS:UserOwnsGamePassAsync(uid, Config.Vip.id)
	end)
	return ok and owns == true
end

-- Применяет товар к профилю. Возвращает "granted", "repeat" или "bad".
local function apply(p, prod)
	local g = prod.grant
	if prod.once and p.starter then
		City.addRes(p, { gold = Monetization.REPEAT_GOLD })
		return "repeat"
	end
	if g.res then
		City.addRes(p, g.res)
	end
	if g.troops then
		for k, v in pairs(g.troops) do
			p.home[k] = p.home[k] + v
		end
	end
	if g.xp then
		Progress.addXp(p, g.xp)
	end
	if g.instant then
		City.instant(p)
	end
	if prod.once then
		p.starter = true
	end
	return "granted"
end

-- Обработка одного чека. Возвращает decision Roblox и текст для игрока.
function Monetization.process(receipt)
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

	local backup = Util.copy(p)
	local how = apply(p, prod)
	table.insert(p.receipts, pid)
	while #p.receipts > 100 do
		table.remove(p.receipts, 1)
	end
	local ok = Session.save(uid, false)
	if not ok then
		Session.profiles[uid] = backup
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
		if not purchased or passId ~= Config.Vip.id then
			return
		end
		local p = Session.get(player.UserId)
		if p and not p.vip then
			p.vip = true
			Session.save(player.UserId, false)
			notify(player.UserId, "VIP активирован: +25% производства, дополнительный строитель и поход", "good")
		end
	end)
end

return Monetization
