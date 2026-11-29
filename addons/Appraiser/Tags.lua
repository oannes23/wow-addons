-- Bag-slot tags (SPEC scope 2, D-005, D-008): a verdict letter in the top-right corner of each filled slot, painted
-- after Blizzard's own ContainerFrameMixin:UpdateItems (post-hook on every container frame, combined or separate).
-- Item buttons are plain ItemButtons (not secure); the tag is our own child frame. Labels only: no click handling.
local _, ns = ...

local type, ipairs, pairs, pcall = type, ipairs, pairs, pcall
local Num = ns.Value.Num

local Tags = {}
ns.Tags = Tags

local overlays = setmetatable({}, { __mode = "k" }) -- item button -> overlay frame

-- Carry plan (D-012): items on the smuggle list wear `$$$` and a gold glow. ns.CARRY is Wuwei's carry list, exported
-- to both addons by `wowf-analysis export-carry`; older than CARRY_STALE it is ignored (its books are gone).
Tags.CARRY_STALE = 36 * 3600
Tags.CARRY_TEXT, Tags.CARRY_COLOR = "$$$", "ffffd100"
Tags.GLOW_ATLAS, Tags.GLOW_RGBA = "bags-glow-white", { 1, 0.82, 0.2, 0.55 }
local carryFor, carrySig, carrySet

-- Wuwei's hand edits (SPEC D-082): the global WuweiDB.carryEdits = { [id] = { ts, added?, removed?, ... } } is another
-- addon's saved variable, so it is untrusted: any shape may turn up. Only a numeric id and a table with a numeric ts
-- newer than the list's editsThrough count (older ones were merged into the export). Returns id -> entry, the count
-- and the newest ts.
local function LiveEdits(through)
  local db = rawget(_G, "WuweiDB")
  local t = type(db) == "table" and type(db.carryEdits) == "table" and db.carryEdits or nil
  local live, n, newest = {}, 0, nil
  if not t then return live, 0, nil end
  for id, e in pairs(t) do
    local ts = type(e) == "table" and e.ts
    id = Num(id)
    if id and Num(ts) and ts > through then
      live[id], n = e, n + 1
      if not newest or ts > newest then newest = ts end
    end
  end
  return live, n, newest
end

-- Returns { [itemID] = entry } for a fresh list, or nil plus `true` when a list is present but stale. The age counts
-- from the newer of the export and the newest hand edit; added items join the set and removed ones leave it.
function Tags.Carry()
  local c = ns.CARRY
  local base = type(c) == "table" and type(c.items) == "table"
  local through = base and Num(c.editsThrough) or 0
  local live, n, newest = LiveEdits(through or 0)
  if not base and n == 0 then return nil end
  local at, now = base and Num(c.generatedAt) or nil, GetServerTime and GetServerTime()
  if newest and (not at or newest > at) then at = newest end
  if not at or not now or now - at > Tags.CARRY_STALE then return nil, true end
  local sig = tostring(n) .. ":" .. tostring(newest) .. ":" .. tostring(through)
  if carryFor ~= c or carrySig ~= sig then
    carrySet = {}
    for _, e in ipairs(base and c.items or {}) do
      if type(e) == "table" and Num(e.id) then carrySet[Num(e.id)] = e end
    end
    for id, e in pairs(live) do
      if e.removed == true then
        carrySet[id] = nil
      elseif e.added == true and not carrySet[id] then
        carrySet[id] = { id = id, added = true }
      end
    end
    carryFor, carrySig = c, sig
  end
  return carrySet
end

local function Glow(o, btn, on)
  local glow = rawget(o, "glow") -- our own field on our own frame (rawget: never a frame method)
  if on and not glow then
    local t = o:CreateTexture(nil, "OVERLAY")
    t:SetAtlas(Tags.GLOW_ATLAS)
    t:SetAllPoints(btn)
    t:SetBlendMode("ADD")
    local c = Tags.GLOW_RGBA
    t:SetVertexColor(c[1], c[2], c[3])
    t:SetAlpha(c[4])
    o.glow, glow = t, t
  end
  if glow then glow:SetShown(on and true or false) end
end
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
  local carry = show and Tags.Carry()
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
    local text, color, glow
    if id and bag then
      local v = bag.verdicts[id]
      local boundSlot = bag.bound and bag.bound[b] and bag.bound[b][s]
      if v and v.bound and boundSlot then v = v.bound end -- a soulbound slot
      if carry and carry[id] and not boundSlot then
        text, color, glow = Tags.CARRY_TEXT, Tags.CARRY_COLOR, true -- D-012: on the plan, post it
      else
        text, color = ns.Inventory.Tag(v)
      end
    end
    local o = overlays[btn]
    if text then
      o = o or Overlay(btn)
      o.text:SetText("|c" .. color .. text .. "|r")
      Glow(o, btn, glow)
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
