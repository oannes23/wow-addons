"""Carry list overlay (Carry.lua D-082) and window (CarryList.lua) harness for addons/Wuwei.

  uv run --no-project --with lupa python tools/luatest/wuwei_carrylist_test.py
Mock server time 2026-11-09T07:42:00Z (1794210120). The window runs on wuwei_test's frame mocks, extended here.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402

NOW = 1794210120
EXTRA = r"""
UISpecialFrames = {}
bags = {}
cursor = nil
C_Item.GetItemCount = function(id, bank) return bags[id] or 0 end
C_Item.GetItemIconByID = function(id) return 1000 + id end
function GetCursorInfo() if cursor then return "item", cursor, "|Hitem:" .. cursor .. "|h" end end
function ClearCursor() cursor = nil end
"""

FIXTURE = r"""
return function(ns)
  ns.CARRY = { generated = "2026-11-09T06:00:00Z", generatedAt = 1794204000, items = {
    { id = 7976, buyMax = 49000, qty = 2, ask = 98800, min = 66295, note = "wall" },
    { id = 16051, buyMax = 8900, qty = 1, ask = 87000 },
    { id = 1180, from = 117, to = 114, buyMax = 8900, qty = 1, ask = 25000 },
  } }
end
"""


def same(rt, a, b):
    return rt.eval("function(a, b) return rawequal(a, b) end")(a, b)


def last(g):
    return g.printed[len(g.printed)]


def boot(items=True):
    rt, ns = p1.boot(extra=EXTRA)
    g = rt.globals()
    if items:
        rt.execute(FIXTURE)(ns)
    return rt, ns, g


def ids(ns):
    return [it["id"] for it in ns.Carry.Get()["items"].values()]


def test_overlay_edit_remove_add():
    rt, ns, g = boot()
    base = ns.CARRY
    assert same(rt, ns.Carry.Get(), base)                                   # no edits: the list itself
    assert ns.Carry.Edit(7976, rt.eval("{ ask = 120000, buyMax = 0, qty = 3 }"))
    assert ns.Carry.Remove(16051)
    assert ns.Carry.Add(555)
    assert tuple(ns.Carry.Add(555)) == (False, "already") and tuple(ns.Carry.Add(7976)) == (False, "already")
    m = ns.Carry.Get()
    assert not same(rt, m, base) and ids(ns) == [7976, 1180, 555], ids(ns)
    first = m["items"][1]
    assert first["ask"] == 120000 and first["qty"] == 3 and first["buyMax"] is None and first["min"] == 66295
    assert base["items"][1]["ask"] == 98800 and base["items"][1]["buyMax"] == 49000     # base never mutated
    assert len(base["items"]) == 3
    # the key queue / tooltip see it at once
    assert ns.Carry.Item(7976)["ask"] == 120000
    assert ns.Carry.Item(16051) is None                              # removed
    assert ns.Carry.Item(555) is None                                # added, no ask yet
    ns.Carry.Edit(555, rt.eval("{ ask = 5000, buyMax = 1000 }"))
    assert ns.Carry.Item(555)["ask"] == 5000
    # add after remove brings it back
    assert ns.Carry.Add(16051)
    assert ids(ns) == [7976, 16051, 1180, 555]
    # junk ids and fields never raise
    assert tuple(ns.Carry.Edit("x", rt.eval("{}")))[0] is False
    assert tuple(ns.Carry.Add(-3))[0] is False and tuple(ns.Carry.Add(1.5))[0] is False
    ns.Carry.Edit(1180, rt.eval("{ ask = 'bad', qty = -1, from = 0/0 }"))
    assert ns.Carry.Item(1180)["ask"] == 25000
    g.WuweiDB.carryEdits[777] = "junk"
    g.WuweiDB.carryEdits["z"] = rt.eval("{ ts = 1e12, added = true }")
    g.WuweiDB.carryEdits[778] = rt.eval("{ ts = 'x', added = true }")
    assert ids(ns) == [7976, 16051, 1180, 555]


def test_remove_added_only_forgets():
    rt, ns, g = boot()
    ns.Carry.Add(555)
    ns.Carry.Remove(555)
    assert g.WuweiDB.carryEdits[555] is None and same(rt, ns.Carry.Get(), ns.CARRY)


def test_edits_through_and_age():
    rt, ns, g = boot()
    ns.Carry.Edit(7976, rt.eval("{ ask = 120000 }"))
    ts = g.WuweiDB.carryEdits[7976].ts
    assert ts == NOW
    ns.CARRY.editsThrough = NOW                       # merged into the export: edit is spent
    assert same(rt, ns.Carry.Get(), ns.CARRY) and ns.Carry.Item(7976)["ask"] == 98800
    ns.CARRY.editsThrough = NOW - 1
    assert ns.Carry.Item(7976)["ask"] == 120000
    # editing a spent entry starts it afresh (its old fields must not revive)
    ns.CARRY.editsThrough = NOW
    g.server = NOW + 60
    ns.Carry.Edit(7976, rt.eval("{ qty = 9 }"))
    it = ns.Carry.Item(7976)
    assert it["qty"] == 9 and it["ask"] == 98800
    # age: newer of the export (06:00) and the newest live edit
    g.server = NOW + 3600
    assert ns.Carry.Age() == 3600 - 60
    ns.CARRY.editsThrough = NOW + 600                 # edit spent again: age from the export
    assert ns.Carry.Age() == 3600 + NOW - 1794204000
    ns.CARRY.generated = None
    ns.CARRY.generatedAt = 1794204000
    assert ns.Carry.Age() == 3600 + NOW - 1794204000   # generatedAt alone works
    # a stale export plus a fresh edit stays live
    ns.CARRY.editsThrough = None
    g.server = NOW + 40 * 3600
    assert ns.Carry.On() is False
    ns.Carry.Edit(1180, rt.eval("{ qty = 2 }"))
    assert ns.Carry.On() is True


def test_get_nil_without_list_or_edits():
    rt, ns, g = boot(items=False)
    assert ns.Carry.Get() is None and ns.Carry.Age() is None and ns.Carry.Plays(114) is not None
    ns.Carry.Add(42)
    m = ns.Carry.Get()
    assert m is not None and ids(ns) == [42]
    assert ns.Carry.Age() == 0 and ns.Carry.On()
    g.WuweiDB.carryEdits[42].ts = "bad"
    assert ns.Carry.Get() is None


def test_money_parsing():
    rt, ns, g = boot()
    P = ns.CarryList.ParseMoney
    assert P("4g90s") == 49000 and P("95s") == 9500 and P("1g2s3c") == 10203 and P("1g 2s") == 10200
    assert P("12345") == 12345 and P(" 7c ") == 7 and P("4G90S") == 49000
    for bad in ("", "abc", "4x", "g", "90s4g", "4g4g", "4g90", "-5", "1.5g", "99999999999999g", None):
        assert P(bad) is None, bad
    assert ns.CarryList.ParseQty("3") == 3 and ns.CarryList.ParseQty("0") == 0 and ns.CarryList.ParseQty("2g") is None
    assert ns.CarryList.ParseQty("-1") is None and ns.CarryList.ParseQty("1000001") is None
    assert ns.CarryList.FormatMoney(49000) == "4g90s" and ns.CarryList.FormatMoney(0) == ""
    assert tuple(ns.CarryList.Flip(114, 117)) == (117, 114)


def test_window_builds_and_edits():
    rt, ns, g = boot()
    g.bags[7976] = 4
    CL = ns.CarryList
    assert g.WuweiCarryListFrame is None
    CL.Toggle()
    f = g.WuweiCarryListFrame
    assert f is not None and f.shown and "WuweiCarryListFrame" in list(g.UISpecialFrames.values())
    assert "3 lines" in f.header.text and "edited" not in f.header.text
    r1, r2, r3, r4 = f.rows[1], f.rows[2], f.rows[3], f.rows[4]
    assert r1.id == 7976 and r1.shown and r4.shown is False
    assert r1.route.label == "Horde → BW" and r3.route.label == "BW → Horde"
    assert r1.buy.text == "4g90s" and r1.ask.text == "9g88s" and r1.min.text == "6g62s95c" and r1.qty.text == "2"
    assert r1.have.text == "4" and r2.have.text == "0"                         # D-119: account-wide (solo: these bags)
    assert ns.CarryList.HaveLines(r1.r)[1] == "have 4 (bags 4)", list(ns.CarryList.HaveLines(r1.r).values())
    assert r2.min.text == ""
    # flip the route
    r1.route.scripts["OnClick"](r1.route)
    assert r1.route.label == "BW → Horde" and ns.Carry.Item(7976)["from"] == 117 and ns.Carry.Item(7976)["to"] == 114
    assert "edited" in f.header.text
    # edit the ask through the box
    r2.ask.text = "95s"
    r2.ask.scripts["OnEnterPressed"](r2.ask)
    assert ns.Carry.Item(16051)["ask"] == 9500 and r2.ask.text == "95s"
    r2.ask.scripts["OnEditFocusLost"](r2.ask)                                  # unchanged: no second edit
    # garbage: reported, box restored, nothing written
    n = len(g.printed)
    r2.buy.text = "lots"
    r2.buy.scripts["OnEnterPressed"](r2.buy)
    assert ns.Carry.Item(16051)["buyMax"] == 8900 and r2.buy.text == "89s" and len(g.printed) == n + 1
    assert "can't read" in last(g)
    # D-119: qty 0 is the hold state: accepted, the row says hold, the rule says hold; blank is 0 too
    r2.qty.text = "0"
    r2.qty.scripts["OnEnterPressed"](r2.qty)
    assert ns.Carry.Item(16051)["qty"] == 0 and r2.qty.text == "0" and "(hold)" in r2.name.text, r2.name.text
    assert ns.Carry.Rule(ns.Carry.Item(16051), 114) == "≤ 89s hold → BW 95s", ns.Carry.Rule(ns.Carry.Item(16051), 114)
    assert list(ns.CarryList.HaveLines(r2.r).values())[-1].startswith("qty 0 = hold: the buy key buys none")
    assert 16051 not in [p.id for p in ns.Carry.Plays(114).values() if p.item.qtyCap and p.item.qtyCap > 0]
    r2.qty.text = "3"
    r2.qty.scripts["OnEnterPressed"](r2.qty)
    assert ns.Carry.Item(16051)["qty"] == 3 and "(hold)" not in r2.name.text
    r2.qty.text = ""
    r2.qty.scripts["OnEnterPressed"](r2.qty)
    assert ns.Carry.Item(16051)["qty"] == 0 and r2.qty.text == "0"
    r2.qty.text = "1"
    r2.qty.scripts["OnEnterPressed"](r2.qty)
    assert ns.Carry.Item(16051)["qty"] == 1
    # blank buy limit clears it; blank ask is refused
    r2.buy.text = ""
    r2.buy.scripts["OnEnterPressed"](r2.buy)
    assert ns.Carry.Item(16051)["buyMax"] is None
    r2.ask.text = ""
    r2.ask.scripts["OnEnterPressed"](r2.ask)
    assert ns.Carry.Item(16051)["ask"] == 9500
    # escape restores
    r2.min.text = "3g"
    r2.min.scripts["OnEscapePressed"](r2.min)
    assert r2.min.text == "" and ns.Carry.Item(16051)["min"] <= 9500
    # remove
    r3.remove.scripts["OnClick"](r3.remove)
    assert f.rows[3].shown is False and "2 lines" in f.header.text
    # add by cursor
    g.cursor = 6948
    f.slot.scripts["OnReceiveDrag"](f.slot)
    assert g.cursor is None and f.rows[3].id == 6948 and f.rows[3].shown
    assert f.rows[3].route.label == "Horde → BW" and f.rows[3].ask.text == ""
    g.cursor = 6948                                                            # duplicate: reported
    n = len(g.printed)
    f.slot.scripts["OnClick"](f.slot)
    assert len(g.printed) == n + 1 and "already" in last(g) and g.cursor is None
    # add by typed id
    g.server = g.server + 1                                                    # adds sort by time, then id
    f.idbox.text = "2589"
    f.idbox.scripts["OnEnterPressed"](f.idbox)
    assert f.rows[4].id == 2589, [f.rows[i].id for i in range(1, 6)]
    assert f.idbox.text == ""
    f.idbox.text = "abc"
    f.idbox.scripts["OnEnterPressed"](f.idbox)
    assert "item id" in last(g)
    # a non-item cursor is ignored
    g.cursor = None
    f.slot.scripts["OnClick"](f.slot)
    # toggle closes
    CL.Toggle()
    assert f.shown is False
    CL.Show()
    assert f.shown
    CL.Hide()
    assert f.shown is False


def test_window_scrolls():
    rt, ns, g = boot()
    for i in range(100, 130):
        ns.Carry.Add(i)
    CL = ns.CarryList
    CL.Show()
    f = g.WuweiCarryListFrame
    assert f.rows[1].id == 7976 and f.rows[14].shown and "of 33" in f.count.text
    f.scripts["OnMouseWheel"](f, -1)
    assert f.rows[1].id != 7976
    for _ in range(40):
        f.scripts["OnMouseWheel"](f, -1)
    assert f.rows[14].id == 129 and f.rows[1].id == 116
    for _ in range(40):
        f.scripts["OnMouseWheel"](f, 1)
    assert f.rows[1].id == 7976


def test_no_ah_calls():
    src = (p1.ROOT / "CarryList.lua").read_text()
    for banned in ("PlaceBid", "StartCommoditiesPurchase", "PostItem", "PostCommodity", "ConfirmCommoditiesPurchase"):
        assert banned not in src
    assert "_G" not in src


TESTS = [test_overlay_edit_remove_add, test_remove_added_only_forgets, test_edits_through_and_age,
         test_get_nil_without_list_or_edits, test_money_parsing, test_window_builds_and_edits, test_window_scrolls,
         test_no_ah_calls]

if __name__ == "__main__":
    for t in TESTS:
        t()
        print("ok", t.__name__)
    print("Wuwei carry list harness: OK")
