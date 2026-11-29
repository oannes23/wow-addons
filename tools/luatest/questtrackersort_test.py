"""Offline harness for QuestTrackerSort (addons/QuestTrackerSort/SPEC.md): boot, sorting, slash commands and the
Orrery menu (repo ADR 0003: every option runs the slash path).

  uv run --no-project --with lupa python tools/luatest/questtrackersort_test.py
"""
import re
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "QuestTrackerSort"

MOCK = r"""
printed, timers, tickers, forbidden = {}, {}, {}, {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
combat = false
function InCombatLockdown() return combat end
-- C_Timer: After queues; NewTicker(seconds, cb) returns an object with Cancel (C_Timer.NewTicker: seconds, callback).
C_Timer = {
  After = function(_, f) timers[#timers + 1] = f end,
  NewTicker = function(sec, f)
    local t = { sec = sec, cb = f, live = true }
    function t:Cancel() self.live = false end
    tickers[#tickers + 1] = t
    return t
  end,
}
function runTimers() local t = timers timers = {} for _, f in ipairs(t) do f() end end
function liveTickers() local n, last = 0 for _, t in ipairs(tickers) do if t.live then n = n + 1 last = t end end return n, last end
-- Quest watch list. AddQuestWatch inserts at index 1 (SPEC D-007 [INGAME]). Quests: id -> { dist^2, level }.
QUESTS = { [1] = { 900000, 30 }, [2] = { 100, 10 }, [3] = { 40000, 20 } }
WATCH = { 1, 2, 3 }
SUPER = 0
C_QuestLog = {
  GetNumQuestWatches = function() return #WATCH end,
  GetQuestIDForQuestWatchIndex = function(i) return WATCH[i] end,
  GetDistanceSqToQuest = function(id) local q = QUESTS[id] if q then return q[1], true end end,
  GetQuestDifficultyLevel = function(id) return QUESTS[id][2] end,
  AddQuestWatch = function(id) for _, v in ipairs(WATCH) do if v == id then return false end end table.insert(WATCH, 1, id) return true end,
  RemoveQuestWatch = function(id) for i, v in ipairs(WATCH) do if v == id then table.remove(WATCH, i) return true end end return false end,
}
C_SuperTrack = { GetSuperTrackedQuestID = function() return SUPER end, SetSuperTrackedQuestID = function(id) SUPER = id end }
-- Frames: real state for what the addon reads back, no-ops for pure layout.
local function region()
  local r = { enabled = true, scripts = {} }
  function r:SetScript(e, f) self.scripts[e] = f end
  function r:SetEnabled(v) self.enabled = v end
  function r:IsEnabled() return self.enabled end
  function r:SetText(t) self.txt = t end
  function r:GetStringWidth() return 20 end
  function r:CreateFontString() return region() end
  function r:CreateTexture() return region() end
  return setmetatable(r, { __index = function() return function() end end })
end
function CreateFrame() return region() end
GameTooltip = region()
GameTooltip.IsOwned = function() return false end
HEADER = region()
QuestObjectiveTracker = { Header = HEADER }
CB = {}
EventUtil = {
  ContinueOnAddOnLoaded = function(name, f) CB[name] = f end,
  ContinueOnPlayerLogin = function(f) CB.login = f end,
}
function boot() CB.QuestTrackerSort() CB.login() CB.Blizzard_ObjectiveTracker() end
SlashCmdList = {}
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
"""


def runtime(sv=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if sv:
        rt.execute(sv)
    ns = rt.table()
    toc = (ROOT / "QuestTrackerSort_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("QuestTrackerSort", ns)
    g = rt.globals()
    g.boot()
    return rt, g, ns


def slash(g, msg):
    g.SlashCmdList.QUESTTRACKERSORT(msg)


def watch(g):
    return [v for _, v in g.WATCH.items()]


def out(g, n):
    return list(g.printed.values())[n:]


def snapshot(g):
    db = g.QuestTrackerSortDB
    n, t = g.liveTickers()
    return (db.mode, db.interval, db.debug, db.insertMode, tuple(watch(g)), n, t.sec if t else None)


def test_boot_and_sort():
    rt, g, ns = runtime()
    db = g.QuestTrackerSortDB
    assert (db.mode, db.interval) == ("distance", 60)
    assert g.liveTickers()[0] == 1 and g.liveTickers()[1].sec == 60
    assert ns.UI.toggle is not None and ns.UI.toggle.label.txt == "Dist"
    g.runTimers()                                                      # login Schedule(2) -> Apply
    assert watch(g) == [2, 3, 1], watch(g)                             # closest first
    slash(g, "level")
    assert watch(g) == [2, 3, 1] and db.mode == "level" and g.liveTickers()[0] == 0   # level order 10, 20, 30; no ticker
    assert ns.UI.toggle.label.txt == "Lvl"


def test_combat_lock_and_usage():
    rt, g, ns = runtime()
    g.combat = True
    n = len(g.printed)
    slash(g, "level")
    assert g.QuestTrackerSortDB.mode == "distance" and "locked during combat" in out(g, n)[0]
    slash(g, "bogus")
    assert out(g, n)[-1].endswith("/qts toggle | distance | level | refresh | interval <sec> | debug | status")


def test_orrery_menu_runs_the_slash_paths():
    rt, g, ns = runtime()
    regs = list(g.REG.values())
    assert len(regs) == 1 and regs[0].e == "Orrery.Register" and regs[0].spec.addon == "QuestTrackerSort"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    assert list(opts) == ["Sort by", "Re-check distance every", "Re-sort now", "Print status"], list(opts)
    assert opts["Sort by"].get() == "distance" and opts["Re-check distance every"].get() == 60
    assert [v[1] for v in opts["Sort by"]["values"].values()] == ["distance", "level"]

    def both(menu, msg):
        """Run the same change through the menu and the slash command from one start state; compare the results."""
        results = []
        for how in (menu, lambda: slash(g2, msg)):
            rt2, g2, _ = runtime()
            ns_opts = {o.label: o for o in list(g2.REG.values())[0].spec.options.values()}
            n = len(g2.printed)
            if how is menu:
                menu(ns_opts)
            else:
                slash(g2, msg)
            results.append((snapshot(g2), out(g2, n)))
        assert results[0] == results[1], (msg, results)
        return results[0]

    snap, lines = both(lambda o: o["Sort by"].set("level"), "level")
    assert snap[0] == "level" and "mode=level" in lines[-1]
    snap, lines = both(lambda o: o["Re-check distance every"].set(300), "interval 300")
    assert snap[1] == 300 and snap[6] == 300 and "interval=300s" in lines[-1]      # ticker restarted
    snap, lines = both(lambda o: o["Print status"].run(), "status")
    assert "mode=distance" in lines[-1]
    snap, lines = both(lambda o: o["Re-sort now"].run(), "refresh")
    assert snap[4] == (2, 3, 1)
    # Combat lock holds through the menu: same refusal line, mode unchanged.
    g.combat = True
    n = len(g.printed)
    opts["Sort by"].set("level")
    assert g.QuestTrackerSortDB.mode == "distance" and "locked during combat" in out(g, n)[0]
    g.combat = False
    n = len(g.printed)
    regs[0].spec.open()                                                # Open = the compartment click = /qts toggle
    assert g.QuestTrackerSortDB.mode == "level" and "mode=level" in out(g, n)[-1]
    g.QuestTrackerSort_OnCompartmentClick()
    assert g.QuestTrackerSortDB.mode == "distance"
    assert opts["Sort by"].get() == "distance"


def test_static_rules():
    allowed = {"QuestTrackerSortDB", "SlashCmdList", "SLASH_QUESTTRACKERSORT1", "SLASH_QUESTTRACKERSORT2",
               "QuestTrackerSort_OnCompartmentClick"}
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    before = set(k for k, _ in rt.globals().items())
    ns = rt.table()
    toc = (ROOT / "QuestTrackerSort_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("QuestTrackerSort", ns)
    rt.globals().boot()
    new = set(k for k, _ in rt.globals().items()) - before
    assert new <= allowed, new - allowed
    assert "## OptionalDeps: Orrery" in (ROOT / "QuestTrackerSort_Forever.toc").read_text()


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
    print("QuestTrackerSort harness: OK")


if __name__ == "__main__":
    main()
