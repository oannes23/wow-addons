-- OpenPing · world map pins (SPEC UX, D-004): one data provider on WorldMapFrame beside Blizzard's own
-- GroupMembersDataProvider. The pin template uses Blizzard's MapCanvasPinMixin and our setup runs after AcquirePin, so
-- the addon adds no global mixin. Peers project across zone and continent maps through world coordinates.
local addonName, ns = ...
local L = ns.L
local P = ns.Ping

local type, pairs, ipairs, format = type, pairs, ipairs, string.format

local M = {}
ns.Map = M

local TEMPLATE = "OpenPingPinTemplate"
local MASK = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
local DIM = 0.45

local continentOf = {} -- uiMapID -> continentID, or false when the map has none

local function Continent(mapID)
  local c = continentOf[mapID]
  if c == nil then
    local cid = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(0.5, 0.5))
    c = type(cid) == "number" and cid or false
    continentOf[mapID] = c
  end
  return c or nil
end

-- The peer's position on uiMapID (0..1), or nil when it isn't on that map.
function M.Project(p, mapID)
  if not (p.mapID and p.x and p.y and mapID) then return nil end
  if p.mapID == mapID then return p.x, p.y end
  if p.world == nil then
    local cid, wp = C_Map.GetWorldPosFromMapPos(p.mapID, CreateVector2D(p.x, p.y))
    p.world = (type(cid) == "number" and wp) and { cid, wp } or false
  end
  if not p.world or Continent(mapID) ~= p.world[1] then return nil end
  local _, pos = C_Map.GetMapPosFromWorldPos(p.world[1], p.world[2], mapID)
  if not pos then return nil end
  local x, y = pos:GetXY()
  if type(x) ~= "number" or type(y) ~= "number" or x < 0 or x > 1 or y < 0 or y > 1 then return nil end
  return x, y
end

local function ClassRGB(class)
  local c = class and C_ClassColor and C_ClassColor.GetClassColor and C_ClassColor.GetClassColor(class)
  if c and c.GetRGB then return c:GetRGB() end
  return 0.6, 0.8, 1
end

local function ZoneName(mapID)
  local info = mapID and C_Map.GetMapInfo(mapID)
  return type(info) == "table" and info.name or nil
end

-- Tooltip lines for a peer: { text, r, g, b }.
function M.TooltipLines(p, now)
  local r, g, b = ClassRGB(p.class)
  local lines = { { p.name or L["Unknown"], r, g, b } }
  local cls = p.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[p.class] or p.class
  if (p.level or 0) > 0 then
    lines[#lines + 1] = { cls and format(L["Level %d %s"], p.level, cls) or format(L["Level %d"], p.level), 1, 1, 1 }
  end
  local zone = ZoneName(p.mapID)
  if zone then lines[#lines + 1] = { zone, 1, 0.82, 0 } end
  lines[#lines + 1] = { format(L["seen %s ago via %s"], P.Age(now - p.t),
    p.route == "bnet" and L["Battle.net"] or L["channel"]), 0.7, 0.7, 0.7 }
  if p.inst then lines[#lines + 1] = { L["in an instance (last open-world spot)"], 1, 0.5, 0.25 } end
  return lines
end

local function OnEnter(pin)
  local p = pin.openPingPeer
  if not (p and GameTooltip) then return end
  GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
  for i, l in ipairs(M.TooltipLines(p, GetTime())) do
    if i == 1 then GameTooltip:SetText(l[1], l[2], l[3], l[4]) else GameTooltip:AddLine(l[1], l[2], l[3], l[4]) end
  end
  GameTooltip:Show()
end

local function OnLeave()
  if GameTooltip then GameTooltip:Hide() end
end

local function Build(pin)
  pin:SetSize(14, 14)
  pin:SetScalingLimits(1, 1.0, 1.25)
  pin:UseFrameLevelType("PIN_FRAME_LEVEL_GROUP_MEMBER")
  local mask = pin:CreateMaskTexture()
  mask:SetTexture(MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
  mask:SetAllPoints()
  local ring = pin:CreateTexture(nil, "BORDER")
  ring:SetAllPoints()
  ring:SetColorTexture(0, 0, 0, 1)
  ring:AddMaskTexture(mask)
  local dotMask = pin:CreateMaskTexture()
  dotMask:SetTexture(MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
  dotMask:SetPoint("TOPLEFT", 2, -2)
  dotMask:SetPoint("BOTTOMRIGHT", -2, 2)
  local dot = pin:CreateTexture(nil, "ARTWORK")
  dot:SetPoint("TOPLEFT", 2, -2)
  dot:SetPoint("BOTTOMRIGHT", -2, 2)
  dot:SetColorTexture(1, 1, 1, 1)
  dot:AddMaskTexture(dotMask)
  pin.openPingDot = dot
  pin:SetMouseClickEnabled(false)
  pin:SetMouseMotionEnabled(true)
  pin:SetScript("OnEnter", OnEnter)
  pin:SetScript("OnLeave", OnLeave)
end

function M.SetupPin(pin, p, x, y, now)
  if not pin.openPingDot then Build(pin) end
  pin.openPingPeer = p
  pin.openPingDot:SetVertexColor(ClassRGB(p.class))
  pin:SetAlpha((p.inst or P.State(p, now) == "stale") and DIM or 1)
  pin:SetPosition(x, y)
end

local provider

local function NewProvider()
  local dp = CreateFromMixins(MapCanvasDataProviderMixin)
  function dp:RemoveAllData()
    self:GetMap():RemoveAllPinsByTemplate(TEMPLATE)
  end
  function dp:RefreshAllData()
    self:RemoveAllData()
    if not (ns.db and ns.db.pins) then return end
    local map = self:GetMap()
    local mapID = map:GetMapID()
    if not mapID then return end
    local now = GetTime()
    for _, p in pairs(ns.peers) do
      if P.Drawable(p, now, ns.group) then
        local x, y = M.Project(p, mapID)
        if x then M.SetupPin(map:AcquirePin(TEMPLATE), p, x, y, now) end
      end
    end
  end
  return dp
end

function M.Attach()
  if provider or not (WorldMapFrame and WorldMapFrame.AddDataProvider and MapCanvasDataProviderMixin) then return end
  provider = NewProvider()
  WorldMapFrame:AddDataProvider(provider)
end

-- Redraw when the map is open; a closed map redraws itself on show.
function M.Refresh()
  if provider and WorldMapFrame and WorldMapFrame:IsShown() then provider:RefreshAllData() end
end
