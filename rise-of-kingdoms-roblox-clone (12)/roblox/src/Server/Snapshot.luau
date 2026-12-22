--[[
	Blockdoms — снимки состояния для клиентов (ServerScriptService/Server/Snapshot).
	world() — общий мир (одинаков для всех): города, войны, цитадель, лагеря, ресурсы, походы, налёты.
	me(p)   — личные данные игрока: ресурсы, войска, командиры, задания, альянс, защита.
	moves() — позиции походов и налётов (5 раз в секунду) для плавного движения у клиента.
]]
local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local City = require(Shared:WaitForChild("City"))
local Util = require(Shared:WaitForChild("Util"))
local Battle = require(Shared:WaitForChild("Battle"))
local Session = require(script.Parent:WaitForChild("Session"))
local Social = require(script.Parent:WaitForChild("Social"))
local Territory = require(script.Parent:WaitForChild("Territory"))
local AllianceTerritory = require(script.Parent:WaitForChild("AllianceTerritory"))
local Altars = require(script.Parent:WaitForChild("Altars"))
local FieldBattles = require(script.Parent:WaitForChild("FieldBattles"))
local Gates = require(script.Parent:WaitForChild("Gates"))
local Match = require(script.Parent:WaitForChild("Match"))

local Snapshot = {}

local function round(v)
	return math.floor((v or 0) + 0.5)
end

local function ints(t)
	return { inf = round(t.inf), arc = round(t.arc), cav = round(t.cav), siege = round(t.siege) }
end

local CMD_NAME = {}
for _, c in ipairs(Config.Commanders) do
	CMD_NAME[c.id] = c
end

-- Регионы для клиента: владелец, альянс, крепость региона (post/region), время возрождения
function Snapshot.regions()
	local S = Match.S
	local out = {}
	for _, r in ipairs(Territory.list()) do
		local rt = r.owner ~= 0 and Session.rtOf(r.owner) or nil
		local al = r.ally ~= 0 and Social.alliances[r.ally] or nil
		local post = Territory.postIn(r.id)
		local respawn = Territory.respawnAt[r.id]
		table.insert(out, {
			id = r.id,
			cx = r.cx,
			cz = r.cz,
			owner = r.owner,
			ally = r.ally,
			ownerName = r.owner == 0 and "" or (rt and rt.name or "игрок"),
			ownerColor = rt and rt.color or 0,
			allyTag = al and al.tag or "",
			postId = post and post.id or 0,
			postAlive = post ~= nil,
			respawnIn = respawn and math.max(0, math.floor(respawn - S.t)) or 0,
		})
	end
	return out
end

function Snapshot.world()
	local S = Match.S
	local w = {
		t = round(S.t),
		wl = S.wl,
		mapProfile = S.map and S.map.profile or "classic",
		provinces = S.map and S.map.provinces or {},
		cities = {},
		camps = {},
		nodes = {},
		marches = {},
		raids = {},
		battles = {},
		wars = Match.warList(),
		regions = Snapshot.regions(),
		allyWars = Social.worldWars(),
		posts = #Territory.alivePosts(),
		fort = nil,
		ev = nil,
		nextRaid = Match.raidEta(),
	}
	if S.event then
		w.ev = { key = S.event.key, name = S.event.name, text = S.event.text, left = round(S.event.left) }
	end

	-- кто с кем воюет — для подписей городов
	local enemies = {}
	for _, war in ipairs(S.wars) do
		enemies[war.a] = enemies[war.a] or {}
		enemies[war.b] = enemies[war.b] or {}
		table.insert(enemies[war.a], war.b)
		table.insert(enemies[war.b], war.a)
	end

	for _, p in ipairs(Session.online()) do
		local rt = Session.rtOf(p.uid)
		local pl = Session.plots[rt.plot]
		local blds = {}
		for _, b in ipairs(p.blds) do
			local q = {}
			for i, it in ipairs(b.q) do
				if i <= 3 then
					q[#q + 1] = { k = it.k, n = it.n, left = round(it.left) }
				end
			end
			blds[#blds + 1] = { t = b.t, s = b.s, lv = b.lv, to = b.to, left = math.floor((b.left or 0) * 10 + 0.5) / 10, qn = #b.q, q = q }
		end
		local al = Social.info(p.uid)
		table.insert(w.cities, {
			uid = p.uid,
			name = rt.name,
			x = pl.x,
			z = pl.z,
			provinceId = pl.provinceId,
			provinceName = pl.provinceName,
			townName = pl.townName,
			color = rt.color,
			vip = p.vip,
			hall = City.hall(p),
			hallHp = round(p.hallHp),
			hallMax = Config.hallHp(City.hall(p)),
			wall = City.wallLv(p),
			wallHp = round(p.wallHp),
			wallMax = Config.wallHp(City.wallLv(p)),
			tower = City.towerLv(p),
			tag = al and al.tag or "",
			allyId = al and al.id or 0,
			score = round(p.score),
			protected = os.time() < (p.protectUntil or 0),
			enemies = enemies[p.uid] or {},
			blds = blds,
		})
	end

	for _, c in ipairs(S.camps) do
		table.insert(w.camps, { id = c.id, lv = c.lv, n = round(Battle.count(c.troops)), wall = round(c.wall), wallMax = round(c.wallMax), x = c.x, z = c.z, post = c.post == true, region = c.region or 0 })
	end
	if S.fort then
		local f = S.fort
		w.fort = { id = f.id, lv = f.lv, n = round(Battle.count(f.troops)), max = round(Battle.count(f.init)), wall = round(f.wall), wallMax = round(f.wallMax), tower = round(f.tower), x = f.x, z = f.z }
	end
	for _, nd in ipairs(S.nodes) do
		table.insert(w.nodes, {
			id = nd.id,
			t = nd.t,
			tier = nd.tier or "common",
			rateMul = nd.rateMul or 1,
			a = round(nd.a),
			m = round(nd.m),
			x = nd.x,
			z = nd.z,
		})
	end
	for _, m in ipairs(S.marches) do
		local rt = Session.rtOf(m.uid)
		local def = CMD_NAME[m.cmd]
		table.insert(w.marches, {
			id = m.id,
			uid = m.uid,
			owner = rt and rt.name or "",
			color = rt and rt.color or 1,
			cmd = m.cmd,
			cn = def and def.name or "",
			st = m.st,
			kind = m.kind,
			tid = m.tid,
			n = round(Battle.count(m.troops)),
			tr = ints(m.troops),
			cargo = m.cargo and {
				food = round(m.cargo.food or 0),
				wood = round(m.cargo.wood or 0),
				stone = round(m.cargo.stone or 0),
				gold = round(m.cargo.gold or 0),
			} or nil,
			x = m.x,
			z = m.z,
			skill = m.skillId,
			free = Match.isMarchAvailable(m),
			redirectable = Match.canRedirectMarch(m),
			fieldBattleId = m.fieldBattleId,
			siegeFlagId = m.siegeFlagId,
			siegeHqId = m.siegeHqId,
			interceptId = m.interceptId,
			reinforceBattleId = m.reinforceBattleId,
			altarId = m.altarId,
		})
	end
	for _, r in ipairs(S.raids) do
		if not r.dead then
			table.insert(w.raids, { id = r.id, uid = r.uid, n = round(Battle.count(r.troops)), tr = ints(r.troops), x = r.x, z = r.z, st = r.st })
		end
	end
	for _, b in ipairs(S.battles) do
		table.insert(w.battles, { id = b.id, kind = b.kind, key = b.key, x = b.x, z = b.z, a = #b.A, b = #b.B })
	end
	local terrSnap = AllianceTerritory.snapshot()
	w.hqs = terrSnap.hqs
	w.flags = terrSnap.flags
	w.allyNodes = terrSnap.allyNodes
	w.altars = Altars.snapshot()
	w.fieldBattles = FieldBattles.snapshot()
	w.gates = Gates.snapshot()
	return w
end

function Snapshot.moves()
	local S = Match.S
	local out = {}
	for _, m in ipairs(S.marches) do
		out[#out + 1] = { id = m.id, x = round(m.x * 10) / 10, z = round(m.z * 10) / 10, st = m.st }
	end
	for _, r in ipairs(S.raids) do
		if not r.dead then
			out[#out + 1] = { id = r.id, r = true, x = round(r.x * 10) / 10, z = round(r.z * 10) / 10, st = r.st }
		end
	end
	return out
end

function Snapshot.me(p)
	local rt = Session.rtOf(p.uid)
	local rates = City.rates(p)
	-- бонус территорий (свои + регионы альянса) показывается прямо в скорости производства
	local terr = Territory.bonusFor(p.uid, Social.allyOf(p.uid))
	local res, rate = {}, {}
	for _, k in ipairs(Config.Res) do
		res[k] = round(p.res[k])
		rate[k] = math.floor(rates[k] * terr.mult * 10 + 0.5) / 10
	end
	local cmds = {}
	for _, c in ipairs(Config.Commanders) do
		local st = p.cmds[c.id]
		cmds[#cmds + 1] = {
			id = c.id,
			name = c.name,
			title = c.title,
			spec = c.spec,
			skill = c.skill,
			color = c.color,
			lv = st.lv,
			xp = round(st.xp),
			need = Config.xpNeed(st.lv),
			busy = Match.busy(p.uid, c.id),
		}
	end
	local quests = {}
	for i, q in ipairs(p.quests.list) do
		quests[i] = { key = q.key, text = q.text, target = q.target, p = math.min(q.target, math.floor(q.p)), claimed = q.claimed, reward = q.reward }
	end
	local tut = Config.Tutorial[p.tut]
	local al = Social.info(p.uid)
	local allyId = al and al.id or 0
	local allyStrategy = nil
	if allyId ~= 0 and AllianceTerritory.getTreasury then
		local tr = AllianceTerritory.getTreasury(allyId)
		local ab = Altars.bonusFor and Altars.bonusFor(allyId) or {}
		local recent = {}
		local srcLog = tr.log or {}
		for i = math.max(1, #srcLog - 7), #srcLog do
			recent[#recent + 1] = srcLog[i]
		end
		allyStrategy = {
			role = al.role or "member",
			officers = al.officers or {},
			maxMembers = al.max or (Config.AllyMaxMembers or 15),
			memberCount = al.n or 1,
			treasury = { food = tr.food or 0, wood = tr.wood or 0, stone = tr.stone or 0, gold = tr.gold or 0 },
			log = recent,
			flags = AllianceTerritory.flagsOf and #AllianceTerritory.flagsOf(allyId) or 0,
			flagLimit = AllianceTerritory.flagLimit and AllianceTerritory.flagLimit(al.n or 1) or 0,
			altars = {
				gather = math.floor((ab.gather or 0) * 100 + 0.5),
				atk = math.floor((ab.atk or 0) * 100 + 0.5),
				def = math.floor((ab.def or 0) * 100 + 0.5),
				prod = math.floor((ab.prod or 0) * 100 + 0.5),
			},
		}
	end
	return {
		uid = p.uid,
		name = rt.name,
		color = rt.color,
		res = res,
		rate = rate,
		cap = City.cap(p),
		home = ints(p.home),
		wounded = ints(p.wounded),
		hall = City.hall(p),
		hallHp = round(p.hallHp),
		hallMax = Config.hallHp(City.hall(p)),
		cmds = cmds,
		slots = City.slots(p),
		builders = City.builders(p),
		busy = City.busyCount(p),
		score = round(p.score),
		best = round(math.max(p.best or 0, p.score)),
		vip = p.vip,
		stats = p.stats,
		tut = p.tutDone and 0 or p.tut,
		tutTotal = #Config.Tutorial,
		tutText = (not p.tutDone and tut) and tut.text or nil,
		intro = p.intro,
		quests = quests,
		login = { streak = p.login.streak, today = p.login.day == Util.dayNum() },
		ally = al,
		allyStrategy = allyStrategy,
		allies = Social.list(),
		starter = p.starter,
		noSave = rt.noSave,
		protect = math.max(0, (p.protectUntil or 0) - os.time()),
		invites = Social.invitesOf(p.uid),
		allyWars = al and Social.warsOf(al.id) or {},
		territory = {
			mult = terr.mult,
			regions = terr.regions,
			own = terr.own,
			ally = terr.ally,
			capped = terr.capped,
			pct = math.floor((terr.mult - 1) * 100 + 0.5),
			maxPct = math.floor(Territory.MAX_BONUS * 100 + 0.5),
			captures = p.stats.regionsTaken or 0,
			allyRegions = al and Territory.ofAlliance(al.id) or 0,
		},
		raidEta = Match.raidEta(),
	}
end

return Snapshot
