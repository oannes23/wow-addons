-- Optional Polestar adapter (SPEC D-013, reference/polestar.md): items a quest still needs are kept, never tagged for sale.
-- Polestar is another addon's Lua, not a Blizzard API: every call is feature-detected, pcalled and type-checked, and
-- anything but a plain `true` means "not known to be needed" (which is never "safe to sell").
local _, ns = ...

local type, pcall, pairs, rawget = type, pcall, pairs, rawget

local P = {}
ns.Polestar = P

P.MESSAGES = { "GUIDE_CHANGED", "STEP_CHANGED", "TABS_CHANGED" } -- docs/API.md: re-ask when the guide moves on

-- Polestar's documented API table when it is installed at a version this code was written for, else nil.
local function API()
  local p = rawget(_G, "Polestar")
  local api = type(p) == "table" and p.API
  if type(api) ~= "table" or api.version ~= 1 then return nil end
  return api
end

function P.Available() return API() ~= nil end

-- True only when Polestar answers exactly `true`. A secret value, an error, nil, a number: not needed.
function P.Needed(id)
  local api = API()
  if not api or type(api.IsItemNeeded) ~= "function" or type(id) ~= "number" then return false end
  if issecretvalue and issecretvalue(id) then return false end
  local ok, r = pcall(api.IsItemNeeded, id)
  return ok and r == true
end

-- Calls `fn` whenever Polestar says the guide moved (its quest answers may have changed). Once; pcalled.
local subscribed
function P.Subscribe(fn)
  local p = rawget(_G, "Polestar")
  if subscribed or not API() or type(p.On) ~= "function" then return end
  subscribed = true
  for _, m in pairs(P.MESSAGES) do pcall(p.On, m, fn) end
end
