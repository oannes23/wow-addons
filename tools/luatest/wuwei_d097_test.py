"""Wuwei 0.21.1 (SPEC D-097): a snipe row or vendor floor only for items the game says a merchant buys.

  uv run --no-project --with lupa python tools/luatest/wuwei_d097_test.py
Reuses the loop harness's Snipes boot (its tooltip mock prices 4304, 4338, 2589 and 2772).
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_loop_test as lp  # noqa: E402

strip = lp.strip


def ids(ns, house=114):
    return [e.id for e in ns.Snipes.Vendor(house).values()]


def test_unsellable_rows_are_dropped_and_remembered():
    """11-30: Blinding Powder had a vendor price in the data and the merchant refused it."""
    rt, ns, g = lp.snboot()
    assert ids(ns) == [4304, 4338, 2589]
    g.SELL[4338] = 0                                                       # tooltip: "No sell price"
    assert ids(ns) == [4304, 2589]
    assert g.WuweiDB.noVendor[4338]                                        # remembered
    g.SELL[4338] = 800                                                     # a later tooltip can't resurrect it
    assert ids(ns) == [4304, 2589]


def test_getiteminfo_zero_and_unknown_and_lower_price():
    rt, ns, g = lp.snboot()
    rt.execute("""
      local real = C_Item.GetItemInfo
      C_Item.GetItemInfo = function(id, ...)
        if id == 777 then return "Powder", nil, 1, 1, 1, "x", "x", 20, "", 1, 0 end
        return real(id, ...)
      end""")
    rt.execute("""local ns = ...
      ns.SNIPES = { generated = "2026-11-09T06:00:00Z", vendor = { [114] = {
        { id = 777, vendor = 125, units = 10, gain = 50 },     -- GetItemInfo sell price 0: no merchant buys it
        { id = 888, vendor = 125, units = 10, gain = 50 },     -- nothing known yet: kept, marked
        { id = 4304, vendor = 15000, units = 10, gain = 50 },  -- the merchant pays 1g20, less than the row assumed
      } }, mats = {} }""", ns)
    v = list(ns.Snipes.Vendor(114).values())
    assert [e.id for e in v] == [888] and v[0].unverified
    ns.Panel.Refresh()
    rule = strip([r for r in ns.Panel.frame.rows.values() if r.shown][1].rule.text)
    assert rule.startswith("vendor 1s 25c (unverified)"), rule


def test_true_sell_follows_the_game():
    rt, ns, g = lp.snboot()
    rt.execute("""local ns = ...
      ns.Exits.Decode = function(id) return ({ [4304] = { sell = 15000 }, [4338] = { sell = 800 }, [999] = { sell = 50 } })[id] end""", ns)
    assert ns.Vendor.TrueSell(4304) == 12000                               # capped at the tooltip's price
    assert ns.Vendor.TrueSell(999) == 50                                   # unknown: the data's price stands
    g.SELL[4338] = 0
    assert ns.Vendor.TrueSell(4338) is None                                # no vendor floor for a snipe on it


def test_slash_check_and_nosell():
    rt, ns, g = lp.snboot()
    said = []
    g.print = lambda *a: said.append(" ".join(str(x) for x in a))
    ns.Vendor.Slash("vendors", "check 4304")
    assert "a merchant pays" in strip(said[-1]), said
    ns.Vendor.Slash("vendors", "nosell 4304")
    assert "no merchant buys it" in strip(said[-1]) and g.WuweiDB.noVendor[4304]
    assert 4304 not in ids(ns)
    ns.Vendor.Slash("vendors", "check 31337")
    assert "not known yet" in strip(said[-1]), said


def test_no_purchase_or_sale_calls():
    import re
    src = (lp.ROOT / "Vendor.lua").read_text()
    for n, line in enumerate(src.splitlines(), 1):
        code = line.split("--", 1)[0]
        assert not re.search(r"BuyMerchantItem|UseContainerItem|PickupContainerItem|SellCursorItem", code), f"{n}: {code}"


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)


if __name__ == "__main__":
    main()
