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

local WIDTH, TOP, STEP_H, MAX_STEPS = 360, 80, 34, 9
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

-- One step's two text lines (pure; tests call it).
function Panel.StepText(ctx, st, used)
  local P = ns.Planner
  local crafts = ceil(st.crafts - 1e-9)
  local perPt = st.cost / max(1, st.to - st.from)
  local how = (st.how == "learn" and (" · " .. L["learn at trainer"])) or (st.how == "learn~" and (" · " .. L["learn at trainer (~level)"])) or ""
  local line1 = format("|c%s%d→%d|r  %s  ×%d  |cffc0c0c0%s/pt|r%s", COLOUR[st.colour] or COLOUR.grey, st.from, st.to,
    st.r.n, crafts, Money(perPt), how)
  local parts = {}
  if st.spell == P.DISENCHANT then
    local Ld = ns.LADDER
    for _, h in ipairs(ctx.houses) do
      local de = Ld.de and Ld.de[h]
      if type(de) == "table" then
        local _, first = P.Filter4(de, ctx.deSkill or 0)
        if first then parts[#parts + 1] = format(L["disenchant e.g. %s (%s)"], ItemName(first), L[HOUSE[h]] or h) break end
      end
    end
  else
    for _, b in ipairs(P.Shopping(ctx, st, Have, used)) do
      if b.buy > 0 then
        local where = (b.src == "vendor" and L["vendor"]) or (b.src == "de" and format(L["DE %s, %s"], ItemName(b.via), L[HOUSE[b.house]] or ""))
          or (L[HOUSE[b.house]] or "?")
        parts[#parts + 1] = format("%d %s %s (%s)", b.buy, ItemName(b.id), b.unit and Money(b.unit) or "?", where)
      end
    end
    if #parts == 0 then parts[1] = L["all in your bags"] end
  end
  if st.r.t and #st.r.t > 0 then parts[#parts + 1] = format(L["needs %s"], table.concat(st.r.t, ", ")) end
  return line1, "   " .. table.concat(parts, " · ")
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
    h2 = format(L["To %d: ~%d crafts · ~%s"], totals.reached, ceil(totals.crafts - 1e-9), Money(totals.cost))
    if totals.reached < target then h2 = h2 .. " · " .. format(L["stops at %d"], totals.reached) end
  end
  return h1, h2, L["prices"] .. " " .. table.concat(ages, " · ")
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
end

local function Where(house, how)
  if how == "ah" then return L[HOUSE[house]] or tostring(house) end
  if how == "de" then return L["disenchant"] end
  return L["vendor"]
end

local function Duration(sec)
  if sec >= 86400 then return format("%dd %dh", floor(sec / 86400), floor(sec / 3600) % 24) end
  if sec >= 3600 then return format("%dh %dm", floor(sec / 3600), floor(sec / 60) % 60) end
  return format("%dm", max(1, ceil(sec / 60)))
end

-- Rows of the views (pure; tests call them): { a = line 1, b = line 2, spell = recipe to Open or nil }.
function Panel.RouteRows(ctx, steps)
  local rows, used = {}, {}
  for i = 1, min(#steps, MAX_STEPS) do
    local st = steps[i]
    local a, b = Panel.StepText(ctx, st, used)
    rows[i] = { a = a, b = b, spell = (st.how == "known" and st.spell ~= ns.Planner.DISENCHANT) and st.spell or nil }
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
  f:SetSize(WIDTH, TOP + 8 + MAX_STEPS * STEP_H)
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
  f.steps = {}
  for i = 1, MAX_STEPS do
    local y = -(TOP + (i - 1) * STEP_H)
    local row = { a = Text("GameFontHighlightSmall", 8, y), b = Text("GameFontDisableSmall", 8, y - 14) }
    row.a:SetWidth(WIDTH - 70)
    row.b:SetWidth(WIDTH - 16)
    row.button = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    row.button:SetSize(52, 18)
    row.button:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, y + 3)
    row.button:SetText(L["Open"])
    row.button:SetScript("OnClick", function()
      if row.spell then C_TradeSkillUI.OpenRecipe(row.spell) end
    end)
    f.steps[i] = row
  end
  return f
end

local function Target(state)
  local t = ns.db and ns.db.target[state.prof]
  return (type(t) == "number" and t > state.skill) and t or state.max
end

function Panel.Compute(state)
  local ctx = ns.Context(state)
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
    row.spell = r and r.spell or nil
    row.button:SetShown(row.spell ~= nil)
  end
end

function Panel.Refresh()
  local f = Panel.frame
  if not (f and f:IsShown()) then return Panel.ShopFromLast() end -- hidden: still keep the shopping list current
  local view = Panel.View()
  for v, b in pairs(f.tabs) do b:SetEnabled(v ~= view) end
  local state = ns.Scan.State()
  if not (state and ns.LADDER) then
    f.h1:SetText(L["Athanor"])
    f.h2:SetText(ns.LADDER and L["This profession isn't planned (gathering or fishing)."] or L["No ladder data: run wowf-analysis export-addon."])
    f.h3:SetText("")
    Fill(f, (view == "cooldowns" and ns.LADDER) and Panel.CooldownRows(ns.Context(state), state, MAX_STEPS) or {})
    return
  end
  local ctx, steps, totals, target = Panel.Compute(state)
  Panel.Remember(state)
  Panel.WriteShopping(state, ctx, steps)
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
    rows = Panel.RouteRows(ctx, steps)
  end
  f.h1:SetText(h1)
  f.h2:SetText(h2)
  f.h3:SetText(h3)
  Fill(f, rows)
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
