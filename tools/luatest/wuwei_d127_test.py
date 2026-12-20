"""Wuwei (SPEC D-127): an owned list cannot judge a post it could not have seen.

  uv run --no-project --with lupa python tools/luatest/wuwei_d127_test.py
A post seen created (AUCTION_HOUSE_AUCTION_CREATED) is judged gone only by a list from a query sent after it, or once
its expiry (known from the post's duration) has passed; a vanish found after that expiry books as expired.
Reuses the Phase 1/2 mocks.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_phase2_test as p2  # noqa: E402

snap, A = p2.snap, p2.A

FULL = r"""
fullOwned = true
C_AuctionHouse.HasFullOwnedAuctionResults = function() return fullOwned end
"""


def boot():
    rt, ns = p1.boot(extra=p2.EXTRA + FULL)
    g = rt.globals()
    ah = g.mkAH2()
    return rt, ns, g, ah


def kinds(g):
    return [(e.kind, e.auctionID) for e in g.WuweiDB.ledger.values()]


def empty_visit_then_post(rt, g, ah):
    """A bank alt with nothing listed opens the AH: the answer is complete and empty (twice, so it is the baseline).
    Then it posts: one 8 h commodity auction and two 8 h item auctions. No new owned list arrives."""
    g.fire("AUCTION_HOUSE_SHOW")
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")
    g.server += 60
    cf, itf = ah.CommoditiesSellFrame, ah.ItemSellFrame
    cf.StartPost(cf, g.mkLoc(4338), 2, 10, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 901)
    itf.StartPost(itf, g.mkLoc(4304), 2, 2, None, 8000)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 910)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 911)
    assert kinds(g) == [("post", 901), ("post", 910), ("post", 911)], kinds(g)


def test_visit_ending_on_the_stale_empty_list_books_nothing():
    """The close used to book every post as sold from the empty list read before them."""
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.fire("AUCTION_HOUSE_CLOSED")
    assert kinds(g) == [("post", 901), ("post", 910), ("post", 911)], kinds(g)
    owned = g.WuweiDB.ledgerState.owned
    for i in (901, 910, 911):
        assert owned[i].unseen and owned[i].qty > 0 and not owned[i].done
        assert owned[i].expires == owned[i].postedAt + 8 * 3600


def test_next_visit_list_shows_them_and_clears_unseen():
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.fire("AUCTION_HOUSE_CLOSED")
    g.server += 600
    g.fire("AUCTION_HOUSE_SHOW")                                          # a fresh query, after the posts
    snap(rt, g, A(901, 4338, 10, 400, 28000), A(910, 4304, 1, 8000, 28000), A(911, 4304, 1, 8000, 28000))
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g) == [("post", 901), ("post", 910), ("post", 911)], kinds(g)   # no phantom post either
    assert not any(g.WuweiDB.ledgerState.owned[i].unseen for i in (901, 910, 911))


def test_next_visit_before_expiry_a_vanish_is_a_sale():
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.fire("AUCTION_HOUSE_CLOSED")
    g.server += 3600
    g.fire("AUCTION_HOUSE_SHOW")
    snap(rt, g, A(901, 4338, 10, 400, 25000), A(911, 4304, 1, 8000, 25000))
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g)[-1] == ("sold", 910) and len(kinds(g)) == 4, kinds(g)


def test_never_seen_and_past_expiry_books_expired_not_sold():
    """The posts ran out while we were away (no expiry event offline): they book as expired from the post's duration.
    Before D-127 such a record had no expiry time, and the guess was always "sold"."""
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.fire("AUCTION_HOUSE_CLOSED")
    g.server += 9 * 3600
    g.fire("AUCTION_HOUSE_SHOW")
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED")
    g.fire("AUCTION_HOUSE_CLOSED")
    assert sorted(kinds(g)[3:]) == [("expired", 901), ("expired", 910), ("expired", 911)], kinds(g)


def test_past_expiry_resolves_even_without_a_newer_query():
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    rt.execute("local ns = ...; ns.db.ledgerQuery = false", ns)          # nobody asks for the list again
    g.server += 9 * 3600
    g.fire("AUCTION_HOUSE_CLOSED")
    assert sorted(kinds(g)[3:]) == [("expired", 901), ("expired", 910), ("expired", 911)], kinds(g)


def test_a_query_after_the_posts_lets_the_list_judge_in_the_same_visit():
    """Opening the Auctions tab (Blizzard calls C_AuctionHouse.QueryOwnedAuctions) after posting: the hook notes it, and
    the answer can book a quick sale at once."""
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.server += 5
    before = ns.Ledger.QueryAt()
    rt.execute("C_AuctionHouse.QueryOwnedAuctions({})")                   # Blizzard's call, not Wuwei's
    assert ns.Ledger.QueryAt() == g.server and ns.Ledger.QueryAt() > before
    snap(rt, g, A(901, 4338, 10, 400, 28000), A(910, 4304, 1, 8000, 28000))
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert kinds(g)[-1] == ("sold", 911) and len(kinds(g)) == 4, kinds(g)


def test_a_list_from_before_the_post_cannot_judge_it():
    """A non-empty list that arrives after a post but answers a query sent before it (no query since) leaves it alone."""
    rt, ns, g, ah = boot()
    g.fire("AUCTION_HOUSE_SHOW")
    snap(rt, g, A(5, 2589, 10, 40, 9000)); g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")
    g.server += 60
    cf = ah.CommoditiesSellFrame
    cf.StartPost(cf, g.mkLoc(4338), 2, 10, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 901)
    g.fire("OWNED_AUCTIONS_UPDATED")                                      # the same old list again
    g.fire("AUCTION_HOUSE_CLOSED")
    assert ("sold", 901) not in kinds(g), kinds(g)
    assert g.WuweiDB.ledgerState.owned[901].unseen


def test_records_from_before_d127_are_judged_as_before():
    rt, ns, g, ah = boot()
    g.fire("AUCTION_HOUSE_SHOW")
    snap(rt, g); g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")
    rt.execute("WuweiDB.ledgerState.owned[77] = { itemID = 4338, qty = 3, unit = 400, house = 114, by = UnitGUID('player') }")
    g.server += 100
    g.fire("AUCTION_HOUSE_CLOSED")
    assert ("sold", 77) in kinds(g), kinds(g)


def test_a_cancel_after_the_post_is_still_confirmed_by_the_close():
    """AUCTION_CANCELED is the server's news, newer than the post: the stale empty list may confirm it."""
    rt, ns, g, ah = boot()
    empty_visit_then_post(rt, g, ah)
    g.fire("AUCTION_CANCELED", 910)
    g.fire("AUCTION_HOUSE_CLOSED")
    assert kinds(g)[3:] == [("cancel", 910)], kinds(g)


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
    print("Wuwei D-127 harness: OK")
