-- Augur · built-in rows (SPEC Scope): what you own, item facts, the unit's target, IDs. Secret values are skipped.
local _, ns = ...
local L = ns.L
local P = ns.Providers

local type, format, tconcat, strsplit, select, pairs, tostring, ipairs = type, string.format, table.concat, strsplit, select, pairs, tostring, ipairs

local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) end
local DIM = { 0.6, 0.6, 0.6 }

local B = {}
ns.Builtins = B

-- Does Blizzard's own tooltip already print an item level line (gear)? Then ours would repeat it (SPEC D-006).
local function HasLevelLine(data)
  local lines, fmt = type(data) == "table" and data.lines, _G.ITEM_LEVEL
  if type(lines) ~= "table" or type(fmt) ~= "string" then return false end
  local pat = "^" .. fmt:gsub("[%^%$%(%)%.%[%]%*%+%-%?]", "%%%0"):gsub("%%d", "%%d+")
  for _, ln in ipairs(lines) do
    local t = type(ln) == "table" and ln.leftText
    if type(t) == "string" and not Secret(t) and t:find(pat) then return true end
  end
  return false
end

-- item · glance: item level (when Blizzard doesn't print it) and what you own; Shift: required level, stack size.
function B.ItemRows(ctx)
  local id = ctx.id
  if type(id) ~= "number" then return nil end
  local rows = {}
  local _, _, _, ilvl, minLevel, _, _, stack = C_Item.GetItemInfo(id)
  if type(ilvl) == "number" and ilvl > 0 and not HasLevelLine(ctx.data) then
    rows[#rows + 1] = { format(L["Item level %d"], ilvl), depth = 0, color = DIM }
  end
  local bags = C_Item.GetItemCount(id, false) or 0
  local all = C_Item.GetItemCount(id, true) or bags
  if all > 0 then
    local bank = all - bags
    rows[#rows + 1] = { bank > 0 and format(L["You have %d (bank %d)"], bags, bank) or format(L["You have %d"], bags),
      depth = 0, color = DIM }
  end
  local parts = {}
  if type(minLevel) == "number" and minLevel > 1 then parts[#parts + 1] = format(L["Requires level %d"], minLevel) end
  if type(stack) == "number" and stack > 1 then parts[#parts + 1] = format(L["Stacks to %d"], stack) end
  if #parts > 0 then rows[#rows + 1] = { tconcat(parts, " · "), depth = 1, color = DIM } end
  return rows
end

-- unit · glance: who it is targeting, when that is readable (not secret).
function B.UnitRows(ctx)
  local guid = ctx.guid
  if not guid or not UnitTokenFromGUID then return nil end
  local unit = UnitTokenFromGUID(guid)
  if type(unit) ~= "string" or Secret(unit) then return nil end
  local t = unit .. "target"
  local exists = UnitExists(t)
  if Secret(exists) or not exists then return nil end
  local name = UnitName(t)
  if type(name) ~= "string" or Secret(name) then return nil end
  local you = UnitIsUnit(t, "player")
  if not Secret(you) and you then return { { L["Target: |cffff5050you|r"], depth = 0 } } end
  return { { format(L["Target: %s"], name), depth = 0 } }
end

-- The ID field of a GUID ("Creature-0-srv-inst-zone-ID-spawn"; GameObject has the same shape).
function B.GuidID(guid)
  if type(guid) ~= "string" then return nil end
  local kind, _, _, _, _, id = strsplit("-", guid)
  return kind, id
end

local LABEL = { item = "Item", spell = "Spell", aura = "Spell", mount = "Mount", currency = "Currency", quest = "Quest",
  object = "Object" }

-- Alt: IDs (and the item's icon). Units: NPC ID for creatures; nothing for players.
function B.IDRows(ctx)
  local kind, id = ctx.kind, ctx.id
  if kind == "unit" then
    local gk, nid = B.GuidID(ctx.guid)
    if nid and (gk == "Creature" or gk == "Vehicle" or gk == "Pet") then
      return { { format(L["NPC ID %s"], nid), depth = 2, color = DIM } }
    end
    return nil
  end
  if id == nil and kind == "object" then
    local gk, oid = B.GuidID(ctx.guid)
    if gk == "GameObject" then id = oid end
  end
  if id == nil then return nil end
  local text = format(L["%s ID %s"], L[LABEL[kind] or kind], tostring(id))
  if kind == "item" and C_Item.GetItemInfoInstant then
    local icon = select(5, C_Item.GetItemInfoInstant(id))
    if icon then text = text .. " · " .. format(L["Icon %s"], tostring(icon)) end
  end
  return { { text, depth = 2, color = DIM } }
end

P.Provide({ addon = "Augur", key = "facts", kind = "item", order = 10, rows = B.ItemRows })
P.Provide({ addon = "Augur", key = "origin", kind = "item", order = 70, rows = ns.Origin.Rows })
P.Provide({ addon = "Augur", key = "facts", kind = "unit", order = 10, rows = B.UnitRows })
for kind in pairs(P.KINDS) do
  P.Provide({ addon = "Augur", key = "ids", kind = kind, order = 90, rows = B.IDRows })
end
