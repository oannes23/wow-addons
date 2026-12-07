-- Vendor flips (SPEC D-061): at a merchant, compare each item's vendor price with what it fetches at either auction
-- house after the AH cut and one 24 h deposit, alert in chat once per visit, list the worthwhile rows in a small panel
-- beside the merchant window, and remember limited-stock flips (recipes, mostly) in WuweiDB.vendorStock so you can come
-- back after the restock. Read-only: it never buys (no merchant purchase call, no clicks), never touches Blizzard's frames.
-- Value per house: the pipeline's thin-market fair (ns.PLAN.valuesByHouse, recipes/pets/mounts, sales or the D-060
-- listing-based fair), else Data/Prices.lua's median sale with at least MIN_N sales, capped at today's AH floor when the
-- book is deep. No value, no verdict. A house whose floor is at or under the vendor price is no flip. Sales-backed
-- values win: an asking-price value counts only when no house has sales (D-060).
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, tonumber, tostring, pcall, floor, format, sort, concat =
  type, pairs, ipairs, tonumber, tostring, pcall, math.floor, string.format, table.sort, table.concat

local Vendor = {}
ns.Vendor = Vendor

Vendor.MIN_MARGIN = 1000 -- copper per merchant row (unit margin x stack): 10s, below it a flip isn't worth the trip
Vendor.MIN_ROI = 0.20 -- and the margin is at least this share of what you pay
Vendor.MIN_N = 3 -- Prices.lua sales behind a value (fewer: thin, no verdict from sales)
Vendor.MIN_DEPOSIT = 100 -- 1s per post [INGAME]
Vendor.DEEP_UNITS = 10 -- at least this many units listed: the value can't exceed the current floor
Vendor.MIN_ALERT_CONF = 25 -- chat alerts need this confidence (%), except limited items in stock (rare recipes: the prize, often
-- valued from asking prices at ~20%); weaker unlimited flips are listed in the panel only
Vendor.MAX_ROWS = 10
Vendor.MAX_MEMORY = 200 -- remembered limited items, oldest seen dropped first
Vendor.HOUSES = { 114, 117 }

local GREY, GREEN, YELLOW = "ffa0a0a0", "ff40e060", "ffffd200"
local CONF_COLOR = { high = "ff40e060", med = "ffffd200", low = "ffa0a0a0" }
local function C(color, text) return "|c" .. color .. text .. "|r" end
local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

-- The game hands us these values: test for a secret before anything else (P-017).
local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) end
local function Num(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "number" then return v end
  return nil
end
local function Str(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "string" and v ~= "" then return v end
  return nil
end

----------------------------------------------------------------------------------------------------
-- Valuation (pure except the item-data fallbacks)
----------------------------------------------------------------------------------------------------
local function Split(s, sep)
  local out, i = {}, 1
  while true do
    local j = s:find(sep, i, true)
    if not j then out[#out + 1] = s:sub(i) return out end
    out[#out + 1] = s:sub(i, j - 1)
    i = j + 1
  end
end

-- { fair, n, basis = "sales"|"listings", perDay, src = "values"|"prices" } at house h, or nil.
function Vendor.Value(id, h)
  local p = ns.Plan.Get()
  local vb = p and type(p.valuesByHouse) == "table" and p.valuesByHouse[h]
  local s = type(vb) == "table" and vb[id]
  if type(s) == "string" then
    local f = Split(s, ",")
    local fair = tonumber(f[1])
    if fair and fair > 0 then
      local pd = tonumber(f[4] or "")
      return { fair = fair, n = tonumber(f[2] or "") or 0, basis = f[3] == "l" and "listings" or "sales",
        perDay = pd and pd / 100 or nil, src = "values" }
    end
  end
  local dec = ns.Prices and ns.Prices.Decode(id)
  local d = dec and dec[h]
  if d and d.sells and d.sells > 0 and (d.n or 0) >= Vendor.MIN_N then
    return { fair = d.sells, n = d.n, basis = "sales", perDay = d.perDay10 and d.perDay10 / 10 or nil, src = "prices" }
  end
  return nil
end

-- D-097: does a merchant buy this item? Data/Uses.lua's ItemSparse price can be wrong (11-30: Blinding Powder, 125c
-- there, refused by the merchant), so ask the game: the item tooltip's sell-price line (Enum.TooltipDataLineType.SellPrice,
-- the line Blizzard's TooltipDataRules.SellPrice draws) or its "No sell price" line (ITEM_UNSELLABLE), then
-- GetItemInfo's sell price of 0. Returns true, price | false | nil (not known yet: the item isn't cached, or the tooltip
-- carries neither line). A "no" is remembered in WuweiDB.noVendor (also set by /wuwei vendor nosell).
function Vendor.Sellable(id)
  if type(id) ~= "number" then return nil end
  local mem = ns.db and type(ns.db.noVendor) == "table" and ns.db.noVendor
  if mem and mem[id] then return false end
  local no = false
  local TI, sellType = C_TooltipInfo, Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.SellPrice
  if TI and TI.GetItemByID then
    local ok, data = pcall(TI.GetItemByID, id)
    if ok and type(data) == "table" and type(data.lines) == "table" then
      for _, line in ipairs(data.lines) do
        if type(line) == "table" then
          if sellType and line.type == sellType and type(line.price) == "number" and line.price > 0 then
            return true, line.price
          end
          if _G.ITEM_UNSELLABLE and line.leftText == _G.ITEM_UNSELLABLE then no = true end
        end
      end
    end
  end
  if not no then
    local ok, sell = pcall(function() return select(11, C_Item.GetItemInfo(id)) end)
    if ok and sell == 0 then no = true end
  end
  if no then
    if ns.db then
      ns.db.noVendor = type(ns.db.noVendor) == "table" and ns.db.noVendor or {}
      ns.db.noVendor[id] = GetServerTime and GetServerTime() or true
    end
    return false
  end
  return nil
end

-- The vendor price from ItemSparse (Data/Uses.lua) only, or nil. For decisions that are only safe on the true value
-- (VENDOR rows, the snipe's vendor floor: D-077); GetItemInfo's value can be 4x too high (P-011). Nil when the game
-- says no merchant buys it, and never above the tooltip's own sell price (D-097).
function Vendor.TrueSell(id)
  local d = ns.Exits and ns.Exits.Decode(id)
  local sell = d and d.sell and d.sell > 0 and d.sell or nil
  if not sell then return nil end
  local yes, tip = Vendor.Sellable(id)
  if yes == false then return nil end
  if tip and tip < sell then sell = tip end
  return sell
end

-- Vendor sell price (what a vendor pays you; it sets the deposit): ItemSparse via Data/Uses.lua, else GetItemInfo
-- (an upper bound, P-011), else nil = not loaded yet (the caller asks for the item data and judges again).
function Vendor.SellPrice(id)
  local d = ns.Exits and ns.Exits.Decode(id)
  if d and d.sell then return d.sell end
  local ok, sell = pcall(function() return select(11, C_Item.GetItemInfo(id)) end)
  return ok and Num(sell) or nil
end

-- Deposit of one post of `qty` units for 24 h at house h (P-014: vendor x rate x hours x qty, 1s minimum per post).
function Vendor.Deposit(h, sell, qty)
  return math.max(Vendor.MIN_DEPOSIT, (sell or 0) * ns.Post.DepositRate(h) * 24 * (qty or 1))
end

function Vendor.Confidence(v)
  local Steals = ns.Steals
  local c = Steals.FairFactor(v.n, v.basis) * Steals.ResaleFactor(v.perDay) * Vendor.DepthFactor(v.units, v.perDay)
  return floor(c * 100 + 0.5), Steals.ConfLabel(c)
end

-- Depth: units listed against sales per day (days of supply). nil units (not in the price table) = no evidence, 1.0.
function Vendor.DepthFactor(units, perDay)
  if type(units) ~= "number" or units <= 0 then return 1 end
  local days = units / math.max(type(perDay) == "number" and perDay or 0, 0.1)
  return days <= 1 and 1 or (days <= 3 and 0.85 or (days <= 10 and 0.7 or 0.5))
end

-- Today's book at house h from Data/Prices.lua: floor (copper), units listed, snapshot age (s); or nil.
function Vendor.Book(id, h, now)
  local dec = ns.Prices and ns.Prices.Decode(id)
  local d = dec and dec[h]
  if not d then return nil end
  local P = ns.Prices.Get()
  local t = P and type(P.snap) == "table" and ns.Plan.ParseTime(P.snap[h])
  return { floor = d.floor, units = d.units, age = t and math.max(0, (now or GetServerTime()) - t) or nil }
end

-- Pure given the data. unit = copper per unit at the merchant, stack = units per purchase, sell = vendor sell price
-- (nil = unknown, which holds the verdict: the deposit depends on it).
-- Returns the verdict { house, fair, rawFair, capped, net (per unit, after cut and one 24 h deposit), margin (per unit),
-- rowMargin, dep, n, basis, perDay, units, conf, label, worth, age } or nil plus a reason: "none" (no value anywhere),
-- "floor" (every valued house lists it at or under the vendor price), "pending" (vendor sell price not loaded yet).
function Vendor.Judge(id, unit, stack, sell, now)
  stack = (stack and stack >= 1) and stack or 1
  local cands, any, sales = {}, false, false
  for _, h in ipairs(Vendor.HOUSES) do
    local v = Vendor.Value(id, h)
    if v then
      any = true
      local book = Vendor.Book(id, h, now)
      local fl = book and book.floor
      if not (fl and fl <= unit) then -- the AH already sells it for less than the vendor: no flip there
        local fair, capped = v.fair, false
        if fl and (book.units or 0) >= Vendor.DEEP_UNITS and fl < fair then fair, capped = fl, true end
        local age = v.src == "values" and ns.Plan.AgeSeconds() or (book and book.age)
        cands[#cands + 1] = { house = h, fair = fair, rawFair = v.fair, capped = capped, n = v.n, basis = v.basis,
          perDay = v.perDay, units = book and book.units, age = age }
        if v.basis == "sales" then sales = true end
      end
    end
  end
  if not any then return nil, "none" end
  if #cands == 0 then return nil, "floor" end
  if sell == nil then sell = Vendor.SellPrice(id) end
  if sell == nil then return nil, "pending" end
  local best
  for _, c in ipairs(cands) do
    if c.basis == "sales" or not sales then -- asking prices only when no house has sales (D-060)
      c.dep = Vendor.Deposit(c.house, sell, stack) / stack
      c.net = c.fair * (1 - ns.Post.Cut(c.house)) - c.dep
      c.margin = c.net - unit
      if not best or c.margin > best.margin then best = c end
    end
  end
  best.rowMargin = best.margin * stack
  best.conf, best.label = Vendor.Confidence(best)
  best.worth = best.rowMargin >= Vendor.MIN_MARGIN and best.margin >= Vendor.MIN_ROI * unit
  return best
end

----------------------------------------------------------------------------------------------------
-- Merchant reading (impure). GetMerchantNumItems, GetMerchantItemID and GetMerchantItemLink are legacy globals absent
-- from the generated docs but in the client's global list and called by Blizzard's Mainline MerchantFrame.lua (which
-- Forever loads; no Camelot override), so they are feature-detected and pcall-wrapped (P-009).
----------------------------------------------------------------------------------------------------
local function Call(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, a = pcall(fn, ...)
  if ok then return a end
end

-- Who is selling: npc ID from the GUID when readable, else the name. Both can be secret (UnitIdentity restrictions).
function Vendor.Merchant()
  local guid = Str(Call(_G.UnitGUID, "npc"))
  local npcID = guid and tonumber(guid:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
  local name = Str(Call(_G.UnitName, "npc"))
  local key = npcID and ("npc:" .. npcID) or (name and ("name:" .. name)) or nil
  return key, name, npcID
end

-- Rows: { index, id, unit, stack, price, stock (nil = unlimited), limited, verdict } for gold-priced merchant items.
function Vendor.ReadMerchant()
  local n = Num(Call(_G.GetMerchantNumItems)) or 0
  local out = {}
  local MF = C_MerchantFrame
  if not (MF and MF.GetItemInfo) then return out end
  for i = 1, n do
    local info = Call(MF.GetItemInfo, i)
    local id = Num(Call(_G.GetMerchantItemID, i))
    local ext, cur
    if type(info) == "table" then ext, cur = info.hasExtendedCost, info.currencyID end
    -- Token or currency costs are not gold flips; a secret flag is skipped without being inspected (P-017).
    local gold = type(info) == "table" and not (Secret(ext) or Secret(cur)) and ext ~= true and cur == nil
    if gold and id and id > 0 then
      local price, stack, avail = Num(info.price), Num(info.stackCount), Num(info.numAvailable)
      if price and price > 0 then
        stack = (stack and stack >= 1) and stack or 1
        local limited = avail ~= nil and avail >= 0 -- -1 = unlimited [INFER, TODO-INGAME]
        -- false = you can't buy it now (reputation, level...): Blizzard tints it red. A secret flag reads as buyable.
        local buy = info.isPurchasable
        local locked = not Secret(buy) and buy == false
        out[#out + 1] = { index = i, id = id, price = price, stack = stack, unit = price / stack,
          stock = limited and avail or nil, limited = limited, locked = locked, name = Str(info.name) }
      end
    end
  end
  return out
end

----------------------------------------------------------------------------------------------------
-- State: flips at the open merchant, chat alerts once per visit, remembered limited stock
----------------------------------------------------------------------------------------------------
local flips, alerted, current = {}, {}, nil
Vendor.flips = flips

function Vendor.On() return ns.db ~= nil and ns.db.enabled and ns.db.vendor ~= false end

local function Memory()
  ns.db.vendorStock = type(ns.db.vendorStock) == "table" and ns.db.vendorStock or {}
  return ns.db.vendorStock
end

local function Prune(mem)
  local all = {}
  for k, v in pairs(mem) do
    if type(v) == "table" and type(v.items) == "table" then
      for id, e in pairs(v.items) do all[#all + 1] = { k = k, id = id, seen = type(e) == "table" and e.seen or 0 } end
    end
  end
  if #all <= Vendor.MAX_MEMORY then return end
  sort(all, function(a, b) return a.seen < b.seen end)
  for i = 1, #all - Vendor.MAX_MEMORY do mem[all[i].k].items[all[i].id] = nil end
  for k, v in pairs(mem) do
    if type(v) ~= "table" or type(v.items) ~= "table" or next(v.items) == nil then mem[k] = nil end
  end
end

local function Remember(key, name, npcID, r, now)
  if not key then return end
  local mem = Memory()
  local v = mem[key]
  if type(v) ~= "table" or type(v.items) ~= "table" then v = { items = {} } mem[key] = v end
  v.name, v.npc = name or v.name, npcID or v.npc
  local zone, sub = GetZoneText and GetZoneText() or nil, GetSubZoneText and GetSubZoneText() or nil
  v.zone = Str(zone) or v.zone
  v.sub = Str(sub) or v.sub
  v.map = Num(C_Map and C_Map.GetBestMapForUnit and Call(C_Map.GetBestMapForUnit, "player")) or v.map
  local j = r.verdict
  v.items[r.id] = { unit = r.unit, stack = r.stack, stock = r.stock, seen = now, house = j.house, fair = j.fair,
    margin = floor(j.margin + 0.5), name = r.name }
  Prune(mem)
end

-- This vendor no longer offers `id` as a limited flip (no longer worth it, or now unlimited): drop it from memory.
local function Forget(key, id)
  local mem = key and type(ns.db.vendorStock) == "table" and ns.db.vendorStock
  local v = mem and mem[key]
  if type(v) ~= "table" or type(v.items) ~= "table" or v.items[id] == nil then return end
  v.items[id] = nil
  if next(v.items) == nil then mem[key] = nil end
end

local function ItemLink(id, name)
  local ok, n, link = pcall(C_Item.GetItemInfo, id)
  if not ok then n, link = nil, nil end
  if Str(link) then return link end
  return "[" .. (Str(n) or name or ("item " .. id)) .. "]"
end

local function StockText(r)
  if not r.limited then return "" end
  if r.stock == 0 then return L["sold out"] end
  return format(L["stock %d"], r.stock)
end

-- Pure-ish text of one flip for chat (no colours beyond the link and confidence).
function Vendor.AlertText(r)
  local j, Money = r.verdict, ns.Prices.Money
  local parts = { format(L["FLIP %s %s here"], ItemLink(r.id, r.name), Money(r.unit)) }
  if r.stack > 1 then parts[1] = parts[1] .. format(" (x%d)", r.stack) end
  if r.limited then parts[#parts + 1] = StockText(r) end
  parts[#parts + 1] = format(L["%s ~%s → +%s/u after cut and deposit"], ns.Plan.HouseName(j.house), Money(j.fair),
    Money(j.margin))
  parts[#parts + 1] = "|c" .. CONF_COLOR[j.label] .. format(L["confidence %d%% (%s)"], j.conf, L[j.label]) .. "|r"
    .. (j.basis == "listings" and (" · " .. L["fair from asking prices"]) or "")
    .. (j.capped and (" · " .. L["capped at today's floor"]) or "")
  if j.age then parts[#parts + 1] = format(L["data %s old"], ns.Plan.AgeText(j.age)) end
  if r.limited then
    parts[#parts + 1] = r.stock == 0 and L["remembered for the restock (/wuwei vendors)"] or L["remembered (/wuwei vendors)"]
  end
  return concat(parts, " · ")
end

-- MERCHANT_SHOW / MERCHANT_UPDATE: judge every row, alert new flips, correct the memory, repaint the panel.
local pendingSell = {}
Vendor.pendingSell = pendingSell

function Vendor.Scan(now)
  for k in pairs(flips) do flips[k] = nil end
  if not Vendor.On() then return Vendor.Hide() end
  now = now or GetServerTime()
  local key, name, npcID = Vendor.Merchant()
  current = key
  local quiet = 0
  for _, r in ipairs(Vendor.ReadMerchant()) do
    local why
    r.verdict, why = Vendor.Judge(r.id, r.unit, r.stack, nil, now)
    if why == "pending" then
      -- No vendor sell price yet (item not cached): ask for it; ITEM_DATA_LOAD_RESULT scans again.
      if not pendingSell[r.id] then pendingSell[r.id] = true pcall(C_Item.RequestLoadItemDataByID, r.id) end
    elseif r.verdict and r.verdict.worth then
      flips[#flips + 1] = r
      local akey = (key or "?") .. ":" .. r.id
      if not r.locked and not alerted[akey] then
        alerted[akey] = true
        if r.verdict.conf >= Vendor.MIN_ALERT_CONF or (r.limited and (r.stock or 0) > 0) then Say(Vendor.AlertText(r)) else quiet = quiet + 1 end
      end
      if r.limited and not r.locked then Remember(key, name, npcID, r, now)
      elseif not r.limited then Forget(key, r.id) end -- now unlimited: nothing to come back for
    elseif not r.locked then
      Forget(key, r.id) -- present here but no longer worth it (or no value now): the memory follows what you see
    end
  end
  if quiet > 0 then Say(format(L["%d more possible flips with low confidence: see the vendor list"], quiet)) end
  sort(flips, function(a, b)
    if a.locked ~= b.locked then return b.locked end -- can't buy now: last
    if a.limited ~= b.limited then return a.limited end -- limited stock first: the prize
    if a.verdict.rowMargin ~= b.verdict.rowMargin then return a.verdict.rowMargin > b.verdict.rowMargin end
    return a.id < b.id
  end)
  Vendor.Refresh()
end

function Vendor.Closed()
  Vendor.open = false
  for k in pairs(flips) do flips[k] = nil end
  for k in pairs(alerted) do alerted[k] = nil end
  current = nil
  Vendor.Hide()
end

----------------------------------------------------------------------------------------------------
-- Panel beside the merchant window (a Wuwei frame; Blizzard's MerchantFrame is only an anchor)
----------------------------------------------------------------------------------------------------
local WIDTH, ROW_H, TOP = 470, 18, 26

-- Pure: display rows { signal, name, rule, gain } for the current flips.
function Vendor.Rows(limit)
  local rows, Money = {}, ns.Prices.Money
  for _, r in ipairs(flips) do
    if #rows >= (limit or Vendor.MAX_ROWS) then break end
    local j = r.verdict
    rows[#rows + 1] = {
      signal = r.locked and C(GREY, L["CAN'T BUY"])
        or (r.limited and C(YELLOW, r.stock == 0 and L["SOLD OUT"] or format(L["LIMITED %d"], r.stock)) or C(GREY, L["FLIP"])),
      id = r.id,
      rule = format("%s → %s ~%s", Money(r.unit), ns.Plan.HouseName(j.house), Money(j.fair))
        .. (j.basis == "listings" and L[" (asking)"] or "") .. (j.capped and L[" (floor)"] or "")
        .. " · |c" .. CONF_COLOR[j.label] .. format(L["conf %d%%"], j.conf) .. "|r",
      gain = C(GREEN, "+" .. Money(j.rowMargin)),
    }
  end
  return rows
end

local function Build()
  local f = CreateFrame("Frame", nil, UIParent) -- unnamed: no new global (ns.Vendor.frame)
  f:SetSize(WIDTH, TOP + 6 + Vendor.MAX_ROWS * ROW_H)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.8)
  f.header = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.header:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -8)
  f.rows = {}
  for i = 1, Vendor.MAX_ROWS do
    local row = CreateFrame("Frame", nil, f)
    row:SetSize(WIDTH - 16, ROW_H)
    row:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -(TOP + (i - 1) * ROW_H))
    local function fs(w, x, justify)
      local s = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      s:SetPoint("LEFT", row, "LEFT", x, 0)
      s:SetWidth(w)
      s:SetJustifyH(justify or "LEFT")
      return s
    end
    row.signal, row.name, row.rule, row.gain = fs(66, 0), fs(150, 68), fs(176, 220), fs(56, 398, "RIGHT")
    f.rows[i] = row
  end
  f:Hide()
  return f
end

local requested = {}
local function ItemName(id)
  local n = C_Item.GetItemNameByID(id)
  if Str(n) then return n end
  if not requested[id] then requested[id] = true pcall(C_Item.RequestLoadItemDataByID, id) end
  return "item:" .. id
end

function Vendor.Refresh()
  local mf = _G.MerchantFrame
  local rows = Vendor.Rows()
  -- MerchantFrame may not be shown yet when our MERCHANT_SHOW handler runs before Blizzard's; MERCHANT_CLOSED hides us.
  if #rows == 0 or not mf or not Vendor.On() then return Vendor.Hide() end
  if not Vendor.frame then Vendor.frame = Build() end
  local f = Vendor.frame
  f:ClearAllPoints()
  f:SetPoint("TOPLEFT", mf, "TOPRIGHT", 4, 0)
  local age
  for _, r in ipairs(flips) do
    local a = r.verdict.age
    if a and (not age or a > age) then age = a end
  end
  f.header:SetText(format(L["Wuwei · vendor flips: %d · after AH cut and one 24 h deposit · data %s old · never bought for you"],
    #flips, age and ns.Plan.AgeText(age) or "?"))
  for i = 1, Vendor.MAX_ROWS do
    local row, d = f.rows[i], rows[i]
    if d then
      row.signal:SetText(d.signal)
      row.name:SetText(ItemName(d.id))
      row.rule:SetText(d.rule)
      row.gain:SetText(d.gain)
      row:Show()
    else
      row:Hide()
    end
  end
  f:Show()
end

function Vendor.Hide() if Vendor.frame then Vendor.frame:Hide() end end

----------------------------------------------------------------------------------------------------
-- Memory: /wuwei vendors, and a tooltip line on remembered items
----------------------------------------------------------------------------------------------------
local function Where(v)
  local z = v.sub and v.zone and v.sub ~= v.zone and (v.sub .. ", " .. v.zone) or (v.zone or v.sub or "?")
  return format("%s (%s)", v.name or L["a vendor"], z)
end

-- Lines for /wuwei vendors, newest first.
function Vendor.MemoryLines(now)
  now = now or GetServerTime()
  local all = {}
  for _, v in pairs(type(ns.db.vendorStock) == "table" and ns.db.vendorStock or {}) do
    if type(v) == "table" and type(v.items) == "table" then
      for id, e in pairs(v.items) do
        if type(id) == "number" and type(e) == "table" then all[#all + 1] = { v = v, id = id, e = e } end
      end
    end
  end
  sort(all, function(a, b) return (a.e.seen or 0) > (b.e.seen or 0) end)
  local out, Money = {}, ns.Prices.Money
  for _, x in ipairs(all) do
    local e = x.e
    out[#out + 1] = format(L["%s at %s: %s · %s, seen %s ago · %s ~%s (+%s)"], ItemLink(x.id, e.name), Where(x.v),
      Money(e.unit or 0), e.stock == 0 and L["sold out"] or format(L["stock %s"], tostring(e.stock or "?")),
      ns.Plan.AgeText(math.max(0, now - (e.seen or now))), ns.Plan.HouseName(e.house), Money(e.fair or 0),
      Money(e.margin or 0))
  end
  return out
end

-- Tooltip line for an item a vendor was seen selling in limited stock, or nil.
function Vendor.TooltipLine(id, now)
  if not (ns.db and ns.db.vendor ~= false and type(ns.db.vendorStock) == "table") then return nil end
  local hit, at
  for _, v in pairs(ns.db.vendorStock) do
    local e = type(v) == "table" and type(v.items) == "table" and v.items[id]
    if type(e) == "table" and (not hit or (e.seen or 0) > (hit.seen or 0)) then hit, at = e, v end
  end
  if not hit then return nil end
  now = now or GetServerTime()
  return C(GREY, format(L["Vendor stock: %s %s · %s, %s ago"], Where(at), ns.Prices.Money(hit.unit or 0),
    hit.stock == 0 and L["sold out"] or format(L["stock %s"], tostring(hit.stock or "?")),
    ns.Plan.AgeText(math.max(0, now - (hit.seen or now)))))
end

-- /wuwei vendor [on|off]; /wuwei vendors [clear]
function Vendor.Slash(cmd, arg)
  arg = (arg or ""):lower()
  if cmd == "vendor" then
    if arg == "on" then ns.db.vendor = true elseif arg == "off" then ns.db.vendor = false
    elseif arg == "" then ns.db.vendor = ns.db.vendor == false
    else return Say(L["usage: /wuwei vendor [on|off]  ·  /wuwei vendors [clear | check <itemID> | nosell <itemID>]"]) end
    if not Vendor.On() then Vendor.Hide() end
    return Say(format(L["vendor flips: %s"], ns.db.vendor == false and "off" or "on"))
  end
  local sub, idArg = arg:match("^(%a+)%s+(%d+)")
  if sub == "check" or sub == "nosell" then -- D-097
    local id = tonumber(idArg)
    if sub == "nosell" then
      ns.db.noVendor = type(ns.db.noVendor) == "table" and ns.db.noVendor or {}
      ns.db.noVendor[id] = GetServerTime and GetServerTime() or true
    end
    local yes, tip = Vendor.Sellable(id)
    local name = C_Item.GetItemNameByID(id) or ("item " .. id)
    if yes then return Say(format(L["%s: a merchant pays %s"], name, ns.Plan.Money(tip))) end
    if yes == false then return Say(format(L["%s: no merchant buys it (left out of snipes and vendor floors)"], name)) end
    return Say(format(L["%s: sell price not known yet (hover the item once, then check again)"], name))
  end
  if arg == "clear" then
    ns.db.vendorStock = {}
    return Say(L["vendor memory cleared"])
  end
  local lines = Vendor.MemoryLines()
  if #lines == 0 then return Say(L["No limited-stock vendor flips remembered yet."]) end
  for _, l in ipairs(lines) do Say(l) end
end

function Vendor.Current() return current end

function Vendor.Init()
  if Vendor.events then return end
  local ev = CreateFrame("Frame")
  ev:RegisterEvent("MERCHANT_SHOW")
  ev:RegisterEvent("MERCHANT_UPDATE")
  ev:RegisterEvent("MERCHANT_CLOSED")
  ev:RegisterEvent("ITEM_DATA_LOAD_RESULT")
  ev:SetScript("OnEvent", function(_, event, itemID)
    if not ns.db then return end
    if event == "MERCHANT_CLOSED" then return Vendor.Closed() end
    if event == "ITEM_DATA_LOAD_RESULT" then
      if issecretvalue and issecretvalue(itemID) then return end
      if pendingSell[itemID] then
        pendingSell[itemID] = nil
        if Vendor.open then -- the sell price is in: judge again (Scan, not just a repaint)
          local ok, err = pcall(Vendor.Scan)
          if not ok then Vendor.lastError = tostring(err) end
        end
      elseif requested[itemID] then
        pcall(Vendor.Refresh)
      end
      return
    end
    Vendor.open = true -- MERCHANT_SHOW or MERCHANT_UPDATE: a merchant is open
    local ok, err = pcall(Vendor.Scan)
    if not ok then Vendor.lastError = tostring(err) end
  end)
  Vendor.events = ev
end
