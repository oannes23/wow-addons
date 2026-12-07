-- Steals: a bounded, click-started scan of the pipeline's curated watchlist (ns.PLAN.steals) for listings far below
-- fair value, plus free harvesting of browse results the player loads. Read-only (SPEC D-033 to D-040): no
-- HasRestrictions API is called here; buying stays Blizzard's Buyout button after the panel's Search hand-off (D-007).
--   keys  : C_AuctionHouse.SearchForItemKeys(itemKeys, sorts), every item, up to CHUNK keys per query; gear adds a
--           second key carrying its item level, since gear browse keys have one
--   Fallback when SearchForItemKeys never answers (this session):
--   class : C_AuctionHouse.SendBrowseQuery{ searchString = "", itemClassFilters = {class} }, non-gear by subclass
--   name  : C_AuctionHouse.SendBrowseQuery{ searchString = name, itemClassFilters = {class} }, gear, one per item
-- All three answer as browse results (AUCTION_HOUSE_BROWSE_RESULTS_UPDATED/ADDED, BrowseResultInfo.minPrice).
--   depth : after the last job, C_AuctionHouse.SendSearchQuery(itemKey) for each CHECK row (D-065), answered as
--           ITEM_SEARCH_RESULTS_UPDATED and judged by the D-051 depth check; never Blizzard's buy frame.
local _, ns = ...
local L = ns.L

local pairs, ipairs, type, tostring, pcall = pairs, ipairs, type, tostring, pcall
local floor, huge, format, sort, concat = math.floor, math.huge, string.format, table.sort, table.concat
local GetTime = GetTime

local Steals = {}
ns.Steals = Steals

Steals.MAX_PER_SCAN = 40 -- queries (incl. page requests) per click (D-036)
Steals.RESERVE = 30 -- stop when fewer shared throttle tokens than this are free (D-036)
Steals.GAP = 0.5 -- s between sends
Steals.TIMEOUT = 6 -- s without an answer: skip the query
Steals.CHUNK = 25 -- item keys per SearchForItemKeys
Steals.MAX_PAGES = 2 -- RequestMoreBrowseResults per job
Steals.MAX_ROWS = 5 -- STEAL rows in the panel (D-038)
Steals.SOUND_GAP = 10 -- s between alert sounds
Steals.SOUND_FALLBACK = 3175 -- SOUNDKIT.MAP_PING (Blizzard_SharedXML/Mainline/SoundKitConstants.lua)
Steals.MAX_DEPTH = 15 -- automatic depth checks (item searches) per scan, on top of MAX_PER_SCAN (D-065)
Steals.SETTLE = 1.5 -- s without a browse event before the first depth check (D-066)
-- VENDOR rows (D-077): any browse row under the item's vendor price (ItemSparse only, never GetItemInfo: P-011) is a
-- profit with no deposit, no cut and no wait. 7 days of snapshots (11-21 to 11-27, 114+117) held ~92k such auctions
-- worth ~69g, almost all gear a few copper under vendor; 33 cleared 10s a listing (18g). So a margin floor:
Steals.VENDOR_MIN = 1000 -- copper per unit for one-per-listing items (gear): 10s, or it isn't worth the bag slot
Steals.VENDOR_SHARE = 0.10 -- stackables: the unit margin is at least this share of the vendor price (a stack multiplies it)

local GEAR = { [2] = true, [4] = true } -- Enum.ItemClass.Weapon, Enum.ItemClass.Armor (tools/wowapi.py)
-- Enum.AuctionHouseFilter quality values Blizzard turns on by default (Mainline AUCTION_HOUSE_DEFAULT_FILTERS).
local QUALITY_FILTERS = { "PoorQuality", "CommonQuality", "UncommonQuality", "RareQuality", "EpicQuality",
  "LegendaryQuality", "ArtifactQuality" }

-- Scan state. found/notified live for one AH visit (cleared on close, D-037).
local S = { active = false, queue = {}, qi = 0, sent = 0 }
Steals.state = S
local found, notified, notifiedCheck, verdict = {}, {}, {}, {} -- verdict[id]: the player's own item search (D-051)
local vfound, vnotified = {}, {} -- VENDOR rows (D-077), same lifetime
local wfound, wnotified, wnotifiedCheck = {}, {}, {} -- WANTED / CARRY rows (D-103), same lifetime
Steals.found, Steals.vfound, Steals.wfound = found, vfound, wfound
Steals.NEAR_PCT, Steals.NEAR_MAX = 10, 2 -- isolation for auto-priced wanted lines when the plan block has none (a010 Rule)
Steals.WANTED_TTL = 2 -- s: the wanted set is recomputed at most this often (it walks the ledger once)

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end
local function Money(c) return ns.Plan.Money(c) end

----------------------------------------------------------------------------------------------------
-- Data
----------------------------------------------------------------------------------------------------
local function AHOpen()
  local ahf = _G.AuctionHouseFrame
  return ahf and ahf:IsShown() and ahf or nil
end

-- D-069: Blizzard's item lists (an item or commodity buy page, Sell, Auctions) refresh on every
-- ITEM_SEARCH_RESULTS_UPDATED, whatever item it is for, and a depth check's reply for another item leaves their rows
-- without data (a Lua error on hover). Depth checks send only on the browse list. Feature-detected: if the display
-- mode can't be read, as before.
local function OnBrowseList()
  local ahf, modes = AHOpen(), _G.AuctionHouseFrameDisplayMode
  if not ahf or type(ahf.GetDisplayMode) ~= "function" or type(modes) ~= "table" or modes.Buy == nil then return true end
  local ok, mode = pcall(ahf.GetDisplayMode, ahf)
  if not ok or mode == nil then return true end
  return mode == modes.Buy
end
Steals.OnBrowseList = OnBrowseList -- D-105: the seller sweep sends on the browse list only, too

local lastHouse -- last house detected at an AH (or confidently elsewhere)

-- The house whose steals block is active (D-050): at an AH, or with a confident detection or `/wuwei house N`, the
-- detected house (remembered); otherwise the last remembered one, else 114.
function Steals.ActiveHouse()
  local h, _, confident = ns.House.Detect()
  if h and (confident or AHOpen()) then lastHouse = h return h end
  if AHOpen() then return h end
  return lastHouse or 114
end

-- The steals block of the active plan, or nil (old plan, no data, or no block for this house): then the feature is off.
-- stealsByHouse (0.5.0) wins; `steals` (the 114 block) serves plans without it.
function Steals.Data()
  local p = ns.Plan.Get()
  if not p then return nil end
  local s
  if type(p.stealsByHouse) == "table" then
    local h = Steals.ActiveHouse()
    s = h and p.stealsByHouse[h]
  else
    s = p.steals
  end
  if type(s) ~= "table" or type(s.items) ~= "table" then return nil end
  return s
end

-- Floor-drop guard of a block: pct, max, or nil when the plan has none (then every alert is a STEAL as before).
local function Near(s)
  local n = s and s.near
  if type(n) == "table" and type(n.pct) == "number" and type(n.max) == "number" then return n.pct, n.max end
end

-- "resell @Horde" when the item sells at another house than the active one, else nil.
local function Resale(e, house)
  if type(e.sell) == "number" and e.sell ~= house then return "resell @" .. ns.Plan.HouseName(e.sell) end
end
function Steals.ResaleText(e) return Resale(e, Steals.ActiveHouse()) end

-- D-103: the scan mode. "all" = the pipeline watchlist, with the wanted set at the front of the queue; "wanted" = only
-- the wanted set (active wanted lines and carry buy lines for this house). WuweiDB.stealsMode, default "all".
function Steals.Mode() return ns.db ~= nil and ns.db.stealsMode == "wanted" and "wanted" or "all" end
local function Enabled() return ns.db ~= nil and ns.db.enabled and ns.db.steals ~= false end

-- The pipeline watchlist is in use: All mode and a block for this house.
function Steals.PlanOn() return Enabled() and Steals.Mode() == "all" and Steals.Data() ~= nil end

local wcache -- { house, at, set }
-- id -> wanted entry (ns.Wanted.Set) for the active house, cached for WANTED_TTL s.
function Steals.WantedSet()
  if not (Enabled() and ns.Wanted) then return {} end
  local h, now = Steals.ActiveHouse(), GetTime()
  if wcache and wcache.house == h and now - wcache.at < Steals.WANTED_TTL then return wcache.set end
  local ok, set = pcall(ns.Wanted.Set, h)
  if not ok or type(set) ~= "table" then set = {} end
  wcache = { house = h, at = now, set = set }
  return set
end
function Steals.ResetWanted() wcache = nil end

function Steals.On()
  return Enabled() and (Steals.PlanOn() or next(Steals.WantedSet()) ~= nil) or false
end

local function Valid(e) return type(e) == "table" and type(e.buyMax) == "number" and type(e.fair) == "number" end

----------------------------------------------------------------------------------------------------
-- Confidence (D-059, owner request 2026-11-20): how likely a found steal resells near fair. A product of three
-- factors in [0, 1], each a plain step table so the chat line can say why:
--   gap    : the next listing above it. After your own item search (depth check) the second-lowest buyout is known:
--            second / fair, scaled so >= 80% of fair is full support (the market agrees with fair), floor 0.3.
--            Before it, only the browse row's listing count: 1 listed 0.8, 2 listed 0.6, more 0.4.
--            The only listing, confirmed by a search: 0.85 (nothing undercuts the resale, nothing confirms fair).
--   fair   : sales behind the fair value (n): >= 20 1.0, >= 8 0.85, >= 3 0.7, else 0.5. A fair taken from asking
--            prices (basis "listings", the pipeline's thin rule, D-060) gets 0.4: weaker than any sales count.
--   resale : sales per day (perDay, from the pipeline): >= 3 1.0, >= 1 0.85, >= 0.3 0.7, else 0.5; unknown 0.75.
--   haul   : resale at another house 0.9 (a trip, a second cut model).
-- high >= 60%, med >= 40%, else low. A heuristic, not a calibrated probability: the step values are judgement until
-- the pipeline backtests them against what cheap listings actually sold for.
----------------------------------------------------------------------------------------------------
Steals.CONF_HIGH, Steals.CONF_MED = 0.6, 0.4
Steals.CONF_LISTINGS = 0.4 -- fair factor for a listing-based fair (D-060)

local function Step(v, steps, otherwise)
  if type(v) ~= "number" then return otherwise end
  for _, s in ipairs(steps) do if v >= s[1] then return s[2] end end
  return steps[#steps][3]
end

-- The fair and resale factors, shared with the vendor flip confidence (Vendor.lua, D-061).
function Steals.FairFactor(n, basis)
  if basis == "listings" then return Steals.CONF_LISTINGS end
  return Step(n, { { 20, 1.0 }, { 8, 0.85 }, { 3, 0.7, 0.5 } }, 0.7)
end
function Steals.ResaleFactor(perDay) return Step(perDay, { { 3, 1.0 }, { 1, 0.85 }, { 0.3, 0.7, 0.5 } }, 0.75) end
function Steals.ConfLabel(c) return c >= Steals.CONF_HIGH and "high" or (c >= Steals.CONF_MED and "med" or "low") end

-- f: a found row { price, fair, qty, second?, searched?, n?, perDay?, sell?, basis? }. Returns pct (0-100), label, factors.
function Steals.Confidence(f, house)
  local gap
  if f.searched then
    if type(f.second) == "number" and f.second > 0 then
      gap = math.max(0.3, math.min(1, f.second / f.fair / 0.8))
    else
      gap = 0.85
    end
  else
    gap = (f.qty == 1 and 0.8) or (f.qty == 2 and 0.6) or (type(f.qty) == "number" and 0.4) or 0.6
  end
  local fair, resale = Steals.FairFactor(f.n, f.basis), Steals.ResaleFactor(f.perDay)
  local haul = (type(f.sell) == "number" and house and f.sell ~= house) and 0.9 or 1
  local c = gap * fair * resale * haul
  local label = c >= Steals.CONF_HIGH and "high" or (c >= Steals.CONF_MED and "med" or "low")
  return floor(c * 100 + 0.5), label, { gap = gap, fair = fair, resale = resale, haul = haul }
end

local function ConfText(f)
  local pct, label = Steals.Confidence(f, Steals.ActiveHouse())
  return format(L["confidence %d%% (%s)"], pct, L[label])
end
Steals.ConfText = ConfText

function Steals.Entry(id)
  if Steals.Mode() == "wanted" then return nil end -- D-103: the watchlist isn't used in Wanted mode
  local s = Steals.Data()
  local e = s and s.items[id]
  return Valid(e) and e or nil
end

function Steals.Count()
  if Steals.Mode() == "wanted" then return 0 end
  local s, n = Steals.Data(), 0
  if s then for _, e in pairs(s.items) do if Valid(e) then n = n + 1 end end end
  return n
end

local function Refresh() if ns.Panel and ns.Panel.Refresh then ns.Panel.Refresh() end end

local function ItemLink(id)
  local name, link = C_Item.GetItemInfo(id)
  return link or name or C_Item.GetItemNameByID(id) or ("item:" .. id)
end

----------------------------------------------------------------------------------------------------
-- Harvest: any browse reply (ours or the player's) is checked against the watchlist. No queries.
----------------------------------------------------------------------------------------------------
local lastSound = -huge

local function PlayAlert()
  if ns.db.stealsSound == false then return end
  local now = GetTime()
  if now - lastSound < Steals.SOUND_GAP then return end
  local snd, kits = _G.C_Sound, _G.SOUNDKIT
  if snd and snd.PlaySound then
    lastSound = now
    pcall(snd.PlaySound, (kits and kits.MAP_PING) or Steals.SOUND_FALLBACK)
  end
end

local function Notify(id, e, price, qty, check, f)
  local house = Steals.ActiveHouse()
  local resale = Resale(e, house)
  local tail = ""
  if resale then
    tail = " · " .. resale .. (e.net and (" (net " .. Money(e.net) .. ")") or "")
  end
  if check then
    Say(format(L["%s at %s (%d listed): may be a falling floor; Search to check depth"], ItemLink(id), Money(price), qty) .. tail)
    return
  end
  local pct = floor(price / e.fair * 100 + 0.5)
  local depth = ""
  if qty and select(2, Near(Steals.Data())) then
    depth = " · " .. (qty == 1 and L["only listing"] or format(L["%d listed"], qty))
  end
  Say(format(L["STEAL %s listed at %s · fair %s (%d%%) · alert ≤ %s · Search in the Wuwei panel"], ItemLink(id),
    Money(price), Money(e.fair), pct, Money(e.buyMax)) .. (e.basis == "listings" and L[" · fair from asking prices"] or "")
    .. depth .. tail .. (f and (" · " .. ConfText(f)) or ""))
end

-- One watched item seen at `price` (lowest minPrice over its keys in this reply, `qty` = that row's totalQuantity).
-- Returns true if a new STEAL was announced (the sound-worthy case; a CHECK is quiet, D-051).
function Steals.Observe(id, price, key, qty)
  local e = Steals.Entry(id)
  if not e then return false end
  if type(price) ~= "number" or price <= 0 then -- not a listing (D-041)
    found[id] = nil
    return false
  end
  if S.job and S.job.seen then S.job.seen[id] = true end
  if price > e.buyMax then
    found[id] = nil
    return false
  end
  local _, nearMax = Near(Steals.Data())
  local check = nearMax ~= nil and type(qty) == "number" and qty > nearMax
  local v = verdict[id]
  if v and v.price ~= price then verdict[id], v = nil, nil end -- the listing it judged is gone or changed
  if v then
    if v.floor then
      found[id] = nil
      return false
    end
    check = false -- depth check confirmed it
  end
  local prev = found[id]
  found[id] = { id = id, price = price, key = key, fair = e.fair, buyMax = e.buyMax, pct = price / e.fair, at = GetTime(),
    qty = qty, check = check or nil, net = e.net, sell = e.sell, n = e.n, perDay = e.perDay, basis = e.basis }
  if v and prev and prev.price == price then -- keep what the depth check learned about this listing (D-059)
    found[id].searched, found[id].second = prev.searched, prev.second
  end
  if notified[id] == nil or price < notified[id] or (notifiedCheck[id] and not check) then
    notified[id], notifiedCheck[id] = price, check
    if not v then Notify(id, e, price, qty, check, found[id]) end
    return not check
  end
  return false
end

-- The true vendor price (ItemSparse via Data/Uses.lua) or nil. Never GetItemInfo's value: it can be 4x too high (P-011).
function Steals.VendorPrice(id) return ns.Vendor and ns.Vendor.TrueSell(id) end

-- Pure. Is `price` (per unit) under vendor `sell` by enough to flag? stack = max stack size (nil = unknown: gear rule).
function Steals.VendorWorth(price, sell, stack)
  if not (sell and price and price > 0 and price < sell) then return false end
  local m = sell - price
  if m >= Steals.VENDOR_MIN then return true end
  return (stack or 1) > 1 and m >= math.max(2, Steals.VENDOR_SHARE * sell)
end

local function StackSize(id)
  local I = _G.C_Item
  if not (I and I.GetItemMaxStackSizeByID) then return nil end
  local ok, n = pcall(I.GetItemMaxStackSizeByID, id)
  return ok and type(n) == "number" and n or nil
end

-- One browse row seen at `price` with `qty` units listed: flag it VENDOR when it clears the floor, else drop the row.
-- Returns true for a new or cheaper VENDOR row (sound-worthy).
function Steals.ObserveVendor(id, price, key, qty)
  local sell = Steals.VendorPrice(id)
  if not Steals.VendorWorth(price, sell, StackSize(id)) then vfound[id] = nil return false end
  vfound[id] = { id = id, price = price, key = key, vendor = sell, margin = sell - price, qty = qty,
    pct = price / sell, at = GetTime() }
  if vnotified[id] == nil or price < vnotified[id] then
    vnotified[id] = price
    Say(format(L["VENDOR %s listed at %s · a vendor pays %s (+%s/u, %s listed): buy and sell it to any vendor"],
      ItemLink(id), Money(price), Money(sell), Money(sell - price), tostring(qty or "?")))
    return true
  end
  return false
end

----------------------------------------------------------------------------------------------------
-- WANTED rows (D-103): a wanted line or carry buy line listed at or under its buy limit. Commodities: the browse row's
-- minPrice is the unit price (Blizzard hands it to the commodity buy frame as the unit price,
-- Shared/Blizzard_AuctionHouseFrame.lua:688 -> CommoditiesBuyFrame SetPrice(unitPrice, totalPrice)); a unit under the
-- limit is the deal, and the units under it are counted from the commodity results once loaded (no extra query).
-- Single-listing items with an automatic limit keep the D-051 isolation check; an owner-set limit is the owner's call.
----------------------------------------------------------------------------------------------------
-- true / false from the client's item key info (cached once the AH has shown the item), else the export's hint, else nil.
function Steals.IsCommodity(id, e)
  local AH = C_AuctionHouse
  if AH and AH.GetItemKeyInfo and AH.MakeItemKey then
    local ok, info = pcall(AH.GetItemKeyInfo, AH.MakeItemKey(id))
    if ok and type(info) == "table" and info.isCommodity ~= nil then return info.isCommodity and true or false end
  end
  if e and e.commodity ~= nil then return e.commodity and true or false end
  return nil
end

-- Units at or under `limit` in the loaded commodity results, or nil when none are loaded.
function Steals.CommodityUnder(id, limit)
  local AH = C_AuctionHouse
  if not (AH.GetNumCommoditySearchResults and AH.GetCommoditySearchResultInfo) then return nil end
  local ok, n = pcall(AH.GetNumCommoditySearchResults, id)
  if not (ok and type(n) == "number" and n > 0) then return nil end
  local under, lowest = 0, nil
  for i = 1, n do
    local okr, r = pcall(AH.GetCommoditySearchResultInfo, id, i)
    if okr and type(r) == "table" and type(r.unitPrice) == "number" and type(r.quantity) == "number" then
      if r.unitPrice <= limit then under = under + r.quantity end
      if not lowest or r.unitPrice < lowest then lowest = r.unitPrice end
    end
  end
  return under, lowest
end

local function Auto(e) return e.src == "wanted" and e.basis ~= "set" end

local function WantedLabel(f) return f.check and "CHECK" or (f.src == "carry" and "CARRY" or "WANTED") end
Steals.WantedLabel = WantedLabel

local function NotifyWanted(f)
  local e = f.wanted
  if f.check then
    Say(format(L["%s at %s (%d listed): may be a falling floor; Search to check depth"], ItemLink(f.id), Money(f.price),
      f.qty or 0) .. " · " .. format(L["wanted ≤ %s (%s)"], Money(e.buyMax), e.basis))
    return
  end
  local depth = f.under and format(L[" · %d under"], f.under)
    or (f.qty and (f.commodity and format(L[" · %d units listed"], f.qty) or format(L[" · %d listed"], f.qty))) or ""
  Say(format(L["%s %s listed at %s · ≤ %s (%s)"], WantedLabel(f), ItemLink(f.id), Money(f.price), Money(e.buyMax), e.basis)
    .. ((e.tag and e.src ~= "carry") and (" · " .. e.tag) or "") .. (e.left and format(L[" · ×%d left"], e.left) or "")
    .. depth .. L[" · Search in the Wuwei panel"])
end

-- One wanted item seen at `price` (lowest minPrice in this reply; `qty` = that row's totalQuantity). Returns true for a
-- new or cheaper confirmed row (sound-worthy).
function Steals.ObserveWanted(id, price, key, qty, e)
  if not e then return false end
  if type(price) ~= "number" or price <= 0 then wfound[id] = nil return false end
  if S.job and S.job.seen then S.job.seen[id] = true end
  if price > e.buyMax then wfound[id] = nil return false end
  local commodity = Steals.IsCommodity(id, e)
  local _, nearMax = Near(Steals.Data())
  nearMax = nearMax or Steals.NEAR_MAX
  local check = Auto(e) and commodity == false and type(qty) == "number" and qty > nearMax
  local v = verdict[id]
  if v and v.price ~= price then verdict[id], v = nil, nil end
  if v then
    if v.floor then wfound[id] = nil return false end
    check = false
  end
  local prev = wfound[id]
  local f = { id = id, wanted = e, src = e.src, price = price, key = key, buyMax = e.buyMax, pct = price / e.buyMax,
    qty = qty, at = GetTime(), check = check or nil, commodity = commodity }
  if prev and prev.price == price then f.under, f.searched, f.second = prev.under, prev.searched, prev.second end
  if commodity then f.under = Steals.CommodityUnder(id, e.buyMax) or f.under end
  wfound[id] = f
  if wnotified[id] == nil or price < wnotified[id] or (wnotifiedCheck[id] and not check) then
    wnotified[id], wnotifiedCheck[id] = price, check
    if not v then NotifyWanted(f) end
    return not check
  end
  return false
end

function Steals.Harvest(results)
  if not (Steals.On() and type(results) == "table") then return 0 end
  local s = Steals.PlanOn() and Steals.Data() or nil
  local W = Steals.WantedSet()
  local best, empty = {}, {}
  local vbest, wbest, wempty = {}, {}, {}
  for _, r in ipairs(results) do
    local key = r.itemKey
    local id = key and key.itemID
    local p, q = r.minPrice, r.totalQuantity
    local listed = type(p) == "number" and p > 0 and (type(q) ~= "number" or q > 0)
    if id and W[id] then
      if listed then
        if not wbest[id] or p < wbest[id].minPrice then wbest[id] = r end
      else
        wempty[id] = true
      end
    end
    if s and id and listed and Steals.VendorPrice(id) then
      if not vbest[id] or p < vbest[id].minPrice then vbest[id] = r end
    end
    if s and id and s.items[id] and not W[id] then
      -- SearchForItemKeys (and favorites browse) answer every requested key, including keys with nothing listed:
      -- totalQuantity 0, minPrice 0. Blizzard's list dims those rows ("noneAvailable"). They are not listings (D-041).
      local p, q = r.minPrice, r.totalQuantity
      if type(p) == "number" and p > 0 and (type(q) ~= "number" or q > 0) then
        if not best[id] or p < best[id].minPrice then best[id] = r end
      else
        empty[id] = true
      end
    end
  end
  for id in pairs(empty) do if not best[id] then found[id] = nil end end
  local new = 0
  for id, r in pairs(vbest) do
    if Steals.ObserveVendor(id, r.minPrice, r.itemKey, r.totalQuantity) then new = new + 1 end
  end
  for id, r in pairs(best) do
    if Steals.Observe(id, r.minPrice, r.itemKey, r.totalQuantity) then new = new + 1 end
  end
  for id in pairs(wempty) do if not wbest[id] then wfound[id] = nil end end
  for id, r in pairs(wbest) do
    if Steals.ObserveWanted(id, r.minPrice, r.itemKey, r.totalQuantity, W[id]) then new = new + 1 end
  end
  if new > 0 then PlayAlert() end
  return new
end

-- Rows for the panel, at most `limit`: WANTED/CARRY rows first (the owner's own list, D-103; lowest share of the
-- limit first), then VENDOR rows (certain profit, biggest unit margin first), then STEALs deepest discount first, then
-- CHECKs. An item shows once: as WANTED, else as VENDOR.
local function Group(f)
  if f.check then return 4 end
  if f.wanted then return 1 end
  if f.vendor then return 2 end
  return 3
end
function Steals.Rows(limit)
  local out = {}
  if not Steals.On() then return out end
  for _, f in pairs(wfound) do out[#out + 1] = f end
  for id, f in pairs(vfound) do if not wfound[id] then out[#out + 1] = f end end
  for id, f in pairs(found) do if not vfound[id] and not wfound[id] then out[#out + 1] = f end end
  sort(out, function(a, b)
    local ga, gb = Group(a), Group(b)
    if ga ~= gb then return ga < gb end
    if (a.vendor ~= nil) ~= (b.vendor ~= nil) then return a.vendor ~= nil end
    if a.vendor then
      if a.margin ~= b.margin then return a.margin > b.margin end
      return a.id < b.id
    end
    if (a.check or false) ~= (b.check or false) then return not a.check end -- verified STEALs above CHECKs
    if a.pct ~= b.pct then return a.pct < b.pct end
    return a.id < b.id
  end)
  for i = #out, (limit or Steals.MAX_ROWS) + 1, -1 do out[i] = nil end
  return out
end

----------------------------------------------------------------------------------------------------
-- Jobs
----------------------------------------------------------------------------------------------------
local function ClassJobs(ids, items, jobs, wanted)
  local groups, order = {}, {}
  for _, id in ipairs(ids) do
    local e = items[id]
    if type(e.classID) == "number" then
      local k = e.classID .. ":" .. tostring(e.subclassID)
      if not groups[k] then
        groups[k] = { kind = "class", key = (wanted and "wclass:" or "class:") .. k, classID = e.classID,
          subclassID = e.subclassID, ids = {}, wanted = wanted }
        order[#order + 1] = k
      end
      local g = groups[k].ids
      g[#g + 1] = id
    end
  end
  sort(order)
  for _, k in ipairs(order) do jobs[#jobs + 1] = groups[k] end
end

-- Item keys for one watched item: the ilvl-0 key, plus (gear, item level cached) the key with its item level. Which
-- one the server matches is [TODO-INGAME]; asking for both costs a key slot, not a query.
local function KeysFor(id, e)
  local AH = C_AuctionHouse
  local keys = { AH.MakeItemKey(id) }
  if GEAR[e.classID] then
    local _, _, _, ilvl = C_Item.GetItemInfo(id)
    if type(ilvl) == "number" and ilvl > 0 then keys[2] = AH.MakeItemKey(id, ilvl) end
  end
  return keys
end

-- Stable job list for the current data. keysOK == false (this session) swaps keys chunks for class groups and gear
-- name searches (D-034).
-- D-103: class and subclass of a wanted item from the client's own item data (no dim row needed): GetItemInfoInstant
-- returns ..., classID (6), subClassID (7) for any item the client knows.
local function Meta(id)
  local I = C_Item
  if I and I.GetItemInfoInstant then
    local ok, _, _, _, _, _, cls, sub = pcall(I.GetItemInfoInstant, id)
    if ok and type(cls) == "number" then return { classID = cls, subclassID = sub } end
  end
  return {}
end

-- The wanted set's jobs, always first in the queue (D-103): keys chunks of their own, or (fallback) class groups and
-- gear name searches. Marked wanted = true so the rotation never moves them behind the watchlist.
local function WantedJobs(jobs, ids)
  local meta = {}
  for _, id in ipairs(ids) do meta[id] = Meta(id) end
  if Steals.keysOK ~= false then
    local cur, keys = {}, {}
    local function flush()
      if #cur > 0 then jobs[#jobs + 1] = { kind = "keys", key = "wkeys:" .. cur[1], ids = cur, keys = keys, wanted = true } end
      cur, keys = {}, {}
    end
    for _, id in ipairs(ids) do
      local ks = KeysFor(id, meta[id])
      if #keys + #ks > Steals.CHUNK then flush() end
      cur[#cur + 1] = id
      for _, k in ipairs(ks) do keys[#keys + 1] = k end
    end
    flush()
    return
  end
  local plain = {}
  for _, id in ipairs(ids) do
    if GEAR[meta[id].classID] then
      jobs[#jobs + 1] = { kind = "name", key = "wname:" .. id, ids = { id }, classID = meta[id].classID,
        subclassID = meta[id].subclassID, wanted = true }
    else
      plain[#plain + 1] = id
    end
  end
  ClassJobs(plain, meta, jobs, true)
end

function Steals.BuildJobs()
  local s = Steals.PlanOn() and Steals.Data() or nil
  local W = Steals.WantedSet()
  local jobs = {}
  local wids = ns.Wanted and ns.Wanted.Order(W) or {}
  if #wids > 0 then WantedJobs(jobs, wids) end
  if not s then return jobs end
  local plain, gear = {}, {}
  for id, e in pairs(s.items) do
    if type(id) == "number" and Valid(e) and not W[id] then
      if GEAR[e.classID] then gear[#gear + 1] = id else plain[#plain + 1] = id end
    end
  end
  sort(plain)
  sort(gear)
  if Steals.keysOK ~= false then
    -- Scan order (D-057): the pipeline's rank (best observed yield first), so the first replies cover the items most
    -- likely to be mispriced; unranked items (older plans) follow, non-gear before gear, by item ID as before.
    local all = {}
    for _, id in ipairs(plain) do all[#all + 1] = id end
    for _, id in ipairs(gear) do all[#all + 1] = id end
    local pos = {}
    for i, id in ipairs(all) do pos[id] = i end
    local function rank(id) local r = s.items[id].rank return type(r) == "number" and r or huge end
    sort(all, function(a, b)
      local ra, rb = rank(a), rank(b)
      if ra ~= rb then return ra < rb end
      return pos[a] < pos[b]
    end)
    local ids, keys = {}, {}
    local function flush()
      if #ids > 0 then jobs[#jobs + 1] = { kind = "keys", key = "keys:" .. ids[1], ids = ids, keys = keys } end
      ids, keys = {}, {}
    end
    for _, id in ipairs(all) do
      local ks = KeysFor(id, s.items[id])
      if #keys + #ks > Steals.CHUNK then flush() end
      ids[#ids + 1] = id
      for _, k in ipairs(ks) do keys[#keys + 1] = k end
    end
    flush()
    return jobs
  end
  ClassJobs(plain, s.items, jobs)
  for _, id in ipairs(gear) do
    local e = s.items[id]
    jobs[#jobs + 1] = { kind = "name", key = "name:" .. id, ids = { id }, classID = e.classID, subclassID = e.subclassID }
  end
  return jobs
end

local function Sorts()
  local so = Enum and Enum.AuctionHouseSortOrder
  return { { sortOrder = so and so.Price or 0, reverseSort = false } }
end

local function Filters()
  local f, out = Enum and Enum.AuctionHouseFilter, {}
  if f then for _, name in ipairs(QUALITY_FILTERS) do if f[name] then out[#out + 1] = f[name] end end end
  return out
end

local function ClassFilter(job)
  return { { classID = job.classID, subClassID = job.subclassID } }
end

-- Sends the job's query. Returns false (nothing sent) when a name job's item name isn't cached yet.
local function Send(job)
  local AH = C_AuctionHouse
  if job.kind == "keys" then
    AH.SearchForItemKeys(job.keys, Sorts())
  elseif job.kind == "name" then
    AH.SendBrowseQuery({ searchString = job.name, sorts = Sorts(), filters = Filters(), itemClassFilters = ClassFilter(job) })
  else
    AH.SendBrowseQuery({ searchString = "", sorts = Sorts(), filters = Filters(), itemClassFilters = ClassFilter(job) })
  end
end

----------------------------------------------------------------------------------------------------
-- Scan driver: one query in flight, paced by an OnUpdate ticker while active (never from event handlers).
----------------------------------------------------------------------------------------------------
local ticker

local function Free() return ns.Throttle.Free() end

function Steals.Stop(reason)
  if not S.active then return end
  S.active, S.awaiting, S.result, S.endedAt = false, nil, reason or "stopped", GetTime()
  -- Rotation (D-036): the next scan starts at the first job this one did not finish.
  local nextJob
  for i = math.max(S.qi, 1), #S.queue do
    if not S.queue[i].done and not S.queue[i].wanted then nextJob = S.queue[i] break end -- wanted jobs lead anyway
  end
  if S.kind ~= "check" then -- a Check run has no jobs: it must not reset a partial scan's resume point (D-067)
    Steals.cursor = (reason ~= "done" and nextJob) and nextJob.key or nil
  end
  S.job = nil
  if ticker then ticker:SetScript("OnUpdate", nil) end
  local n = 0
  for _ in pairs(found) do n = n + 1 end
  for id in pairs(wfound) do if not found[id] then n = n + 1 end end
  S.foundCount = n
  if reason == "done" or reason == "budget" or reason == "view" then
    local tail = ""
    if reason == "view" then
      tail = L[" (depth checks paused: an item or sell page is open; Check from the browse list for the rest)"]
    elseif reason == "budget" and ((S.depthSent or 0) > 0 or S.kind == "check") then
      tail = L[" (depth checks stopped at the search budget; Check again in a minute for the rest)"]
    elseif reason == "budget" then
      tail = L[" (partial: search budget; Scan again in a minute to continue)"]
    end
    if (S.depthSent or 0) > 0 then
      tail = tail .. format(L[" · depth checks %d: %d falling floors removed, %d steals confirmed"], S.depthSent,
        S.floors or 0, S.confirmed or 0)
    end
    if (S.namesMissing or 0) > 0 then tail = tail .. format(L[" · %d gear names still loading"], S.namesMissing) end
    Say(format(S.kind == "check" and L["Steals check: %d found · queries: %d%s."] or L["Steals scan: %d found · queries: %d%s."],
      n, S.sent, tail))
  elseif reason == "player" or reason == "search" then
    Say(S.kind == "check" and L["Steals check stopped because you searched; Check again to resume."]
      or L["Steals scan stopped because you searched; Scan again to resume."])
  elseif reason == "cancel" then
    Say(S.kind == "check" and L["Steals check cancelled; Check again to resume."] or L["Steals scan cancelled; Scan again to resume."])
  end
  Refresh()
end

-- Cancel (D-057): the panel's Stop button ("cancel") and every Wuwei Search click ("search", before the search is
-- sent). Stopping first matters: the client's throttled-message queue holds one pending query, and the scan's next
-- send dropped the player's queued item search, leaving Blizzard's buy frame waiting forever [INFER from the
-- AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED/DROPPED events; owner report 2026-11-20]. True when a scan was running.
function Steals.Cancel(reason)
  if not S.active then return false end
  Steals.Stop(reason or "cancel")
  return true
end

function Steals.Active() return S.active end

-- A job is done: on a complete reply, watched items it did not list are no longer for sale (D-037). A failed reply
-- says nothing about them.
local function FinishJob(job)
  if not job or job.done then return end
  job.done = true
  if job.answered and job.full and not job.failed then
    for _, id in ipairs(job.ids) do if not job.seen[id] then found[id], wfound[id] = nil, nil end end
  end
end

-- SearchForItemKeys stays mute: the rest of this scan (and session) uses class groups and gear name searches (D-034).
local function FallBack()
  Steals.keysOK = false
  Say(L["SearchForItemKeys got no answer; using category and name browse for this session."])
  local q = {}
  for i = 1, S.qi do q[i] = S.queue[i] end
  for _, j in ipairs(Steals.BuildJobs()) do q[#q + 1] = j end
  S.queue = q
end

-- Depth phase (D-065). The CHECK rows still open after the last job, deepest discount first: non-commodity items
-- (a commodity search answers as commodity results, which the depth check doesn't read) with cached key info.
-- explicit: the Check button (D-067) runs whatever the automatic setting says.
local function DepthQueue(explicit)
  local q, AH = {}, C_AuctionHouse
  if (ns.db.stealsDepth == false and not explicit) or not (AH.SendSearchQuery and AH.GetItemKeyInfo) then return q end
  for _, f in ipairs(Steals.Rows(huge)) do
    if f.check and type(f.key) == "table" then -- a search always clears check, so a CHECK row is still unsearched
      local ok, info = pcall(AH.GetItemKeyInfo, f.key)
      if ok and type(info) == "table" and info.isCommodity == false then
        q[#q + 1] = { kind = "depth", id = f.id }
      end
    end
  end
  return q
end

-- One depth step: the query in flight answered or timed out, then the next row that is still a CHECK (a browse or a
-- search of your own may have removed or confirmed it meanwhile; a new price is checked at that price). Same pacing
-- and budget rules as the jobs (D-036), its own cap MAX_DEPTH.
local function DepthTick(now)
  if S.awaiting then
    if now - S.sentAt < Steals.TIMEOUT then return end
    S.awaiting = nil -- no answer: leave the row a CHECK
    S.timeouts = (S.timeouts or 0) + 1
  end
  if now - (S.lastSend or -huge) < Steals.GAP then return end
  if S.phase == "restore" then return Steals.Stop(S.restoreReason or "done") end -- its reply came, or it timed out
  -- The last browse reply may still be arriving: an item search sent now would cut it off (D-066).
  if S.di == 0 and now - (S.lastBrowseAt or -huge) < Steals.SETTLE then return end
  local AH = C_AuctionHouse
  if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
    S.waitSince = S.waitSince or now
    if now - S.waitSince > 2 * Steals.TIMEOUT then return Steals.Stop("budget") end
    return
  end
  S.waitSince = nil
  local job, f
  repeat
    S.di = S.di + 1
    job = S.depth[S.di]
    f = job and (wfound[job.id] or found[job.id])
  until not job or (f and f.check and type(f.key) == "table")
  S.job = job
  if not job then return Steals.Restore(now) end
  if not OnBrowseList() then return Steals.Restore(now, "view") end -- D-069: rows stay CHECK
  if S.depthSent >= Steals.MAX_DEPTH or Free() < Steals.RESERVE or not ns.Throttle.Take() then
    return Steals.Restore(now, "budget")
  end
  S.sent, S.depthSent = S.sent + 1, S.depthSent + 1
  S.lastSend, S.sentAt, S.awaiting = now, now, true -- in flight BEFORE the call: replies are synchronous
  local ok, err = pcall(AH.SendSearchQuery, f.key, Sorts(), true)
  if not ok then
    S.awaiting = nil
    S.errors = (S.errors or 0) + 1
    S.lastError = tostring(err)
  end
  Refresh()
end

-- After item searches, Blizzard's browse list can be left saying "Searching" with nothing coming (owner report
-- 2026-11-20): an item search either clears the client's browse results or cut off a reply still arriving. The scan
-- ends as it did before D-065, on a browse reply: the last keys query once more, if a token is free (D-066).
function Steals.Restore(now, reason)
  if S.depthSent == 0 or not S.lastKeys or not ns.Throttle.Take() then return Steals.Stop(reason or "done") end
  S.phase, S.restoreReason = "restore", reason
  S.job = { kind = "restore", keys = S.lastKeys }
  S.sent, S.lastSend, S.sentAt, S.awaiting = S.sent + 1, now, now, true
  local ok, err = pcall(C_AuctionHouse.SearchForItemKeys, S.lastKeys, Sorts())
  if not ok then
    S.awaiting = nil
    S.errors = (S.errors or 0) + 1
    S.lastError = tostring(err)
  end
end

-- The jobs are done: depth-check the CHECK rows (D-065), else the scan ends.
local function StartDepth()
  S.depth, S.di = DepthQueue(), 0
  if #S.depth == 0 then return Steals.Stop("done") end
  S.phase, S.job = "depth", nil
end

-- A depth reply: ITEM_SEARCH_RESULTS_UPDATED for the item in flight. Judges it as the scan's own (quiet) check.
function Steals.OnDepthReply(itemKey)
  local job = S.job
  local mine = S.active and S.awaiting and S.phase == "depth" and job and type(itemKey) == "table"
    and itemKey.itemID == job.id
  local r = Steals.OnItemSearch(itemKey, mine)
  if not mine then return end
  S.awaiting = nil
  if r == "floor" then S.floors = S.floors + 1 elseif r == "steal" then S.confirmed = S.confirmed + 1 end
end

-- One step of the scan. Returns nothing; safe to call any time.
function Steals.Tick()
  if not S.active then return end
  if not AHOpen() or not Steals.On() then return Steals.Stop("closed") end
  local now = GetTime()
  if S.phase then return DepthTick(now) end -- depth checks, then the browse restore (D-065, D-066)
  local job = S.job
  if S.awaiting then
    if now - S.sentAt < Steals.TIMEOUT then return end
    S.awaiting = nil -- no answer: skip this query
    if job and job.kind == "keys" and Steals.keysOK == nil then
      FinishJob(job)
      FallBack()
    else
      S.timeouts = (S.timeouts or 0) + 1
      FinishJob(job)
    end
  end
  if now - (S.lastSend or -huge) < Steals.GAP then return end
  local AH = C_AuctionHouse
  if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
    S.waitSince = S.waitSince or now
    if now - S.waitSince > 2 * Steals.TIMEOUT then return Steals.Stop("budget") end
    return
  end
  S.waitSince = nil

  -- More pages for the current job?
  local wantMore = job and job.answered and not job.done and not job.full and job.pages < Steals.MAX_PAGES
  if not wantMore then
    FinishJob(job)
    -- Next job that can be sent (name jobs need a cached item name).
    repeat
      S.qi = S.qi + 1
      job = S.queue[S.qi]
      if job and job.kind == "name" then
        job.name = C_Item.GetItemNameByID(job.ids[1])
        if not job.name then
          C_Item.RequestLoadItemDataByID(job.ids[1])
          S.namesMissing = (S.namesMissing or 0) + 1
          job.done = true
          job = false
        end
      end
    until job ~= false
    S.job = job
    if not job then return StartDepth() end
  end
  if S.sent >= Steals.MAX_PER_SCAN or Free() < Steals.RESERVE or not ns.Throttle.Take() then
    if not wantMore then S.qi = S.qi - 1 end -- not sent: the next scan starts here
    S.job = S.queue[S.qi]
    return Steals.Stop("budget")
  end
  S.sent, S.lastSend, S.sentAt, S.awaiting = S.sent + 1, now, now, true -- in flight BEFORE the call: replies are synchronous
  local ok, err
  if wantMore then
    job.pages, job.answered = job.pages + 1, false
    ok, err = pcall(AH.RequestMoreBrowseResults)
  else
    job.seen, job.pages, job.answered, job.full = {}, 0, false, false
    if job.kind == "keys" then S.lastKeys = job.keys end -- re-sent after the depth checks (D-066)
    ok, err = pcall(Send, job)
  end
  if not ok then
    S.awaiting = nil
    S.errors = (S.errors or 0) + 1
    if job.kind == "keys" and Steals.keysOK == nil then FinishJob(job) FallBack() else FinishJob(job) end
    S.lastError = tostring(err)
  end
  Refresh()
end

-- A browse reply arrived (or failed): the query in flight is answered.
local function Answered(failed)
  local job = S.job
  if not (S.active and S.awaiting and job) or S.phase == "depth" then return end
  S.awaiting = nil
  job.answered = true
  -- A keys reply holds every requested key (at most CHUNK): it is complete, and RequestMoreBrowseResults after it
  -- only burns queries (D-041). Browse replies page until HasFullBrowseResults.
  job.full = failed and true or job.kind == "keys" or C_AuctionHouse.HasFullBrowseResults()
  if failed then job.failed = true end
  if job.kind == "keys" and not failed then Steals.keysOK = true end
end

-- What both click-started runs need (D-035): the feature on, a list for this house, the AH open, nothing running.
-- Returns the steals block, or nil after saying why.
local function Preflight()
  if not (ns.db and ns.db.enabled) then Say(L["Wuwei is toggled off (/wuwei toggle)."]) return nil end
  local s = Steals.Mode() == "all" and Steals.Data() or nil
  local wanted = next(Steals.WantedSet()) ~= nil
  if not s and Steals.Mode() == "wanted" and not wanted and ns.db.steals ~= false then
    Say(format(L["No active wanted lines for house %s (/wuwei wanted lists them)."], tostring(Steals.ActiveHouse())))
    return nil
  end
  if not s and not wanted then
    local p = ns.Plan.Get()
    if p and type(p.stealsByHouse) == "table" then
      Say(format(L["No steals list for house %s."], tostring(Steals.ActiveHouse())))
    else
      Say(L["No steals list in the current plan."])
    end
    return nil
  end
  if ns.db.steals == false then Say(L["Steals are off (/wuwei steals on)."]) return nil end
  if not AHOpen() then Say(L["Open the auction house first."]) return nil end
  if S.active then Say(L["Steals scan already running."]) return nil end
  local AH = C_AuctionHouse
  if not (AH.SendBrowseQuery and AH.GetBrowseResults and AH.SearchForItemKeys) then
    Say(L["This client lacks the browse API; steals scan unavailable."])
    return nil
  end
  local house = ns.House.Detect()
  if s and s.house and house ~= s.house and not wanted then
    Say(format(L["The steals list is for house %s; you are at %s. Use /wuwei house %s if detection is wrong."],
      tostring(s.house), tostring(house), tostring(s.house)))
    return nil
  end
  return s or true
end

local function Begin(kind, queue)
  S.queue, S.qi, S.sent, S.job, S.awaiting = queue, 0, 0, nil, nil
  S.timeouts, S.errors, S.namesMissing, S.result, S.lastSend, S.waitSince = 0, 0, 0, nil, nil, nil
  S.phase, S.depth, S.di, S.depthSent, S.floors, S.confirmed = nil, nil, 0, 0, 0, 0
  S.lastKeys, S.restoreReason, S.kind = nil, nil, kind
  S.active, S.startedAt = true, GetTime()
  if ns.Panel and ns.Panel.SetMode then ns.Panel.SetMode("steals", true) end
  if ticker then ticker:SetScript("OnUpdate", function() Steals.Tick() end) end
end

-- Start a scan (the panel button and `/wuwei steals scan`). Click-started only (D-035).
function Steals.Scan()
  if not Preflight() then return false end
  Steals.ResetWanted() -- a fresh wanted set for the click (a buy may have filled a line)
  local all = Steals.BuildJobs()
  if #all == 0 then Say(L["No steals list in the current plan."]) return false end
  -- The wanted jobs first, always (D-103); the watchlist rotates so it starts where the last partial scan stopped.
  local q, jobs = {}, {}
  for _, j in ipairs(all) do if j.wanted then q[#q + 1] = j else jobs[#jobs + 1] = j end end
  local start = 1
  for i, j in ipairs(jobs) do if j.key == Steals.cursor then start = i end end
  for i = start, #jobs do q[#q + 1] = jobs[i] end
  for i = 1, start - 1 do q[#q + 1] = jobs[i] end
  Begin("scan", q)
  Steals.Tick()
  return true
end

-- CHECK rows the Check button would search now (D-067).
function Steals.CheckCount()
  if not (Steals.On() and AHOpen()) or S.active then return 0 end
  return #DepthQueue(true)
end

-- Check (D-067; the panel's Check button and `/wuwei steals check`): only the depth phase, on the CHECK rows open now,
-- whatever `stealsDepth` says. Same budget per click (MAX_DEPTH, the shared throttle and its reserve), the same settle
-- and restore (the restore re-sends the checked rows' keys, at most CHUNK). For a scan or a check the budget cut short:
-- click again a minute later.
function Steals.Check()
  if not Preflight() then return false end
  if not OnBrowseList() then -- D-069
    Say(L["Go back to the browse list to Check: Blizzard's item and sell pages break under background item searches."])
    return false
  end
  local q = DepthQueue(true)
  if #q == 0 then Say(L["No CHECK rows to check."]) return false end
  local keys = {}
  for _, d in ipairs(q) do
    local f = found[d.id]
    if #keys < Steals.CHUNK and f and type(f.key) == "table" then keys[#keys + 1] = f.key end
  end
  Begin("check", {})
  S.phase, S.depth, S.lastKeys = "depth", q, keys
  Steals.Tick()
  return true
end

----------------------------------------------------------------------------------------------------
-- Status text (panel second line, /wuwei status, /wuwei steals)
----------------------------------------------------------------------------------------------------
local function Ago(t) return ns.Plan.AgeText(floor(GetTime() - t)) end

function Steals.Stopped()
  local r = S.result
  return r == "player" or r == "search" or r == "cancel"
end

local function WantedCount()
  local n = 0
  for _ in pairs(Steals.WantedSet()) do n = n + 1 end
  return n
end
Steals.WantedCount = WantedCount

-- D-106: in Wanted mode, " · sets: faire, smuggle" (the active catalog sets); nothing when the data has no catalog.
local function SetsSuffix()
  local W = ns.Wanted
  if Steals.Mode() ~= "wanted" or not (W and W.HasSets) then return "" end
  local ok, has = pcall(W.HasSets)
  if not (ok and has) then return "" end
  local ok2, ids = pcall(W.ActiveIDs)
  if not (ok2 and type(ids) == "table") then return "" end
  return format(L[" · sets: %s"], #ids > 0 and table.concat(ids, ", ") or L["none"])
end

local StatusBody

function Steals.StatusText()
  local text = StatusBody()
  if text == "" then return text end
  return text .. SetsSuffix()
end

function StatusBody()
  if not Steals.On() then return "" end
  if (Steals.Mode() == "wanted" or not Steals.PlanOn()) and not S.active then -- D-103: only the wanted set to scan
    local n = 0
    for _ in pairs(wfound) do n = n + 1 end
    if S.endedAt then
      return format(L["Wanted: %d found · %d looked for · scanned %s ago · queries: %d%s"], n, WantedCount(), Ago(S.endedAt),
        S.sent, (S.result == "budget" or S.result == "view") and L[" · partial"] or (Steals.Stopped() and L[" · stopped"] or ""))
    end
    return format(L["Wanted: %d looked for here · Scan wanted to check"], WantedCount())
  end
  if S.active and S.phase then
    return format(L["Steals: checking depth %d/%d..."], math.min(math.max(S.di, 1), #S.depth), #S.depth)
  end
  if S.active then return format(L["Steals: scanning %d/%d..."], math.max(S.qi, 1), #S.queue) end
  local n, nw = 0, WantedCount()
  for _ in pairs(found) do n = n + 1 end
  for id in pairs(wfound) do if not found[id] then n = n + 1 end end
  if S.endedAt then
    return format(L["Steals: %d found · scanned %s ago · queries: %d%s"], n, Ago(S.endedAt), S.sent,
      (S.result == "budget" or S.result == "view") and L[" · partial"] or (Steals.Stopped() and L[" · stopped"] or ""))
  end
  if n > 0 then return format(L["Steals: %d found in browsed results · %d watched"], n, Steals.Count()) end
  return format(L["Steals: %d watched · Scan steals to check"], Steals.Count())
    .. (nw > 0 and format(L[" · %d wanted first"], nw) or "")
end

function Steals.StatusLine()
  local s = Steals.Data()
  local nw = WantedCount()
  local wanted = (Steals.Mode() == "wanted" or nw > 0) and format(L[" · scan: %s (%d wanted here)"], Steals.Mode(), nw) or ""
  if not s or Steals.Mode() == "wanted" then
    if Steals.Mode() == "wanted" then
      return format(L["steals: %s"], ns.db.steals == false and "off" or "on") .. wanted
    end
    local p = ns.Plan.Get()
    if p and type(p.stealsByHouse) == "table" then
      return format(L["steals: no list for house %s"], tostring(Steals.ActiveHouse())) .. wanted
    end
    return L["steals: no list in the current plan"] .. wanted
  end
  local age = ns.Plan.ParseTime(s.generated)
  return format(L["steals: %s · %d watched (house %s, %s old) · sound %s · depth checks %s"], ns.db.steals == false and "off" or "on",
    Steals.Count(), tostring(s.house or Steals.ActiveHouse()), age and ns.Plan.AgeText(math.max(0, GetServerTime() - age)) or "?",
    ns.db.stealsSound == false and "off" or "on", ns.db.stealsDepth == false and "off" or "on") .. wanted
end

-- Tooltip line for an item that is only in the steals list (D-039; the plan line wins elsewhere).
function Steals.TooltipLine(id)
  if not Steals.On() then return nil end
  local e = Steals.Entry(id)
  if not e then return nil end
  local Plan = ns.Plan
  local parts = { Plan.Colorize("STEAL", "STEAL ≤ " .. Money(e.buyMax)),
    "fair " .. Money(e.fair) .. (e.n and (" (n " .. e.n .. ")") or "") }
  local s = Steals.Data()
  local house = Steals.ActiveHouse()
  local resale = Resale(e, house)
  if resale then parts[#parts + 1] = resale .. (e.net and (" net " .. Money(e.net)) or "") end
  if found[id] then parts[#parts + 1] = "live " .. Money(found[id].price) end
  if s.house and house ~= s.house then parts[#parts + 1] = "(" .. tostring(s.house) .. ")" end
  local t = Plan.ParseTime(s.generated)
  parts[#parts + 1] = t and Plan.AgeText(math.max(0, GetServerTime() - t)) or "?"
  return "Wuwei: " .. concat(parts, " · ")
end

----------------------------------------------------------------------------------------------------
-- /wuwei steals [on|off|scan|check|stop|sound [on|off]|depth [on|off]]
----------------------------------------------------------------------------------------------------
-- D-103: "wanted" or "all"; refused while a scan runs (its queue was built for the other mode).
function Steals.SetMode(mode)
  if S.active then Say(L["Stop the scan first (its queue is for the other mode)."]) return false end
  ns.db.stealsMode = mode == "wanted" and "wanted" or nil
  Steals.ResetWanted()
  return true
end

function Steals.Slash(arg)
  local sub, rest = (arg or ""):lower():match("^(%S*)%s*(%S*)")
  if sub == "on" then
    ns.db.steals = true
  elseif sub == "off" then
    ns.db.steals = false
    Steals.Stop("off")
  elseif sub == "scan" then
    Steals.Scan()
    return
  elseif sub == "check" then
    Steals.Check()
    return
  elseif sub == "stop" or sub == "cancel" then
    if not Steals.Cancel("cancel") then Say(L["No steals scan running."]) end
    return
  elseif sub == "sound" then
    if rest == "on" then ns.db.stealsSound = true
    elseif rest == "off" then ns.db.stealsSound = false
    else ns.db.stealsSound = ns.db.stealsSound == false end
  elseif sub == "wanted" or sub == "all" then -- D-103: the scan mode
    Steals.SetMode(sub)
  elseif sub == "depth" then -- automatic depth checks after a scan (D-065), default on
    if rest == "on" then ns.db.stealsDepth = true
    elseif rest == "off" then ns.db.stealsDepth = false
    else ns.db.stealsDepth = ns.db.stealsDepth == false end
  elseif sub ~= "" then
    Say(L["usage: /wuwei steals [on | off | wanted | all | scan | check | stop | sound [on|off] | depth [on|off]]"])
    return
  end
  Say(Steals.StatusLine())
  local st = Steals.StatusText()
  if st ~= "" then Say(st) end
  Refresh()
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
-- Depth check (D-051): the player's own item search (Search click, Blizzard's buy frame) loaded every listing of one
-- watched item. Read them (no query from here) and judge whether a cheap price stands alone or is a falling floor.
local function Lowest(itemKey, pct)
  local AH = C_AuctionHouse
  local ok, n = pcall(AH.GetNumItemSearchResults, itemKey)
  if not (ok and type(n) == "number" and n > 0) then return nil end
  local rows, lowest = {}, huge
  for i = 1, n do
    local okr, r = pcall(AH.GetItemSearchResultInfo, itemKey, i)
    local b = okr and type(r) == "table" and r.buyoutAmount
    if type(b) == "number" and b > 0 then -- bid-only rows have no buyout
      rows[#rows + 1] = { b, type(r.quantity) == "number" and r.quantity > 0 and r.quantity or 1 }
      if b < lowest then lowest = b end
    end
  end
  if #rows == 0 then return nil end
  local cap, count = lowest * (1 + pct / 100), 0
  for _, r in ipairs(rows) do if r[1] <= cap then count = count + r[2] end end
  -- The next price a buyer would pay after the cheapest unit (D-059): another unit of the cheapest row, else the
  -- lowest other row. nil when the cheapest is the only unit listed.
  local second
  for _, r in ipairs(rows) do
    if r[1] == lowest and r[2] > 1 then second = lowest end
  end
  if not second then
    local seenLowest = false
    for _, r in ipairs(rows) do
      if r[1] == lowest and not seenLowest then seenLowest = true
      elseif not second or r[1] < second then second = r[1] end
    end
  end
  return lowest, count, second
end

-- auto: the scan's own depth check (D-065): a falling floor is counted, not announced; a confirmed steal also sounds.
-- Returns "floor" | "steal" | "over" when it judged the item, else nil.
-- Units with a buyout at or under `limit` in the loaded item results (a wanted line's "N under").
local function ItemUnder(itemKey, limit)
  local AH, under = C_AuctionHouse, 0
  local ok, n = pcall(AH.GetNumItemSearchResults, itemKey)
  for i = 1, (ok and type(n) == "number") and n or 0 do
    local okr, r = pcall(AH.GetItemSearchResultInfo, itemKey, i)
    local b = okr and type(r) == "table" and r.buyoutAmount
    if type(b) == "number" and b > 0 and b <= limit then
      under = under + (type(r.quantity) == "number" and r.quantity > 0 and r.quantity or 1)
    end
  end
  return under
end

-- D-103: an item search of a wanted item (the scan's depth check or the player's own Search). An auto-priced line keeps
-- the D-051 isolation rule; an owner-priced line only learns how many units sit under its limit.
local function JudgeWanted(itemKey, id, e, quiet)
  local AH = C_AuctionHouse
  local pct, nearMax = Near(Steals.Data())
  pct, nearMax = pct or Steals.NEAR_PCT, nearMax or Steals.NEAR_MAX
  local lowest, count, second = Lowest(itemKey, pct)
  if not lowest then return end
  local tail = ""
  if AH.HasFullItemSearchResults then
    local ok, full = pcall(AH.HasFullItemSearchResults, itemKey)
    if ok and full == false then tail = L[" (partial results)"] end
  end
  local v = verdict[id]
  if lowest > e.buyMax then
    verdict[id], wfound[id] = nil, nil
    return "over"
  end
  if Auto(e) and count > nearMax then
    if not quiet and not (v and v.floor and v.price == lowest and v.count == count) then
      Say(format(L["%s: %d listed within %d%% of %s: falling floor, not a deal at the auto price"], ItemLink(id), count, pct,
        Money(lowest)) .. tail)
    end
    verdict[id], wfound[id] = { floor = true, price = lowest, count = count }, nil
    return "floor"
  end
  local f = wfound[id]
  if not (f and f.price == lowest) then
    f = { id = id, wanted = e, src = e.src, price = lowest, key = itemKey, buyMax = e.buyMax, pct = lowest / e.buyMax,
      qty = count, at = GetTime(), commodity = false }
    wfound[id] = f
  end
  f.check, f.searched, f.second, f.under = nil, true, second, ItemUnder(itemKey, e.buyMax)
  if not (v and not v.floor and v.price == lowest and v.count == count) then
    Say(format(L["%s: %s confirmed, %d under %s · lowest %s"], ItemLink(id), WantedLabel(f), f.under, Money(e.buyMax),
      Money(lowest)) .. tail)
    if quiet then PlayAlert() end
  end
  verdict[id] = { price = lowest, count = count }
  wnotified[id], wnotifiedCheck[id] = math.min(wnotified[id] or lowest, lowest), false
  return "steal"
end

function Steals.OnItemSearch(itemKey, auto)
  if not Steals.On() or type(itemKey) ~= "table" then return end
  local id = itemKey.itemID
  local we = id and Steals.WantedSet()[id]
  if we and C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetItemSearchResultInfo then
    return JudgeWanted(itemKey, id, we, auto)
  end
  local e = id and Steals.Entry(id)
  local s = Steals.Data()
  local pct, nearMax = Near(s)
  local AH = C_AuctionHouse
  if not (e and pct and AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then return end
  local lowest, count, second = Lowest(itemKey, pct)
  if not lowest then return end
  local partial = false
  if AH.HasFullItemSearchResults then
    local ok, full = pcall(AH.HasFullItemSearchResults, itemKey)
    partial = ok and full == false
  end
  local tail = partial and L[" (partial results)"] or ""
  local v = verdict[id]
  if count > nearMax then
    if not auto and not (v and v.floor and v.price == lowest and v.count == count) then
      Say(format(L["%s: %d listed within %d%% of %s: falling floor, not a steal"], ItemLink(id), count, pct, Money(lowest)) .. tail)
    end
    verdict[id] = { floor = true, price = lowest, count = count }
    found[id] = nil
    return "floor"
  elseif lowest <= e.buyMax then
    local f = found[id]
    if f and f.price == lowest then
      f.check = nil
    else
      f = { id = id, price = lowest, key = itemKey, fair = e.fair, buyMax = e.buyMax, pct = lowest / e.fair,
        at = GetTime(), qty = count, net = e.net, sell = e.sell, n = e.n, perDay = e.perDay, basis = e.basis }
      found[id] = f
    end
    f.searched, f.second = true, second
    if not (v and not v.floor and v.price == lowest and v.count == count) then
      local nextText = second and format(L[" · next %s (%.1fx)"], Money(second), second / lowest) or L[" · only listing"]
      Say(format(L["%s: STEAL confirmed, %d near %s"], ItemLink(id), count, Money(lowest)) .. nextText .. " · "
        .. ConfText(f) .. tail)
      if auto then PlayAlert() end
    end
    verdict[id] = { price = lowest, count = count }
    notified[id], notifiedCheck[id] = math.min(notified[id] or lowest, lowest), false
    return "steal"
  else
    verdict[id] = nil -- above the alert price: not a steal (D-037)
    found[id] = nil
    return "over"
  end
end

-- The player started a browse of their own (search bar, category, re-sort, favorites): stop, don't overwrite it.
function Steals.OnPlayerBrowse()
  if S.active then Steals.Stop("player") end
end

local function Hook(ahf)
  if not ahf or Steals.hooked == ahf then return end
  Steals.hooked = ahf
  local function safe(fn) return function(...) pcall(fn, ...) end end
  if type(ahf.SendBrowseQueryInternal) == "function" then
    hooksecurefunc(ahf, "SendBrowseQueryInternal", safe(Steals.OnPlayerBrowse))
  end
  if type(ahf.QueryItem) == "function" then -- item search: a browse-row click, or Blizzard's buy-frame refresh
    hooksecurefunc(ahf, "QueryItem", safe(function() Steals.Cancel("search") end))
  end
  if type(ahf.QueryAll) == "function" then
    hooksecurefunc(ahf, "QueryAll", safe(function(_, ctx)
      local c = _G.AuctionHouseSearchContext
      if c and ctx == c.AllFavorites then Steals.OnPlayerBrowse() end
    end))
  end
end

-- Gear keys need the item level, and the name fallback needs the name (D-034): ask the client for uncached gear
-- early (client-side item data, not an AH query) so the first scan can use them.
local function PreloadGear()
  local s = Steals.Data()
  if not s then return end
  for id, e in pairs(s.items) do
    if Valid(e) and GEAR[e.classID] and not C_Item.GetItemInfo(id) then C_Item.RequestLoadItemDataByID(id) end
  end
end

local function Clear()
  for k in pairs(found) do found[k] = nil end
  for k in pairs(notified) do notified[k] = nil end
  for k in pairs(notifiedCheck) do notifiedCheck[k] = nil end
  for k in pairs(verdict) do verdict[k] = nil end
  for k in pairs(vfound) do vfound[k] = nil end
  for k in pairs(vnotified) do vnotified[k] = nil end
  for k in pairs(wfound) do wfound[k] = nil end
  for k in pairs(wnotified) do wnotified[k] = nil end
  for k in pairs(wnotifiedCheck) do wnotifiedCheck[k] = nil end
  wcache = nil
end

-- D-103: commodity results loaded for an item (the player's Search, Blizzard's buy frame): a wanted item's units under
-- its limit are counted, and a cheapest unit under the limit is a WANTED row even if no browse reply showed it.
function Steals.OnCommodityResults(itemID)
  if not (Steals.On() and type(itemID) == "number") then return end
  local e = Steals.WantedSet()[itemID]
  if not e then return end
  local under, lowest = Steals.CommodityUnder(itemID, e.buyMax)
  if not lowest then return end
  if lowest > e.buyMax then wfound[itemID] = nil return end
  if Steals.ObserveWanted(itemID, lowest, C_AuctionHouse.MakeItemKey(itemID), nil, e) then PlayAlert() end
  if wfound[itemID] then wfound[itemID].under, wfound[itemID].commodity = under, true end
end

local H = {}
function H.AUCTION_HOUSE_SHOW()
  Clear()
  S.endedAt, S.result, S.sent = nil, nil, 0
  Hook(_G.AuctionHouseFrame)
  if Steals.On() then PreloadGear() end
end
function H.AUCTION_HOUSE_CLOSED()
  Steals.Stop("closed")
  Clear()
end
function H.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
  S.lastBrowseAt = GetTime()
  if Steals.On() then Steals.Harvest(C_AuctionHouse.GetBrowseResults()) end
  Answered(false)
end
function H.AUCTION_HOUSE_BROWSE_RESULTS_ADDED(added)
  S.lastBrowseAt = GetTime()
  if Steals.On() then Steals.Harvest(added) end
  Answered(false)
end
function H.ITEM_SEARCH_RESULTS_UPDATED(itemKey) Steals.OnDepthReply(itemKey) end
function H.COMMODITY_SEARCH_RESULTS_UPDATED(itemID) Steals.OnCommodityResults(itemID) end
function H.AUCTION_HOUSE_BROWSE_FAILURE() Answered(true) end
function H.AUCTION_HOUSE_NEW_RESULTS_RECEIVED(itemKey)
  if itemKey == nil then Answered(false) end -- nil payload = a browse query (doc comment)
end

function Steals.Init()
  if Steals.events then return end
  local ev = CreateFrame("Frame")
  for name in pairs(H) do ev:RegisterEvent(name) end
  ev:SetScript("OnEvent", function(_, event, ...)
    if not ns.db then return end
    local ok, err = pcall(H[event], ...)
    if not ok then S.lastError = tostring(err) end
    if event ~= "AUCTION_HOUSE_CLOSED" then Refresh() end
  end)
  Steals.events = ev
  ticker = CreateFrame("Frame")
end
