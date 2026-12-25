-- Repost queue (SPEC D-090, ADR 0005 section 3): the analysis repo's track-mine state says which of the bank book's live
-- auctions are undercut. Data: ns.PLAN.reposts = { generated, items = { { auction, item, house, ours, floor, suggest,
-- min, deposit, at } } } (copper; foreign data, every field type-checked, D-062). Keys.lua offers one REPOST play per
-- usable entry at its house. The offer is checked live first (the auction is still ours and Active, the live floor
-- is still under ours, the new price keeps the entry's min) and cost-guarded (playbook rule 11): deposit + cancel cost
-- over 10 % of the gain refuses it. Wuwei never calls CancelAuction (HasRestrictions): the player cancels in Blizzard's
-- Auctions tab and posts at the price shown. Read-only here.
local _, ns = ...
local L = ns.L

local type, ipairs, pcall, floor, format = type, ipairs, pcall, math.floor, string.format

local Repost = {}
ns.Repost = Repost

Repost.GUARD = 0.10 -- rule 11: costs over this share of the gain refuse the repost
local skipped = {} -- auction id -> true: dropped this AH visit (stale, cost-guarded, or already offered and left)
Repost.skipped = skipped

local function Num(v) return type(v) == "number" and v == v and v >= 0 and v < 2 ^ 53 and v or nil end
local function PosInt(v) return type(v) == "number" and v == floor(v) and v > 0 and v < 2 ^ 53 and v or nil end

local function Clean(raw)
  if type(raw) ~= "table" then return nil end
  local auction, item, house = PosInt(raw.auction), PosInt(raw.item), PosInt(raw.house)
  local ours, suggest, min = Num(raw.ours), Num(raw.suggest), Num(raw.min)
  if not (auction and item and house and ours and ours > 0 and suggest and suggest > 0 and min) then return nil end
  -- D-115: match the floor, never 1c under it. The export's `suggest` may still be floor - 1c: offer the floor
  -- itself when the entry carries one that keeps its min.
  local fl = Num(raw.floor)
  if fl and fl > 0 and fl >= min then suggest = fl end
  return { auction = auction, item = item, house = house, ours = ours, suggest = suggest, min = min,
    floor = fl, deposit = Num(raw.deposit) or 0 }
end

-- Every usable entry in file order.
function Repost.All()
  local p = ns.PLAN
  local r = type(p) == "table" and p.reposts
  local items = type(r) == "table" and r.items
  local out = {}
  if type(items) ~= "table" then return out end
  local seen = {}
  for _, raw in ipairs(items) do
    local e = Clean(raw)
    if e and not seen[e.auction] then seen[e.auction] = true out[#out + 1] = e end
  end
  return out
end

function Repost.On()
  if not ns.db or ns.db.reposts == false then return false end
  return not ns.Role or ns.Role.Trading()
end

function Repost.Skip(auction) skipped[auction] = true end
function Repost.ResetSkipped() for k in pairs(skipped) do skipped[k] = nil end end

-- The live Active row of one of our auctions: { unit, qty } or nil (gone, sold out, or the owned list isn't loaded).
function Repost.Owned(auction)
  local AH = C_AuctionHouse
  if not (AH and AH.GetOwnedAuctions) then return nil end
  local ok, list = pcall(AH.GetOwnedAuctions)
  if not ok or type(list) ~= "table" then return nil end
  local active = (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Active) or 0
  for _, a in ipairs(list) do
    if type(a) == "table" and a.auctionID == auction and (a.status == nil or a.status == active) then
      local unit, qty = Num(a.buyoutAmount), Num(a.quantity)
      if unit and unit > 0 and qty and qty > 0 then return { unit = unit, qty = qty } end
    end
  end
  return nil
end

-- Plays for a house, in the Keys.lua play shape. Only entries whose auction is still ours.
function Repost.Plays(house)
  local out = {}
  if not (house and Repost.On()) then return out end
  for _, e in ipairs(Repost.All()) do
    if e.house == house and not skipped[e.auction] and Repost.Owned(e.auction)
      and not (ns.Carry and ns.Carry.Held(e.item)) then -- D-128: a held item is not re-listed cheaper
      out[#out + 1] = { id = e.item, gain = e.ours - e.suggest,
        item = { signal = "REPOST", mode = "repost", sellMin = e.suggest, repost = e } }
    end
  end
  return out
end

function Repost.Count(house) return #Repost.Plays(house) end

function Repost.Rule(it)
  local e = it.repost or it
  return format(L["cancel and post at %s"], ns.Plan.Money(e.suggest))
end

-- Live cancel cost in copper, or nil when unreadable.
function Repost.CancelCost(auction)
  local AH = C_AuctionHouse
  if not (AH and AH.GetCancelCost) then return nil end
  local ok, c = pcall(AH.GetCancelCost, auction)
  return ok and Num(c) or nil
end

-- Pure. e = entry, owned = { unit, qty } (live), live = { floor = cheapest unit not ours or nil, cancel = copper or nil },
-- cut = the house's cut. Returns { action = "offer"|"skip"|"guard", reason, price, gain, cost, cancelKnown }.
--   skip:  ours is no longer above the live floor (nobody cheaper, or we are the floor), or the new price (the floor:
--          D-115 matches it, never 1c under) would sit under the entry's min.
--   guard: deposit + cancel cost over GUARD x gain; gain [INFER] = qty x (price - min) x (1 - cut).
function Repost.Judge(e, owned, live, cut)
  if not owned then return { action = "skip", reason = "gone" } end
  local fl = live and live.floor
  if not fl or fl >= owned.unit then return { action = "skip", reason = "floor" } end
  local price = fl -- D-115: match
  if price < e.min or price <= 0 then return { action = "skip", reason = "min" } end
  local gain = owned.qty * (price - e.min) * (1 - (cut or 0))
  local cancel = live and Num(live.cancel)
  local cost = e.deposit + (cancel or 0)
  local r = { price = price, gain = gain, cost = cost, cancelKnown = cancel ~= nil, qty = owned.qty }
  if cost > Repost.GUARD * gain then r.action, r.reason = "guard", "cost" return r end
  r.action = "offer"
  return r
end
