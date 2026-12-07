-- Panel beside the profession window (SPEC UX): header (skill, totals, price age), a view switch (D-007), then rows
-- of two lines. Route: the route's steps (what to craft and its cost per point, then what to buy and where). Profit:
-- known recipes that sell for more than their reagents (D-006). Cooldowns: your characters' cooldown recipes (D-009).
-- Each refresh writes the route's shopping list to AthanorDB.shopping for Wuwei (D-010). Writes no Blizzard frame
-- state; Open only calls C_TradeSkillUI.OpenRecipe.
local _, ns = ...
local L = ns.L

local format, floor, ceil, ipairs, pairs, type, max, min = string.format, math.floor, math.ceil, ipairs, pairs, type, math.max, math.min

local Panel = {}
ns.Panel = Panel

local WIDTH, TOP, STEP_H, MAX_STEPS, DETAIL_LINES, LINE_H = 420, 80, 46, 9, 11, 13
local VIEWS = { "route", "profit", "cooldowns" }
local VIEW_LABEL = { route = "Route", profit = "Profit", cooldowns = "Cooldowns" }
local HOUSE = { [114] = "Horde", [117] = "Blackwater" }
local COLOUR = { orange = "ffff8040", yellow = "ffffff00", green = "ff40c040", grey = "ff808080" }

local function Money(c) return ns.Planner.Money(c) end

-- Seconds since an ISO "YYYY-MM-DDTHH:MM:SSZ" (UTC) stamp, using the server clock. nil when unparseable.
function Panel.Age(iso)
  if type(iso) ~= "string" then return nil end -- (`x and s:match()` would keep only the first capture)
  local y, mo, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)Z$")
  if not y then return nil end
  y, mo = tonumber(y), tonumber(mo)
  if mo <= 2 then y, mo = y - 1, mo + 12 end -- days from civil (proleptic Gregorian), then epoch seconds
  local days = 365 * y + floor(y / 4) - floor(y / 100) + floor(y / 400) + floor((153 * (mo - 3) + 2) / 5) + tonumber(d) - 719469
  local t = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
  return max(0, GetServerTime() - t)
end

local function AgeText(sec)
  if not sec then return "?" end
  if sec < 3600 then return format("%dm", floor(sec / 60)) end
  if sec < 86400 then return format("%dh", floor(sec / 3600)) end
  return format("%dd", floor(sec / 86400))
end

local function ItemName(id)
  local it = ns.LADDER and ns.LADDER.items[id]
  return (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (it and it.n) or ("item:" .. id)
end

local function Have(id) return C_Item.GetItemCount(id, true) or 0 end

-- Cost per point text (D-015): gold for a cost, green with + for a profit.
local function PerPoint(c)
  if c < 0 then return format("|cff40c040+%s/pt|r", Money(-c)) end
  return format("|cffffd100%s/pt|r", Money(c))
end
Panel.PerPoint = PerPoint

local function HouseName(h) return L[HOUSE[h]] or tostring(h) end

-- One step's two text lines (pure; tests call it).
function Panel.StepText(ctx, st, used)
  local P = ns.Planner
  local crafts = ceil(st.crafts - 1e-9)
  local perPt = st.cost / max(1, st.to - st.from)
  local how = ""
  if st.how == "learn" then
    local t = ctx.trainer and ctx.trainer[st.spell]
    how = " · " .. L["learn at trainer"]
    if t and type(t.skill) == "number" then
      how = how .. format(" (%d%s)", t.skill, type(t.cost) == "number" and (", " .. Money(t.cost)) or "")
    end
  elseif st.how == "learn~" then
    how = " · " .. L["learn at trainer (~level)"]
  elseif st.how == "buy" then
    how = " · " .. L["buy the recipe"]
  end
  local line1 = format("|c%s%d→%d|r  %s  %s  ×%d%s", COLOUR[st.colour] or COLOUR.grey, st.from, st.to,
    PerPoint(perPt), st.r.n, crafts, how)
  local parts = {}
  local rc = st.recipe
  if rc then -- the recipe item this step buys (D-021)
    if rc.src == "bags" then
      parts[#parts + 1] = format(L["use %s (in your bags)"], ItemName(rc.item))
    else
      parts[#parts + 1] = format(L["buy %s %s (%s)"], ItemName(rc.item), Money(rc.price),
        rc.src == "vendor" and L["vendor"] or HouseName(rc.house))
    end
  end
  if st.spell == P.DISENCHANT then
    for _, h in ipairs(ctx.houses) do
      local _, first = P.DisenchantLadder(ctx, h, max(1, st.crafts))
      if first then parts[#parts + 1] = format(L["disenchant e.g. %s (%s)"], ItemName(first), L[HOUSE[h]] or h) break end
    end
  else
    for _, b in ipairs(P.Shopping(ctx, st, Have, used)) do
      if b.buy > 0 then
        local where = (b.src == "vendor" and L["vendor"]) or (b.src == "de" and format(L["DE %s, %s"], ItemName(b.via), L[HOUSE[b.house]] or ""))
          or (L[HOUSE[b.house]] or "?")
        parts[#parts + 1] = format("%d %s %s (%s)", b.buy, ItemName(b.id), b.unit and Money(b.unit) or "?", where)
      end
    end
    if #parts == (rc and 1 or 0) then parts[#parts + 1] = L["all in your bags"] end
  end
  if st.r.t and #st.r.t > 0 then parts[#parts + 1] = format(L["needs %s"], table.concat(st.r.t, ", ")) end
  return line1, "   " .. table.concat(parts, " · ")
end

-- Short label of where units go: "Horde", "disenchant", "vendor", "nowhere".
local function SaleWhere(sale)
  if sale.how == "ah" then return HouseName(sale.house) end
  if sale.how == "de" then return L["disenchant"] end
  if sale.how == "vendor" then return L["vendor"] end
  return L["nowhere"]
end

-- Units a step makes: whole crafts x output quantity.
local function Made(st)
  return ceil(st.crafts - 1e-9) * (st.r.q or 1)
end

-- What the plan sells a step's product for (D-016), short: "Horde 6 × 1s 2c, vendor 13 × 20c". nil for enchants.
function Panel.SellsText(ctx, st)
  if not st.r.o then return nil end
  local sales = ns.Planner.ExitPlan(ctx, st.r.o, Made(st))
  if not sales then return nil end
  local parts = {}
  for _, sale in ipairs(sales) do
    parts[#parts + 1] = format("%s %s × %s", SaleWhere(sale), tostring(floor(sale.u + 0.5)), Money(sale.v))
  end
  return format(L["sells: %s"], table.concat(parts, ", "))
end

-- Mark of a missing option (D-018): " (learn)", " (recipe)", or "".
local function MissingMark(o)
  local m = o.missing
  if not m or o.how == "known" then return "" end
  if m.kind == "item" then return " " .. L["(recipe)"] end
  if m.kind == "trainer" then return " " .. L["(learn)"] end
  return ""
end

-- The row's third line (D-014, D-016): what the plan sells the product for, then the other options.
function Panel.StepExtra(ctx, prof, st, opts)
  opts = opts or ns.Planner.Options(ctx, prof, st)
  local parts = {}
  local sells = Panel.SellsText(ctx, st)
  if sells then parts[#parts + 1] = sells end
  local others = {}
  for _, o in ipairs(opts) do
    if not o.planned then others[#others + 1] = format("%s %s%s", o.r.n, PerPoint(o.perPt), MissingMark(o)) end
  end
  if #others > 0 then parts[#parts + 1] = L["or:"] .. " " .. table.concat(others, " · ") end
  return "   " .. table.concat(parts, " · ")
end

-- Every exit of a product (D-016): "exits: Horde 1s 2c (≤6) · disenchant 45c · vendor 20c (off)".
function Panel.ExitsText(ctx, id)
  local opts, bop = ns.Planner.ExitOptions(ctx, id)
  if not opts then return nil end
  local parts = {}
  for _, e in ipairs(opts) do
    local t
    if e.how == "ah" then t = format("%s %s (≤%d)", HouseName(e.house), Money(e.v), e.cap)
    elseif e.how == "de" then
      t = (e.why == "no" and L["disenchant: no"]) or (e.why == "enchanters" and format(L["disenchant %s (enchanters)"], Money(e.v)))
        or format("%s %s", L["disenchant"], Money(e.v))
    else t = format("%s %s", L["vendor"], Money(e.v)) end
    local off = (e.how == "ah" and not e.on) or (e.how == "vendor" and not e.on)
      or (e.how == "de" and e.why == nil and not e.on)
    if off then t = t .. " " .. L["(off)"] end
    parts[#parts + 1] = t
  end
  local name = ItemName(id)
  return format(L["exits of %s: %s"], name, table.concat(parts, " · ")) .. (bop and (" " .. L["(BoP)"]) or "")
end

-- How to get one missing recipe (D-018, D-019): lines, and the recipe item Polestar can guide to (or nil).
function Panel.SourceLines(ctx, o)
  local m, r, lines = o.missing, o.r, {}
  if not m then return lines, nil end
  if m.kind == "trainer" then
    if m.exact then
      lines[1] = format(L["%s: learn at trainer: skill %d%s"], r.n, m.learn, m.cost and (", " .. Money(m.cost)) or "")
    else
      lines[1] = format(L["%s: learn at trainer: ~%d (estimated)"], r.n, m.learn or 0)
    end
    return lines, nil
  end
  if m.kind == "other" then
    lines[1] = format(L["%s: not at your trainer (quest or drop)"], r.n)
    return lines, nil
  end
  local ri = ns.Planner.RecipeItem(ctx, r)
  if not ri then -- a ladder from before pipeline D-029: no recipe item to price
    lines[1] = format(L["%s: taught by a recipe item"], r.n)
    local text = ns.Scan and ns.Scan.SourceText and ns.Scan.SourceText(o.spell)
    if text then lines[2] = "   " .. format(L["from: %s"], text) end
    return lines, nil
  end
  local parts = {}
  for _, h in ipairs(ctx.houses) do
    local got
    for _, x in ipairs(ri.houses) do
      if x.house == h then got = format("%s %s (%d %s)", HouseName(h), Money(x.unit), x.listed, L["listed"]) end
    end
    parts[#parts + 1] = got or format("%s %s", HouseName(h), L["none"])
  end
  if ri.vendor then parts[#parts + 1] = format("%s %s", L["vendor"], Money(ri.vendor)) end
  local name = ItemName(ri.item)
  lines[1] = format(L["%s: recipe %s · %s"], r.n, name, table.concat(parts, " · "))
  local text = ns.Scan and ns.Scan.SourceText and ns.Scan.SourceText(o.spell)
  if text then lines[#lines + 1] = "   " .. format(L["from: %s"], text) end
  local star = ns.Star and ns.Star.SourceOf(ri.item)
  if star then lines[#lines + 1] = "   " .. format(L["Polestar: %s"], star) end
  return lines, ri.item
end

-- The detail pane for a selected route step (pure; tests call it): lines and the recipe item Guide me opens.
function Panel.DetailLines(ctx, prof, st)
  local P = ns.Planner
  local lines = {}
  local per = st.cost / max(1, st.to - st.from)
  lines[1] = format(L["Step %d→%d · %s · %s (expected cost per skill point)"], st.from, st.to, st.r.n, PerPoint(per))
  if st.recipeShare then -- D-021: the recipe's one-off price, spread over the points it wins
    local L1 = ns.LADDER.recipes[st.spell]
    lines[#lines + 1] = format(L["Recipe %s: %s once, over the %d points it wins: %s of this step's cost"],
      ItemName(L1.pi), Money(st.recipeShare * st.recipeWins / max(1, st.to - st.from)), st.recipeWins, PerPoint(st.recipeShare / max(1, st.to - st.from)))
  end
  if st.chained then -- D-023: what the route's later steps use of what this step makes, valued at the buy it avoids
    local ids = {}
    for m in pairs(st.chained) do ids[#ids + 1] = m end
    table.sort(ids)
    local parts = {}
    for i = 1, min(3, #ids) do parts[#parts + 1] = format("%s %s", ItemName(ids[i]), Money(st.chained[ids[i]])) end
    lines[#lines + 1] = format(L["Later steps use what this makes, counted at the purchase it saves: %s each"],
      table.concat(parts, ", "))
  end
  if st.r.o then
    lines[#lines + 1] = Panel.ExitsText(ctx, st.r.o)
    local sales, each = P.ExitPlan(ctx, st.r.o, Made(st))
    if sales then
      local parts = {}
      for _, sale in ipairs(sales) do parts[#parts + 1] = format("%s %s", SaleWhere(sale), tostring(floor(sale.u + 0.5))) end
      lines[#lines + 1] = format(L["Plan sells %d: %s → ~%s each"], Made(st), table.concat(parts, ", "), Money(each))
    end
  end
  local opts = P.Options(ctx, prof, st)
  lines[#lines + 1] = format(L["Options for %d→%d (cost per point):"], st.from, st.to)
  for i, o in ipairs(opts) do
    local span = ""
    if o.from > st.from then span = " " .. format(L["from %d"], o.from) end
    if o.to < st.to then span = span .. " " .. format(L["to %d"], o.to) end
    local tag = o.planned and (" " .. L["(planned)"]) or MissingMark(o)
    lines[#lines + 1] = format("  %d. %s  %s%s%s", i, o.r.n, PerPoint(o.perPt), span, tag)
  end
  local guide
  for _, o in ipairs(opts) do
    if o.missing and o.how ~= "known" then
      local more, item = Panel.SourceLines(ctx, o)
      for _, t in ipairs(more) do lines[#lines + 1] = t end
      guide = guide or item
    end
  end
  return lines, guide
end

-- Header lines (pure).
function Panel.HeaderText(state, steps, totals, target)
  local Ld = ns.LADDER
  local ages = {}
  for _, h in ipairs(Ld.houses or {}) do
    ages[#ages + 1] = format("%s %s", L[HOUSE[h]] or h, AgeText(Panel.Age(Ld.prices and Ld.prices[h])))
  end
  local h1 = format(L["Athanor · %s %d / %d"], state.name or "?", state.skill, state.max)
  local h2
  if #steps == 0 then
    h2 = state.skill >= target and L["At the target: nothing to plan."] or L["No craftable recipe found for the next point."]
  else
    h2 = format(L["To %d: ~%d crafts · ~%s · %s avg"], totals.reached, ceil(totals.crafts - 1e-9), Money(totals.cost),
      PerPoint(totals.cost / max(1, totals.reached - state.skill)))
    if totals.reached < target then h2 = h2 .. " · " .. format(L["stops at %d"], totals.reached) end
  end
  return h1, h2, L["prices"] .. " " .. table.concat(ages, " · ") .. Panel.ExitsHeader()
end

-- " · exits: DE, vendor" when any exit is switched off (D-017); "" otherwise.
function Panel.ExitsHeader()
  local ex = ns.db and ns.db.exits
  if type(ex) ~= "table" or (ex.ah114 ~= false and ex.ah117 ~= false and ex.de ~= false and ex.vendor ~= false) then
    return ""
  end
  local on = {}
  if ex.ah114 ~= false then on[#on + 1] = L["Horde"] end
  if ex.ah117 ~= false then on[#on + 1] = L["Blackwater"] end
  if ex.de ~= false then on[#on + 1] = L["DE"] end
  if ex.vendor ~= false then on[#on + 1] = L["vendor"] end
  return " · " .. format(L["exits: %s"], #on > 0 and table.concat(on, ", ") or L["none (products worth nothing)"])
end

-- Expected units of `mat` from disenchanting one `via` (the ladder's y: hundredths), or nil when unknown.
local function Yield(via, mat)
  local it = via and ns.LADDER and ns.LADDER.items[via]
  local y = it and it.y
  if type(y) ~= "table" then return nil end
  for k = 1, #y - 1, 2 do
    if y[k] == mat and y[k + 1] > 0 then return y[k + 1] / 100 end
  end
  return nil
end

-- The shopping list over the route's first `n` steps (D-010): per reagent, the units beyond your bags summed over the
-- steps, then bought cheapest first across sources (Planner.Fills), one entry per (id, src, house, via). qty is what
-- you buy: units of `id`, or for src "de" the fodder items `via` to disenchant (units of id / expected yield, rounded
-- up). A "de" fill whose yield is unknown can't be counted in fodder, so its units are listed as "ah" with no house
-- (buy `id` anywhere). Disenchant steps add nothing (their fodder is a choice of items, not a reagent). An item
-- nothing sells is listed as "ah" with no house.
function Panel.ShoppingList(ctx, steps, have, n)
  local P = ns.Planner
  local used, need, order = {}, {}, {}
  for i = 1, min(#steps, n or #steps) do
    for _, b in ipairs(P.Shopping(ctx, steps[i], have, used)) do
      if b.buy > 0 then
        if not need[b.id] then order[#order + 1] = b.id end
        need[b.id] = (need[b.id] or 0) + b.buy
      end
    end
  end
  local out, byKey = {}, {}
  for _, id in ipairs(order) do
    local fills = P.Fills(ctx, id, need[id]) or { { u = need[id], src = "ah" } }
    for _, f in ipairs(fills) do
      local src, house, via = f.src, f.house, f.via
      if src == "de" and not Yield(via, id) then src, house, via = "ah", nil, nil end
      local key = format("%d:%s:%s:%s", id, src, tostring(house), tostring(via))
      local e = byKey[key]
      if not e then
        e = { id = id, qty = 0, house = house, src = src, via = via }
        byKey[key] = e
        out[#out + 1] = e
      end
      e.qty = e.qty + f.u
    end
  end
  for _, e in ipairs(out) do
    local y = e.src == "de" and Yield(e.via, e.id)
    if y then e.qty = ceil(e.qty / y - 1e-9) end
  end
  -- D-021: recipe items the visible steps buy, one each: src "ah" with its house or "vendor", flagged `recipe = true`
  -- (additive: Wuwei's reader keeps id/qty/house/src and drops the flag, so it searches it like any AH buy).
  for i = 1, min(#steps, n or #steps) do
    local rc = steps[i].recipe
    if rc and rc.src ~= "bags" then
      out[#out + 1] = { id = rc.item, qty = 1, house = rc.src == "ah" and rc.house or nil, src = rc.src, recipe = true }
    end
  end
  return out
end

-- Write the shopping-list contract (D-010; Wuwei reads it, keep the shape; `char` added for Wuwei to match the
-- character). Never for a linked, guild or NPC profession view (D-012).
function Panel.WriteShopping(state, ctx, steps)
  if not ns.db or state.foreign then return end
  ns.db.shopping = { at = GetServerTime(), prof = state.prof, name = state.name, char = ns.Scan.CharKey(),
                     items = Panel.ShoppingList(ctx, steps, Have, MAX_STEPS) }
end

-- The last own profession state seen, so bag changes keep the shopping list current after the window closes (D-010).
function Panel.Remember(state)
  if state and not state.foreign then Panel.last = state end
end

function Panel.ShopFromLast()
  local s = Panel.last
  if not (s and ns.LADDER and ns.db) then return end
  local ctx, steps = Panel.Compute(s)
  Panel.WriteShopping(s, ctx, steps)
  if ns.Star then ns.Star.Update(s, ctx, steps) end
end

local function Where(house, how)
  if how == "ah" then return L[HOUSE[house]] or tostring(house) end
  if how == "de" then return L["disenchant"] end
  if how == "none" then return L["nowhere"] end
  return L["vendor"]
end

local function Duration(sec)
  if sec >= 86400 then return format("%dd %dh", floor(sec / 86400), floor(sec / 3600) % 24) end
  if sec >= 3600 then return format("%dh %dm", floor(sec / 3600), floor(sec / 60) % 60) end
  return format("%dm", max(1, ceil(sec / 60)))
end

-- Rows of the views (pure; tests call them): { a = line 1, b = line 2, spell = recipe to Open or nil }.
function Panel.RouteRows(ctx, steps, prof)
  local rows, used = {}, {}
  for i = 1, min(#steps, MAX_STEPS) do
    local st = steps[i]
    local a, b = Panel.StepText(ctx, st, used)
    local c = prof and Panel.StepExtra(ctx, prof, st) or ""
    rows[i] = { a = a, b = b, c = c, step = i,
                spell = (st.how == "known" and st.spell ~= ns.Planner.DISENCHANT) and st.spell or nil }
  end
  return rows
end

function Panel.ProfitRows(ctx, state)
  local P = ns.Planner
  local list = P.Profits(ctx, state.prof)
  local rows = {}
  for i = 1, min(#list, MAX_STEPS) do
    local v = list[i]
    local n = v.clamped and format(L["%d+ crafts"], P.DAY_CRAFTS) or format(L["%.1f crafts"], v.crafts)
    local day = format(L["~%s/day (%s)"], Money(v.perDay), n)
    if not v.bound then day = day .. " · " .. L["no AH demand"] end
    local a = format("%s  |cff40c040+%s|r/%s · %s", v.r.n, Money(v.perCraft), L["craft"], day)
    local where = {}
    for _, sale in ipairs(v.sales) do where[#where + 1] = Where(sale.house, sale.house and "ah" or sale.how) end
    local parts = { format(L["sell: %s"], table.concat(where, ", ")) }
    local Ld = ns.LADDER
    if Ld.items[v.r.o] and Ld.items[v.r.o].b then parts[1] = parts[1] .. " " .. L["(BoP)"] end
    if v.r.cd then parts[#parts + 1] = format(L["cooldown %s"], Duration(v.r.cd)) end
    local rg, srcs = v.r.r or {}, {}
    for k = 1, #rg - 1, 2 do
      local _, src, house = P.UnitPrice(ctx, rg[k], rg[k + 1] * max(1, ceil(v.crafts - 1e-9)))
      srcs[#srcs + 1] = format("%s (%s)", ItemName(rg[k]), (src == "vendor" and L["vendor"])
        or (src == "de" and format(L["DE, %s"], L[HOUSE[house]] or "")) or L[HOUSE[house]] or "?")
    end
    parts[#parts + 1] = table.concat(srcs, ", ")
    rows[i] = { a = a, b = "   " .. table.concat(parts, " · "), spell = v.spell }
  end
  return rows, #list
end

-- Cooldown rows across your characters: one per (character, shared category or lone spell), since one cast puts
-- the whole category on cooldown (D-009). Its ready time is the latest of its recipes; its line shows the recipe with
-- the best value today. Soonest first, unreadable last. Open only for this character's recipes of the profession on
-- screen. Returns rows (at most `limit`, all when nil), the number of cooldowns, and how many are ready.
function Panel.CooldownRows(ctx, state, limit)
  local P, Ld, db = ns.Planner, ns.LADDER, ns.db
  local now = GetServerTime()
  local me = ns.Scan.CharKey()
  local groups, list = {}, {}
  for key, c in pairs(db and db.chars or {}) do
    for spell, at in pairs(c.cd or {}) do
      local r = Ld.recipes[spell]
      if r then
        local gk = key .. "\0" .. (r.cc and ("c" .. r.cc) or ("s" .. spell))
        local g = groups[gk]
        if not g then
          g = { key = key, c = c, at = -1, n = 0, spells = {} }
          groups[gk] = g
          list[#list + 1] = g
        end
        if at >= 0 then g.at = max(g.at, at) end
        g.n = g.n + 1
        g.spells[#g.spells + 1] = spell
      end
    end
  end
  for _, g in ipairs(list) do
    table.sort(g.spells)
    for _, spell in ipairs(g.spells) do
      local value, house, how = P.OneCraft(ctx, Ld.recipes[spell])
      if not g.spell or (value and (not g.value or value > g.value)) then
        g.spell, g.value, g.house, g.how = spell, value, house, how
      end
    end
  end
  table.sort(list, function(x, y)
    local ax, ay = x.at < 0 and math.huge or x.at, y.at < 0 and math.huge or y.at
    if ax ~= ay then return ax < ay end
    if x.key ~= y.key then return x.key < y.key end
    return x.spell < y.spell
  end)
  local rows, ready = {}, 0
  for i, g in ipairs(list) do
    local when
    if g.at < 0 then when = "|cff808080" .. L["unreadable: a craft sets it"] .. "|r"
    elseif g.at <= now then when, ready = "|cff40c040" .. L["ready"] .. "|r", ready + 1
    else when = format(L["in %s"], Duration(g.at - now)) end
    if not limit or i <= limit then
      local r = Ld.recipes[g.spell]
      local name = g.n > 1 and format(L["%s (+%d sharing it)"], r.n, g.n - 1) or r.n
      local b = "   " .. (g.value and format(L["today %s%s (%s)"], g.value >= 0 and "+" or "", Money(g.value), Where(g.house, g.how))
        or L["no price today"])
      local mine = me ~= nil and g.key == me and state and r.p == state.prof
      rows[#rows + 1] = { a = format("|cffffffff%s|r  %s  %s", g.c.name or g.key, name, when), b = b, spell = mine and g.spell or nil }
    end
  end
  return rows, #list, ready
end

local function Build()
  local f = CreateFrame("Frame", "AthanorPanelFrame", UIParent) -- named for /fstack
  local detailTop = TOP + MAX_STEPS * STEP_H + 4
  f:SetSize(WIDTH, detailTop + DETAIL_LINES * LINE_H + 30)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.8)
  local function Text(font, x, y)
    local t = f:CreateFontString(nil, "OVERLAY", font)
    t:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
    t:SetWidth(WIDTH - 16)
    t:SetJustifyH("LEFT")
    t:SetWordWrap(false)
    return t
  end
  f.h1, f.h2, f.h3 = Text("GameFontNormal", 8, -8), Text("GameFontHighlightSmall", 8, -26), Text("GameFontDisableSmall", 8, -40)
  f.tabs = {}
  for i, v in ipairs(VIEWS) do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(84, 20)
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 8 + (i - 1) * 88, -54)
    b:SetText(L[VIEW_LABEL[v]])
    b:SetScript("OnClick", function() Panel.SetView(v) end)
    f.tabs[v] = b
  end
  -- The route as a Polestar guide (D-020): shown only while Polestar's API answers.
  f.star = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.star:SetSize(84, 20)
  f.star:SetPoint("TOPLEFT", f, "TOPLEFT", 8 + #VIEWS * 88, -54)
  f.star:SetText(L["Polestar"])
  f.star:SetScript("OnClick", function() if ns.Star then ns.Star.ShowRoute() end end)
  f.steps = {}
  for i = 1, MAX_STEPS do
    local y = -(TOP + (i - 1) * STEP_H)
    local row = { a = Text("GameFontHighlightSmall", 8, y), b = Text("GameFontDisableSmall", 8, y - 14),
                  c = Text("GameFontDisableSmall", 8, y - 28) }
    row.a:SetWidth(WIDTH - 96)
    row.button = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    row.button:SetSize(52, 18)
    row.button:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, y + 3)
    row.button:SetText(L["Open"])
    row.button:SetScript("OnClick", function()
      if row.spell then C_TradeSkillUI.OpenRecipe(row.spell) end
    end)
    -- "?" selects the step for the detail pane (D-014); again closes it.
    row.more = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    row.more:SetSize(22, 18)
    row.more:SetPoint("TOPRIGHT", f, "TOPRIGHT", -64, y + 3)
    row.more:SetText("?")
    row.more:SetScript("OnClick", function() if row.step then Panel.Select(row.step) end end)
    f.steps[i] = row
  end
  f.detail = {}
  for i = 1, DETAIL_LINES do
    f.detail[i] = Text(i == 1 and "GameFontHighlightSmall" or "GameFontDisableSmall", 8, -(detailTop + (i - 1) * LINE_H))
  end
  f.guide = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.guide:SetSize(84, 20)
  f.guide:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 6)
  f.guide:SetText(L["Guide me"])
  f.guide:SetScript("OnClick", function() if ns.Star and Panel.guideItem then ns.Star.GuideMe(Panel.guideItem) end end)
  return f
end

local function Target(state)
  local t = ns.db and ns.db.target[state.prof]
  return (type(t) == "number" and t > state.skill) and t or state.max
end

function Panel.Compute(state)
  local ctx = ns.Context(state)
  ctx.haveItem = Have -- a recipe item already owned costs nothing (D-021)
  local target = Target(state)
  local steps, totals = ns.Planner.Plan(ctx, state.prof, state.skill, target)
  return ctx, steps, totals, target
end

function Panel.View()
  local v = ns.db and ns.db.view
  return VIEW_LABEL[v] and v or "route"
end

function Panel.SetView(v)
  if ns.db and VIEW_LABEL[v] then ns.db.view = v end
  Panel.Refresh()
end

local function Fill(f, rows)
  for i, row in ipairs(f.steps) do
    local r = rows[i]
    row.a:SetText(r and r.a or "")
    row.b:SetText(r and r.b or "")
    row.c:SetText(r and r.c or "")
    row.spell = r and r.spell or nil
    row.step = r and r.step or nil
    row.button:SetShown(row.spell ~= nil)
    row.more:SetShown(row.step ~= nil)
  end
end

local function FillDetail(f, lines, guideItem)
  for i, t in ipairs(f.detail) do t:SetText(lines and lines[i] or "") end
  Panel.guideItem = guideItem
  f.guide:SetShown(guideItem ~= nil and ns.Star ~= nil and ns.Star.Available())
end

-- Select a route step for the detail pane; selecting it again closes the pane.
function Panel.Select(i)
  Panel.selected = (Panel.selected ~= i) and i or nil
  Panel.Refresh()
end

function Panel.Refresh()
  local f = Panel.frame
  if not (f and f:IsShown()) then return Panel.ShopFromLast() end -- hidden: still keep the shopping list current
  local view = Panel.View()
  for v, b in pairs(f.tabs) do b:SetEnabled(v ~= view) end
  f.star:SetShown(ns.Star ~= nil and ns.Star.Available())
  local state = ns.Scan.State()
  if not (state and ns.LADDER) then
    f.h1:SetText(L["Athanor"])
    f.h2:SetText(ns.LADDER and L["This profession isn't planned (gathering or fishing)."] or L["No ladder data: run wowf-analysis export-addon."])
    f.h3:SetText("")
    Fill(f, (view == "cooldowns" and ns.LADDER) and Panel.CooldownRows(ns.Context(state), state, MAX_STEPS) or {})
    FillDetail(f, nil, nil)
    return
  end
  local ctx, steps, totals, target = Panel.Compute(state)
  Panel.Remember(state)
  Panel.WriteShopping(state, ctx, steps)
  if ns.Star and not state.foreign then ns.Star.Update(state, ctx, steps) end
  if Panel.selectedProf ~= state.prof then Panel.selected, Panel.selectedProf = nil, state.prof end
  local detail, guideItem
  local h1, h2, h3 = Panel.HeaderText(state, steps, totals, target)
  local rows
  if view == "profit" then
    local n
    rows, n = Panel.ProfitRows(ctx, state)
    h2 = n == 0 and L["Profit: no known recipe sells for more than its reagents."]
      or format(L["Profit: %d known recipes beat their reagents (per day: one day of AH sales)"], n)
    if n > MAX_STEPS then h2 = h2 .. " · " .. format(L["top %d"], MAX_STEPS) end
  elseif view == "cooldowns" then
    local n, ready
    rows, n, ready = Panel.CooldownRows(ctx, state, MAX_STEPS)
    h2 = n == 0 and L["Cooldowns: none seen yet. Open a profession that has them."]
      or format(L["Cooldowns: %d ready of %d, across your characters"], ready, n)
    if n > MAX_STEPS then h2 = h2 .. " · " .. format(L["+%d more: /athanor cd"], n - MAX_STEPS) end
  else
    rows = Panel.RouteRows(ctx, steps, state.prof)
    local st = Panel.selected and Panel.selected <= min(#steps, MAX_STEPS) and steps[Panel.selected]
    if st then
      detail, guideItem = Panel.DetailLines(ctx, state.prof, st)
    elseif #steps > 0 then
      detail = { L["? on a step: what it makes and sells for, its options and how to get missing recipes."] }
    end
  end
  f.h1:SetText(h1)
  f.h2:SetText(h2)
  f.h3:SetText(h3)
  Fill(f, rows)
  FillDetail(f, detail, guideItem)
end

-- /athanor cd: the cooldown rows in chat (works with the profession window closed).
function Panel.PrintCooldowns(state)
  if not ns.LADDER then return ns.Say(L["No ladder data: run wowf-analysis export-addon."]) end
  local rows, n = Panel.CooldownRows(ns.Context(state), state) -- every row, no limit
  if n == 0 then return ns.Say(L["Cooldowns: none seen yet. Open a profession that has them."]) end
  for _, r in ipairs(rows) do ns.Say(r.a .. " ·" .. r.b:gsub("^%s+", " ")) end
end

function Panel.Debug(state)
  local ctx, steps, totals = Panel.Compute(state)
  ns.Say(format("%s %d/%d · %d steps · ~%d crafts · %s", state.name or "?", state.skill, state.max, #steps,
    ceil(totals.crafts - 1e-9), Money(totals.cost)))
  for i = 1, min(#steps, 12) do
    local st = steps[i]
    ns.Say(format("%d→%d %s (%s, %s) ×%.1f %s", st.from, st.to, st.r.n, st.colour, st.how or "", st.crafts, Money(st.cost)))
  end
  local _ = ctx
end

function Panel.Show()
  if not (ns.db and ns.db.shown) then return Panel.Hide() end
  local pf = _G.ProfessionsFrame
  if not pf then return end
  if not Panel.frame then Panel.frame = Build() end
  local f = Panel.frame
  f:ClearAllPoints()
  f:SetPoint("TOPLEFT", pf, "TOPRIGHT", 4, 0)
  f:Show()
  Panel.Refresh()
end

function Panel.Hide()
  if Panel.frame then Panel.frame:Hide() end
end

-- Show with the profession window. Blizzard_Professions is load-on-demand: hook its frame once it loads.
function Panel.Init()
  if Panel.hooked then return end
  EventUtil.ContinueOnAddOnLoaded("Blizzard_Professions", function()
    if Panel.hooked or not _G.ProfessionsFrame then return end
    Panel.hooked = true
    _G.ProfessionsFrame:HookScript("OnShow", Panel.Show)
    _G.ProfessionsFrame:HookScript("OnHide", Panel.Hide)
    if _G.ProfessionsFrame:IsShown() then Panel.Show() end
  end)
  local ev = CreateFrame("Frame")
  ev:RegisterEvent("BAG_UPDATE_DELAYED")
  ev:SetScript("OnEvent", function() Panel.Refresh() end) -- shown: redraw; hidden: rewrite the shopping list
end

-- Slash toggle while the window is open.
local toggle = SlashCmdList.ATHANOR
SlashCmdList.ATHANOR = function(msg)
  toggle(msg)
  if (msg or "") == "" then
    if ns.db and ns.db.shown and _G.ProfessionsFrame and _G.ProfessionsFrame:IsShown() then Panel.Show() else Panel.Hide() end
  end
end
