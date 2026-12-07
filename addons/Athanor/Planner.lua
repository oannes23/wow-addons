-- Planner (SPEC D-001, D-002): the cheapest expected-cost route from the current skill to a target, over the
-- pipeline's ladder (ns.LADDER, Data/Ladder.lua). Pure: no frames, no events; the caller passes a context:
--   ctx = { houses = {114, 117}, learned = {[spell] = true}, trainer = {[spell] = {skill = N}}, vendor = {[item] = copper},
--           deSkill = N or nil (Enchanting skill: disenchanting and fodder allowed), includeTrainer = bool,
--           exits = { ah114 = bool, ah117 = bool, de = bool, vendor = bool } or nil (D-017/D-022: which exits a product may
--           take; nil = all; an old `ah` key stands for every house), buyRecipes = bool (D-021), haveItem = fn(id) -> count }
local _, ns = ...

local floor, max, min, ceil, ipairs, pairs, type, format, next, setmetatable =
  math.floor, math.max, math.min, math.ceil, ipairs, pairs, type, string.format, next, setmetatable

local Planner = {}
ns.Planner = Planner

Planner.DISENCHANT = 13262
Planner.PASSES = 3       -- plan, reprice at the planned quantities (and chain, D-023), plan again; once more to settle
Planner.FIRST_GUESS = 10 -- crafts per recipe assumed on the first pass (prices at depth for ~10 crafts)
Planner.DAY_CRAFTS = 100 -- the Profit view never plans more crafts a day than this (D-006)
Planner.OPTIONS = 3      -- recipes offered per route step, the planned one included (D-014)
Planner.MAX_BUYS = 6     -- recipe items one route may buy (D-021)

function Planner.Data() return ns.LADDER end

-- Chance that one craft at skill s gives a point (reference/professions.md): 1 below yellow (orange), then linear
-- down to 0 at grey. The yellow/green rate is a prior [INFER]; the craft log (Scan.lua) collects data to fit it.
function Planner.Chance(r, s)
  if s >= r.gr then return 0 end
  if s < r.y then return 1 end
  return (r.gr - s) / (r.gr - r.y)
end

-- Colour of recipe r at skill s: "orange" | "yellow" | "green" | "grey".
function Planner.Colour(r, s)
  if s >= r.gr then return "grey" end
  if s >= r.g then return "green" end
  if s >= r.y then return "yellow" end
  return "orange"
end

-- Learn level estimate for a trainer recipe nobody has scanned yet: grey minus twice the yellow-to-grey span,
-- i.e. the orange range is assumed as long as yellow-to-grey (Classic trainers mostly fit; flagged "~" in the UI).
function Planner.EstLearn(r)
  return max(1, r.y - (r.gr - r.y))
end

-- Cost of q units from a flat ladder { units1, price1, units2, price2, ... } (cumulative units, each segment at its
-- upper price). Past the book's depth the rest is priced at the dearest point and `short` is true.
function Planner.LadderCost(lad, q)
  local cost, prev = 0, 0
  for k = 1, #lad - 1, 2 do
    local u, p = lad[k], lad[k + 1]
    local take = min(q, u) - prev
    if take > 0 then cost = cost + take * p end
    prev = u
    if q <= u then return cost, false end
  end
  return cost + (q - prev) * (lad[#lad] or 0), true
end

-- A stride-4 ladder { cum, price, item, skill, ... } (fodder, disenchant options) filtered to rows with skill <= s,
-- as a stride-2 ladder plus the first (cheapest) row's item. Row units are the differences of `cum`.
function Planner.Filter4(flat, s)
  local out, cum, prev, first = {}, 0, 0, nil
  for k = 1, #flat - 3, 4 do
    local units = flat[k] - prev
    prev = flat[k]
    if flat[k + 3] <= s and units > 0 then
      cum = cum + units
      out[#out + 1], out[#out + 2] = cum, flat[k + 1]
      first = first or flat[k + 2]
    end
  end
  return out, first
end

local function Houses(ctx) return ctx.houses or (Planner.Data() and Planner.Data().houses) or {} end

-- Segments { u, p, src, house, via } of a cumulative ladder (stride 2: AH; stride 4: fodder rows with a skill gate).
local function Segments(segs, lad, stride, src, house, skill)
  local prev = 0
  for k = 1, #lad - (stride - 1), stride do
    local units = lad[k] - prev
    prev = lad[k]
    if units > 0 and (stride == 2 or lad[k + 3] <= skill) then
      segs[#segs + 1] = { u = units, p = lad[k + 1], src = src, house = house, via = stride == 4 and lad[k + 2] or nil }
    end
  end
end

-- Every source of an item, cheapest first: AH listings at each house plus, for an enchanter, disenchant fodder.
local function Book(ctx, it)
  local segs = {}
  for _, h in ipairs(Houses(ctx)) do
    if type(it[h]) == "table" then Segments(segs, it[h], 2, "ah", h) end
    local fl = ctx.deSkill and it["f" .. h]
    if type(fl) == "table" then Segments(segs, fl, 4, "de", h, ctx.deSkill) end
  end
  table.sort(segs, function(a, b)
    if a.p ~= b.p then return a.p < b.p end
    if a.house ~= b.house then return a.house < b.house end
    return a.src < b.src
  end)
  return segs
end

-- Cumulative units at the end of each segment of `id`'s book, cheapest first: where its unit price steps up. (A
-- vendor item's AH book only adds candidate points; Value still prices it at the vendor.)
local function Breaks(ctx, id)
  local L = Planner.Data()
  local it = L and L.items[id]
  local out, cum = {}, 0
  if not it then return out end
  for _, s in ipairs(Book(ctx, it)) do
    cum = cum + s.u
    out[#out + 1] = cum
  end
  return out
end

-- Units of `id` you can buy now: everything listed (and fodder you can disenchant); unlimited at a vendor.
function Planner.Supply(ctx, id)
  local L = Planner.Data()
  local it = L and L.items[id]
  if (ctx.vendor and ctx.vendor[id]) or (it and it.v) then return math.huge end
  if not it then return 0 end
  local n = 0
  for _, s in ipairs(Book(ctx, it)) do n = n + s.u end
  return n
end

-- What buying q units of `id` takes, cheapest first. A vendor price (merchant scan, then the pipeline's list) beats
-- everything: never buy a vendor item on the AH. Otherwise one combined order book is walked cheapest first: every
-- house's AH listings plus, for an enchanter, disenchant fodder (D-002). A thin cheap source supplies what it holds
-- and the rest comes from the next one. Returns fills { { u, p, src, house, via }, ... } (src "vendor" | "ah" |
-- "de"; via = the fodder item), total cost, short (the book holds fewer than q: the rest is priced at its dearest
-- point and added to that fill), and the fill that took most units in the walk (its source is what UnitPrice names).
-- nil when nothing sells it.
function Planner.Fills(ctx, id, q)
  local L = Planner.Data()
  local it = L and L.items[id]
  q = max(1, q or 1)
  local v = (ctx.vendor and ctx.vendor[id]) or (it and it.v)
  if v then
    local f = { u = q, p = v, src = "vendor" }
    return { f }, v * q, false, f
  end
  if not it then return nil end
  local segs = Book(ctx, it)
  if #segs == 0 then return nil end
  local fills, left, cost, top = {}, q, 0, nil
  for _, s in ipairs(segs) do
    if left <= 0 then break end
    local take = min(left, s.u)
    cost, left = cost + take * s.p, left - take
    local f = { u = take, p = s.p, src = s.src, house = s.house, via = s.via }
    fills[#fills + 1] = f
    if not top or take > top.u then top = f end
  end
  local short = left > 0
  if short then -- every segment was taken whole: the rest goes to the dearest one's source
    local dear = fills[1]
    for _, f in ipairs(fills) do if f.p > dear.p then dear = f end end
    cost = cost + left * dear.p
    dear.u = dear.u + left
  end
  return fills, cost, short, top
end

-- Price per unit of `id` when buying q units (Fills). Returns unit, src (the source supplying most units), house,
-- fodder item, short.
function Planner.UnitPrice(ctx, id, q)
  local fills, cost, short, top = Planner.Fills(ctx, id, q)
  if not fills then return nil end
  if top.src == "vendor" then return top.p, "vendor" end
  return cost / max(1, q or 1), top.src, top.house, top.via, short
end

-- Is exit `k` ("ah" | "de" | "vendor") switched on (D-017)? A missing table or key reads as on.
local function ExitOn(ctx, k)
  local ex = ctx.exits
  if type(ex) ~= "table" then return true end
  if ex[k] ~= nil then return ex[k] ~= false end
  if k:match("^ah%d+$") then return ex.ah ~= false end -- an old single AH switch stands for every house (D-022)
  return true
end
Planner.ExitOn = ExitOn

-- The houses a product can be sold at: every house the ladder prices (D-022: selling follows the per-house exit
-- switches, not the buy houses of /athanor house).
local function SellHouses()
  local L = Planner.Data()
  return (L and L.houses) or { 114, 117 }
end

-- Value per unit of `qty` units of material m to the plan: ctx.matValue[m] when the route's chain sets it (D-023:
-- units the route's later steps use, at the purchase they avoid, the rest through the exits), else its exits switched
-- on (Exit).
local function MatValue(ctx, m, qty)
  local mv = ctx.matValue
  if mv and mv[m] then return mv[m] end
  return Planner.Exit(ctx, m, qty)
end

-- Value of disenchanting one unit of `it` (D-023): its expected materials (ladder y, hundredths per disenchant) each
-- at its exits switched on (Exit: the houses' AH net within their caps, then vendor), or at the chained value (D-023),
-- for `qty` disenchants. nil when the ladder has no yields for it or lacks one of its materials (older ladders: the
-- caller falls back to d<h>).
function Planner.DEValue(ctx, it, qty)
  local L = Planner.Data()
  local y = it and it.y
  if not (L and type(y) == "table" and #y >= 2) then return nil end
  qty = max(1, qty or 1)
  local v = 0
  for k = 1, #y - 1, 2 do
    local m, e = y[k], y[k + 1] / 100
    if not L.items[m] then return nil end
    v = v + e * MatValue(ctx, m, max(1, qty * e))
  end
  return v
end

-- Floor value per unit of `qty` units of an output: vendor, or (for an enchanter) disenchanting, among the exits
-- switched on (D-017). Disenchanting values the materials through their own switched-on exits (D-023), falling back
-- to the pipeline's d<h> on an older ladder. Returns value, how ("vendor" | "de" | "none": no exit left, the product
-- is worth nothing to the plan).
function Planner.Floor(ctx, it, qty)
  local v, how = 0, "none"
  if ExitOn(ctx, "vendor") then v, how = it.vs or 0, "vendor" end
  if ctx.deSkill and ExitOn(ctx, "de") then
    local d = Planner.DEValue(ctx, it, qty)
    if not d then
      for _, h in ipairs(SellHouses()) do
        local x = it["d" .. h]
        if x and (not d or x > d) then d = x end
      end
    end
    if d and d > v then v, how = d, "de" end
  end
  return v, how
end

-- AH exits of an output, best price first: { { h, a, c }, ... } (a: net per unit; c: units absorbed, D-005). A
-- bind-on-pickup output has none: the pipeline leaves a/c out (D-008). None when the AH exit is off (D-017).
local function AHExits(ctx, it)
  local ah = {}
  for _, h in ipairs(SellHouses()) do
    local a, c = it["a" .. h], it["c" .. h]
    if a and c and c > 0 and ExitOn(ctx, "ah" .. h) then ah[#ah + 1] = { h = h, a = a, c = c } end
  end
  table.sort(ah, function(x, y)
    if x.a ~= y.a then return x.a > y.a end
    return x.h < y.h
  end)
  return ah
end

-- Where `qty` units of an output go (D-005, D-016): each house's AH takes at most its demand cap (c<h>: your share of
-- a few days of sales) at its net price (a<h>), best house first while it beats the floor; every other unit goes at
-- the floor (Floor). Returns sales { { how = "ah", house = h, u, v } | { how = floorHow, u, v } }, value per unit.
-- nil when the item isn't in the ladder.
function Planner.ExitPlan(ctx, id, qty)
  local L = Planner.Data()
  local it = id and L and L.items[id]
  if not it then return nil end
  qty = max(1, qty or 1)
  local floorV, floorHow = Planner.Floor(ctx, it, qty)
  local sales, left, value = {}, qty, 0
  for _, s in ipairs(AHExits(ctx, it)) do
    if left <= 0 or s.a <= floorV then break end
    local take = min(left, s.c)
    value, left = value + take * s.a, left - take
    sales[#sales + 1] = { how = "ah", house = s.h, u = take, v = s.a }
  end
  if left > 0 then
    value = value + left * floorV
    sales[#sales + 1] = { how = floorHow, u = left, v = floorV }
  end
  return sales, value / qty
end

-- Value per unit of `qty` units of an output: the average of ExitPlan.
function Planner.Exit(ctx, id, qty)
  local _, v = Planner.ExitPlan(ctx, id, qty)
  return v or 0
end

-- Every exit of an output for display (D-016), switched on or not: { { how = "ah", house, v, cap, on }, { how = "de",
-- v, on, why = "no" (can't be disenchanted) | "enchanters" (you aren't one) }, { how = "vendor", v, on } }, and
-- whether it binds on pickup. nil when the item isn't in the ladder.
function Planner.ExitOptions(ctx, id)
  local L = Planner.Data()
  local it = id and L and L.items[id]
  if not it then return nil end
  local out = {}
  for _, h in ipairs(SellHouses()) do
    local a, c = it["a" .. h], it["c" .. h]
    if a and c and c > 0 then out[#out + 1] = { how = "ah", house = h, v = a, cap = c, on = ExitOn(ctx, "ah" .. h) } end
  end
  local d = Planner.DEValue(ctx, it, 1)
  if not d then
    for _, h in ipairs(SellHouses()) do
      local x = it["d" .. h]
      if x and (not d or x > d) then d = x end
    end
  end
  if d then
    out[#out + 1] = { how = "de", v = d, on = ExitOn(ctx, "de") and ctx.deSkill ~= nil, why = (not ctx.deSkill) and "enchanters" or nil }
  else
    out[#out + 1] = { how = "de", v = 0, on = false, why = "no" }
  end
  out[#out + 1] = { how = "vendor", v = it.vs or 0, on = ExitOn(ctx, "vendor") }
  return out, it.b ~= nil
end

-- Disenchanting as a skill-up recipe at buy house h (D-023): the fodder rows (L.dg: cumulative disenchants, the
-- item's price, item, DE skill) the crafter's skill allows, each net of its materials valued at their switched-on
-- exits (DEValue for `crafts` disenchants), cheapest first, as a stride-2 ladder; plus the cheapest row's item. A row
-- whose item has no yields is dropped. Without dg (an older ladder): the pipeline's net rows (L.de), whose materials
-- are credited at their AH buy price.
function Planner.DisenchantLadder(ctx, h, crafts)
  local L = Planner.Data()
  local g = L and L.dg and L.dg[h]
  if type(g) ~= "table" then
    local de = L and L.de and L.de[h]
    if type(de) ~= "table" then return nil end
    return Planner.Filter4(de, ctx.deSkill or 0)
  end
  local rows, prev = {}, 0
  for k = 1, #g - 3, 4 do
    local units = g[k] - prev
    prev = g[k]
    if units > 0 and g[k + 3] <= (ctx.deSkill or 0) then
      local mats = Planner.DEValue(ctx, L.items[g[k + 2]], crafts)
      if mats then rows[#rows + 1] = { u = units, p = g[k + 1] - mats, item = g[k + 2] } end
    end
  end
  table.sort(rows, function(a, b)
    if a.p ~= b.p then return a.p < b.p end
    return a.item < b.item
  end)
  local out, cum = {}, 0
  for _, r in ipairs(rows) do
    cum = cum + r.u
    out[#out + 1], out[#out + 2] = cum, r.p
  end
  return out, rows[1] and rows[1].item, rows
end

-- The cheapest buy house's Disenchant ladder for `crafts` disenchants: cost per disenchant, house, its rows (dg only).
function Planner.DisenchantBest(ctx, crafts)
  local best, house, brows
  for _, h in ipairs(Houses(ctx)) do
    local lad, _, rows = Planner.DisenchantLadder(ctx, h, crafts)
    if lad and #lad >= 2 then
      local c = Planner.LadderCost(lad, crafts)
      if not best or c / crafts < best then best, house, brows = c / crafts, h, rows end
    end
  end
  return best, house, brows
end

-- Expected materials per disenchant over `crafts` disenchants of the fodder the cheapest ladder buys, cheapest first
-- (the last row covers any rest): { [mat] = units }. nil on an older ladder (no dg rows: no fodder items to read).
function Planner.DisenchantMix(ctx, crafts)
  local L = Planner.Data()
  crafts = max(1, crafts or 1)
  local _, _, rows = Planner.DisenchantBest(ctx, crafts)
  if not rows or #rows == 0 then return nil end
  local mix, left = {}, crafts
  for i, r in ipairs(rows) do
    local take = (i == #rows) and left or min(left, r.u)
    local y = L.items[r.item].y
    for k = 1, #y - 1, 2 do mix[y[k]] = (mix[y[k]] or 0) + take * y[k + 1] / 100 / crafts end
    left = left - take
    if left <= 0 then break end
  end
  return mix
end

-- Net cost of one craft of recipe r when making `crafts` of them: reagents at their cheapest source for the whole
-- quantity, minus the output's exit. Disenchanting costs a fodder item minus its materials (L.de). nil = can't price.
function Planner.CraftCost(ctx, spell, r, crafts)
  local L = Planner.Data()
  crafts = max(1, crafts or 1)
  if spell == Planner.DISENCHANT then
    if not ctx.deSkill then return nil end
    return (Planner.DisenchantBest(ctx, crafts))
  end
  local cost = Planner.ReagentCost(ctx, r, crafts)
  if not cost then return nil end
  if r.o then cost = cost - (r.q or 1) * MatValue(ctx, r.o, (r.q or 1) * crafts) end
  return cost
end

-- Reagent cost of one craft of r when making `crafts` of them, each reagent at its cheapest source for the whole
-- quantity. nil = a reagent can't be priced.
function Planner.ReagentCost(ctx, r, crafts)
  crafts = max(1, crafts or 1)
  local cost = 0
  local rg = r.r or {}
  for k = 1, #rg - 1, 2 do
    local unit = Planner.UnitPrice(ctx, rg[k], rg[k + 1] * crafts)
    if not unit then return nil end
    cost = cost + rg[k + 1] * unit
  end
  return cost
end

-- Value of crafting r to sell, skill-ups ignored (D-006). n crafts a day earn revenue(n) - n x reagentCost(n):
-- the output fills the AH houses whose net price beats the floor, best first, each up to one day of its demand
-- (c / demandDays units), and the rest goes at the floor (vendor, or disenchant for an enchanter). Reagents are
-- bought cheapest first for n crafts. Revenue is concave and cost convex in n, so the best n is a breakpoint: 1, each
-- house's cumulative capacity / q, each reagent book step / qty, or the cap: DAY_CRAFTS, the cooldown (86400 / cd),
-- and the reagents listed now (never below one craft). Returns { spell, r, perCraft, perDay, crafts (per day),
-- clamped (DAY_CRAFTS reached), sales = { { house = h | how = "vendor"|"de", u = units }, ... }, house (the first
-- AH house used), how ("ah" when any unit goes to the AH, else the floor), bound (= some AH demand used) } or nil
-- when an input can't be priced or there is no output item (enchants).
function Planner.Value(ctx, spell, r)
  local L = Planner.Data()
  local it = r.o and L and L.items[r.o]
  if not it then return nil end
  local q = r.q or 1
  local days = L.demandDays or 3
  local floorV, floorHow = Planner.Floor(ctx, it, q)
  local ah = {}
  for _, s in ipairs(AHExits(ctx, it)) do
    if s.a > floorV then ah[#ah + 1] = { h = s.h, a = s.a, u = s.c / days } end
  end
  local rg = r.r or {}
  local supply = math.huge
  for k = 1, #rg - 1, 2 do supply = min(supply, floor(Planner.Supply(ctx, rg[k]) / rg[k + 1])) end
  local top = min(Planner.DAY_CRAFTS, max(1, supply))
  if r.cd and r.cd > 0 then top = min(top, 86400 / r.cd) end
  local function Revenue(n)
    local left, v, sales = n * q, 0, {}
    for _, s in ipairs(ah) do
      if left <= 1e-9 then break end
      local take = min(left, s.u)
      v, left = v + take * s.a, left - take
      sales[#sales + 1] = { house = s.h, u = take }
    end
    if left > 1e-9 then
      v = v + left * floorV
      sales[#sales + 1] = { how = floorHow, u = left }
    end
    return v, sales
  end
  local cands, cum = { 1, top }, 0
  for _, s in ipairs(ah) do
    cum = cum + s.u
    cands[#cands + 1] = cum / q
  end
  for k = 1, #rg - 1, 2 do
    for _, b in ipairs(Breaks(ctx, rg[k])) do cands[#cands + 1] = b / rg[k + 1] end
  end
  local best, seen = nil, {}
  for _, n in ipairs(cands) do
    n = min(n, top)
    if n > 0 and not seen[n] then
      seen[n] = true
      local unit = Planner.ReagentCost(ctx, r, n)
      if not unit then return nil end
      local rev, sales = Revenue(n)
      local profit = rev - n * unit
      if not best or profit > best.perDay + 1e-9 or (math.abs(profit - best.perDay) <= 1e-9 and n < best.crafts) then
        best = { perDay = profit, crafts = n, sales = sales }
      end
    end
  end
  local house = best.sales[1] and best.sales[1].house
  return { spell = spell, r = r, perCraft = best.perDay / best.crafts, perDay = best.perDay, crafts = best.crafts,
           clamped = best.crafts >= Planner.DAY_CRAFTS - 1e-9, sales = best.sales, house = house,
           how = house and "ah" or floorHow, bound = house ~= nil }
end

-- Today's value of one craft of r (a cooldown's craft): its output at the best exit for one craft minus its reagents
-- at one craft. Returns value, house (nil: the floor), how ("ah" | "vendor" | "de"); nil when it can't be priced.
function Planner.OneCraft(ctx, r)
  local L = Planner.Data()
  local it = r.o and L and L.items[r.o]
  local cost = it and Planner.ReagentCost(ctx, r, 1)
  if not cost then return nil end
  local q = r.q or 1
  local floorV, how = Planner.Floor(ctx, it, q)
  local best = AHExits(ctx, it)[1]
  local house
  if best and best.a > floorV then house, how = best.h, "ah" end
  return q * Planner.Exit(ctx, r.o, q) - cost, house, how
end

-- Known recipes of `prof` (ctx.learned, or learned with the profession) that make a profit, best per day first.
function Planner.Profits(ctx, prof)
  local L = Planner.Data()
  local out = {}
  if not L then return out end
  for spell, r in pairs(L.recipes) do
    if r.p == prof and r.o and ((ctx.learned and ctx.learned[spell]) or r.s == "auto") then
      local v = Planner.Value(ctx, spell, r)
      if v and v.perCraft > 0 then out[#out + 1] = v end
    end
  end
  table.sort(out, function(a, b)
    if math.abs(a.perDay - b.perDay) > 1e-9 then return a.perDay > b.perDay end
    if math.abs(a.perCraft - b.perCraft) > 1e-9 then return a.perCraft > b.perCraft end
    return a.spell < b.spell
  end)
  return out
end

-- Can recipe r be crafted at skill s? Returns ok, how ("known" | "learn" | "learn~": a trainer visit; ~ = estimated level).
function Planner.Eligible(ctx, spell, r, s)
  if spell == Planner.DISENCHANT then return ctx.deSkill ~= nil, "known" end
  if ctx.learned and ctx.learned[spell] then return true, "known" end
  if r.s == "auto" then return true, "known" end
  if ctx.bought and ctx.bought[spell] then return (r.l or 1) <= s, "buy" end -- a recipe item the route buys (D-021)
  if r.s == "trainer" and ctx.includeTrainer then
    local t = ctx.trainer and ctx.trainer[spell]
    if t and type(t.skill) == "number" then return t.skill <= s, "learn" end
    local est = Planner.EstLearn(r)
    -- A trainer of this profession was scanned up to skill `seen` and didn't list it: not a trainer recipe (DB2 can't
    -- tell trainer from quest/drop recipes without a teaching item, D-003). Above `seen`, a higher trainer may teach it.
    local seen = ctx.trainerSeen and ctx.trainerSeen[r.p]
    if seen and est <= seen then return false end
    return est <= s, "learn~"
  end
  return false
end

-- Score of one point: profit per craft counts once (a profitable recipe is good, but more crafts don't make it
-- better per point), cost is divided by the chance. Lower is better.
local function Score(cost, p)
  if cost < 0 then return cost end
  return cost / p
end

-- D-023: what the route makes for itself. From one pass's choice (points up to the first hole), every producer step
-- (Disenchant: its materials, DisenchantMix; a craft: its output) is walked from the route's end backwards against
-- the reagent demand of the steps after it: it covers min(made, still needed) units and that need is consumed, so no
-- unit is credited twice. A producer the route didn't pick (a candidate in `cands`) is credited against the demand no
-- picked producer covers, at the crafts it last priced at (`crafts`, else FIRST_GUESS); candidates are alternatives,
-- so they don't consume each other's share. Each producer's covered units are worth the purchase they avoid
-- (UnitPrice at the route's whole demand for it: the book the planner buys from; their exit value when higher), the
-- rest its switched-on exits.
-- Returns { [spell] = { [mat] = value per unit made } } for producers that cover something.
function Planner.Chain(ctx, L, cands, choice, from, to, crafts)
  local steps = {}
  for s = from, to - 1 do
    local c = choice[s]
    if not c then break end
    local last = steps[#steps]
    if last and last.spell == c.spell then
      last.crafts = last.crafts + 1 / c.p
    else
      steps[#steps + 1] = { spell = c.spell, crafts = 1 / c.p }
    end
  end
  local total = {}
  for _, st in ipairs(steps) do total[st.spell] = (total[st.spell] or 0) + st.crafts end
  local per = {}
  local function Makes(spell, n)
    if per[spell] == nil then
      local r = L.recipes[spell]
      if spell == Planner.DISENCHANT then
        per[spell] = (ctx.deSkill and Planner.DisenchantMix(ctx, n)) or false
      elseif r and r.o then
        per[spell] = { [r.o] = r.q or 1 }
      else
        per[spell] = false
      end
    end
    return per[spell]
  end
  local acc, need, made, used = {}, {}, {}, {}
  local function Credit(spell, m, prod, take)
    made[spell] = made[spell] or {}
    used[spell] = used[spell] or {}
    made[spell][m] = (made[spell][m] or 0) + prod
    used[spell][m] = (used[spell][m] or 0) + take
  end
  for i = #steps, 1, -1 do
    local st = steps[i]
    local y = Makes(st.spell, total[st.spell])
    if y then
      for m, e in pairs(y) do
        local prod = e * st.crafts
        local take = min(prod, acc[m] or 0)
        acc[m] = (acc[m] or 0) - take
        Credit(st.spell, m, prod, take)
      end
    end
    local rg = L.recipes[st.spell] and L.recipes[st.spell].r or {}
    for k = 1, #rg - 1, 2 do
      local d = rg[k + 1] * st.crafts
      acc[rg[k]] = (acc[rg[k]] or 0) + d
      need[rg[k]] = (need[rg[k]] or 0) + d
    end
  end
  if next(need) then
    for _, spell in ipairs(cands) do
      if not total[spell] then
        local n = (crafts and crafts[spell]) or Planner.FIRST_GUESS
        local y = Makes(spell, n)
        if y then
          for m, e in pairs(y) do
            if (acc[m] or 0) > 0 then Credit(spell, m, e * n, min(e * n, acc[m])) end
          end
        end
      end
    end
  end
  local val = {}
  for spell, mm in pairs(made) do
    for m, prod in pairs(mm) do
      local u = used[spell][m]
      local buy = u > 0 and prod > 0 and Planner.UnitPrice(ctx, m, need[m])
      if buy then
        -- a used unit is worth the purchase it avoids, or what selling it nets when that is more (you'd sell yours
        -- and buy the route's at the cheaper book: crediting less than the exit would make chaining a loss)
        local keep = max(buy, Planner.Exit(ctx, m, prod))
        local surplus = prod - u
        local ev = surplus > 1e-9 and Planner.Exit(ctx, m, surplus) or 0
        val[spell] = val[spell] or {}
        val[spell][m] = (u * keep + surplus * ev) / prod
      end
    end
  end
  return val
end

-- One run of D-002's per-point argmin (passes: plan, reprice at the planned quantities, plan again). Returns
-- choice[s] = { spell, p, cost, how, score } for every point with an eligible recipe; a point with none is a hole. The
-- reprice pass counts crafts only up to the first hole, where the route stops.
local function Argmin(ctx, L, cands, from, to)
  local crafts, choice, chain = {}, {}, nil
  for pass = 1, Planner.PASSES do
    if pass > 1 and ctx.chain ~= false then chain = Planner.Chain(ctx, L, cands, choice, from, to, crafts) end
    local cost = {}
    for _, spell in ipairs(cands) do
      local mv = chain and chain[spell]
      local cx = mv and setmetatable({ matValue = mv }, { __index = ctx }) or ctx
      cost[spell] = Planner.CraftCost(cx, spell, L.recipes[spell], crafts[spell] or Planner.FIRST_GUESS)
    end
    choice = {}
    local n, open = {}, true
    for s = from, to - 1 do
      local best, bestScore, bestP, bestHow
      for _, spell in ipairs(cands) do
        local r, c = L.recipes[spell], cost[spell]
        local p = c and Planner.Chance(r, s) or 0
        if p > 0 then
          local ok, how = Planner.Eligible(ctx, spell, r, s)
          if ok then
            local sc = Score(c, p)
            if not best or sc < bestScore - 1e-9 or (math.abs(sc - bestScore) <= 1e-9 and p > bestP) then
              best, bestScore, bestP, bestHow = spell, sc, p, how
            end
          end
        end
      end
      if best then
        choice[s] = { spell = best, p = bestP, cost = cost[best], how = bestHow, score = bestScore,
                      chained = chain and chain[best] }
        if open then n[best] = (n[best] or 0) + 1 / bestP end
      else
        open = false -- nothing craftable: the route stops here (the UI says why)
      end
    end
    crafts = n
  end
  return choice
end

-- What a recipe item costs this character (D-021): 0 when it is in the bags or bank (ctx.haveItem), else a vendor
-- price a merchant scan saw, else the cheapest listed unit at the buy houses (/athanor house). Returns price, src
-- ("bags" | "vendor" | "ah"), house; nil when nothing sells it.
function Planner.RecipePrice(ctx, r)
  local id = r.pi
  local L = Planner.Data()
  if not (id and L) then return nil end
  if ctx.haveItem then
    local n = ctx.haveItem(id)
    if type(n) == "number" and n > 0 then return 0, "bags" end
  end
  local v = ctx.vendor and ctx.vendor[id]
  if v then return v, "vendor" end
  local it = L.items[id]
  local best, house
  for _, h in ipairs(Houses(ctx)) do
    local lad = it and it[h]
    if type(lad) == "table" and #lad >= 2 and (not best or lad[2] < best) then best, house = lad[2], h end
  end
  if best then return best, "ah", house end
  return nil
end

local function Reach(choice, from, to)
  local s = from
  while s < to and choice[s] do s = s + 1 end
  return s
end

-- Recipe items worth buying (D-021): a greedy unlock on top of the per-point plan. For each buyable item recipe the
-- character can learn in the band, its points W are those where it beats the current choice (D-002's score), priced
-- at the crafts W takes. It pays when the money it saves on W (current cost/P minus its cost/P, below the route's
-- reach) exceeds its price, or when it carries the route past a point nothing else covers. The best is bought (longer
-- reach first, then the larger saving net of price), the choice updated, and the search repeats (MAX_BUYS). Returns
-- { [spell] = { spell, r, price, src, house } }. Mutates `choice`.
function Planner.Unlocks(ctx, prof, from, to, choice)
  local L = Planner.Data()
  local bought = {}
  if not (ctx.buyRecipes and L) then return bought end
  local pool = {}
  for spell, r in pairs(L.recipes) do
    if r.p == prof and r.s == "item" and r.pi and r.gr > from and (r.l or 1) < to
        and not (ctx.learned and ctx.learned[spell]) then
      local price, src, house = Planner.RecipePrice(ctx, r)
      if price then pool[#pool + 1] = { spell = spell, r = r, price = price, src = src, house = house } end
    end
  end
  table.sort(pool, function(a, b) return a.spell < b.spell end)
  for _ = 1, Planner.MAX_BUYS do
    local reach, best = Reach(choice, from, to), nil
    for _, c in ipairs(pool) do
      local r = c.r
      local function Wins(cost)
        local win, crafts = {}, 0
        for s = max(from, r.l or 1), min(to, r.gr) - 1 do
          local p = Planner.Chance(r, s)
          if p > 0 then
            local cur = choice[s]
            if not cur or Score(cost, p) < cur.score - 1e-9 then
              win[s] = p
              crafts = crafts + 1 / p
            end
          end
        end
        return win, crafts
      end
      local cost = not bought[c.spell] and Planner.CraftCost(ctx, c.spell, r, Planner.FIRST_GUESS)
      if cost then
        local win, crafts = Wins(cost)
        local again = crafts > 0 and Planner.CraftCost(ctx, c.spell, r, crafts)
        if again then
          cost = again
          win = Wins(cost)
        end
        local after = reach
        while after < to and (choice[after] or win[after]) do after = after + 1 end
        local saved = 0
        for s, p in pairs(win) do
          if s < reach then saved = saved + choice[s].cost / choice[s].p - cost / p end
        end
        local gain = saved - c.price
        if after > reach or gain > 1e-9 then
          if not best or after > best.after or (after == best.after and gain > best.gain + 1e-9) then
            best = { c = c, win = win, cost = cost, after = after, gain = gain }
          end
        end
      end
    end
    if not best then break end
    bought[best.c.spell] = best.c
    for s, p in pairs(best.win) do
      choice[s] = { spell = best.c.spell, p = p, cost = best.cost, how = "buy", score = Score(best.cost, p) }
    end
  end
  return bought
end

-- The route for profession `prof` from skill `from` to `to` (exclusive). Returns steps:
--   { spell, r, from, to, crafts, cost, colour (at the step's start), how,
--     recipe = { item, price, src, house } (the step that buys a recipe item, D-021), recipeShare (its price share) }
-- and totals { crafts, cost (recipe prices included), reached, recipes = { bought entries } }.
function Planner.Plan(ctx, prof, from, to)
  local L = Planner.Data()
  local steps, totals = {}, { crafts = 0, cost = 0, recipes = {} }
  if not L or not from or not to or from >= to then return steps, totals end
  local cands = {}
  for spell, r in pairs(L.recipes) do
    if r.p == prof and r.gr > from then cands[#cands + 1] = spell end
  end
  table.sort(cands) -- deterministic ties
  local choice = Argmin(ctx, L, cands, from, to)
  local bought = Planner.Unlocks(ctx, prof, from, to, choice)
  if next(bought) then
    choice = Argmin(setmetatable({ bought = bought }, { __index = ctx }), L, cands, from, to)
  end
  for s = from, to - 1 do
    local c = choice[s]
    if not c then break end
    local last = steps[#steps]
    if last and last.spell == c.spell then
      last.to = s + 1
    else
      last = { spell = c.spell, r = L.recipes[c.spell], from = s, to = s + 1, crafts = 0, cost = 0, how = c.how,
               colour = Planner.Colour(L.recipes[c.spell], s), chained = c.chained }
      steps[#steps + 1] = last
    end
    last.crafts = last.crafts + 1 / c.p
    last.cost = last.cost + c.cost / c.p
  end
  -- D-021: each bought recipe's price is spread over the points it wins in the final route, so the steps' costs per
  -- point and the total include it once. A recipe that ends up winning no point isn't bought.
  local wins = {}
  for _, st in ipairs(steps) do
    if bought[st.spell] then wins[st.spell] = (wins[st.spell] or 0) + st.to - st.from end
  end
  for _, st in ipairs(steps) do
    local b = bought[st.spell]
    if b then
      local share = b.price * (st.to - st.from) / wins[st.spell]
      st.cost, st.recipeShare, st.recipeWins = st.cost + share, share, wins[st.spell]
      if not b.listed then
        b.listed = true
        st.recipe = { item = b.r.pi, price = b.price, src = b.src, house = b.house }
        totals.recipes[#totals.recipes + 1] = b
      end
    end
  end
  for _, st in ipairs(steps) do
    totals.crafts = totals.crafts + st.crafts
    totals.cost = totals.cost + st.cost
  end
  totals.reached = (#steps > 0) and steps[#steps].to or from
  return steps, totals
end

-- Is recipe r missing for this character (D-018)? nil when known (learned, learned with the profession, Disenchant for
-- an enchanter). Otherwise { kind = "trainer" | "item" | "other", learn = skill to learn it (nil: unknown), exact =
-- the learn skill is from a trainer scan or the recipe item, cost = trainer fee (scan), item = recipe item (ladder pi) }.
-- "other": a trainer recipe a scanned trainer didn't list (a quest or drop, D-003).
function Planner.Missing(ctx, spell, r)
  if spell == Planner.DISENCHANT then return nil end
  if (ctx.learned and ctx.learned[spell]) or r.s == "auto" then return nil end
  if r.s == "item" then
    return { kind = "item", learn = r.l or 1, exact = r.l ~= nil, item = r.pi }
  end
  local t = ctx.trainer and ctx.trainer[spell]
  if t and type(t.skill) == "number" then
    return { kind = "trainer", learn = t.skill, exact = true, cost = type(t.cost) == "number" and t.cost or nil }
  end
  local est = Planner.EstLearn(r)
  local seen = ctx.trainerSeen and ctx.trainerSeen[r.p]
  if seen and est <= seen then return { kind = "other", learn = r.l } end
  return { kind = "trainer", learn = est, exact = false }
end

-- The recipe item of an item-taught recipe and where to buy it (D-018): { item, name, houses = { { house, unit,
-- listed } } (each buying house that lists it: cheapest unit and units listed), vendor = copper (a merchant scan saw it
-- sold) }. nil for recipes without one.
function Planner.RecipeItem(ctx, r)
  local L = Planner.Data()
  local id = r.pi
  if not (id and L) then return nil end
  local it = L.items[id]
  local out = { item = id, name = it and it.n, houses = {}, vendor = ctx.vendor and ctx.vendor[id] }
  for _, h in ipairs(Houses(ctx)) do
    local lad = it and it[h]
    if type(lad) == "table" and #lad >= 2 then
      out.houses[#out.houses + 1] = { house = h, unit = lad[2], listed = lad[#lad - 1] }
    end
  end
  return out
end

-- Options for a route step (D-014): every recipe of `prof` craftable (Eligible) or missing but learnable (Missing:
-- an item recipe, or a trainer recipe while trainer recipes are off) at some non-grey point of [st.from, st.to). Each
-- is priced once at the crafts its covered points take, and scored by expected money per point over them. The planned
-- recipe always stays, with the route's own figure. Returns up to `k` (default OPTIONS), cheapest first:
--   { spell, r, perPt, from, to (its covered span), points, crafts, how = "known" | "learn" | "learn~" | "missing",
--     missing = Missing() or nil, planned = bool }
function Planner.Options(ctx, prof, st, k)
  local L = Planner.Data()
  local out = {}
  if not (L and st) then return out end
  k = k or Planner.OPTIONS
  for spell, r in pairs(L.recipes) do
    if r.p == prof and r.gr > st.from and (spell ~= Planner.DISENCHANT or ctx.deSkill) then
      local miss = Planner.Missing(ctx, spell, r)
      local ps, crafts, first, last, how = {}, 0, nil, nil, nil
      for s = st.from, st.to - 1 do
        local p = Planner.Chance(r, s)
        if p > 0 then
          local ok, h = Planner.Eligible(ctx, spell, r, s)
          if not ok and miss and miss.kind ~= "other" and (miss.learn or math.huge) <= s then ok, h = true, "missing" end
          if ok then
            ps[#ps + 1] = p
            crafts = crafts + 1 / p
            first, last, how = first or s, s, how or h
          end
        end
      end
      if #ps > 0 then
        local c = Planner.CraftCost(ctx, spell, r, crafts)
        if c then
          local total = 0
          for _, p in ipairs(ps) do total = total + c / p end
          local o = { spell = spell, r = r, perPt = total / #ps, from = first, to = last + 1, points = #ps, crafts = crafts,
                      how = how, missing = miss, planned = spell == st.spell }
          if o.planned then
            o.perPt = st.cost / max(1, st.to - st.from)
            o.from, o.to, o.points, o.crafts, o.how = st.from, st.to, st.to - st.from, st.crafts, st.how
          end
          out[#out + 1] = o
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if math.abs(a.perPt - b.perPt) > 1e-9 then return a.perPt < b.perPt end
    if a.points ~= b.points then return a.points > b.points end
    return a.spell < b.spell
  end)
  local top, hasPlanned = {}, false
  for i = 1, min(k, #out) do
    top[i] = out[i]
    hasPlanned = hasPlanned or out[i].planned
  end
  if not hasPlanned then
    for i = k + 1, #out do
      if out[i].planned then
        top[min(k, #top + 1)] = out[i]
        table.sort(top, function(a, b) return a.perPt < b.perPt end)
        break
      end
    end
  end
  return top
end

-- What to buy for a step: per reagent, units needed (ceil of crafts x qty) minus what `have(id)` still covers after
-- earlier steps took theirs (`used` carries that across steps). Returns { {id, need, buy, unit, src, house, via} }.
function Planner.Shopping(ctx, st, have, used)
  local out = {}
  if st.spell == Planner.DISENCHANT then return out end
  local rg = st.r.r or {}
  local n = ceil(st.crafts - 1e-9)
  for k = 1, #rg - 1, 2 do
    local id, q = rg[k], rg[k + 1]
    local need = n * q
    local own = max(0, (have and have(id) or 0) - (used[id] or 0))
    local take = min(own, need)
    used[id] = (used[id] or 0) + take
    local buy = need - take
    local unit, src, house, via = Planner.UnitPrice(ctx, id, max(1, buy))
    out[#out + 1] = { id = id, need = need, buy = buy, unit = unit, src = src, house = house, via = via }
  end
  return out
end

-- Money text: 1g 23s, 45s 6c, 7c; negative with a leading minus.
function Planner.Money(c)
  c = floor((c or 0) + 0.5)
  local neg = c < 0
  if neg then c = -c end
  local g, s, cp = floor(c / 10000), floor(c / 100) % 100, c % 100
  local t
  if g > 0 then t = s > 0 and format("%dg %ds", g, s) or format("%dg", g)
  elseif s > 0 then t = cp > 0 and format("%ds %dc", s, cp) or format("%ds", s)
  else t = format("%dc", cp) end
  return (neg and "-" or "") .. t
end
