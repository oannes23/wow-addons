"""Camp log harness for addons/Wuwei (Camp.lua, SPEC D-078).

  uv run --no-project --with lupa python tools/luatest/wuwei_camp_test.py
Covers: a Blackwater house outside the Blackwater towns is logged as the camp auctioneer (announced once a day);
town AHs (Orgrimmar, Booty Bay) are not logged; mail/bank outside towns are logged with position; the reset-day key;
manual sightings; the log cap; /wuwei camp and the POI probe print without errors.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402
import wuwei_phase2_test as p2  # noqa: E402

CAMP_EXTRA = r"""
date = os.date
nowEpoch = 1795900000
time = function() return nowEpoch end
resetIn = 3 * 3600 + 17
C_DateAndTime = { GetSecondsUntilDailyReset = function() return resetIn end }
C_Map.GetPlayerMapPosition = function(m, u) return { GetXY = function() return 0.51234, 0.30987 end } end
C_AreaPoiInfo = {
  GetAreaPOIForMap = function(m) return m == 85 and { 7001 } or {} end,
  GetAreaPOIInfo = function(m, id) return { name = "Logistics Camp", description = "Auctioneer",
    position = { GetXY = function() return 0.5, 0.3 end } } end,
  GetAreaPOISecondsLeft = function(id) return 4242 end,
}
"""


def boot():
    rt, ns = p1.boot(extra=p2.EXTRA + CAMP_EXTRA)
    g = rt.globals()
    g.mkAH2()
    return rt, ns, g


def log(ns):
    t = ns.db.campLog
    return [t[i] for i in range(1, len(t) + 1)] if t else []


def said(g):
    return [p1.strip_colors(g.printed[i]) for i in range(1, len(g.printed) + 1)]


def test_camp_ah_logged_and_announced():
    rt, ns, g = boot()
    g.zone, g.subzone, g.probeRate = "Durotar", "Logistics Camp", 0.125      # Horde zone, Blackwater house
    g.fire("AUCTION_HOUSE_SHOW")
    L = log(ns)
    assert len(L) == 1 and L[0].kind == "ah" and L[0].house == 117 and L[0].src == "auto", L
    assert L[0].map == 85 and abs(L[0].x - 0.5123) < 1e-9 and L[0].sub == "Logistics Camp"
    day = L[0].day
    assert day == round((g.nowEpoch + g.resetIn) / 3600) * 3600, day          # the reset, rounded to the hour
    assert any("Crossroads camp: Blackwater auctioneer today" in s for s in said(g))
    n = len(said(g))
    g.fire("AUCTION_HOUSE_SHOW")                                                # second visit: logged, not re-announced
    assert len(log(ns)) == 2
    assert not any("auctioneer today" in s for s in said(g)[n:])


def test_town_ahs_not_logged():
    rt, ns, g = boot()
    g.zone, g.subzone, g.probeRate = "Orgrimmar", "", "auto"
    g.fire("AUCTION_HOUSE_SHOW")
    g.zone, g.subzone = "Stranglethorn Vale", "Booty Bay"
    g.fire("AUCTION_HOUSE_SHOW")
    assert log(ns) == [], log(ns)


def test_mail_and_bank_outside_towns():
    rt, ns, g = boot()
    g.zone, g.subzone = "Orgrimmar", ""
    g.fire("MAIL_SHOW")
    assert log(ns) == []
    g.zone, g.subzone = "The Barrens", "The Crossroads"
    g.fire("MAIL_SHOW"); g.fire("BANKFRAME_OPENED")
    assert [e.kind for e in log(ns)] == ["mail", "bank"]
    assert all(e.house is None and e.x for e in log(ns))


def test_manual_cap_show_probe():
    rt, ns, g = boot()
    slash = g.SlashCmdList["WUWEI"]
    slash("camp bank")
    assert log(ns)[-1].kind == "bank" and log(ns)[-1].src == "manual"
    slash("camp ah")
    assert log(ns)[-1].house == 117
    slash("camp")
    out = said(g)
    assert any("TODAY" in s and "Blackwater AH (manual)" in s for s in out), out[-4:]
    slash("camp probe")
    assert any("7001 Logistics Camp | Auctioneer" in s and "left 4242" in s for s in said(g)), said(g)[-4:]
    slash("camp nonsense")
    assert "usage" in said(g)[-1]
    for _ in range(ns.Camp.MAX + 10):
        ns.Camp.Record("mail", "manual")
    assert len(log(ns)) == ns.Camp.MAX


def main():
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)


if __name__ == "__main__":
    main()
