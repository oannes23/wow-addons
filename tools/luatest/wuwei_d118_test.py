"""Wuwei SPEC D-118: the post box's Paid -> profit -> deposit-at-risk block, with B5's duration advice.

  uv run --no-project --with lupa python tools/luatest/wuwei_d118_test.py
Pure checks over Post.Profit / Post.ProfitLines, then the live box through the carry mocks (line 7976: ask 9g88s, buy
limit 4g90s, Blackwater = Gadgetzan). Mock deposits: item 50 x qty x duration index, commodity 100 x qty x index.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_carry_test as pc  # noqa: E402

strip = p1.strip_colors
DUR = 'AUCTION_DURATION_ONE = "2 Hours"; AUCTION_DURATION_TWO = "8 Hours"; AUCTION_DURATION_THREE = "24 Hours"'


def profit(rt, ns, **p):
    for k in ("deposits",):
        if k in p:
            p[k] = rt.table_from(p[k])
    return ns.Post.Profit(rt.table_from(p))


def test_arithmetic_at_both_cuts_and_quantities():
    rt, ns, g = pc.boot()
    # Blackwater 15 %, qty 2: paid 6g each, sell at 11g 99s
    r = profit(rt, ns, qty=2, price=119900, rate=0.15, basis=60000, basisQty=3)
    assert (r.gross, r.cut, r.net) == (239800, 35970, 203830), (r.gross, r.cut, r.net)
    assert (r.profit, r.profitUnit, r.costKind, r.costN) == (83830, 41915, "ledger", 3)
    assert r.breakEven == 70589 and abs(r.pct - 83830 / 120000) < 1e-9          # ceil(60000 / 0.85)
    # faction 5 %, qty 5
    r = profit(rt, ns, qty=5, price=1000, rate=0.05, basis=700, basisQty=10)
    assert (r.gross, r.cut, r.net, r.profit, r.profitUnit, r.breakEven) == (5000, 250, 4750, 1250, 250, 737)
    # qty 1, a loss
    r = profit(rt, ns, qty=1, price=1000, rate=0.15, basis=900, basisQty=1)
    assert r.profit == -50 and r.level is None                                  # no deposit given: no risk level
    r = profit(rt, ns, qty=1, price=1000, rate=0.15, basis=900, deposits={2: 40}, duration=2)
    assert r.deposit == 40 and r.level == "red"                                 # a loss risks the deposit for nothing


def test_cost_fallback_chain_labels():
    rt, ns, g = pc.boot()
    rt.execute(DUR)
    L = lambda r, **c: [strip(x) for x in ns.Post.ProfitLines(r, rt.table_from({"rate": 0.15, "duration": 2, **c})).values()]
    r = profit(rt, ns, qty=2, price=1000, rate=0.15, basis=500, basisQty=4, bags=2)
    assert L(r)[0] == "Paid 5s/u × 2 = 10s (avg of 4 bought, ledger)", L(r)
    r = profit(rt, ns, qty=1, price=1000, rate=0.15, basis=500, basisQty=3, bags=5)   # mixed pool: looted units too
    assert L(r)[0] == "Paid 5s (avg of 3 bought, ledger) · cost covers 3 of 5 in bags", L(r)
    r = profit(rt, ns, qty=1, price=1000, rate=0.15, cost=600, buyMax=400)            # pipeline cost beats the buy limit
    assert L(r)[0] == "Cost 6s (pipeline)" and r.costKind == "pipeline"
    r = profit(rt, ns, qty=1, price=1000, rate=0.15, buyMax=400)
    assert L(r)[0] == "Paid ≤ 4s (plan buy limit, no buy on record)" and r.profit == 450
    r = profit(rt, ns, qty=1, price=1000, rate=0.15)
    lines = L(r, vendor=120)
    assert lines[0] == "Paid: no cost on record (looted, gifted, crafted?) · vendor 1s 20c/u", lines
    assert r.profit is None and r.breakEven is None and lines[2] == "Net if sold 8s 50c (no cost to subtract)", lines
    assert not any("break-even" in x for x in lines)


def test_profit_and_risk_lines():
    rt, ns, g = pc.boot()
    rt.execute(DUR)
    deps = {1: 31, 2: 92, 3: 276}
    r = profit(rt, ns, qty=2, price=119900, rate=0.15, basis=60000, basisQty=3, deposits=deps, duration=2)
    c = rt.table_from({"rate": 0.15, "duration": 2, "deposits": rt.table_from(deps), "priceLabel": "set by Wuwei"})
    raw = list(ns.Post.ProfitLines(r, c).values())
    lines = [strip(x) for x in raw]
    assert lines[1] == "Sell at 11g 99s/u × 2 = 23g 98s (set by Wuwei) · cut 15% -3g 59s 70c → 20g 38s 30c", lines[1]
    assert lines[2] == "Profit if sold +4g 19s 15c/u, +8g 38s 30c total (+70%) · break-even 7g 5s 89c/u", lines[2]
    assert lines[3] == "At risk if it expires: deposit 92c (8 Hours) · 2 Hours 31c · 24 Hours 2s 76c", lines[3]
    assert raw[2].startswith("|cff40e060") and "|cffffffffdeposit 92c" in raw[3], raw   # green profit, selected white
    assert "|cffa0a0a0 · 2 Hours 31c · 24 Hours 2s 76c" in raw[3], raw[3]                 # the others grey
    assert len(lines) == 4                                                                 # a small deposit: no advice


def test_duration_advice_never_sets_the_duration():
    rt, ns, g = pc.boot()
    rt.execute(DUR)
    deps = {1: 300, 2: 1200, 3: 3600}
    r = profit(rt, ns, qty=1, price=20000, rate=0.15, basis=10000, basisQty=1, deposits=deps, duration=3)
    assert r.profit == 7000 and r.level == "red" and r.advice == 2                        # 3600 / 7000 = 51 %
    c = rt.table_from({"rate": 0.15, "duration": 3, "deposits": rt.table_from(deps)})
    raw = list(ns.Post.ProfitLines(r, c).values())
    assert strip(raw[-1]) == ("Duration: the 24 Hours deposit is 51% of the profit if sold; 8 Hours risks 12s. "
                              "Your choice in Blizzard's dropdown."), strip(raw[-1])
    assert raw[3].startswith("At risk if it expires: |cffff4040deposit 36s"), raw[3]
    r = profit(rt, ns, qty=1, price=20000, rate=0.15, basis=10000, deposits={1: 300, 2: 900, 3: 1000}, duration=3)
    assert r.level == "amber" and r.advice == 2                                           # 1000 / 7000 = 14 %
    r = profit(rt, ns, qty=1, price=20000, rate=0.15, basis=10000, deposits={1: 300, 2: 600}, duration=1)
    assert r.advice is None                                                                # nothing shorter than 2 h
    # nothing in the addon sets the duration or any CVar (rule 10): the dropdown's SetDuration writes one
    for f in p1.toc_files():
        p = p1.ROOT / f
        if f.endswith(".lua") and p.exists():
            code = "\n".join(l.split("--", 1)[0] for l in p.read_text().splitlines())
            assert not re.search(r"\bSetCVar\b|SetDuration\s*\(|C_CVar\s*\.\s*Set", code), f


def test_live_box_follows_the_duration():
    rt, ns, g = pc.boot()
    rt.execute(DUR)
    pc.at_blackwater(g)
    rt.execute("ITEMS[7976] = { { 120000 } }")
    itf = pc.sell_item(g, g.AuctionHouseFrame, 7976, price=0)                              # empty box
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", itf.listDisplayedItemKey)
    txt = pc.box(g)
    # no box price: the block prices the verdict's (the plan ask), labelled; cost from the carry buy limit
    assert "Sell at 9g 88s (at the Wuwei price)" in txt, txt
    assert "Paid ≤ 4g 90s (plan buy limit, no buy on record)" in txt, txt
    assert "deposit 1s (8 Hours) · 2 Hours 50c · 24 Hours 1s 50c" in txt, txt
    itf.dur = 3; itf.UpdatePostState(itf)                                                  # Blizzard's OnDurationUpdated path
    assert "deposit 1s 50c (24 Hours) · 2 Hours 50c · 8 Hours 1s" in pc.box(g), pc.box(g)
    # a ledger buy replaces the buy limit; bags hold more than the ledger pool
    rt.execute("C_Item.GetItemCount = function() return 3 end")
    ns.Ledger.Add("buy", 7976, 1, 50000, "test", rt.eval("{ total = 50000 }"))
    itf.UpdatePostState(itf)
    assert "Paid 5g (avg of 1 bought, ledger) · cost covers 1 of 3 in bags" in pc.box(g), pc.box(g)


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-118 harness: OK")


if __name__ == "__main__":
    main()
