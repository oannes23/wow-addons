"""Deposit harness for addons/Wuwei (Ledger.lua, SPEC D-085).

  uv run --no-project --with lupa python tools/luatest/wuwei_deposit_test.py
Covers: the sell frame's deposit is read in the CachePendingPost hook and stored on the post (split over the auctions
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
    rt, ns, g, ah = boot()
    cf, itf = ah.CommoditiesSellFrame, ah.ItemSellFrame
    rt.execute("AuctionHouseFrame.CommoditiesSellFrame.GetDepositAmount = function() return 1234 end")
    rt.execute("AuctionHouseFrame.ItemSellFrame.GetDepositAmount = function() return 900 end")
    cf.CachePendingPost(cf, g.mkLoc(4338), 2, 30, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 901)
    itf.CachePendingPost(itf, g.mkLoc(4304), 1, 3, None, 8000)            # 3 auctions: 900 split 300 each
    for a in (910, 911, 912):
        g.fire("AUCTION_HOUSE_AUCTION_CREATED", a)
    posts = [e for e in entries(ns) if e.kind == "post"]
    assert [(e.auctionID, e.deposit) for e in posts] == [(901, 1234), (910, 300), (911, 300), (912, 300)], \
        [(e.auctionID, e.deposit) for e in posts]


def test_unreadable_or_secret_deposit_is_nil():
    rt, ns, g, ah = boot()
    cf = ah.CommoditiesSellFrame
    rt.execute("AuctionHouseFrame.CommoditiesSellFrame.GetDepositAmount = function() error('boom') end")
    cf.CachePendingPost(cf, g.mkLoc(4338), 2, 5, 400)
    g.fire("AUCTION_HOUSE_AUCTION_CREATED", 1)
    rt.execute("issecretvalue = function(v) return v == 777 end;"
               "AuctionHouseFrame.CommoditiesSellFrame.GetDepositAmount = function() return 777 end")
    cf.CachePendingPost(cf, g.mkLoc(4338), 2, 5, 400)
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
