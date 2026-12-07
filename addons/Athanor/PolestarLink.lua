-- Polestar, optional (SPEC D-019, D-020): a third-party levelling-guide addon (GPL-3.0). Only its documented API is used
-- (docs/API.md; reference/polestar.md), checked at each use (`Polestar.API.version == 1`, else absent), every call
-- pcalled and every return type-checked. Without Polestar, or with another API version, Athanor behaves the same
-- minus the Polestar line, the Guide me button and the route guide.
--   * Guide me (D-019): Lookup.BuildGuide("recipe", recipeItemID) -> RegisterGuide -> Engine.SetGuide.
--   * Source text (D-019): the same built guide read through Polestar's documented guide-table format.
--   * The route as a guide (D-020): Lookup.RegisterPlanner("athanor", build); API.ReplaceSteps as the route changes.
local _, ns = ...
local L = ns.L

local type, ipairs, pcall, format, tostring, tonumber, min, ceil, concat =
  type, ipairs, pcall, string.format, tostring, tonumber, math.min, math.ceil, table.concat

local Star = {}
ns.Star = Star

Star.VERSION = 1      -- the Polestar.API.version this code was written for
Star.KIND = "athanor" -- our planner kind (letters only)
Star.MAX_STEPS = 9    -- route steps sent to Polestar (the panel's visible steps)

-- The Polestar table when its documented API is version 1, else nil.
function Star.API()
  local ok, P = pcall(function()
    local P = Polestar
    if type(P) == "table" and type(P.API) == "table" and P.API.version == Star.VERSION then return P end
    return nil
  end)
  if ok then return P end
  return nil
end

function Star.Available() return Star.API() ~= nil end

-- pcall a Polestar function: returns false when it isn't a function or raised, else true and its returns.
local function Call(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)
end

local function Field(t, k)
  if type(t) ~= "table" then return nil end
  return t[k]
end

local function Str(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "string" and v ~= "" then return v end
  return nil
end

local function ItemName(id)
  local it = ns.LADDER and ns.LADDER.items[id]
  return (C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or (it and it.n) or ("item:" .. tostring(id))
end

-- Zone name of a uiMapID (C_Map.GetMapInfo; MayReturnNothing). nil when unreadable.
local function Zone(map)
  if type(map) ~= "number" or not (C_Map and C_Map.GetMapInfo) then return nil end
  local ok, info = pcall(C_Map.GetMapInfo, map)
  if not ok or type(info) ~= "table" then return nil end
  return Str(info.name)
end

-- Polestar's verbs (guide goal `t`, ARCHITECTURE "Guide data") that say where an item comes from.
-- Each: { text with the NPC/target/quest, text without one }.
local SOURCE = {
  buy = { "vendor %s", "vendor" }, kill = { "drop %s", "drop" }, accept = { "quest %s", "quest" },
  turnin = { "quest %s", "quest" }, talk = { "from %s", "from an NPC" }, craft = { "crafted", "crafted" },
  auction = { "auction house", "auction house" },
}

-- Where a built guide gets its item (D-019): the last step with a source goal, as "vendor Name (Zone) · note". nil
-- when the guide has no step Athanor can read (any shape change reads as nothing, never as an error).
function Star.Describe(guide)
  local steps = Field(guide, "steps")
  if type(steps) ~= "table" then return nil end
  for i = #steps, 1, -1 do
    local st = steps[i]
    local goals = Field(st, "goals")
    if type(goals) == "table" then
      local verb, who, map
      for _, g in ipairs(goals) do
        local t = Field(g, "t")
        if type(Field(g, "map")) == "number" then map = map or g.map end
        if not verb and type(t) == "string" and SOURCE[t] then
          verb = t
          if t == "kill" then who = Str(g.target)
          elseif t == "accept" or t == "turnin" then who = Str(g.title)
          else who = Str(g.npcName) end
        end
      end
      if verb then
        local fmt = SOURCE[verb]
        local text = (who and fmt[1]:find("%s", 1, true)) and format(L[fmt[1]], who) or L[fmt[2]]
        local zone = Zone(map)
        if zone then text = text .. " (" .. zone .. ")" end
        local note = Str(Field(st, "note"))
        if note then text = text .. " · " .. note end
        return text
      end
    end
  end
  return nil
end

local sources = {} -- [recipe item] = text | false: one BuildGuide per recipe item per session (D-019)

-- Where Polestar says a recipe item comes from, as text, or nil.
function Star.SourceOf(item)
  if type(item) ~= "number" then return nil end
  if sources[item] ~= nil then return sources[item] or nil end
  local P = Star.API()
  if not P then return nil end
  local ok, guide = Call(Field(P.Lookup, "BuildGuide"), "recipe", item)
  local text = ok and Star.Describe(guide) or nil
  sources[item] = text or false
  return text
end

-- Build Polestar's guide to a recipe item, register it and open it with the arrow. Returns ok, reason.
function Star.GuideMe(item)
  local P = Star.API()
  if not P then
    ns.Say(L["Polestar isn't loaded (or its API changed)."])
    return false, "absent"
  end
  local name = ItemName(item)
  local ok, guide, why = Call(Field(P.Lookup, "BuildGuide"), "recipe", item)
  if not (ok and type(guide) == "table" and type(guide.id) == "string") then
    why = ok and why or "error"
    ns.Say(format(L["Polestar has no guide to %s (%s)."], name, tostring(why or "?")))
    return false, why
  end
  local ok2, done, why2 = Call(P.RegisterGuide, guide)
  if not (ok2 and done) then
    why2 = ok2 and why2 or "error"
    ns.Say(format(L["Polestar refused the guide to %s (%s)."], name, tostring(why2 or "?")))
    return false, why2
  end
  local ok3, shown = Call(Field(P.Engine, "SetGuide"), guide.id)
  if not (ok3 and shown) then
    ns.Say(format(L["Polestar couldn't open the guide to %s."], name))
    return false, "setguide"
  end
  ns.Say(format(L["Polestar: guiding you to %s."], name))
  return true
end

-- The route as Polestar guide steps (D-020): per step, optional buy goals for what it needs, a learn goal for an
-- unlearned trainer recipe, and a craft goal done at the step's end skill.
function Star.RouteSteps(ctx, steps)
  local P = ns.Planner
  local out, used = {}, {}
  local function Have(id) return (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(id, true)) or 0 end
  for i = 1, min(#steps, Star.MAX_STEPS) do
    local st = steps[i]
    local goals = {}
    local rc = st.recipe
    if rc and rc.src ~= "bags" then -- the recipe item the route buys (D-021)
      goals[#goals + 1] = { t = "buy", item = rc.item, itemName = ItemName(rc.item), count = 1, optional = true }
    end
    for _, b in ipairs(P.Shopping(ctx, st, Have, used)) do
      if b.buy > 0 then
        goals[#goals + 1] = { t = "buy", item = b.id, itemName = ItemName(b.id), count = b.need, optional = true }
      end
    end
    if st.how == "learn" or st.how == "learn~" or st.how == "buy" then goals[#goals + 1] = { t = "learn", spell = st.spell, spellName = st.r.n } end
    local crafts = ceil(st.crafts - 1e-9)
    local craft = { t = "craft", spell = st.spell, spellName = st.r.n, count = crafts, untilSkill = st.to }
    if st.r.o then craft.item, craft.itemName = st.r.o, ItemName(st.r.o) end
    goals[#goals + 1] = craft
    out[#out + 1] = { title = format("%s %d-%d", st.r.n, st.from, st.to),
                      note = format(L["~%d crafts · %s per skill point"], crafts, P.Money(st.cost / math.max(1, st.to - st.from))),
                      goals = goals }
  end
  return out
end

-- What makes two step lists the same route for ReplaceSteps: spells, ranges and counts.
function Star.Signature(list)
  local parts = {}
  for _, st in ipairs(list or {}) do
    for _, g in ipairs(st.goals or {}) do
      parts[#parts + 1] = format("%s:%s:%s:%s:%s", tostring(g.t), tostring(g.spell), tostring(g.item), tostring(g.count),
        tostring(g.untilSkill))
    end
    parts[#parts + 1] = "|"
  end
  return concat(parts, ",")
end

-- Our planner kind's build(id): id is a profession; built from the last own route of it (Panel.last, D-010).
function Star.Build(id)
  local prof = tonumber(id)
  local s = ns.Panel and ns.Panel.last
  if not (prof and s and s.prof == prof and ns.LADDER) then return nil, L["open your profession window"] end
  local ctx, steps = ns.Panel.Compute(s)
  local list = Star.RouteSteps(ctx, steps)
  if #list == 0 then return nil, "noguide" end
  return { title = format(L["Athanor: %s"], s.name or tostring(prof)), steps = list }
end

-- Register the planner kind once Polestar answers (load, or the first ShowRoute).
function Star.Init()
  if Star.registered then return true end
  local P = Star.API()
  if not P then return false end
  local ok = Call(Field(P.Lookup, "RegisterPlanner"), Star.KIND, function(id)
    local okB, guide, why = pcall(Star.Build, id) -- never raise into Polestar
    if okB then return guide, why end
    return nil, "error"
  end)
  Star.registered = ok and true or nil
  return Star.registered == true
end

-- /athanor polestar (D-020): build our planner's guide for the profession last on screen and open it.
function Star.ShowRoute()
  local P = Star.API()
  if not P then return ns.Say(L["Polestar isn't loaded (or its API changed)."]) end
  if not Star.Init() then return ns.Say(L["Polestar refused Athanor's route planner."]) end
  local s = ns.Panel and ns.Panel.last
  if not s then return ns.Say(L["Open a profession first."]) end
  local ok, guide, why = Call(Field(P.Lookup, "BuildGuide"), Star.KIND, s.prof)
  if not (ok and type(guide) == "table" and type(guide.id) == "string") then
    return ns.Say(format(L["Polestar built no route (%s)."], tostring(ok and why or "error")))
  end
  local sig = Star.Signature(guide.steps)
  local ok2, done, why2 = Call(P.RegisterGuide, guide)
  if not (ok2 and done) then return ns.Say(format(L["Polestar refused the route (%s)."], tostring(ok2 and why2 or "error"))) end
  local ok3, shown = Call(Field(P.Engine, "SetGuide"), guide.id)
  if not (ok3 and shown) then return ns.Say(L["Polestar couldn't open the route."]) end
  Star.routeId, Star.routeProf, Star.sig = guide.id, s.prof, sig
  ns.Say(format(L["Polestar: the %s route is open."], s.name or "?"))
end

-- Send a changed route to the open Polestar guide (D-020). Called from our own events (never a Polestar handler).
function Star.Update(state, ctx, steps)
  if not (Star.routeId and state and state.prof == Star.routeProf) then return end
  local P = Star.API()
  if not P then return end
  local list = Star.RouteSteps(ctx, steps)
  if #list == 0 then return end
  local sig = Star.Signature(list)
  if sig == Star.sig then return end
  local ok, done, why = Call(Field(P.API, "ReplaceSteps"), Star.routeId, list)
  if ok and done then
    Star.sig = sig
  elseif ok and why == "unknown guide" then
    Star.routeId, Star.routeProf, Star.sig = nil, nil, nil
  end
end
