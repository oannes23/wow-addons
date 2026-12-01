-- Merchant sales and buybacks into the ledger (SPEC D-098, analysis ADR 0006): kind "vendor" (a sale to a merchant)
-- and kind "buyback" (the same item bought back), so vendor exits have a price and a lane.
--
-- Evidence: the merchant's buyback list. Every sale to a merchant appends a slot (newest last; Blizzard's
-- MerchantFrame reads the last sold item at index GetNumBuybackItems(), Mainline MerchantFrame.lua:416-417), with the
-- item, the stack size and the price the merchant paid for the stack (what buying it back costs). The list is diffed
-- on every MERCHANT_UPDATE as a multiset of (itemID, qty, price): a new slot is a sale. A slot that disappears is a
-- buyback only when our post-hook on BuybackItem saw that slot bought; otherwise it is the list's overflow (it keeps
-- the newest 12) and means nothing. The first read at MERCHANT_SHOW (or after a /reload) is a baseline: items sold
-- earlier in the session are already recorded or were never ours to see.
--
-- The purse closes the diff's blind spot (D-099). Once the list is full, a sale whose stack matches the slot it pushes
-- out leaves the multiset unchanged (12 stacks of 20 cod, sell a 13th: still 12 stacks of 20 cod). So while a merchant
-- is open the purse is watched too (PLAYER_MONEY, GetMoney): `gain` sums every rise, `logged` the prices of the sales
-- the diff recorded. SETTLE_DELAY after the last of either (and at MERCHANT_CLOSED) the list is diffed once more and
-- gain - logged is settled: when it is a positive whole multiple k of the newest slot's price and the list is full, k
-- more sales of that slot are recorded (the newest slot is always the latest sale). A remainder that fits nothing is
-- dropped; a shortfall (a sale seen before its money) carries to the next settle.
--
-- house: the AH house the selling character's stock belongs to (ADR 0006 section 1): the last house this character
-- was confidently at while trading (Ledger.NoteHouse), else House.Detect() here. A role, never a name.
--
-- Writes WuweiDB.ledger rows only (and WuweiDB.charHouse via Ledger). Never calls a protected function: no selling,
-- no buying back, no merchant API beyond the read-only buyback getters and GetMoney.
local _, ns = ...

local pairs, ipairs, type = pairs, ipairs, type
local hooksecurefunc = hooksecurefunc

local MerchantLog = {}
ns.MerchantLog = MerchantLog

MerchantLog.BUYBACK_TTL = 30 -- s: a BuybackItem click whose slot never disappears (refused: no money) expires
MerchantLog.BUYBACK_MAX = 12 -- slots the list keeps (BUYBACK_ITEMS_PER_PAGE, Mainline MerchantFrame.lua:2)
MerchantLog.SETTLE_DELAY = 1 -- s after the last purse rise or recorded sale before gain and logged are settled
MerchantLog.SETTLE_MAX = 40  -- most unseen sales one settle may add (two bags of stacks); more is not a sale spree

local snap      -- array of { id, qty, price } as last read, or nil while no merchant is open
local pending = {} -- buybacks clicked, awaiting their slot's disappearance: { key, id, qty, price, at }
local money       -- GetMoney() at the last read while a merchant is open
local gain, logged = 0, 0 -- since the last settle: copper the purse rose by; copper of the sales the diff recorded
local gen = 0     -- settle generation: a newer schedule (or Open/Close) voids an older timer

local function Key(s) return s.id .. ":" .. s.qty .. ":" .. s.price end

-- The buyback list now: array of { id, qty, price }; slots without an item id or a usable price/qty are skipped
-- (an uncached slot must not read as a sale and then as a buyback).
function MerchantLog.Read()
  local n = type(GetNumBuybackItems) == "function" and GetNumBuybackItems() or 0
  local getID = C_MerchantFrame and C_MerchantFrame.GetBuybackItemID
  local out = {}
  if type(n) ~= "number" or not getID or type(GetBuybackItemInfo) ~= "function" then return out end
  for i = 1, n do
    local ok, id = pcall(getID, i)
    local ok2, _, _, price, qty = pcall(GetBuybackItemInfo, i)
    if ok and ok2 and type(id) == "number" and id > 0 and type(price) == "number" and price > 0
      and type(qty) == "number" and qty > 0 then
      out[#out + 1] = { id = id, qty = qty, price = price, slot = i }
    end
  end
  return out
end

local function Count(list)
  local c = {}
  for _, s in ipairs(list) do local k = Key(s) c[k] = (c[k] or 0) + 1 end
  return c
end

local function House()
  return ns.Ledger.CharHouse() or (ns.House.Detect())
end

local function Record(kind, s)
  return ns.Ledger.Add(kind, s.id, s.qty, s.price / s.qty, "MERCHANT", { total = s.price, house = House() })
end

local function Money()
  local m = type(GetMoney) == "function" and GetMoney() or nil
  return type(m) == "number" and m or nil
end

local function Schedule()
  gen = gen + 1
  local g, T = gen, _G.C_Timer
  if T and T.After then T.After(MerchantLog.SETTLE_DELAY, function() if g == gen then MerchantLog.Settle() end end) end
end

-- Diff the list against the last read: returns sales, buybacks (arrays of { id, qty, price }) and records them.
function MerchantLog.Update()
  local cur = MerchantLog.Read()
  if not snap then snap = cur return {}, {} end
  local before, after = Count(snap), Count(cur)
  local sales, backs = {}, {}
  local now = GetTime()
  for i = #pending, 1, -1 do
    if now - pending[i].at > MerchantLog.BUYBACK_TTL then table.remove(pending, i) end
  end
  for k, n in pairs(before) do
    local gone = n - (after[k] or 0)
    for _ = 1, gone do
      for i, p in ipairs(pending) do -- only a slot we saw bought back is a buyback; the rest is overflow
        if p.key == k then
          backs[#backs + 1] = p
          table.remove(pending, i)
          break
        end
      end
    end
  end
  local seen = {}
  for _, s in ipairs(cur) do -- new slots, in list order (oldest sale first)
    local k = Key(s)
    seen[k] = (seen[k] or 0) + 1
    if seen[k] > (before[k] or 0) then sales[#sales + 1] = s end
  end
  snap = cur
  for _, s in ipairs(sales) do Record("vendor", s) logged = logged + s.price end
  for _, s in ipairs(backs) do Record("buyback", s) end
  if #sales > 0 then Schedule() end
  return sales, backs
end

-- PLAYER_MONEY while a merchant is open: add any rise to `gain` (spending, repairs and buybacks only lower it).
function MerchantLog.OnMoney()
  if not snap then return end
  local m = Money()
  if not m then return end
  if money and m > money then gain = gain + (m - money) Schedule() end
  money = m
end

-- Diff once more, then book the purse's unexplained rise as unseen sales of the newest slot (see the header).
-- Returns the slots it added (one entry per sale).
function MerchantLog.Settle()
  if not snap then return {} end
  MerchantLog.Update()
  local u = gain - logged
  gain, logged = 0, u < 0 and -u or 0
  local n = type(GetNumBuybackItems) == "function" and GetNumBuybackItems() or 0
  local new = snap[#snap]
  local out = {}
  if u <= 0 or type(n) ~= "number" or n < MerchantLog.BUYBACK_MAX or not new or new.slot ~= n
    or u % new.price ~= 0 or u / new.price > MerchantLog.SETTLE_MAX then return out end
  for _ = 1, u / new.price do Record("vendor", new) out[#out + 1] = new end
  return out
end

function MerchantLog.Open()
  snap, pending = MerchantLog.Read(), {}
  money, gain, logged, gen = Money(), 0, 0, gen + 1
end

function MerchantLog.Close()
  if snap then MerchantLog.Settle() end
  snap, pending, money, gain, logged, gen = nil, {}, nil, 0, 0, gen + 1
end

-- BuybackItem post-hook: remember which slot was bought back (read from our last snapshot, which is what the
-- player saw when clicking; the live list may already have changed).
function MerchantLog.OnBuyback(index)
  if not snap or type(index) ~= "number" then return end
  for _, s in ipairs(snap) do
    if s.slot == index then
      pending[#pending + 1] = { key = Key(s), id = s.id, qty = s.qty, price = s.price, at = GetTime() }
      return
    end
  end
end

function MerchantLog.Init()
  if MerchantLog.frame then return end
  local f = CreateFrame("Frame")
  f:RegisterEvent("MERCHANT_SHOW")
  f:RegisterEvent("MERCHANT_UPDATE")
  f:RegisterEvent("MERCHANT_CLOSED")
  f:RegisterEvent("PLAYER_MONEY")
  f:SetScript("OnEvent", function(_, event)
    if not ns.db then return end
    if event == "MERCHANT_SHOW" then MerchantLog.Open()
    elseif event == "MERCHANT_UPDATE" then MerchantLog.Update()
    elseif event == "PLAYER_MONEY" then MerchantLog.OnMoney()
    elseif event == "MERCHANT_CLOSED" then MerchantLog.Close() end
  end)
  if type(BuybackItem) == "function" then hooksecurefunc("BuybackItem", MerchantLog.OnBuyback) end
  MerchantLog.frame = f
end

-- Test seam
function MerchantLog.Reset() snap, pending, money, gain, logged, gen = nil, {}, nil, 0, 0, gen + 1 end

MerchantLog.Init()
