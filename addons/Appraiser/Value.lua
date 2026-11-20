-- Valuation (SPEC "Valuation", D-001 to D-003): the best exit for q units of an item, from the pipeline's exit
-- components (ns.VALUES, Data/Values.lua) and client facts the caller passes (bound, Enchanting skill). Pure except
-- Value.ClientSell (a fallback vendor price for items the data file doesn't list).
local _, ns = ...

local type, tonumber, ipairs, floor, max, min, format, sort = type, tonumber, ipairs, math.floor, math.max, math.min, string.format, table.sort

local Value = {}
ns.Value = Value

Value.HOUSES = { 114, 117 }
Value.HOUSE = { [114] = "Horde", [117] = "Blackwater" }
Value.MIN_GAIN, Value.MIN_PCT = 50, 0.10 -- the AH must beat the all-floor value of a stack by 50c and 10 % (D-005)
Value.FLAG_BOP, Value.FLAG_QUEST, Value.FLAG_NODIS = 1, 2, 4
-- The per-post deposit rule (D-009), from the data file (`post`) when it has one: deposit = max(min, vendor x rate x
-- hours x units), lost when the post doesn't sell; sellThrough is the share of posts that sell. The measured value
-- lives in the (private) data file, per house; 0.5 here is only a placeholder for files without `post`.
Value.POST = { min = 100, hours = 24, sellThrough = 0.5, rate = { [114] = 0.025, [117] = 0.125 } }
Value.BE_MAX = 0.60 -- a break-even sell-through above this isn't worth showing (D-010; steals' p_max)

-- Game values pass through these first (P-017): a secret is never compared, concatenated or used as a key.
function Value.Num(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "number" then return v end
  return nil
end

function Value.Str(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "string" then return v end
  return nil
end

function Value.Bool(v)
  if issecretvalue and issecretvalue(v) then return nil end
  return v == true
end

function Value.Has(flags, bit) return floor((flags or 0) / bit) % 2 == 1 end

local function Split(s, sep)
  local out, i = {}, 1
  while true do
    local j = s:find(sep, i, true)
    if not j then out[#out + 1] = s:sub(i) return out end
    out[#out + 1] = s:sub(i, j - 1)
    i = j + 1
  end
end

local cache, cacheOf = {}, nil
-- { v = vendor, f = flags, k = DE skill, h = { [house] = { a, c, d, s } } } or nil (not in the data file).
-- s = sale net of the cut only (absent in the file when it equals a); c may come without a (D-010).
function Value.Decode(id)
  local V = ns.VALUES
  if type(id) ~= "number" or not (V and type(V.items) == "table") then return nil end
  if cacheOf ~= V then cache, cacheOf = {}, V end
  local hit = cache[id]
  if hit ~= nil then return hit or nil end
  local s, out = V.items[id], false
  if type(s) == "string" then
    local parts = Split(s, "|")
    local head = Split(parts[1], ",")
    out = { v = tonumber(head[1]) or 0, f = tonumber(head[2]) or 0, k = tonumber(head[3]), h = {} }
    for i, h in ipairs(V.houses or Value.HOUSES) do
      local p = parts[i + 1]
      if p then
        local x = Split(p, ",")
        local a, c, d, sn = tonumber(x[1]), tonumber(x[2]), tonumber(x[3]), tonumber(x[4])
        if a or c or d then out.h[h] = { a = a, c = c, d = d, s = sn or a } end
      end
    end
  end
  cache[id] = out
  return out or nil
end

-- Impure fallback: the client's sell price (C_Item.GetItemInfo 11th return; P-011: an upper bound at worst).
function Value.ClientSell(id)
  if not (C_Item and C_Item.GetItemInfo) then return nil end
  local ok, _, _, _, _, _, _, _, _, _, _, sell = pcall(C_Item.GetItemInfo, id)
  return ok and Value.Num(sell) or nil
end

-- Decoded facts, or a vendor-only record from the client for items the data file doesn't list.
function Value.Facts(id)
  local it = Value.Decode(id)
  if it then return it end
  local sell = type(id) == "number" and Value.ClientSell(id)
  if sell and sell > 0 then return { v = sell, f = 0, h = {}, client = true } end
  return nil
end

local function Post()
  return (ns.VALUES and type(ns.VALUES.post) == "table" and ns.VALUES.post) or Value.POST
end

-- The share of a house's listings that sell (D-010): per house from the data file (the owner's own invoices); an
-- older file's single number, or the placeholder.
function Value.SellThrough(house)
  local st = Post().sellThrough
  if type(st) == "table" then st = st[house] end
  return type(st) == "number" and st or Value.POST.sellThrough
end

-- Copper deposit of one unit listed for the standard hours at `house` (the pipeline's deposit(): truncated).
function Value.UnitDeposit(vendor, house)
  local P = Post()
  local rate = (type(P.rate) == "table" and P.rate[house]) or Value.POST.rate[house] or Value.POST.rate[114]
  return floor((vendor or 0) * rate * (P.hours or 24))
end

-- Copper a post of n units at `house` loses on average to the 1s deposit minimum, beyond the per-unit deposits the
-- pipeline already took off `a` (deposit_cost_per_sale: deposit x (1 - p) / p). 0 for posts above the minimum.
-- p: the house's sell-through unless given.
function Value.PostSurcharge(vendor, house, n, p)
  local P = Post()
  p = p or Value.SellThrough(house)
  if not (p and p > 0) then return 0 end
  local perUnit = Value.UnitDeposit(vendor, house)
  local gap = (P.min or 100) - perUnit * n
  if gap <= 0 then return 0 end
  return gap * (1 - p) / p
end

local function Houses(ctx)
  return (ctx and ctx.houses) or (ns.VALUES and ns.VALUES.houses) or Value.HOUSES
end

-- AH exit per unit at `house` for facts `it` at sell-through p: the sale net of the cut minus the deposits lost before a
-- sale (the pipeline's demand.ah_net, re-derived from s). nil when nothing is left.
function Value.AhAt(it, house, p)
  local x = it.h[house]
  if not (x and x.s and p and p > 0) then return nil end
  local a = floor(x.s - Value.UnitDeposit(it.v, house) * (1 - p) / p + 0.5)
  return a >= 1 and a or nil
end

-- Total value of q units and how it's realised. ctx = { deSkill = n | nil, bound = bool, noVendor = bool, houses = {...},
-- p = { [house] = sell-through } (what-if: those houses' exits re-derived at that sell-through, D-010) }.
-- Returns total, e: e.kind "ah" | "de" | "vendor" | "none" (the first unit's exit), e.house, e.unit (first unit's
-- price), e.floor / e.floorKind / e.floorHouse (where units past the AH caps go), e.ahUnits, and e.deNote (best DE
-- value per unit when you can't disenchant it: no skill, or not enough).
function Value.Exit(id, q, ctx)
  ctx = ctx or {}
  q = max(1, floor(q or 1))
  local it = Value.Facts(id)
  local e = { kind = "none", unit = 0, floor = 0, floorKind = "none", ahUnits = 0 }
  if not it then return 0, e end
  local hs = Houses(ctx)
  local deBest, deHouse
  for _, h in ipairs(hs) do
    local x = it.h[h]
    if x and x.d and x.d > 0 and (not deBest or x.d > deBest) then deBest, deHouse = x.d, h end
  end
  local vend = (not ctx.noVendor) and it.v or 0 -- noVendor: the client says a vendor won't buy it (hasNoValue)
  local floorV, floorKind, floorHouse = vend, vend > 0 and "vendor" or "none", nil
  local canDE = deBest and type(ctx.deSkill) == "number" and ctx.deSkill >= (it.k or 1)
  if canDE and deBest > floorV then floorV, floorKind, floorHouse = deBest, "de", deHouse end
  if deBest and not canDE and deBest > floorV then e.deNote, e.deHouse = deBest, deHouse end -- worth knowing only if it beats vendor
  local segs = {}
  if not ctx.bound and not Value.Has(it.f, Value.FLAG_BOP) then
    for _, h in ipairs(hs) do
      local x, pw = it.h[h], ctx.p and ctx.p[h]
      local a = x and (pw and Value.AhAt(it, h, pw) or (not pw and x.a))
      if a and a > floorV and (x.c or 1) > 0 then segs[#segs + 1] = { a = a, c = x.c or 1, h = h, p = pw } end
    end
  end
  sort(segs, function(p, r)
    if p.a ~= r.a then return p.a > r.a end
    return p.h < r.h
  end)
  local left, total, first = q, 0, nil
  for _, s in ipairs(segs) do
    if left <= 0 then break end
    local take = min(left, s.c)
    local got = take * s.a - Value.PostSurcharge(it.v, s.h, take, s.p) -- one post per house (D-009)
    if got > take * floorV then -- a small post the deposit minimum eats goes to the floor instead
      total, left = total + got, left - take
      first = first or s
    end
  end
  total = total + left * floorV
  e.floor, e.floorKind, e.floorHouse, e.ahUnits = floorV, floorKind, floorHouse, q - left
  if first then
    e.kind, e.house, e.unit = "ah", first.h, first.a
  else
    e.kind, e.house, e.unit = floorKind, floorHouse, floorV
  end
  return total, e
end

-- Money text: 1g 23s, 45s 6c, 7c; negative with a leading minus.
function Value.Money(c)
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

-- Seconds since an ISO "YYYY-MM-DDTHH:MM:SSZ" (UTC) stamp, from `now` (epoch seconds). nil when unparseable.
function Value.Age(iso, now)
  if type(iso) ~= "string" or type(now) ~= "number" then return nil end
  local y, mo, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)Z$")
  if not y then return nil end
  y, mo = tonumber(y), tonumber(mo)
  if mo <= 2 then y, mo = y - 1, mo + 12 end -- days from civil (proleptic Gregorian), then epoch seconds
  local days = 365 * y + floor(y / 4) - floor(y / 100) + floor(y / 400) + floor((153 * (mo - 3) + 2) / 5) + tonumber(d) - 719469
  return max(0, now - (days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)))
end

function Value.AgeText(sec)
  if not sec then return "?" end
  if sec < 90 then return "just now" end
  if sec < 3600 then return format("%dm", floor(sec / 60)) end
  if sec < 86400 then return format("%dh", floor(sec / 3600)) end
  return format("%dd", floor(sec / 86400))
end
