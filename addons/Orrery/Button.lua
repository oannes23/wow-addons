-- Orrery · the minimap-rim button (SPEC UX). Plain, unprotected button: safe to show, hide and move in combat.
local _, ns = ...
local L = ns.L

local cos, sin, rad, deg, atan2 = math.cos, math.sin, math.rad, math.deg, math.atan2

local B = {}
ns.Button = B
B.DEFAULT_ANGLE = 200

-- Offset from the minimap centre for an angle in degrees: on the rim of the round Camelot minimap (SPEC).
function B.Offset(angle)
  local r = (Minimap:GetWidth() or 140) / 2 + 10
  local a = rad(angle)
  return cos(a) * r, sin(a) * r
end

-- The angle (degrees, 0..360) from the minimap centre to the cursor.
function B.CursorAngle()
  local mx, my = Minimap:GetCenter()
  local scale = Minimap:GetEffectiveScale()
  local px, py = GetCursorPosition()
  local a = deg(atan2(py / scale - my, px / scale - mx))
  return a < 0 and a + 360 or a
end

function B.Place()
  local f = B.frame
  if not f then return end
  f:ClearAllPoints()
  local x, y = B.Offset(ns.db.angle or B.DEFAULT_ANGLE)
  f:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

local function OnUpdate()
  ns.db.angle = B.CursorAngle()
  B.Place()
end

local function Build()
  local f = CreateFrame("Button", nil, Minimap)
  f:SetSize(31, 31)
  f:SetFrameStrata("MEDIUM")
  f:SetFrameLevel(8)
  f:RegisterForClicks("AnyUp")
  f:RegisterForDrag("LeftButton")
  f:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local icon = f:CreateTexture(nil, "ARTWORK")
  icon:SetSize(20, 20)
  icon:SetPoint("CENTER", f, "CENTER", 0, 1)
  icon:SetTexture("Interface\\Icons\\INV_Misc_Spyglass_03")
  local mask = f:CreateMaskTexture()
  mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
  mask:SetAllPoints(icon)
  icon:AddMaskTexture(mask)
  local border = f:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  f.icon = icon

  f:SetScript("OnClick", function(self) ns.Menu.Open(self) end)
  f:SetScript("OnDragStart", function(self)
    if ns.db.locked then return end
    self:SetScript("OnUpdate", OnUpdate)
  end)
  f:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  f:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip_SetTitle(GameTooltip, L["Orrery"])
    GameTooltip_AddNormalLine(GameTooltip, L["Click: our addons and their settings."])
    if not ns.db.locked then GameTooltip_AddNormalLine(GameTooltip, L["Drag: move along the minimap rim."]) end
    GameTooltip:Show()
  end)
  f:SetScript("OnLeave", function() GameTooltip:Hide() end)
  return f
end

-- Create on first need, place, and show or hide from the setting.
function B.Update()
  if not ns.db then return end
  if ns.db.hidden and not B.frame then return end
  B.frame = B.frame or Build()
  B.Place()
  if ns.db.hidden then B.frame:Hide() else B.frame:Show() end
end
