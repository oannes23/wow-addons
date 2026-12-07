"""Wuwei (SPEC D-112): study lanes, a per-house mode, gap and rounds, the 36-round clamp, the commodity row cap and the
overrun notice.

  uv run --no-project --with lupa python tools/luatest/wuwei_d112_test.py
Reuses the D-111 harness. Every name is a placeholder token.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_d105_test as sv  # noqa: E402
import wuwei_d111_test as d111  # noqa: E402
import wuwei_steals_test as st  # noqa: E402

S5, S6 = sv.S5, sv.S6


def block(rt, ns, ids114, ids117=(), top="gap = 1200, rounds = 3", lanes=""):
    ns.SELLERS = rt.eval("{ through = 0, items = { 1 }, study = { %s, houses = { [114] = { %s }, [117] = { %s } }%s } }"
                         % (top, ",".join(map(str, ids114)), ",".join(map(str, ids117)),
                            (", lanes = { %s }" % lanes) if lanes else ""))


def test_lane_overrides_clamps_and_modes():
    rt, ns, g = sv.boot()
    S = ns.Sellers
    block(rt, ns, [1, 2, 3], [4], lanes='[114] = { mode = "snipe", gap = 120, rounds = 30 }, '
                                         '[117] = { mode = "lane", gap = 600, rounds = 6 }')
    ids, gap, rounds, mode = S.StudyList(114)
    assert (list(ids.values()), gap, rounds, mode) == ([1, 2, 3], 120, 30, "snipe")
    assert S.StudyList(117)[1:] == (600, 6, "lane")
    assert S.STUDY_ROUNDS_MAX == 36 and S.STUDY_GAP_MIN == 60
    # out-of-range lane values fall back to the block's, then the defaults; an unknown mode is a plain lane
    block(rt, ns, [1], lanes='[114] = { mode = "bogus", gap = 59, rounds = 37 }')
    assert S.StudyList(114)[1:] == (1200, 3, "lane")
    block(rt, ns, [1], top="gap = 90, rounds = 36", lanes='[114] = { gap = 30, rounds = 0 }')
    assert S.StudyList(114)[1:] == (90, 36, "lane")
    block(rt, ns, [1], top="gap = 90, rounds = 37")
    assert S.StudyList(114)[1:] == (90, 3, "lane")                              # was a 12-round ceiling in D-111
    # without lanes (a D-111 block) nothing changes; a house without a lane entry uses the block
    block(rt, ns, [1], [2], lanes='[114] = { mode = "snipe", gap = 120, rounds = 4 }')
    assert S.StudyList(117)[1:] == (1200, 3, "lane")
    ns.SELLERS = rt.eval("{ through = 0 }")
    assert S.StudyList(114)[1:] == (1200, 3, "lane")


def test_snipe_study_runs_its_own_cadence():
    rt, ns, g = sv.boot()
    S = ns.Sellers
    ids = [62001, 62002, 62003]
    block(rt, ns, ids, lanes='[114] = { mode = "snipe", gap = 120, rounds = 14 }')
    g.IRES[62001] = sv.lua_rows(rt, [sv.irow(7, buyout=900, owners=[S5])])
    before = len(g.printed)
    assert S.ToggleStudy() is True
    o = sv.printed(g, before)
    assert "Snipe study started: 3 items at house 114, 14 rounds 2m apart (about 26m)." in o, o
    assert "snipe r1/14" in st.strip(S.StatusText())
    d111.drive(g, ns, until=lambda: S.sweep.waitUntil is not None)
    assert "study round 1/14 done, next in" in st.strip(S.StatusText())
    d111.drive(g, ns)
    sends = [(int(q.id), q.t) for q in g.sq.values()]
    assert [i for i, _ in sends] == ids * 14, len(sends)
    starts = [t for i, t in sends if i == 62001]
    assert len(starts) == 14 and all(b - a >= 120 - 1e-9 for a, b in zip(starts, starts[1:])), starts
    assert all(b - a < 125 for a, b in zip(starts, starts[1:])), starts           # started on time, not drifting
    assert sv.stored(g)[0][0].split(",")[2] == "study"
    run = g.WuweiDB.sellers.study.runs[1]
    assert (run.house, run.rounds, run.gap, run.n, run.mode) == (114, 14, 120, 3, "snipe")
    assert S.sweep.overruns == 0
    # searches stay inside the shared throttle's study budget (limit - RESERVE) in any sliding minute
    ts = [t for _, t in sends]
    assert sv.max_in_window(ts) <= ns.Throttle.limit - S.RESERVE
    lines = "\n".join(st.strip(x) for x in S.Lines().values())
    assert "study list 3 items at house 114 (14 rounds, 2m apart, snipe)" in lines, lines
    sv.no_names(sv.printed(g, before))
    st.no_forbidden(g)


def test_a_study_reads_only_the_cheap_end_of_a_commodity_book():
    rt, ns, g = sv.boot()
    S = ns.Sellers
    block(rt, ns, [62101, 62102], lanes='[114] = { mode = "snipe", gap = 120, rounds = 1 }')
    g.COMMOD[62101] = True
    g.CRES[62101] = sv.lua_rows(rt, [sv.crow(5000 + i, 10, 40 + i, [S5]) for i in range(35)])
    g.IRES[62102] = sv.lua_rows(rt, [sv.irow(6000 + i, buyout=900 + i, owners=[S6]) for i in range(30)])
    S.StartStudy()
    d111.drive(g, ns)
    rows, _ = sv.stored(g)
    by_item = {}
    for r in rows:
        p = r.split(",")
        by_item.setdefault(p[4], []).append(p)
    assert len(by_item["62101"]) == S.STUDY_COMMODITY_ROWS and len(by_item["62102"]) == 30
    assert {int(p[6]) for p in by_item["62101"]} == set(range(40, 40 + S.STUDY_COMMODITY_ROWS))   # the cheapest 20
    q = [x.split(",") for x in g.WuweiDB.sellers.study.q.values()]
    assert [(e[4], e[6]) for e in q] == [("62101", "20"), ("62102", "30")], q
    # outside a study the commodity book is read whole
    sv.commodity_search(rt, g, 62101, [sv.crow(7000 + i, 10, 40 + i, [S5]) for i in range(35)])
    assert sum(1 for r in sv.stored(g)[0] if r.split(",")[4] == "62101" and r.split(",")[2] == "search") == 35


def test_a_round_that_outlasts_its_gap_says_so():
    rt, ns, g = sv.boot()
    S = ns.Sellers
    ids = list(range(62201, 62301))                                               # 100 items at 0.8 s: ~80 s > 60 s
    block(rt, ns, ids, lanes='[114] = { mode = "lane", gap = 60, rounds = 2 }')
    before = len(g.printed)
    S.StartStudy()
    d111.drive(g, ns)
    o = sv.printed(g, before)
    assert "Study round 1 ran past its 1m gap; the next one starts now." in o, o
    assert S.sweep.overruns == 1 and S.sweep.result == "done"
    starts = [q.t for q in g.sq.values() if int(q.id) == 62201]
    assert len(starts) == 2 and starts[1] - starts[0] >= 60


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-112 harness: OK")


if __name__ == "__main__":
    main()
