-- Wanted list (SPEC D-103): the goods the owner is typically looking for decent deals on (Darkmoon Faire inputs,
-- holiday goods, raid components, smuggling options), checked by the steals scan and alerted as WANTED rows.
-- Data: ns.WANTED from Data/Carry.lua (written by `wowf-analysis export-carry` from the analysis repo's data/wanted.csv,
-- gitignored; never overwritten by the hourly pull). In-game edits go to the WuweiDB.wantedEdits overlay (D-082's pattern).
--
-- ns.WANTED = { generated, generatedAt, editsThrough?, items = { { id, tag?, house? (114|117; absent = both), qty?,
--   from?, to? (unix s, the active window), set? (owner buy_max, copper; wins), auto? = { [house] = copper },
--   basis? = { [house] = text }, commodity? (export hint), note? } } }
--
-- Carry lines with a buy limit (D-073) are goods we look for too: Wanted.Set adds them at their `from` house as
-- src "carry" rows (label CARRY), with carry's own quantity rule (qty minus the larger of bag count and units bought,
-- Keys.lua Gate). An item on both lists is the wanted line's.
-- Read-only apart from WuweiDB.wantedEdits: no AH call here.
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, format, floor, tostring = type, pairs, ipairs, string.format, math.floor, tostring

local Wanted = {}
ns.Wanted = Wanted

Wanted.AUTO_STALE = 7 * 86400 -- s: an automatic buy_max older than this is not used (re-export to refresh it)
Wanted.HOUSES = { 114, 117 }

local function Say(msg) print("|cff00ccffWuwei|r " .. msg) end
local function Now() return GetServerTime() end
local function Num(v) return type(v) == "number" and v == v and v >= 0 and v < 2 ^ 53 and v or nil end
local function ValidID(id) return type(id) == "number" and id == floor(id) and id > 0 and id < 2 ^ 31 end
local function Money(c) return ns.Plan.Money(c) end

----------------------------------------------------------------------------------------------------
-- Overlay: WuweiDB.wantedEdits = { [id] = { ts, buy?, qty?, tag?, removed?, added? } }. buy 0 = back to auto,
-- qty 0 = no cap. Entries at or before ns.WANTED.editsThrough were merged into data/wanted.csv: ignored.
----------------------------------------------------------------------------------------------------
local function Base()
  local w = ns.WANTED
  return type(w) == "table" and type(w.items) == "table" and w or nil
end

local function Through()
  local w = ns.WANTED
  local t = type(w) == "table" and Num(w.editsThrough)
  return t or 0
end

local function EditsTable(create)
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.wantedEdits) ~= "table" then
    if not create then return nil end
    db.wantedEdits = {}
  end
  return db.wantedEdits
end

local function LiveEdits()
  local t, live, through = EditsTable(), nil, Through()
  for id, e in pairs(t or {}) do
    if type(id) == "number" and type(e) == "table" and Num(e.ts) and e.ts > through then
      live = live or {}
      live[id] = e
    end
  end
  return live
end

local function Apply(line, e)
  if Num(e.buy) then line.set = e.buy > 0 and e.buy or nil end
  if Num(e.qty) then line.qty = e.qty > 0 and e.qty or nil end
  if type(e.tag) == "string" and e.tag ~= "" then line.tag = e.tag:sub(1, 24) end
  line.edited = true
  return line
end

-- The list with the overlay applied (fresh tables), in export order, then lines added in game (oldest first).
function Wanted.Lines()
  local base, live, out, seen = Base(), LiveEdits() or {}, {}, {}
  for _, raw in ipairs(base and base.items or {}) do
    if type(raw) == "table" and ValidID(raw.id) and not seen[raw.id] then
      seen[raw.id] = true
      local e = live[raw.id]
      if not (e and e.removed) then
        local line = {}
        for k, v in pairs(raw) do line[k] = v end
        out[#out + 1] = e and Apply(line, e) or line
      end
    end
  end
  local added = {}
  for id, e in pairs(live) do if not seen[id] and e.added and not e.removed then added[#added + 1] = id end end
  table.sort(added, function(a, b)
    if live[a].ts ~= live[b].ts then return live[a].ts < live[b].ts end
    return a < b
  end)
  for _, id in ipairs(added) do out[#out + 1] = Apply({ id = id }, live[id]) end
  return out
end

local function Generated()
  local w = Base()
  return w and (ns.Plan.ParseTime(w.generated) or Num(w.generatedAt)) or nil
end

-- id -> { {ts, qty}, ... }: the trading book's buys (book "main" is play, D-081; as Carry.Acquired, D-083). Built once per
-- Wanted.Set so a long list doesn't walk the ledger once per line.
function Wanted.BuyIndex()
  local idx = {}
  for _, x in ipairs(ns.Ledger and ns.Ledger.Entries() or {}) do
    if x.kind == "buy" and type(x.itemID) == "number" and x.book ~= "main" then
      local t = idx[x.itemID]
      if not t then t = {} idx[x.itemID] = t end
      t[#t + 1] = { x.ts or 0, x.qty or 0 }
    end
  end
  return idx
end

-- Units of `id` bought since `since`.
function Wanted.Bought(id, since, idx)
  local n = 0
  for _, b in ipairs((idx or Wanted.BuyIndex())[id] or {}) do
    if b[1] >= (since or 0) then n = n + b[2] end
  end
  return n
end

-- The line resolved for `house` at `now`: entry { id, src = "wanted", buyMax, basis, tag, qty?, left?, commodity? },
-- or nil and the reason it doesn't alert ("other house", "not yet", "ended", "done", "no price", "auto stale").
function Wanted.Resolve(line, house, now, idx)
  now = now or Now()
  if line.house and line.house ~= house then return nil, "other house" end
  if Num(line.from) and now < line.from then return nil, "not yet" end
  if Num(line.to) and now > line.to then return nil, "ended" end
  local buyMax, basis = Num(line.set), "set"
  if not buyMax or buyMax <= 0 then
    buyMax, basis = nil, nil
    local auto = type(line.auto) == "table" and Num(line.auto[house])
    if auto and auto > 0 then
      local gen = Generated()
      if gen and now - gen > Wanted.AUTO_STALE then return nil, "auto stale" end
      buyMax = auto
      basis = "auto: " .. (type(line.basis) == "table" and type(line.basis[house]) == "string" and line.basis[house]
        or "?")
    end
  end
  if not buyMax then return nil, "no price" end
  local left
  if Num(line.qty) and line.qty > 0 then
    local since = Generated() or 0
    local e = (LiveEdits() or {})[line.id]
    if e and e.ts > since then since = e.ts end
    left = line.qty - Wanted.Bought(line.id, since, idx)
    if left <= 0 then return nil, "done" end
  end
  return { id = line.id, src = "wanted", buyMax = buyMax, basis = basis, tag = line.tag, qty = line.qty, left = left,
    commodity = line.commodity, note = line.note }
end

local function Held(id)
  local CI = C_Item
  if not (CI and CI.GetItemCount) then return nil end
  local ok, n = pcall(CI.GetItemCount, id, false)
  return ok and type(n) == "number" and n or nil
end

-- Carry buy lines at `house` (their `from`), with Keys.lua's Gate rule: left = qty - max(bags, bought); qty 0 = hold.
local function CarryEntries(house, now, into)
  local C = ns.Carry
  if not (C and C.On and C.On(now) and C.Get) then return end
  for _, raw in ipairs(C.Get().items) do
    local e = type(raw) == "table" and ValidID(raw.id) and not into[raw.id] and C.Item(raw.id, now)
    if e and e.from == house and e.buyMax and e.buyMax > 0 then
      local left = e.qty - math.max(Held(e.id) or 0, C.Acquired and C.Acquired(e.id) or 0)
      if left > 0 then
        into[e.id] = { id = e.id, src = "carry", buyMax = e.buyMax, basis = "carry", tag = "carry", qty = e.qty,
          left = left, note = e.note }
      end
    end
  end
end

-- id -> entry for everything the wanted scan looks for at `house` now: active wanted lines, then carry buy lines.
function Wanted.Set(house, now)
  local out = {}
  if not house then return out end
  now = now or Now()
  local idx = Wanted.BuyIndex()
  for _, line in ipairs(Wanted.Lines()) do
    local e = Wanted.Resolve(line, house, now, idx)
    if e then out[e.id] = e end
  end
  CarryEntries(house, now, out)
  return out
end

-- The ids of Wanted.Set in a stable order: wanted lines in list order, then carry lines in list order.
function Wanted.Order(set)
  local ids, seen = {}, {}
  for _, line in ipairs(Wanted.Lines()) do
    if set[line.id] and not seen[line.id] then ids[#ids + 1] = line.id seen[line.id] = true end
  end
  for _, raw in ipairs(ns.Carry and ns.Carry.Get and (ns.Carry.Get() or { items = {} }).items or {}) do
    local id = type(raw) == "table" and raw.id
    if id and set[id] and not seen[id] then ids[#ids + 1] = id seen[id] = true end
  end
  return ids
end

----------------------------------------------------------------------------------------------------
-- In-game edits: /wuwei want <item> [price|auto] [qty] [tag] · /wuwei unwant <item>
----------------------------------------------------------------------------------------------------
local function Entry(id)
  local t = EditsTable(true)
  if not t then return nil end
  local e = t[id]
  if type(e) ~= "table" or not Num(e.ts) or e.ts <= Through() then e = {} t[id] = e end
  e.ts = Now()
  return e
end

local function InBase(id)
  for _, raw in ipairs(Base() and Base().items or {}) do
    if type(raw) == "table" and raw.id == id then return true end
  end
  return false
end

-- fields: { buy = copper (0 = auto), qty = n (0 = no cap), tag = text }. Adds the line if it isn't listed.
function Wanted.Want(id, fields)
  if not ValidID(id) then return false, "bad item id" end
  local e = Entry(id)
  if not e then return false, "no saved variables" end
  e.removed = nil
  if not InBase(id) then e.added = true end
  for _, k in ipairs({ "buy", "qty" }) do
    local v = fields and Num(fields[k])
    if v then e[k] = floor(v) end
  end
  local tag = fields and fields.tag
  if type(tag) == "string" and tag:match("^[%w%-_]+$") then e.tag = tag:sub(1, 24) end
  return true
end

function Wanted.Unwant(id)
  if not ValidID(id) then return false, "bad item id" end
  if not InBase(id) then
    local t = EditsTable()
    if t then t[id] = nil end
    return true
  end
  local e = Entry(id)
  if not e then return false, "no saved variables" end
  e.removed, e.added = true, nil
  return true
end

local function ItemID(text)
  local id = text and (text:match("item:(%d+)") or text:match("^%s*(%d+)%s*$"))
  return tonumber(id or "")
end

local function ItemName(id) return C_Item.GetItemNameByID(id) or ("item " .. id) end

-- "<link|id> [price|auto] [qty] [tag]": a token with g/s/c (or "auto") is the price, a bare number the quantity,
-- a word the tag. Pure: returns id, fields or nil, why.
function Wanted.ParseWant(rest)
  rest = rest or ""
  local id, tail = rest:match("item:(%d+)[^|]*|h.-|h|r%s*(.*)$")
  if not id then id, tail = rest:match("^%s*(%d+)%s*(.-)%s*$") end
  id = tonumber(id or "")
  if not id then return nil, "usage" end
  local f = {}
  for tok in (tail or ""):gmatch("%S+") do
    local low = tok:lower()
    if low == "auto" then f.buy = 0
    elseif low:match("^%d+$") then f.qty = tonumber(low)
    elseif low:match("^[%dgsc]+$") and low:match("%d") then
      local c = ns.Keys and ns.Keys.ParseMoney and ns.Keys.ParseMoney(low)
      if not c then return nil, "price" end
      f.buy = c
    else f.tag = tok end
  end
  return id, f
end

local function LineText(line, now)
  local parts = {}
  for _, h in ipairs(Wanted.HOUSES) do
    if not line.house or line.house == h then
      local e, why = Wanted.Resolve(line, h, now)
      local label = h == ns.Plan.BLACKWATER and "BW" or "Horde"
      if e then
        parts[#parts + 1] = format("%s ≤ %s (%s)%s", label, Money(e.buyMax), e.basis,
          e.left and format(L[" ×%d left"], e.left) or "")
      else
        parts[#parts + 1] = format("%s %s", label, L[why])
      end
    end
  end
  return format("%s%s: %s", ItemName(line.id), line.tag and (" [" .. line.tag .. "]") or "", table.concat(parts, " · "))
    .. (line.edited and L[" (edited)"] or "")
end

function Wanted.ListLines(now)
  local lines = Wanted.Lines()
  if #lines == 0 then return { L["wanted: no lines (data/wanted.csv via export-carry, or /wuwei want <item>)"] } end
  local out = { format(L["wanted: %d lines · %d active here"], #lines,
    (function() local n = 0 for _ in pairs(Wanted.Set(ns.House.Detect(), now)) do n = n + 1 end return n end)()) }
  for _, line in ipairs(lines) do out[#out + 1] = "  " .. LineText(line, now) end
  return out
end

function Wanted.Slash(cmd, rest)
  if cmd == "wanted" then
    for _, l in ipairs(Wanted.ListLines()) do Say(l) end
    return
  end
  if cmd == "unwant" then
    local id = ItemID(rest)
    if not id then Say(L["usage: /wuwei unwant <item link or id>"]) return end
    Wanted.Unwant(id)
    Say(format(L["wanted: %s removed"], ItemName(id)))
  else
    local id, f = Wanted.ParseWant(rest)
    if not id then
      Say(f == "price" and L["wanted: can't read that price (e.g. 4g50s, 95s, auto)"]
        or L["usage: /wuwei want <item link or id> [price|auto] [qty] [tag]"])
      return
    end
    local ok, why = Wanted.Want(id, f)
    if not ok then Say(L["wanted: "] .. L[why]) return end
    for _, line in ipairs(Wanted.Lines()) do
      if line.id == id then Say(L["wanted: "] .. LineText(line)) end
    end
  end
  if ns.Panel and ns.Panel.Refresh then ns.Panel.Refresh() end
end

-- Tooltip: "Wuwei: WANTED ≤ 45s (auto: 14d low) · faire · ×12 left".
function Wanted.TooltipLine(id)
  if not (ns.db and ns.db.enabled) then return nil end
  local house = ns.House.Detect()
  for _, line in ipairs(Wanted.Lines()) do
    if line.id == id then
      local e, why = Wanted.Resolve(line, house)
      local head = ns.Plan.Colorize("WANTED", "WANTED")
      if not e then return "Wuwei: " .. head .. " (" .. L[why] .. ")" .. (line.tag and (" · " .. line.tag) or "") end
      return "Wuwei: " .. head .. " ≤ " .. Money(e.buyMax) .. " (" .. e.basis .. ")" .. (e.tag and (" · " .. e.tag) or "")
        .. (e.left and format(L[" · ×%d left"], e.left) or "")
    end
  end
  return nil
end
