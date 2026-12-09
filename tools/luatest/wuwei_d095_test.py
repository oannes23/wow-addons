"""Wuwei 0.21.1 (SPEC D-095, D-096): owned-list completeness and phantom repair, the post fill's item key, the post
trace and price guard, the single owned-auction query and the sell line's bag count.

  uv run --no-project --with lupa python tools/luatest/wuwei_d095_test.py
Reuses the Phase 1/2, keys and carry mocks.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_phase2_test as p2  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402

snap, A = p2.snap, p2.A
strip = p1.strip_colors

FULL = r"""
fullOwned = true
C_AuctionHouse.HasFullOwnedAuctionResults = function() return fullOwned end
"""


def ledger_boot():
    rt, ns = p1.boot(extra=p2.EXTRA + FULL)
    g = rt.globals()
    g.mkAH2()
    g.fire("AUCTION_HOUSE_SHOW")
    return rt, ns, g


def kinds(g):
    return [(e.kind, e.auctionID) for e in g.WuweiDB.ledger.values()]


def posted(rt, g):
    """Baseline the character, then two auctions of ours appear (inferred posts 1 and 2)."""
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")       # baselined (2nd empty list)
    snap(rt, g, A(1, 4338, 5, 400, 9000), A(2, 2589, 10, 40, 9000)); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 1), ("post", 2)], kinds(g)


def test_interim_empty_list_books_nothing():
    """11-30: an empty list between two full ones (a second query answering) booked every auction sold, then posted again."""
    rt, ns, g = ledger_boot()
    posted(rt, g)
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED")                                          # interim: empty
    snap(rt, g, A(1, 4338, 5, 400, 8900), A(2, 2589, 10, 40, 8900)); g.fire("OWNED_AUCTIONS_UPDATED")
    g.fire("AUCTION_HOUSE_CLOSED")                                                          # visit ended on a full list
    assert kinds(g) == [("post", 1), ("post", 2)], kinds(g)


def test_incomplete_list_books_nothing():
    rt, ns, g = ledger_boot()
    posted(rt, g)
    g.fullOwned = False
    snap(rt, g, A(1, 4338, 5, 400, 8900)); g.fire("OWNED_AUCTIONS_UPDATED")                # 2 missing, list not complete
    g.fire("AUCTION_HOUSE_CLOSED")
    assert kinds(g) == [("post", 1), ("post", 2)], kinds(g)
    g.fullOwned = True                                                                     # next visit, complete: 2 is gone
    g.fire("AUCTION_HOUSE_SHOW"); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 1), ("post", 2), ("sold", 2)], kinds(g)


def test_visit_ending_empty_resolves_at_close():
    rt, ns, g = ledger_boot()
    posted(rt, g)
    g.server += 100
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 1), ("post", 2)]                                          # not on arrival
    g.fire("AUCTION_HOUSE_CLOSED")
    assert kinds(g) == [("post", 1), ("post", 2), ("sold", 1), ("sold", 2)], kinds(g)
    g.fire("AUCTION_HOUSE_CLOSED")                                                          # once
    assert len(g.WuweiDB.ledger) == 4


def test_reappearing_auction_undoes_the_guess():
    """A list that claims to be complete but isn't: the guess is booked, then undone when the auction is listed again."""
    rt, ns, g = ledger_boot()
    posted(rt, g)
    snap(rt, g, A(1, 4338, 5, 400, 8900)); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 1), ("post", 2), ("sold", 2)]
    snap(rt, g, A(1, 4338, 5, 400, 8800), A(2, 2589, 10, 40, 8800)); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 1), ("post", 2)], kinds(g)                                # no phantom post either
    rec = g.WuweiDB.ledgerState.owned[2]
    assert rec.qty == 10 and not rec.done and rec.itemID == 2589
    # A real vanish later still resolves
    g.server += 100
    snap(rt, g, A(1, 4338, 5, 400, 8700)); g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g)[-1] == ("sold", 2)


def test_repair3_drops_phantom_pairs():
    rt, ns, g = ledger_boot()
    g.WuweiDB.ledgerRepair = 2
    g.WuweiDB.ledger = rt.eval("""{
      { ts = 1, kind = "post", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "AUCTION_HOUSE_AUCTION_CREATED" },
      { ts = 2, kind = "expired", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "OWNED_AUCTIONS_UPDATED", settled = true, wasKind = "sold" },
      { ts = 2, kind = "post", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "OWNED_AUCTIONS_UPDATED", inferred = true },
      { ts = 3, kind = "sold", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "OWNED_AUCTIONS_UPDATED", inferred = true },
      { ts = 3, kind = "post", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "OWNED_AUCTIONS_UPDATED", inferred = true },
      { ts = 4, kind = "post", itemID = 5482, qty = 1, unit = 20000, house = 114, auctionID = 8, src = "AUCTION_HOUSE_AUCTION_CREATED" },
      { ts = 5, kind = "sold", itemID = 5482, qty = 1, unit = 20000, house = 114, auctionID = 8 },
      { ts = 6, kind = "expired", itemID = 20576, qty = 1, unit = 13585, house = 114, auctionID = 7, src = "OWNED_AUCTIONS_UPDATED", inferred = true },
      { ts = 7, kind = "invoice", itemID = 20576, qty = 1, house = 114, outcome = "expired", at = 7, settles = 7 },
    }""")
    n = ns.Ledger.Repair3()
    assert n == 4, n
    got = [(e.kind, e.auctionID, e.src) for e in g.WuweiDB.ledger.values()]
    assert got == [("post", 7, "AUCTION_HOUSE_AUCTION_CREATED"), ("post", 8, "AUCTION_HOUSE_AUCTION_CREATED"),
                   ("sold", 8, None), ("expired", 7, "OWNED_AUCTIONS_UPDATED"), ("invoice", None, None)], got
    inv = g.WuweiDB.ledger[5]
    assert inv.settles is None                                                             # freed from the phantom
    ns.Ledger.Settle()
    assert g.WuweiDB.ledger[4].settled and inv.settles == 7                                # the real expiry takes it
    assert ns.Ledger.Repair3() == 0                                                        # one-time


def test_one_owned_query_per_visit():
    rt, ns = p1.boot(extra=p2.EXTRA + FULL)
    g = rt.globals()
    rt.execute("local ns = ...; ns.PLAN = ns.PLAN or {}", ns)
    ns.PLAN.reposts = rt.eval("{ items = { { auction = 9, item = 4338, house = 114, ours = 500, suggest = 450, min = 300 } } }")
    g.mkAH2()
    g.fire("AUCTION_HOUSE_SHOW")
    assert g.queried == 1, g.queried                                                       # the ledger's, not a second one
    g.WuweiDB.ledgerQuery = False
    g.fire("AUCTION_HOUSE_SHOW")
    assert g.queried == 2, g.queried                                                       # ledger query off: repost asks


PET = r"""
C_AuctionHouse.GetItemKeyFromItem = function(loc)
  if loc.itemID == 11474 then return { itemID = 82800, battlePetSpeciesID = 7, itemLevel = 1 } end
  return { itemID = loc.itemID, itemLevel = 1 }
end
"""


def carry_boot():
    rt, ns, g = pc.boot()
    rt.execute(PET)
    items = ns.CARRY["items"]
    items[len(items) + 1] = rt.eval("{ id = 11474, buyMax = 1200, qty = 0, ask = 7999 }")
    pc.at_blackwater(g)
    g.AuctionHouseFrame.shown = True
    return rt, ns, g


def test_fill_uses_the_items_own_key():
    """A pet item's sell key isn't its item id: the old check kept the verdict on "wait", so the box never filled."""
    rt, ns, g = carry_boot()
    ah = g.AuctionHouseFrame
    rt.execute("ITEMS[82800] = { { 8000 } }")
    itf = ah.ItemSellFrame
    g.mkPriceInput(itf)
    itf.shown = True; itf.item = g.mkLoc(11474); itf.dur = 2; itf.qty = 1; itf.price = 8000
    itf.listDisplayedItemKey = rt.eval("{ itemID = 82800, battlePetSpeciesID = 7 }")
    itf.UpdatePostState(itf)
    g.Wuwei_Accept()                                          # D-101: the key sets it
    assert itf.price == 7999, (itf.price, list(ns.Post.trace.values()))
    assert "the price is already" in pc.box(g), pc.box(g)
    assert any("set: 11474 8000 -> 7999 ok" in t for t in ns.Post.trace.values()), list(ns.Post.trace.values())
    # During a pick the next item's listings aren't loaded yet: no judgement on the previous item's
    live = ns.Carry.Live(itf, False, 16051, 87000, g.mkLoc(16051))
    assert not live.ready


def test_debug_lines_and_recorded_errors():
    rt, ns, g = carry_boot()
    ah = g.AuctionHouseFrame
    rt.execute("ITEMS[82800] = { { 8000 } }")
    itf = ah.ItemSellFrame
    g.mkPriceInput(itf)
    itf.shown = True; itf.item = g.mkLoc(11474); itf.price = 8000
    itf.UpdatePostState(itf)
    lines = [strip(x) for x in ns.Post.DebugLines().values()]
    assert any(x.startswith("item 11474 · item · box 8000") for x in lines), lines
    assert any(x.startswith("carry 114->117 ask 7999 · key 82800/7 · live ready true lowest 8000") for x in lines), lines
    assert any(x.startswith("verdict post price 7999") for x in lines), lines
    saved = ns.Post.Compute
    rt.execute("local ns = ...; ns.Post.Compute = function() error('boom') end", ns)
    itf.UpdatePostState(itf)
    assert "boom" in (ns.Post.lastError or ""), ns.Post.lastError
    ns.Post.Compute = saved
    assert any("last error" in strip(x) for x in ns.Post.DebugLines().values())


def test_price_guard():
    rt, ns, g = carry_boot()
    G = ns.Post.Guard
    assert G(81300, 151300, None).startswith("CHECK PRICE: 8g 13s is under 60% of the cheapest listing 15g 13s")
    assert G(690090, 10100, None).startswith("CHECK PRICE: 69g 90c is over 3x the cheapest listing 1g 1s")
    assert G(6990, 10100, None) is None and G(10000, 10100, None) is None
    assert G(5000000, None, 7999).startswith("CHECK PRICE") and G(9000, None, 7999) is None
    assert G(0, 100, None) is None
    # In the box: a typed slip shows in red
    ah = g.AuctionHouseFrame
    rt.execute("ITEMS[16051] = { { 151300 } }")
    itf = ah.ItemSellFrame
    g.mkPriceInput(itf)
    itf.shown = True; itf.item = g.mkLoc(16051); itf.price = 81300
    itf.listDisplayedItemKey = g.C_AuctionHouse.MakeItemKey(16051)
    itf.UpdatePostState(itf)
    assert "! CHECK PRICE: 8g 13s is under 60%" in pc.box(g), pc.box(g)


def test_sell_line_counts_bags():
    rt, ns, g = carry_boot()
    rt.execute("C_Item.GetItemCount = function(id) return id == 11474 and 5 or 0 end")
    ns.Keys.Rebuild()
    q = ns.Keys.state.queue
    i = next(k for k, p in q.items() if p.id == 11474)
    ns.Keys.state.idx = i
    head, _ = ns.Keys.BannerText()
    assert "Sprite" in head or "11474" in head or "item" in head
    assert " ×5 in bags" in strip(head) and "×0" not in strip(head), strip(head)


def main():
    tests = [v for k, v in globals().items() if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print("Wuwei D-095 harness: OK")


if __name__ == "__main__":
    main()
