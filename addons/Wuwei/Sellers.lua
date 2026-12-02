-- Seller sightings (SPEC D-105): the hourly API snapshots carry no seller, so sellers are recorded where the client
-- already sees them, in item and commodity search results (`owners`, `totalNumberOfOwners`). ReplicateItems was
-- rejected as a seller source (reference/auction-house.md, checklist 97).
--
-- Capture: every ITEM_SEARCH_RESULTS_UPDATED/ADDED and COMMODITY_SEARCH_RESULTS_UPDATED/ADDED, whoever searched
-- (Blizzard's own UI included), on any character, while the house is known with confidence and is 114 or 117.
-- One packed row per result row (the private pipeline parses this exactly):
--   WuweiDB.sellers = { v = 1, names = { "Name Surname", ... }, rows = { "<row>", ... },
--                       lastSweep = { ts, house, done, total } }          -- lastSweep optional
--   row = "<ts>,<house>,<src>,<kind>,<itemID>,<qty>,<unit>,<band>,<auctionID>,<total>,<owners>"
--     src  "sweep" (the item the seller sweep has in flight) | "search";  kind "c" commodity | "i" item
--     unit per-unit copper (commodity unitPrice; item floor(buyoutAmount / quantity), 0 without a buyout)
--     band Enum.AuctionHouseTimeLeftBand (Short 0, Medium 1, Long 2, VeryLong 3) for items; "" for commodities
--          (they report timeLeftSeconds, and Blizzard's UI has no seconds -> band mapping to copy)
--     total totalNumberOfOwners as reported;  owners = indexes into `names`, ";"-joined ("" if none)
-- Own auctions: the "player" token and names in WuweiDB.names (D-104, compared via MailLog.Norm) are removed; a row
-- left with no owner that is flagged as ours (containsOwnerItem, containsAccountItem, numOwnerItems > 0, or an owner
-- removed) and whose total is covered by the removed names is dropped.
-- Dedup: a row whose (auctionID, qty, unit) was recorded in the last DEDUP s is skipped (seeded from stored rows at
-- load, so a /reload doesn't double them). Cap: KEEP rows, oldest dropped. At load, rows with ts <= ns.SELLERS.through
-- (Data/Carry.lua, the pipeline's import stamp) are dropped and `names` is compacted.
--
-- Seller sweep (owner-started: the Steals tab button or `/wuwei sellers sweep`): one SendSearchQuery per item of
-- ns.SELLERS.items (fallback: carry + wanted item ids), one in flight, GAP s apart, through the shared search throttle
-- (Panel.lua, D-034) and leaving RESERVE tokens for the player's own searches. It waits (never sends) while a steals
-- scan runs, while a Blizzard item or sell page is open (D-069), for YIELD s after the player's own search, for SETTLE
-- s after a browse reply (D-066), and while the client's throttled-message queue is busy. AH close stops it; the next
-- start resumes where it stopped for the same list and house.
--
-- Never calls a HasRestrictions API. Writes only WuweiDB.sellers. No name is printed, exported or put in the ledger.
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, huge, format, concat = math.floor, math.huge, string.format, table.concat
local GetTime = GetTime

local Sellers = {}
ns.Sellers = Sellers

Sellers.VERSION = 1
Sellers.KEEP = 30000     -- rows kept (oldest dropped first)
Sellers.DEDUP = 3600     -- s: the same (auctionID, qty, unit) is recorded once per this window
Sellers.SEEN_MAX = 20000 -- dedup keys before expired ones are swept out
Sellers.HOUSES = { [114] = true, [117] = true }
-- Sweep pacing
Sellers.GAP = 0.8        -- s between sends
Sellers.TIMEOUT = 5      -- s without a reply: skip the item
Sellers.RESERVE = 30     -- shared throttle tokens left for the player (as Steals.RESERVE, D-036)
Sellers.SETTLE = 1.5     -- s after a browse reply before an item search (D-066)
Sellers.YIELD = 3        -- s after the player's own search

local function Say(msg) print("|cff00ccffWuwei|r " .. msg) end

local function Secret(v) return issecretvalue and issecretvalue(v) and true or false end

local function Num(v)
  if Secret(v) then return nil end
  if type(v) ~= "number" or v ~= v or v < 0 or v >= 2 ^ 53 then return nil end
  return v
end

local function Str(v)
  if Secret(v) then return nil end
  return type(v) == "string" and v ~= "" and v or nil
end

local function Bool(v)
  if Secret(v) then return false end
  return v == true
end

local function Call(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)
end

local function Int(v) return tostring(floor(v)) end

local function Now()
  local ok, t = Call(GetServerTime)
  return ok and Num(t) or 0
end

local function AHOpen()
  local ahf = _G.AuctionHouseFrame
  return ahf and ahf.IsShown and ahf:IsShown() and ahf or nil
end

local function Refresh() if ns.Panel and ns.Panel.Refresh then pcall(ns.Panel.Refresh) end end

-- The house being searched: 114 or 117, detected with confidence (deposit quote, map/zone, override), else nil.
function Sellers.House()
  if not (ns.House and ns.House.Detect) then return nil end
  local ok, h, _, confident = pcall(ns.House.Detect)
  if ok and confident and Sellers.HOUSES[h] then return h end
  return nil
end

----------------------------------------------------------------------------------------------------
-- Store
----------------------------------------------------------------------------------------------------
local function Store(create)
  local db = ns.db
  if type(db) ~= "table" then return nil end
  local s = db.sellers
  if type(s) ~= "table" or s.v ~= Sellers.VERSION then
    if not create then return nil end
    s = { v = Sellers.VERSION, names = {}, rows = {} }
    db.sellers = s
  end
  if type(s.names) ~= "table" then s.names = {} end
  if type(s.rows) ~= "table" then s.rows = {} end
  return s
end
Sellers.Store = Store

local idxOf, idxFor -- name -> index, built for the names table idxFor
local function Intern(s, name)
  if idxFor ~= s.names then
    idxOf, idxFor = {}, s.names
    for i, n in ipairs(s.names) do if idxOf[n] == nil then idxOf[n] = i end end
  end
  local i = idxOf[name]
  if not i then
    i = #s.names + 1
    s.names[i] = name
    idxOf[name] = i
  end
  return i
end

local seen, seenN = {}, 0 -- dedup: "auctionID:qty:unit" -> ts

local function Seen(key, ts)
  local t = seen[key]
  return t and ts - t < Sellers.DEDUP
end

local function Mark(key, ts)
  if not seen[key] then seenN = seenN + 1 end
  seen[key] = ts
  if seenN > Sellers.SEEN_MAX then
    local keep, n = {}, 0
    for k, t in pairs(seen) do if ts - t < Sellers.DEDUP then keep[k] = t n = n + 1 end end
    seen, seenN = keep, n
  end
end

-- Drops the oldest rows down to KEEP (rows are appended in time order).
local function Cap(rows)
  local over = #rows - Sellers.KEEP
  if over <= 0 then return 0 end
  local n = #rows
  for i = 1, n - over do rows[i] = rows[i + over] end
  for i = n - over + 1, n do rows[i] = nil end
  return over
end

-- ts, auctionID, qty, unit of a packed row (nil if it doesn't parse).
local function Fields(row)
  if type(row) ~= "string" then return nil end
  local ts, qty, unit, auc = row:match("^(%d+),[^,]*,[^,]*,[^,]*,[^,]*,([^,]*),([^,]*),[^,]*,([^,]*),")
  return tonumber(ts), auc, qty, unit
end

-- Load-time housekeeping: rows at or before `through` (default ns.SELLERS.through) go, the cap applies, and `names`
-- is compacted to the names the remaining rows use (re-indexed in order of first use). Returns rows dropped.
function Sellers.Prune(through)
  local s = Store()
  if not s then return 0 end
  if through == nil then through = type(ns.SELLERS) == "table" and Num(ns.SELLERS.through) or nil end
  local keep, dropped = {}, 0
  for _, row in ipairs(s.rows) do
    local ts = Fields(row)
    if ts and not (through and ts <= through) then keep[#keep + 1] = row else dropped = dropped + 1 end
  end
  dropped = dropped + Cap(keep)
  local map, names = {}, {}
  for k, row in ipairs(keep) do
    local head, owners = row:match("^(.*,)([^,]*)$")
    if owners and owners ~= "" then
      local parts = {}
      for x in owners:gmatch("[^;]+") do
        local i = tonumber(x)
        local name = i and s.names[i]
        if name then
          local j = map[i]
          if not j then j = #names + 1 names[j] = name map[i] = j end
          parts[#parts + 1] = j
        end
      end
      keep[k] = head .. concat(parts, ";")
    end
  end
  s.rows, s.names = keep, names
  idxFor = nil
  return dropped
end

-- Re-seeds the dedup window from the stored rows of the last DEDUP s.
local function Seed()
  seen, seenN = {}, 0
  local s = Store()
  if not s then return end
  local now = Now()
  for i = #s.rows, 1, -1 do
    local ts, auc, qty, unit = Fields(s.rows[i])
    if not ts or now - ts >= Sellers.DEDUP then break end
    local key = auc .. ":" .. qty .. ":" .. unit
    if not seen[key] then seen[key] = ts seenN = seenN + 1 end
  end
end

----------------------------------------------------------------------------------------------------
-- Capture
----------------------------------------------------------------------------------------------------
local SW = { active = false, list = {}, i = 1, done = 0 } -- sweep state
Sellers.sweep = SW

local function OwnNames()
  local set, t = {}, ns.db and type(ns.db.names) == "table" and ns.db.names
  local norm = ns.MailLog and ns.MailLog.Norm
  for _, full in pairs(t or {}) do
    local n = norm and norm(full)
    if n then set[n] = true end
  end
  return set
end

-- The owners other than us, and how many were removed as ours.
local function Owners(list, own)
  local kept, removed = {}, 0
  if Secret(list) or type(list) ~= "table" then return kept, 0 end
  local norm = ns.MailLog and ns.MailLog.Norm
  for _, o in ipairs(list) do
    local n = Str(o)
    if n then
      local key = norm and norm(n)
      if n == "player" or (key and own[key]) then removed = removed + 1 else kept[#kept + 1] = n end
    end
  end
  return kept, removed
end

-- One result row -> a packed row in s.rows, or nothing (secret, malformed, ours, or a duplicate). Returns true if added.
local function Record(ctx, kind, id, r, qty, unit, band)
  local auc, total = Num(r.auctionID), Num(r.totalNumberOfOwners)
  if not (auc and total and qty and unit) then return false end
  qty, unit, auc, total = floor(qty), floor(unit), floor(auc), floor(total)
  local key = auc .. ":" .. qty .. ":" .. unit
  if Seen(key, ctx.ts) then return false end
  local kept, removed = Owners(r.owners, ctx.own)
  local ours = Bool(r.containsOwnerItem) or Bool(r.containsAccountItem) or (Num(r.numOwnerItems) or 0) > 0 or removed > 0
  if #kept == 0 and ours and total <= removed then return false end
  local idx = {}
  for k, n in ipairs(kept) do idx[k] = Intern(ctx.s, n) end
  local src = (SW.active and SW.inflight and SW.inflight.id == id) and "sweep" or "search"
  local s = ctx.s
  s.rows[#s.rows + 1] = concat({ Int(ctx.ts), ctx.house, src, kind, Int(id), Int(qty), Int(unit), band, Int(auc), Int(total),
    concat(idx, ";") }, ",")
  Mark(key, ctx.ts)
  if src == "sweep" then SW.rows = (SW.rows or 0) + 1 end
  return true
end

local function Context()
  local house = Sellers.House()
  if not house then return nil end
  local s = Store(true)
  if not s then return nil end
  return { s = s, house = house, ts = Now(), own = OwnNames() }
end

-- Item search results for itemKey. Returns rows added.
function Sellers.CaptureItems(itemKey)
  local AH = C_AuctionHouse
  if type(itemKey) ~= "table" or not (AH and AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then return 0 end
  local id = Num(itemKey.itemID)
  if not id or id <= 0 then return 0 end
  local ctx = Context()
  if not ctx then return 0 end
  local ok, n = Call(AH.GetNumItemSearchResults, itemKey)
  n = ok and Num(n) or 0
  local added = 0
  for i = 1, n do
    local okr, r = Call(AH.GetItemSearchResultInfo, itemKey, i)
    if okr and type(r) == "table" and not Secret(r) then
      local qty, buy = Num(r.quantity), r.buyoutAmount
      local unit
      if buy == nil then unit = 0 -- bid only
      elseif Num(buy) and qty and qty > 0 then unit = floor(buy / qty) end
      local band = Num(r.timeLeft)
      if qty and qty > 0 and unit and band and Record(ctx, "i", id, r, qty, unit, Int(band)) then added = added + 1 end
    end
  end
  if added > 0 then Cap(ctx.s.rows) end
  return added
end

-- Commodity search results for itemID. Returns rows added.
function Sellers.CaptureCommodities(itemID)
  local AH = C_AuctionHouse
  if not (AH and AH.GetNumCommoditySearchResults and AH.GetCommoditySearchResultInfo) then return 0 end
  local id = Num(itemID)
  if not id or id <= 0 then return 0 end
  local ctx = Context()
  if not ctx then return 0 end
  local ok, n = Call(AH.GetNumCommoditySearchResults, id)
  n = ok and Num(n) or 0
  local added = 0
  for i = 1, n do
    local okr, r = Call(AH.GetCommoditySearchResultInfo, id, i)
    if okr and type(r) == "table" and not Secret(r) then
      local qty, unit = Num(r.quantity), Num(r.unitPrice)
      if qty and qty > 0 and unit and Record(ctx, "c", id, r, qty, unit, "") then added = added + 1 end
    end
  end
  if added > 0 then Cap(ctx.s.rows) end
  return added
end

----------------------------------------------------------------------------------------------------
-- Seller sweep
----------------------------------------------------------------------------------------------------
local ticker, resume -- resume: { sig, house, nextI } of the last stopped sweep this session
local yieldUntil, lastBrowseAt = -huge, -huge

local function ValidID(id) return Num(id) and id == floor(id) and id > 0 and id < 2 ^ 31 end

-- The items to sweep: ns.SELLERS.items (the pipeline's market list), else the carry and wanted item ids.
-- Returns ids, source ("seller list" | "carry and wanted lists").
function Sellers.List()
  local out, seenID = {}, {}
  local function add(id) if ValidID(id) and not seenID[id] then seenID[id] = true out[#out + 1] = id end end
  local S = ns.SELLERS
  if type(S) == "table" and type(S.items) == "table" and #S.items > 0 then
    for _, id in ipairs(S.items) do add(id) end
    return out, "seller list"
  end
  local okc, c = Call(ns.Carry and ns.Carry.Get)
  for _, raw in ipairs(okc and type(c) == "table" and type(c.items) == "table" and c.items or {}) do
    if type(raw) == "table" then add(raw.id) end
  end
  local okw, lines = Call(ns.Wanted and ns.Wanted.Lines)
  for _, line in ipairs(okw and type(lines) == "table" and lines or {}) do
    if type(line) == "table" then add(line.id) end
  end
  return out, "carry and wanted lists"
end

local function Sorts()
  local so = Enum and Enum.AuctionHouseSortOrder
  return { { sortOrder = so and so.Price or 0, reverseSort = false } }
end

-- The search key: gear (Weapon 2, Armor 4) with its item level when cached, else the plain key [TODO-INGAME which the
-- server matches, as Steals' KeysFor].
local function Key(id)
  local AH, I = C_AuctionHouse, C_Item
  if I and I.GetItemInfoInstant and I.GetItemInfo then
    local ok, _, _, _, _, _, cls = pcall(I.GetItemInfoInstant, id)
    if ok and (cls == 2 or cls == 4) then
      local ok2, _, _, _, ilvl = pcall(I.GetItemInfo, id)
      if ok2 and Num(ilvl) and ilvl > 0 then return AH.MakeItemKey(id, ilvl) end
    end
  end
  return AH.MakeItemKey(id)
end

local function SaveProgress()
  local s = Store(true)
  if s then s.lastSweep = { ts = Now(), house = SW.house, done = SW.done, total = #SW.list } end
end

function Sellers.Active() return SW.active end

local function SetTicker(on)
  if not ticker then return end
  ticker:SetScript("OnUpdate", on and function() Sellers.Tick() end or nil)
end

-- The item in flight is answered (or timed out): on to the next.
local function Advance()
  SW.inflight = nil
  SW.done = SW.i
  SW.i = SW.i + 1
  SaveProgress()
end

local function Finish()
  SW.active, SW.result, SW.endedAt = false, "done", GetTime()
  resume = nil
  SetTicker(false)
  SaveProgress()
  Say(format(L["Seller sweep done at house %d: %d/%d items · %d sightings · %d without an answer."], SW.house, SW.done,
    #SW.list, SW.rows or 0, SW.timeouts or 0))
  Refresh()
end

-- reason: "stop" (button/slash), "closed" (AH closed), "off".
function Sellers.StopSweep(reason)
  if not SW.active then return false end
  SW.active, SW.result, SW.endedAt = false, reason or "stop", GetTime()
  -- An item still in flight is asked again on resume.
  SW.inflight = nil
  resume = { sig = SW.sig, house = SW.house, nextI = SW.i }
  SetTicker(false)
  SaveProgress()
  if reason == "closed" then
    Say(format(L["Seller sweep paused at %d/%d (auction house closed); Seller sweep resumes from there."], SW.done, #SW.list))
  else
    Say(format(L["Seller sweep stopped at %d/%d; Seller sweep again to resume."], SW.done, #SW.list))
  end
  Refresh()
  return true
end

local function OnBrowseList()
  local f = ns.Steals and ns.Steals.OnBrowseList
  if type(f) ~= "function" then return true end
  local ok, on = pcall(f)
  return not ok or on and true or false
end

-- Why the sweep can't send now, or nil. "gap" is the normal pause between sends (not shown).
local function Blocked(now)
  if now - (SW.lastSend or -huge) < Sellers.GAP then return "gap" end
  if ns.Steals and ns.Steals.Active and ns.Steals.Active() then return "steals scan" end
  if not OnBrowseList() then return "item page open" end
  if now < yieldUntil then return "your search" end
  if now - lastBrowseAt < Sellers.SETTLE then return "browse reply" end
  local AH = C_AuctionHouse
  if AH.IsThrottledMessageSystemReady then
    local ok, ready = pcall(AH.IsThrottledMessageSystemReady)
    if ok and ready == false then return "queue" end
  end
  if ns.Throttle.Free() <= Sellers.RESERVE then return "search budget" end
  return nil
end
Sellers.Blocked = Blocked

-- One step. Called from OnUpdate while a sweep runs (never from an event handler); safe any time.
function Sellers.Tick()
  if not SW.active then return end
  if not AHOpen() then return Sellers.StopSweep("closed") end
  local now = GetTime()
  if SW.inflight then
    if now - SW.inflight.at < Sellers.TIMEOUT then return end
    SW.timeouts = (SW.timeouts or 0) + 1
    Advance()
  end
  if SW.i > #SW.list then return Finish() end
  local why = Blocked(now)
  local was = SW.paused
  SW.paused = why ~= "gap" and why or nil
  if was ~= SW.paused then Refresh() end
  if why then return end
  if not ns.Throttle.Take() then SW.paused = "search budget" return end
  local id = SW.list[SW.i]
  SW.inflight, SW.lastSend, SW.sent = { id = id, at = now }, now, (SW.sent or 0) + 1 -- before the call: replies may be synchronous
  local ok, err = pcall(C_AuctionHouse.SendSearchQuery, Key(id), Sorts(), true)
  if not ok then
    SW.errors, SW.lastError = (SW.errors or 0) + 1, tostring(err)
    if SW.inflight and SW.inflight.id == id then Advance() end
  end
  Refresh()
end

-- A search reply: the sweep's item in flight is answered (after Capture has recorded its rows as "sweep").
local function Answered(id)
  if SW.active and SW.inflight and SW.inflight.id == id then Advance() end
end

function Sellers.StartSweep()
  if SW.active then return false end
  if not AHOpen() then Say(L["Open the auction house first."]) return false end
  local house = Sellers.House()
  if not house then
    Say(L["Seller sweep: this house isn't known (114 or 117); set it with /wuwei house <id>."])
    return false
  end
  if ns.Steals and ns.Steals.Active and ns.Steals.Active() then
    Say(L["Seller sweep: a steals scan is running; stop it or let it finish first."])
    return false
  end
  local AH = C_AuctionHouse
  if not (AH and AH.SendSearchQuery and AH.MakeItemKey) then
    Say(L["This client lacks the item search API; seller sweep unavailable."])
    return false
  end
  local list = Sellers.List()
  if #list == 0 then
    Say(L["Seller sweep: nothing to sweep (no seller list, carry list or wanted list)."])
    return false
  end
  local sig = concat(list, ",")
  local start = 1
  if resume then
    if resume.sig == sig and resume.house == house and resume.nextI <= #list then start = resume.nextI end
  else -- after a /reload: the saved progress, if it is this house and a list of the same length
    local s = Store()
    local ls = s and type(s.lastSweep) == "table" and s.lastSweep
    if ls and ls.house == house and ls.total == #list and Num(ls.done) and ls.done < #list then start = ls.done + 1 end
  end
  resume = nil
  SW.active, SW.list, SW.sig, SW.house, SW.i, SW.done = true, list, sig, house, start, start - 1
  SW.sent, SW.rows, SW.timeouts, SW.errors, SW.inflight, SW.lastSend, SW.paused = 0, 0, 0, 0, nil, nil, nil
  SW.result, SW.startedAt, SW.lastError = nil, GetTime(), nil
  SaveProgress()
  if start > 1 then
    Say(format(L["Seller sweep resumed at %d/%d (house %d)."], start - 1, #list, house))
  else
    Say(format(L["Seller sweep started: %d items at house %d."], #list, house))
  end
  SetTicker(true)
  Sellers.Tick()
  Refresh()
  return true
end

function Sellers.Toggle()
  if SW.active then return Sellers.StopSweep("stop") end
  return Sellers.StartSweep()
end

-- The Steals tab status piece: "sweep N/M" while running (with why it waits), the outcome afterwards, else "".
function Sellers.StatusText()
  local m = #SW.list
  if SW.active then
    return format(L["sweep %d/%d"], SW.done, m) .. (SW.paused and format(L[" (waiting: %s)"], L[SW.paused]) or "")
  end
  if SW.result == "done" then return format(L["sweep done %d/%d"], SW.done, m) end
  if SW.result then return format(L["sweep stopped %d/%d"], SW.done, m) end
  return ""
end

----------------------------------------------------------------------------------------------------
-- /wuwei sellers [sweep | stop]: counts only, never a name.
----------------------------------------------------------------------------------------------------
function Sellers.Lines()
  local s = Store()
  local rows = s and s.rows or {}
  local byHouse, distinct, nd = {}, {}, 0
  for _, row in ipairs(rows) do
    local house, owners = row:match("^%d+,(%d+),"), row:match("([^,]*)$")
    if house then byHouse[house] = (byHouse[house] or 0) + 1 end
    for x in (owners or ""):gmatch("[^;]+") do
      if not distinct[x] then distinct[x] = true nd = nd + 1 end
    end
  end
  local parts = {}
  for _, h in ipairs({ "114", "117" }) do parts[#parts + 1] = h .. ": " .. (byHouse[h] or 0) end
  local out = { format(L["sellers: %d sightings stored (%s) · %d distinct sellers"], #rows, concat(parts, " · "), nd) }
  local ls = s and type(s.lastSweep) == "table" and s.lastSweep
  if ls and Num(ls.ts) then
    out[#out + 1] = format(L["sellers: last sweep at house %s: %d/%d items, %s ago"], tostring(ls.house), Num(ls.done) or 0,
      Num(ls.total) or 0, ns.Plan.AgeText(math.max(0, Now() - ls.ts)))
  else
    out[#out + 1] = L["sellers: no sweep yet"]
  end
  local through = type(ns.SELLERS) == "table" and Num(ns.SELLERS.through)
  if through then
    out[#out + 1] = format(L["sellers: imported by the pipeline through %s ago (older rows are dropped at login)"],
      ns.Plan.AgeText(math.max(0, Now() - through)))
  else
    out[#out + 1] = L["sellers: nothing imported yet (no through stamp in Data/Carry.lua)"]
  end
  local list, src = Sellers.List()
  out[#out + 1] = format(L["sellers: sweep list %d items (%s)"], #list, L[src])
  local st = Sellers.StatusText()
  if st ~= "" then out[#out + 1] = L["sellers: "] .. st end
  return out
end

function Sellers.Slash(rest)
  local sub = (rest or ""):lower():match("^(%S*)")
  if sub == "sweep" then
    Sellers.Toggle()
    return {}
  elseif sub == "stop" then
    if not Sellers.StopSweep("stop") then return { L["sellers: no sweep running"] } end
    return {}
  elseif sub ~= "" then
    return { L["usage: /wuwei sellers [sweep | stop]"] }
  end
  return Sellers.Lines()
end

----------------------------------------------------------------------------------------------------
-- Events (never send from here)
----------------------------------------------------------------------------------------------------
local H = {}
function H.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
  Sellers.CaptureItems(itemKey)
  Answered(type(itemKey) == "table" and itemKey.itemID or nil)
end
H.ITEM_SEARCH_RESULTS_ADDED = H.ITEM_SEARCH_RESULTS_UPDATED
function H.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
  Sellers.CaptureCommodities(itemID)
  Answered(itemID)
end
H.COMMODITY_SEARCH_RESULTS_ADDED = H.COMMODITY_SEARCH_RESULTS_UPDATED
function H.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED() lastBrowseAt = GetTime() end
H.AUCTION_HOUSE_BROWSE_RESULTS_ADDED = H.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED
function H.AUCTION_HOUSE_CLOSED() Sellers.StopSweep("closed") end
function H.AUCTION_HOUSE_SHOW() Sellers.Hook(_G.AuctionHouseFrame) end

-- The player's own searches (a browse, a browse-row click, Blizzard's buy-frame refresh, the panel's Search) hold
-- the sweep back for YIELD s, so its next send never displaces theirs in the client's throttled-message queue.
function Sellers.Yield() yieldUntil = GetTime() + Sellers.YIELD end

function Sellers.Hook(ahf)
  if not ahf or Sellers.hooked == ahf or type(hooksecurefunc) ~= "function" then return end
  Sellers.hooked = ahf
  for _, m in ipairs({ "SendBrowseQueryInternal", "QueryItem", "QueryAll" }) do
    if type(ahf[m]) == "function" then pcall(hooksecurefunc, ahf, m, function() pcall(Sellers.Yield) end) end
  end
end

function Sellers.Init()
  if Sellers.frame or not CreateFrame then return end
  pcall(Sellers.Prune)
  pcall(Seed)
  local f = CreateFrame("Frame")
  for name in pairs(H) do f:RegisterEvent(name) end
  f:SetScript("OnEvent", function(_, event, ...)
    if not ns.db or not H[event] then return end
    local ok, err = pcall(H[event], ...)
    if not ok then Sellers.lastError = tostring(err) end
  end)
  Sellers.frame = f
  ticker = CreateFrame("Frame")
end

-- Test seams
function Sellers.ResetSession()
  seen, seenN, resume, yieldUntil, lastBrowseAt = {}, 0, nil, -huge, -huge
  SW.active, SW.list, SW.i, SW.done, SW.result, SW.inflight, SW.paused = false, {}, 1, 0, nil, nil, nil
  SetTicker(false)
end
Sellers.Seed = Seed
