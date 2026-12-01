"""Wuwei (SPEC D-098, analysis ADR 0006): merchant sales and buybacks in the ledger, the snipe key's `via` tag, and the
character's trading house on merchant rows.

  uv run --no-project --with lupa python tools/luatest/wuwei_d098_test.py
Reuses the Phase 1 mocks; adds a buyback list.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402

MERCHANT = r"""
BB = {}
function GetNumBuybackItems() return #BB end
function GetBuybackItemInfo(i) local s = BB[i] if s then return "item", 1, s.price, s.qty, 1, true, false end end
C_MerchantFrame = C_MerchantFrame or {}
C_MerchantFrame.GetBuybackItemID = function(i) return BB[i] and BB[i].id end
function BuybackItem(i) bought = (bought or 0) + 1 end
function hooksecurefunc(a, b, c)
  if type(a) == "string" then
    local orig = _G[a]
    _G[a] = function(...) local r = orig(...) b(...) return r end
  else
    local orig = a[b]
    a[b] = function(...) local r = orig(...) c(...) return r end
  end
end
date = date or os.date
function sell(id, qty, price) BB[#BB + 1] = { id = id, qty = qty, price = price } if #BB > 12 then table.remove(BB, 1) end end
purse = 100000
function GetMoney() return purse end
timers = {}
C_Timer = C_Timer or {}
C_Timer.After = function(_, f) timers[#timers + 1] = f end
function runTimers() local t = timers timers = {} for _, f in ipairs(t) do f() end end
function paid(c) purse = purse + c fire("PLAYER_MONEY") end
"""


def boot():
    rt, ns = p1.boot(extra=MERCHANT)
    return rt, ns, rt.globals()


def rows(g, kind=None):
    return [e for e in g.WuweiDB.ledger.values() if kind is None or e.kind == kind]


def test_a_sale_is_a_vendor_row_and_the_open_list_is_a_baseline():
    rt, ns, g = boot()
    g.sell(2589, 20, 200)                                  # sold earlier this session: not ours to record
    g.fire("MERCHANT_SHOW")
    g.sell(4338, 5, 400)
    g.fire("MERCHANT_UPDATE")
    (v,) = rows(g, "vendor")
    assert (v.itemID, v.qty, v.unit, v.total, v.src) == (4338, 5, 80, 400, "MERCHANT")
    g.fire("MERCHANT_UPDATE")                              # nothing new
    assert len(rows(g, "vendor")) == 1


def test_identical_sales_are_two_rows_and_overflow_is_not_a_buyback():
    rt, ns, g = boot()
    for i in range(12):
        g.sell(2589, 1, 10 + i)
    g.fire("MERCHANT_SHOW")                                 # full list
    g.sell(4338, 5, 400)                                    # pushes the oldest out
    g.sell(4338, 5, 400)
    g.fire("MERCHANT_UPDATE")
    assert [(e.kind, e.itemID) for e in rows(g)] == [("vendor", 4338), ("vendor", 4338)]


def test_buyback_reverses_only_the_slot_clicked():
    rt, ns, g = boot()
    g.fire("MERCHANT_SHOW")
    g.sell(4338, 5, 400)
    g.fire("MERCHANT_UPDATE")
    g.BuybackItem(1)                                        # hooked: slot 1 is the 4338 stack
    assert g.bought == 1
    rt.execute("table.remove(BB, 1)")
    g.fire("MERCHANT_UPDATE")
    (b,) = rows(g, "buyback")
    assert (b.itemID, b.qty, b.total, b.unit) == (4338, 5, 400, 80)
    g.fire("MERCHANT_CLOSED")
    assert len(rows(g)) == 2


def test_merchant_rows_carry_the_characters_trading_house():
    rt, ns, g = boot()
    ns.Ledger.NoteHouse(117)                                # the Blackwater bank alt last traded at 117
    g.fire("MERCHANT_SHOW")
    g.sell(4338, 1, 80)
    g.fire("MERCHANT_UPDATE")
    assert rows(g, "vendor")[0].house == 117
    g.WuweiDB.charHouse = None                              # unknown: House.Detect() where it stands
    g.sell(4338, 1, 80)
    g.fire("MERCHANT_UPDATE")
    assert rows(g, "vendor")[1].house == tuple(ns.House.Detect())[0]


def test_a_confident_buy_or_post_notes_the_house():
    rt, ns, g = boot()
    rt.execute("local ns = ... ns.House.Detect = function() return 117, 'zone Booty Bay', true end", ns)
    ns.Ledger.Add("buy", 4338, 1, 50, "COMMODITY_PURCHASE_SUCCEEDED")
    assert ns.Ledger.CharHouse() == 117
    rt.execute("local ns = ... ns.House.Detect = function() return 114, 'faction Horde', false end", ns)
    ns.Ledger.Add("post", 4338, 1, 50, "AUCTION_HOUSE_AUCTION_CREATED")   # a guess never overwrites it
    assert ns.Ledger.CharHouse() == 117


def test_snipe_key_buys_carry_via_and_nothing_else_does():
    rt, ns, g = boot()
    ns.Ledger.BeginBuy(4338, 5, None, None, "snipe")
    g.fire("COMMODITY_PRICE_UPDATED", 50, 250)
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    ns.Ledger.BeginBuy(4338, 5)
    g.fire("COMMODITY_PRICE_UPDATED", 50, 250)
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    ns.Ledger.BeginBuy(4338, 5, None, None, "Snipe!")      # only the exact value: the allowlist is blank/snipe
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    assert [e.via for e in rows(g, "buy")] == ["snipe", None, None]
    src = (p1.ROOT / "Keys.lua").read_text()
    assert len(re.findall(r'BeginBuy\(SN\.id, qty, nil, nil, "snipe"\)', src)) == 1   # the snipe path, once


def test_pnl_counts_merchant_money_and_a_buyback_undoes_it():
    rt, ns, g = boot()
    ns.Ledger.SetEpoch(10000, g.GetServerTime() - 10)
    rt.execute("local ns = ... ns.Ledger.BookFor = function() return 'bank' end", ns)
    ns.Ledger.Add("buy", 4338, 10, 50, "COMMODITY_PURCHASE_SUCCEEDED", rt.table_from({"total": 500}))
    g.fire("MERCHANT_SHOW")
    g.sell(4338, 4, 320)
    g.fire("MERCHANT_UPDATE")
    r = ns.Ledger.PnL()
    assert (r.vendorRevenue, r.cogs, r["items"][4338].qty, r.counts.vendor) == (320, 200, 6, 1)
    assert r.epoch.cash == 10000 - 500 + 320 and r.epoch.realized == 120
    g.BuybackItem(1)
    rt.execute("table.remove(BB, 1)")
    g.fire("MERCHANT_UPDATE")
    r = ns.Ledger.PnL()
    assert (r.vendorRevenue, r.cogs, r["items"][4338].qty, r["items"][4338].cost) == (0, 0, 10, 500)
    assert r.epoch.cash == 10000 - 500 and r.epoch.realized == 0
    assert any("merchant" in p1.strip_colors(line) for line in ns.Ledger.Summary().values())


def full_of_cod(g):
    for _ in range(12):
        g.sell(6362, 20, 80)
    g.fire("MERCHANT_SHOW")


def test_full_list_identical_stacks_are_caught_by_the_purse():
    """D-099: 12 stacks of 20 cod on the list; selling more identical stacks leaves the multiset unchanged."""
    rt, ns, g = boot()
    full_of_cod(g)
    for _ in range(3):
        g.sell(6362, 20, 80)
        g.paid(80)
        g.fire("MERCHANT_UPDATE")                          # the diff sees nothing
    assert rows(g, "vendor") == []
    g.runTimers()                                          # one settle after the last rise
    assert [(e.itemID, e.qty, e.total) for e in rows(g, "vendor")] == [(6362, 20, 80)] * 3
    g.runTimers()
    g.fire("MERCHANT_CLOSED")
    assert len(rows(g, "vendor")) == 3                     # settled once, never twice


def test_money_before_or_after_the_diff_is_no_extra_sale():
    for money_first in (True, False):
        rt, ns, g = boot()
        full_of_cod(g)
        g.sell(4338, 5, 400)                               # a different stack: the diff sees it
        if money_first:
            g.paid(400)
            g.fire("MERCHANT_UPDATE")
        else:
            g.fire("MERCHANT_UPDATE")
            g.runTimers()                                  # settle before the money: the shortfall carries
            g.paid(400)
        g.runTimers()
        g.fire("MERCHANT_CLOSED")
        assert [(e.itemID, e.total) for e in rows(g, "vendor")] == [(4338, 400)], money_first


def test_one_rise_for_many_seen_sales_and_odd_income_add_nothing():
    rt, ns, g = boot()
    full_of_cod(g)
    for i in range(3):
        g.sell(2589, 1, 5 + i)                             # "sell all junk": three slots, one purse event
    g.paid(5 + 6 + 7)
    g.fire("MERCHANT_UPDATE")
    g.paid(33)                                             # a refund or other income: no multiple of the newest slot
    g.fire("MERCHANT_CLOSED")                              # Close settles without waiting for the timer
    assert len(rows(g, "vendor")) == 3


def test_the_purse_never_adds_sales_while_the_list_has_room():
    rt, ns, g = boot()
    g.sell(6362, 20, 80)
    g.fire("MERCHANT_SHOW")
    g.paid(80)                                             # money with no new slot on a list that could grow
    g.fire("MERCHANT_CLOSED")
    assert rows(g, "vendor") == []


def test_no_protected_merchant_calls():
    src = (p1.ROOT / "MerchantLog.lua").read_text()
    for n, line in enumerate(src.splitlines(), 1):
        code = line.split("--", 1)[0]
        assert not re.search(r"BuybackItem\(|BuyMerchantItem|UseContainerItem|SellCursorItem|PickupContainerItem", code) \
            or "hooksecurefunc" in code, f"{n}: {code}"


def main() -> None:
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
    print("Wuwei D-098 harness: OK")


if __name__ == "__main__":
    main()
