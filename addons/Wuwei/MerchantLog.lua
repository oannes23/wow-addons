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
-- house: the AH house the selling character's stock belongs to (ADR 0006 section 1): the last house this character
-- was confidently at while trading (Ledger.NoteHouse), else House.Detect() here. A role, never a name.
--
-- Writes WuweiDB.ledger rows only (and WuweiDB.charHouse via Ledger). Never calls a protected function: no selling,
-- no buying back, no merchant API beyond the read-only buyback getters.
local _, ns = ...

local pairs, ipairs, type = pairs, ipairs, type
local hooksecurefunc = hooksecurefunc

local MerchantLog = {}
ns.MerchantLog = MerchantLog

MerchantLog.BUYBACK_TTL = 30 -- s: a BuybackItem click whose slot never disappears (refused: no money) expires

local snap      -- array of { id, qty, price } as last read, or nil while no merchant is open
local pending = {} -- buybacks clicked, awaiting their slot's disappearance: { key, id, qty, price, at }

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
  for _, s in ipairs(sales) do Record("vendor", s) end
  for _, s in ipairs(backs) do Record("buyback", s) end
  return sales, backs
end

function MerchantLog.Open() snap = MerchantLog.Read() pending = {} end

function MerchantLog.Close()
  if snap then MerchantLog.Update() end
  snap, pending = nil, {}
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
  f:SetScript("OnEvent", function(_, event)
    if not ns.db then return end
    if event == "MERCHANT_SHOW" then MerchantLog.Open()
    elseif event == "MERCHANT_UPDATE" then MerchantLog.Update()
    else MerchantLog.Close() end
  end)
  if type(BuybackItem) == "function" then hooksecurefunc("BuybackItem", MerchantLog.OnBuyback) end
  MerchantLog.frame = f
end

-- Test seam
function MerchantLog.Reset() snap, pending = nil, {} end

MerchantLog.Init()
