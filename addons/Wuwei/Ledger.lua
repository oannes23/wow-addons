-- Trade ledger: purchases, posts, sales, cancels and expiries, stored in WuweiDB.ledger (schema: SPEC "Ledger export").
-- Everything here is event- or hook-driven and read-only: no PostItem/PostCommodity/PlaceBid/Start*Purchase/CancelAuction
-- calls (all HasRestrictions). Hooks are hooksecurefunc post-hooks on Blizzard's own methods, so nothing is tainted.
local _, ns = ...

local floor, min, max, ipairs, pairs, sort, tremove = math.floor, math.min, math.max, ipairs, pairs, table.sort, table.remove

local Ledger = {}
ns.Ledger = Ledger

Ledger.VERSION = 1
Ledger.MAX_ENTRIES = 5000 -- oldest entries are dropped beyond this (cost basis only replays what is kept)
Ledger.EXPIRY_SLACK = 120 -- s: a vanished auction whose last-seen expiry is within this window counts as expired

local pendingBuy        -- commodity quote: { itemID, qty, unit, total }
local itemBuys = {}     -- [auctionID] = { itemID, qty, buyout }
local pendingPost       -- from Blizzard's CachePendingPost: { itemID, qty, unit, isCommodity, left }
local cache             -- replay result; nil = dirty

local function Round(x) return floor(x + 0.5) end

function Ledger.Entries()
  return ns.db and ns.db.ledger or {}
end

-- Append one entry. `extra` may carry total, auctionID, inferred, and the invoice fields (D-048; an invoice may
-- carry itemName instead of itemID, and its own house).
-- D-081: buys and posts take this character's book ("bank" on a bank alt, "main" elsewhere, nil when no bank alt
-- exists). A settlement takes its post's book (found by auctionID), else none: posts made before D-081 settle on the
-- character that posted them, and they were trades.
local SETTLES = { sold = true, expired = true, cancel = true, invoice = true }
function Ledger.BookFor(e)
  local Role = ns.Role
  if not Role then return nil end
  if not SETTLES[e.kind] then return Role.Book() end
  if e.auctionID then
    local l = Ledger.Entries()
    for i = #l, 1, -1 do
      local p = l[i]
      if p.kind == "post" and p.auctionID == e.auctionID then return p.book end
    end
  end
  -- D-084: unmatched (mail invoices carry no auctionID) on a bank alt is the bank's: bank alts have no legacy posts
  return Role.Me() == "bank" and "bank" or nil
end

-- D-084: the trading epoch: WuweiDB.epoch (set in game) over ns.LEDGER_EPOCH (the pipeline's data/epoch.json via
-- export-carry). { ts = <server time>, capital = <copper> } or nil.
local function EpNum(v) return type(v) == "number" and v == v and v >= 0 and v < 2 ^ 53 and v or nil end
function Ledger.Epoch()
  for _, e in ipairs({ ns.db and ns.db.epoch or false, ns.LEDGER_EPOCH or false }) do
    if type(e) == "table" and EpNum(e.ts) then return { ts = e.ts, capital = EpNum(e.capital) or 0 } end
  end
  return nil
end

function Ledger.SetEpoch(capital, ts)
  if not ns.db then return nil end
  ns.db.epoch = { ts = ts or GetServerTime(), capital = capital or 0 }
  cache = nil
  return ns.db.epoch
end

function Ledger.Add(kind, itemID, qty, unit, src, extra)
  local db = ns.db
  if not (db and db.ledger and (itemID or (extra and extra.itemName))) then return nil end
  local house, _, sure = ns.House.Detect()
  local e = {
    ts = GetServerTime(), kind = kind, itemID = itemID, qty = qty or 1,
    unit = unit and Round(unit) or nil, house = house, src = src,
  }
  if extra then for k, v in pairs(extra) do e[k] = v end end
  if sure and (kind == "buy" or kind == "post") then Ledger.NoteHouse(house) end -- D-098: where this character trades
  e.book = Ledger.BookFor(e)
  local l = db.ledger
  l[#l + 1] = e
  Ledger.added = (Ledger.added or 0) + 1 -- D-091: rows added since load (the entry count stalls at MAX_ENTRIES)
  while #l > Ledger.MAX_ENTRIES do tremove(l, 1) end
  cache = nil
  return e
end

-- D-104: a money row with no item ("mail" sent, "mail_in" taken). house = where this character trades (D-098), else
-- the detected house; book as any row (D-081). qty 0, no itemID: the cost pools never see it.
function Ledger.AddMoney(kind, extra)
  local db = ns.db
  if not (db and db.ledger) then return nil end
  local house = Ledger.CharHouse() or (ns.House.Detect())
  local e = { ts = GetServerTime(), kind = kind, qty = 0, house = house }
  for k, v in pairs(extra or {}) do e[k] = v end
  e.book = Ledger.BookFor(e)
  local l = db.ledger
  l[#l + 1] = e
  Ledger.added = (Ledger.added or 0) + 1
  while #l > Ledger.MAX_ENTRIES do tremove(l, 1) end
  cache = nil
  return e
end

----------------------------------------------------------------------------------------------------
-- Cost basis and P&L: one chronological replay over the kept entries. AVERAGE-cost method (not FIFO):
-- every buy adds qty and total cost to the item's pool; every sold entry removes qty at the pool's current
-- average unit cost. Posts, cancels and expiries never change the pool (the goods are still ours).
----------------------------------------------------------------------------------------------------
-- Exact mail record (D-048). Kept out of the pools: it duplicates the owned-diff sold/expired/cancel rows.
local function AddMail(m, e)
  if e.outcome == "sold" then
    m.sold, m.soldQty = m.sold + 1, m.soldQty + (e.qty or 0)
    m.gross, m.cut, m.net = m.gross + (e.gross or 0), m.cut + (e.cut or 0), m.net + (e.net or 0)
  elseif e.outcome == "expired" or e.outcome == "canceled" then
    m[e.outcome] = m[e.outcome] + 1
  end
end

-- D-104: postage and gold moved by mail, by the other end's role. bank<->bank moves net to zero across the bank book.
local function NewPost() return { letters = 0, postage = 0, inOther = 0, outOther = 0, bankSent = 0, bankGot = 0 } end
local function AddPost(t, e)
  local m = type(e.money) == "number" and e.money or 0
  local bank = type(e.toRole or e.fromRole) == "string" and (e.toRole or e.fromRole):sub(1, 4) == "bank"
  if e.kind == "mail" then
    t.letters, t.postage = t.letters + 1, t.postage + (type(e.postage) == "number" and e.postage or 0)
    if bank then t.bankSent = t.bankSent + m else t.outOther = t.outOther + m end
  elseif bank then
    t.bankGot = t.bankGot + m
  else
    t.inOther = t.inOther + m
  end
end

local function AddPool(r, p, e)
  local qty, unit = e.qty or 0, e.unit or 0
  if e.kind == "buy" then
    local total = e.total or qty * unit
    p.qty, p.cost = p.qty + qty, p.cost + total
    r.spent = r.spent + total
  elseif e.kind == "sold" then
    local gross = qty * unit
    local net = gross - Round(gross * (ns.Post and ns.Post.Cut(e.house) or 0.05))
    local take = min(qty, p.qty)
    local avg = p.qty > 0 and p.cost / p.qty or 0
    local cogs = avg * take
    p.qty, p.cost = p.qty - take, p.cost - cogs
    if p.qty <= 0 then p.qty, p.cost = 0, 0 end
    r.grossRevenue, r.netRevenue, r.cogs = r.grossRevenue + gross, r.netRevenue + net, r.cogs + cogs
    r.unbasedSoldQty = r.unbasedSoldQty + (qty - take)
  elseif e.kind == "vendor" then -- D-098: a merchant pays the stack price, no cut, no deposit
    local total = e.total or qty * unit
    local take = min(qty, p.qty)
    local avg = p.qty > 0 and p.cost / p.qty or 0
    local cogs = avg * take
    p.qty, p.cost = p.qty - take, p.cost - cogs
    if p.qty <= 0 then p.qty, p.cost = 0, 0 end
    p.vendAvg = avg -- a buyback puts units back at the cost they left with
    r.vendorRevenue, r.netRevenue, r.cogs = r.vendorRevenue + total, r.netRevenue + total, r.cogs + cogs
    r.unbasedSoldQty = r.unbasedSoldQty + (qty - take)
  elseif e.kind == "buyback" then -- D-098: reverses a vendor exit of the item (units and proceeds)
    local total = e.total or qty * unit
    local avg = p.vendAvg or 0
    p.qty, p.cost = p.qty + qty, p.cost + avg * qty
    r.vendorRevenue, r.netRevenue, r.cogs = r.vendorRevenue - total, r.netRevenue - total, r.cogs - avg * qty
  end
end

local function Replay()
  if cache then return cache end
  local pools = {}
  local r = { spent = 0, grossRevenue = 0, netRevenue = 0, cogs = 0, realized = 0, unbasedSoldQty = 0, depPaid = 0, depLost = 0,
    vendorRevenue = 0,
    counts = { buy = 0, post = 0, sold = 0, cancel = 0, expired = 0, invoice = 0, vendor = 0, buyback = 0 }, items = pools,
    post = NewPost(),
    mail = { sold = 0, soldQty = 0, gross = 0, cut = 0, net = 0, expired = 0, canceled = 0 } }
  local epoch = Ledger.Epoch()
  local ep = epoch and { spent = 0, netRevenue = 0, cogs = 0, buys = 0, sold = 0, posts = 0, vendor = 0,
    depPaid = 0, depLost = 0, depRefund = 0, depUnknown = 0, post = NewPost(),
    mail = { sold = 0, soldQty = 0, gross = 0, cut = 0, net = 0, expired = 0, canceled = 0 } } or nil
  local depOf = {} -- D-085: auctionID -> { deposit, inEpoch } from the post
  for _, e in ipairs(Ledger.Entries()) do
    if e.book ~= "main" then -- D-081: a main's buys, posts and their settlements are play, not trading
      r.counts[e.kind] = (r.counts[e.kind] or 0) + 1
      local inEpoch = ep and e.book == "bank" and (e.ts or 0) >= epoch.ts -- D-084
      if e.kind == "post" then -- D-085: deposits
        if e.deposit then r.depPaid = r.depPaid + e.deposit end
        if e.auctionID then depOf[e.auctionID] = { e.deposit, inEpoch } end
        if inEpoch then
          ep.posts = ep.posts + 1
          if e.deposit then ep.depPaid = ep.depPaid + e.deposit else ep.depUnknown = ep.depUnknown + 1 end
        end
      elseif (e.kind == "expired" or e.kind == "cancel") and e.auctionID and depOf[e.auctionID] then
        local d = depOf[e.auctionID]
        depOf[e.auctionID] = nil
        if d[1] then
          r.depLost = r.depLost + d[1]
          if d[2] and ep then ep.depLost = ep.depLost + d[1] end
        end
      end
      if e.kind == "mail" or e.kind == "mail_in" then -- D-104: cash moves and postage, never P&L
        AddPost(r.post, e)
        if inEpoch then AddPost(ep.post, e) end
      elseif e.kind == "invoice" then
        AddMail(r.mail, e)
        if inEpoch then
          AddMail(ep.mail, e)
          if e.outcome == "sold" and e.deposit then ep.depRefund = ep.depRefund + e.deposit end
        end
      elseif e.itemID then
        local p = pools[e.itemID]
        if not p then p = { qty = 0, cost = 0 } pools[e.itemID] = p end
        local s0, n0, c0, v0 = r.spent, r.netRevenue, r.cogs, r.vendorRevenue
        AddPool(r, p, e) -- cost basis spans the epoch: carried-in stock keeps what it cost
        if inEpoch then
          ep.spent, ep.netRevenue, ep.cogs = ep.spent + r.spent - s0, ep.netRevenue + r.netRevenue - n0, ep.cogs + r.cogs - c0
          ep.vendor = ep.vendor + r.vendorRevenue - v0 -- D-098: merchant money is cash at once
          if e.kind == "buy" then ep.buys = ep.buys + 1 elseif e.kind == "sold" then ep.sold = ep.sold + 1 end
        end
      end
    end
  end
  if ep then
    ep.ts, ep.capital, ep.realized = epoch.ts, epoch.capital, ep.netRevenue - ep.cogs - ep.depLost
    ep.proceeds = ep.mail.gross - ep.mail.cut
    -- deposits paid go out; a sale's mail refunds its deposit. A refund for a post with no recorded deposit (made
    -- before D-085) would count money that never left, so refunds are capped at what was recorded as paid.
    ep.cash = epoch.capital - ep.spent + ep.proceeds + ep.vendor - ep.depPaid + min(ep.depRefund, ep.depPaid)
    -- D-104: cash after mail, kept apart (ep.cash is unchanged): postage out, gold from or to anyone but a bank alt;
    -- gold sent to a bank alt and not yet taken there is in transit, still ours.
    local pt = ep.post
    ep.transit = math.max(0, pt.bankSent - pt.bankGot)
    ep.cashMail = ep.cash - pt.postage + pt.inOther - pt.outOther
    r.epoch = ep
  end
  r.realized = r.netRevenue - r.cogs - r.depLost -- a deposit lost to an expiry or cancel is a cost (D-085)
  r.heldQty, r.heldCost = 0, 0
  for _, p in pairs(pools) do r.heldQty, r.heldCost = r.heldQty + p.qty, r.heldCost + p.cost end
  cache = r
  return r
end

-- Weighted-average unit cost (integer copper) of the bought-and-unsold quantity, plus that quantity; nil if none.
function Ledger.CostBasis(itemID)
  local p = Replay().items[itemID]
  if not p or p.qty <= 0 then return nil end
  return Round(p.cost / p.qty), p.qty
end

function Ledger.PnL() return Replay() end

function Ledger.Invalidate() cache = nil end -- after editing entries in place (Mail D-049)

function Ledger.Clear()
  if ns.db then ns.db.ledger = {} end
  cache = nil
end

function Ledger.Summary()
  local Money = ns.Plan.Money
  local r = Replay()
  local c = r.counts
  return {
    string.format("entries: %d (cap %d) | buy %d, post %d, sold %d, cancel %d, expired %d, invoice %d, vendor %d, buyback %d",
      #Ledger.Entries(), Ledger.MAX_ENTRIES, c.buy, c.post, c.sold, c.cancel, c.expired, c.invoice, c.vendor, c.buyback),
    string.format("spent: %s | sales gross %s, net of cut %s (incl. merchant %s)", Money(r.spent), Money(r.grossRevenue),
      Money(r.netRevenue), Money(r.vendorRevenue)),
    string.format("cost of goods sold: %s | deposits lost (recorded since 0.20.0): %s | realized P&L: %s%s",
      Money(r.cogs), Money(r.depLost), r.realized < 0 and "-" or "", Money(math.abs(r.realized))),
    string.format("held (bought, unsold): %d units, cost %s | sold without a buy on record: %d units",
      r.heldQty, Money(r.heldCost), r.unbasedSoldQty),
    string.format("mail (exact): %d sales, %d units, gross %s, cut %s, net %s | %d expired, %d canceled",
      r.mail.sold, r.mail.soldQty, Money(r.mail.gross), Money(r.mail.cut), Money(r.mail.net), r.mail.expired,
      r.mail.canceled),
    Ledger.EpochLine(r),
    Ledger.PostLine(r),
  }
end

-- D-104: the mail line (since the epoch when one is set, else since the ledger began).
function Ledger.PostLine(r)
  local Money = ns.Plan.Money
  r = r or Replay()
  local ep = r.epoch
  local t = ep and ep.post or r.post
  local line = string.format("mail%s: postage %s (%d letters) | gold in %s, out %s (not bank alts) | between bank alts"
    .. " sent %s, taken %s", ep and " since epoch" or "", Money(t.postage), t.letters, Money(t.inOther),
    Money(t.outOther), Money(t.bankSent), Money(t.bankGot))
  if ep then
    line = line .. string.format(" | in transit ~%s | cash after mail ~%s (cash above leaves mail out)",
      Money(ep.transit), (ep.cashMail < 0 and "-" or "") .. Money(math.abs(ep.cashMail)))
  end
  return line
end

-- D-084: the since-epoch block, or a hint when no epoch is set.
function Ledger.EpochLine(r)
  local Money = ns.Plan.Money
  local ep = (r or Replay()).epoch
  if not ep then return "trading epoch: none (all totals above are since the ledger began)" end
  local function signed(v) return (v < 0 and "-" or "+") .. Money(math.abs(v)) end
  local unk = ep.depUnknown > 0 and string.format(" (%d post%s without a recorded deposit)", ep.depUnknown,
    ep.depUnknown == 1 and "" or "s") or ""
  return string.format("since %s (bank book): capital %s | spent %s (%d buys) | sales net %s, cost %s, deposits lost %s,"
    .. " realized %s | mail proceeds %s (%d sales) | deposits out %s, refunded %s | cash ~%s%s",
    date("!%m-%d %H:%MZ", ep.ts), Money(ep.capital), Money(ep.spent), ep.buys, Money(ep.netRevenue), Money(ep.cogs),
    Money(ep.depLost), signed(ep.realized), Money(ep.proceeds), ep.mail.sold, Money(ep.depPaid), Money(ep.depRefund),
    Money(ep.cash), unk)
end

----------------------------------------------------------------------------------------------------
-- Owned-auction snapshot diff. State persists in WuweiDB.ledgerState.owned[auctionID] so sales that happen
-- while logged out are still seen at the next login. The first snapshot ever is a baseline (no post entries).
----------------------------------------------------------------------------------------------------
local function State()
  local db = ns.db
  db.ledgerState = db.ledgerState or { owned = {} }
  db.ledgerState.owned = db.ledgerState.owned or {}
  return db.ledgerState
end

-- D-083: the owned list is per character, so each record names who posted it (`by` = UnitGUID, never exported).
-- A character resolves only its own vanished records. Records from before D-083 have no `by`: they belong to the
-- one character that traded until then, the first non-bank character to read an owned list after the update
-- (`legacyOwner`); a bank alt never resolves or claims them unless it sees them listed as its own.
local function Me() return ns.Role and ns.Role.GUID() or nil end

function Ledger.Mine(st, rec, me)
  if not me then return false end
  if rec.by then return rec.by == me end
  if not st.legacyOwner and ns.Role and ns.Role.Me() ~= "bank" then st.legacyOwner = me end
  return st.legacyOwner == me
end

local SOLD = (Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold) or 1
-- D-095: the visit's last owned list, when it was complete but empty: resolved at AUCTION_HOUSE_CLOSED, not on arrival.
local visit = {}
Ledger.GONE_KEEP = 3 * 86400 -- s: how long a guessed vanish can still be undone by its auction reappearing (D-095)
-- D-127: post duration index (StartPost's duration, 1/2/3) -> seconds; the same 2/8/24 h as EstimateDeposit.
Ledger.DURATION = { 2 * 3600, 8 * 3600, 24 * 3600 }
-- D-127: server time of the newest QueryOwnedAuctions this session (ours, Blizzard's Auctions tab or another addon's).
-- An owned list can only show an auction that existed when the query behind it was sent.
local queryAt

-- D-095: is the owned list the client holds complete? Blizzard's Auctions tab asks HasFullOwnedAuctionResults for the
-- same thing (Blizzard_AuctionHouseAuctionsFrame.lua:236). A list read while a query is still answering lacks live
-- auctions, and every missing one used to be booked as "sold", then booked again as a new "post" when the full list
-- arrived a second later (11-30: whole Horde books, at every relog and Auctions-tab visit). No API: assume complete.
function Ledger.OwnedComplete()
  local AH = C_AuctionHouse
  if not (AH and AH.HasFullOwnedAuctionResults) then return true end
  local ok, full = pcall(AH.HasFullOwnedAuctionResults)
  return ok and full == true
end

-- The unsold remainder of an auction that has left the owned list: confirmed cancel, expiry or (inferred) sale.
-- A guess is remembered in st.gone (D-095) so the auction's reappearance can undo it.
local function Resolve(st, id, rec, now)
  local q = rec.qty or 0
  local before = { itemID = rec.itemID, qty = q, unit = rec.unit, house = rec.house, by = rec.by, expires = rec.expires }
  rec.qty, rec.done = 0, true
  if q <= 0 or not rec.itemID then return end
  local e
  if rec.cancelPending then
    -- AUCTION_CANCELED also fires at a partial sale (D-047), so a vanish after it is a guess too (D-056): a remainder
    -- that sold out while we were away read as a cancel. A mail invoice settles it.
    e = Ledger.Add("cancel", rec.itemID, q, rec.unit, "AUCTION_CANCELED", { auctionID = id, inferred = true })
  elseif rec.expiredEvent then
    Ledger.Add("expired", rec.itemID, q, rec.unit, "AUCTION_HOUSE_AUCTIONS_EXPIRED", { auctionID = id })
    return
  else
    -- Gone before its expiry time (or expiry unknown) = sold; gone after it = expired. Inherently a guess:
    -- a sale picked up after the expiry time looks like an expiry. SPEC D-017.
    -- A mail invoice already in the ledger replaces the guess (D-054).
    local expired = rec.expires and now >= rec.expires - Ledger.EXPIRY_SLACK
    e = Ledger.Add(expired and "expired" or "sold", rec.itemID, q, rec.unit, "OWNED_AUCTIONS_UPDATED",
      { auctionID = id, inferred = true })
  end
  if e then
    st.gone = st.gone or {}
    st.gone[id] = { ts = now, rec = before }
  end
  Ledger.Settle()
end

-- D-095: remove a settlement entry (and free the invoice it took) from the ledger. Returns true if one was removed.
local function Unbook(id, kinds)
  local l = Ledger.Entries()
  for i = #l, 1, -1 do
    local e = l[i]
    if e.auctionID == id and kinds[e.kind] then
      if e.settled then
        for j = #l, 1, -1 do
          if l[j].kind == "invoice" and l[j].settles == id then l[j].settles = nil break end
        end
      end
      tremove(l, i)
      cache = nil
      return true
    end
  end
  return false
end
local SETTLE_KINDS = { sold = true, expired = true, cancel = true }

-- D-095: an auction we booked as gone is listed again: the vanish was a read of an incomplete list. Undo the guess and
-- restore the record, so it is not booked as a new post either. Returns the restored record or nil.
local function Reappeared(st, id, now)
  local g = st.gone and st.gone[id]
  if not g then return nil end
  st.gone[id] = nil
  if now - (g.ts or 0) > Ledger.GONE_KEEP then return nil end
  Unbook(id, SETTLE_KINDS)
  Ledger.Settle()
  return g.rec
end

local function PruneGone(st, now)
  for id, g in pairs(st.gone or {}) do
    if type(g) ~= "table" or now - (g.ts or 0) > Ledger.GONE_KEEP then st.gone[id] = nil end
  end
end

-- D-127: can an owned list say this auction is gone? A post we saw created (AUCTION_HOUSE_AUCTION_CREATED) but no list
-- has shown yet is judged only by a list from a query sent after the post, or once its expiry time has passed. Seen in
-- play: a bank alt with nothing listed opened the AH (complete, empty answer), posted a batch, and no new list arrived;
-- at the close that empty list was still the visit's last, and every post was booked as sold (D-095 undid it at the
-- next visit). A record without `unseen` (seen in a list, or from before 0.25) is judged as before, and so is one the
-- server has told us about since the post (AUCTION_CANCELED, AUCTION_HOUSE_AUCTIONS_EXPIRED): that news is newer than it.
function Ledger.ListCanJudge(rec, now)
  if not rec.unseen or rec.cancelPending or rec.expiredEvent then return true end
  if queryAt and rec.postedAt and queryAt > rec.postedAt then return true end
  return rec.expires ~= nil and now >= rec.expires
end

-- Vanished auctions (only those of the house we are looking at: the owned list is per house), resolved against a
-- complete list (D-095).
local function ResolveGone(st, groups, house, me, now)
  local owned, gone = st.owned, {}
  for id, rec in pairs(owned) do
    if not groups[id] and (house == nil or rec.house == nil or rec.house == house) and Ledger.Mine(st, rec, me)
        and Ledger.ListCanJudge(rec, now) then
      gone[#gone + 1] = id
    end
  end
  sort(gone)
  for _, id in ipairs(gone) do
    local rec = owned[id]
    owned[id] = nil
    if not (rec.done or rec.sold) then Resolve(st, id, rec, now) end
  end
  st.baselined = true
  st.baselineBy = st.baselineBy or {}
  st.baselineBy[me] = true
end

-- D-054: a mail invoice settles the inferred outcome of the owned-auction vanish it describes. They match on house,
-- item and quantity, plus the unit price (±1c) for a sale. Oldest entry first takes the oldest matching invoice;
-- each invoice settles one entry (`settles` = that auctionID, or true). Only `inferred` remainders change: the
-- entry takes the invoice's outcome and loses `inferred`; `wasKind` keeps a corrected guess. Idempotent; it runs
-- at login, after a new invoice and after a guessed vanish, so either may come first.
-- D-056: guessed cancels settle too, and a remainder bought in pieces settles from several sale invoices whose
-- quantities add up exactly (oldest first; a sum that overshoots matches nothing).
-- D-126 (12-12, phantom sales): three gaps let an invoice settle the wrong auction.
--   1. A confirmed outcome (a Sold row, a stated partial sale, AUCTION_HOUSE_AUCTIONS_EXPIRED) now takes its own
--      invoice in a first pass (same outcome only; its kind never changes), so the invoice is not left free for a
--      later guess of the same item to take.
--   2. Causality: an invoice read before its auction was posted cannot describe it. With a stated post (not an owned-
--      list inference, whose ts is only when we first saw it), the invoice's row ts must be at or after the post's,
--      and its estimated arrival `at` no earlier than the post minus Mail.MAX_DRIFT.
--   3. A remainder that partly sold and partly came back settles from k sale invoices plus ONE return invoice
--      (expired or canceled) of the rest, n - k: the entry becomes the sale (qty k) and a new entry, right after it,
--      the return (qty n - k), both settled.
local OUTCOME_KIND = { sold = "sold", expired = "expired", canceled = "cancel" }
local KIND_OUTCOME = { sold = "sold", expired = "expired", cancel = "canceled" }
Ledger.SETTLE_WINDOW = 500 -- newest entries searched

local function PostTimes(l)
  local t = {}
  for _, e in ipairs(l) do
    if e.kind == "post" and e.auctionID and not e.inferred and t[e.auctionID] == nil then t[e.auctionID] = e.ts end
  end
  return t
end

function Ledger.Settle()
  local l = Ledger.Entries()
  local first = math.max(1, #l - Ledger.SETTLE_WINDOW + 1)
  local free = {}
  for i = first, #l do
    local e = l[i]
    if e.kind == "invoice" and OUTCOME_KIND[e.outcome] and e.itemID and not e.settles then free[#free + 1] = e end
  end
  if #free == 0 then return 0 end
  sort(free, function(a, b) return (a.at or 0) < (b.at or 0) end)
  local posted = PostTimes(l)
  local drift = (ns.Mail and ns.Mail.MAX_DRIFT) or 6 * 3600
  local n, splits = 0, {}

  local function match(e)
    local pt = e.auctionID and posted[e.auctionID]
    return function(inv)
      if not (inv and inv.house == e.house and inv.itemID == e.itemID) then return false end
      if inv.outcome == "sold" and inv.unit and e.unit and math.abs(inv.unit - e.unit) > 1 then return false end
      if pt and ((inv.ts or 0) < pt or (inv.at and inv.at < pt - drift)) then return false end -- D-126 (2)
      return true
    end
  end
  local function take(e, js)
    for _, j in ipairs(js) do
      free[j].settles = e.auctionID or true
      free[j] = false
    end
    n = n + 1
  end
  -- Sale invoices oldest first, stopping before a sum would overshoot `want`: returns their indices and the sum.
  local function sales(same, want)
    local sum, js = 0, {}
    for j = 1, #free do
      local inv = free[j]
      if same(inv) and inv.outcome == "sold" then
        if sum + (inv.qty or 0) > want then break end
        sum, js[#js + 1] = sum + (inv.qty or 0), j
        if sum == want then break end
      end
    end
    return js, sum
  end

  -- Pass 1 (D-126 (1)): confirmed outcomes take their own invoice, same outcome, kind unchanged.
  for i = first, #l do
    local e = l[i]
    if KIND_OUTCOME[e.kind] and not e.settled and (not e.inferred or e.partial) then
      local same, want = match(e), KIND_OUTCOME[e.kind]
      local js
      for j = 1, #free do
        if same(free[j]) and free[j].outcome == want and free[j].qty == e.qty then js = { j } break end
      end
      if not js and want == "sold" then
        local s, sum = sales(same, e.qty or 0)
        if #s > 1 and sum == e.qty then js = s end
      end
      if js then
        e.settled = true
        take(e, js)
      end
    end
  end

  -- Pass 2: guesses take the invoice's outcome.
  for i = first, #l do
    local e = l[i]
    if e.inferred and not e.partial and KIND_OUTCOME[e.kind] then
      local same, q = match(e), e.qty or 0
      local js, kind
      for j = 1, #free do
        if same(free[j]) and free[j].qty == q then js, kind = { j }, OUTCOME_KIND[free[j].outcome] break end
      end
      if not js then
        local s, sum = sales(same, q)
        if #s > 1 and sum == q then
          js, kind = s, "sold"
        elseif #s > 0 and sum < q then -- D-126 (3): the rest came back in one return mail
          for j = 1, #free do
            local inv = free[j]
            if same(inv) and inv.outcome ~= "sold" and inv.qty == q - sum then
              local rest = {}
              for k, v in pairs(e) do rest[k] = v end
              rest.kind, rest.qty, rest.inferred, rest.settled, rest.split = OUTCOME_KIND[inv.outcome], q - sum, nil, true, true
              if rest.kind ~= e.kind then rest.wasKind = e.kind end
              inv.settles, free[j] = e.auctionID or true, false
              splits[#splits + 1] = { after = e, row = rest }
              js, kind = s, "sold"
              e.qty, e.split = sum, true
              break
            end
          end
        end
      end
      if js then
        if kind ~= e.kind then e.wasKind = e.kind end
        e.kind, e.inferred, e.settled = kind, nil, true
        take(e, js)
      end
    end
  end
  for s = #splits, 1, -1 do -- insert each return row right after the sale it split from
    local sp = splits[s]
    for i = #l, 1, -1 do
      if l[i] == sp.after then table.insert(l, i + 1, sp.row) break end
    end
  end
  if n > 0 then cache = nil end
  return n
end

-- Group the owned list by auctionID: one live row plus any Sold rows. A partly sold commodity auction lists its sold
-- part as a separate Sold row under the same id, priced as a total (SPEC D-047).
local function Group(list)
  local groups, order = {}, {}
  for _, info in ipairs(list) do
    local id = info.auctionID
    if id then
      local g = groups[id]
      if not g then
        g = { soldQty = 0, soldGross = 0 }
        groups[id], order[#order + 1] = g, id
      end
      g.itemID = g.itemID or (info.itemKey and info.itemKey.itemID)
      if info.status == SOLD then
        g.soldQty = g.soldQty + (info.quantity or 1)
        g.soldGross = g.soldGross + (info.buyoutAmount or info.bidAmount or 0)
      else
        g.live = info
      end
    end
  end
  return groups, order
end

function Ledger.OnOwnedUpdated()
  if not (ns.db and C_AuctionHouse and C_AuctionHouse.GetOwnedAuctions) then return end
  -- An unconfident house guess (unrecognised AH, faction fallback) would make every stored auction of the guessed
  -- house look vanished: touch nothing. SPEC D-030.
  local house, _, confident = ns.House.Detect()
  if not confident then return end
  local me = Me()
  if not me then return end -- D-083: without knowing whose list this is, read nothing from it
  local st = State()
  st.baselineBy = st.baselineBy or {}
  if st.baselined and not st.baselineBy[me] and Ledger.Mine(st, { by = nil }, me) then st.baselineBy[me] = true end
  local owned = st.owned
  local now = GetServerTime()
  PruneGone(st, now)
  local list = C_AuctionHouse.GetOwnedAuctions() or {}
  local groups, order = Group(list)
  for _, id in ipairs(order) do
    local g = groups[id]
    local live = g.live
    local rec = owned[id]
    if rec and rec.sold then rec.done, rec.sold = true, nil end -- record from before D-047
    if not rec then
      rec = Reappeared(st, id, now) -- D-095: booked as gone from an incomplete list: undo, don't post again
      if rec then owned[id] = rec end
    end
    if not rec then
      local qty = (live and live.quantity or 0) + g.soldQty
      local unit = live and (live.buyoutAmount or live.bidAmount)
      if not unit and g.soldQty > 0 then unit = g.soldGross / g.soldQty end
      rec = { itemID = g.itemID, qty = qty, unit = unit and Round(unit), house = house, by = me }
      owned[id] = rec
      if st.baselineBy[me] and rec.itemID then
        local est = live and Ledger.EstimateDeposit(rec.itemID, qty, live.timeLeftSeconds) or nil -- D-093
        Ledger.Add("post", rec.itemID, qty, rec.unit, "OWNED_AUCTIONS_UPDATED",
          { auctionID = id, inferred = true, deposit = est, depEst = est and true or nil })
      end
    end
    if not rec.by then rec.by = me end -- listed as mine: claim a pre-D-083 record
    rec.unseen = nil                   -- D-127: a list has shown it
    local base = rec.soldRowBase or 0
    if live then
      rec.cancelPending = nil -- still listed: whatever AUCTION_CANCELED said, this auction was not cancelled
      rec.done = nil          -- a live remainder (e.g. a pre-D-047 record flagged sold by its Sold row)
      local q = live.quantity or rec.qty
      local shrink = (rec.qty or 0) - q
      if shrink > 0 and rec.itemID then
        local stated = g.soldQty - base >= shrink
        Ledger.Add("sold", rec.itemID, shrink, rec.unit, "OWNED_AUCTIONS_UPDATED",
          { auctionID = id, partial = true, inferred = (not stated) or nil })
      end
      rec.qty = q
      rec.soldRowBase = g.soldQty
      rec.expires = live.timeLeftSeconds and (now + live.timeLeftSeconds) or rec.expires
    elseif g.soldQty > base and not rec.done then
      local n = min(g.soldQty - base, rec.qty or 0)
      if n > 0 and rec.itemID then
        Ledger.Add("sold", rec.itemID, n, rec.unit, "OWNED_AUCTIONS_UPDATED", { auctionID = id })
      end
      rec.qty = (rec.qty or 0) - n
      rec.soldRowBase = g.soldQty
      if rec.qty <= 0 then rec.done = true end
    end
  end
  -- Vanishes (D-095, replacing D-047's "never trust the visit's first empty list"): only from a complete list, and an
  -- empty one waits for the AH to close: a query in flight can show an empty list after a full one, and the list that
  -- arrives after it is the truth. A visit's last list being empty is real (everything sold or expired).
  visit.updates = (visit.updates or 0) + 1
  if not Ledger.OwnedComplete() then visit.empty = nil return end
  if #list == 0 then
    visit.empty = { house = house, me = me }
    -- Nothing listed is a fine baseline (new ids from here on are posts), except on the visit's first list, which can
    -- arrive before the server has answered (D-047).
    if visit.updates >= 2 then st.baselined, st.baselineBy[me] = true, true end
    return
  end
  visit.empty = nil
  ResolveGone(st, groups, house, me, now)
end

-- D-095: the visit ended on a complete empty list: everything of ours at that house is gone.
function Ledger.CloseVisit()
  local v = visit.empty
  visit.empty = nil
  if not (v and ns.db and v.me and v.me == Me()) then return end
  ResolveGone(State(), {}, v.house, v.me, GetServerTime())
end

----------------------------------------------------------------------------------------------------
-- One-time repair of ledgers written before D-047 (spurious cancel, re-recorded posts, Sold-row totals as units).
----------------------------------------------------------------------------------------------------
function Ledger.Repair()
  local db = ns.db
  if not db or (db.ledgerRepair or 0) >= 1 then return 0 end
  local l = db.ledger or {}
  local lastIndex, firstPost = {}, {}
  for i, e in ipairs(l) do
    if e.auctionID then
      lastIndex[e.auctionID] = i
      if e.kind == "post" and not firstPost[e.auctionID] then firstPost[e.auctionID] = e end
    end
  end
  local keep, changed = {}, 0
  for i, e in ipairs(l) do
    local id, drop = e.auctionID, false
    if id then
      local fp = firstPost[id]
      if e.kind == "cancel" and lastIndex[id] > i then
        drop = true                                    -- the auction carried on after this "cancel"
      elseif e.kind == "post" and fp and fp ~= e then
        drop = true                                    -- the same auction recorded as a new post again
      elseif (e.kind == "sold" or e.kind == "post") and fp and fp.unit and (e.qty or 0) > 1
          and e.unit == fp.unit * e.qty then
        e.unit, e.repaired = fp.unit, true             -- a Sold row's total taken as the unit price
        changed = changed + 1
      end
    end
    if drop then changed = changed + 1 else keep[#keep + 1] = e end
  end
  db.ledger = keep
  db.ledgerRepair = 1
  cache = nil
  return changed
end

----------------------------------------------------------------------------------------------------
-- Event handlers
----------------------------------------------------------------------------------------------------
local H = {}

function H.COMMODITY_PRICE_UPDATED(unit, total)
  if pendingBuy then
    pendingBuy.unit, pendingBuy.total = unit, total
  end
end

function H.COMMODITY_PURCHASE_SUCCEEDED()
  local b = pendingBuy
  pendingBuy = nil
  if not b then return end
  local total = b.total or (b.unit and b.unit * b.qty)
  local unit = b.qty > 0 and total and total / b.qty or b.unit
  Ledger.Add("buy", b.itemID, b.qty, unit, "COMMODITY_PURCHASE_SUCCEEDED", { total = total, via = b.via })
end

function H.COMMODITY_PURCHASE_FAILED() pendingBuy = nil end
H.COMMODITY_PRICE_UNAVAILABLE = H.COMMODITY_PURCHASE_FAILED

function H.AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)
  local b = itemBuys[auctionID]
  itemBuys[auctionID] = nil
  if not (b and b.itemID) then return end
  Ledger.Add("buy", b.itemID, b.qty, b.buyout / b.qty, "AUCTION_HOUSE_PURCHASE_COMPLETED",
    { total = b.buyout, auctionID = auctionID })
end

Ledger.PENDING_TTL = 120 -- s: a StartPost that never produced an AUCTION_HOUSE_AUCTION_CREATED (refused, or never confirmed)

function H.AUCTION_HOUSE_AUCTION_CREATED(auctionID)
  local p = pendingPost
  if p and p.at and GetTime() - p.at > Ledger.PENDING_TTL then p, pendingPost = nil, nil end
  local owned = State().owned
  if p then
    local qty = p.isCommodity and p.qty or 1 -- non-commodity: Blizzard's "quantity" is the number of auctions
    -- D-085: the deposit the sell frame charged, split evenly over the auctions of a non-commodity batch
    local dep = p.deposit and (p.isCommodity and p.deposit or Round(p.deposit / max(p.qty or 1, 1))) or nil
    Ledger.Add("post", p.itemID, qty, p.unit, "AUCTION_HOUSE_AUCTION_CREATED", { auctionID = auctionID, deposit = dep })
    -- D-127: created, not yet in any list; its expiry is known from the post's duration, so a vanish found after it
    -- (next visit, offline expiry) books as expired, not as a sale.
    local now, dur = GetServerTime(), Ledger.DURATION[p.duration or 0]
    owned[auctionID] = { itemID = p.itemID, qty = qty, unit = p.unit, house = (ns.House.Detect()), by = Me(),
      postedAt = now, expires = dur and (now + dur) or nil, unseen = true }
    p.left = p.left - 1
    if p.isCommodity or p.left <= 0 then pendingPost = nil end
  end
  -- No pending post (posted by another addon): the next owned-auction snapshot records it, inferred.
end

-- Only a pending mark: the event also fires when part of a commodity auction sells (D-047). The next owned list
-- confirms it (auction gone: cancel) or clears it (still listed).
function H.AUCTION_CANCELED(auctionID)
  local rec = State().owned[auctionID]
  if rec then rec.cancelPending = true end
end

function H.AUCTION_HOUSE_AUCTIONS_EXPIRED(auctionID)
  local rec = State().owned[auctionID]
  if rec then rec.expiredEvent = true end
end

H.OWNED_AUCTIONS_UPDATED = function() Ledger.OnOwnedUpdated() end

function H.AUCTION_HOUSE_CLOSED()
  pendingBuy = nil pendingPost = nil
  Ledger.CloseVisit()
end

function H.AUCTION_HOUSE_SHOW()
  visit.empty, visit.updates = nil, 0
  Ledger.Hook()
  -- One read-only refresh of our own listings (Blizzard throttles it). Without it, sales only show up once the
  -- player opens the Auctions tab. Switch off with WuweiDB.ledgerQuery = false. [TODO-INGAME] sorts argument.
  if ns.db.ledgerQuery ~= false and C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions then
    if pcall(C_AuctionHouse.QueryOwnedAuctions, {}) then Ledger.NoteQuery() end -- D-127 (also if the hook is missing)
  end
end

-- D-127: remember when the owned list was last asked for, whoever asked (post-hook on the C_ function: Blizzard's
-- Auctions tab and Keys call it too). Server time, so it compares with a record's postedAt across a /reload.
function Ledger.NoteQuery() queryAt = GetServerTime() end
function Ledger.QueryAt() return queryAt end
function Ledger.HookQuery()
  if Ledger.queryHooked or not (C_AuctionHouse and type(C_AuctionHouse.QueryOwnedAuctions) == "function") then return end
  if pcall(hooksecurefunc, C_AuctionHouse, "QueryOwnedAuctions", function() pcall(Ledger.NoteQuery) end) then
    Ledger.queryHooked = true
  end
end

----------------------------------------------------------------------------------------------------
-- Hooks on Blizzard's AH frame (post-hooks only; they run after Blizzard's code and cannot taint it)
----------------------------------------------------------------------------------------------------
local function SafeHook(tbl, name, fn)
  if tbl and type(tbl[name]) == "function" then
    hooksecurefunc(tbl, name, function(...) pcall(fn, ...) end)
  end
end

function Ledger.Hook()
  local ahf = _G.AuctionHouseFrame
  if not ahf or Ledger.hooked == ahf then return end
  Ledger.hooked = ahf
  -- (self, itemID, quantity, unitPrice, totalPrice): the quote the player is about to confirm.
  SafeHook(ahf, "StartCommoditiesPurchase", function(_, itemID, qty, unit, total)
    pendingBuy = { itemID = itemID, qty = qty, unit = unit, total = total }
  end)
  -- (self, auctionID, buyout): look the listing up for item and stack size.
  SafeHook(ahf, "StartItemBuyout", function(_, auctionID, buyout)
    local info = C_AuctionHouse.GetAuctionInfoByID(auctionID)
    itemBuys[auctionID] = { itemID = info and info.itemKey and info.itemKey.itemID, qty = info and info.quantity or 1,
      buyout = buyout }
  end)
  -- D-093: hook StartPost (self, item, duration, quantity, ...), NOT CachePendingPost. Blizzard calls CachePendingPost
  -- only when PostCommodity/PostItem returned needsConfirmation = true (a warning dialog is pending); a normal post
  -- returns false and goes straight to ClearPost (Blizzard_AuctionHouse*SellFrame.lua StartPost), so a hook on
  -- CachePendingPost never fired on a plain post: every post was inferred, with no deposit (pitfall P-023). StartPost
  -- always runs; its post-hook sees the arguments but the frame is already cleared, so the deposit is computed from them.
  for _, key in ipairs({ "CommoditiesSellFrame", "ItemSellFrame" }) do
    local f = ahf[key]
    SafeHook(f, "StartPost", function(frame, item, duration, qty, a, b)
      local isCommodity = key == "CommoditiesSellFrame"
      pendingPost = { itemID = C_Item.GetItemID(item), qty = qty, unit = isCommodity and a or (b or a),
        isCommodity = isCommodity, left = qty, at = GetTime(), duration = duration,
        deposit = Ledger.PostDeposit(isCommodity, item, duration, qty) or Ledger.ReadDeposit(frame) }
    end)
  end
end

local function CleanCopper(d)
  if d == nil or (issecretvalue and issecretvalue(d)) or type(d) ~= "number" or d < 0 or d ~= d then return nil end
  return Round(d)
end

-- D-093: the deposit for a post, from the post's own arguments (the client quote the sell frame shows):
-- CalculateCommodityDeposit(itemID, duration luaIndex, quantity) / CalculateItemDeposit(ItemLocation, duration, quantity).
function Ledger.PostDeposit(isCommodity, item, duration, qty)
  local AH = C_AuctionHouse
  if not AH then return nil end
  local ok, d
  if isCommodity then
    if not AH.CalculateCommodityDeposit then return nil end
    ok, d = pcall(AH.CalculateCommodityDeposit, C_Item.GetItemID(item), duration, qty)
  else
    if not AH.CalculateItemDeposit then return nil end
    ok, d = pcall(AH.CalculateItemDeposit, item, duration, qty)
  end
  return ok and CleanCopper(d) or nil
end

-- D-093: a post seen only in the owned list has no duration. Estimate it from the time left (durations are 2/8/24 h,
-- duration index 1/2/3; the list is read soon after the post, so the time left is nearly the full duration) and mark
-- the deposit estimated. Commodities only: an item needs the ItemLocation it was posted from. nil when unknowable.
function Ledger.EstimateDeposit(itemID, qty, timeLeft)
  local AH = C_AuctionHouse
  if not (AH and AH.CalculateCommodityDeposit and AH.GetItemKeyInfo and AH.MakeItemKey) then return nil end
  if type(timeLeft) ~= "number" or timeLeft <= 0 or (issecretvalue and issecretvalue(timeLeft)) then return nil end
  local okk, info = pcall(function() return AH.GetItemKeyInfo(AH.MakeItemKey(itemID)) end)
  if not (okk and type(info) == "table" and info.isCommodity) then return nil end
  local idx = timeLeft <= 2 * 3600 and 1 or (timeLeft <= 8 * 3600 and 2 or 3)
  local ok, d = pcall(AH.CalculateCommodityDeposit, itemID, idx, qty)
  return ok and CleanCopper(d) or nil
end

-- D-085: the sell frame's deposit for the post Blizzard just started. Called from the CachePendingPost post-hook,
-- before ClearPost, so the frame still holds the item, duration and quantity (Blizzard_AuctionHouse*SellFrame.lua:
-- GetDepositAmount -> C_AuctionHouse.Calculate*Deposit). nil if unreadable or secret.
function Ledger.ReadDeposit(frame)
  if not (frame and frame.GetDepositAmount) then return nil end
  local ok, d = pcall(frame.GetDepositAmount, frame)
  if not ok or d == nil or (issecretvalue and issecretvalue(d)) or type(d) ~= "number" or d < 0 or d ~= d then return nil end
  return Round(d)
end

-- One-time (D-056): cancels recorded before 0.6.2 were booked as stated; they were guesses. Mark them inferred so
-- an invoice can settle them.
function Ledger.Repair2()
  local db = ns.db
  if not db or (db.ledgerRepair or 0) >= 2 then return 0 end
  local n = 0
  for _, e in ipairs(db.ledger or {}) do
    if e.kind == "cancel" and not e.settled and not e.inferred then e.inferred, e.repaired, n = true, true, n + 1 end
  end
  db.ledgerRepair = 2
  cache = nil
  return n
end

-- One-time (D-095): drop the phantom pairs incomplete owned lists wrote before 0.21.1: a guessed settlement (sold,
-- expired or cancel from the owned diff) followed later by a "post" of the SAME auctionID from the owned diff is an
-- auction that never left. Both rows go; an invoice the phantom had settled is freed for Settle to match again.
function Ledger.Repair3()
  local db = ns.db
  if not db or (db.ledgerRepair or 0) >= 3 then return 0 end
  local l = db.ledger or {}
  local OWNED_SRC = { OWNED_AUCTIONS_UPDATED = true, AUCTION_CANCELED = true }
  local open, drop, freed = {}, {}, {} -- auctionID -> index of its latest guessed settlement
  for i, e in ipairs(l) do
    local id = e.auctionID
    if id then
      if SETTLE_KINDS[e.kind] and OWNED_SRC[e.src] and (e.inferred or e.settled or e.wasKind) and not e.partial then
        open[id] = i
      elseif e.kind == "post" and e.src == "OWNED_AUCTIONS_UPDATED" and open[id] then
        local s = l[open[id]]
        if s.itemID == e.itemID then
          drop[open[id]], drop[i] = true, true
          if s.settled then freed[id] = (freed[id] or 0) + 1 end
        end
        open[id] = nil
      elseif e.kind == "post" then
        open[id] = nil
      end
    end
  end
  for j = #l, 1, -1 do -- free the invoices the dropped phantoms had taken (newest first, one per phantom)
    local inv = l[j]
    if inv.kind == "invoice" and inv.settles and freed[inv.settles] and freed[inv.settles] > 0 then
      freed[inv.settles] = freed[inv.settles] - 1
      inv.settles = nil
    end
  end
  local keep, n = {}, 0
  for i, e in ipairs(l) do
    if drop[i] then n = n + 1 else keep[#keep + 1] = e end
  end
  db.ledger = keep
  db.ledgerRepair = 3
  cache = nil
  return n
end

-- One-time (D-108): mail rows written before 0.25.0 logged GetSendMailPrice, which includes the gold attached, as
-- postage. Postage is 30c per attachment (30c for a bare letter), so a row whose postage is at least its money plus
-- 30c carries the money in it; take it out. Returns the number of rows repaired.
function Ledger.Repair4()
  local db = ns.db
  if not db or (db.ledgerRepair or 0) >= 4 then return 0 end
  local n = 0
  for _, e in ipairs(db.ledger or {}) do
    local m, p = e.money, e.postage
    if e.kind == "mail" and type(m) == "number" and m > 0 and type(p) == "number" and p >= m + 30 then
      e.postage, e.repaired, n = p - m, true, n + 1
    end
  end
  db.ledgerRepair = 4
  cache = nil
  return n
end


-- One-time (D-126): settlements made before 0.25.0 let a stale invoice settle the wrong auction (phantom sales). Over
-- the WHOLE ledger (the window would leave pairings that straddle its edge, and a confirmed sale just outside it could
-- not reclaim its invoice): undo every Settle-made pairing (the guess gets its kind back from `wasKind` and is a
-- guess again; every invoice is freed), then settle once with the window opened to the whole ledger under the D-126
-- rules. Returns the number of entries reset.
function Ledger.Repair5()
  local db = ns.db
  if not db or (db.ledgerRepair or 0) >= 5 then return 0 end
  local l, n = db.ledger or {}, 0
  for _, e in ipairs(l) do
    if SETTLE_KINDS[e.kind] and e.settled then
      if e.wasKind then e.kind, e.wasKind = e.wasKind, nil end
      e.settled, e.inferred, e.repaired, n = nil, true, true, n + 1
    elseif e.kind == "invoice" and e.settles then
      e.settles = nil
    end
  end
  db.ledgerRepair = 5
  cache = nil
  local w = Ledger.SETTLE_WINDOW
  Ledger.SETTLE_WINDOW = math.max(w, #l)
  pcall(Ledger.Settle)
  Ledger.SETTLE_WINDOW = w
  return n
end

function Ledger.Init()
  local db = ns.db
  db.ledger = db.ledger or {}
  db.ledgerVersion = db.ledgerVersion or Ledger.VERSION
  State()
  Ledger.Repair()
  Ledger.Repair2()
  Ledger.Repair3()
  Ledger.Repair4()
  Ledger.Repair5()
  pcall(Ledger.Settle) -- D-054: settles guesses made before their invoice was read (and before 0.6.1)
  Ledger.HookQuery()
  if Ledger.events then return end
  local ev = CreateFrame("Frame")
  for name in pairs(H) do ev:RegisterEvent(name) end
  ev:SetScript("OnEvent", function(_, event, ...)
    if ns.db and H[event] then H[event](...) end
  end)
  Ledger.events = ev
end

-- Keyboard flow (Keys.lua) calls C_AuctionHouse.StartCommoditiesPurchase directly, bypassing Blizzard's
-- AuctionHouseFrame:StartCommoditiesPurchase that the hook above listens to, so it registers the quote context itself.
-- COMMODITY_PRICE_UPDATED then refines unit/total and COMMODITY_PURCHASE_SUCCEEDED records, exactly as for a click.
-- via (D-098, ADR 0006): "snipe" when the snipe key starts the purchase; nothing else ever sets it.
function Ledger.BeginBuy(itemID, qty, unit, total, via)
  pendingBuy = { itemID = itemID, qty = qty, unit = unit, total = total, via = via == "snipe" and "snipe" or nil }
end

-- D-098: the AH house this character last traded at with a confident detection (a buy or post), per character
-- (WuweiDB.charHouse[UnitGUID]; the GUID never leaves SavedVariables). Merchant rows carry it as their house.
local function MyGUID()
  local ok, g = pcall(UnitGUID, "player")
  if ok and type(g) == "string" and not (issecretvalue and issecretvalue(g)) then return g end
end

function Ledger.NoteHouse(h)
  local g, db = MyGUID(), ns.db
  if not (g and db and type(h) == "number") then return end
  db.charHouse = db.charHouse or {}
  db.charHouse[g] = h
end

function Ledger.CharHouse()
  local g, db = MyGUID(), ns.db
  local h = g and db and db.charHouse and db.charHouse[g]
  return type(h) == "number" and h or nil
end

-- Drop the in-flight quote (cancelled by the player or us); SUCCEEDED without context records nothing.
function Ledger.EndBuy() pendingBuy = nil end

-- Test seam: drop in-flight purchase/post context.
function Ledger.ResetPending() pendingBuy, pendingPost, itemBuys = nil, nil, {} end
