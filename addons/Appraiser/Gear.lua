-- Upgrade mark (SPEC D-004): usable and a higher item level than what you wear in that slot. Gear.Delta is pure (the
-- caller passes what is worn); Gear.Worn, Gear.FromID and Gear.FromBag read the client.
local _, ns = ...

local type, ipairs, max = type, ipairs, math.max
local Num, Str, Bool = ns.Value.Num, ns.Value.Str, ns.Value.Bool

local Gear = {}
ns.Gear = Gear

-- INVTYPE -> inventory slots (Blizzard_FrameXMLBase/Constants.lua INVSLOT_*; ranged 18 exists on Forever). Shirts,
-- tabards, bags and ammo are never compared.
Gear.SLOTS = {
  INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 },
  INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 },
  INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 },
  INVTYPE_WEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 }, INVTYPE_2HWEAPON = { 16, 17 },
  INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 },
  INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 }, INVTYPE_RELIC = { 18 },
}
-- Slots where the armor type matters (cloth 1 < leather 2 < mail 3 < plate 4, Enum.ItemArmorSubclass).
Gear.BODY = { [1] = true, [3] = true, [5] = true, [6] = true, [7] = true, [8] = true, [9] = true, [10] = true }
local ARMOR, TWO_HAND, ONE_HAND = 4, "INVTYPE_2HWEAPON", "INVTYPE_WEAPON"
-- What an off hand can hold that a one-hand weapon competes with (a dual-wielder's weaker hand).
local OFF_WEAPON = { INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true }

-- cand = { equipLoc, ilvl, classID, subclassID, usable }; worn(slot) -> { ilvl, classID, subclassID, equipLoc } or nil.
-- Returns delta (> 0) and empty (true when a slot it would fill is empty), or nil when it isn't an upgrade.
function Gear.Delta(cand, worn)
  if type(cand) ~= "table" or cand.usable ~= true or type(cand.ilvl) ~= "number" then return nil end
  local slots = Gear.SLOTS[cand.equipLoc]
  if not slots then return nil end
  local mh = worn(16)
  if cand.equipLoc == TWO_HAND then
    local oh, best = worn(17), nil
    for _, w in ipairs({ mh or false, oh or false }) do
      if w then
        if type(w.ilvl) ~= "number" then return nil end -- a hand is occupied by something we can't size up
        best = max(best or 0, w.ilvl)
      end
    end
    if not best then return cand.ilvl, true end
    local d = cand.ilvl - best
    if d > 0 then return d end
    return nil
  end
  if mh and mh.equipLoc == TWO_HAND and slots[1] == 16 then return nil end -- a one-hander vs your two-hander: not comparable
  if slots[1] == 17 and mh and mh.equipLoc == TWO_HAND then return nil end -- an off-hand can't be used with a two-hander
  if cand.equipLoc == ONE_HAND then -- main hand, or the weaker hand when you dual-wield
    local oh = worn(17)
    if oh and OFF_WEAPON[oh.equipLoc] then slots = { 16, 17 } end
  end
  local low, lowSlot
  for _, s in ipairs(slots) do
    local w = worn(s)
    if not w then return cand.ilvl, true end
    if type(w.ilvl) == "number" and (not low or w.ilvl < low.ilvl) then low, lowSlot = w, s end
  end
  if not low then return nil end
  if cand.classID == ARMOR and Gear.BODY[lowSlot] and low.classID == ARMOR
    and (cand.subclassID or 0) < (low.subclassID or 0) then
    return nil -- lighter armor than you wear there
  end
  local d = cand.ilvl - low.ilvl
  if d > 0 then return d end
  return nil
end

-- Impure: what you wear in a slot, cached until Gear.ResetWorn (once per bag scan or reward page).
local wornCache = {}
function Gear.ResetWorn() wornCache = {} end

local function ReadWorn(slot)
  if not (ItemLocation and C_Item and C_Item.DoesItemExist) then return nil end
  local ok, loc = pcall(ItemLocation.CreateFromEquipmentSlot, ItemLocation, slot)
  if not ok or not loc then return nil end
  local ok2, exists = pcall(C_Item.DoesItemExist, loc)
  if not ok2 or not Bool(exists) then return nil end
  local _, id = pcall(C_Item.GetItemID, loc)
  local _, lvl = pcall(C_Item.GetCurrentItemLevel, loc)
  id = Num(id)
  local w = { ilvl = Num(lvl) }
  if id then
    local ok3, _, _, _, equipLoc, _, classID, subclassID = pcall(C_Item.GetItemInfoInstant, id)
    if ok3 then w.equipLoc, w.classID, w.subclassID = Str(equipLoc), Num(classID), Num(subclassID) end
  end
  return w
end

function Gear.Worn(slot)
  local w = wornCache[slot]
  if w == nil then
    w = ReadWorn(slot) or false
    wornCache[slot] = w
  end
  return w or nil
end

-- Impure: candidate facts for an item ID (and link, for the item level), with `usable` from the caller.
function Gear.FromID(id, link, usable)
  if type(id) ~= "number" or not (C_Item and C_Item.GetItemInfoInstant) then return nil end
  local ok, _, _, _, equipLoc, _, classID, subclassID = pcall(C_Item.GetItemInfoInstant, id)
  if not ok then return nil end
  equipLoc = Str(equipLoc)
  if not equipLoc or not Gear.SLOTS[equipLoc] then return nil end
  local lvl
  if C_Item.GetDetailedItemLevelInfo then
    local ok2, l = pcall(C_Item.GetDetailedItemLevelInfo, link or id)
    if ok2 then lvl = Num(l) end
  end
  return { equipLoc = equipLoc, ilvl = lvl, classID = Num(classID), subclassID = Num(subclassID), usable = usable }
end

-- Impure: can you use this item at all (bags; the reward page has its own isUsable)?
function Gear.CanUse(id)
  if not (C_PlayerInfo and C_PlayerInfo.CanUseItem) then return true end
  local ok, u = pcall(C_PlayerInfo.CanUseItem, id)
  if not ok then return true end
  return Bool(u)
end

function Gear.Check(id, link, usable)
  return Gear.Delta(Gear.FromID(id, link, usable), Gear.Worn)
end
