-- Stock (SPEC D-119): "how many do I have", account-wide across the bank alts, from what Wuwei already records in game.
--   bags    this character's bags live (Inventory.BagCount: bags only, equipped copies left out, D-125) when it is a bank alt (or no bank alt is set),
--           the other bank alts' bag snapshots (D-102)
--   bank    every bank alt's last bank visit (D-102) plus the account bank snapshot
--   mail    every bank alt's last inbox read (D-102): AH returns and mail from the other alt wait here
--   listed  open auctions on any bank alt (WuweiDB.ledgerState.owned, D-083): not done, quantity left, not past expiry
--   returning  an auction past its expiry (still in the owned records) or booked expired/cancelled in the ledger, that
--           no inbox read of its bank alt has seen since: on its way back in the mail
--   transit items mailed to a bank alt (ledger `mail` rows, D-104 `attach`) after that alt's last inbox read
-- Pure but for the reads; never moves an item and writes nothing. Records only, never "absent = gone" (P-024).
local _, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, format, floor, tonumber = type, pairs, ipairs, pcall, string.format, math.floor, tonumber

local Stock = {}
ns.Stock = Stock

Stock.STALE = 12 * 3600     -- s: a counted snapshot older than this marks the total "as of"
Stock.TRANSIT_KEEP = 30 * 86400 -- s: mail older than this has been returned or deleted by the game
Stock.PARTS = { "bags", "bank", "mail", "listed", "returning", "transit" }

local function Num(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) ~= "number" or v ~= v or v < 0 then return nil end
  return v
end

local function DB() return ns.db end

-- The bank alts' snapshots: guid -> snapshot (D-102 shape).
local function Chars()
  local db = DB()
  local inv = db and type(db.inventory) == "table" and db.inventory
  return inv and type(inv.chars) == "table" and inv.chars or {}
end

local function IsBank(g)
  local db = DB()
  return db and type(db.roles) == "table" and db.roles[g] == "bank" or false
end

local function AnyBank() return ns.Role and ns.Role.AnyBank() or false end

-- The house a bank alt trades at: its D-098 record, else its snapshot's.
local function HouseOf(g, s)
  local db = DB()
  local h = db and type(db.charHouse) == "table" and Num(db.charHouse[g])
  return h or (type(s) == "table" and Num(s.house)) or nil
end

local function PartCount(p, id)
  if type(p) ~= "table" or type(p.items) ~= "table" then return 0, nil end
  return Num(p.items[id]) or 0, Num(p.ts)
end

local function LiveBags(id) return ns.Inventory.BagCount(id) end -- D-125: equipped copies are not stock

-- Ledger rows that put items in a bank alt's inbox, indexed by item: { [id] = { { ts, n, house, part } } }. part =
-- "transit" for a mail sent to a bank alt (D-104 `attach`, `toRole` = bank:<house>), "returning" for an expired or
-- cancelled auction (its items come back by mail to the alt that trades at that house). Rebuilt when the ledger grows
-- (Ledger.added counts rows written since load; the entry count stalls at the cap).
local index, indexKey
local function MailIndex()
  local entries = ns.Ledger and ns.Ledger.Entries() or {}
  local key = #entries .. ":" .. tostring(ns.Ledger and ns.Ledger.added or 0)
  if index and indexKey == key then return index end
  index, indexKey = {}, key
  for _, e in ipairs(entries) do
    if e.kind == "mail" and type(e.attach) == "string" and e.book ~= "main" and type(e.toRole) == "string" then
      local h = tonumber(e.toRole:match("^bank:(%d+)$") or "")
      if h and Num(e.ts) then
        for id, n in e.attach:gmatch("(%d+):(%d+)") do
          id, n = tonumber(id), tonumber(n)
          if id and n and n > 0 then
            local t = index[id] or {}
            index[id] = t
            t[#t + 1] = { ts = e.ts, n = n, house = h, part = "transit" }
          end
        end
      end
    elseif (e.kind == "expired" or e.kind == "cancel") and e.book ~= "main" and type(e.itemID) == "number"
      and Num(e.qty) and e.qty > 0 and Num(e.ts) and Num(e.house) then
      local t = index[e.itemID] or {}
      index[e.itemID] = t
      t[#t + 1] = { ts = e.ts, n = e.qty, house = e.house, part = "returning" }
    end
  end
  return index
end
function Stock.Invalidate() index, indexKey = nil, nil end

-- Pure but for the reads. Returns { bags, bank, mail, listed, returning, transit, total, oldest = ts of the oldest
-- snapshot that counted units (nil when every counted unit is live), stale = oldest older than STALE }.
function Stock.Have(id, now)
  now = now or (GetServerTime and GetServerTime()) or 0
  local h = { bags = 0, bank = 0, mail = 0, listed = 0, returning = 0, transit = 0 }
  if type(id) ~= "number" then h.total = 0 return h end
  local me = ns.Role and ns.Role.GUID()
  local chars = Chars()
  local function Seen(n, ts) -- a snapshot part that counted units: keep its age
    if n > 0 and ts and (not h.oldest or ts < h.oldest) then h.oldest = ts end
  end
  local meCounted = false
  for g, s in pairs(chars) do
    if type(s) == "table" and (IsBank(g) or not AnyBank()) then
      if g == me then
        local live = LiveBags(id)
        if live then h.bags, meCounted = h.bags + live, true
        else local n, ts = PartCount(s.bags, id) h.bags = h.bags + n Seen(n, ts) meCounted = true end
      else
        local n, ts = PartCount(s.bags, id)
        h.bags = h.bags + n
        Seen(n, ts)
      end
      local n, ts = PartCount(s.bank, id)
      h.bank = h.bank + n
      Seen(n, ts)
      n, ts = PartCount(s.mail, id)
      h.mail = h.mail + n
      Seen(n, ts)
    end
  end
  -- This character before its first snapshot: a bank alt, or the only trader (no bank alt set).
  if not meCounted and (not AnyBank() or (me and IsBank(me))) then h.bags = h.bags + (LiveBags(id) or 0) end
  local db = DB()
  local acct = db and type(db.inventory) == "table" and db.inventory.account
  local an, ats = PartCount(acct, id)
  h.bank = h.bank + an
  Seen(an, ats)
  -- Listed, and expired auctions on their way back.
  local st = db and type(db.ledgerState) == "table" and db.ledgerState.owned
  for _, rec in pairs(type(st) == "table" and st or {}) do
    if type(rec) == "table" and rec.itemID == id and not rec.done and (Num(rec.qty) or 0) > 0
      and (rec.by == nil or IsBank(rec.by) or not AnyBank()) then
      local exp = Num(rec.expires)
      if exp and now >= exp then
        local s = rec.by and chars[rec.by]
        local mts = type(s) == "table" and type(s.mail) == "table" and Num(s.mail.ts) or nil
        if not (mts and mts >= exp) then h.returning = h.returning + rec.qty end -- a later inbox read has it (or it was taken)
      else
        h.listed = h.listed + rec.qty
      end
    end
  end
  -- In transit: mailed to a bank alt (or an auction that came back to it) after that alt's last inbox read.
  for _, m in ipairs(MailIndex()[id] or {}) do
    if now - m.ts <= Stock.TRANSIT_KEEP then
      local to, seen = nil, nil
      for g, s in pairs(chars) do
        if type(s) == "table" and IsBank(g) and HouseOf(g, s) == m.house then
          to = g
          local mts = type(s.mail) == "table" and Num(s.mail.ts) or nil
          if mts and mts >= m.ts then seen = true end
        end
      end
      if to and not seen then h[m.part] = h[m.part] + m.n end
    end
  end
  h.total = h.bags + h.bank + h.mail + h.listed + h.returning + h.transit
  h.stale = h.oldest ~= nil and now - h.oldest > Stock.STALE or false
  h.now = now
  return h
end

-- "have 7 (bags 2 · listed 3 · mail 1 · transit 1)", zero parts dropped; "have 7* (... · as of 14h)" when a counted
-- snapshot is older than STALE. short = true: "have 7" / "have 7*" only.
function Stock.Text(h, short)
  if type(h) ~= "table" then return nil end
  local head = format(L["have %d"], h.total or 0) .. (h.stale and "*" or "")
  if short then return head end
  local parts = {}
  for _, k in ipairs(Stock.PARTS) do
    if (h[k] or 0) > 0 then parts[#parts + 1] = format("%s %d", L[k], h[k]) end
  end
  if h.stale then parts[#parts + 1] = format(L["as of %s"], ns.Plan.AgeText(h.now - h.oldest)) end
  return #parts > 0 and (head .. " (" .. table.concat(parts, " · ") .. ")") or head
end

----------------------------------------------------------------------------------------------------
-- Expiries to relist (SPEC D-123, report B9): items in this character's bags whose newest auction row in the ledger
-- (post, sold, expired, cancel; book not main) is an expiry at this house within RETURN_DAYS, that have a cost basis
-- and no carry line. They join the sell queue after the carry lines (Keys.lua), and the post box prices them like a
-- carry line whose min is break-even: match the cheapest listing if it keeps break-even, else HOLD (Carry.Verdict).
----------------------------------------------------------------------------------------------------
Stock.RETURN_DAYS = 7
local AUCTION_KINDS = { post = true, sold = true, expired = true, cancel = true }

local last, lastKey -- itemID -> the newest auction row { kind, ts, house, unit }
local function LastIndex()
  local entries = ns.Ledger and ns.Ledger.Entries() or {}
  local key = #entries .. ":" .. tostring(ns.Ledger and ns.Ledger.added or 0)
  if last and lastKey == key then return last end
  last, lastKey = {}, key
  for _, e in ipairs(entries) do
    if AUCTION_KINDS[e.kind] and e.book ~= "main" and type(e.itemID) == "number" and Num(e.ts) then
      local p = last[e.itemID]
      if not p or e.ts >= p.ts then
        last[e.itemID] = { kind = e.kind, ts = e.ts, house = e.house, unit = Num(e.unit) or (p and p.unit) }
      elseif not p.unit then p.unit = Num(e.unit) end
    end
  end
  return last
end
local invalidate = Stock.Invalidate
function Stock.Invalidate() invalidate() last, lastKey = nil, nil end

-- The relist entry for one item at `house`, or nil: { id, unit (its last listed price), ts (the expiry), bags, basis }.
function Stock.Return(id, house, now)
  now = now or (GetServerTime and GetServerTime()) or 0
  local r = LastIndex()[id]
  if not (r and r.kind == "expired" and r.house == house and now - r.ts <= Stock.RETURN_DAYS * 86400) then return nil end
  if ns.Carry and (ns.Carry.Held(id) or ns.Carry.Item(id)) then return nil end -- held (D-128, a stale list too); a carry line is its own play
  local bags = LiveBags(id)
  if not (bags and bags > 0) then return nil end
  local basis = ns.Ledger and ns.Ledger.CostBasis(id)
  if not basis then return nil end
  return { id = id, unit = r.unit, ts = r.ts, bags = bags, basis = basis }
end

-- Every relist entry at `house`, newest expiry first.
function Stock.Returns(house, now)
  local out = {}
  for id in pairs(LastIndex()) do
    local r = Stock.Return(id, house, now)
    if r then out[#out + 1] = r end
  end
  table.sort(out, function(a, b) if a.ts ~= b.ts then return a.ts > b.ts end return a.id < b.id end)
  return out
end

-- A Carry.Item-shaped entry for the verdict: ask = the last listed price (else break-even), min = 0, so the gate is
-- break-even on the cost basis after this house's cut. relist = the Return.
function Stock.RelistLine(id, house, now)
  local r = house and Stock.Return(id, house, now)
  if not r then return nil end
  local cut = ns.Carry.CutAt(house)
  local be = math.ceil(r.basis / (1 - cut))
  return { id = id, from = house, to = house, cut = cut, ask = math.max(r.unit or 0, be), min = 0, qty = 0, relist = r }
end
