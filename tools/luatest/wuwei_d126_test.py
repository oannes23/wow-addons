"""Wuwei 0.25.0 (SPEC D-126): settlement fixes behind the 12-12 phantom sales.

  uv run --no-project --with lupa python tools/luatest/wuwei_d126_test.py
Reuses the mail harness (wuwei_mail_test.boot). Items, prices and times are made up.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_mail_test as m  # noqa: E402

STACK, SINGLE = 2772, 4338


def boot():
    rt, ns, g = m.boot()
    return rt, ns, g, ns.Ledger


def at(g, t):
    g.server = t


def add(rt, L, kind, item, qty, unit, src, extra):
    return L.Add(kind, item, qty, unit, src, rt.eval("{" + extra + "}"))


def rows(g, auction):
    return [(e.kind, e.qty, bool(e.settled), e.wasKind, bool(e.inferred))
            for e in g.WuweiDB.ledger.values() if e.auctionID == auction and e.kind != "post"]


def test_confirmed_sale_takes_its_invoice():
    """A sale seen as a Sold row left its invoice free; a later auction of the same item and price that expired took
    it and became a phantom sale."""
    rt, ns, g, L = boot()
    at(g, 1000); add(rt, L, "post", STACK, 1, 90000, "AUCTION_HOUSE_AUCTION_CREATED", "auctionID = 1, house = 117")
    at(g, 2000); sold = add(rt, L, "sold", STACK, 1, 90000, "OWNED_AUCTIONS_UPDATED", "auctionID = 1, house = 117")
    at(g, 3000); add(rt, L, "post", STACK, 1, 90000, "AUCTION_HOUSE_AUCTION_CREATED", "auctionID = 2, house = 117")
    at(g, 4000); inv = add(rt, L, "invoice", STACK, 1, 90000, "MAIL", 'outcome = "sold", house = 117, at = 2100')
    assert L.Settle() == 1 and inv.settles == 1 and sold.settled and sold.kind == "sold"
    at(g, 5000); guess = add(rt, L, "expired", STACK, 1, 90000, "OWNED_AUCTIONS_UPDATED",
                             "auctionID = 2, inferred = true, house = 117")
    assert L.Settle() == 0 and (guess.kind, guess.inferred) == ("expired", True)   # the stale sale invoice is taken
    at(g, 6000); ret = add(rt, L, "invoice", STACK, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 5500')
    assert L.Settle() == 1 and rows(g, 2) == [("expired", 1, True, None, False)] and ret.settles == 2
    assert L.Settle() == 0                                                           # idempotent


def test_confirmed_expiry_takes_only_a_return():
    rt, ns, g, L = boot()
    at(g, 1000); add(rt, L, "post", SINGLE, 1, 5000, "AUCTION_HOUSE_AUCTION_CREATED", "auctionID = 3, house = 117")
    at(g, 2000); conf = add(rt, L, "expired", SINGLE, 1, 5000, "AUCTION_HOUSE_AUCTIONS_EXPIRED",
                            "auctionID = 3, house = 117")
    at(g, 3000); s = add(rt, L, "invoice", SINGLE, 1, 5000, "MAIL", 'outcome = "sold", house = 117, at = 2500')
    assert L.Settle() == 0 and s.settles is None and conf.kind == "expired"          # a sale is not its outcome
    r = add(rt, L, "invoice", SINGLE, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 2600')
    assert L.Settle() == 1 and r.settles == 3 and conf.kind == "expired" and conf.settled and s.settles is None


def test_invoice_read_before_the_post_settles_nothing():
    """Auctions were settled by return invoices read before they were posted."""
    rt, ns, g, L = boot()
    at(g, 1000); early = add(rt, L, "invoice", SINGLE, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 900')
    at(g, 2000); add(rt, L, "post", SINGLE, 1, 5000, "AUCTION_HOUSE_AUCTION_CREATED", "auctionID = 4, house = 117")
    at(g, 3000); guess = add(rt, L, "sold", SINGLE, 1, 5000, "OWNED_AUCTIONS_UPDATED",
                             "auctionID = 4, inferred = true, house = 117")
    assert L.Settle() == 0 and early.settles is None and (guess.kind, guess.inferred) == ("sold", True)
    # read after the post, but its arrival estimate is far before it (more than Mail.MAX_DRIFT): not this auction
    at(g, 40000); stale = add(rt, L, "invoice", SINGLE, 1, None, "MAIL",
                              'outcome = "expired", house = 117, at = %d' % (2000 - 7 * 3600))
    assert L.Settle() == 0 and stale.settles is None
    ok = add(rt, L, "invoice", SINGLE, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 30000')
    assert L.Settle() == 1 and ok.settles == 4 and rows(g, 4) == [("expired", 1, True, "sold", False)]


def test_inferred_post_sets_no_time_bound():
    """A post seen only in the owned list carries the time we first saw it, not when it was made: no causality bound."""
    rt, ns, g, L = boot()
    at(g, 1000); inv = add(rt, L, "invoice", SINGLE, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 900')
    at(g, 2000); add(rt, L, "post", SINGLE, 1, 5000, "OWNED_AUCTIONS_UPDATED",
                     "auctionID = 5, inferred = true, house = 117")
    at(g, 3000); add(rt, L, "sold", SINGLE, 1, 5000, "OWNED_AUCTIONS_UPDATED", "auctionID = 5, inferred = true, house = 117")
    assert L.Settle() == 1 and inv.settles == 5


def test_split_sale_and_return():
    """An auction of 2: one sold, one came back. Before D-126 the guess "sold 2" stayed and counted 2."""
    rt, ns, g, L = boot()
    at(g, 1000); add(rt, L, "post", STACK, 2, 95000, "AUCTION_HOUSE_AUCTION_CREATED", "auctionID = 7, house = 117")
    at(g, 3000); add(rt, L, "sold", STACK, 2, 95000, "OWNED_AUCTIONS_UPDATED", "auctionID = 7, inferred = true, house = 117")
    at(g, 3500)
    s = add(rt, L, "invoice", STACK, 1, 95000, "MAIL", 'outcome = "sold", house = 117, at = 2000')
    r = add(rt, L, "invoice", STACK, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 2900')
    assert L.Settle() == 1
    assert rows(g, 7) == [("sold", 1, True, None, False), ("expired", 1, True, "sold", False)], rows(g, 7)
    assert (s.settles, r.settles) == (7, 7)
    kinds = [e.kind for e in g.WuweiDB.ledger.values()]
    assert kinds == ["post", "sold", "expired", "invoice", "invoice"], kinds          # the return right after its sale
    assert L.PnL().grossRevenue == 95000
    assert L.Settle() == 0


def test_split_needs_one_return_of_the_rest():
    rt, ns, g, L = boot()
    at(g, 3000); guess = add(rt, L, "sold", STACK, 3, 95000, "OWNED_AUCTIONS_UPDATED",
                             "auctionID = 8, inferred = true, house = 117")
    add(rt, L, "invoice", STACK, 1, 95000, "MAIL", 'outcome = "sold", house = 117, at = 2000')
    add(rt, L, "invoice", STACK, 1, None, "MAIL", 'outcome = "expired", house = 117, at = 2100')   # 1 + 1 < 3
    assert L.Settle() == 0 and (guess.kind, guess.qty, guess.inferred) == ("sold", 3, True)


def phantom_ledger(rt, g):
    """The shape 0.24 left: confirmed sale 10 never took its invoice; guess 11 (an expiry) took it and became a sale;
    11's own return invoice sits unsettled. Rows 1-2 are an older pairing (20, a guessed expiry its sale invoice settled)."""
    g.WuweiDB.ledger = rt.eval("""{
      { kind = "invoice", ts = 50, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "MAIL", outcome = "sold", at = 40, settles = 20 },
      { kind = "sold", ts = 60, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "OWNED_AUCTIONS_UPDATED", auctionID = 20, settled = true, wasKind = "expired" },
      { kind = "post", ts = 100, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "AUCTION_HOUSE_AUCTION_CREATED", auctionID = 10 },
      { kind = "sold", ts = 200, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "OWNED_AUCTIONS_UPDATED", auctionID = 10 },
      { kind = "invoice", ts = 300, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "MAIL", outcome = "sold", at = 210, settles = 11 },
      { kind = "post", ts = 400, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "AUCTION_HOUSE_AUCTION_CREATED", auctionID = 11 },
      { kind = "invoice", ts = 900, itemID = 2772, qty = 1, house = 117, src = "MAIL", outcome = "expired", at = 800 },
      { kind = "sold", ts = 950, itemID = 2772, qty = 1, unit = 90000, house = 117, src = "OWNED_AUCTIONS_UPDATED", auctionID = 11, settled = true, wasKind = "expired" },
    }""")
    g.WuweiDB.ledgerRepair = 4


def test_repair5_resettles_the_whole_ledger():
    rt, ns, g, L = boot()
    phantom_ledger(rt, g)
    L.SETTLE_WINDOW = 3                                       # the repair opens the window to the whole ledger
    try:
        assert L.Repair5() == 2                               # 20 and 11 were Settle-made
        l = list(g.WuweiDB.ledger.values())
        # 10's post (ts 100) is after row 1 was read (ts 50): 10 takes row 5, its own; guess 20 (no post) takes row 1
        assert rows(g, 10) == [("sold", 1, True, None, False)] and l[4].settles == 10
        assert rows(g, 20) == [("sold", 1, True, "expired", False)] and l[0].settles == 20
        assert rows(g, 11) == [("expired", 1, True, None, False)] and l[6].settles == 11  # guess back to the truth
        assert L.SETTLE_WINDOW == 3 and L.Repair5() == 0 and g.WuweiDB.ledgerRepair == 5
        assert L.PnL().grossRevenue == 2 * 90000             # 20 and 10, not 11
    finally:
        L.SETTLE_WINDOW = 500


def test_repair5_runs_once_at_init():
    rt, ns, g, L = boot()
    phantom_ledger(rt, g)
    L.Init()
    assert g.WuweiDB.ledgerRepair == 5 and rows(g, 11) == [("expired", 1, True, None, False)]


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
    print("Wuwei D-126 harness: OK")
