-- Augur · where an item comes from (SPEC D-006 to D-008): an optional adapter over Polestar's Lookup, shown at depth 1.
-- Polestar is another addon's Lua, not a Blizzard API (reference/polestar.md): `Lookup.Sources` is not in its docs/API.md
-- (only its source header), so everything is feature-detected, pcalled and type-checked. Absent, another API version, an
-- error or an empty answer all mean "no origin block", never an error line. Nothing here is saved or copied.
local _, ns = ...
local L = ns.L

local type, pcall, ipairs, rawget, sort, format, tostring = type, pcall, ipairs, rawget, table.sort, string.format, tostring

local O = {}
ns.Origin = O

O.CAP = 5 -- rows per source type before "+N more" (a common cloth drops from dozens of mobs)
local DIM, GOLD, GREY = { 0.6, 0.6, 0.6 }, { 1, 0.82, 0 }, { 0.5, 0.5, 0.5 }
local SEP = " \194\183 " -- " · "

-- Display order of Polestar's row types (Sources.lua builders); unknown types follow.
local ORDER = { "world", "drop", "vendor", "object", "container", "quest", "gift", "craft", "rep", "pvp" }
local LABEL = {
  drop = L["Drop"], vendor = L["Vendor"], object = L["Object"], container = L["Container"],
  quest = L["Quest reward"], gift = L["Given by"], craft = L["Crafted"], rep = L["Reputation"], pvp = L["PvP"],
}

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

-- One plain row from Polestar's, or nil. Only strings and numbers are taken; anything else is dropped.
local function Plain(r)
  if type(r) ~= "table" then return nil end
  local t = r.type
  if type(t) ~= "string" then return nil end
  local function str(v) return type(v) == "string" and v ~= "" and not Secret(v) and v or nil end
  local chance = type(r.chance) == "number" and r.chance > 0 and r.chance or nil
  return { type = t, label = str(r.label), detail = str(r.detail), zone = str(r.zone), chance = chance,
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

-- Pure: rows for a list of Polestar source rows. Header, then per type (display order) up to CAP rows, best drop chance
-- first, then "+N more". A retired item (every row retired) is one line: "No longer obtainable".
function O.Format(list)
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
  local out = { { L["Source"], depth = 1, color = GOLD } }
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
    sort(g, function(a, b) -- stable: Polestar's own ranking breaks ties
      if (a.chance or 0) ~= (b.chance or 0) then return (a.chance or 0) > (b.chance or 0) end
      return a.i < b.i
    end)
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
  local sources = Sources()
  if not sources or InCombatLockdown() then return nil end
  local ok, list = pcall(sources, "item", id, true)
  if not ok or type(list) ~= "table" or #list == 0 then return nil end
  local rows = O.Format(list)
  if not rows then return nil end
  if (ctx.depth or 0) < 1 then return { rows[1] } end -- only so Augur knows there is more behind Shift
  return rows
end
