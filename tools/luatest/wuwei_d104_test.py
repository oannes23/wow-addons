"""Wuwei (SPEC D-104): gold snapshots on the bank alts, the mail log (letters sent, gold taken from players' letters) and
the role map that keeps names out of the ledger.

  uv run --no-project --with lupa python tools/luatest/wuwei_d104_test.py
Reuses the Phase 1 mocks; adds a send frame, an inbox, a purse, global post-hooks and a secret value (P-019). Every
name below is a placeholder token; the tests assert none of them reaches a ledger row.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402

ROOT = p1.ROOT
ME, ALT_BW, MAIN, STRANGER = "Tokenone Placeholder", "Tokentwo Placeholder", "Tokenthree Placeholder", "Tokenfour Else"
NAMES = (ME, ALT_BW, MAIN, STRANGER, "Tokenone", "Tokentwo", "Tokenthree", "Tokenfour", "Placeholder")

WORLD = r"""
SECRET = newproxy(true)
do
  local mt = getmetatable(SECRET)
  local function boom() error("secret value used") end
  mt.__lt, mt.__le, mt.__add, mt.__sub, mt.__eq, mt.__concat = boom, boom, boom, boom, boom, boom
  local rawtype = type
  type = function(v) if rawequal(v, SECRET) then return "number" end return rawtype(v) end
  function issecretvalue(v) return rawequal(v, SECRET) end
end
-- Blizzard's hooksecurefunc: (table, name, fn) or (globalName, fn); a post-hook.
function hooksecurefunc(a, b, c)
  if type(a) == "string" then
    local orig = _G[a]
    _G[a] = function(...) local r = orig(...) b(...) return r end
  else
    local orig = a[b]
    a[b] = function(...) local r = orig(...) c(...) return r end
  end
end
MYNAME, MYSURNAME = "Tokenone", "Placeholder"
function UnitName(u) return MYNAME, MYSURNAME end
PURSE = 5000000
function GetMoney() return PURSE end
-- Send frame
SEND = { money = 0, cod = 0, price = 30, items = {} }   -- items[slot] = { id, n }
calls = {}
function SendMail(to, subject, body) calls[#calls + 1] = { "SendMail", to } end
function GetSendMailMoney() return SEND.money end
function GetSendMailCOD() return SEND.cod end
function GetSendMailPrice() return SEND.price end
function HasSendMailItem(i) return SEND.items[i] ~= nil end
function GetSendMailItem(i) local s = SEND.items[i] if not s then return nil end return "item", s[1], 1, s[2], 1 end
ATTACHMENTS_MAX_SEND = 12
-- Inbox: INBOX[i] = { sender, subject, money, cod, returned, canReply, invoice }
INBOX = {}
function GetInboxNumItems() return #INBOX, #INBOX end
function GetInboxHeaderInfo(i)
  local m = INBOX[i]
  if not m then return nil end
  return nil, nil, m.sender, m.subject or "hi", m.money or 0, m.cod or 0, 30, 0, true, m.returned or false, false,
    m.canReply ~= false, false
end
function GetInboxInvoiceInfo(i) local m = INBOX[i] return m and m.invoice or nil end
function GetInboxItem() return nil end
function TakeInboxMoney(i) calls[#calls + 1] = { "TakeInboxMoney", i } end
function AutoLootMailItem(i) calls[#calls + 1] = { "AutoLootMailItem", i } end
AUCTION_SOLD_MAIL_SUBJECT = "Auction successful: %s"
AUCTION_EXPIRED_MAIL_SUBJECT = "Auction expired: %s"
AUCTION_REMOVED_MAIL_SUBJECT = "Auction cancelled: %s"
"""

GUID = "Player-1-00000001"


def boot(bank=True, house=114):
    rt, ns = p1.boot(extra=WORLD)
    g = rt.globals()
    if bank:
        assert ns.Role.Set("bank")
    if house:
        ns.Ledger.NoteHouse(house)
    # The other own characters as they would have recorded themselves at their own logins.
    rt.execute("""return function(ns)
      ns.db.names = ns.db.names or {}
      ns.db.roles = ns.db.roles or {}
      ns.db.names["Player-1-000000BB"] = "%s"
      ns.db.names["Player-1-000000CC"] = "%s"
      ns.db.roles["Player-1-000000BB"] = "bank"
      ns.db.charHouse = ns.db.charHouse or {}
      ns.db.charHouse["Player-1-000000BB"] = 117
    end""" % (ALT_BW, MAIN))(ns)
    return rt, ns, g


def last(ns):
    l = ns.db.ledger
    return l[len(l)] if len(l) else None


def rows(ns, kind):
    return [e for e in ns.db.ledger.values() if e.kind == kind]


def no_names(row):
    for k, v in row.items():
        for n in NAMES:
            assert n.lower() not in str(v).lower() and n.lower() not in str(k).lower(), (k, v)


def send(rt, g, to, money=0, cod=0, price=30, items=None):
    rt.execute("SEND = { money = %d, cod = %d, price = %d, items = {} }" % (money, cod, price))
    for slot, (i, n) in (items or {}).items():
        rt.execute("SEND.items[%d] = { %d, %d }" % (slot, i, n))
    g.SendMail(to, "subject", "")


def test_names_written_at_login():
    rt, ns, g = boot()
    g.fire("PLAYER_ENTERING_WORLD")
    assert ns.db.names[GUID] == ME
    g.MYNAME = rt.eval("SECRET")
    ns.db.names[GUID] = None
    assert ns.MailLog.NoteSelf() is None and ns.db.names[GUID] is None      # secret: nothing, retried next login
    g.MYNAME, g.MYSURNAME = "Tokenone", None
    assert ns.MailLog.NoteSelf() == "Tokenone"                                # no surname: the name alone


def test_role_of():
    rt, ns, g = boot()
    g.fire("PLAYER_ENTERING_WORLD")
    R = ns.MailLog.RoleOf
    assert R(ALT_BW) == "bank:117" and R(ALT_BW.upper()) == "bank:117" and R("  tokentwo   placeholder-Realm ") == "bank:117"
    assert R(MAIN) == "main" and R(STRANGER) == "other" and R(None) == "other" and R("") == "other"
    assert R(ME) == "bank:114"                                                 # this character: a bank alt at 114
    assert R("Tokentwo") == "bank:117"                                         # unique first name
    ns.db.names["Player-1-000000DD"] = "Tokentwo Otherone"
    assert R("Tokentwo") == "other"                                            # ambiguous first name
    ns.db.charHouse["Player-1-000000BB"] = None
    assert R(ALT_BW) == "bank"                                                 # house not known yet
    assert R(rt.eval("SECRET")) == "other"


def test_send_success_writes_one_row_without_names():
    rt, ns, g = boot(house=117)
    g.fire("PLAYER_ENTERING_WORLD")
    n0 = len(ns.db.ledger)
    send(rt, g, "Tokenone Placeholder", money=1000000, price=1000030)          # gold to ... this name is our own row
    send(rt, g, "Tokentwo Placeholder", money=1500000, price=1500030)          # price = postage + gold (D-108)
    assert len(ns.db.ledger) == n0                                             # nothing until the server says sent
    g.fire("MAIL_SEND_SUCCESS")
    e = last(ns)
    assert len(ns.db.ledger) == n0 + 1 and e.kind == "mail" and e.money == 1500000 and e.postage == 30
    assert e.toRole == "bank:117" and e.house == 117 and e.book == "bank" and e.qty == 0 and e.itemID is None
    assert e.cod is None and e.attach is None and e.units == 0 and e.src == "MAIL_SEND_SUCCESS"
    no_names(e)
    g.fire("MAIL_SEND_SUCCESS")                                                # a second success without a send: nothing
    assert len(ns.db.ledger) == n0 + 1
    # Items: slots merged by item id in slot order; COD kept
    send(rt, g, MAIN, cod=50000, price=90, items={1: (2772, 20), 3: (4338, 5), 2: (2772, 10)})
    g.fire("MAIL_SEND_SUCCESS")
    e = last(ns)
    assert e.attach == "2772:30;4338:5" and e.units == 35 and e.cod == 50000 and e.toRole == "main" and e.money == 0
    no_names(e)
    # A plain letter still pays postage
    send(rt, g, STRANGER)
    g.fire("MAIL_SEND_SUCCESS")
    assert last(ns).toRole == "other" and last(ns).postage == 30


def test_send_failures_are_not_logged():
    rt, ns, g = boot()
    n0 = len(ns.db.ledger)
    send(rt, g, ALT_BW, money=100)
    g.fire("MAIL_FAILED", None)
    g.fire("MAIL_SEND_SUCCESS")
    send(rt, g, ALT_BW, money=100)
    g.fire("SECURE_TRANSFER_CANCEL")                                           # the confirm was refused
    g.fire("MAIL_SEND_SUCCESS")
    send(rt, g, ALT_BW, money=100)
    g.now = g.now + ns.MailLog.SEND_TIMEOUT + 1
    g.fire("MAIL_SEND_SUCCESS")
    assert len(ns.db.ledger) == n0
    # Within the timeout (the stranger confirm's wait): logged
    send(rt, g, ALT_BW, money=100)
    g.now = g.now + ns.MailLog.SEND_TIMEOUT - 1
    g.fire("MAIL_SEND_SUCCESS")
    assert len(ns.db.ledger) == n0 + 1
    # Wuwei calls nothing itself: every SendMail is the test's own
    assert [c[1] for c in g.calls.values()] == ["SendMail"] * 4


def inbox(rt, *mails):
    rt.execute("INBOX = {}")
    for m in mails:
        rt.execute("INBOX[#INBOX + 1] = " + m)


def money_in(g, c):
    g.PURSE = g.PURSE + c
    g.fire("PLAYER_MONEY")


def test_take_money_from_a_player_letter():
    rt, ns, g = boot()
    n0 = len(ns.db.ledger)
    inbox(rt, '{ sender = "%s", money = 1000000 }' % ALT_BW)
    g.TakeInboxMoney(1)
    assert len(ns.db.ledger) == n0                                             # not until the gold lands
    money_in(g, 1000000)
    e = last(ns)
    assert e.kind == "mail_in" and e.money == 1000000 and e.fromRole == "bank:117" and e.src == "PLAYER_MONEY"
    assert e.book == "bank" and e.house == 114 and e.itemID is None
    no_names(e)
    # A take that never lands (refused, or the stranger confirm declined) writes nothing; a different rise isn't it
    inbox(rt, '{ sender = "%s", money = 7000 }' % MAIN)
    g.TakeInboxMoney(1)
    money_in(g, 6999)
    g.fire("SECURE_TRANSFER_CANCEL")
    money_in(g, 7000)
    assert len(rows(ns, "mail_in")) == 1
    # Timeout
    g.TakeInboxMoney(1)
    g.now = g.now + ns.MailLog.TAKE_TIMEOUT + 1
    money_in(g, 7000)
    assert len(rows(ns, "mail_in")) == 1


def test_invoices_and_system_mail_are_not_doubled():
    rt, ns, g = boot()
    inbox(rt, '{ sender = "Horde Auction House", subject = "Auction successful: Iron Ore", money = 9000, invoice = "seller" }',
          '{ sender = "Horde Auction House", subject = "Outbid on Iron Ore", money = 500, canReply = false }',
          '{ sender = "%s", money = 20000 }' % MAIN,
          '{ sender = "%s", money = 300, returned = true, canReply = false }' % STRANGER)
    # Open All: each take lands on its own
    for i, c in ((1, 9000), (2, 500), (3, 20000), (4, 300)):
        g.AutoLootMailItem(i) if i % 2 else g.TakeInboxMoney(i)
        money_in(g, c)
    got = [(e.money, e.fromRole, e.returned) for e in rows(ns, "mail_in")]
    assert got == [(20000, "main", None), (300, "other", True)], got
    # Two takes landing in one rise (a lagging server): the oldest run that sums to the rise
    inbox(rt, '{ sender = "%s", money = 100 }' % ALT_BW, '{ sender = "%s", money = 250 }' % MAIN)
    g.TakeInboxMoney(1)
    g.TakeInboxMoney(2)
    money_in(g, 350)
    got = [(e.money, e.fromRole) for e in rows(ns, "mail_in")][-2:]
    assert got == [(100, "bank:117"), (250, "main")], got
    for e in ns.db.ledger.values():
        no_names(e)


def test_gold_snapshot_and_stock_line():
    rt, ns, g = boot()
    g.PURSE = 1234567
    s = ns.Inventory.Scan("login")
    assert s.money.c == 1234567 and s.money.ts == g.server
    lines = [p1.strip_colors(x) for x in ns.Inventory.Slash("").values()]
    assert "stock gold: 123g 45s 67c (0m ago)" in lines, lines
    g.PURSE = rt.eval("SECRET")
    s = ns.Inventory.Scan("change")
    assert s.money.c == 1234567                                                # a secret read keeps the last value
    g.PURSE = 99
    g.fire("PLAYER_MONEY")                                                     # debounced scan (no C_Timer here: at once)
    assert ns.Inventory.Mine().money.c == 99
    rt2, ns2, g2 = boot(bank=False)
    assert ns2.Inventory.Scan("login") is None                                 # bank alts only


def test_ledger_mail_line_and_cash_unchanged():
    rt, ns, g = boot()
    ns.Ledger.SetEpoch(1500000, g.server - 10)
    before = ns.Ledger.PnL().epoch.cash
    send(rt, g, ALT_BW, money=400000, price=400030)                            # to the other bank alt
    g.fire("MAIL_SEND_SUCCESS")
    send(rt, g, MAIN, money=1000, price=1030)                                  # to a main: leaves the bank book
    g.fire("MAIL_SEND_SUCCESS")
    inbox(rt, '{ sender = "%s", money = 250000 }' % ALT_BW, '{ sender = "%s", money = 50000 }' % MAIN)
    g.TakeInboxMoney(1)
    money_in(g, 250000)
    g.TakeInboxMoney(2)
    money_in(g, 50000)
    r = ns.Ledger.PnL()
    ep = r.epoch
    assert ep.cash == before                                                   # existing figure unchanged
    pt = ep.post
    assert (pt.letters, pt.postage, pt.bankSent, pt.bankGot, pt.outOther, pt.inOther) == (2, 60, 400000, 250000, 1000, 50000)
    assert ep.transit == 150000 and ep.cashMail == before - 60 + 50000 - 1000
    line = p1.strip_colors(ns.Ledger.PostLine(r))
    assert line.startswith("mail since epoch: postage 60c (2 letters)") and "in transit ~15g" in line, line
    assert r.counts.mail == 2 and r.counts.mail_in == 2 and r.spent == 0 and r.realized == 0
    # On a main (not a bank alt while one exists): the rows are book main and stay out of the trading totals
    ns.Role.Set("none")
    send(rt, g, ALT_BW, money=5, price=30)
    g.fire("MAIL_SEND_SUCCESS")
    assert last(ns).book == "main" and ns.Ledger.PnL().epoch.post.letters == 2


def test_source_never_calls_mail_actions():
    src = (ROOT / "MailLog.lua").read_text()
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    for bad in (r"\bSendMail\s*\(", r"TakeInboxMoney\s*\(", r"AutoLootMailItem\s*\(", r"C_SecureTransfer",
                r"TakeInboxItem", r"DeleteInboxItem", r"ReturnInboxItem", r"SetCVar", r"SetBinding"):
        assert not re.search(bad, code), bad
    assert re.search(r"^MailLog\.lua$", (ROOT / "Wuwei_Forever.toc").read_text(), re.M)
    # db writes: names (the role map) and ledger rows via Ledger.AddMoney only
    writes = set(re.findall(r"\bdb\.(\w+)\s*=", code))
    assert writes <= {"names"}, writes


def test_d108_postage_excludes_attached_gold_and_old_rows_are_repaired():
    rt, ns, g = boot(house=117)
    g.fire("PLAYER_ENTERING_WORLD")
    send(rt, g, "Tokentwo Placeholder", money=1500000, price=1500180, items={1: (2772, 6)})
    g.fire("MAIL_SEND_SUCCESS")
    assert last(ns).money == 1500000 and last(ns).postage == 180
    # Rows logged before 0.25.0 carried the gold in postage; Repair4 takes it out once
    old = rt.eval("{ kind = 'mail', money = 1500000, postage = 1500180, ts = 1 }")
    plain = rt.eval("{ kind = 'mail', money = 0, postage = 30, ts = 2 }")
    tiny = rt.eval("{ kind = 'mail', money = 10, postage = 30, ts = 3 }")      # already right: under money + 30c
    add = rt.eval("function(ns, e) table.insert(ns.db.ledger, e) end")
    for e in (old, plain, tiny):
        add(ns, e)
    ns.db.ledgerRepair = 3
    assert ns.Ledger.Repair4() == 1
    assert old.postage == 180 and old.repaired and plain.postage == 30 and tiny.postage == 30
    assert ns.Ledger.Repair4() == 0                                            # one-time


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-104 harness: OK")


if __name__ == "__main__":
    main()

