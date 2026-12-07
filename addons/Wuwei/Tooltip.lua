-- One quiet tooltip line for items in the plan: "Wuwei: SHUTTLE → BW ≥ 65s · ref 3s 60c · 42m".
-- Shuttle toggle off (default): "Wuwei: SELL ≥ 2s · ref 2s 10c · BW ≥ 65s (2.4×) shuttle off · 42m", or for an item
-- whose only play is the shuttle, "Wuwei: SHUTTLE (off) → BW ≥ 65s (2.4×) · ref 3s 60c · 42m" (information only).
-- Items only in the steals watchlist: "Wuwei: STEAL ≤ 22g 50s · fair 45g (n 6) · 42m" (the plan line wins, D-039).
-- Above it, for every item in Data/Prices.lua: the two-house price block (Prices.lua, D-042 to D-046).
local addonName, ns = ...

local Tooltip = {}
ns.Tooltip = Tooltip

-- Pure: the line for an item ID in the current house, or nil when the item is not in the plan.
local PlanLine
function Tooltip.Line(id) return ns.Polestar.Line(id, PlanLine(id)) end -- D-113
function PlanLine(id)
  local carry = id and ns.Carry and ns.Carry.TooltipLine(id) -- the current carry plan wins (D-073)
  if carry then return carry end
  local wanted = id and ns.Wanted and ns.Wanted.TooltipLine(id) -- the owner's wanted list next (D-103)
  if wanted then return wanted end
  local Plan = ns.Plan
  local it = id and Plan.Item(id)
  if not it then return id and ns.Steals and ns.Steals.TooltipLine(id) or nil end
  local house = ns.House.Detect()
  local rule = Plan.Rule(it, house)
  local parts = { Plan.Colorize(it.signal, Plan.Label(it.signal) .. (rule ~= "" and (" " .. rule) or "")) }
  local ref = Plan.RefPrice(it, house)
  if ref and it.signal ~= "HOLD" then parts[#parts + 1] = "ref " .. Plan.Money(ref) end
  if it.shuttle and it.signal ~= "INFO" then
    local info = Plan.ShuttleInfo(it)
    if info then parts[#parts + 1] = Plan.Colorize("INFO", info .. " shuttle off") end
  end
  parts[#parts + 1] = Plan.AgeText()
  return "Wuwei: " .. table.concat(parts, " · ")
end

-- The two-house price block (SPEC D-042 to D-046) as { left, right } rows, or nil. `data` is the tooltip data (stack
-- count and the sell price line come from it); nil data = a bare item ID, one unit, no vendor flags.
-- Below it, the uses block (vendor price, best use, crafts and disenchant per unit; Exits.lua, D-052).
function Tooltip.PriceRows(id, data, mode)
  local Prices = ns.Prices
  mode = mode or Prices.Mode() -- optional override (Augur rows ask for "short" and "full" explicitly, D-071)
  local stock = ns.Vendor and ns.Vendor.TooltipLine(id) -- a limited-stock vendor flip seen earlier (D-061)
  if mode == "off" then return stock and { { stock } } or nil end -- prices off: the vendor memory still shows
  local count, vendorUnit = Prices.Context(data)
  local house, _, confident = ns.House.Detect()
  local rows = Prices.Get() and Prices.Lines(id, { mode = mode, house = house, confident = confident, count = count,
    vendorUnit = vendorUnit, now = GetServerTime() }) or {}
  local ranks = ns.Exits and ns.Exits.Ranks() or {}
  local best = ns.Exits and (ns.USES or Prices.Get()) and ns.Exits.BestRow(id, { vendorUnit = vendorUnit, ranks = ranks }) -- D-063
  if ns.Polestar.Needed(id) then best = ns.Polestar.Row() end -- D-113: a quest needs it: no exit advice
  if best then rows[#rows + 1] = best end
  local uses = ns.Exits and ns.USES and ns.Exits.Lines(id, { mode = mode, house = house, count = count,
    ranks = ranks, known = ns.Exits.Known, profName = ns.Exits.ProfName })
  for _, r in ipairs(uses or {}) do rows[#rows + 1] = r end
  if stock then rows[#rows + 1] = { stock } end
  return #rows > 0 and rows or nil
end

-- Post-call receives (tooltip, tooltipData); tooltipData.id is the item ID (cf. Blizzard TooltipUtil.lua). It runs after
-- every data line, so the price block lands below Blizzard's sell price (D-042); the plan/steals line stays last.
local function OnItemTooltip(tooltip, data)
  if not (ns.db and ns.db.enabled and ns.db.tooltip) then return end
  local id = data and data.id
  if not id or (issecretvalue and issecretvalue(id)) then return end
  if not (tooltip and tooltip.AddLine) then return end
  if not tooltip.isShopping and tooltip.AddDoubleLine then -- comparison tooltips skip it, as Blizzard skips sell price
    local rows = Tooltip.PriceRows(id, data)
    if rows then
      for _, r in ipairs(rows) do
        if r[2] then tooltip:AddDoubleLine(r[1], r[2], 1, 1, 1, 1, 1, 1) else tooltip:AddLine(r[1], 1, 1, 1) end
      end
    end
  end
  if not tooltip.isShopping and tooltip.AddDoubleLine and IsShiftKeyDown and IsShiftKeyDown() then
    for _, r in ipairs(ns.UsedIn and ns.UsedIn.Rows(id) or {}) do -- D-114: without Augur, Shift gates the new block
      local c = r.color or { 1, 1, 1 }
      tooltip:AddLine(r[1], c[1], c[2], c[3])
    end
  end
  local line = Tooltip.Line(id)
  if line then tooltip:AddLine(line) end
end

-- Augur provider rows (SPEC D-071, repo ADR 0004). Pure and cheap: it runs on every tooltip rebuild. Plan line first
-- (the decision signal), then the glance price rows (short mode), then the full block at depth 1. Under ctx.depth >= 1
-- the full rows replace the short ones; at depth 0 they ride along as hidden depth-1 rows so Augur shows "Shift: more".
local WHITE = { 1, 1, 1 }
local function Tag(out, rows, depth)
  for _, r in ipairs(rows or {}) do out[#out + 1] = { r[1], r[2], depth = depth, color = WHITE } end
end

function Tooltip.AugurRows(ctx)
  if not (ns.db and ns.db.enabled and ns.db.tooltip) then return nil end
  local id = type(ctx) == "table" and ctx.id
  if type(id) ~= "number" or (issecretvalue and issecretvalue(id)) then return nil end
  local out = {}
  local line = Tooltip.Line(id)
  if line then out[1] = { line, depth = 0 } end
  local mode = ns.Prices.Mode()
  local data = ctx.data
  if mode == "full" then
    if (ctx.depth or 0) >= 1 then
      Tag(out, Tooltip.PriceRows(id, data, "full"), 1)
    else
      Tag(out, Tooltip.PriceRows(id, data, "short"), 0)
      Tag(out, Tooltip.PriceRows(id, data, "full"), 1)
    end
  else
    Tag(out, Tooltip.PriceRows(id, data, mode), 0) -- "short": glance rows only; "off": the vendor memory row
  end
  return out
end

function Tooltip.Init()
  if Tooltip.registered then return end
  local spec = { addon = addonName or "Wuwei", kind = "item", order = 50, rows = Tooltip.AugurRows }
  if EventRegistry and EventRegistry.TriggerEvent then EventRegistry:TriggerEvent("Augur.Provide", spec) end
  if spec.accepted then -- Augur draws our rows; one renderer per line (ADR 0004 §3)
    local used = { addon = addonName or "Wuwei", key = "usedin", kind = "item", order = 75, rows = ns.UsedIn.AugurRows }
    EventRegistry:TriggerEvent("Augur.Provide", used) -- D-114: after the price block (50) and Augur's origin (70)
    Tooltip.registered = true
    return
  end
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip)
    Tooltip.registered = true
  end
end
