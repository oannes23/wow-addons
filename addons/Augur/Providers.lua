-- Augur · the provider contract (repo ADR 0004): addons declare rows per tooltip kind; Augur draws them by depth.
local _, ns = ...
local L = ns.L

local type, ipairs, pcall, tonumber, tostring, sort, remove, format = type, ipairs, pcall, tonumber, tostring, table.sort, table.remove, string.format

local P = { list = {}, hooked = {}, warned = {} }
ns.Providers = P
P.EVENT = "Augur.Provide"
P.BUDGET = 2 -- glance rows per provider; extra depth-0 rows move to depth 1 (ADR 0004 §1)
-- Our kind names -> Enum.TooltipDataType names (TooltipInfoSharedDocumentation.lua [SRC]).
P.KINDS = { item = "Item", unit = "Unit", spell = "Spell", object = "Object", currency = "Currency", mount = "Mount",
  quest = "Quest", aura = "UnitAura" }

local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) end

-- Depth for a tooltip right now (SPEC D-004): GameTooltip follows the modifiers; a clicked link always shows depth 1.
function P.Depth(tooltip)
  local alt = IsAltKeyDown()
  if tooltip == ItemRefTooltip then return alt and 2 or 1 end
  if tooltip ~= GameTooltip then return 0 end
  if alt then return 2 end
  return IsShiftKeyDown() and 1 or 0
end

-- What a provider sees. Secret ids and guids become nil (ADR 0004 §4).
function P.Context(kind, tooltip, data)
  local id = type(data) == "table" and data.id or nil
  if id ~= nil and (Secret(id) or (type(id) ~= "number" and type(id) ~= "string")) then id = nil end
  local guid = type(data) == "table" and data.guid or nil
  if guid ~= nil and (Secret(guid) or type(guid) ~= "string") then guid = nil end
  return { kind = kind, id = id, guid = guid, data = data, tooltip = tooltip, depth = P.Depth(tooltip), shopping = false }
end

-- Rows to draw for a kind at ctx.depth, and how many depth-1 rows stayed hidden.
function P.Collect(kind, ctx)
  local out, hidden = {}, 0
  for _, s in ipairs(P.list) do
    if s.kind == kind then
      local ok, rows = pcall(s.rows, ctx)
      if not ok then
        local key = s.addon .. "·" .. kind
        if not P.warned[key] then
          P.warned[key] = true
          ns.Say(format(L["%s tooltip rows failed: %s"], s.addon, tostring(rows)))
        end
      elseif type(rows) == "table" then
        local glance = 0
        for _, r in ipairs(rows) do
          if type(r) == "table" and type(r[1]) == "string" then
            local d = tonumber(r.depth) or 0
            if d <= 0 then
              d, glance = 0, glance + 1
              if glance > P.BUDGET then d = 1 end
            end
            if d <= ctx.depth then out[#out + 1] = r elseif d == 1 then hidden = hidden + 1 end
          end
        end
      end
    end
  end
  return out, hidden
end

local function Color(c, dr, dg, db)
  if type(c) == "table" then return c[1] or dr, c[2] or dg, c[3] or db end
  return dr, dg, db
end

function P.Draw(tooltip, rows, hidden)
  for _, r in ipairs(rows) do
    if type(r[2]) == "string" and tooltip.AddDoubleLine then
      local cr, cg, cb = Color(r.color, 1, 1, 1)
      tooltip:AddDoubleLine(r[1], r[2], cr, cg, cb, 0.85, 0.85, 0.85)
    elseif r.color then
      tooltip:AddLine(r[1], Color(r.color, 1, 1, 1))
    else
      tooltip:AddLine(r[1])
    end
  end
  if hidden > 0 and tooltip == GameTooltip and ns.db and ns.db.hint then
    tooltip:AddLine(L["Shift: more"], 0.5, 0.5, 0.5)
  end
end

local function PostCall(kind)
  return function(tooltip, data)
    if type(tooltip) ~= "table" or not tooltip.AddLine or tooltip.isShopping then return end
    local rows, hidden = P.Collect(kind, P.Context(kind, tooltip, data))
    P.Draw(tooltip, rows, hidden)
  end
end

-- One post-call per kind, added the first time a provider of that kind arrives.
function P.Hook(kind)
  if P.hooked[kind] then return end
  local TDP, E = TooltipDataProcessor, Enum and Enum.TooltipDataType
  local e = E and E[P.KINDS[kind]]
  if not (TDP and TDP.AddTooltipPostCall and e ~= nil) then return end
  TDP.AddTooltipPostCall(e, PostCall(kind))
  P.hooked[kind] = true
end

-- Register (or replace: same addon + kind + key) a provider. Sets spec.accepted so the sender skips its own hook.
function P.Provide(spec)
  if type(spec) ~= "table" or type(spec.rows) ~= "function" or not P.KINDS[spec.kind] then return end
  local addon = type(spec.addon) == "string" and spec.addon or "?"
  local key = addon .. "·" .. spec.kind .. "·" .. tostring(spec.key or "")
  for i, s in ipairs(P.list) do
    if s.key == key then remove(P.list, i) break end
  end
  P.list[#P.list + 1] = { key = key, addon = addon, kind = spec.kind, order = tonumber(spec.order) or 50, rows = spec.rows }
  sort(P.list, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    return a.key < b.key
  end)
  P.Hook(spec.kind)
  spec.accepted = true
end

-- Providers, for /augur status.
function P.Summary()
  local seen, out = {}, {}
  for _, s in ipairs(P.list) do
    local label = s.addon .. " (" .. s.kind .. ")"
    if s.addon ~= "Augur" and not seen[label] then seen[label] = true out[#out + 1] = label end
  end
  return out
end

EventRegistry:RegisterCallback(P.EVENT, function(_, spec) P.Provide(spec) end, P)
