"""Wuwei (SPEC D-111): the study sweep, the same items searched in several rounds minutes apart.

  uv run --no-project --with lupa python tools/luatest/wuwei_d111_test.py
Reuses the D-105 harness (search results with owners, a SendSearchQuery that answers synchronously). Every name is a
placeholder token.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_d105_test as sv  # noqa: E402
import wuwei_steals_test as st  # noqa: E402

S5, S6 = sv.S5, sv.S6


def study_list(rt, ns, ids114, ids117=(), gap=1200, rounds=3, through=0):
    ns.SELLERS = rt.eval("{ through = %d, items = { 1 }, study = { gap = %d, rounds = %d, houses = { [114] = { %s }, "
                         "[117] = { %s } } } }" % (through, gap, rounds, ",".join(map(str, ids114)),
                                                  ",".join(map(str, ids117))))


def drive(g, ns, step=1.0, limit=20000, until=None):
    n = 0
    while ns.Sellers.Active() and n < limit:
        g.now += step
        ns.Sellers.Tick()
        n += 1
        if until and until():
            return
    assert not ns.Sellers.Active(), "study never ended"


def results(rt, g, by_round):
    """by_round(round) -> {itemID: [irow, ...]}: what each round's searches return."""
    def set_round(r):
        for item, rows in by_round(r).items():
            g.IRES[item] = sv.lua_rows(rt, rows)
    return set_round


def test_rounds_rows_and_log():
    rt, ns, g = sv.boot()
    study_list(rt, ns, [61001, 61002, 61003])
    set_round = results(rt, g, lambda r: {
        61001: [sv.irow(1, owners=[S5])],                                     # there every round
        61002: [],                                                            # empty book
        61003: [sv.irow(3, owners=[S6])] if r == 1 else [sv.irow(4, buyout=9000, owners=[S6])],  # reposted by S6
    })
    set_round(1)
    before = len(g.printed)
    assert ns.Sellers.ToggleStudy() is True and ns.Sellers.Mode() == "study"
    S = ns.Sellers
    drive(g, ns, until=lambda: S.sweep.waitUntil is not None)
    assert "study round 1/3 done, next in 19m" in st.strip(S.StatusText())
    set_round(2)
    drive(g, ns, until=lambda: S.sweep.round == 3)
    drive(g, ns)
    sends = [(int(q.id), q.t) for q in g.sq.values()]
    assert [i for i, _ in sends] == [61001, 61002, 61003] * 3, sends
    starts = [t for i, t in sends if i == 61001]
    assert all(b - a >= 1200 - 1e-9 for a, b in zip(starts, starts[1:])), starts   # rounds gap s apart (start to start)
    rows, _ = sv.stored(g)
    assert all(r.split(",")[2] == "study" for r in rows), rows
    auc = [r.split(",")[8] for r in rows]
    assert auc.count("1") == 3, auc                                           # no dedup between rounds
    assert auc.count("3") == 1 and auc.count("4") == 2
    q = [x.split(",") for x in g.WuweiDB.sellers.study.q.values()]
    assert len(q) == 9 and all(e[5] == "a" for e in q), q
    assert [(e[3], e[4], e[6]) for e in q[:3]] == [("1", "61001", "1"), ("1", "61002", "0"), ("1", "61003", "1")]
    assert {e[0] for e in q} == {str(sv.SERVER)} and {e[2] for e in q} == {"114"}
    run = g.WuweiDB.sellers.study.runs[1]
    assert (run.house, run.rounds, run.gap, run.n) == (114, 3, 1200, 3)
    o = sv.printed(g, before)
    assert "Study started: 3 items at house 114, 3 rounds 20m apart." in o and "Study done at house 114: 3 rounds" in o, o
    sv.no_names(o)
    st.no_forbidden(g)


def test_same_round_repeats_are_deduped_and_timeouts_logged():
    rt, ns, g = sv.boot()
    study_list(rt, ns, [61101, 61102], rounds=1)
    g.IRES[61101] = sv.lua_rows(rt, [sv.irow(11, owners=[S5])])
    rt.execute("""
      local orig = C_AuctionHouse.SendSearchQuery
      C_AuctionHouse.SendSearchQuery = function(key, s, sep)
        if key.itemID == 61102 then sq[#sq + 1] = { id = key.itemID, t = now } return end -- never answered
        orig(key, s, sep)
        fire("ITEM_SEARCH_RESULTS_ADDED", key, nil)                                    -- Blizzard pages the same rows
      end""")
    ns.Sellers.StartStudy()
    drive(g, ns)
    rows, _ = sv.stored(g)
    assert len(rows) == 1, rows
    q = [x.split(",") for x in g.WuweiDB.sellers.study.q.values()]
    assert [(e[4], e[5]) for e in q] == [("61101", "a"), ("61102", "t")], q


def test_closing_the_ah_pauses_and_the_study_continues():
    rt, ns, g = sv.boot()
    study_list(rt, ns, [61201, 61202, 61203], rounds=2, gap=600)
    S = ns.Sellers
    S.StartStudy()
    drive(g, ns, until=lambda: S.sweep.done >= 1)
    g.AuctionHouseFrame.shown = False
    g.fire("AUCTION_HOUSE_CLOSED")
    assert S.Active() and S.Mode() == "study"
    n = len(g.sq)
    for _ in range(30):
        g.now += 1
        S.Tick()
    assert len(g.sq) == n and "auction house closed" in st.strip(S.StatusText())  # paused: nothing sent
    g.AuctionHouseFrame.shown = True
    drive(g, ns, until=lambda: S.sweep.waitUntil is not None)
    assert [int(q.id) for q in g.sq.values()] == [61201, 61202, 61203]
    g.AuctionHouseFrame.shown = False                                          # away during the wait
    g.fire("AUCTION_HOUSE_CLOSED")
    for _ in range(700):
        g.now += 1
        S.Tick()
    assert S.Active() and len(g.sq) == 3                                         # round 2 waits for the AH
    g.AuctionHouseFrame.shown = True
    drive(g, ns)
    assert [int(q.id) for q in g.sq.values()] == [61201, 61202, 61203] * 2
    assert S.sweep.result == "done"


def test_idle_limit_other_house_and_mutual_exclusion():
    rt, ns, g = sv.boot()
    study_list(rt, ns, [61301, 61302])
    S = ns.Sellers
    S.StartStudy()
    before = len(g.printed)
    assert S.Toggle() is False and S.Mode() == "study"                         # no seller sweep during a study
    assert "a study is running" in sv.printed(g, before)
    drive(g, ns, until=lambda: S.sweep.waitUntil is not None)
    g.AuctionHouseFrame.shown = False
    g.fire("AUCTION_HOUSE_CLOSED")
    for _ in range(S.STUDY_IDLE + 2):
        g.now += 1
        S.Tick()
    assert not S.Active() and "auction house closed too long" in sv.printed(g, before)
    # another house ends it
    g.AuctionHouseFrame.shown = True
    S.StartStudy()
    rt.execute("return function(ns) ns.Sellers.House = function() return 117 end end")(ns)
    g.now += 1
    S.Tick()
    assert not S.Active() and "another house" in sv.printed(g, before)
    # no study during a seller sweep
    rt.execute("return function(ns) ns.Sellers.House = function() return 114 end end")(ns)
    S.StartSweep()
    assert S.Mode() == "sweep" and S.StartStudy() is False
    S.StopSweep("stop")


def test_no_list_prune_panel_and_slash():
    rt, ns, g = sv.boot()
    study_list(rt, ns, [], [61401])
    before = len(g.printed)
    assert ns.Sellers.StartStudy() is False
    assert "Study: no study list for house 114 yet" in sv.printed(g, before)
    study_list(rt, ns, [61401], rounds=1)
    ns.Panel.SetMode("steals") if hasattr(ns.Panel, "SetMode") else None
    g.SlashCmdList["WUWEI"]("sellers study")
    assert ns.Sellers.Mode() == "study"
    ns.Panel.Refresh()
    f = ns.Panel.frame
    if f.study.shown:
        assert f.study.text == "Stop study" and f.sweep.text == "Seller sweep"
    drive(g, ns)
    lines = "\n".join(st.strip(x) for x in ns.Sellers.Lines().values())
    assert "study list 1 items at house 114 (1 rounds, 20m apart)" in lines and "1 study searches logged" in lines, lines
    # the pipeline's through stamp prunes the log with the rows
    ns.SELLERS.through = sv.SERVER + 10
    ns.Sellers.Prune()
    assert len(g.WuweiDB.sellers.study.q) == 0 and len(g.WuweiDB.sellers.study.runs) == 0
    assert "usage: /wuwei sellers [sweep | study | stop | debug]" in "\n".join(
        st.strip(x) for x in ns.Sellers.Slash("bogus").values())


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-111 harness: OK")


if __name__ == "__main__":
    main()
