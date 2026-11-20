-- Which auction house is open (D-006: owned auctions are stored per house). No API names it, but its deposit quote
-- does: Blackwater charges 5x the faction rate (12.5 %/h vs 2.5 %/h of the vendor price, reference/auction-house.md
-- [INGAME 2026-11-15]). The same probe as Wuwei D-057, reimplemented here (no dependency on Wuwei). Zone names and the
-- faction are the fallbacks when the quote isn't available yet.
local _, ns = ...

local pcall, select = pcall, select
local Num, Str = ns.Value.Num, ns.Value.Str

local House = {}
ns.House = House

House.BLACKWATER = 117
House.FACTION = { Horde = 114, Alliance = 111 }
House.BLACKWATER_ZONES = { ["Booty Bay"] = true, ["Gadgetzan"] = true, ["Everlook"] = true } -- enUS [INFER]
House.PROBE_ITEM, House.PROBE_QTY, House.PROBE_DURATION = 2318, 100, 3 -- Light Leather, 100, 24 h (luaIndex 3)
House.PROBE_VENDOR = 15  -- copper (Wuwei D-057, tooltip 2026-11-15); used when GetItemInfo has no sell price yet
House.PROBE_SPLIT = 1.5  -- deposit / (vendor x qty) over 24 h: 0.6 at a faction house, 3.0 at Blackwater

local function Faction()
  if not UnitFactionGroup then return nil end
  local ok, f = pcall(UnitFactionGroup, "player")
  f = ok and Str(f)
  return f and House.FACTION[f] or nil
end

-- 117, the faction house, or nil: no quote (API missing, item data not loaded, no AH open).
function House.Probe()
  local AH = C_AuctionHouse
  if not (AH and AH.CalculateCommodityDeposit) then return nil end
  local ok, dep = pcall(AH.CalculateCommodityDeposit, House.PROBE_ITEM, House.PROBE_DURATION, House.PROBE_QTY)
  dep = ok and Num(dep)
  if not dep or dep <= 0 then return nil end
  local vendor
  if C_Item and C_Item.GetItemInfo then
    local okv, v = pcall(function() return select(11, C_Item.GetItemInfo(House.PROBE_ITEM)) end)
    vendor = okv and Num(v)
  end
  if not vendor or vendor <= 0 then vendor = House.PROBE_VENDOR end
  if dep / (vendor * House.PROBE_QTY) >= House.PROBE_SPLIT then return House.BLACKWATER end
  return Faction()
end

-- The open house: the deposit probe, else a Blackwater town by name, else your faction's house. Call with the AH open.
function House.Detect()
  local h = House.Probe()
  if h then return h, "deposit" end
  local zone = GetZoneText and Str(GetZoneText()) or ""
  local sub = GetSubZoneText and Str(GetSubZoneText()) or ""
  if House.BLACKWATER_ZONES[zone] or House.BLACKWATER_ZONES[sub] then return House.BLACKWATER, "zone" end
  h = Faction()
  if h then return h, "faction" end
  return nil, "unknown"
end
