-- Post helper: an info box under the Wuwei panel while Blizzard's sell frame holds an item. Shows the plan's floor and
-- signal, deposit, AH cut, net proceeds at the typed price, cost basis, and red protection warnings.
-- Read-only. It never posts, clicks or calls a HasRestrictions API: Blizzard's own Post button is the only action.
-- Refresh trigger: hooksecurefunc post-hook on the sell frames' UpdatePostState, which Blizzard calls on every item,
-- quantity, price and duration change (Blizzard_AuctionHouseSellFrame.lua:338, SetItem, OnDurationUpdated, price
-- callbacks). No taint, and no OnUpdate polling needed.
local _, ns = ...
local L = ns.L

local format, floor, ceil, ipairs = string.format, math.floor, math.ceil, ipairs

local Post = {}
ns.Post = Post

-- AH cut. Blackwater 15% confirmed by sale invoices (first 2026-11-15, hundreds since); faction 5% assumed (Classic).
-- [TODO-INGAME: faction]
Post.CUT_FACTION = 0.05
Post.CUT_BLACKWATER = 0.15

-- Returns rate, assumed(bool): only the faction rate is still assumed (D-122). An unknown house falls back to it.
function Post.Cut(house)
  if house == ns.Plan.BLACKWATER then return Post.CUT_BLACKWATER, false end
  return Post.CUT_FACTION, true
end

-- Deposit per hour as a share of the vendor sell price: faction 2.5 %, Blackwater 12.5 % (P-014, [INGAME]). Used by the
-- vendor flips (D-061) and the best-exit line (D-063); the post box itself asks Blizzard for the exact deposit.
Post.RATE_FACTION, Post.RATE_BLACKWATER = 0.025, 0.125
function Post.DepositRate(house)
  return (house == ns.Plan.BLACKWATER) and Post.RATE_BLACKWATER or Post.RATE_FACTION
end

local function Round(x) return floor(x + 0.5) end

-- Pure. s = { itemID, qty, unit (typed per-unit price, copper, 0/nil = none), deposit, house, duration, vendor }.
-- Returns { price, priceSource, total, cut, rate, net, netUnit, deposit, basis, basisQty, planItem, warnings }.
function Post.Compute(s)
  local Plan = ns.Plan
  local it = Plan.Item(s.itemID)
  local floorMin = Plan.SellFloor(it, s.house)
  local typed = s.unit and s.unit > 0
  local unit = typed and s.unit or floorMin or nil
  local c = { planItem = it, deposit = s.deposit, qty = s.qty or 1, house = s.house, duration = s.duration,
    priceSource = typed and "typed" or (unit and "plan sellMin" or nil), price = unit, warnings = {} }
  if ns.Polestar.Needed(s.itemID) then c.warnings[1] = { code = "quest", text = L["a quest still needs this item (Polestar)"] } end -- D-113
  c.rate, c.rateAssumed = Post.Cut(s.house)
  c.basis, c.basisQty = ns.Ledger.CostBasis(s.itemID)
  if unit then
    c.total = unit * c.qty
    c.cut = Round(c.total * c.rate)
    c.net = c.total - c.cut -- deposit is refunded on a sale (assumed) and lost if the auction expires
    c.netUnit = c.net / c.qty
  end
  if typed then -- protection warnings only judge a price the player actually typed
    local W = c.warnings
    if s.vendor and s.vendor > 0 and unit < s.vendor then
      W[#W + 1] = { code = "vendor", text = format(L["price below vendor sell price (%s)"], Plan.Money(s.vendor)) }
    end
    if floorMin and unit < floorMin then
      W[#W + 1] = { code = "plan", text = format(L["price below plan floor (%s)"], Plan.Money(floorMin)) }
    end
    if c.basis then
      if unit < c.basis then
        W[#W + 1] = { code = "basis", text = format(L["price below cost basis (%s)"], Plan.Money(c.basis)) }
      elseif c.netUnit < c.basis then
        W[#W + 1] = { code = "basis", text = format(L["net of cut below cost basis (%s)"], Plan.Money(c.basis)) }
      end
    end
  end
  return c
end

local DURATION_KEYS = { "AUCTION_DURATION_ONE", "AUCTION_DURATION_TWO", "AUCTION_DURATION_THREE" }

local function DurationText(index, assumed)
  local label = index and _G[DURATION_KEYS[index] or ""] or (index and ("#" .. index)) or "?"
  return label .. (assumed and " (assumed)" or "")
end

Post.DurationText = DurationText

local RED, AMBER, GREY, WHITE, GREEN = "|cffff4040", "|cffffb000", "|cffa0a0a0", "|cffffffff", "|cff40e060"

local function Signed(x) return (x >= 0 and "+" or "-") .. ns.Plan.Money(math.abs(Round(x))) end

----------------------------------------------------------------------------------------------------
-- Paid -> profit -> deposit at risk (SPEC D-118). One block for every item in the sell frame, carry line or not.
----------------------------------------------------------------------------------------------------
Post.RISK_AMBER, Post.RISK_RED = 0.10, 0.25 -- deposit at risk as a share of the profit if sold (rule-11 threshold reused)

-- Pure. p = { qty, price (per unit, nil = none), rate, basis, basisQty (ledger pool), cost (pipeline cost on the carry
-- line), buyMax (carry buy limit), deposits = { [1..3] = copper or nil }, deposit (the selected one), duration,
-- bags (units of the item in the bags, or nil) }.
-- Cost, in this order and always labelled (never blended): the ledger's average over bought-unsold units ("ledger"),
-- the carry line's pipeline cost ("pipeline"), the carry buy limit as an upper estimate ("plan"), else none.
-- Returns { qty, price, gross, cut, net, costUnit, costKind, costN, covers, bags, profit, profitUnit, pct, breakEven,
--   deposit, share, level = nil|"amber"|"red", advice = a shorter duration index or nil }.
function Post.Profit(p)
  local r = { qty = math.max(1, p.qty or 1) }
  if p.basis and p.basis > 0 then
    r.costUnit, r.costKind, r.costN = p.basis, "ledger", p.basisQty
    if p.bags and p.basisQty and p.bags > p.basisQty then r.covers, r.bags = p.basisQty, p.bags end -- a mixed pool
  elseif p.cost and p.cost > 0 then r.costUnit, r.costKind = p.cost, "pipeline"
  elseif p.buyMax and p.buyMax > 0 then r.costUnit, r.costKind = p.buyMax, "plan" end
  local rate = p.rate or 0
  if r.costUnit then r.breakEven = ceil(r.costUnit / (1 - rate)) end
  if p.price and p.price > 0 then
    r.price = p.price
    r.gross = p.price * r.qty
    r.cut = Round(r.gross * rate)
    r.net = r.gross - r.cut
    if r.costUnit then
      r.profit = r.net - r.costUnit * r.qty
      r.profitUnit = Round(r.profit / r.qty)
      r.pct = r.profit / (r.costUnit * r.qty)
    end
  end
  local d = p.deposits or {}
  r.deposit = p.deposit or (p.duration and d[p.duration])
  local base = r.profit or r.net
  if r.deposit and base then
    if base <= 0 then r.level = "red"
    else
      r.share = r.deposit / base
      r.level = (r.share > Post.RISK_RED and "red") or (r.share > Post.RISK_AMBER and "amber") or nil
      -- B5: duration advice only. A shorter duration that risks less is named; Wuwei never sets the duration
      -- (AuctionHouseAlignedDurationMixin:SetDuration writes the CVar auctionHouseDurationDropdown: player state).
      local shorter = p.duration and p.duration > 1 and p.duration - 1
      if r.level and shorter and d[shorter] and d[shorter] < r.deposit then r.advice = shorter end
    end
  end
  return r
end

-- Pure: the block's lines. r = Post.Profit; c = { rate, rateAssumed, priceLabel, duration, durationAssumed,
-- deposits, vendor }.
function Post.ProfitLines(r, c)
  local Money = ns.Plan.Money
  local out, q = {}, r.qty
  local function Each(unit) return q > 1 and format(L["%s/u × %d = %s"], Money(unit), q, Money(unit * q)) or Money(unit) end
  -- Paid
  if r.costKind == "ledger" then
    out[#out + 1] = format(L["Paid %s (avg of %d bought, ledger)"], Each(r.costUnit), r.costN or 0)
      .. (r.covers and (GREY .. format(L[" · cost covers %d of %d in bags"], r.covers, r.bags) .. "|r") or "")
  elseif r.costKind == "pipeline" then
    out[#out + 1] = format(L["Cost %s (pipeline)"], Each(r.costUnit))
  elseif r.costKind == "plan" then
    out[#out + 1] = format(L["Paid ≤ %s (plan buy limit, no buy on record)"], Each(r.costUnit))
  else
    out[#out + 1] = GREY .. L["Paid: no cost on record (looted, gifted, crafted?)"]
      .. (c.vendor and c.vendor > 0 and format(L[" · vendor %s/u"], Money(c.vendor)) or "") .. "|r"
  end
  -- Sell at
  if r.price then
    out[#out + 1] = format(L["Sell at %s (%s) · cut %d%%%s -%s → %s"], Each(r.price), c.priceLabel or "?",
      Round((c.rate or 0) * 100), c.rateAssumed and L[" (assumed)"] or "", Money(r.cut), Money(r.net))
  else
    out[#out + 1] = L["Sell at: no price yet"]
  end
  -- Profit if sold
  if r.profit then
    local color = r.profit > 0 and GREEN or RED
    local per = q > 1 and format(L["%s/u, %s total"], Signed(r.profitUnit), Signed(r.profit)) or Signed(r.profit)
    out[#out + 1] = color .. format(L["Profit if sold %s (%+d%%)"], per, Round(r.pct * 100)) .. "|r"
      .. format(L[" · break-even %s/u"], Money(r.breakEven))
  elseif r.net then
    out[#out + 1] = format(L["Net if sold %s (no cost to subtract)"], Money(r.net))
  end
  -- At risk: the selected duration's deposit in white (amber/red by its share of the profit), the others grey
  local d, parts = c.deposits or {}, {}
  for i = 1, 3 do
    if i ~= c.duration and d[i] then parts[#parts + 1] = DurationText(i) .. " " .. Money(d[i]) end
  end
  local col = (r.level == "red" and RED) or (r.level == "amber" and AMBER) or WHITE
  out[#out + 1] = format(L["At risk if it expires: %sdeposit %s (%s)|r"], col, r.deposit and Money(r.deposit) or "?",
    DurationText(c.duration, c.durationAssumed)) .. (#parts > 0 and (GREY .. " · " .. table.concat(parts, " · ") .. "|r") or "")
  if r.advice then
    out[#out + 1] = AMBER .. format(r.profit and L["Duration: the %s deposit is %d%% of the profit if sold; %s risks %s. Your choice in Blizzard's dropdown."]
      or L["Duration: the %s deposit is %d%% of the net if sold; %s risks %s. Your choice in Blizzard's dropdown."],
      DurationText(c.duration), Round((r.share or 0) * 100), DurationText(r.advice), Money(d[r.advice])) .. "|r"
  end
  return out
end

----------------------------------------------------------------------------------------------------
-- The post decision (SPEC D-120): the verdict in one word, what Accept and Skip do now, and the expected value of
-- listing for 2, 8 or 24 hours.
----------------------------------------------------------------------------------------------------
Post.HOURS = { 2, 8, 24 }
-- Without a sales rate: a labelled default chance of selling within 24 h (Appraiser's placeholder sell-through, 0.5),
-- scaled to 2 and 8 h as 1 - (1 - p24)^(h/24). [INFER] shape.
Post.P24_DEFAULT = 0.5
Post.THIN_N = 5 -- fewer inferred sales than this behind the rate: "thin"

-- P(at least k + 1 arrivals) for Poisson(lambda): the chance ours sells when k units are ahead of it. Pure.
function Post.PSell(lambda, ahead)
  if not (lambda and lambda > 0) then return 0 end
  local term, cdf = math.exp(-lambda), 0
  for i = 0, ahead or 0 do
    if i > 0 then term = term * lambda / i end
    cdf = cdf + term
  end
  return math.max(0, math.min(1, 1 - cdf))
end

-- Pure. o = { price (per unit), qty, rate, cost (per unit or nil), deposits = { [1..3] }, perDay (units sold per day at
-- this house, or nil), ahead (other sellers' units strictly cheaper than price) }.
-- EV_d = p_d x qty x (price x (1 - rate) - cost) - (1 - p_d) x deposit_d: the deposit is refunded on a sale and lost
-- on an expiry. p_d: Poisson sales at perDay x h / 24 that must clear `ahead` first (newest post at a price sells
-- first, so a match has none ahead at its price); without a rate, the default above (src = "default").
-- Returns { [d] = { p, ev, dep }, best = d (ties to the shorter), src = "rate" | "default" } or nil without a price.
function Post.EV(o)
  if not (o and o.price and o.price > 0) then return nil end
  local qty, rate = math.max(1, o.qty or 1), o.rate or 0
  local gain = qty * (o.price * (1 - rate) - (o.cost or 0))
  local r = { src = (o.perDay and o.perDay > 0) and "rate" or "default" }
  local d = o.deposits or {}
  for i, h in ipairs(Post.HOURS) do
    local p
    if r.src == "rate" then p = Post.PSell(o.perDay * h / 24, o.ahead or 0)
    else p = 1 - (1 - Post.P24_DEFAULT) ^ (h / 24) end
    local dep = d[i]
    r[i] = { p = p, dep = dep, ev = p * gain - (1 - p) * (dep or 0), known = dep ~= nil }
    if dep ~= nil and (not r.best or r[i].ev > r[r.best].ev) then r.best = i end
  end
  return r
end

-- Pure: the decision lines under the verdict. v = Carry.Verdict; ctx = { unit (box price), ev = Post.EV or nil,
-- evPrice, duration, perDay, thin, ahead, sellQueue (Accept loads the next item), name of the HOLD price }.
function Post.DecisionLines(v, ctx)
  local Money, out = ns.Plan.Money, {}
  local skip = ctx.sellQueue and L["Skip: hold it, load the next"] or L["Skip: next play"]
  -- What Accept does now (D-101, D-115, D-120)
  local key
  if v.action == "wait" then key = L["Accept: listings still loading, press again"]
  elseif v.action == "hold" and v.hold == "owner" then key = L["Accept: writes nothing (you marked this line hold)"] -- D-128
  elseif v.action == "hold" and v.hold == "set" then key = L["Accept: writes nothing (a set piece under cost is never sold at a loss)"]
  elseif v.action == "hold" and v.override then
    key = ctx.unit == v.override and format(L["Accept: the price is already %s; click Blizzard's Post"], Money(v.override))
      or format(L["Accept twice sets %s (%s)"], Money(v.override), L[v.overrideWhy] or v.overrideWhy)
  elseif v.action == "hold" then key = L["Accept: writes nothing (no min or cost to post at)"]
  elseif ctx.unit == v.price then key = format(L["Accept: the price is already %s; click Blizzard's Post"], Money(v.price))
  else key = format(L["Accept sets %s"], Money(v.price)) end
  out[#out + 1] = key .. " · " .. skip
  -- Expected value per duration
  local ev = ctx.ev
  if ev and ev.best then
    local parts = {}
    for i = 1, 3 do
      local x = ev[i]
      if x and x.known then
        parts[#parts + 1] = format("%s %s (p %s)", Post.DurationText(i), Signed(x.ev), (format("%.2f", x.p):gsub("^0", "")))
      end
    end
    local src = ev.src == "rate" and format(L["p from %s sold/day here, %d ahead%s"], format("%.1f", ctx.perDay or 0),
      ctx.ahead or 0, ctx.thin and L[", thin"] or "") or L["p: a default, no sales rate here"]
    local head = v.action == "hold" and format(L["If posted at %s anyway: EV "], Money(ctx.evPrice or 0)) or L["EV "]
    local best = ev[ev.best]
    local col = best.ev > 0 and "|cff40e060" or "|cffff4040"
    local line = col .. head .. table.concat(parts, " · ") .. format(L[" → %s"], Post.DurationText(ev.best)) .. "|r"
      .. "|cffa0a0a0 (" .. src .. ")|r"
    if ctx.duration and ctx.duration ~= ev.best and v.action ~= "hold" then
      line = line .. "|cffffb000" .. format(L[" · you have %s selected"], Post.DurationText(ctx.duration)) .. "|r"
    end
    out[#out + 1] = line
  end
  -- HOLD: how long the cheaper units take to clear
  if v.action == "hold" and (v.under or 0) > 0 then
    local t = ctx.perDay and ctx.perDay > 0 and (v.under / ctx.perDay) * 86400 or nil
    out[#out + 1] = "|cffa0a0a0" .. format(L["wait: %d units under it"], v.under)
      .. (t and format(L["; ~%s to clear at %s/day"], ns.Plan.AgeText(t), format("%.1f", ctx.perDay)) or "") .. "|r"
  end
  return out
end

-- D-120: the opportunity line. What the item would bring elsewhere, per unit (Exits.Best over the other houses: the
-- AH net of that house's cut less one expired 24 h deposit, disenchanting, the vendor), shown, never subtracted: it
-- says whether selling here beats the best other exit. On a HOLD it is the "carry back" alternative. Reads only.
function Post.Elsewhere(id, house, vendor, hold)
  local X = ns.Exits
  if not (X and X.Best and id) then return nil end
  local houses = {}
  for _, h in ipairs((ns.USES and ns.USES.houses) or { 114, 117 }) do if h ~= house then houses[#houses + 1] = h end end
  local ok, b = pcall(X.Best, id, { houses = houses, vendorUnit = vendor })
  if not (ok and b and b.exits and #b.exits > 0) then return nil end
  local Money, parts = ns.Prices.Money, {}
  for _, x in ipairs(b.exits) do
    if x.kind == "ah" and x.v > 0 then
      local lab = ns.Carry and ns.Carry.LABEL[x.house]
      parts[#parts + 1] = format(L["%s ~%s net"], lab and L[lab] or ns.Plan.HouseName(x.house), Money(x.v))
    elseif x.kind == "de" then parts[#parts + 1] = format(L["DE ~%s"], Money(x.v))
    elseif x.kind == "vendor" then parts[#parts + 1] = format(L["vendor %s"], Money(x.v)) end
  end
  if #parts == 0 then return nil end
  return GREY .. (hold and L["carry back: "] or L["elsewhere: "]) .. table.concat(parts, " · ") .. L[" (per unit)"] .. "|r"
end

-- Pure: display lines for a Compute result. c.carry (set by Post.Update) = the item's carry line at this house: it is
-- then the single source of the price rule (D-122), so the daily plan's line and floor are left out.
function Post.Lines(c)
  local Plan = ns.Plan
  local Money = Plan.Money
  local lines = {}
  local it = c.planItem
  if c.carry then -- D-122: the carry lines (head and verdict) go above; no second, different floor from the daily plan
  elseif it then
    local rule = Plan.Rule(it, c.house)
    local floor_ = it.sellMin and not rule:find(Money(it.sellMin), 1, true) and (" · plan floor " .. Money(it.sellMin)) or ""
    lines[#lines + 1] = Plan.Colorize(it.signal, Plan.Label(it.signal) .. (rule ~= "" and (" " .. rule) or "")) .. floor_
  else
    lines[#lines + 1] = L["not in the plan"]
  end
  if c.elsewhere then lines[#lines + 1] = c.elsewhere end -- D-120: the opportunity line, never subtracted
  -- D-118: paid, sell at, profit if sold, deposit at risk (replaces the separate deposit, price, cut and basis lines)
  local r = c.profit or Post.Profit({ qty = c.qty, price = c.price, rate = c.rate, basis = c.basis, basisQty = c.basisQty,
    deposits = c.deposits, deposit = c.deposit, duration = c.duration })
  for _, l in ipairs(Post.ProfitLines(r, c)) do lines[#lines + 1] = l end
  if c.hours then lines[#lines + 1] = "|cffa0a0a0" .. c.hours .. "|r" end -- when to post (D-064)
  for _, w in ipairs(c.warnings) do lines[#lines + 1] = RED .. "! " .. w.text .. "|r" end
  return lines
end

----------------------------------------------------------------------------------------------------
-- Reading Blizzard's sell frames (public accessors, all verified in Blizzard_AuctionHouseSellFrame.lua /
-- CommoditiesSellFrame / ItemSellFrame): GetItem() -> ItemLocation, GetDuration(), GetQuantity(), and the price:
-- commodities GetUnitPrice(), items GetPrice() -> bid, buyout.
----------------------------------------------------------------------------------------------------
local function ActiveFrame()
  local ahf = _G.AuctionHouseFrame
  if not ahf then return nil end
  for _, key in ipairs({ "CommoditiesSellFrame", "ItemSellFrame" }) do
    local f = ahf[key]
    if f and f:IsShown() and f.GetItem then
      local loc = f:GetItem()
      if loc and (not loc.IsValid or loc:IsValid()) then return f, loc, key == "CommoditiesSellFrame" end
    end
  end
  return nil
end

local function VendorPrice(itemID, it)
  if it and it.vendor then return it.vendor end
  local sell = select(11, C_Item.GetItemInfo(itemID))
  return sell
end

-- Returns the Compute input read from the live sell frame, or nil when no item is selected.
function Post.Read()
  local f, loc, isCommodity = ActiveFrame()
  if not f then return nil end
  local itemID = C_Item.GetItemID(loc)
  if not itemID then return nil end
  local duration, assumed = f.GetDuration and f:GetDuration() or nil, false
  if not duration then
    duration, assumed = tonumber(GetCVar and GetCVar("auctionHouseDurationDropdown")), false
  end
  if not duration then duration, assumed = 2, true end -- assume the middle option (24h on Retail); labelled
  local qty = f.GetQuantity and f:GetQuantity() or 1
  if not qty or qty < 1 then qty = 1 end
  local unit
  if isCommodity then
    unit = f:GetUnitPrice()
  elseif f.GetPrice then
    local _, buyout = f:GetPrice()
    unit = buyout
  end
  -- D-118: the deposit at every duration (2, 8, 24 h; two extra unrestricted calls), the selected one asked last.
  local AH, deposits = C_AuctionHouse, {}
  for d = 1, 3 do
    if d ~= duration then
      local ok, v
      if isCommodity then ok, v = pcall(AH.CalculateCommodityDeposit, itemID, d, qty)
      else ok, v = pcall(AH.CalculateItemDeposit, loc, d, qty) end
      deposits[d] = ok and type(v) == "number" and v or nil
    end
  end
  local deposit
  if isCommodity then
    deposit = AH.CalculateCommodityDeposit(itemID, duration, qty)
  else
    deposit = AH.CalculateItemDeposit(loc, duration, qty)
  end
  deposits[duration] = deposit
  -- bags only (posting can't reach the bank): the mixed-pool note (D-118); equipped copies are not stock (D-125)
  local bags = ns.Inventory.BagCount(itemID)
  local house = ns.House.Detect()
  local slotKey
  if loc.GetBagAndSlot then
    local ok, bag, slot = pcall(loc.GetBagAndSlot, loc)
    if ok and bag then slotKey = bag .. ":" .. tostring(slot) end
  end
  return { itemID = itemID, qty = qty, unit = unit, deposit = deposit, deposits = deposits, bags = bags,
    house = house, duration = duration,
    durationAssumed = assumed, vendor = VendorPrice(itemID, ns.Plan.Item(itemID)), frame = f,
    isCommodity = isCommodity, slotKey = slotKey, loc = loc }
end

----------------------------------------------------------------------------------------------------
-- Trace (0.21.1): the post box runs inside a pcall'd hook, so a failure used to be invisible. Each decision of the
-- update and each Accept price set goes into a small ring; `/wuwei post debug` prints it with the current state.
----------------------------------------------------------------------------------------------------
Post.TRACE_MAX = 30
Post.trace = {}
function Post.Trace(fmt, ...)
  local ok, msg = pcall(format, fmt, ...)
  local t = Post.trace
  t[#t + 1] = format("%.1f %s", (GetTime and GetTime() or 0), ok and msg or tostring(fmt))
  while #t > Post.TRACE_MAX do table.remove(t, 1) end
end

-- Price guard (0.21.1): a typed price far from the live market is almost always a slip (11-30: a pattern posted at
-- 8g13 against a 15g13 floor, boots at 69g00s90c meant as 69s90c). Pure: unit = the typed price, lowest = the cheapest
-- listing that isn't yours (nil = none), ask = the carry ask or nil. Returns a warning text or nil.
-- D-100: floor = the carry verdict's floor or nil. A price under it is flagged first: on HOLD Wuwei leaves the box
-- alone, and Blizzard pre-fills it with the cheapest listing (12-01: Outrider's Gloves posted at a 5g70 listing's price
-- against a 12g99 ask; the 60 % check passes a price that equals a cheap listing).
Post.GUARD_LOW, Post.GUARD_HIGH = 0.6, 3
function Post.Guard(unit, lowest, ask, floor)
  if not (unit and unit > 0) then return nil end
  local Money = ns.Plan.Money
  if floor and floor > 0 and unit < floor then
    return format(L["CHECK PRICE: %s is under your carry floor %s"], Money(unit), Money(floor))
  end
  if lowest and lowest > 0 then
    if unit < Post.GUARD_LOW * lowest then
      return format(L["CHECK PRICE: %s is under %d%% of the cheapest listing %s"], Money(unit), Post.GUARD_LOW * 100, Money(lowest))
    elseif unit > Post.GUARD_HIGH * lowest then
      return format(L["CHECK PRICE: %s is over %dx the cheapest listing %s"], Money(unit), Post.GUARD_HIGH, Money(lowest))
    end
  elseif ask and ask > 0 and unit > Post.GUARD_HIGH * ask then
    return format(L["CHECK PRICE: %s is over %dx the plan ask %s"], Money(unit), Post.GUARD_HIGH, Money(ask))
  end
  return nil
end

-- Price key (SPEC D-101, replaces the D-073/D-077 auto-fill): Accept (`]`) with an item in Blizzard's Sell tab sets
-- the price box to the carry verdict's price. One explicit press, so no timing: the press runs outside Blizzard's
-- UpdatePostState call stack, where a write is overwritten by the rest of LargeMoneyInputFrame:SetAmount (D-075), and
-- nothing guesses whether a price was typed. Post clicks after an addon SetAmount go through [INGAME 11-28, n~8].
--   post / match: set the verdict price (D-115: match the cheapest other listing, never 1c under it).
--   hold: say why; a second press within HOLD_CONFIRM seconds on the same item sets the plan ask anyway (it queues
--         behind the cheaper listing; your deposit, your call).
--   wait: the item's listings aren't loaded yet; press again.
-- Not on the carry list at this house (or not trading here): the box is left alone and the press says so.
Post.HOLD_CONFIRM = 5

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

-- The carry line for the item in the sell frame, at its sell house and on a trading character, or nil.
local function Line(s)
  local Carry = ns.Carry
  if not (Carry and s.house) then return nil end
  if ns.Role and not ns.Role.Trading() then return nil end -- D-081
  local e = Carry.Item(s.itemID)
  if e and e.to ~= s.house then return nil end -- D-079
  if e and Carry.SetPiece(e) then e.setPiece = true end -- D-120: never under cost
  if not e and ns.Stock then e = ns.Stock.RelistLine(s.itemID, s.house) end -- D-123: an expiry with no carry line
  return e
end

Post.LineFor = Line -- D-117: the sell queue asks whether a loaded item has a carry price here

function Post.SetPrice(s, price)
  local input = s.frame and s.frame.PriceInput
  if not (input and input.SetAmount) then Post.Trace("set: no PriceInput:SetAmount on the frame") return false end
  -- D-122: "set by Wuwei". Recorded first: SetAmount fires UpdatePostState itself, before it returns.
  local prev = Post.lastSet
  Post.lastSet = { id = s.itemID, slot = s.slotKey, price = price }
  local ok, err = pcall(input.SetAmount, input, price)
  Post.Trace("set: %d %d -> %d %s", s.itemID, s.unit or 0, price, ok and "ok" or ("ERROR " .. tostring(err)))
  if not ok then Post.lastSet = prev end
  return ok
end

-- D-122: who put the price in the box. "set by Wuwei" (the last Accept-key write on this item), "Blizzard default"
-- (Blizzard's vendor-based default or the cheapest listing it pre-selects, AuctionHouseSellFrameMixin:GetDefaultPrice
-- and UpdatePriceSelection; a pure getter, no cache), else "typed". A typed price equal to either reads as Blizzard's.
function Post.PriceLabel(s, live)
  local u = s.unit
  if not (u and u > 0) then return nil end
  local set = Post.lastSet
  if set and set.id == s.itemID and set.slot == s.slotKey and set.price == u then return L["set by Wuwei"] end
  local f, def = s.frame, nil
  if f and f.GetDefaultPrice then
    local ok, v = pcall(f.GetDefaultPrice, f)
    if ok then def = v end
  end
  if u == def or (live and live.first == u) then return L["Blizzard default"] end
  return L["typed"]
end

-- Returns false when no item is in the sell frame (the key then does its usual job), true when it handled the press.
function Post.KeyPress()
  local s = Post.Read()
  if not s then return false end
  local Money, name = ns.Plan.Money, C_Item.GetItemNameByID and C_Item.GetItemNameByID(s.itemID) or ("item " .. s.itemID)
  local e = Line(s)
  if not e then
    Say(format(L["%s isn't on the carry list for this house: price left as it is."], name))
    return true
  end
  local live = ns.Carry.Live(s.frame, s.isCommodity, s.itemID, e.ask, s.loc)
  local v = ns.Carry.Verdict(e, live, ns.Ledger.CostBasis(s.itemID))
  local price
  if v.action == "wait" then
    Say(format(L["%s: listings still loading; press again."], name))
    return true
  elseif v.action == "hold" then
    -- D-115: the override posts at the lowest price the owner allows, never the plan ask (the ask parks the deposit
    -- behind every cheaper listing): the gate, your min or your break-even (D-120: a cheapest listing that keeps both
    -- is a match, not a HOLD).
    local now, key = GetTime and GetTime() or 0, s.itemID .. ":" .. tostring(s.slotKey)
    if not v.override then
      Say(format(L["%s: %s"], name, v.text))
      return true
    end
    if Post.holdKey == key and now - (Post.holdAt or 0) <= Post.HOLD_CONFIRM then
      price, Post.holdKey = v.override, nil
    else
      Post.holdKey, Post.holdAt = key, now
      Say(format(L["%s: %s Press again within %ds to set %s (%s) anyway."], name, v.text, Post.HOLD_CONFIRM,
        Money(v.override), L[v.overrideWhy] or v.overrideWhy))
      return true
    end
  else
    price = v.price
  end
  Post.holdKey = nil
  if s.unit == price then
    Say(format(L["%s: the price is already %s. Use Blizzard's Post button."], name, Money(price)))
    Post.lastSet = { id = s.itemID, slot = s.slotKey, price = price }
    return true
  end
  if Post.SetPrice(s, price) then
    Say(format(L["%s: price set to %s. Check it, then use Blizzard's Post button."], name, Money(price)))
  else
    Say(format(L["%s: could not set the price (see /wuwei post debug); type %s."], name, Money(price)))
  end
  return true
end

local function Build()
  local f = CreateFrame("Frame", "WuweiPostFrame", UIParent) -- named for /fstack; not an API surface
  f:SetSize(380, 126)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.8)
  f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.text:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -8)
  f.text:SetWidth(364)
  f.text:SetJustifyH("LEFT")
  f:Hide()
  return f
end

local function Place(f)
  local ahf, panel = _G.AuctionHouseFrame, ns.Panel and ns.Panel.frame
  f:ClearAllPoints()
  if panel and panel:IsShown() then
    f:SetPoint("TOPLEFT", panel, "BOTTOMLEFT", 0, -4)
  elseif ahf then
    f:SetPoint("TOPLEFT", ahf, "TOPRIGHT", 4, 0)
  end
end

-- D-116: the Suggested frame keeps clear of this box; tell it when the box appears, goes or changes height.
-- The item changing re-filters it too (D-116: while the box shows, Suggested lists only the loaded item's proposals).
local function Moved()
  local f = Post.frame
  local sig = (f and f:IsShown()) and (tostring(f.h or 0) .. ":" .. tostring(Post.item)) or "hidden"
  if sig == Post.placed then return end
  local item = Post.placed and Post.placed:match(":(.*)$")
  Post.placed = sig
  local S = ns.Suggest
  if not S then return end
  if item ~= sig:match(":(.*)$") and S.Refresh then pcall(S.Refresh) elseif S.Replace then pcall(S.Replace) end
end

function Post.Hide()
  if Post.frame then Post.frame:Hide() end
  Post.item = nil
  Moved()
end

-- D-122: with a carry line, its floor is the only one. The daily plan's floor warning goes, and a box price under the
-- carry floor (which is at or above break-even) already says what the cost-basis warnings would.
local function Collapse(c, floorHit)
  local out = {}
  for _, w in ipairs(c.warnings) do
    if not (w.code == "plan" or (floorHit and w.code == "basis")) then out[#out + 1] = w end
  end
  c.warnings = out
end

function Post.Update()
  if not (ns.db and ns.db.enabled and ns.db.post) then return Post.Hide() end
  local s = Post.Read()
  if not s then return Post.Hide() end
  local c = Post.Compute(s)
  c.durationAssumed = s.durationAssumed
  c.hours = ns.Markets and s.house and ns.Markets.PostHint(s.house, s.itemID) or nil
  local Carry = ns.Carry
  local e = Carry and Line(s) -- D-081 trading character, D-079 the line's sell house, D-120 set pieces
  local live
  if Carry then -- the listings feed both the carry verdict and the price guard; a failed read must not hide the box
    local ok, r = pcall(Carry.Live, s.frame, s.isCommodity, s.itemID, e and e.ask or nil, s.loc)
    if ok then live = r else Post.Trace("live ERROR %s", tostring(r)) end
  end
  local v = e and Carry.Verdict(e, live, c.basis)
  local ready = live and live.ready
  c.priceLabel = Post.PriceLabel(s, ready and live or nil)
  -- D-118: the block prices the box; with no box price, the carry verdict's price ("at the Wuwei price")
  local price = (s.unit and s.unit > 0) and s.unit or nil
  if not price and v and v.price then price, c.priceLabel = v.price, L["at the Wuwei price"]
  elseif not price and c.price then price, c.priceLabel = c.price, c.priceSource end
  c.deposits, c.vendor = s.deposits, s.vendor
  c.profit = Post.Profit({ qty = c.qty, price = price, rate = c.rate, basis = c.basis, basisQty = c.basisQty,
    cost = e and e.cost, buyMax = e and e.buyMax, deposits = s.deposits, deposit = s.deposit, duration = s.duration,
    bags = s.bags })
  -- The floor check needs no listings (D-100); the market checks wait for this item's listings.
  local guard = Post.Guard(s.unit, ready and live.lowest or nil, ready and e and e.ask or nil, v and v.floor)
  local floorHit = guard and v and s.unit and s.unit < v.floor
  if e then
    c.carry, c.verdict = e, v
    Collapse(c, floorHit)
  end
  -- D-122: on HOLD the box price under the floor is said once, on the verdict line, not as a second red line.
  if guard and not (floorHit and v.action == "hold") then c.warnings[#c.warnings + 1] = { code = "guard", text = guard } end
  -- D-120: the decision lines (what Accept does, EV per duration, how long a HOLD's cheaper units take to clear)
  local dec
  if e and v then
    local evPrice = (v.action == "hold" and v.hold ~= "set" and v.override) or v.price
    local dp = ns.Prices and ns.Prices.Decode and ns.Prices.Decode(s.itemID)
    local hd = dp and s.house and dp[s.house]
    local perDay = hd and hd.perDay10 and hd.perDay10 > 0 and hd.perDay10 / 10 or nil
    local ahead = evPrice and Carry.UnitsUnder(live, evPrice) or 0
    local ev = evPrice and Post.EV({ price = evPrice, qty = c.qty, rate = c.rate, cost = c.profit.costUnit,
      deposits = s.deposits, perDay = perDay, ahead = ahead })
    if ev and ev.best then c.profit.advice = nil end -- the EV line's duration replaces D-118's shorter-duration hint
    dec = Post.DecisionLines(v, { unit = s.unit, ev = ev, evPrice = evPrice, duration = s.duration, perDay = perDay,
      thin = perDay and hd and (hd.n or 0) < Post.THIN_N, ahead = ahead,
      sellQueue = ns.Keys and ns.Keys.SellSelect and ns.Keys.SellSelect() })
  end
  c.elsewhere = Post.Elsewhere(s.itemID, s.house, s.vendor, v and v.action == "hold")
  local lines = Post.Lines(c)
  -- D-122 (B8): a carry list too old to use is no longer ignored silently: say so, with the old ask for reference
  local stale = not e and Carry and (not ns.Role or ns.Role.Trading()) and Carry.StaleLine(s.itemID, s.house)
  if stale then
    table.insert(lines, 1, AMBER .. Carry.StaleText() .. "|r" .. GREY .. format(L[" · its ask was %s"], ns.Plan.Money(stale.ask)) .. "|r")
  end
  if e then -- listing mode (D-073): the carry plan's ask, re-judged against the live listings
    local sig = s.itemID .. v.action .. tostring(v.price)
    if sig ~= Post.lastVerdict then -- trace each change of verdict, not every price-box keystroke
      Post.lastVerdict = sig
      Post.Trace("update: %d verdict %s %s (live ready %s, lowest %s%s)", s.itemID, v.action, tostring(v.price),
        tostring(live and live.ready), tostring(live and live.lowest), live and live.why and (", " .. live.why) or "")
    end
    local head = Carry.Lines(e, v)
    if v.action == "hold" and s.unit and s.unit > 0 then -- D-100: say what Post would list at
      head[2] = head[2] .. format(floorHit and L[" · box %s: CHECK PRICE, under your floor"] or L[" · box %s"],
        ns.Plan.Money(s.unit))
    end
    -- D-120: what Accept does (D-101 price key, D-115 override) is its own line under the verdict
    for i = #dec, 1, -1 do table.insert(lines, 1, dec[i]) end
    local note = Carry.NoteLine(e) -- D-122: the line's note where you act on it, right under the verdict
    if note then table.insert(lines, 1, note) end
    local prop = ns.Proposals and ns.Proposals.For(s.itemID, "ask") -- D-116: an open ask proposal for this item
    if prop then
      table.insert(lines, 1, GREY .. format(L["pipeline proposes ask %s (now %s): Apply or Dismiss in the Suggested box"],
        ns.Plan.Money(prop.ask), ns.Plan.Money(e.ask)) .. "|r")
    end
    table.insert(lines, 1, head[2])
    table.insert(lines, 1, head[1])
  end
  if not Post.frame then Post.frame = Build() end
  Post.item = s.itemID
  Place(Post.frame)
  Post.frame.text:SetText(table.concat(lines, "\n"))
  local text = Post.frame.text
  local h = text.GetStringHeight and text:GetStringHeight() or 0
  Post.frame.h = math.max(126, h + 16)
  if Post.frame.SetHeight then Post.frame:SetHeight(Post.frame.h) end -- carry lines make the box taller
  Post.frame:Show()
  Moved()
  Post.last = c
end

local function SafeUpdate()
  local ok, err = pcall(Post.Update)
  if not ok then
    Post.lastError = tostring(err)
    Post.Trace("update ERROR %s", Post.lastError)
  end
end
Post.SafeUpdate = SafeUpdate

-- /wuwei post debug: settings, what the frame holds now, the carry line and verdict, then the trace.
function Post.DebugLines()
  local out, db = {}, ns.db or {}
  local Role, Carry = ns.Role, ns.Carry
  out[#out + 1] = format("post helper %s · role %s · house %s · carry %s", tostring(db.post), Role and Role.Me() or "-", tostring(ns.House.Detect()), Carry and Carry.StatusLine() or "-")
  local ok, s = pcall(Post.Read)
  if not ok then
    out[#out + 1] = "read ERROR " .. tostring(s)
  elseif not s then
    out[#out + 1] = "sell frame: no item"
  else
    out[#out + 1] = format("item %d · %s · box %s · qty %d", s.itemID, s.isCommodity and "commodity" or "item",
      tostring(s.unit), s.qty)
    local e = Carry and Carry.Item(s.itemID)
    if not e then
      out[#out + 1] = "not on the carry list (or the list is off/stale)"
    else
      local live = Carry.Live(s.frame, s.isCommodity, s.itemID, e.ask, s.loc)
      local key = Carry.SellKey(s.loc)
      out[#out + 1] = format("carry %d->%d ask %d · key %s/%s · live ready %s lowest %s first %s n %s",
        e.from, e.to, e.ask, key and tostring(key.itemID) or "-", key and tostring(key.battlePetSpeciesID or 0) or "-",
        tostring(live.ready), tostring(live.lowest), tostring(live.first), tostring(live.n))
      local v = Carry.Verdict(e, live, ns.Ledger.CostBasis(s.itemID))
      out[#out + 1] = format("verdict %s price %s floor %s", v.action, tostring(v.price), tostring(v.floor))
    end
  end
  if Post.lastError then out[#out + 1] = "last error: " .. Post.lastError end
  for _, l in ipairs(Post.trace) do out[#out + 1] = l end
  return out
end

function Post.Hook()
  local ahf = _G.AuctionHouseFrame
  if not ahf or Post.hooked == ahf then return end
  Post.hooked = ahf
  local n = 0
  for _, key in ipairs({ "CommoditiesSellFrame", "ItemSellFrame" }) do
    local f = ahf[key]
    if f and type(f.UpdatePostState) == "function" then hooksecurefunc(f, "UpdatePostState", SafeUpdate) n = n + 1 end
  end
  Post.Trace("hooked %d sell frame%s", n, n == 1 and "" or "s")
end

function Post.Init()
  if Post.events then return end
  local ev = CreateFrame("Frame")
  ev:RegisterEvent("AUCTION_HOUSE_SHOW")
  ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
  -- The sell frame's own listings arrive after the item is picked: re-judge the carry verdict on them (D-073).
  ev:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
  ev:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
  ev:SetScript("OnEvent", function(_, event)
    if event == "AUCTION_HOUSE_SHOW" then Post.Hook()
    elseif event == "AUCTION_HOUSE_CLOSED" then Post.Hide() Post.holdKey, Post.lastVerdict = nil, nil
    elseif Post.frame and Post.frame:IsShown() then SafeUpdate() end
  end)
  Post.events = ev
end
