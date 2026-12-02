"""D-103 harness for addons/Wuwei (Wanted.lua, the steals scan's Wanted / All modes).

  uv run --no-project --with lupa python tools/luatest/wuwei_d103_test.py
Reuses the steals harness (fake browse/item-search backends). Covers: the wanted list with its overlay, date windows,
houses, automatic-price staleness, the qty cap from the trading book's buys, carry buy lines joining at their `from`
house (a wanted line wins), Wanted mode scanning only the wanted set, All mode putting it at the front of the queue,
WANTED / CARRY / CHECK rows, commodities (no isolation guard, units under the limit), the in-game edits, the panel
toggle and Orrery option, and that no restricted or buying API is called. Item ids and names are placeholders.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_steals_test as st  # noqa: E402

ROOT = st.ROOT
strip, out, run, live, qs, no_forbidden = st.strip, st.out, st.run, st.live, st.qs, st.no_forbidden

SERVER = 1794210120  # the harness's GetServerTime (2026-11-09T07:42:00Z)
GEN = "2026-11-09T06:00:00Z"
GEN_AT = 1794204000

# Placeholders: 13518 / 8485 / 13335 are in the harness's NAMES; 2772 (Iron Ore) stands in for a commodity.
WANTED = """
ns.WANTED = { generated = "%s", generatedAt = %d, items = {
  { id = 2772, tag = "faire", set = 5000, qty = 40, commodity = true },
  { id = 8485, tag = "raid", auto = { [114] = 90000, [117] = 70000 }, basis = { [114] = "7d sales", [117] = "7d sales" } },
  { id = 13335, tag = "holiday", house = 117, set = 5000000 },
  { id = 4304, tag = "later", set = 100, from = %d },
  { id = 4338, tag = "past", set = 100, to = %d },
  { id = 2589, tag = "noprice" },
} }
""" % (GEN, GEN_AT, SERVER + 86400, SERVER - 60)


def boot(plan=None, house=114, wanted=WANTED, mode=None):
    rt, ns, g = st.boot2(plan or st.plan_by_house(), house)
    if wanted:
        rt.execute("return function(ns) " + wanted + " end")(ns)
    if mode:
        g.WuweiDB.stealsMode = mode
    ns.Steals.ResetWanted()
    return rt, ns, g


def why(W, line, house=114):
    r = W.Resolve(line, house)
    return r[1] if isinstance(r, tuple) else None


def wset(ns, house=114):
    return {int(k): v for k, v in ns.Wanted.Set(house).items()}


def test_lines_windows_houses_and_prices():
    rt, ns, g = boot()
    W = ns.Wanted
    s = wset(ns)
    assert sorted(s) == [2772, 8485], sorted(s)        # 13335 is 117-only; 4304 not yet; 4338 ended; 2589 no price
    assert s[2772].buyMax == 5000 and s[2772].basis == "set" and s[2772].left == 40 and s[2772].src == "wanted"
    assert s[8485].buyMax == 90000 and s[8485].basis == "auto: 7d sales" and s[8485].left is None
    s117 = wset(ns, 117)
    assert sorted(s117) == [2772, 8485, 13335] and s117[8485].buyMax == 70000
    reasons = {}
    for line in W.Lines().values():
        reasons[int(line.id)] = why(W, line)
    assert reasons[13335] == "other house" and reasons[4304] == "not yet" and reasons[4338] == "ended"
    assert reasons[2589] == "no price" and reasons[2772] is None
    # Automatic prices go stale (re-export to refresh); an owner-set price never does.
    g.server = GEN_AT + W.AUTO_STALE + 1
    s = wset(ns)
    assert 8485 not in s and 2772 in s
    g.server = SERVER
    # The window's ends: active at `from` exactly, still active at `to` exactly.
    line = rt.eval("{ id = 1, set = 10, from = %d, to = %d }" % (SERVER, SERVER))
    assert W.Resolve(line, 114) is not None


def test_qty_cap_counts_bank_book_buys():
    rt, ns, g = boot()
    g.WuweiDB.ledger = rt.eval("""{
      { kind = "buy", itemID = 2772, qty = 15, ts = %d, book = "bank" },
      { kind = "buy", itemID = 2772, qty = 100, ts = %d, book = "main" },
      { kind = "buy", itemID = 2772, qty = 100, ts = %d, book = "bank" },
      { kind = "sell", itemID = 2772, qty = 5, ts = %d } }""" % (GEN_AT + 10, GEN_AT + 10, GEN_AT - 10, GEN_AT + 20))
    assert wset(ns)[2772].left == 25                   # play buys and buys before the export don't count
    g.WuweiDB.ledger[5] = rt.eval('{ kind = "buy", itemID = 2772, qty = 25, ts = %d }' % (GEN_AT + 30))
    assert 2772 not in wset(ns)                         # filled: no more alerts
    line = [x for x in ns.Wanted.Lines().values() if x.id == 2772][0]
    assert why(ns.Wanted, line) == "done"
    # Raising the cap in game restarts the count at the edit
    g.server = SERVER + 100
    ns.Wanted.Want(2772, rt.eval("{ qty = 10 }"))
    assert wset(ns)[2772].left == 10


def test_carry_lines_join_at_their_from_house():
    carry = """ns.CARRY = { generated = "%s", generatedAt = %d, items = {
      { id = 2772, buyMax = 9999, qty = 3, ask = 20000 },
      { id = 13518, buyMax = 300000, qty = 2, ask = 900000 },
      { id = 3357, ask = 9000 } } }""" % (GEN, GEN_AT)
    rt, ns, g = boot(wanted=WANTED + carry)
    s = wset(ns)
    assert s[2772].src == "wanted" and s[2772].buyMax == 5000          # the wanted line wins the item
    assert s[13518].src == "carry" and s[13518].buyMax == 300000 and s[13518].left == 2 and s[13518].basis == "carry"
    assert 3357 not in s                                               # sell-only carry line: not a buy
    assert 13518 not in wset(ns, 117)                                  # carry buys happen at their `from` house only
    ids = [int(x) for x in ns.Wanted.Order(ns.Wanted.Set(114)).values()]
    assert ids == [2772, 8485, 13518], ids                             # wanted lines first, then carry lines
    # Carry's own quantity rule: bought by a bank alt counts
    g.WuweiDB.ledger = rt.eval('{ { kind = "buy", itemID = 13518, qty = 2, ts = %d, book = "bank" } }' % (GEN_AT + 5))
    assert 13518 not in wset(ns)


def test_wanted_mode_scans_only_the_wanted_set():
    rt, ns, g = boot(mode="wanted")
    S = ns.Steals
    assert S.Mode() == "wanted" and S.On() and S.Count() == 0 and S.Entry(13518) is None
    # 8485 (auto price 9g, single listing) one listing under: WANTED. 13518 (watchlist only) cheap: ignored in this mode.
    # 2772 (commodity, set 50s): one unit price under.
    g.COMMOD[2772] = True
    live(rt, g, i8485=[(80000, 0, 1)], i13518=[(1000,)], i2772=[(4000, 0, 300)])
    before = len(g.printed)
    assert S.Scan() is True
    run(g, ns)
    sent = sorted({int(k.itemID) for q in g.aq.values() if q.kind == "keys" for k in q.sentKeys.values()})
    assert sent == [2772, 8485], sent                                  # only the wanted set at 114
    assert all(q.kind in ("keys", "item") for q in g.aq.values()), qs(g)
    assert sorted(int(k) for k in S.wfound.keys()) == [2772, 8485] and len(list(S.found.keys())) == 0
    o = out(g, before)
    assert "WANTED [Iron Ore] listed at 40s · ≤ 50s (set) · faire · ×40 left · 300 units listed" in o, o
    assert "WANTED [Cat Carrier (Bombay)] listed at 8g · ≤ 9g (auto: 7d sales) · raid · 1 listed" in o, o
    assert len(g.sounds) == 1
    rows = st.rows_ui(ns)
    assert [r[0] for r in rows[:2]] == ["WANTED", "WANTED"], rows
    cat = [r for r in rows if r[1] == "Cat Carrier (Bombay)"][0]
    assert cat[2] == "8g · ≤ 9g (auto: 7d sales) · raid · 1 listed" and cat[3] == "89%", cat
    assert strip(ns.Panel.frame.steals.text).startswith("Wanted: 2 found · 2 looked for"), ns.Panel.frame.steals.text
    assert ns.Panel.frame.smode.text == "Mode: Wanted" and ns.Panel.frame.scan.text == "Scan wanted"
    # Search hand-off is the same as STEAL rows
    b = ns.Panel.frame.rows[1].button
    b.scripts.OnClick(b)
    ah = g.AuctionHouseFrame
    assert len(ah.queried) == 1 and ah.queried[1].key.itemID in (2772, 8485)
    # Over the limit next time: the row goes
    live(rt, g, i8485=[(95000, 0, 1)], i2772=[(4000, 0, 300)])
    S.Scan(); run(g, ns)
    assert sorted(int(k) for k in S.wfound.keys()) == [2772]
    no_forbidden(g)


def test_commodity_no_check_and_units_under():
    rt, ns, g = boot(mode="wanted", wanted=WANTED.replace("set = 5000, qty = 40, commodity = true",
                                                         "auto = { [114] = 5000 }, basis = { [114] = \"14d low\" }"))
    S = ns.Steals
    g.COMMOD[2772] = True
    live(rt, g, i2772=[(4000, 0, 900)])                 # 900 units at the floor: a commodity has no isolation guard
    S.Scan(); run(g, ns)
    f = S.wfound[2772]
    assert f is not None and not f.check and f.commodity is True
    assert not any(q.kind == "item" for q in g.aq.values())            # no depth query for a commodity
    # Commodity results loaded (the player's Search): units under the limit counted, no new query
    rt.execute("""
      CRES = { [2772] = { { unitPrice = 4000, quantity = 30 }, { unitPrice = 5000, quantity = 12 }, { unitPrice = 7000, quantity = 500 } } }
      C_AuctionHouse.GetNumCommoditySearchResults = function(id) return #(CRES[id] or {}) end
      C_AuctionHouse.GetCommoditySearchResultInfo = function(id, i) return (CRES[id] or {})[i] end
    """)
    n = len(g.aq)
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2772)
    assert S.wfound[2772].under == 42 and len(g.aq) == n
    rows = st.rows_ui(ns)
    assert rows[0][2] == "40s · ≤ 50s (auto: 14d low) · faire · 42 under", rows[0]
    # Client says it isn't a commodity, despite the export hint: the isolation guard applies (auto price)
    g.COMMOD[2772] = False
    assert S.IsCommodity(2772, {"commodity": True}) is False
    no_forbidden(g)


def test_auto_single_listing_check_and_owner_price_direct():
    w = WANTED.replace('{ id = 13335, tag = "holiday", house = 117, set = 5000000 }',
                       '{ id = 13335, tag = "holiday", set = 5000000 }')
    rt, ns, g = boot(mode="wanted", wanted=w)
    S = ns.Steals
    g.WuweiDB.stealsDepth = False
    # Five listings under each: 8485 is auto-priced (CHECK), 13335 owner-priced (WANTED, no guard)
    live(rt, g, i8485=[(80000, 0, 5)], i13335=[(4000000, 0, 5)])
    S.Scan(); run(g, ns)
    assert S.wfound[8485].check is True and not S.wfound[13335].check
    assert len(g.sounds) == 1                                          # the CHECK row alone makes no sound
    rows = st.rows_ui(ns)
    sig = [r[0] for r in rows]
    assert sig[0] == "WANTED" and "CHECK" in sig and sig.index("CHECK") > sig.index("WANTED"), rows
    # Depth search: isolated -> confirmed WANTED with units under; a falling floor drops it
    st.set_isr(rt, g, i8485=[(80000,), (120000,), (130000,)])
    before = len(g.printed)
    st.search_event(rt, g, 8485)
    f = S.wfound[8485]
    assert f and not f.check and f.searched and f.under == 1, out(g, before)
    assert "WANTED confirmed, 1 under 9g · lowest 8g" in out(g, before)
    st.set_isr(rt, g, i8485=[(80000,), (81000,), (82000,), (83000,)])
    S.wfound[8485] = None
    st.search_event(rt, g, 8485)
    assert S.wfound[8485] is None and "falling floor, not a deal at the auto price" in out(g, before)
    no_forbidden(g)


def test_auto_depth_runs_on_wanted_checks():
    rt, ns, g = boot(mode="wanted")
    S = ns.Steals
    live(rt, g, i8485=[(80000, 0, 5)])
    st.set_isr(rt, g, i8485=[(80000,), (200000,), (210000,)])         # isolated: the depth check confirms it
    before = len(g.printed)
    S.Scan(); run(g, ns)
    assert [int(q.id) for q in g.aq.values() if q.kind == "item"] == [8485], qs(g)
    f = S.wfound[8485]
    assert f and not f.check and f.searched, out(g, before)
    assert "[Cat Carrier (Bombay)]: WANTED confirmed, 1 under 9g · lowest 8g" in out(g, before)
    assert len(g.sounds) == 1
    no_forbidden(g)


def test_all_mode_puts_wanted_first():
    plan = st.big_plan(300, 60)
    rt, ns, g = boot(plan=plan, mode=None)
    S = ns.Steals
    assert S.Mode() == "all"
    assert strip(S.StatusText()) == "Steals: 360 watched · Scan steals to check · 2 wanted first", S.StatusText()
    jobs = list(S.BuildJobs().values())
    assert jobs[0].wanted and jobs[0].key.startswith("wkeys:"), jobs[0].key
    wanted_ids = sorted(int(i) for i in jobs[0].ids.values())
    assert wanted_ids == [2772, 8485], wanted_ids
    assert not any(j.wanted for j in jobs[1:])
    planned = {int(i) for j in jobs[1:] for i in j.ids.values()}
    assert not (planned & {2772, 8485})                                # an item is scanned once
    # Fallback mode (keys mute): over several clicks. Wanted items get class groups of their own from the client's
    # item data (GetItemInfoInstant), and every click starts with them; the watchlist resumes at its cursor.
    rt.execute("""C_Item.GetItemInfoInstant = function(id)
      local c = CLASS[id]; if not c then return nil end
      return id, "t", "s", "", 0, c[1], c[2] end""")
    g.CLASS[2772] = rt.eval("{ 7, 7 }")
    for i in range(60):
        g.NAMES[400000 + i] = "Gear Item %02d" % i
    S.keysOK = False
    jobs = list(S.BuildJobs().values())
    assert sorted(j.key for j in jobs[:2]) == ["wclass:15:2", "wclass:7:7"], [j.key for j in jobs[:4]]
    assert all(j.wanted for j in jobs[:2])
    assert not any(j.wanted for j in jobs[2:])
    S.Scan(); run(g, ns)
    assert S.state.result == "budget" and S.cursor and not S.cursor.startswith("w"), (S.state.result, S.cursor, len(g.aq))
    cur = S.cursor
    g.aq = rt.eval("{}")
    g.now += 121
    S.Scan(); run(g, ns)
    f1, f2 = g.aq[1], g.aq[2]
    assert f1.kind == "class" and f2.kind == "class"
    assert {f1.q.itemClassFilters[1].classID, f2.q.itemClassFilters[1].classID} == {7, 15}
    k3 = g.aq[3]
    assert k3.kind in ("class", "name") and cur  # third query is the watchlist job at the old cursor
    no_forbidden(g)


def test_wanted_mode_without_a_watchlist_block():
    rt, ns, g = boot(plan='{ generated = "2026-11-09T07:00:00Z", houses = { [114] = "Horde" }, items = {} }',
                     mode="wanted")
    S = ns.Steals
    assert S.Data() is None and S.On()
    live(rt, g, i2772=[(4000, 0, 10)])
    assert S.Scan() is True
    run(g, ns)
    assert S.wfound[2772] is not None
    # No wanted lines here either: a clear message, no query
    rt.execute("return function(ns) ns.WANTED = nil end")(ns)
    S.ResetWanted()
    before = len(g.printed)
    n = len(g.aq)
    assert S.Scan() is False and len(g.aq) == n
    o = out(g, before)
    assert "No steals list in the current plan." in o or "No active wanted lines" in o, o


def test_slash_edits_overlay_and_mode():
    rt, ns, g = boot()
    slash = g.SlashCmdList["WUWEI"]
    W = ns.Wanted
    # Parse: price (g/s/c or auto), bare number = qty, a word = tag
    id_, f = W.ParseWant("12345 4g50s 20 faire")
    assert id_ == 12345 and f.buy == 45000 and f.qty == 20 and f.tag == "faire"
    id_, f = W.ParseWant("|cffffffff|Hitem:2772::::::::60:::::|h[Iron Ore]|h|r auto")
    assert id_ == 2772 and f.buy == 0
    assert W.ParseWant("hello")[0] is None
    g.server = SERVER + 10
    slash("want 2589 75s 12 raid")                     # a listed line without a price gets one
    e = g.WuweiDB.wantedEdits[2589]
    assert e.buy == 7500 and e.qty == 12 and e.tag == "raid" and e.ts == SERVER + 10 and not e.added
    assert wset(ns)[2589].buyMax == 7500 and wset(ns)[2589].left == 12
    slash("want 777 1g")                               # a new line
    assert g.WuweiDB.wantedEdits[777].added is True and 777 in wset(ns)
    slash("want 2772 auto")                            # back to auto: no auto value exported for it -> no price
    assert 2772 not in wset(ns)
    slash("unwant 8485")
    assert g.WuweiDB.wantedEdits[8485].removed is True and 8485 not in wset(ns)
    slash("unwant 777")                                # an in-game line is simply forgotten
    assert g.WuweiDB.wantedEdits[777] is None
    before = len(g.printed)
    slash("wanted")
    o = out(g, before)
    assert "wanted: 5 lines" in o and "(edited)" in o, o
    # Merged by the pipeline: edits at or before editsThrough are ignored
    rt.execute("return function(ns) ns.WANTED.editsThrough = %d end" % (SERVER + 10))(ns)
    assert wset(ns).get(2589) is None and 8485 in wset(ns)
    # Mode: slash, refused mid-scan, panel toggle, Orrery option
    slash("steals wanted"); assert g.WuweiDB.stealsMode == "wanted"
    slash("steals all"); assert g.WuweiDB.stealsMode is None
    ns.Panel.SetMode("steals")
    sm = ns.Panel.frame.smode
    assert sm.text == "Mode: All"
    sm.scripts.OnClick(sm)
    assert g.WuweiDB.stealsMode == "wanted" and ns.Panel.frame.smode.text == "Mode: Wanted"
    live(rt, g, i2772=[(4000, 0, 10)])
    g.respond = "defer"
    ns.Steals.Scan()
    before = len(g.printed)
    slash("steals all")
    assert g.WuweiDB.stealsMode == "wanted" and "Stop the scan first" in out(g, before)
    ns.Steals.Cancel("cancel")
    # The only saved state written: stealsMode and wantedEdits (plus what other features already wrote)
    no_forbidden(g)


def test_tooltip_line():
    rt, ns, g = boot()
    t = strip(ns.Tooltip.Line(2772))
    assert t == "Wuwei: WANTED ≤ 50s (set) · faire · ×40 left", t
    assert strip(ns.Tooltip.Line(4304)) == "Wuwei: WANTED (not yet) · later"
    g.WuweiDB.enabled = False
    assert ns.Wanted.TooltipLine(2772) is None


def test_grep_safety():
    for name in ("Wanted.lua", "Steals.lua"):
        src = (ROOT / name).read_text()
        code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
        for bad in ("HasRestrictions", "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "PlaceBid",
                    "ReplicateItems", "StartItemBuyout", "SetCVar", "SetBinding", "PickupAction"):
            assert bad not in code, (name, bad)
    assert re.search(r"^Wanted\.lua$", (ROOT / "Wuwei_Forever.toc").read_text(), re.M)


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-103 harness: OK")


if __name__ == "__main__":
    main()
