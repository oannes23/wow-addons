-- Optional Polestar adapter (SPEC D-113, reference/polestar.md): an item a quest still needs is never proposed for sale,
-- posting, hand-off or vendoring; where Wuwei would show an exit for it, it says a quest needs it instead.
-- Polestar is another addon's Lua, not a Blizzard API: feature-detected, pcalled, and only an exact `true` counts.
-- Anything else (absent, other API version, error, nil, secret) means "not known to be needed", never "safe to sell".
-- Every query is live (no cache), so the answer is as fresh as Polestar's own; the callers re-ask when they rebuild.
local _, ns = ...
local L = ns.L

local type, pcall, rawget = type, pcall, rawget

local Polestar = {}
ns.Polestar = Polestar

Polestar.GREY, Polestar.YELLOW = "ffa0a0a0", "ffffd200"

-- Polestar's documented API table when it is installed at a version this code was written for, else nil.
local function API()
  local p = rawget(_G, "Polestar")
  local api = type(p) == "table" and p.API
  if type(api) ~= "table" or api.version ~= 1 then return nil end
  return api
end

function Polestar.Available() return API() ~= nil end

function Polestar.Needed(id)
  local api = API()
  if not api or type(api.IsItemNeeded) ~= "function" or type(id) ~= "number" then return false end
  if issecretvalue and issecretvalue(id) then return false end
  local ok, r = pcall(api.IsItemNeeded, id)
  return ok and r == true
end

function Polestar.Label() return L["needed by a quest (Polestar)"] end

-- Tooltip block row replacing the best-exit row: { left, right }.
function Polestar.Row()
  return { "|c" .. Polestar.YELLOW .. L["Quest"] .. "|r", "|c" .. Polestar.GREY .. L["needed by a quest (Polestar): keep it"] .. "|r" }
end

-- The plan tooltip line: a needed item shows the label in place of a sell, post or carry suggestion.
function Polestar.Line(id, line)
  if line and Polestar.Needed(id) then
    return "Wuwei: |c" .. Polestar.YELLOW .. L["needed by a quest (Polestar)"] .. "|r"
  end
  return line
end
