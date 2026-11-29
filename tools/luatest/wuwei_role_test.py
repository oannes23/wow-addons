"""Character roles harness for addons/Wuwei (Role.lua, SPEC D-081).

  uv run --no-project --with lupa python tools/luatest/wuwei_role_test.py
Covers: solo/bank/other states; /wuwei role; ledger books (buys/posts take the character's book, settlements take
their post's book or none); cost basis and P&L leave out the main book; the key queue is empty on `other` (snipe
still advertised) and full on the bank alt; the carry listing verdict only on a trading character.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as wc  # noqa: E402
import wuwei_test as p1  # noqa: E402

ME, ALT = "Player-1-00000001", "Player-1-0000BBBB"  # ME = the base mock's UnitGUID (Role caches it at load)


def boot():
    return wc.boot()


def said(g):
    return [p1.strip_colors(g.printed[i]) for i in range(1, len(g.printed) + 1)]


def test_states_and_slash():
    rt, ns, g = boot()
    R = ns.Role
    assert R.Me() == "solo" and R.Trading() and R.Book() is None
    g.SlashCmdList["WUWEI"]("role bank")
    assert g.WuweiDB.roles[ME] == "bank" and R.Me() == "bank" and R.Book() == "bank"
    assert "bank alt: all trading runs here" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("role none")
    assert R.Me() == "solo"
    rt.execute(f"WuweiDB.roles = {{ ['{ALT}'] = 'bank' }}")
    assert R.Me() == "other" and not R.Trading() and R.Book() == "main"
    g.SlashCmdList["WUWEI"]("role")
    assert "taste" in said(g)[-1] and "1 bank alt on this account" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("role sideways")
    assert "usage" in said(g)[-1]


def test_secret_guid_is_not_used():
    rt, ns, g = boot()
    rt.execute("issecretvalue = function(v) return true end")
    rt.execute(open(str(p1.ROOT / "Role.lua")).read(), "Wuwei", ns)                         # a fresh load: nothing cached
    assert ns.Role.GUID() is None and ns.Role.Set("bank") is False
    g.SlashCmdList["WUWEI"]("role bank")
    assert "can't read this character's id" in said(g)[-1]


def test_ledger_books():
    rt, ns, g = boot()
    Lg = ns.Ledger
    Lg.Clear()
    old = Lg.Add("post", 7976, 1, 100000, "test", rt.eval("{ auctionID = 1 }"))       # solo: unbooked (a trade)
    assert old.book is None
    rt.execute(f"WuweiDB.roles = {{ ['{ALT}'] = 'bank' }}")                            # now this is a main
    b = Lg.Add("buy", 2589, 10, 100, "test")
    assert b.book == "main"
    p = Lg.Add("post", 2589, 10, 300, "test", rt.eval("{ auctionID = 2 }"))
    assert p.book == "main"
    s1 = Lg.Add("sold", 7976, 1, 100000, "test", rt.eval("{ auctionID = 1 }"))         # the old trade settles here
    assert s1.book is None
    s2 = Lg.Add("sold", 2589, 10, 300, "test", rt.eval("{ auctionID = 2 }"))           # the main's own post
    assert s2.book == "main"
    inv = Lg.Add("invoice", 7976, 1, 100000, "MAIL", rt.eval("{ outcome = 'sold', gross = 100000, cut = 15000, net = 85000 }"))
    assert inv.book is None                                                           # no auctionID: unbooked
    assert Lg.CostBasis(2589) is None                                                 # main buys aren't trading stock
    r = Lg.PnL()
    assert r.counts["buy"] == 0 and r.counts["sold"] == 1 and r.counts["post"] == 1, dict(r.counts)
    rt.execute(f"WuweiDB.roles = {{ ['{ME}'] = 'bank' }}")                             # this one is the bank alt
    b2 = Lg.Add("buy", 4304, 5, 200, "test")
    assert b2.book == "bank" and Lg.CostBasis(4304)[0] == 200


def test_keys_queue_by_role():
    rt, ns, g = boot()
    K = ns.Keys
    K.Rebuild()
    assert len(K.state.queue) > 0                                                     # solo: full queue
    rt.execute(f"WuweiDB.roles = {{ ['{ALT}'] = 'bank' }}")
    K.Rebuild()
    assert len(K.state.queue) == 0
    head, step = K.BannerText()
    assert "trading runs on the bank alt" in p1.strip_colors(head) and "Snipe key" in p1.strip_colors(step)
    wc.pk.press(g, "accept")
    assert "Trading runs on the bank alt" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("role bank")                                              # ...until this one is a bank alt
    assert len(K.state.queue) > 0


def main():
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei role harness: OK")


if __name__ == "__main__":
    main()


def test_owned_state_is_per_character():
    """D-083: a character never resolves another character's auctions; pre-D-083 records belong to the first
    non-bank character (the main), and a bank alt leaves them alone."""
    import wuwei_phase2_test as p2
    rt, ns, g, ah = p2.boot2()
    L = lambda: [g.WuweiDB.ledger[i] for i in range(1, len(g.WuweiDB.ledger) + 1)]
    MAIN, BANK = "Player-1-00000001", "Player-1-0000BBBB"
    # The main's live auctions from before D-083: no `by`, baselined account state
    rt.execute("""WuweiDB.ledgerState = { baselined = true, owned = {
      [501] = { itemID = 4338, qty = 1, unit = 400, house = 114, expires = server + 40000 },
      [502] = { itemID = 4304, qty = 1, unit = 800, house = 114, expires = server + 40000 } } }""")
    n0 = len(L())
    # A bank alt opens the same house: its own list is empty, twice (the second empty list would resolve)
    rt.execute(f"WuweiDB.roles = {{ ['{BANK}'] = 'bank' }}")
    rt.execute(open(str(p1.ROOT / "Role.lua")).read(), "Wuwei", ns)
    rt.execute(f"UnitGUID = function() return '{BANK}' end")
    p2.snap(rt, g)
    g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")
    assert len(L()) == n0 and g.WuweiDB.ledgerState.owned[501] and g.WuweiDB.ledgerState.owned[502]
    assert g.WuweiDB.ledgerState.legacyOwner is None                # a bank alt never takes the legacy records
    # The bank alt posts one of its own: recorded as its post, owned by it
    p2.snap(rt, g, p2.A(601, 2589, 5, 100, 40000))
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert g.WuweiDB.ledgerState.owned[601].by == BANK
    # The main logs in: 501 still listed, 502 sold. It claims 501, resolves 502, and leaves the bank alt's 601 alone.
    rt.execute(open(str(p1.ROOT / "Role.lua")).read(), "Wuwei", ns)
    rt.execute(f"UnitGUID = function() return '{MAIN}' end")
    p2.snap(rt, g, p2.A(501, 4338, 1, 400, 39000))
    g.fire("OWNED_AUCTIONS_UPDATED"); g.fire("OWNED_AUCTIONS_UPDATED")
    st = g.WuweiDB.ledgerState
    assert st.legacyOwner == MAIN and st.owned[501].by == MAIN and st.owned[502] is None and st.owned[601]
    new = [(e.kind, e.itemID, e.book) for e in L()[n0:]]
    assert ("sold", 4304, None) in new and not [x for x in new if x[1] == 2589 and x[0] != "post"], new


def test_carry_buy_counts_the_book_not_just_bags():
    """D-083: a bank alt that bought a carry line and mailed it on isn't offered the same buy again."""
    rt, ns, g = boot()
    rt.execute("C_Item.GetItemCount = function(id, bank) return 0 end")              # bags empty: it was mailed on
    rt.execute(f"WuweiDB.roles = {{ ['{ME}'] = 'bank' }}")
    K = ns.Keys
    K.Rebuild()
    cap = {p.id: p.item.qtyCap for p in K.state.queue.values()}
    assert cap[7976] == 2, cap                                                        # qty 2, nothing bought yet
    ns.Ledger.Add("buy", 7976, 1, 45000, "test")
    K.Rebuild()
    assert {p.id: p.item.qtyCap for p in K.state.queue.values()}[7976] == 1
    rt.execute(f"WuweiDB.roles = {{ ['{ALT}'] = 'bank', ['{ME}'] = 'bank' }}")
    ns.Ledger.Add("buy", 7976, 1, 45000, "test")
    K.Rebuild()
    assert 7976 not in [p.id for p in K.state.queue.values()]                         # both bought: done


def test_epoch_since_totals():
    """D-084: since-epoch totals count bank-book rows after the epoch; cost basis spans it; unmatched settlements
    on a bank alt are booked bank."""
    rt, ns, g = boot()
    Lg = ns.Ledger
    Lg.Clear()
    rt.execute("date = os.date")
    Lg.Add("buy", 6661, 4, 9000, "test")                                              # bootstrap stock, solo
    rt.execute(f"WuweiDB.roles = {{ ['{ME}'] = 'bank' }}")
    rt.execute("WUWEI_NS = ...", ns)
    rt.execute("WUWEI_NS.LEDGER_EPOCH = { ts = server + 1, capital = 1500000 }")
    assert "since" in p1.strip_colors(Lg.EpochLine())
    g.server = g.server + 10
    Lg.Add("buy", 7976, 1, 40000, "test")                                             # in the new phase
    Lg.Add("sold", 6661, 2, 16500, "test", rt.eval("{ auctionID = 77 }"))             # carried-in stock sells
    inv = Lg.Add("invoice", 6661, 2, 16500, "MAIL", rt.eval("{ outcome = 'sold', gross = 33000, cut = 4950, net = 28050 }"))
    assert inv.book == "bank"                                                         # unmatched on a bank alt
    ep = Lg.PnL().epoch
    assert ep.spent == 40000 and ep.buys == 1 and ep.cogs == 18000, (ep.spent, ep.cogs)   # cost basis from bootstrap
    assert ep.proceeds == 28050 and ep.cash == 1500000 - 40000 + 28050
    g.SlashCmdList["WUWEI"]("ledger epoch 200g")                                      # in-game override
    assert Lg.Epoch().capital == 2000000 and "capital 200g" in said(g)[-1]
