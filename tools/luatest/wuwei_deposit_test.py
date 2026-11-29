"""Deposit harness for addons/Wuwei (Ledger.lua, SPEC D-085).

  uv run --no-project --with lupa python tools/luatest/wuwei_deposit_test.py
Covers: the deposit is computed in the StartPost post-hook (D-093) and stored on the post (split over the auctions
of a non-commodity batch); an unreadable or secret deposit stores nothing; an expired post's deposit is a realized
cost; since-epoch cash pays deposits out and takes sale refunds back, capped at what was recorded as paid.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_phase2_test as p2  # noqa: E402

ME = "Player-1-00000001"


def boot():
    rt, ns = p1.boot(extra=p2.EXTRA + "\ndate = os.date\n")
    g = rt.globals()
    ah = g.mkAH2()
    g.fire("AUCTION_HOUSE_SHOW")
    return rt, ns, g, ah


def entries(ns):
    t = ns.db.ledger
    return [t[i] for i in range(1, len(t) + 1)]


def test_deposit_stored_on_posts():
    """D-093: the StartPost post-hook sees the arguments (the frame is already cleared) and computes the deposit from them.
    Mock quotes: commodity 100 x qty x duration, item 50 x qty x duration."""
    rt, ns, g, ah = boot()
    cf, itf = ah.CommoditiesSellFrame, ah.ItemSellFrame
    cf.StartPost(cf, g.mkLoc(4338), 2, 30, 400)                           # duration 2, 30 units
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 901)
    itf.StartPost(itf, g.mkLoc(4304), 1, 3, None, 8000)                   # 3 auctions at duration 1: 150 split 50 each
    for a in (910, 911, 912):
        g.fire("AUCTION_HOUSE_AUCTION_CREATED", a)
    posts = [e for e in entries(ns) if e.kind == "post"]
    assert [(e.auctionID, e.deposit) for e in posts] == [(901, 6000), (910, 50), (911, 50), (912, 50)], \
        [(e.auctionID, e.deposit) for e in posts]
    assert all(e.src == "AUCTION_HOUSE_AUCTION_CREATED" and e.inferred is None and e.depEst is None for e in posts)


def test_plain_post_never_calls_cache_pending_post():
    """Regression (P-023): Blizzard's StartPost calls CachePendingPost only when PostCommodity/PostItem returned
    needsConfirmation = true. A plain post goes StartPost -> ClearPost, so the old CachePendingPost hook never fired
    and every post was inferred from the owned list with no deposit (305 of 305 rows on the owner's ledger)."""
    rt, ns, g, ah = boot()
    cf = ah.CommoditiesSellFrame
    rt.execute("cachePendingCalls = 0 AuctionHouseFrame.CommoditiesSellFrame.CachePendingPost = function() cachePendingCalls = cachePendingCalls + 1 end")
    cf.StartPost(cf, g.mkLoc(4338), 2, 10, 400)                           # a plain post: no confirmation, no CachePendingPost
    assert g.cachePendingCalls == 0
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 7)
    e = [x for x in entries(ns) if x.kind == "post"][0]
    assert e.src == "AUCTION_HOUSE_AUCTION_CREATED" and e.deposit == 2000 and e.inferred is None, dict(e)


def test_confirmation_flow_and_stale_post():
    rt, ns, g, ah = boot()
    cf = ah.CommoditiesSellFrame
    cf.StartPost(cf, g.mkLoc(4338), 3, 5, 400)                            # warning dialog; the player confirms later
    g.now += 60
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 1)
    cf.StartPost(cf, g.mkLoc(4338), 3, 5, 400)                            # a post that never produced an auction
    g.now += ns.Ledger.PENDING_TTL + 1
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 2)                            # someone else's auction: not ours
    posts = [e for e in entries(ns) if e.kind == "post"]
    assert [(e.auctionID, e.deposit) for e in posts] == [(1, 1500)], [(e.auctionID, e.deposit) for e in posts]


def test_inferred_post_gets_an_estimated_deposit():
    """No StartPost seen (posted by another addon, or the hook is missing): a commodity gets depEst from the time left."""
    rt, ns, g, ah = boot()
    snap = lambda *a: setattr(g, "owned", rt.eval("{" + ",".join(a) + "}"))
    A = lambda i, item, q, price, left: ("{ auctionID = %d, itemKey = { itemID = %d }, quantity = %d, buyoutAmount = %d, "
                                         "timeLeftSeconds = %d, status = 0 }" % (i, item, q, price, left))
    rt.execute("C_AuctionHouse.GetItemKeyInfo = function(key) return { isCommodity = key.itemID ~= 4304 } end")
    snap()
    g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")    # baseline (an empty first list is ignored)
    snap(A(31, 4338, 10, 400, 86000), A(32, 4338, 10, 400, 30000), A(33, 4338, 10, 400, 5000), A(34, 4338, 10, 400, 3600), A(36, 4338, 10, 400, 20000),
         A(35, 4304, 1, 8000, 86000))
    g.fire("OWNED_AUCTIONS_UPDATED")
    by = {e.auctionID: e for e in entries(ns) if e.kind == "post"}
    assert by[31].inferred and by[31].depEst and by[31].deposit == 100 * 10 * 3     # 24 h
    assert by[32].deposit == 100 * 10 * 3                                            # > 8 h left: the 24 h index
    assert by[36].deposit == 100 * 10 * 2                                            # 2 to 8 h left: the 8 h index
    assert by[33].deposit == 100 * 10 * 1 and by[34].deposit == 100 * 10 * 1         # 2 h or less: the 2 h index
    assert by[35].deposit is None and by[35].depEst is None                          # an item: needs its ItemLocation


def test_unreadable_or_secret_deposit_is_nil():
    rt, ns, g, ah = boot()
    cf = ah.CommoditiesSellFrame
    rt.execute("C_AuctionHouse.CalculateCommodityDeposit = function() error('boom') end")
    cf.StartPost(cf, g.mkLoc(4338), 2, 5, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 1)
    rt.execute("issecretvalue = function(v) return v == 777 end;"
               "C_AuctionHouse.CalculateCommodityDeposit = function() return 777 end")
    cf.StartPost(cf, g.mkLoc(4338), 2, 5, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 2)
    assert all(e.deposit is None for e in entries(ns) if e.kind == "post")


def test_epoch_cash_and_lost_deposits():
    rt, ns, g, ah = boot()
    Lg = ns.Ledger
    Lg.Clear()
    rt.execute(f"WuweiDB.roles = {{ ['{ME}'] = 'bank' }}")
    Lg.SetEpoch(1500000, g.server - 1)
    Lg.Add("buy", 7976, 2, 40000, "test")
    Lg.Add("post", 7976, 1, 60000, "test", rt.eval("{ auctionID = 5, deposit = 2000 }"))
    Lg.Add("post", 7976, 1, 60000, "test", rt.eval("{ auctionID = 6, deposit = 2000 }"))
    Lg.Add("post", 4304, 1, 9000, "test", rt.eval("{ auctionID = 7 }"))      # before D-085: no deposit
    Lg.Add("expired", 7976, 1, 60000, "test", rt.eval("{ auctionID = 6 }"))
    Lg.Add("sold", 7976, 1, 60000, "test", rt.eval("{ auctionID = 5 }"))
    Lg.Add("invoice", 7976, 1, 60000, "MAIL",
           rt.eval("{ outcome = 'sold', gross = 60000, deposit = 2000, cut = 9000, net = 53000 }"))
    Lg.Add("invoice", 4304, 1, 9000, "MAIL",                               # refund for the unrecorded post
           rt.eval("{ outcome = 'sold', gross = 9000, deposit = 3000, cut = 1350, net = 10650 }"))
    ep = Lg.PnL().epoch
    assert ep.depPaid == 4000 and ep.depLost == 2000 and ep.depUnknown == 1 and ep.depRefund == 5000
    # cash = capital - spent + (gross - cut) - paid + min(refund, paid)
    assert ep.cash == 1500000 - 80000 + (60000 - 9000 + 9000 - 1350) - 4000 + 4000, ep.cash
    assert ep.realized == ep.netRevenue - ep.cogs - 2000
    line = p1.strip_colors(Lg.EpochLine())
    assert "deposits lost" in line and "1 post without a recorded deposit" in line, line
    assert Lg.PnL().depLost == 2000


def main():
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei deposit harness: OK")


if __name__ == "__main__":
    main()
