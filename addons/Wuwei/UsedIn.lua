-- "Used in" block (SPEC D-114): the recipes an item is a reagent in, by profession, highest skill first. Names and skill
-- only, no prices (Exits.lua's block already prices the best crafts). Data (SPEC D-114): ns.USES.reagentOf[item], an
-- unfiltered "prof:req:spell:out,..." string of every recipe that uses the item; an older Uses.lua without it falls
-- back to ns.USES.items, which the pipeline FILTERS (at most three priced recipes per item).
local _, ns = ...
local L = ns.L

local type, ipairs, pcall, sort, format, gmatch, tonumber = type, ipairs, pcall, table.sort, string.format, string.gmatch, tonumber

local UsedIn = {}
ns.UsedIn = UsedIn

UsedIn.CAP = 8 -- recipes per profession before "+N more"
UsedIn.MAX_CACHED = 400 -- items kept in the group cache; dropped whole when exceeded
local GOLD, PROF, WHITE = { 1, 0.82, 0 }, { 0.6, 0.8, 1 }, { 1, 1, 1 }

local cache, cacheOf, cached = {}, nil, 0

-- Pure and cached per item id: { { prof = skillLine, recipes = { { req, out, spell } sorted by skill, highest first } },
-- ... } with the professions ordered by their highest recipe skill. nil when the item has no recipe in the data.
function UsedIn.Groups(id)
  local U = ns.USES
  if type(id) ~= "number" or not (ns.Exits and U) then return nil end
  if cacheOf ~= U then cache, cacheOf, cached = {}, U, 0 end
  local hit = cache[id]
  if hit ~= nil then return hit or nil end
  local list, index = nil, type(U.reagentOf) == "table" and U.reagentOf
  if index then -- complete index: an item it lacks is used by no recipe
    list = {}
    for prof, req, spell, out in gmatch(type(index[id]) == "string" and index[id] or "", "(%d+):(%d+):(%d+):(%d+)") do
      list[#list + 1] = { prof = tonumber(prof), req = tonumber(req), spell = tonumber(spell), out = tonumber(out) }
    end
  else
    local d = ns.Exits.Decode(id) -- fallback: the filtered recipe rows of the old format
    list = d and d.recipes or {}
  end
  local byProf, groups = {}, {}
  for _, r in ipairs(list) do
    local g = byProf[r.prof]
    if not g then g = { prof = r.prof, recipes = {} } byProf[r.prof] = g groups[#groups + 1] = g end
    g.recipes[#g.recipes + 1] = { req = r.req, out = r.out, spell = r.spell }
  end
  for _, g in ipairs(groups) do
    sort(g.recipes, function(a, b)
      if a.req ~= b.req then return a.req > b.req end
      return (a.out or 0) < (b.out or 0)
    end)
    g.top = g.recipes[1].req
  end
  sort(groups, function(a, b)
    if a.top ~= b.top then return a.top > b.top end
    return a.prof < b.prof
  end)
  if cached >= UsedIn.MAX_CACHED then cache, cached = {}, 0 end
  cache[id] = #groups > 0 and groups or false
  cached = cached + 1
  return #groups > 0 and groups or nil
end

-- A recipe's display name: its spell's name, else its output item's, else "item <id>" (not cached yet: the next
-- hover shows it, as in Exits.lua).
local function RecipeName(r)
  if type(r.spell) == "number" and C_Spell and C_Spell.GetSpellName then
    local ok, n = pcall(C_Spell.GetSpellName, r.spell)
    if ok and type(n) == "string" and n ~= "" then return n end
  end
  local n = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(r.out)
  if type(n) == "string" and n ~= "" then return n end
  if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, r.out) end
  return format(L["item %d"], r.out)
end

-- Rows { left, depth = 1, color }: header, then per profession a sub-header and "<skill>  <recipe>" lines.
function UsedIn.Rows(id)
  local groups = UsedIn.Groups(id)
  if not groups then return nil end
  local out = { { L["Used in"], depth = 1, color = GOLD } }
  for _, g in ipairs(groups) do
    out[#out + 1] = { ns.Exits.ProfName(g.prof), depth = 1, color = PROF }
    for i, r in ipairs(g.recipes) do
      if i > UsedIn.CAP then
        out[#out + 1] = { format(L["+%d more"], #g.recipes - UsedIn.CAP), depth = 1, color = { 0.6, 0.6, 0.6 } }
        break
      end
      out[#out + 1] = { format("%d  %s", r.req, RecipeName(r)), depth = 1, color = WHITE }
    end
  end
  return out
end

-- Augur provider rows (ctx.id is a plain number or nil).
function UsedIn.AugurRows(ctx)
  if not (ns.db and ns.db.enabled and ns.db.tooltip) then return nil end
  local id = type(ctx) == "table" and ctx.id
  if type(id) ~= "number" or (issecretvalue and issecretvalue(id)) then return nil end
  return UsedIn.Rows(id)
end
