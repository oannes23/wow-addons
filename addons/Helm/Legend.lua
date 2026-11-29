-- Helm · the legend: the held layer's eight face and d-pad actions in two diamonds, the shoulders and triggers beside
-- them (L2/L1 left, R2/R1 right), and a glow on whatever is held down (SPEC D-008).
-- A plain frame (not protected): it may update and show or hide in combat.
local _, ns = ...
local L = ns.L

local pairs, ipairs, type, tonumber = pairs, ipairs, type, tonumber

local Legend = {}
ns.Legend = Legend
Legend.padActive = false

-- Layout in unscaled legend units; the whole frame then takes the "Legend size" scale (SPEC D-007).
local SIZE, GAP, PAD, GUTTER, TOP, BADGE = 40, 6, 12, 28, 26, 20
local GLYPH, LABEL_W = 30, 58 -- shoulder/trigger glyph and its label
local SIDE = GLYPH + 6 + LABEL_W
local STEP = SIZE + GAP
local DIAMOND_W = 2 * STEP + SIZE
local WIDTH = 2 * PAD + 2 * SIDE + 2 * DIAMOND_W + GUTTER
local HEIGHT = TOP + DIAMOND_W + PAD
local GLOW = "Interface\\Buttons\\ButtonHilight-Square" -- Blizzard's square button highlight (used ADD in its XML [SRC])
Legend.POLL = 0.05 -- seconds between pad-state reads while the legend is shown
Legend.STATE_POLL = 0.2 -- seconds between range/usable/count reads (no event covers range for own spells)
-- Icon tints (SPEC D-013): Blizzard's action-button colours, darker for "can't use it now".
Legend.TINT = { ok = { 1, 1, 1 }, dark = { 0.35, 0.35, 0.35 }, power = { 0.5, 0.5, 1 } }
-- Beside the diamonds, top to bottom: the trigger, then the shoulder (as they sit on the pad seen from above).
Legend.SIDES = { left = { "PADLTRIGGER", "PADLSHOULDER" }, right = { "PADRTRIGGER", "PADRSHOULDER" } }
Legend.SHORT = { TARGETNEARESTFRIEND = L["Friend"], TARGETNEARESTENEMY = L["Enemy"],
  TARGETPREVIOUSENEMY = L["Prev enemy"], TARGETPREVIOUSFRIEND = L["Prev friend"] }
local DIAMOND = { [1] = { 0, 1 }, [2] = { 1, 0 }, [3] = { 0, -1 }, [4] = { -1, 0 } } -- top, right, bottom, left
Legend.SCALES = { 1, 1.25, 1.5, 1.75, 2 }

-- Blizzard's own controller glyphs (Blizzard_SharedXML/SharedConstants.lua SetGamepadBindingStrings [SRC]):
-- letters for Xbox, shapes for PlayStation. Atlas = "Gamepad_" .. name .. "_32" / "_64".
Legend.GLYPHS = {
  xbox = { PAD1 = "Ltr_A", PAD2 = "Ltr_B", PAD3 = "Ltr_X", PAD4 = "Ltr_Y", PADLSHOULDER = "Ltr_LShoulder",
    PADRSHOULDER = "Ltr_RShoulder", PADLTRIGGER = "Ltr_LTrigger", PADRTRIGGER = "Ltr_RTrigger", PADLSTICK = "Gen_LStickIn",
    PADRSTICK = "Gen_RStickIn", PADBACK = "Ltr_View", PADFORWARD = "Ltr_Menu" },
  ps = { PAD1 = "Shp_Cross", PAD2 = "Shp_Circle", PAD3 = "Shp_Square", PAD4 = "Shp_Triangle", PADLSHOULDER = "Shp_LShoulder",
    PADRSHOULDER = "Shp_RShoulder", PADLTRIGGER = "Shp_LTrigger", PADRTRIGGER = "Shp_RTrigger", PADLSTICK = "Shp_LStickIn",
    PADRSTICK = "Shp_RStickIn", PADBACK = "Shp_TouchpadL", PADFORWARD = "Shp_Menu" },
}

Legend.NAMES = {
  xbox = { PAD1 = "A", PAD2 = "B", PAD3 = "X", PAD4 = "Y", PADLSHOULDER = "LB", PADRSHOULDER = "RB", PADLTRIGGER = "LT",
    PADRTRIGGER = "RT", PADLSTICK = "LS", PADRSTICK = "RS", PADBACK = "View", PADFORWARD = "Menu" },
  ps = { PAD1 = "Cross", PAD2 = "Circle", PAD3 = "Square", PAD4 = "Triangle", PADLSHOULDER = "L1", PADRSHOULDER = "R1",
    PADLTRIGGER = "L2", PADRTRIGGER = "R2", PADLSTICK = "L3", PADRSTICK = "R3", PADBACK = "Create", PADFORWARD = "Options" },
}

function Legend.Name(key)
  local names = Legend.NAMES[ns.db and ns.db.names or "xbox"] or Legend.NAMES.xbox
  return names[key] or key
end

-- "" / "SHIFT-" / ... -> "LT", "RT", "LT+RT", "LB" in the chosen names.
function Legend.LayerName(layer)
  local N = Legend.Name
  if layer == "SHIFT-" then return N("PADLTRIGGER") end
  if layer == "CTRL-" then return N("PADRTRIGGER") end
  if layer == "CTRL-SHIFT-" then return N("PADLTRIGGER") .. "+" .. N("PADRTRIGGER") end
  if layer == "ALT-" then return N("PADLSHOULDER") end
  return ""
end

-- What a layer is for, from its face/d-pad commands: one bar's name when all eight press the same bar.
function Legend.LayerPurpose(layer, eff)
  local bar, own, onBars = nil, false, false
  for _, k in ipairs(ns.Map.SLOTS) do
    local cmd = eff[layer .. k]
    if ns.Map.Own(cmd) then own = true end
    if ns.Map.Button(cmd) then onBars = true end
    local b = type(cmd) == "string" and cmd:match("^MULTIACTIONBAR(%d)BUTTON") or nil
    if bar ~= false then
      if not b or (bar and b ~= bar) then bar = false else bar = b end
    end
  end
  if bar then return ns.Map.BARLABEL[tonumber(bar)] .. " " .. L["bar"] end
  if own and not onBars then return L["custom"] end -- Helm's own actions only (D-012)
  if layer == "" then return L["Bar 1"] end
  if layer == "ALT-" then return L["targets"] end
  return L["mixed"]
end

-- The atlas for a key in the chosen style, or nil when this client doesn't have it.
function Legend.Atlas(key, size)
  local g = (Legend.GLYPHS[ns.db and ns.db.names or "xbox"] or Legend.GLYPHS.xbox)[key]
  if not g or not (C_Texture and C_Texture.GetAtlasInfo) then return nil end
  local atlas = "Gamepad_" .. g .. "_" .. (size or 64)
  return C_Texture.GetAtlasInfo(atlas) and atlas or nil
end

local function Build()
  local f = CreateFrame("Frame", nil, UIParent)
  f:SetSize(WIDTH, HEIGHT)
  f:SetFrameStrata("LOW")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) if not ns.db.locked then self:StartMoving() end end)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, _, x, y = self:GetPoint(1)
    local s = Legend.Scale()
    ns.db.pos = { point, (x or 0) * s, (y or 0) * s } -- UIParent units, so a size change doesn't move it
  end)
  f.bg = f:CreateTexture(nil, "BACKGROUND")
  f.bg:SetAllPoints()
  f.bg:SetColorTexture(0, 0, 0, 0.45)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOP", f, "TOP", 0, -7)
  f.slots, f.sides = {}, {}
  local function glow(parent)
    local g = parent:CreateTexture(nil, "OVERLAY", nil, 7)
    g:SetAllPoints()
    g:SetTexture(GLOW)
    g:SetBlendMode("ADD")
    g:Hide()
    return g
  end
  local function diamond(keys, cx)
    for i, key in ipairs(keys) do
      local d = DIAMOND[i]
      local s = CreateFrame("Frame", nil, f)
      s:SetSize(SIZE, SIZE)
      s:SetPoint("CENTER", f, "TOP", cx + d[1] * STEP, -(TOP + DIAMOND_W / 2) + d[2] * STEP)
      s.bg = s:CreateTexture(nil, "BACKGROUND")
      s.bg:SetAllPoints()
      s.bg:SetColorTexture(1, 1, 1, 0.08)
      s.icon = s:CreateTexture(nil, "ARTWORK")
      s.icon:SetAllPoints()
      s.cd = CreateFrame("Cooldown", nil, s, "CooldownFrameTemplate") -- the swipe (SPEC D-014)
      s.cd:SetAllPoints()
      -- Everything drawn over the icon sits on a frame above the swipe, so the swipe never covers it.
      local over = CreateFrame("Frame", nil, s)
      over:SetAllPoints()
      over:SetFrameLevel(s.cd:GetFrameLevel() + 2)
      s.over = over
      s.count = over:CreateFontString(nil, "OVERLAY", "NumberFontNormal") -- charges, stack or reagent uses
      s.count:SetPoint("TOPRIGHT", s, "TOPRIGHT", -2, -2) -- top: the glyph badge sits on the bottom-right corner
      s.text = over:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall") -- only for actions without an icon
      s.text:SetPoint("CENTER")
      s.text:SetWidth(SIZE + 4)
      s.badge = over:CreateTexture(nil, "OVERLAY") -- the button's glyph, half outside the corner
      s.badge:SetSize(BADGE, BADGE)
      s.badge:SetPoint("CENTER", s, "BOTTOMRIGHT", -2, 2)
      s.key = over:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall") -- fallback when there is no glyph
      s.key:SetPoint("TOPRIGHT", s, "BOTTOMRIGHT", 2, -1)
      s.glow = glow(over)
      f.slots[key] = s
    end
  end
  local cx = DIAMOND_W / 2 + GUTTER / 2
  diamond(ns.Map.DPAD, -cx)
  diamond(ns.Map.FACE, cx)
  -- Shoulders and triggers: glyph next to the diamond, label on the outer side.
  local gx = cx + DIAMOND_W / 2 + 6 + GLYPH / 2
  for side, keys in pairs(Legend.SIDES) do
    local sign = side == "left" and -1 or 1
    for i, key in ipairs(keys) do
      local b = CreateFrame("Frame", nil, f)
      b:SetSize(GLYPH, GLYPH)
      b:SetPoint("CENTER", f, "TOP", sign * gx, -(TOP + DIAMOND_W / 2) + (i == 1 and 1 or -1) * (GLYPH / 2 + 4))
      b.icon = b:CreateTexture(nil, "ARTWORK")
      b.icon:SetAllPoints()
      b.name = b:CreateFontString(nil, "OVERLAY", "GameFontNormal") -- fallback when there is no glyph
      b.name:SetPoint("CENTER")
      b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
      b.label:SetWidth(LABEL_W)
      if sign < 0 then
        b.label:SetPoint("RIGHT", b, "LEFT", -4, 0)
        b.label:SetJustifyH("RIGHT")
      else
        b.label:SetPoint("LEFT", b, "RIGHT", 4, 0)
        b.label:SetJustifyH("LEFT")
      end
      b.glow = glow(b)
      f.sides[key] = b
    end
  end
  f:SetScript("OnUpdate", function(self, elapsed)
    self.since = (self.since or 0) + (elapsed or 0)
    self.stateSince = (self.stateSince or 0) + (elapsed or 0)
    if self.since < Legend.POLL then return end
    self.since = 0
    Legend.Light()
    if self.stateSince >= Legend.STATE_POLL then
      self.stateSince = 0
      Legend.States()
    end
  end)
  return f
end

function Legend.Scale()
  local v = ns.db and tonumber(ns.db.scale) or 1
  return (v >= 0.5 and v <= 3) and v or 1
end

local function Place(f)
  f:ClearAllPoints()
  local p, s = ns.db.pos, Legend.Scale()
  f:SetScale(s)
  if type(p) == "table" and type(p[1]) == "string" then
    f:SetPoint(p[1], UIParent, p[1], (p[2] or 0) / s, (p[3] or 0) / s)
  else
    f:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 150 / s)
  end
end

function Legend.ShouldShow()
  local mode = ns.db and ns.db.legend or "auto"
  if not ns.Active() then return false end
  if ns.Edit and ns.Edit.on then return true end -- edit mode shows it whatever the setting (D-010)
  if mode == "never" then return false end
  return mode == "always" or Legend.padActive
end

-- Visibility, position, mouse: call after a setting or state change.
function Legend.Update()
  if not ns.db then return end
  local show = Legend.ShouldShow()
  if not show and not Legend.frame then return end
  local f = Legend.frame or Build()
  if not Legend.frame then
    Legend.frame = f
    Place(f)
  end
  f:EnableMouse(not ns.db.locked)
  local editing = ns.Edit and ns.Edit.on
  if ns.db.locked and not editing then f.bg:Hide() else f.bg:Show() end -- backdrop: drag area or edit mode (D-009, D-010)
  if show then
    f:Show()
    Legend.Refresh()
  else
    f:Hide()
  end
end

function Legend.Reposition()
  if Legend.frame then Place(Legend.frame) end
end

-- Icons and text for the held layer.
function Legend.Refresh()
  local f = Legend.frame
  if not (f and f:IsShown()) then return end
  local M = ns.Map
  local editing = ns.Edit and ns.Edit.on
  local layer, eff = editing and ns.Edit.layer or M.Layer(), M.Effective() -- edit mode: the tab's layer, not the held one
  for key, s in pairs(f.slots) do
    s.cmd = eff[layer .. key]
    local d = M.Describe(s.cmd)
    if d.icon then
      s.icon:SetTexture(d.icon)
      s.icon:Show()
    else
      s.icon:Hide()
    end
    s.text:SetText(d.text or "")
    s:SetAlpha(d.dim and 0.4 or 1)
    local face = not key:find("^PADD") -- the d-pad diamond's shape already says which direction
    local atlas = face and Legend.Atlas(key, 32)
    if atlas then
      s.badge:SetAtlas(atlas)
      s.badge:Show()
      s.key:SetText("")
    else
      s.badge:Hide()
      s.key:SetText(face and Legend.Name(key) or "")
    end
  end
  local name = Legend.LayerName(layer)
  f.title:SetText((editing and L["Editing · "] or "") .. (name ~= "" and (name .. " · ") or "") .. Legend.LayerPurpose(layer, eff))
  for key, b in pairs(f.sides) do
    local atlas = Legend.Atlas(key, 64)
    if atlas then
      b.icon:SetAtlas(atlas)
      b.icon:Show()
      b.name:SetText("")
    else
      b.icon:Hide()
      b.name:SetText(Legend.Name(key))
    end
    b.label:SetText(Legend.SideLabel(eff[layer .. key] or eff[key])) -- held L1 is the targets layer: keep its tap label
  end
  Legend.Light()
  Legend.States()
end

-- Darken what can't be used now, and show counts, on the shown layer's slots (SPEC D-013). The count goes straight
-- to SetText (a secret sink): never compared or tested.
function Legend.States()
  local f = Legend.frame
  if not (f and f:IsShown()) then return end
  for _, s in pairs(f.slots) do
    local state, count = "ok", nil
    if s.cmd then state, count = ns.Map.State(s.cmd) end
    local c = Legend.TINT[state] or Legend.TINT.ok
    s.icon:SetVertexColor(c[1], c[2], c[3])
    s.icon:SetDesaturated(state == "dark")
    s.count:SetText(count)
    ns.Map.Cooldown(s.cmd, s.cd) -- clears for nothing, commands, empty slots and macros
  end
end

-- "Friend" / "Enemy" for the targeting taps; other commands by their usual label; nothing for the layer triggers.
function Legend.SideLabel(cmd)
  if type(cmd) ~= "string" then return "" end
  return Legend.SHORT[cmd] or ns.Map.Label(cmd)
end

-- Pad buttons held right now, as binding names ("PAD1", "PADLSHOULDER"), or nil without a pad. Read-only polling:
-- the client sends no button events to addons, and a frame taking pad input could swallow presses.
-- state.buttons is 1-based; C_GamePad.ButtonIndexToBinding is 0-based (as InputAxisBinding.lua does for sticks [SRC]).
function Legend.Held()
  local G = C_GamePad
  if not (G and G.GetDeviceMappedState and G.ButtonIndexToBinding) then return nil end
  local state = G.GetDeviceMappedState()
  if type(state) ~= "table" or type(state.buttons) ~= "table" then return nil end
  local held = {}
  for i = 1, tonumber(state.buttonCount) or #state.buttons do
    if state.buttons[i] then
      local binding = G.ButtonIndexToBinding(i - 1)
      if binding then held[binding] = true end
    end
  end
  return held
end

-- Light the slots and side glyphs whose buttons are held.
function Legend.Light()
  local f = Legend.frame
  if not (f and f:IsShown()) then return end
  local held = Legend.Held() or {}
  for key, s in pairs(f.slots) do
    if held[key] then s.glow:Show() else s.glow:Hide() end
  end
  for key, b in pairs(f.sides) do
    if held[key] then b.glow:Show() else b.glow:Hide() end
  end
end
