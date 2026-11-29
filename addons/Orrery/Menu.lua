-- Orrery · the menu (SPEC UX, D-004): Blizzard's MenuUtil context menu, one submenu per addon.
local addonName, ns = ...
local L = ns.L

local type, ipairs, format = type, ipairs, string.format

local M = {}
ns.Menu = M
local R = ns.Registry

local function Tip(desc, title, text)
  if not (desc and text) then return end
  desc:SetTooltip(function(tooltip)
    GameTooltip_SetTitle(tooltip, title)
    GameTooltip_AddNormalLine(tooltip, text, true)
  end)
end

-- The addon's TOC icon at the row's right edge, as Blizzard's compartment draws it (AddonCompartment.lua).
local function Icon(desc, icon)
  if not icon then return end
  desc:AddInitializer(function(button)
    local t = button:AttachTexture()
    t:SetPoint("RIGHT")
    t:SetSize(16, 16)
    if C_Texture.GetAtlasInfo(icon) then t:SetAtlas(icon) else t:SetTexture(icon) end
  end)
end

local function ChoiceLabel(o, cur)
  for _, v in ipairs(o.values) do
    if v[1] == cur then return o.label .. ": " .. v[2] end
  end
  return o.label
end

function M.Option(parent, addon, o)
  local d
  if o.type == "header" then
    d = parent:CreateTitle(o.label)
  elseif o.type == "toggle" then
    local function isOn()
      local ok, v = R.Call(addon, o.label, o.get)
      return ok and v == true
    end
    d = parent:CreateCheckbox(o.label, isOn, function()
      R.Call(addon, o.label, o.set, not isOn())
      return MenuResponse.Refresh
    end)
  elseif o.type == "choice" then
    local _, cur = R.Call(addon, o.label, o.get)
    d = parent:CreateButton(ChoiceLabel(o, cur))
    for _, v in ipairs(o.values) do
      d:CreateRadio(v[2], function()
        local ok, now = R.Call(addon, o.label, o.get)
        return ok and now == v[1]
      end, function()
        R.Call(addon, o.label, o.set, v[1])
        return MenuResponse.Refresh
      end)
    end
  elseif o.type == "action" then
    d = parent:CreateButton(o.label, function()
      R.Call(addon, o.label, o.run)
      return MenuResponse.CloseAll
    end)
  end
  Tip(d, o.label, o.tip)
  return d
end

function M.Addon(root, a)
  local text = a.version and format("%s  |cff999999%s|r", a.title, a.version) or a.title
  local sub = root:CreateButton(text)
  Icon(sub, a.icon)
  if not a.loaded then
    sub:SetEnabled(false)
    Tip(sub, a.title, L["Not loaded: enable it in the AddOns list, then /reload."])
    return sub
  end
  local spec = R.specs[a.name]
  if spec and #spec.options > 0 then
    for _, o in ipairs(spec.options) do M.Option(sub, a.name, o) end
  else
    sub:CreateTitle(L["No menu settings yet; use its slash command."])
  end
  local open = (spec and spec.open) or a.compartment
  if open then
    sub:CreateDivider()
    sub:CreateButton(L["Open"], function()
      R.Call(a.name, L["Open"], open, a.name, "LeftButton")
      return MenuResponse.CloseAll
    end)
  end
  return sub
end

function M.Generate(_, root)
  root:CreateTitle(L["Orrery"])
  local list = R.List(addonName)
  if #list == 0 then root:CreateTitle(L["No addons of ours are installed."]) end
  for _, a in ipairs(list) do M.Addon(root, a) end
  root:CreateDivider()
  for _, o in ipairs(ns.OwnOptions()) do M.Option(root, addonName, o) end
end

-- owner: the region the menu belongs to (closes with it); nil opens at the cursor.
function M.Open(owner)
  return MenuUtil.CreateContextMenu(owner, M.Generate)
end
