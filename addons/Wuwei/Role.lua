-- Character roles (SPEC D-081): one or more bank alts do the trading; every other character gets the taste
-- (tooltips, steal scans, the snipe key, the camp log, post-box fees). WuweiDB.roles = { [UnitGUID("player")] = "bank" }.
-- Keyed by GUID, never by name, and neither is exported: the ledger carries only the book ("bank" | "main" | nil).
--   solo:  no bank alt on the account → everything, as before D-081
--   bank:  this character is a bank alt → everything
--   other: a bank alt exists and this isn't one → the taste
local _, ns = ...
local L = ns.L

local type, pairs, format = type, pairs, string.format

local Role = {}
ns.Role = Role

local myGUID -- cached once readable (UnitGUID can be secret under identity restrictions)

function Role.GUID()
  if myGUID then return myGUID end
  local ok, g = pcall(UnitGUID, "player")
  if not ok or g == nil then return nil end
  if issecretvalue and issecretvalue(g) then return nil end
  if type(g) ~= "string" or g == "" then return nil end
  myGUID = g
  return g
end

local function Roles()
  local db = ns.db
  if not db then return nil end
  if type(db.roles) ~= "table" then db.roles = {} end
  return db.roles
end

function Role.AnyBank()
  for _, r in pairs(Roles() or {}) do
    if r == "bank" then return true end
  end
  return false
end

function Role.Me()
  local roles, g = Roles(), Role.GUID()
  if g and roles and roles[g] == "bank" then return "bank" end
  if Role.AnyBank() then return "other" end
  return "solo"
end

-- Trading features: the key queue, the carry verdict and fill, the trading book.
function Role.Trading() return Role.Me() ~= "other" end

-- The ledger book for a buy or post made here: "bank", "main", or nil (solo: like every entry before D-081).
function Role.Book()
  local me = Role.Me()
  if me == "bank" then return "bank" end
  if me == "other" then return "main" end
  return nil
end

function Role.Set(role)
  local roles, g = Roles(), Role.GUID()
  if not (roles and g) then return false end
  roles[g] = (role == "bank") and "bank" or nil
  return true
end

local LABEL = { solo = "no bank alt set: this character does everything",
                bank = "bank alt: all trading runs here",
                other = "taste: tooltips, steal scans and the snipe key; trading runs on the bank alt" }

function Role.StatusLine()
  local n = 0
  for _, r in pairs(Roles() or {}) do if r == "bank" then n = n + 1 end end
  return format(L["role: %s (%d bank alt%s on this account)"], L[LABEL[Role.Me()]], n, n == 1 and "" or "s")
end

-- /wuwei role [bank|none]
function Role.Slash(arg)
  arg = (arg or ""):lower():match("^%s*(%S*)")
  if arg == "bank" or arg == "none" then
    if not Role.Set(arg) then return L["role: can't read this character's id right now; try again out of combat"] end
    if ns.Keys and ns.Keys.Rebuild then ns.Keys.Rebuild() end
    return Role.StatusLine()
  elseif arg == "" then
    return Role.StatusLine()
  end
  return L["usage: /wuwei role [bank|none]"]
end
