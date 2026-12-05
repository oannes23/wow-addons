-- Drift · windows and bags (SPEC D-001 to D-004): re-apply saved positions after Blizzard places them; drag strips.
local _, ns = ...
local L = ns.L

local pairs, ipairs, type, pcall, next, rawget = pairs, ipairs, type, pcall, next, rawget

local F = { targets = {}, strips = {}, pending = {} }
ns.Frames = F
F.BAGS = "bags"

F.EXCLUDE = { CinematicFrame = true, BarberShopFrame = true, PlayerChoiceFrame = true, EditModeManagerFrame = true,
  SubscriptionInterstitialFrame = true, PerksProgramFrame = true, GameMenuFrame = true, PVPMatchScoreboard = true,
  PVPMatchResults = true }

-- The shown bag frames, read only (P-029). Blizzard's ContainerFrameSettingsManager:GetBagsShown() and
-- ContainerFrameUtil_EnumerateContainerFrames() fill caches lazily (ContainerFrame.lua:2615, 2367 [SRC]): called from
-- addon code while a cache is empty, they would create it tainted, and Blizzard's secure bag and AH code reads it next
-- (ADDON_ACTION_BLOCKED on posting or using items). So read the cache only if it already exists (rawget), and
-- otherwise look at the frames themselves: the combined bag, then ContainerFrameContainer.ContainerFrames in order.
function F.ShownBags()
  local m = _G.ContainerFrameSettingsManager
  local cached = type(m) == "table" and rawget(m, "bagsShown")
  if type(cached) == "table" then return cached end
  local out = {}
  local combined = _G.ContainerFrameCombinedBags
  if type(combined) == "table" and combined.IsShown and combined:IsShown() then out[1] = combined end
  local c = _G.ContainerFrameContainer
  local list = type(c) == "table" and rawget(c, "ContainerFrames")
  if type(list) == "table" then
    for i = 1, 32 do
      local f = list[i]
      if f == nil then break end
      if f ~= combined and type(f) == "table" and f.IsShown and f:IsShown() then out[#out + 1] = f end
    end
  end
  return out
end

-- The frame behind a target name: a named window, or the bag column's anchor (the first shown bag).
function F.Frame(name)
  if name == F.BAGS then return F.ShownBags()[1] end
  local f = _G[name]
  return type(f) == "table" and type(f.SetPoint) == "function" and f or nil
end

local function Saved(name)
  if name == F.BAGS then return ns.db.bags end
  return ns.db.pos[name]
end

local function Blocked(f)
  return InCombatLockdown() and f:IsProtected()
end

-- Put one target at its saved place (screen pixels -> the frame's own units). False if queued for combat's end.
function F.Apply(name)
  local p, f = Saved(name), F.Frame(name)
  if not (p and f) then return true end
  if Blocked(f) then
    F.pending[name] = true
    return false
  end
  local s = f:GetEffectiveScale()
  f:ClearAllPoints()
  if name == F.BAGS then
    f:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMLEFT", p[1] / s, p[2] / s)
  else
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p[1] / s, p[2] / s)
  end
  F.pending[name] = nil
  return true
end

function F.ApplyShown()
  for name in pairs(F.targets) do
    local f = F.Frame(name)
    if f and f:IsShown() then F.Apply(name) end
  end
  if ns.db.bags then F.Apply(F.BAGS) end
end

-- Where a target is now, in screen pixels (the corner that Apply uses).
function F.Read(name)
  local f = F.Frame(name)
  if not f then return nil end
  local s = f:GetEffectiveScale()
  if name == F.BAGS then
    local r, b = f:GetRight(), f:GetBottom()
    return r and b and { r * s, b * s } or nil
  end
  local l, t = f:GetLeft(), f:GetTop()
  return l and t and { l * s, t * s } or nil
end

----------------------------------------------------------------------------------------------------
-- Drag strips (D-002)
----------------------------------------------------------------------------------------------------
local function StripUpdate(strip)
  local name = strip.target
  local f = F.Frame(name)
  if not f then return end
  local cx, cy = GetCursorPosition()
  local p = strip.start
  local pos = { p.x + (cx - p.cx), p.y + (cy - p.cy) }
  if name == F.BAGS then ns.db.bags = pos else ns.db.pos[name] = pos end
  F.Apply(name)
end

local function Strip(name)
  local s = F.strips[name]
  if s then return s end
  s = CreateFrame("Button", nil, UIParent)
  s.target = name
  s:SetHeight(18)
  s:SetFrameStrata("DIALOG")
  s:RegisterForClicks("RightButtonUp")
  s:RegisterForDrag("LeftButton")
  s.bg = s:CreateTexture(nil, "BACKGROUND")
  s.bg:SetAllPoints()
  s.bg:SetColorTexture(0.1, 0.6, 0.6, 0.55)
  s.text = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  s.text:SetPoint("CENTER")
  s.text:SetText(L["Drag: move · Right-click: reset"])
  s:SetScript("OnDragStart", function(self)
    local f = F.Frame(name)
    if not f then return end
    if Blocked(f) then return ns.Say(L["That window can't be moved in combat."]) end
    local cur = Saved(name) or F.Read(name)
    if not cur then return end
    local cx, cy = GetCursorPosition()
    self.start = { x = cur[1], y = cur[2], cx = cx, cy = cy }
    self:SetScript("OnUpdate", StripUpdate)
  end)
  s:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  s:SetScript("OnClick", function() ns.Command("reset", name) end)
  F.strips[name] = s
  return s
end

-- Show a strip on every shown target while unlocked; hide the rest.
function F.UpdateStrips()
  for name, s in pairs(F.strips) do s:Hide() end
  if ns.db.locked then return end
  local function show(name)
    local f = F.Frame(name)
    if not (f and f:IsShown()) then return end
    local s = Strip(name)
    s:ClearAllPoints()
    if name == F.BAGS then
      s:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 0, -2)
      s:SetPoint("TOPRIGHT", f, "BOTTOMRIGHT", 0, -2)
    else
      s:SetPoint("BOTTOMLEFT", f, "TOPLEFT", 0, 2)
      s:SetPoint("BOTTOMRIGHT", f, "TOPRIGHT", 0, 2)
    end
    s:Show()
  end
  for name in pairs(F.targets) do show(name) end
  show(F.BAGS)
end

----------------------------------------------------------------------------------------------------
-- Targets and hooks (D-001)
----------------------------------------------------------------------------------------------------
local function OnTargetShown() F.ApplyShown() F.UpdateStrips() end
local function OnTargetHidden() F.UpdateStrips() end

-- Adopt every panel the panel manager knows (read only). Called at load and after each addon loads (LoD panels).
function F.Scan()
  local wins = _G.UIPanelWindows
  if type(wins) ~= "table" then return end
  for name in pairs(wins) do
    if not F.targets[name] and not F.EXCLUDE[name] then
      local f = F.Frame(name)
      if f and type(f.HookScript) == "function" then
        F.targets[name] = true
        f:HookScript("OnShow", OnTargetShown)
        f:HookScript("OnHide", OnTargetHidden)
      end
    end
  end
end

function F.Init()
  F.Scan()
  -- Every layout pass ends in the global UpdateUIPanelPositions (the delegate securecalls it after showing the
  -- frame, UIParentPanelManager.lua SetUIPanel [SRC]); Show/HideUIPanel are belt and braces.
  if type(_G.UpdateUIPanelPositions) == "function" then hooksecurefunc("UpdateUIPanelPositions", OnTargetShown) end
  hooksecurefunc("ShowUIPanel", OnTargetShown)
  hooksecurefunc("HideUIPanel", OnTargetShown)
  if type(_G.UpdateContainerFrameAnchors) == "function" then
    hooksecurefunc("UpdateContainerFrameAnchors", function()
      if ns.db.bags then F.Apply(F.BAGS) end
      F.UpdateStrips()
    end)
  end
end

function F.Regen()
  if not next(F.pending) then return end
  for name in pairs(F.pending) do F.Apply(name) end
end
