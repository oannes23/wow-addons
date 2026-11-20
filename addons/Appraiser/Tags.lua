-- Bag-slot tags (SPEC scope 2, D-005, D-008): a verdict letter in the top-right corner of each filled slot, painted
-- after Blizzard's own ContainerFrameMixin:UpdateItems (post-hook on every container frame, combined or separate).
-- Item buttons are plain ItemButtons (not secure); the tag is our own child frame. Labels only: no click handling.
local _, ns = ...

local type, ipairs, pairs, pcall = type, ipairs, pairs, pcall
local Num = ns.Value.Num

local Tags = {}
ns.Tags = Tags

local overlays = setmetatable({}, { __mode = "k" }) -- item button -> overlay frame
local hooked = {}                                    -- container frame -> true

function Tags.Frames()
  local out = {}
  if ContainerFrameCombinedBags then out[#out + 1] = ContainerFrameCombinedBags end
  local c = ContainerFrameContainer and ContainerFrameContainer.ContainerFrames
  if type(c) == "table" then
    for _, f in ipairs(c) do out[#out + 1] = f end
  end
  return out
end

local function Overlay(btn)
  local o = overlays[btn]
  if o then return o end
  o = CreateFrame("Frame", nil, btn)
  o:SetAllPoints(btn)
  o:SetFrameLevel((btn:GetFrameLevel() or 1) + 2)
  o.text = o:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
  o.text:SetPoint("TOPRIGHT", o, "TOPRIGHT", -1, -2)
  o.text:SetJustifyH("RIGHT")
  overlays[btn] = o
  return o
end

local function SlotItem(bag, slot)
  if not (C_Container and C_Container.GetContainerItemInfo) then return nil end
  local ok, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
  return ok and type(info) == "table" and Num(info.itemID) or nil
end

-- Paint one container frame's buttons from the latest bag scan. While the scan is fresh (no BAG_UPDATE since), the
-- scan's slot map is the truth and no API is called; after one, each slot is checked against the client and a
-- mismatch rescans once (Blizzard paints before our coalesced scan). Only the scanned bags (Inventory.BAGS) are
-- compared: the keyring (bag -1, Camelot KeyRingMixin) and anything else has no scan to disagree with.
function Tags.Paint(frame)
  if not (ns.db and frame and frame.EnumerateValidItems) then return end
  local show = ns.db.tags
  local bag = ns.EnsureBag and ns.EnsureBag()
  local scanned = ns.Inventory.BAG_SET
  local rescanned = false
  for _, btn in frame:EnumerateValidItems() do
    local b, s = btn.GetBagID and Num(btn:GetBagID()), btn:GetID()
    local id
    if show and b and scanned[b] and bag then
      id = bag.slots[b] and bag.slots[b][s]
      if bag.stale then
        local live = SlotItem(b, s)
        if live ~= id and not rescanned and ns.EnsureBag then
          bag, rescanned = ns.EnsureBag(true), true
          id = bag.slots[b] and bag.slots[b][s]
        end
      end
    end
    local text, color
    if id and bag then
      local v = bag.verdicts[id]
      if v and v.bound and bag.bound and bag.bound[b] and bag.bound[b][s] then v = v.bound end -- a soulbound slot
      text, color = ns.Inventory.Tag(v)
    end
    local o = overlays[btn]
    if text then
      o = o or Overlay(btn)
      o.text:SetText("|c" .. color .. text .. "|r")
      o:Show()
    elseif o then
      o:Hide()
    end
  end
end

function Tags.RepaintAll()
  for f in pairs(hooked) do
    if f.IsShown and f:IsShown() then Tags.Paint(f) end
  end
end

function Tags.HideAll()
  for _, o in pairs(overlays) do o:Hide() end
end

function Tags.Init()
  for _, f in ipairs(Tags.Frames()) do
    if not hooked[f] and type(f.UpdateItems) == "function" then
      hooksecurefunc(f, "UpdateItems", Tags.Paint)
      hooked[f] = true
    end
  end
end
