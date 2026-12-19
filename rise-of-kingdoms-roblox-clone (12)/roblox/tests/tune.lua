--[[
	Подбор баланса боя: печатает длительность и потери ключевых сценариев при разных BattleK.
	Запуск из папки roblox/:  lua5.4 tests/tune.lua
]]
local cache = {}
local function readFile(p) local f = assert(io.open(p, "r")); local s = f:read("a"); f:close(); return s end
local function toLua(src)
	return (src:gsub("([%w_%.%[%]\"']+)%s*([%+%-%*/])=%s*([^\n]-)%s*\n", function(l, op, r) return l .. " = " .. l .. " " .. op .. " (" .. r .. ")\n" end))
end
local loadModule
local function proxy(dir)
	return setmetatable({}, { __index = function(_, k)
		if k == "WaitForChild" then return function(_, n) return { __path = dir .. n .. ".luau" } end end
		return { __path = dir .. k .. ".luau" }
	end })
end
loadModule = function(path)
	if cache[path] then return cache[path].value end
	local env = setmetatable({}, { __index = _G })
	env.script = { Parent = proxy(path:match("^(.*/)")) }
	env.require = function(o) return loadModule(o.__path) end
	env.Random = { new = function() return { NextNumber = function() return math.random() end, NextInteger = function(_, a, b) return math.random(a, b) end } end }
	local chunk = assert(load(toLua(readFile(path)), "@" .. path, "t", env))
	cache[path] = { value = true }
	cache[path].value = chunk()
	return cache[path].value
end

local Config = loadModule("src/Shared/Config.luau")
local Battle = loadModule("src/Shared/Battle.luau")

local function army(inf, arc, cav, siege) return { inf = inf or 0, arc = arc or 0, cav = cav or 0, siege = siege or 0 } end
local function part(t, m) return { troops = t, mulAtk = m or 1, mulTaken = 1, wallMul = 1 } end
local function sim(A, B, wall, limit, tower)
	local o, t = { wall = wall or 0, tower = tower or 0 }, 0
	while t < limit do
		if Battle.count(Battle.comp(A)) <= 0.5 or Battle.count(Battle.comp(B)) <= 0.5 then break end
		o.wall = Battle.step(A, B, 0.25, o).wall
		t = t + 0.25
	end
	return t, Battle.count(Battle.comp(A)), Battle.count(Battle.comp(B)), o.wall
end

local mix275 = function() return army(110, 82, 41, 41) end
local function scenarios()
	local out = {}
	local c1 = { troops = army(20, 12, 8), mulAtk = 1, mulTaken = 1, wallMul = 1 }
	local t, a, b, w = sim({ part(army(275)) }, { c1 }, 600, 300)
	out.camp = string.format("%5.1fс потери %4.1f%% %s", t, 100 * (1 - a / 275), (b <= 0.5 and w <= 0.5) and "победа" or "ничья")
	local fortT = Config.fortTroops(1, 1)
	local fort = { troops = army(fortT * 0.35, fortT * 0.25, fortT * 0.2, fortT * 0.2), mulAtk = 1, mulTaken = 1, wallMul = 1 }
	local A = { part(mix275()), part(mix275()), part(mix275()) }
	t, a, b, w = sim(A, { fort }, Config.fortWall(1, 1), Config.Limit.fort, Config.fortTower(1))
	out.fort = string.format("%5.1fс потери %4.1f%% %s", t, 100 * (1 - a / 825), (b <= 0.5 and w <= 0.5) and "победа" or "ничья")
	t, a, b = sim({ part(mix275()) }, { part(mix275()) }, 0, 300)
	out.pvp = string.format("%5.1fс остаток %3.0f / %3.0f", t, a, b)
	t, a, b = sim({ part(army(48, 36, 24, 12)) }, { part(army(100)) }, 0, 300)
	out.raid = string.format("%5.1fс налётчики %3.0f защита %3.0f", t, a, b)
	return out
end

for _, k in ipairs({ 0.04, 0.06, 0.08, 0.1, 0.15 }) do
	Config.BattleK = k
	local s = scenarios()
	print(string.format("K=%.2f | лагерь: %s | цитадель: %s", k, s.camp, s.fort))
	print(string.format("        | PvP: %s | налёт: %s", s.pvp, s.raid))
end
