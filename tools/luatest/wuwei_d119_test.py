"""Wuwei SPEC D-119: "have N" (Stock.Have, account-wide across the bank alts) in the carry window, the buy banner and
the tooltip, and the relist-trap guard on carry buys.

  uv run --no-project --with lupa python tools/luatest/wuwei_d119_test.py
Reuses the carry mocks (line 7976: buy limit 4g90s, qty 2, ask 9g88s; Horde = Orgrimmar, Blackwater = Gadgetzan).
Two bank alts: this character (the mock GUID, trades at 114) and BANK2 (trades at 117). Placeholder GUIDs only.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402

pk = pc.pk
strip = p1.strip_colors
ME, BANK2, MAIN = "Player-1-00000001", "Player-1-00000002", "Player-1-00000003"

WORLD = r"""
local ns = ...
LIVE = {}
C_Item.GetItemCount = function(id, bank) assert(not bank) return LIVE[id] or 0 end
local now = GetServerTime()
WuweiDB.roles = { ["%(me)s"] = "bank", ["%(b2)s"] = "bank" }
WuweiDB.charHouse = { ["%(me)s"] = 114, ["%(b2)s"] = 117 }
WuweiDB.inventory = { chars = {
  ["%(me)s"] = { house = 114, bags = { ts = now - 60, items = { [7976] = 9 } },          -- live bags win for me
                 bank = { ts = now - 20 * 3600, items = { [7976] = 1 } },
                 mail = { ts = now - 100, items = { [7976] = 1 } } },
  ["%(b2)s"] = { house = 117, bags = { ts = now - 3600, items = { [7976] = 2 } },
                 mail = { ts = now - 7200, items = {} } } } }
WuweiDB.ledgerState = { owned = {
  [1] = { itemID = 7976, qty = 3, by = "%(b2)s", expires = now + 3600, house = 117 },     -- listed
  [2] = { itemID = 7976, qty = 1, by = "%(b2)s", expires = now - 600, house = 117 },      -- expired, inbox not read since
  [3] = { itemID = 7976, qty = 5, by = "%(b2)s", done = true },                           -- sold out
  [4] = { itemID = 7976, qty = 2, by = "%(main)s", expires = now + 3600 } } }             -- a main's auction: play
local l = WuweiDB.ledger
l[#l + 1] = { kind = "mail", ts = now - 1800, qty = 0, attach = "7976:2;2589:5", toRole = "bank:117", book = "bank" }
l[#l + 1] = { kind = "mail", ts = now - 9000, qty = 0, attach = "7976:4", toRole = "bank:117", book = "bank" } -- read since
l[#l + 1] = { kind = "mail", ts = now - 1800, qty = 0, attach = "7976:7", toRole = "main", book = "bank" }    -- not a bank alt
l[#l + 1] = { kind = "expired", itemID = 7976, qty = 1, ts = now - 300, house = 117, book = "bank", auctionID = 9 }
""" % {"me": ME, "b2": BANK2, "main": MAIN}


def boot(live=3):
    rt, ns, g = pc.boot()
    rt.execute(WORLD, ns)
    g.LIVE[7976] = live
    ns.Stock.Invalidate()
    return rt, ns, g


def test_have_sums_every_part():
    rt, ns, g = boot()
    h = ns.Stock.Have(7976)
    parts = {k: h[k] for k in ("bags", "bank", "mail", "listed", "returning", "transit", "total")}
    # bags: 3 live here + 2 on the other alt; bank 1; mail 1; listed 3; returning 1 (owned, past expiry) + 1 (ledger
    # expiry after the other alt's last inbox read); transit 2 (the older letter was read since; a main's isn't counted)
    assert parts == {"bags": 5, "bank": 1, "mail": 1, "listed": 3, "returning": 2, "transit": 2, "total": 14}, parts
    assert h.stale and h.oldest == g.server - 20 * 3600
    assert ns.Stock.Text(h) == "have 14* (bags 5 · bank 1 · mail 1 · listed 3 · returning 2 · transit 2 · as of 20h)", \
        ns.Stock.Text(h)
    assert ns.Stock.Text(h, True) == "have 14*"
    # the other alt reads its inbox: the letter and both returns are in that snapshot now, not on their way
    g.WuweiDB.inventory.chars[BANK2].mail.ts = g.server
    h = ns.Stock.Have(7976)
    assert (h.transit, h.returning, h.total) == (0, 0, 10), (h.transit, h.returning, h.total)
    # a fresh bank read: no star; an empty item: "have 0"
    g.WuweiDB.inventory.chars[ME].bank.ts = g.server
    h = ns.Stock.Have(7976)
    assert not h.stale and ns.Stock.Text(h) == "have 10 (bags 5 · bank 1 · mail 1 · listed 3)", ns.Stock.Text(h)
    assert ns.Stock.Text(ns.Stock.Have(424242)) == "have 0"


def test_solo_counts_these_bags_only():
    rt, ns, g = pc.boot()
    rt.execute("C_Item.GetItemCount = function() return 4 end")
    h = ns.Stock.Have(7976)
    assert (h.bags, h.total, h.stale) == (4, 4, False)


def test_have_in_the_tooltip_window_and_banner():
    rt, ns, g = boot(live=0)
    assert strip(ns.Tooltip.Line(7976)).endswith("· wall 18g70s · have 11* · 1h"), strip(ns.Tooltip.Line(7976))
    # the carry window: the total, the parts on hover
    ns.CarryList.Show()
    r1 = g.WuweiCarryListFrame.rows[1]
    assert r1.id == 7976 and r1.have.text == "11*", r1.have.text
    lines = list(ns.CarryList.HaveLines(r1.r).values())
    assert lines[0].startswith("have 11* (bags 2 · bank 1") and lines[1] == "in this character's bags: 0", lines
    # the buy banner at Horde (live bags 0, so the line is queued)
    g.WuweiDB.inventory.chars[ME].bank.ts = g.server
    ns.Keys.Rebuild()
    while ns.Keys.state.queue[ns.Keys.state.idx].id != 7976:
        pk.press(g, "skip")
    ns.Keys.Banner.Refresh()
    head, step = pk.banner(g)
    assert "CARRY" in head and head.endswith("· have 11 (bags 2 · bank 1 · mail 1 · listed 3 · returning 2 · transit 2)"), head


def test_relist_guard_needs_a_second_press():
    rt, ns, g = boot(live=0)
    K = ns.Keys
    K.Rebuild()
    while K.state.queue[K.state.idx].id != 7976:
        pk.press(g, "skip")
    K.Banner.Refresh()
    head, step = pk.banner(g)
    assert step.startswith("Already have 11 ≥ qty 2: a relist, not a buy? Accept twice searches anyway"), step
    n = len(g.printed)
    pk.press(g, "accept")                                                     # first press: says why, searches nothing
    assert len(g.sent) == 0 and K.state.phase == "idle"
    assert "you already have 11, the line's qty is 2" in pk.out_since(g, n), pk.out_since(g, n)
    g.now = g.now + 10                                                        # too late: asks again
    pk.press(g, "accept")
    assert len(g.sent) == 0
    g.now = g.now + 1
    pk.press(g, "accept")                                                     # within 5 s: the search goes out
    assert [s.id for s in g.sent.values()] == [7976] and K.state.phase == "searching"
    assert not pk.banner(g)[1].startswith("Already have"), pk.banner(g)
    # the confirmation lasts the visit; a new visit asks again
    g.fire("AUCTION_HOUSE_CLOSED"); g.fire("AUCTION_HOUSE_SHOW")
    play = [p for p in K.state.queue.values() if p.id == 7976][0]
    assert K.StockGuard(play) is not None


def test_guard_passes_when_stock_is_under_qty():
    rt, ns, g = boot(live=0)
    g.WuweiDB.inventory = None
    g.WuweiDB.ledgerState = None
    g.WuweiDB.ledger = rt.eval("{}")
    ns.Stock.Invalidate()
    K = ns.Keys
    K.Rebuild()
    while K.state.queue[K.state.idx].id != 7976:
        pk.press(g, "skip")
    K.Banner.Refresh()
    assert pk.banner(g)[1].startswith("Accept: search"), pk.banner(g)
    pk.press(g, "accept")
    assert [s.id for s in g.sent.values()] == [7976]


def test_stock_reads_only():
    src = (p1.ROOT / "Stock.lua").read_text()
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    for banned in ("PostItem", "PostCommodity", "Purchase", "TakeInbox", "AutoLootMailItem", "SetCVar", "SetBinding",
                   "PickupContainerItem", "UseContainerItem"):
        assert banned not in code, banned
    assert "db." not in code.replace("db.inventory", "").replace("db.roles", "").replace("db.charHouse", "") \
        .replace("db.ledgerState", ""), "Stock writes nothing"


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-119 harness: OK")


if __name__ == "__main__":
    main()
