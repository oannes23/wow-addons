-- Inventory snapshot (SPEC D-102): what a bank alt actually holds, so the pipeline can take quantities from observation
-- and cost basis from the ledger. Ledger-derived stock (buys - sales - merchant sales) drifts: items vendored before
-- 0.22, gifts, moves to other characters and mail left in the inbox are invisible to it.
--
-- WuweiDB.inventory = {
--   chars = { [UnitGUID] = { v, role = "bank", house, ts, why,
--                            bags = { ts, items = { [itemID] = qty } },
--                            bank = { ts, items },              -- last bank visit (only changes at the bank)
--                            mail = { ts, items, partial },    -- last mailbox visit (attachments, COD mail skipped)
--                            money = { c, ts } } },            -- D-104: gold on hand (GetMoney), copper
--   account = { ts, items } }                                     -- the account (warband) bank, if viewable
-- Keyed by GUID like WuweiDB.roles; the pipeline re-keys by role and house and never writes the GUID out.
--
-- When: login and logout (bags), BAG_UPDATE_DELAYED debounced by DEBOUNCE s, bank and mailbox open (debounced) and
-- close (at once, only if a change is still pending). Bank alts only (D-081: inventory belongs to the trading
-- character). Each part carries its own scan time: the bank can only change at the bank, but mail arrives while the
-- character is away, so the mail part's age is the one that matters.
--
-- Reads only: C_Container, C_Bank tab lists, the inbox getters, GetMoney. Writes only WuweiDB.inventory. No item is moved.
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, format = type, pairs, ipairs, pcall, string.format

local Inventory = {}
ns.Inventory = Inventory

Inventory.VERSION = 1
Inventory.DEBOUNCE = 2     -- s after the last bag, bank or inbox change before one rescan
Inventory.BAGS_LAST = 5    -- fallback for NUM_TOTAL_EQUIPPED_BAG_SLOTS (4 bags + the reagent bag)
Inventory.MAIL_ATTACH = 16 -- fallback for ATTACHMENTS_MAX_RECEIVE (Blizzard_MailFrame/MailFrame.lua:7)
Inventory.BANK_TABS = 9    -- fallback when C_Bank can't list the tabs: Enum.BagIndex.CharacterBankTab_1..9

local at = { bank = false, mail = false } -- which frames are open: their contents are readable only then
local gen = 0         -- debounce generation: a newer schedule or a scan voids an older timer
local pending = false -- a change was seen since the last scan

-- P-017: the secret test comes first. The inbox getters are undocumented (P-009), so everything goes through here.
local function Num(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) ~= "number" or v ~= v then return nil end
  return v
end

local function Now()
  if type(GetServerTime) == "function" then return GetServerTime() end
  return time()
end

local function Add(items, id, n)
  id, n = Num(id), Num(n)
  if id and n and id > 0 and n > 0 then items[id] = (items[id] or 0) + n end
end

-- Count one container into items; returns its slot count (0: absent or unreadable).
local function ScanBag(items, bag)
  local C = C_Container
  local ok, slots = pcall(C.GetContainerNumSlots, bag)
  slots = ok and Num(slots) or 0
  for slot = 1, slots do
    local ok2, info = pcall(C.GetContainerItemInfo, bag, slot)
    if ok2 and type(info) == "table" then Add(items, info.itemID, info.stackCount) end
  end
  return slots
end

-- D-125: copies of id worn in the 19 gear slots or sitting in an equipped bag slot. C_Item.GetItemCount counts them as
-- held, but they can't be posted or mailed (a bank alt's own Runecloth Reagent Bag read as one to sell).
Inventory.GEAR_SLOTS = 19
function Inventory.Equipped(id)
  local GI = GetInventoryItemID
  if type(GI) ~= "function" or not Num(id) then return 0 end
  local n = 0
  local function At(inv)
    local ok, v = pcall(GI, "player", inv)
    if ok and Num(v) == id then n = n + 1 end
  end
  for inv = 1, Inventory.GEAR_SLOTS do At(inv) end
  local C = C_Container
  if C and C.ContainerIDToInventoryID then
    for bag = 1, Num(NUM_TOTAL_EQUIPPED_BAG_SLOTS) or Inventory.BAGS_LAST do
      local ok, inv = pcall(C.ContainerIDToInventoryID, bag)
      inv = ok and Num(inv)
      if inv then At(inv) end
    end
  end
  return n
end

-- D-125: units of id in this character's bags that can be posted or mailed: GetItemCount(id, false) less the equipped
-- copies, never below 0. nil when GetItemCount is missing. The equipped scan runs only when the count is above 0.
function Inventory.BagCount(id)
  local CI = C_Item
  if not (CI and CI.GetItemCount) then return nil end
  local ok, n = pcall(CI.GetItemCount, id, false)
  n = ok and Num(n) or nil
  if not n then return nil end
  if n > 0 then n = math.max(0, n - Inventory.Equipped(id)) end
  return n
end

local function HaveContainer()
  return C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo and true or false
end

-- Backpack and equipped bags (0 .. NUM_TOTAL_EQUIPPED_BAG_SLOTS). The keyring (-1 on Forever) is left out.
function Inventory.ReadBags()
  if not HaveContainer() then return nil end
  local items, last = {}, Num(NUM_TOTAL_EQUIPPED_BAG_SLOTS) or Inventory.BAGS_LAST
  for bag = 0, last do ScanBag(items, bag) end
  return items
end

-- The bag indices of a bank type's purchased tabs: what the Camelot bank frame itself reads
-- (C_Bank.FetchPurchasedBankTabData(bankType)[i].ID, Blizzard_UIPanels_Game/Camelot/BankFrame.lua:91).
local function BankTabs(bankType, first)
  local CB = C_Bank
  if CB and CB.FetchPurchasedBankTabData and bankType ~= nil then
    local ok, tabs = pcall(CB.FetchPurchasedBankTabData, bankType)
    if ok and type(tabs) == "table" then
      local out = {}
      for _, t in ipairs(tabs) do
        local id = type(t) == "table" and Num(t.ID)
        if id then out[#out + 1] = id end
      end
      return out
    end
  end
  local out = {}
  if Num(first) then for i = 0, Inventory.BANK_TABS - 1 do out[#out + 1] = first + i end end
  return out
end

-- kind: "character" | "account". Items, or nil when the bank can't be viewed or no tab has slots (away from the bank:
-- the last visit's counts stay).
function Inventory.ReadBank(kind)
  if not HaveContainer() then return nil end
  local B, BT = Enum and Enum.BagIndex or {}, Enum and Enum.BankType or {}
  local bankType = kind == "account" and BT.Account or BT.Character
  local first = kind == "account" and B.AccountBankTab_1 or B.CharacterBankTab_1
  if C_Bank and C_Bank.CanViewBank and bankType ~= nil then
    local ok, can = pcall(C_Bank.CanViewBank, bankType)
    if not (ok and can == true) then return nil end
  end
  local items, slots = {}, 0
  for _, bag in ipairs(BankTabs(bankType, first)) do slots = slots + ScanBag(items, bag) end
  return slots > 0 and items or nil
end

-- Inbox attachments: items, partial (the inbox holds more mail than the client shows). nil when unreadable.
-- GetInboxHeaderInfo returns ..., money (5), CODAmount (6), daysLeft (7), itemCount (8), ...; GetInboxItem returns
-- name, itemID, texture, count, ... (Blizzard_MailFrame/MailFrame.lua:340, :712). COD mail isn't ours until paid.
function Inventory.ReadMail()
  if type(GetInboxNumItems) ~= "function" or type(GetInboxHeaderInfo) ~= "function"
    or type(GetInboxItem) ~= "function" then return nil end
  local ok, shown, total = pcall(GetInboxNumItems)
  shown = ok and Num(shown) or nil
  if not shown then return nil end
  total = Num(total) or shown
  local items, maxA = {}, Num(ATTACHMENTS_MAX_RECEIVE) or Inventory.MAIL_ATTACH
  for i = 1, shown do
    local okh, _, _, _, _, _, cod, _, count = pcall(GetInboxHeaderInfo, i)
    cod, count = okh and Num(cod) or 0, okh and Num(count) or 0
    if count > 0 and cod == 0 then
      for a = 1, maxA do
        local oka, _, id, _, n = pcall(GetInboxItem, i, a)
        if oka then Add(items, id, n) end
      end
    end
  end
  return items, total > shown
end

-- D-104: gold on hand in copper, or nil (unreadable or secret).
function Inventory.ReadMoney()
  if type(GetMoney) ~= "function" then return nil end
  local ok, c = pcall(GetMoney)
  c = ok and Num(c) or nil
  return c and c >= 0 and c or nil
end

local function Store()
  local db = ns.db
  if type(db.inventory) ~= "table" then db.inventory = {} end
  local inv = db.inventory
  if type(inv.chars) ~= "table" then inv.chars = {} end
  return inv
end

function Inventory.Mine()
  local g = ns.Role and ns.Role.GUID()
  local inv = ns.db and ns.db.inventory
  local s = g and type(inv) == "table" and type(inv.chars) == "table" and inv.chars[g]
  return type(s) == "table" and s or nil
end

local function IsBank() return ns.db ~= nil and ns.Role ~= nil and ns.Role.Me() == "bank" end

-- One scan of everything readable now: bags always, the bank tabs while the bank is open, the inbox while the mailbox
-- is open. A part that can't be read keeps its last value and time.
function Inventory.Scan(why)
  gen, pending = gen + 1, false
  if not IsBank() then return nil end
  local g = ns.Role.GUID()
  if not g then return nil end
  local inv, now = Store(), Now()
  local s = inv.chars[g]
  if type(s) ~= "table" then s = {} inv.chars[g] = s end
  s.v, s.role = Inventory.VERSION, "bank"
  s.house = (ns.Ledger and ns.Ledger.CharHouse and ns.Ledger.CharHouse()) or s.house -- D-098: where it trades
  local bags = Inventory.ReadBags()
  if bags then s.bags = { ts = now, items = bags } end
  local c = Inventory.ReadMoney()
  if c then s.money = { c = c, ts = now } end
  if at.bank then
    local b = Inventory.ReadBank("character")
    if b then s.bank = { ts = now, items = b } end
    local a = Inventory.ReadBank("account")
    if a then inv.account = { ts = now, items = a } end
  end
  if at.mail then
    local m, partial = Inventory.ReadMail()
    if m then s.mail = { ts = now, items = m, partial = partial or nil } end
  end
  s.ts, s.why = now, why
  return s
end

-- Debounce: one scan DEBOUNCE s after the last change.
function Inventory.Schedule(why)
  if not IsBank() then return end
  why = why or "change"
  pending = true
  if not (C_Timer and C_Timer.After) then Inventory.Scan(why) return end
  gen = gen + 1
  local mine = gen
  C_Timer.After(Inventory.DEBOUNCE, function() if mine == gen then Inventory.Scan(why) end end)
end

-- A frame closes: scan at once if a change is still waiting (an item taken just before closing), then stop reading it.
local function Close(which)
  if at[which] and pending then Inventory.Scan(which) end
  at[which] = false
end

local function Open(which) at[which] = true Inventory.Schedule() end

----------------------------------------------------------------------------------------------------
-- /wuwei stock [item]
----------------------------------------------------------------------------------------------------
local function Age(ts)
  local now = Now()
  return ns.Plan.AgeText(type(ts) == "number" and math.max(0, now - ts) or nil)
end

local function Units(items)
  local kinds, units = 0, 0
  for _, n in pairs(items or {}) do kinds, units = kinds + 1, units + (Num(n) or 0) end
  return kinds, units
end

local PARTS = { "bags", "bank", "mail" }
local UNSEEN = { bags = "not scanned yet", bank = "not seen yet (open the bank)", mail = "not seen yet (open a mailbox)" }

function Inventory.Lines(id)
  if not IsBank() then return { L["stock: snapshots run on bank alts only (/wuwei role bank)"] } end
  local s = Inventory.Mine()
  if not s then return { L["stock: no snapshot yet (open your bags or /reload)"] } end
  local out = {}
  for _, k in ipairs(PARTS) do
    local p = s[k]
    if type(p) == "table" then
      if id then
        out[#out + 1] = format(L["stock %s: %d (%s ago)"], L[k], p.items and p.items[id] or 0, Age(p.ts))
      else
        local kinds, units = Units(p.items)
        out[#out + 1] = format(L["stock %s: %d items, %d units (%s ago)%s"], L[k], kinds, units, Age(p.ts),
          p.partial and L[" · inbox not fully shown"] or "")
      end
    else
      out[#out + 1] = format(L["stock %s: %s"], L[k], L[UNSEEN[k]])
    end
  end
  if not id then
    local m = type(s.money) == "table" and Num(s.money.c)
    out[#out + 1] = m and format(L["stock gold: %s (%s ago)"], ns.Plan.Money(m), Age(s.money.ts))
      or L["stock gold: not read yet"]
  end
  out[#out + 1] = s.house and format(L["stock house: %s (%s)"], ns.Plan.HouseName(s.house), tostring(s.house))
    or L["stock house: not known yet (buy or post here once)"]
  return out
end

function Inventory.Slash(rest)
  local id = tonumber((rest or ""):match("item:(%d+)") or (rest or ""):match("^%s*(%d+)%s*$") or "")
  if IsBank() then Inventory.Scan("slash") end
  local lines = Inventory.Lines(id)
  if id then table.insert(lines, 1, format("%s:", C_Item.GetItemNameByID(id) or ("item " .. id))) end
  return lines
end

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
local H = {}
-- 0.23.1: login schedules one scan (after the bags have loaded) and logout scans nothing. At PLAYER_LOGOUT the client
-- reads every bag as empty and GetMoney() as 0 [INGAME 2026-12-02, both bank alts], so a logout scan overwrote the
-- good counts with zeros (pitfall P-026). A change made in the last DEBOUNCE s before logging out is missed instead.
function H.PLAYER_ENTERING_WORLD() Inventory.Schedule("login") end
function H.PLAYER_LOGOUT() gen, pending = gen + 1, false end -- void a pending timer; read nothing
function H.BAG_UPDATE_DELAYED() Inventory.Schedule() end
function H.PLAYER_MONEY() Inventory.Schedule() end -- D-104: gold, debounced like the bags
function H.BANKFRAME_OPENED() Open("bank") end
function H.BANKFRAME_CLOSED() Close("bank") end
function H.PLAYERBANKSLOTS_CHANGED() if at.bank then Inventory.Schedule() end end
function H.BANK_TABS_CHANGED() if at.bank then Inventory.Schedule() end end
function H.MAIL_SHOW() Open("mail") end
function H.MAIL_INBOX_UPDATE() if at.mail then Inventory.Schedule() end end
function H.MAIL_CLOSED() Close("mail") end
-- The Mainline bank frame opens on the player-interaction event; BANKFRAME_OPENED is documented and still used by
-- Blizzard (EquipmentManager.lua), so both are heard and either one opens the bank.
local function Banker(t)
  local P = Enum and Enum.PlayerInteractionType
  return P and P.Banker ~= nil and t == P.Banker
end
function H.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(t) if Banker(t) then Open("bank") end end
function H.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(t) if Banker(t) then Close("bank") end end

function Inventory.Init()
  if Inventory.frame then return end
  local f = CreateFrame("Frame")
  for name in pairs(H) do f:RegisterEvent(name) end
  f:SetScript("OnEvent", function(_, event, ...)
    if ns.db and H[event] then
      local ok, err = pcall(H[event], ...)
      if not ok then Inventory.lastError = tostring(err) end
    end
  end)
  Inventory.frame = f
end

-- Test seam
function Inventory.Reset() at.bank, at.mail, gen, pending = false, false, gen + 1, false end
function Inventory.Open() return at.bank, at.mail end

Inventory.Init()
