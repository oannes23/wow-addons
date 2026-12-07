-- What you own and what it's worth: bag scan and triage verdicts (D-005), bank/mail/auction snapshots and net worth
-- (D-006). Verdict, Tag and ValueParts are pure; the Scan*/Read* functions read the client.
local _, ns = ...

local type, pairs, ipairs, max, min, sort, pcall, ceil = type, pairs, ipairs, math.max, math.min, table.sort, pcall, math.ceil
local Value = ns.Value
local Num, Str, Bool = Value.Num, Value.Str, Value.Bool

local Inventory = {}
ns.Inventory = Inventory

Inventory.BAGS = { 0, 1, 2, 3, 4, 5 } -- Enum.BagIndex Backpack .. Bag_4, ReagentBag
Inventory.BANK_TABS = { 6, 7, 8, 9, 10, 11, 12, 13, 14 } -- CharacterBankTab_1..9 (fallback when C_Bank can't list them)
Inventory.PARTS = { "bags", "bank", "mail", "auctions" }
Inventory.BAG_SET = {}
for _, b in ipairs(Inventory.BAGS) do Inventory.BAG_SET[b] = true end
Inventory.MAIL_ATTACHMENTS = 16 -- ATTACHMENTS_MAX_RECEIVE (Blizzard_MailFrame/MailFrame.lua:7)
Inventory.MAX_LISTING = 86400 -- the longest listing on Forever is 24 h: an older auction snapshot has nothing live left
local CONSUMABLE, PROJECTILE = 0, 6 -- Enum.ItemClass

-- ---------------------------------------------------------------------------------------------------------------
-- Pure

local BreakEven

-- One exit verdict for n units, all bound or all unbound. ctx.p: what-if sell-through per house (Value.Exit).
local function Judge(id, n, bound, r, ctx)
  local total, e = Value.Exit(id, n, { deSkill = ctx.deSkill, bound = bound, houses = ctx.houses, noVendor = r.noVendor,
                                       p = ctx.p })
  local v = { value = total, deNote = e.deNote, deHouse = e.deHouse, ahUnits = 0, n = n }
  if total <= 0 then
    v.kind, v.why = "keep", "novalue"
    return v
  end
  local floorTotal = n * e.floor
  if e.kind == "ah" and total - floorTotal < max(Value.MIN_GAIN, Value.MIN_PCT * floorTotal) then
    if floorTotal > 0 then
      v.kind, v.house, v.value = e.floorKind, e.floorHouse, floorTotal -- the AH isn't worth the trip for this stack
    else
      v.kind, v.why, v.value = "keep", "cheap", 0 -- nothing else buys it and the AH gain is under the minimum
    end
  else
    v.kind, v.house = e.kind, e.house
    if e.kind == "ah" then v.ahUnits = e.ahUnits end
  end
  if v.kind == "de" then v.deNote = nil end
  if v.kind ~= "ah" and not bound and not ctx.p then v.be, v.beHouse, v.beNow = BreakEven(id, n, r, ctx) end
  return v
end

-- The lowest sell-through at which the AH would win for these n unbound units (D-010): per house, bisect the what-if
-- sell-through between the house's own and Value.BE_MAX (the verdict only gets better as it rises). Returns
-- p (rounded up to a whole percent), house, the house's current sell-through; nil when no house gets there.
BreakEven = function(id, n, r, ctx)
  local it = Value.Facts(id)
  if not (it and it.h) then return nil end
  local best, bestH, bestNow
  for _, h in ipairs(ctx.houses or (ns.VALUES and ns.VALUES.houses) or Value.HOUSES) do
    local x = it.h[h]
    local now = Value.SellThrough(h)
    local function Wins(p)
      local w = Judge(id, n, false, r, { deSkill = ctx.deSkill, houses = ctx.houses, p = { [h] = p } })
      return w.kind == "ah" and w.house == h
    end
    if x and x.s and now < Value.BE_MAX and Wins(Value.BE_MAX) then
      local lo, hi = now, Value.BE_MAX
      for _ = 1, 12 do
        local mid = (lo + hi) / 2
        if Wins(mid) then hi = mid else lo = mid end
      end
      local p = ceil(hi * 100 - 1e-6) / 100
      if not best or p < best then best, bestH, bestNow = p, h, now end
    end
  end
  return best, bestH, bestNow
end

-- The verdict for `r` = { n, b (bound units), quest, polestar, consumable, upgrade, empty, noVendor } of item `id`.
-- ctx = { deSkill, houses, keep = { [id] = true | false } }. Returns { kind = "ah" | "de" | "vendor" | "keep", why,
-- house, value, ahUnits, deNote, delta, n }. A stack that is partly soulbound gets the verdict of its unbound units,
-- and `bound` = the verdict of its bound ones (D-005): bound slots are tagged by that.
function Inventory.Verdict(id, r, ctx)
  ctx = ctx or {}
  local pin = ctx.keep and ctx.keep[id]
  if pin == true then return { kind = "keep", why = "pinned", value = 0 } end
  if r.quest then return { kind = "keep", why = "quest", value = 0 } end
  if r.polestar then return { kind = "keep", why = "polestar", value = 0 } end -- D-013: beats AH/DE/vendor and `triage`
  if pin ~= false then
    if r.consumable then return { kind = "keep", why = "consumable", value = 0 } end
    if r.upgrade then return { kind = "keep", why = "upgrade", delta = r.upgrade, empty = r.empty, value = 0 } end
  end
  local b = min(r.b or 0, r.n)
  if b > 0 and b < r.n then
    local v = Judge(id, r.n - b, false, r, ctx)
    v.bound = Judge(id, b, true, r, ctx)
    return v
  end
  return Judge(id, r.n, b > 0, r, ctx)
end

-- Copper of a verdict, its bound part included.
function Inventory.VerdictValue(v)
  if not v then return 0 end
  return (v.value or 0) + (v.bound and v.bound.value or 0)
end

-- Bag-slot tag text and colour for a verdict.
Inventory.TAGS = {
  ah = { "AH", "ffffd200" }, bw = { "BW", "ffff8040" }, de = { "DE", "ffc080ff" }, vendor = { "V", "ffa0a0a0" },
  keep = { "K", "ff40e060" },
}
function Inventory.Tag(v)
  if not v then return nil end
  local key = v.kind
  if key == "ah" and v.house == 117 then key = "bw" end
  local t = Inventory.TAGS[key]
  if not t then return nil end
  if v.be then return t[1] .. "*", t[2] end -- the AH would win at a reachable sell-through (D-010)
  return t[1], t[2]
end

-- Value of every part's holdings (D-006): each item's units across parts share one demand cap; the value is split
-- by share. counts[part] = { [id] = { n, b } }. Returns { [part] = copper }, total.
function Inventory.ValueParts(counts, ctx)
  ctx = ctx or {}
  local per = {} -- [id] = { u = { [part] = n }, b = { [part] = n }, U, B }
  for part, items in pairs(counts) do
    for id, c in pairs(items) do
      if type(id) == "number" and type(c) == "table" and type(c[1]) == "number" then
        local p = per[id] or { u = {}, b = {}, U = 0, B = 0 }
        local b = math.min(c[1], c[2] or 0)
        p.u[part], p.b[part] = (p.u[part] or 0) + c[1] - b, (p.b[part] or 0) + b
        p.U, p.B = p.U + c[1] - b, p.B + b
        per[id] = p
      end
    end
  end
  local out, total = {}, 0
  for part in pairs(counts) do out[part] = 0 end
  for id, p in pairs(per) do
    for _, side in ipairs({ { p.U, p.u, false }, { p.B, p.b, true } }) do
      local q, share, bound = side[1], side[2], side[3]
      if q > 0 then
        local v = Value.Exit(id, q, { deSkill = ctx.deSkill, bound = bound, houses = ctx.houses })
        for part, n in pairs(share) do
          if n > 0 then out[part] = out[part] + v * n / q end
        end
        total = total + v
      end
    end
  end
  return out, total
end

-- Live owned auctions of a record (rec.auctions[house] = { at, rows = { { id, n, expiresAt } } }): rows not yet past
-- their expiry, from snapshots at most MAX_LISTING old (D-006). Returns { [id] = { n, 0 } }, the oldest snapshot used.
function Inventory.LiveAuctions(auctions, now)
  local counts, oldest = {}, nil
  if type(auctions) ~= "table" then return counts, nil end
  for _, snap in pairs(auctions) do
    if type(snap) == "table" and type(snap.at) == "number" and type(snap.rows) == "table"
      and (not now or now - snap.at <= Inventory.MAX_LISTING) then
      oldest = oldest and min(oldest, snap.at) or snap.at
      for _, row in ipairs(snap.rows) do
        local id, n, exp = row[1], row[2], row[3]
        if type(id) == "number" and type(n) == "number" and n > 0 and not (now and type(exp) == "number" and exp <= now) then
          local c = counts[id] or { 0, 0 }
          c[1] = c[1] + n
          counts[id] = c
        end
      end
    end
  end
  return counts, oldest
end

-- Adds a record's holdings to counts (part keys prefixed by `pre`) and its COD mails to cods. Returns its cash.
local function Holdings(rec, now, pre, counts, cods)
  for _, part in ipairs({ "bags", "bank", "mail" }) do counts[pre .. part] = type(rec[part]) == "table" and rec[part] or {} end
  counts[pre .. "auctions"] = Inventory.LiveAuctions(rec.auctions, now)
  if type(rec.mailCODs) == "table" then
    for k, m in ipairs(rec.mailCODs) do
      if type(m) == "table" and type(m.items) == "table" then
        local key = pre .. "cod" .. k
        counts[key] = m.items
        cods[#cods + 1] = { key = key, cod = m.cod or 0 }
      end
    end
  end
  return (rec.money or 0) + (rec.mailMoney or 0)
end

-- A COD mail is worth its items less the charge, never less than nothing (you can leave it unpaid).
local function CODValue(vals, cods)
  local t = 0
  for _, c in ipairs(cods) do t = t + max(0, (vals[c.key] or 0) - c.cod) end
  return t
end

-- Net worth of a character record (SPEC data model). Returns total, parts { money, bags, bank, mail, auctions }.
function Inventory.Worth(rec, ctx, now)
  local counts, cods = {}, {}
  Holdings(rec, now, "", counts, cods)
  local vals = Inventory.ValueParts(counts, ctx)
  local parts = { money = rec.money or 0, bags = vals.bags or 0, bank = vals.bank or 0, auctions = vals.auctions or 0,
                  mail = (vals.mail or 0) + (rec.mailMoney or 0) + CODValue(vals, cods) }
  local total = 0
  for _, k in ipairs({ "money", "bags", "bank", "mail", "auctions" }) do total = total + parts[k] end
  return total, parts
end

-- Every character plus the account bank as one holding (D-006): each item's units share one demand cap across all of
-- them, and disenchant values use the best enchanter's skill among them (any of them can be mailed the item).
function Inventory.Grand(chars, accountBank, ctx, now)
  ctx = ctx or {}
  local counts, cods, cash, best, k = {}, {}, 0, nil, 0
  local keys = {}
  for key, rec in pairs(chars or {}) do
    if type(rec) == "table" then keys[#keys + 1] = key end
  end
  sort(keys)
  for _, key in ipairs(keys) do
    local rec = chars[key]
    k = k + 1
    cash = cash + Holdings(rec, now, "c" .. k .. ":", counts, cods)
    if type(rec.de) == "number" and (not best or rec.de > best) then best = rec.de end
  end
  if type(accountBank) == "table" then counts.account = accountBank end
  local vals, items = Inventory.ValueParts(counts, { deSkill = best, houses = ctx.houses })
  local codKeys = {}
  for _, c in ipairs(cods) do codKeys[c.key] = true end
  for part, v in pairs(vals) do
    if codKeys[part] then items = items - v end -- added back below, net of the charge
  end
  return cash + items + CODValue(vals, cods), best
end

-- Rows for the Bags tab: one per item, biggest value first (keep rows last, by name).
function Inventory.Rows(items, verdicts)
  local rows = {}
  for id, r in pairs(items) do rows[#rows + 1] = { id = id, r = r, v = verdicts[id] } end
  sort(rows, function(x, y)
    local kx, ky = x.v and x.v.kind == "keep", y.v and y.v.kind == "keep"
    if kx ~= ky then return ky end
    local vx, vy = Inventory.VerdictValue(x.v), Inventory.VerdictValue(y.v)
    if vx ~= vy then return vx > vy end
    return x.id < y.id
  end)
  return rows
end

-- ---------------------------------------------------------------------------------------------------------------
-- Client reads

-- Adds container `bag` to out[id] = { n, b, quest, link, name, noVendor }; slots[bag][slot] = id and
-- bound[bag][slot] = true (soulbound slot) when given.
function Inventory.ReadContainer(bag, out, slots, bound)
  if not (C_Container and C_Container.GetContainerNumSlots) then return end
  local ok, size = pcall(C_Container.GetContainerNumSlots, bag)
  size = ok and Num(size) or 0
  for slot = 1, size do
    local ok2, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
    if ok2 and type(info) == "table" then
      local id, count = Num(info.itemID), Num(info.stackCount)
      if id and count and count > 0 then
        local r = out[id] or { n = 0, b = 0 }
        r.n = r.n + count
        if Bool(info.isBound) then r.b = r.b + count end
        r.link = r.link or Str(info.hyperlink)
        r.name = r.name or Str(info.itemName)
        if Bool(info.hasNoValue) then r.noVendor = true end
        if slots then
          local okq, q = pcall(C_Container.GetContainerItemQuestInfo, bag, slot)
          if okq and type(q) == "table" and (Bool(q.isQuestItem) or Num(q.questID)) then r.quest = true end
          slots[bag] = slots[bag] or {}
          slots[bag][slot] = id
          if bound and Bool(info.isBound) then
            bound[bag] = bound[bag] or {}
            bound[bag][slot] = true
          end
        end
        out[id] = r
      end
    end
  end
end

-- Class facts and the upgrade check for a bag item (impure). A consumable is kept only when you can use it (D-005);
-- the usability and upgrade checks run only for consumables and gear.
local function Enrich(id, r)
  if ns.Polestar and ns.Polestar.Needed(id) then r.polestar = true end -- a quest still asks for it (D-013)
  local equipLoc, classID
  if C_Item and C_Item.GetItemInfoInstant then
    local ok, _, _, _, loc, _, cls = pcall(C_Item.GetItemInfoInstant, id)
    if ok then equipLoc, classID = Str(loc), Num(cls) end
  end
  local Gear = ns.Gear
  if classID == CONSUMABLE or classID == PROJECTILE then
    r.consumable = not Gear or Gear.CanUse(id) ~= false
  end
  if Gear and equipLoc and Gear.SLOTS[equipLoc] then
    r.upgrade, r.empty = Gear.Check(id, r.link, Gear.CanUse(id))
  end
end

-- Full bag scan: ns.bag = { items, slots, bound, verdicts, rows, at }. One per bag event: Carried and the tags read it.
function Inventory.ScanBags(ctx)
  local items, slots, bound = {}, {}, {}
  for _, bag in ipairs(Inventory.BAGS) do Inventory.ReadContainer(bag, items, slots, bound) end
  if ns.Gear and ns.Gear.ResetWorn then ns.Gear.ResetWorn() end -- what you wear is read once per scan
  local verdicts = {}
  for id, r in pairs(items) do
    Enrich(id, r)
    verdicts[id] = Inventory.Verdict(id, r, ctx)
  end
  ns.bag = { items = items, slots = slots, bound = bound, verdicts = verdicts, rows = Inventory.Rows(items, verdicts),
             at = GetServerTime and GetServerTime() or 0 }
  return ns.bag
end

-- { [id] = { n, b } } for storage.
function Inventory.Counts(items)
  local out = {}
  for id, r in pairs(items) do out[id] = { r.n, r.b or 0 } end
  return out
end

-- Item counts you carry and wear (for earnings, D-007), from a bag scan: bag contents, equipped items and the bags
-- themselves (C_Container.ContainerIDToInventoryID; equipping a bag is not a loss). { [id] = n }, bound ignored.
function Inventory.Carried(bag)
  local out = {}
  for id, r in pairs(bag and bag["items"] or {}) do out[id] = r.n end
  local function Add(id)
    id = Num(id)
    if id then out[id] = (out[id] or 0) + 1 end
  end
  if ItemLocation and C_Item and C_Item.DoesItemExist then
    for slot = 1, 19 do
      local ok, loc = pcall(ItemLocation.CreateFromEquipmentSlot, ItemLocation, slot)
      if ok and loc then
        local ok2, exists = pcall(C_Item.DoesItemExist, loc)
        if ok2 and Bool(exists) then
          local ok3, id = pcall(C_Item.GetItemID, loc)
          if ok3 then Add(id) end
        end
      end
    end
  end
  if C_Container and C_Container.ContainerIDToInventoryID and GetInventoryItemID then
    for b = 1, #Inventory.BAGS - 1 do
      local ok, inv = pcall(C_Container.ContainerIDToInventoryID, Inventory.BAGS[b + 1])
      inv = ok and Num(inv)
      if inv and inv > 19 then -- never an equipment slot counted above
        local ok2, id = pcall(GetInventoryItemID, "player", inv)
        if ok2 then Add(id) end
      end
    end
  end
  return out
end

-- Bank containers of a bank type (C_Bank tab IDs; the CharacterBankTab range as a fallback for the character bank).
function Inventory.BankContainers(bankType, fallback)
  if C_Bank and C_Bank.FetchPurchasedBankTabIDs and bankType then
    local ok, ids = pcall(C_Bank.FetchPurchasedBankTabIDs, bankType)
    if ok and type(ids) == "table" then
      local out = {}
      for _, id in ipairs(ids) do
        id = Num(id)
        if id then out[#out + 1] = id end
      end
      return out
    end
  end
  return fallback or {}
end

-- Bank snapshot: character bank counts, and the account bank when viewable. Returns charCounts, accountCounts|nil.
function Inventory.ReadBank()
  local BT = Enum and Enum.BankType
  local items = {}
  for _, bag in ipairs(Inventory.BankContainers(BT and BT.Character, Inventory.BANK_TABS)) do Inventory.ReadContainer(bag, items) end
  local acct
  if BT and BT.Account and C_Bank and C_Bank.CanViewBank then
    local ok, can = pcall(C_Bank.CanViewBank, BT.Account)
    if ok and Bool(can) then
      local a = {}
      for _, bag in ipairs(Inventory.BankContainers(BT.Account)) do Inventory.ReadContainer(bag, a) end
      acct = Inventory.Counts(a)
    end
  end
  return Inventory.Counts(items), acct
end

-- Mailbox snapshot: counts (mail without a COD charge), money, COD mails { { items, cod } }, partial (more mail than
-- the client shows). Currency attachments are not items (GetInboxItem 7th return, Blizzard_MailFrame/MailFrame.lua).
function Inventory.ReadMail()
  local counts, money, cods = {}, 0, {}
  if not (GetInboxNumItems and GetInboxHeaderInfo) then return counts, 0, cods, true end
  local ok, shown, total = pcall(GetInboxNumItems)
  shown, total = ok and Num(shown) or 0, ok and Num(total) or 0
  for i = 1, shown do
    local okh, _, _, _, _, m, c, _, itemCount = pcall(GetInboxHeaderInfo, i)
    if okh then
      money = money + (Num(m) or 0)
      local charge = Num(c) or 0
      local into = counts
      if charge > 0 then
        into = {}
        cods[#cods + 1] = { items = into, cod = charge }
      end
      if (Num(itemCount) or 0) > 0 and GetInboxItem then
        for a = 1, Inventory.MAIL_ATTACHMENTS do
          local oki, _, id, _, count, _, _, isCurrency = pcall(GetInboxItem, i, a)
          id, count = oki and Num(id), oki and Num(count)
          if id and count and count > 0 and Bool(isCurrency) == false then
            local r = into[id] or { 0, 0 }
            r[1] = r[1] + count
            into[id] = r
          end
        end
      end
    end
  end
  return counts, money, cods, total > shown
end

-- Live owned auctions at the open auction house: rows { id, n, expiresAt } (D-006). Sold rows are left out: their
-- money is in your mail or your purse already. Read only what Blizzard's UI or another addon loaded (no query, D-008).
-- Returns rows and the raw list length, or nil without the API.
function Inventory.ReadAuctions(now)
  if not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetOwnedAuctionInfo) then return nil end
  local ok, n = pcall(C_AuctionHouse.GetNumOwnedAuctions)
  n = ok and Num(n) or 0
  local active = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Active or 0
  local rows = {}
  for i = 1, n do
    local ok2, a = pcall(C_AuctionHouse.GetOwnedAuctionInfo, i)
    if ok2 and type(a) == "table" and Num(a.status) == active then
      local key = type(a.itemKey) == "table" and a.itemKey
      local id, q = key and Num(key.itemID), Num(a.quantity)
      if id and q and q > 0 then
        local left = Num(a.timeLeftSeconds)
        rows[#rows + 1] = { id, q, (now or 0) + ((left and left > 0) and left or Inventory.MAX_LISTING) }
      end
    end
  end
  return rows, n
end
