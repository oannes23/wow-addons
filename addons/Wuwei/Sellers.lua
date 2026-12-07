-- Seller sightings (SPEC D-105): the hourly API snapshots carry no seller, so sellers are recorded where the client
-- already sees them, in item and commodity search results (`owners`, `totalNumberOfOwners`). ReplicateItems was
-- rejected as a seller source (reference/auction-house.md, checklist 97).
--
-- Capture: every ITEM_SEARCH_RESULTS_UPDATED/ADDED and COMMODITY_SEARCH_RESULTS_UPDATED/ADDED, whoever searched
-- (Blizzard's own UI included), on any character, while the house is known with confidence and is 114 or 117.
-- One packed row per result row (the private pipeline parses this exactly):
--   WuweiDB.sellers = { v = 2, names = { "Name Surname", ... }, rows = { "<row>", ... },
--                       lastSweep = { ts, house, done, total } }          -- lastSweep optional
--   row = "<ts>,<house>,<src>,<kind>,<itemID>,<qty>,<unit>,<band>,<auctionID>,<total>,<owners>"
--     src  "sweep" (the item the seller sweep has in flight) | "study" (D-111) | "search";  kind "c" commodity | "i" item
--     unit per-unit copper (commodity unitPrice; item buyoutAmount, which is already per unit; 0 without a buyout)
--          v1 (0.24.x) divided an item's buyoutAmount by its quantity (P-028): at load a v1 table is migrated to v2 by
--          multiplying the unit of every item row with qty > 1 back by qty (exact to within qty - 1 copper)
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
-- Study sweep (D-111, `Study` button or `/wuwei sellers study`): the same machinery over ns.SELLERS.study's list for
-- this house, repeated `rounds` times, each round starting `gap` s after the previous one started. Rows carry src
-- "study" and skip the dedup between rounds; every study search is logged in WuweiDB.sellers.study.q so the pipeline
-- can tell "searched and gone" from "not searched". The AH closing pauses a study instead of stopping it.
-- D-112: per-house lanes. ns.SELLERS.study.lanes[house] = { mode = "lane" | "snipe", gap, rounds } gives a house its own
-- cadence (rounds up to STUDY_ROUNDS_MAX); a study reads at most STUDY_COMMODITY_ROWS price levels of a commodity book;
-- a round that outlasts its gap says so and the next starts at once.
--
-- Never calls a HasRestrictions API. Writes only WuweiDB.sellers. No name is printed, exported or put in the ledger.
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, tostring, tonumber = type, pairs, ipairs, pcall, tostring, tonumber
local floor, huge, format, concat = math.floor, math.huge, string.format, table.concat
local GetTime = GetTime

local Sellers = {}
ns.Sellers = Sellers

Sellers.VERSION = 2       -- 2: item units are buyoutAmount as given (P-028); v1 tables are migrated at load
Sellers.KEEP = 30000     -- rows kept (oldest dropped first)
Sellers.DEDUP = 3600     -- s: the same (auctionID, qty, unit) is recorded once per this window
Sellers.SEEN_MAX = 20000 -- dedup keys before expired ones are swept out
Sellers.HOUSES = { [114] = true, [117] = true }
-- Sweep pacing
Sellers.GAP = 0.8        -- s between sends
Sellers.KEYINFO_WAIT = 4 -- s to wait for an item's AH key info before skipping it (0.24.0 fix)
Sellers.RETRIES = 2      -- resends of a search the client dropped from its throttled queue (as Panel, D-057)
Sellers.DROP_WINDOW = 3  -- s after a send in which a drop is ours
Sellers.TIMEOUT = 5      -- s without a reply: skip the item
Sellers.RESERVE = 30     -- shared throttle tokens left for the player (as Steals.RESERVE, D-036)
Sellers.SETTLE = 1.5     -- s after a browse reply before an item search (D-066)
Sellers.YIELD = 3        -- s after the player's own search
-- Study sweep (D-111)
Sellers.STUDY_IDLE = 3600 -- s without the AH open before a paused study ends
Sellers.STUDY_KEEP = 6000 -- study search-log entries kept
Sellers.STUDY_GAP = 1200  -- s between round starts when the list doesn't say
Sellers.STUDY_ROUNDS = 3  -- rounds when the list doesn't say
-- D-112: lanes. The pipeline gives each house its own mode, gap and rounds (117 "lane", 114 "snipe").
Sellers.STUDY_GAP_MIN = 60       -- s: a lane's gap below this is ignored
Sellers.STUDY_ROUNDS_MAX = 36    -- was 12 (D-111): a snipe study runs about an hour at a 2 minute gap
Sellers.STUDY_COMMODITY_ROWS = 20 -- price levels read from a commodity search during a study (results sort by price)
Sellers.STUDY_MODES = { lane = true, snipe = true }

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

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
-- v1 -> v2 (P-028): v1 stored floor(buyoutAmount / quantity) for item rows, but buyoutAmount is already per unit.
-- Multiplies those units back by qty; commodity rows and qty-1 rows are unchanged. Returns the rows changed.
local function MigrateV1(s)
  local n = 0
  if type(s.rows) == "table" then
    for i, row in ipairs(s.rows) do
      local head, kind, rest1, qty, unit, tail = row:match("^(%d+,[^,]*,[^,]*,)([^,]*)(,[^,]*,)([^,]*),([^,]*)(,.*)$")
      local q, u = tonumber(qty), tonumber(unit)
      if kind == "i" and q and u and q > 1 and u > 0 then
        s.rows[i] = head .. kind .. rest1 .. qty .. "," .. format("%d", u * q) .. tail
        n = n + 1
      end
    end
  end
  s.v = Sellers.VERSION
  return n
end
Sellers.MigrateV1 = MigrateV1

local function Store(create)
  local db = ns.db
  if type(db) ~= "table" then return nil end
  local s = db.sellers
  if type(s) == "table" and s.v == 1 then MigrateV1(s) end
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
local rowOf = {}          -- 0.24.0 fix: dedup key -> { row = packed row, n = names in it } for this session's rows

-- Diagnostics, kept in the SavedVariables (types and counts only, never a name): the last DIAG_MAX capture passes and
-- the sweep's wait reasons. In game, 12-02, every stored row had an empty owner list while the AH showed names.
Sellers.DIAG_MAX = 40
local function Diag()
  local s = Store(true)
  if not s then return nil end
  if type(s.diag) ~= "table" then s.diag = { caps = {}, blocked = {} } end
  if type(s.diag.caps) ~= "table" then s.diag.caps = {} end
  if type(s.diag.blocked) ~= "table" then s.diag.blocked = {} end
  return s.diag
end
Sellers.Diag = Diag

-- Owner list shape of one result row, added into acc: owner entries by kind (string, empty string, secret, other).
local function Shape(list, acc)
  acc.rows = acc.rows + 1
  if Secret(list) then acc.listSecret = acc.listSecret + 1 return end
  if type(list) ~= "table" then acc.listOther = acc.listOther + 1 return end
  for _, o in ipairs(list) do
    if Secret(o) then acc.sec = acc.sec + 1
    elseif type(o) == "string" then
      if o == "" then acc.empty = acc.empty + 1 elseif o == "player" then acc.player = acc.player + 1 else acc.str = acc.str + 1 end
    else acc.other = acc.other + 1 end
  end
end

local function NewShape(kind, id, pass)
  return { k = kind, id = id, pass = pass, rows = 0, str = 0, empty = 0, player = 0, sec = 0, other = 0, listSecret = 0,
    listOther = 0, total = 0, added = 0, upgraded = 0 }
end

local function SaveShape(acc)
  local d = Diag()
  if not d then return end
  acc.ts = Now()
  d.caps[#d.caps + 1] = acc
  while #d.caps > Sellers.DIAG_MAX do table.remove(d.caps, 1) end
end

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
  -- D-111: the study search log and runs follow the rows' through stamp and keep their own cap.
  local st = type(s.study) == "table" and s.study
  if st then
    for _, k in ipairs({ "q", "runs" }) do
      local t, out = type(st[k]) == "table" and st[k] or {}, {}
      for _, e in ipairs(t) do
        local ts = k == "q" and type(e) == "string" and tonumber(e:match("^%d+,(%d+),")) or (type(e) == "table" and Num(e.ts))
        if ts and not (through and ts <= through) then out[#out + 1] = e end
      end
      while #out > Sellers.STUDY_KEEP do table.remove(out, 1) end
      st[k] = out
    end
  end
  return dropped
end

-- Re-seeds the dedup window from the stored rows of the last DEDUP s.
local function Seed()
  seen, seenN, rowOf = {}, 0, {}
  local s = Store()
  if not s then return end
  local now = Now()
  for i = #s.rows, 1, -1 do
    local ts, auc, qty, unit = Fields(s.rows[i])
    if not ts or now - ts >= Sellers.DEDUP then break end
    local key = auc .. ":" .. qty .. ":" .. unit
    if not seen[key] then
      seen[key] = ts seenN = seenN + 1
      -- Stored rows can still gain names after a /reload (12-02: rows saved with empty owner lists).
      local owners = s.rows[i]:match("([^,]*)$") or ""
      local n = 0
      for _ in owners:gmatch("[^;]+") do n = n + 1 end
      rowOf[key] = { row = s.rows[i], n = n }
    end
  end
end

----------------------------------------------------------------------------------------------------
-- Capture
----------------------------------------------------------------------------------------------------
local SW = { active = false, list = {}, i = 1, done = 0 } -- sweep state (mode "sweep" | "study")
local studySeen = {} -- D-111: dedup key -> study round it was recorded in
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
  local kept, removed = Owners(r.owners, ctx.own)
  local mine = SW.active and SW.inflight and SW.inflight.id == id
  local study = mine and SW.mode == "study"
  -- D-111: between study rounds the same auction is recorded again (seeing it still there is the signal).
  local dup = Seen(key, ctx.ts)
  if study then dup = studySeen[key] == SW.round end
  if dup then
    -- A later read of the same auction with more names (names can arrive after the first results event): rewrite the
    -- stored row in place, keeping its time and source.
    local prev = rowOf[key]
    if prev and #kept > prev.n then
      local rows = ctx.s.rows
      for i = #rows, math.max(1, #rows - 3000), -1 do
        if rows[i] == prev.row then
          local idx = {}
          for k, n in ipairs(kept) do idx[k] = Intern(ctx.s, n) end
          local head = prev.row:match("^(.*,)[^,]*$")
          rows[i] = head .. concat(idx, ";")
          rowOf[key] = { row = rows[i], n = #kept }
          ctx.upgraded = (ctx.upgraded or 0) + 1
          break
        end
      end
    end
    return false
  end
  local ours = Bool(r.containsOwnerItem) or Bool(r.containsAccountItem) or (Num(r.numOwnerItems) or 0) > 0 or removed > 0
  if #kept == 0 and ours and total <= removed then return false end
  local idx = {}
  for k, n in ipairs(kept) do idx[k] = Intern(ctx.s, n) end
  local src = study and "study" or mine and "sweep" or "search"
  local s = ctx.s
  local row = concat({ Int(ctx.ts), ctx.house, src, kind, Int(id), Int(qty), Int(unit), band, Int(auc), Int(total),
    concat(idx, ";") }, ",")
  s.rows[#s.rows + 1] = row
  rowOf[key] = { row = row, n = #kept }
  if #kept + removed < total then ctx.incomplete = true end
  Mark(key, ctx.ts)
  if study then studySeen[key] = SW.round end
  if mine then
    SW.rows = (SW.rows or 0) + 1
    SW.inflight.rows = (SW.inflight.rows or 0) + 1
  end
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
function Sellers.CaptureItems(itemKey, pass)
  local AH = C_AuctionHouse
  if type(itemKey) ~= "table" or not (AH and AH.GetNumItemSearchResults and AH.GetItemSearchResultInfo) then return 0 end
  local id = Num(itemKey.itemID)
  if not id or id <= 0 then return 0 end
  local ctx = Context()
  if not ctx then return 0 end
  local ok, n = Call(AH.GetNumItemSearchResults, itemKey)
  n = ok and Num(n) or 0
  local added = 0
  local acc = NewShape("i", id, pass or 1)
  for i = 1, n do
    local okr, r = Call(AH.GetItemSearchResultInfo, itemKey, i)
    if okr and type(r) == "table" and not Secret(r) then
      Shape(r.owners, acc)
      acc.total = acc.total + (Num(r.totalNumberOfOwners) or 0)
      local qty, buy = Num(r.quantity), r.buyoutAmount
      local unit
      if buy == nil then unit = 0 -- bid only
      elseif Num(buy) then unit = floor(Num(buy)) end -- per unit already (P-028: v1 divided by quantity)
      local band = Num(r.timeLeft)
      if qty and qty > 0 and unit and band and Record(ctx, "i", id, r, qty, unit, Int(band)) then added = added + 1 end
    end
  end
  if added > 0 then Cap(ctx.s.rows) end
  acc.added, acc.upgraded = added, ctx.upgraded or 0
  if n > 0 then SaveShape(acc) end
  return added, ctx.incomplete
end

-- Commodity search results for itemID. Returns rows added.
function Sellers.CaptureCommodities(itemID, pass)
  local AH = C_AuctionHouse
  if not (AH and AH.GetNumCommoditySearchResults and AH.GetCommoditySearchResultInfo) then return 0 end
  local id = Num(itemID)
  if not id or id <= 0 then return 0 end
  local ctx = Context()
  if not ctx then return 0 end
  local ok, n = Call(AH.GetNumCommoditySearchResults, id)
  n = ok and Num(n) or 0
  -- D-112: a study reads only the cheap end of a commodity book (rows sort by price): a snipe or a floor queue lives there.
  if n > Sellers.STUDY_COMMODITY_ROWS and SW.active and SW.mode == "study" and SW.inflight and SW.inflight.id == id then
    n = Sellers.STUDY_COMMODITY_ROWS
  end
  local added = 0
  local acc = NewShape("c", id, pass or 1)
  for i = 1, n do
    local okr, r = Call(AH.GetCommoditySearchResultInfo, id, i)
    if okr and type(r) == "table" and not Secret(r) then
      Shape(r.owners, acc)
      acc.total = acc.total + (Num(r.totalNumberOfOwners) or 0)
      local qty, unit = Num(r.quantity), Num(r.unitPrice)
      if qty and qty > 0 and unit and Record(ctx, "c", id, r, qty, unit, "") then added = added + 1 end
    end
  end
  if added > 0 then Cap(ctx.s.rows) end
  acc.added, acc.upgraded = added, ctx.upgraded or 0
  if n > 0 then SaveShape(acc) end
  return added, ctx.incomplete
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
  local oka, act, byID = Call(ns.Wanted and ns.Wanted.ActiveMap) -- D-106: lines of inactive sets aren't swept
  for _, line in ipairs(okw and type(lines) == "table" and lines or {}) do
    if type(line) == "table" and not (oka and type(act) == "table" and not ns.Wanted.InActiveSet(line, nil, act, byID)) then
      add(line.id)
    end
  end
  return out, "carry and wanted lists"
end

-- D-111: this house's study list from ns.SELLERS.study, plus its gap (s) and rounds. D-112: a `lanes[house]` entry
-- ({ mode = "lane" | "snipe", gap, rounds }) overrides the block's gap and rounds for that house and names the mode
-- (the fourth return; "lane" without one). A value outside its range falls back to the block's, then the defaults.
function Sellers.StudyList(house)
  local out, seenID = {}, {}
  local S = type(ns.SELLERS) == "table" and ns.SELLERS.study
  if type(S) ~= "table" then return out, Sellers.STUDY_GAP, Sellers.STUDY_ROUNDS, "lane" end
  local hs = type(S.houses) == "table" and S.houses[house]
  for _, id in ipairs(type(hs) == "table" and hs or {}) do
    if ValidID(id) and not seenID[id] then seenID[id] = true out[#out + 1] = id end
  end
  local lane = type(S.lanes) == "table" and type(S.lanes[house]) == "table" and S.lanes[house] or {}
  local function gapOf(v) v = Num(v) return v and v >= Sellers.STUDY_GAP_MIN and floor(v) or nil end
  local function roundsOf(v) v = Num(v) return v and v >= 1 and v <= Sellers.STUDY_ROUNDS_MAX and floor(v) or nil end
  local gap = gapOf(lane.gap) or gapOf(S.gap) or Sellers.STUDY_GAP
  local rounds = roundsOf(lane.rounds) or roundsOf(S.rounds) or Sellers.STUDY_ROUNDS
  local mode = type(lane.mode) == "string" and Sellers.STUDY_MODES[lane.mode] and lane.mode or "lane"
  return out, gap, rounds, mode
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

-- Why the sweep's item got no rows (0.24.0 fix, first in-game sweep 12-02: 102 of 144 unanswered).
local function Miss(id, why)
  local d = Diag()
  if not d then return end
  if type(d.miss) ~= "table" then d.miss = {} end
  d.miss[id] = why
end

local function StudyStore()
  local s = Store(true)
  if not s then return nil end
  if type(s.study) ~= "table" then s.study = {} end
  if type(s.study.q) ~= "table" then s.study.q = {} end
  if type(s.study.runs) ~= "table" then s.study.runs = {} end
  return s.study
end

-- One study search outcome: a answered, t no answer, k no key info, d dropped, e error.
local function LogStudy(id, status, rows)
  if SW.mode ~= "study" then return end
  local st = StudyStore()
  if not st then return end
  st.q[#st.q + 1] = concat({ Int(SW.run), Int(Now()), SW.house, SW.round, Int(id), status, Int(rows or 0) }, ",")
  while #st.q > Sellers.STUDY_KEEP do table.remove(st.q, 1) end
end

local function SaveProgress()
  local s = Store(true)
  if s then
    s.lastSweep = { ts = Now(), house = SW.house, done = SW.done, total = #SW.list, sent = SW.sent, timeouts = SW.timeouts,
      errors = SW.errors, lastError = SW.lastError, paused = SW.paused, drops = SW.drops, nokey = SW.nokey }
  end
end

function Sellers.Active() return SW.active end

local function SetTicker(on)
  if not ticker then return end
  ticker:SetScript("OnUpdate", on and function() Sellers.Tick() end or nil)
end

-- The item in flight is answered (or timed out): on to the next. status: the study log code (D-111).
local function Advance(status)
  local f = SW.inflight
  local id = f and f.id or SW.list[SW.i]
  if id then LogStudy(id, status or "a", f and f.rows) end
  SW.inflight, SW.tries, SW.keyWait = nil, nil, nil
  SW.done = SW.i
  SW.i = SW.i + 1
  SaveProgress()
end

local function Finish()
  if SW.mode == "study" and SW.round < SW.rounds then -- D-111: wait for the next round
    SW.waitUntil = SW.roundAt + SW.gap
    if GetTime() >= SW.waitUntil then -- D-112: the round took longer than its gap (slow answers, your own searches)
      SW.overruns = (SW.overruns or 0) + 1
      Say(format(L["Study round %d ran past its %s gap; the next one starts now."], SW.round, ns.Plan.AgeText(SW.gap)))
    end
    SaveProgress()
    Say(format(L["Study round %d/%d done at house %d: %d items · %d sightings; the next round starts in %s."], SW.round,
      SW.rounds, SW.house, SW.done, SW.rows or 0, ns.Plan.AgeText(math.max(0, SW.waitUntil - GetTime()))))
    Refresh()
    return
  end
  SW.active, SW.result, SW.endedAt = false, "done", GetTime()
  if SW.mode == "study" then
    resume = nil
    SetTicker(false)
    SaveProgress()
    Say(format(L["Study done at house %d: %d rounds of %d items · %d sightings."], SW.house, SW.rounds, #SW.list,
      SW.rows or 0))
    Refresh()
    return
  end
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
  if SW.mode == "study" then -- D-111: a study isn't resumed; starting again is a new run
    resume = nil
    SetTicker(false)
    SaveProgress()
    Say(format(L["Study ended in round %d/%d at %d/%d (%s)."], SW.round, SW.rounds, SW.done, #SW.list, L[reason or "stop"]))
    Refresh()
    return true
  end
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
  local now = GetTime()
  if SW.mode == "study" then -- D-111: the AH closing pauses a study; another house or an hour away ends it
    if not AHOpen() then
      SW.inflight, SW.closedAt = nil, SW.closedAt or now
      if SW.paused ~= "auction house closed" then SW.paused = "auction house closed" Refresh() end
      if now - SW.closedAt >= Sellers.STUDY_IDLE then return Sellers.StopSweep("auction house closed too long") end
      return
    end
    SW.closedAt = nil
    if Sellers.House() ~= SW.house then return Sellers.StopSweep("another house") end
    if SW.waitUntil then
      if now < SW.waitUntil then
        if SW.paused ~= "next round" then SW.paused = "next round" Refresh() end
        return
      end
      SW.waitUntil, SW.paused = nil, nil
      SW.round, SW.i, SW.done, SW.roundAt = SW.round + 1, 1, 0, now
      studySeen = {}
      Say(format(L["Study round %d/%d started at house %d."], SW.round, SW.rounds, SW.house))
      Refresh()
    end
  elseif not AHOpen() then
    return Sellers.StopSweep("closed")
  end
  if SW.inflight then
    if now - SW.inflight.at < Sellers.TIMEOUT then return end
    SW.timeouts = (SW.timeouts or 0) + 1
    Miss(SW.inflight.id, SW.inflight.commodity and "no answer (commodity)" or "no answer")
    Advance("t")
  end
  if SW.i > #SW.list then return Finish() end
  local why = Blocked(now)
  local was = SW.paused
  SW.paused = why ~= "gap" and why or nil
  if was ~= SW.paused then
    Refresh()
    if SW.paused then
      local d = Diag()
      if d then d.blocked[SW.paused] = (d.blocked[SW.paused] or 0) + 1 end
      if SW.paused == "item page open" and not SW.toldPage then
        SW.toldPage = true
        Say(L["Seller sweep is waiting for the Browse list: go back to Browse (or search anything) and it continues."])
      end
    end
  end
  if why then return end
  local id = SW.list[SW.i]
  local key = Key(id)
  -- The client answers a search only for an item whose AH key info it has (Wuwei's Search and the steals depth check
  -- send only then too): ask for it and wait up to KEYINFO_WAIT s, polling twice a second.
  local okk, info = pcall(C_AuctionHouse.GetItemKeyInfo, key)
  if not (okk and type(info) == "table") then
    if not SW.keyWait or SW.keyWait.id ~= id then SW.keyWait = { id = id, at = now, poll = now } return end
    if now - SW.keyWait.at >= Sellers.KEYINFO_WAIT then
      SW.keyWait, SW.nokey = nil, (SW.nokey or 0) + 1
      Miss(id, "no key info")
      Advance("k")
    end
    return
  end
  SW.keyWait = nil
  if not ns.Throttle.Take() then SW.paused = "search budget" return end
  SW.inflight, SW.lastSend, SW.sent = { id = id, at = now, commodity = info.isCommodity and true or nil, tries = SW.tries or 0 },
    now, (SW.sent or 0) + 1 -- before the call: replies may be synchronous
  local ok, err = pcall(C_AuctionHouse.SendSearchQuery, key, Sorts(), true)
  if not ok then
    SW.errors, SW.lastError = (SW.errors or 0) + 1, tostring(err)
    if SW.inflight and SW.inflight.id == id then Advance("e") end
  end
  Refresh()
end

-- A search reply: the sweep's item in flight is answered (after Capture has recorded its rows as "sweep").
local function Answered(id)
  if SW.active and SW.inflight and SW.inflight.id == id then Advance() end
end

function Sellers.StartSweep()
  if SW.active then return false end
  SW.mode = "sweep"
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
  SW.drops, SW.nokey, SW.tries, SW.keyWait = 0, 0, nil, nil
  do local d = Diag() if d and start == 1 then d.miss = {} end end
  SW.result, SW.startedAt, SW.lastError, SW.toldPage = nil, GetTime(), nil, nil
  SW.round, SW.rounds, SW.waitUntil, SW.closedAt = 1, 1, nil, nil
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

-- D-111: a study run over this house's study list.
function Sellers.StartStudy()
  if SW.active then
    Say(L["Study: a seller sweep is running; stop it first."])
    return false
  end
  if not AHOpen() then Say(L["Open the auction house first."]) return false end
  local house = Sellers.House()
  if not house then
    Say(L["Study: this house isn't known (114 or 117); set it with /wuwei house <id>."])
    return false
  end
  if ns.Steals and ns.Steals.Active and ns.Steals.Active() then
    Say(L["Study: a steals scan is running; stop it or let it finish first."])
    return false
  end
  local AH = C_AuctionHouse
  if not (AH and AH.SendSearchQuery and AH.MakeItemKey) then
    Say(L["This client lacks the item search API; seller sweep unavailable."])
    return false
  end
  local list, gap, rounds, lane = Sellers.StudyList(house)
  if #list == 0 then
    Say(format(L["Study: no study list for house %d yet (the pipeline writes it into Data/Carry.lua)."], house))
    return false
  end
  resume = nil
  local now = GetTime()
  SW.active, SW.mode, SW.list, SW.sig, SW.house, SW.i, SW.done = true, "study", list, concat(list, ","), house, 1, 0
  SW.sent, SW.rows, SW.timeouts, SW.errors, SW.inflight, SW.lastSend, SW.paused = 0, 0, 0, 0, nil, nil, nil
  SW.drops, SW.nokey, SW.tries, SW.keyWait = 0, 0, nil, nil
  SW.result, SW.startedAt, SW.lastError, SW.toldPage = nil, now, nil, nil
  SW.round, SW.rounds, SW.gap, SW.roundAt, SW.waitUntil, SW.closedAt = 1, rounds, gap, now, nil, nil
  SW.lane, SW.overruns = lane, 0
  SW.run = Now()
  studySeen = {}
  local st = StudyStore()
  if st then
    st.runs[#st.runs + 1] = { ts = SW.run, house = house, rounds = rounds, gap = gap, n = #list, mode = lane }
    while #st.runs > 200 do table.remove(st.runs, 1) end
  end
  SaveProgress()
  if lane == "snipe" then -- D-112
    Say(format(L["Snipe study started: %d items at house %d, %d rounds %s apart (about %s). Keep the auction house open; closing it pauses the study."],
      #list, house, rounds, ns.Plan.AgeText(gap), ns.Plan.AgeText(gap * (rounds - 1))))
  else
    Say(format(L["Study started: %d items at house %d, %d rounds %s apart. Keep the auction house open for each round; closing it pauses the study."],
      #list, house, rounds, ns.Plan.AgeText(gap)))
  end
  SetTicker(true)
  Sellers.Tick()
  Refresh()
  return true
end

function Sellers.Mode() return SW.active and SW.mode or nil end

function Sellers.Toggle()
  if SW.active and SW.mode == "study" then
    Say(L["Seller sweep: a study is running; Stop study first."])
    return false
  end
  if SW.active then return Sellers.StopSweep("stop") end
  return Sellers.StartSweep()
end

function Sellers.ToggleStudy()
  if SW.active and SW.mode == "study" then return Sellers.StopSweep("stop") end
  return Sellers.StartStudy()
end

-- The Steals tab status piece: "sweep N/M" while running (with why it waits), the outcome afterwards, else "".
function Sellers.StatusText()
  local m = #SW.list
  if SW.active and SW.mode == "study" then
    if SW.waitUntil then
      return format(L["study round %d/%d done, next in %s"], SW.round, SW.rounds,
        ns.Plan.AgeText(math.max(0, SW.waitUntil - GetTime()))) .. (SW.closedAt and L[" (auction house closed)"] or "")
    end
    return format(SW.lane == "snipe" and L["snipe r%d/%d %d/%d"] or L["study r%d/%d %d/%d"], SW.round, SW.rounds, SW.done, m)
      .. (SW.paused and format(L[" (waiting: %s)"], L[SW.paused]) or "")
  end
  if SW.mode == "study" and SW.result then
    return SW.result == "done" and format(L["study done %d rounds"], SW.rounds) or format(L["study ended r%d/%d"], SW.round, SW.rounds)
  end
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
  local h = Sellers.House()
  if h then
    local sl, gap, rounds, lane = Sellers.StudyList(h)
    out[#out + 1] = format(lane == "snipe" and L["sellers: study list %d items at house %d (%d rounds, %s apart, snipe)"]
      or L["sellers: study list %d items at house %d (%d rounds, %s apart)"], #sl, h, rounds, ns.Plan.AgeText(gap))
  end
  local st = s and type(s.study) == "table" and s.study
  local runs = st and type(st.runs) == "table" and st.runs or {}
  local last = runs[#runs]
  if type(last) == "table" and Num(last.ts) then
    out[#out + 1] = format(L["sellers: last study at house %s %s ago; %d study searches logged"], tostring(last.house),
      ns.Plan.AgeText(math.max(0, Now() - last.ts)), type(st.q) == "table" and #st.q or 0)
  end
  local st = Sellers.StatusText()
  if st ~= "" then out[#out + 1] = L["sellers: "] .. st end
  return out
end

-- /wuwei sellers debug: the owner-list shapes of the last captures and the sweep's state (counts only).
function Sellers.DebugLines()
  local out = {}
  local d = Diag()
  local caps = d and d.caps or {}
  local first = math.max(1, #caps - 7)
  for i = first, #caps do
    local c = caps[i]
    out[#out + 1] = format("sellers debug: %s %s pass %s: %d rows, sellers reported %d; names %d, empty %d, player %d, "
      .. "secret %d, other %d; list secret %d other %d; added %d upgraded %d", tostring(c.k), tostring(c.id),
      tostring(c.pass), c.rows or 0, c.total or 0, c.str or 0, c.empty or 0, c.player or 0, c.sec or 0, c.other or 0,
      c.listSecret or 0, c.listOther or 0, c.added or 0, c.upgraded or 0)
  end
  if #caps == 0 then out[#out + 1] = "sellers debug: no captures yet (search an item)" end
  out[#out + 1] = format("sellers debug: sweep active %s, %d/%d, waiting %s, sent %d, no answer %d, dropped %d, no key info %d, errors %d%s",
    tostring(SW.active), SW.done or 0, #SW.list, tostring(SW.paused), SW.sent or 0, SW.timeouts or 0, SW.drops or 0,
    SW.nokey or 0, SW.errors or 0,
    SW.lastError and (", last error " .. SW.lastError) or "")
  local AH = C_AuctionHouse
  local ready = AH and AH.IsThrottledMessageSystemReady and select(2, pcall(AH.IsThrottledMessageSystemReady))
  out[#out + 1] = format("sellers debug: browse list %s, message queue ready %s, search budget free %d (reserve %d)",
    tostring(OnBrowseList()), tostring(ready), ns.Throttle.Free(), Sellers.RESERVE)
  if Sellers.lastError then out[#out + 1] = "sellers debug: last event error " .. Sellers.lastError end
  return out
end

function Sellers.Slash(rest)
  local sub = (rest or ""):lower():match("^(%S*)")
  if sub == "sweep" then
    Sellers.Toggle()
    return {}
  elseif sub == "study" then
    Sellers.ToggleStudy()
    return {}
  elseif sub == "stop" then
    if not Sellers.StopSweep("stop") then return { L["sellers: no sweep running"] } end
    return {}
  elseif sub == "debug" then
    return Sellers.DebugLines()
  elseif sub ~= "" then
    return { L["usage: /wuwei sellers [sweep | study | stop | debug]"] }
  end
  return Sellers.Lines()
end

----------------------------------------------------------------------------------------------------
-- Events (never send from here)
----------------------------------------------------------------------------------------------------
local H = {}
-- Re-reads of a result whose rows had fewer names than sellers: names may arrive after the first event.
Sellers.REREAD = { 1, 3, 8 } -- s after the event
local function Reread(fn, arg)
  if not (C_Timer and C_Timer.After) then return end
  for k, d in ipairs(Sellers.REREAD) do
    C_Timer.After(d, function()
      if ns.db then pcall(fn, arg, k + 1) end
    end)
  end
end

function H.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
  local _, incomplete = Sellers.CaptureItems(itemKey)
  if incomplete then Reread(Sellers.CaptureItems, itemKey) end
  Answered(type(itemKey) == "table" and itemKey.itemID or nil)
end
H.ITEM_SEARCH_RESULTS_ADDED = H.ITEM_SEARCH_RESULTS_UPDATED
function H.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
  local _, incomplete = Sellers.CaptureCommodities(itemID)
  if incomplete then Reread(Sellers.CaptureCommodities, itemID) end
  Answered(itemID)
end
H.COMMODITY_SEARCH_RESULTS_ADDED = H.COMMODITY_SEARCH_RESULTS_UPDATED
function H.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED() lastBrowseAt = GetTime() end
H.AUCTION_HOUSE_BROWSE_RESULTS_ADDED = H.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED
function H.AUCTION_HOUSE_CLOSED()
  if SW.active and SW.mode == "study" then SW.inflight = nil return end -- D-111: paused; Tick keeps the clock
  Sellers.StopSweep("closed")
end
-- The client dropped a queued message: if it was the sweep's search just sent, send it again (RETRIES), else skip.
function H.AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED()
  local f = SW.inflight
  if not (SW.active and f and GetTime() - f.at <= Sellers.DROP_WINDOW) then return end
  SW.drops = (SW.drops or 0) + 1
  if (f.tries or 0) >= Sellers.RETRIES then
    Miss(f.id, "dropped")
    Advance("d")
    return
  end
  SW.inflight, SW.tries = nil, (f.tries or 0) + 1 -- the same item goes out again on a later tick
end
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
  seen, seenN, resume, yieldUntil, lastBrowseAt, rowOf = {}, 0, nil, -huge, -huge, {}
  SW.active, SW.list, SW.i, SW.done, SW.result, SW.inflight, SW.paused = false, {}, 1, 0, nil, nil, nil
  SW.mode, SW.round, SW.rounds, SW.waitUntil, SW.closedAt, SW.lane, studySeen = nil, nil, nil, nil, nil, nil, {}
  SetTicker(false)
end
Sellers.Seed = Seed
