-- Orrery · the options bus (repo ADR 0003, SPEC D-001/D-002): addons declare options through EventRegistry; Orrery
-- validates them, lists our addons from their TOCs, and calls every option through pcall.
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, tostring, format, sort = type, pairs, ipairs, pcall, tostring, string.format, table.sort

local R = { specs = {}, failed = {} }
ns.Registry = R
R.EVENT = "Orrery.Register"
R.AUTHOR = "oannes23"

local TYPES = { toggle = true, choice = true, action = true, header = true }

local function ValidOption(o)
  if type(o) ~= "table" or not TYPES[o.type] or type(o.label) ~= "string" or o.label == "" then return false end
  if o.tip ~= nil and type(o.tip) ~= "string" then return false end
  if o.type == "toggle" then return type(o.get) == "function" and type(o.set) == "function" end
  if o.type == "choice" then
    if type(o.get) ~= "function" or type(o.set) ~= "function" or type(o.values) ~= "table" or #o.values == 0 then
      return false
    end
    for _, v in ipairs(o.values) do
      if type(v) ~= "table" or v[1] == nil or type(v[2]) ~= "string" then return false end
    end
    return true
  end
  if o.type == "action" then return type(o.run) == "function" end
  return true -- header
end
R.ValidOption = ValidOption

-- Keeps the last registration per addon. Returns the number of options kept, or nil for a malformed spec.
function R.Register(spec)
  if type(spec) ~= "table" or type(spec.addon) ~= "string" or spec.addon == "" then return nil end
  local given = type(spec.options) == "table" and spec.options or {}
  local opts = {}
  for _, o in ipairs(given) do
    if ValidOption(o) then opts[#opts + 1] = o end
  end
  R.specs[spec.addon] = { addon = spec.addon, options = opts, dropped = #given - #opts,
    open = type(spec.open) == "function" and spec.open or nil }
  if #given > #opts then
    ns.Say(format(L["%s: %d malformed option(s) ignored."], spec.addon, #given - #opts))
  end
  return #opts
end

-- pcall wrapper: a broken option prints once (per addon and label) and never breaks the menu.
function R.Call(addon, label, f, ...)
  local ok, a = pcall(f, ...)
  if ok then return true, a end
  local key = tostring(addon) .. "\31" .. tostring(label)
  if not R.failed[key] then
    R.failed[key] = true
    ns.Say(format(L["%s · %s failed: %s"], tostring(addon), tostring(label), tostring(a)))
  end
  return false, nil
end

local function Meta(i, field)
  local ok, v = pcall(C_AddOns.GetAddOnMetadata, i, field)
  if ok and type(v) == "string" and v ~= "" then return v end
  return nil
end

-- Our addons (TOC Author) and any that registered, sorted by title. Orrery itself is left out (its options sit at
-- the bottom of the menu).
function R.List(self)
  local out, seen = {}, {}
  local okN, n = pcall(C_AddOns.GetNumAddOns)
  for i = 1, (okN and type(n) == "number") and n or 0 do
    local okI, name, title = pcall(C_AddOns.GetAddOnInfo, i)
    if okI and type(name) == "string" and name ~= self then
      local ours = Meta(i, "Author") == R.AUTHOR
      if ours or R.specs[name] then
        local okL, _, loaded = pcall(C_AddOns.IsAddOnLoaded, name)
        local fn = Meta(i, "AddonCompartmentFunc")
        local compartment = fn and _G[fn]
        out[#out + 1] = {
          name = name,
          title = (type(title) == "string" and title ~= "") and title or name,
          version = Meta(i, "Version"),
          icon = Meta(i, "IconTexture") or Meta(i, "IconAtlas"),
          loaded = okL and loaded == true,
          compartment = type(compartment) == "function" and compartment or nil,
        }
        seen[name] = true
      end
    end
  end
  for name in pairs(R.specs) do -- registered but not in the AddOns list (shouldn't happen; keep it visible)
    if not seen[name] and name ~= self then
      out[#out + 1] = { name = name, title = name, loaded = true }
    end
  end
  sort(out, function(a, b) return a.title:lower() < b.title:lower() end)
  return out
end

-- Listen before any addon that lists Orrery in OptionalDeps loads (they load after this file).
EventRegistry:RegisterCallback(R.EVENT, function(_, spec) R.Register(spec) end, R)
