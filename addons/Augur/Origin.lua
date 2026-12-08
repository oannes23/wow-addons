-- Augur · where an item comes from (SPEC D-006 to D-008): an optional adapter over Polestar's Lookup, shown at depth 1.
-- Polestar is another addon's Lua, not a Blizzard API (reference/polestar.md): `Lookup.Sources` is not in its docs/API.md
-- (only its source header), so everything is feature-detected, pcalled and type-checked. Absent, another API version, an
-- error or an empty answer all mean "no origin block", never an error line. Nothing here is saved or copied.
-- Fallback (D-008, amended): without live Polestar, or when its call errors, `ns.ORIGIN` (Data/Origin.lua) answers if the
-- file exists. That file is a private, gitignored, Mac-only snapshot written by the owner's pipeline (analysis D-026 and
-- D-031); it is never in the repo or a release, so on any other install `ns.ORIGIN` is nil and nothing changes. Its block
-- header says "(snapshot)": the data may be stale.
local _, ns = ...
local L = ns.L

local type, pcall, ipairs, rawget, sort, format, tostring = type, pcall, ipairs, rawget, table.sort, string.format, tostring

local O = {}
ns.Origin = O

O.CAP = 5 -- rows per source type before "+N more" (a common cloth drops from dozens of mobs)
O.ROLL_MIN = 3 -- mobs in one zone (or instance) at similar chances that collapse into one row (SPEC D-007 rollup)
O.ROLL_BAND = 2 -- "similar": within x2 of the place's median chance, either way
local DIM, GOLD, GREY = { 0.6, 0.6, 0.6 }, { 1, 0.82, 0 }, { 0.5, 0.5, 0.5 }
local SEP = " \194\183 " -- " · "

-- Display order of Polestar's row types (Sources.lua builders); unknown types follow.
local ORDER = { "world", "drop", "vendor", "object", "container", "quest", "gift", "craft", "rep", "pvp" }
local LABEL = {
  drop = L["Drop"], vendor = L["Vendor"], object = L["Object"], container = L["Container"],
  quest = L["Quest reward"], gift = L["Given by"], craft = L["Crafted"], rep = L["Reputation"], pvp = L["PvP"],
}

local SNAPSHOT = " |cff808080" .. L["(snapshot)"] .. "|r"
local TYPE = { w = "world", d = "drop", v = "vendor", o = "object", c = "craft", q = "quest", g = "gift", r = "rep",
  p = "pvp", n = "container" }

local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) end

-- Polestar's Lookup.Sources when it is installed at an API version this code was written for, else nil.
local function Sources()
  local p = rawget(_G, "Polestar")
  if type(p) ~= "table" or type(p.API) ~= "table" or p.API.version ~= 1 then return nil end
  local lookup = p.Lookup
  if type(lookup) ~= "table" or type(lookup.Sources) ~= "function" then return nil end
  return lookup.Sources
end

function O.Available() return Sources() ~= nil end

-- The snapshot's rows for an item, shaped like Polestar's, or nil. One string per item (Data/Origin.lua):
-- rows joined by "\n", row = `t|label|where|chance`; `where` is a base-36 index into ns.ORIGIN_PLACES; `x` = retired;
-- `+t|N` = N rows of type t left out of the file (they only count towards "+N more"; `skip` rows draw nothing).
local function SnapshotList(id)
  local data = rawget(ns, "ORIGIN")
  local s = type(data) == "table" and data[id]
  if type(s) ~= "string" then return nil end
  local places = type(ns.ORIGIN_PLACES) == "table" and ns.ORIGIN_PLACES or {}
  local list = {}
  for row in s:gmatch("[^\n]+") do
    local f = {}
    for p in (row .. "|"):gmatch("([^|]*)|") do f[#f + 1] = p end
    local code = f[1]
    if code == "x" then
      list[#list + 1] = { type = "drop", available = false, why = "retired" }
    elseif code:sub(1, 1) == "+" then
      for _ = 1, tonumber(f[2]) or 0 do list[#list + 1] = { type = TYPE[code:sub(2)] or "drop", skip = true } end
    elseif TYPE[code] then
      local r = { type = TYPE[code], label = f[2] ~= "" and f[2] or nil, available = true,
        chance = tonumber(f[4]), zone = places[tonumber(f[3] or "", 36) or 0] }
      if code == "w" then r.detail = f[2] ~= "" and (L["World drop"] .. SEP .. L["Level"] .. " " .. f[2]) or L["World drop"] end
      list[#list + 1] = r
    end
  end
  return #list > 0 and list or nil
end

function O.HasSnapshot() return type(rawget(ns, "ORIGIN")) == "table" end

-- One plain row from Polestar's, or nil. Only strings and numbers are taken; anything else is dropped.
local function Plain(r)
  if type(r) ~= "table" then return nil end
  local t = r.type
  if type(t) ~= "string" then return nil end
  local function str(v) return type(v) == "string" and v ~= "" and not Secret(v) and v or nil end
  local chance = type(r.chance) == "number" and r.chance > 0 and r.chance or nil
  return { type = t, label = str(r.label), detail = str(r.detail), zone = str(r.zone), chance = chance, skip = r.skip,
    blocked = r.available == false, why = r.why, whyText = str(r.whyText) }
end

-- "Drop · Deadmines" -> "Deadmines": an instance drop has no zone field, only the instance in the detail text.
local function WhereFromDetail(detail)
  local at = detail and detail:find(SEP, 1, true)
  return at and detail:sub(at + #SEP) or nil
end

local function Percent(c)
  local s = format("%.1f", c > 100 and 100 or c)
  return (s:gsub("%.0$", "")) .. "%"
end

local function RowText(r)
  if r.text then return r.text end -- a rollup row is already text
  if r.skip then return nil end -- a snapshot row left out of the file: counted for "+N more", never drawn
  if r.type == "world" then return r.detail or L["World drop"] end
  local head = LABEL[r.type]
  local text = r.label or r.detail or head
  if not text then return nil end
  if head and r.label then text = head .. ": " .. text end
  if r.chance then text = text .. " (" .. Percent(r.chance) .. ")" end
  local where = r.zone or (r.type == "drop" and WhereFromDetail(r.detail)) or nil
  if where then text = text .. SEP .. where end
  if r.blocked and r.whyText then text = text .. " (" .. r.whyText .. ")" end
  return text
end

-- Drop rollup (SPEC D-007): drops with a chance and a place (zone, or instance from the detail text) are grouped by
-- place. The band is median/BAND .. median*BAND of the place's chances; the in-band mobs collapse into one row when
-- there are at least ROLL_MIN, shown as the chance (or the range at display precision) and "<place> mobs (N)".
-- Everything else stays its own row: chances outside the band (far above or below), unavailable rows, rows with no
-- chance or place, and places with fewer than ROLL_MIN in the band. Returns the individual rows (chance descending, stable)
-- then the rollups (chance descending). The rows polestar/snapshot carry no rare/elite/boss flag (verified), so a chance
-- outlier is the only exception that can be told apart.
local function Rollup(g)
  local byPlace, places, single, rolled = {}, {}, {}, {}
  for _, r in ipairs(g) do
    local place = r.chance and r.available ~= false and not r.blocked and not r.skip
      and (r.zone or WhereFromDetail(r.detail)) or nil
    if place then
      local b = byPlace[place]
      if not b then b = {} byPlace[place] = b places[#places + 1] = place end
      b[#b + 1] = r
    else
      single[#single + 1] = r
    end
  end
  for _, place in ipairs(places) do
    local b = byPlace[place]
    local cs = {}
    for i, r in ipairs(b) do cs[i] = r.chance end
    sort(cs)
    local n = #cs
    local med = n % 2 == 1 and cs[(n + 1) / 2] or (cs[n / 2] + cs[n / 2 + 1]) / 2
    local lo, hi = med / O.ROLL_BAND, med * O.ROLL_BAND
    local inband, out = {}, {}
    for _, r in ipairs(b) do
      if r.chance >= lo and r.chance <= hi then inband[#inband + 1] = r else out[#out + 1] = r end
    end
    if #inband >= O.ROLL_MIN then
      local cmin, cmax, first = inband[1].chance, inband[1].chance, inband[1].i
      for _, r in ipairs(inband) do
        if r.chance < cmin then cmin = r.chance end
        if r.chance > cmax then cmax = r.chance end
        if r.i < first then first = r.i end
      end
      local a, z = Percent(cmin), Percent(cmax)
      rolled[#rolled + 1] = { type = "drop", chance = cmax, i = first, available = true,
        text = LABEL.drop .. ": " .. (a == z and a or (a:gsub("%%$", "") .. "\226\128\147" .. z)) .. SEP
          .. format(L["%s mobs (%d)"], place, #inband) }
      for _, r in ipairs(out) do single[#single + 1] = r end
    else
      for _, r in ipairs(b) do single[#single + 1] = r end
    end
  end
  local function byChance(a, b)
    if (a.chance or 0) ~= (b.chance or 0) then return (a.chance or 0) > (b.chance or 0) end
    return a.i < b.i
  end
  sort(single, byChance)
  sort(rolled, byChance)
  for _, r in ipairs(rolled) do single[#single + 1] = r end
  return single
end

-- Pure: rows for a list of Polestar source rows. Header, then per type (display order) up to CAP rows, best drop chance
-- first, then "+N more". A retired item (every row retired) is one line: "No longer obtainable". `snapshot` marks the
-- header as stored data.
function O.Format(list, snapshot)
  local groups, order, retired, total = {}, {}, 0, 0
  for _, raw in ipairs(list) do
    local r = Plain(raw)
    if r then
      total = total + 1
      if r.why == "retired" then retired = retired + 1 end
      local g = groups[r.type]
      if not g then g = {} groups[r.type] = g order[#order + 1] = r.type end
      g[#g + 1] = r
    end
  end
  if total == 0 then return nil end
  local out = { { L["Source"] .. (snapshot and SNAPSHOT or ""), depth = 1, color = GOLD } }
  if retired == total then
    out[2] = { L["No longer obtainable"], depth = 1, color = GREY }
    return out
  end
  local rank = {}
  for i, t in ipairs(ORDER) do rank[t] = i end
  sort(order, function(a, b)
    local ra, rb = rank[a] or 99, rank[b] or 99
    if ra ~= rb then return ra < rb end
    return a < b
  end)
  for _, t in ipairs(order) do
    local g = groups[t]
    for i, r in ipairs(g) do r.i = i end
    if t == "drop" then
      g = Rollup(g) -- exceptions first, then the rollups; the cap below counts a rollup as one row
    else
      sort(g, function(a, b) -- stable: Polestar's own ranking breaks ties
        if (a.chance or 0) ~= (b.chance or 0) then return (a.chance or 0) > (b.chance or 0) end
        return a.i < b.i
      end)
    end
    local shown = 0
    for _, r in ipairs(g) do
      local text = RowText(r)
      if text then
        if shown >= O.CAP then break end
        shown = shown + 1
        out[#out + 1] = { text, depth = 1, color = r.blocked and DIM or nil }
      end
    end
    if #g > shown then out[#out + 1] = { format(L["+%d more"], #g - shown), depth = 1, color = DIM } end
  end
  return #out > 1 and out or nil
end

-- Impure: ctx.id is the item id (plain or nil). Polestar loads its Codex on first use (a one-off hitch, never in combat)
-- and caches rankings for five seconds itself, so a rebuild on Shift costs a lookup and a format.
function O.Rows(ctx)
  local id = type(ctx) == "table" and ctx.id
  if type(id) ~= "number" or Secret(id) then return nil end
  if InCombatLockdown() then return nil end
  local list, stored
  local sources = Sources()
  if sources then
    local ok, got = pcall(sources, "item", id, true)
    if ok then
      if type(got) ~= "table" or #got == 0 then return nil end -- live Polestar knows nothing: that is the answer
      list = got
    end
  end
  if not list then -- no live Polestar (or its call failed): the stored snapshot, when this install has one
    list, stored = SnapshotList(id), true
    if not list then return nil end
  end
  local rows = O.Format(list, stored)
  if not rows then return nil end
  if (ctx.depth or 0) < 1 then return { rows[1] } end -- only so Augur knows there is more behind Shift
  return rows
end
