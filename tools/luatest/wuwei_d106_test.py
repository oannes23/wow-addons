"""D-106 harness for addons/Wuwei (Wanted sets: the pipeline's set catalog, Auto/On/Off per set).

  uv run --no-project --with lupa python tools/luatest/wuwei_d106_test.py
Reuses the D-103 harness (steals mocks, mock server time 2026-11-09T07:42:00Z). Covers: each kind under Auto, a holiday
inside and outside its window, On/Off overrides, untagged and unknown tags in `other`, carry lines unaffected, malformed
sets, a data file with no `sets` (every line active, as 0.24), `/wuwei sets` output and commands, the Orrery options
(valid under Orrery's own ValidOption) and the Steals status suffix in Wanted mode. Ids and labels are placeholders.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_d103_test as d103  # noqa: E402
import wuwei_steals_test as st  # noqa: E402

ROOT = st.ROOT
ORRERY = ROOT.parent / "Orrery" / "Registry.lua"
strip, out = st.strip, st.out
SERVER, GEN, GEN_AT = d103.SERVER, d103.GEN, d103.GEN_AT
DAY = 86400

ITEMS = """
  { id = 2772, tag = "faire", set = 5000 },
  { id = 8485, tag = "winter", set = 100 },
  { id = 13335, tag = "Smuggle", set = 100 },
  { id = 4304, tag = "luxury", set = 100 },
  { id = 4338, set = 100 },
  { id = 2589, tag = "mystery", set = 100 },
  { id = 3357, tag = "nolabel", set = 100 },
  { id = 8153, tag = "nokind", set = 100 },
  { id = 1001, tag = "ghost", set = 100 },
"""

SETS = """sets = {
  { id = "faire", label = "Faire", kind = "holiday", from = %d, to = %d, event = "Faire event", note = "inputs" },
  { id = "Winter", label = "Winter", kind = "holiday", from = %d, to = %d },
  { id = "smuggle", label = "Smuggling", kind = "always" },
  { id = "luxury", label = "Luxury", kind = "manual", default = false },
  { id = "nokind", label = "No kind" },                        -- kind missing: always
  { id = "ghost", label = "Ghost", kind = "holiday", from = "soon", to = {} },  -- bad numbers: no window, so off
  { id = "bad id!", label = "x" },                             -- BAD: id pattern
  { id = "abcdefghijklmnopqrstuvwxyz", label = "x" },          -- BAD: id over 24
  { id = "nolabel" },                                          -- BAD: no label
  { id = 5, label = "x" },                                     -- BAD: id not a string
  { id = "other", label = "x" },                               -- BAD: reserved
  { id = "faire", label = "Duplicate" },                       -- duplicate: the first wins
  "junk",                                                      -- BAD
},""" % (SERVER - 3600, SERVER + 5 * DAY, SERVER + 10 * DAY, SERVER + 20 * DAY)

CARRY = """ns.CARRY = { generated = "%s", generatedAt = %d, items = {
  { id = 13518, buyMax = 300000, qty = 2, ask = 900000 },
  { id = 4304, buyMax = 9000, qty = 3, ask = 20000 } } }""" % (GEN, GEN_AT)


def wanted(sets=True):
    return 'ns.WANTED = { generated = "%s", generatedAt = %d, %s items = { %s } }\n' % (
        GEN, GEN_AT, SETS if sets else "", ITEMS)


def boot(sets=True, carry=True, mode=None):
    rt, ns, g = d103.boot(wanted=wanted(sets) + (CARRY if carry else ""), mode=mode)
    rt.execute("date = os.date")
    return rt, ns, g


def wset(ns, house=114):
    return {int(k): v for k, v in ns.Wanted.Set(house).items()}


def sets_by_id(ns):
    return {s.id: s for s in ns.Wanted.Sets().values()}


def test_auto_by_kind_and_membership():
    rt, ns, g = boot()
    s = wset(ns)
    # faire: holiday in its window; winter: holiday before its window; smuggle (tag case differs) and nokind: always;
    # luxury: manual, so off; ghost: holiday with no readable window, off; 4338 untagged, 2589 unknown tag and 3357
    # (its set malformed) fall to `other`, always active.
    assert sorted(s) == [2589, 2772, 3357, 4304, 4338, 8153, 13335, 13518], sorted(s)
    assert s[4304].src == "carry" and s[4304].buyMax == 9000                 # luxury off: the CARRY line still stands
    assert s[13518].src == "carry"                                          # carry lines are never filtered
    by = sets_by_id(ns)
    assert [x.id for x in ns.Wanted.Sets().values()] == ["faire", "winter", "smuggle", "luxury", "nokind", "ghost", "other"]
    assert by["faire"].active and by["faire"].state == "auto" and by["faire"].why == "until 11-14", by["faire"].why
    assert not by["winter"].active and by["winter"].why == "from 11-19", by["winter"].why
    assert by["smuggle"].active and by["smuggle"].why == "on" and by["nokind"].kind == "always"
    assert not by["luxury"].active and by["luxury"].why == "off" and by["luxury"].default is False
    assert not by["ghost"].active and by["ghost"]["from"] is None and by["ghost"]["to"] is None
    assert by["ghost"].why == "off, no window" and by["faire"].label == "Faire" and by["faire"].event == "Faire event"
    o = by["other"]
    assert o.active and o.implicit and o.n == 3, o.n                        # 4338, 2589, 3357
    assert by["faire"].n == 1 and by["luxury"].n == 1
    line = [x for x in ns.Wanted.Lines().values() if x.id == 8485][0]
    assert ns.Wanted.Resolve(line, 114)[1] == "set off"
    assert strip(ns.Tooltip.Line(8485)) == "Wuwei: WANTED (set off) · winter"


def test_holiday_window_moves():
    rt, ns, g = boot()
    g.server = SERVER + 6 * DAY                                             # faire over, winter not yet
    s = wset(ns)
    assert 2772 not in s and 8485 not in s
    assert sets_by_id(ns)["faire"].why == "ended 11-14"
    g.server = SERVER + 12 * DAY                                            # inside winter's window
    assert 8485 in wset(ns) and sets_by_id(ns)["winter"].why == "until 11-29"
    g.server = SERVER + 10 * DAY                                            # the window's ends are inclusive
    assert 8485 in wset(ns)
    g.server = SERVER + 20 * DAY
    assert 8485 in wset(ns)
    g.server = SERVER + 20 * DAY + 1
    assert 8485 not in wset(ns)


def test_on_off_overrides():
    rt, ns, g = boot()
    W = ns.Wanted
    assert W.SetState("luxury", "on") is True and g.WuweiDB.wantedSets.luxury == "on"
    s = wset(ns)
    assert s[4304].src == "wanted" and s[4304].buyMax == 100               # the wanted line wins the item again
    assert W.SetState("WINTER", "on") is True                               # a holiday outside its window, forced on
    assert 8485 in wset(ns) and sets_by_id(ns)["winter"].why == "on (your choice)"
    assert sets_by_id(ns)["winter"].autoWhy == "from 11-19"                 # what Auto would do stays visible
    W.SetState("faire", "off"); W.SetState("smuggle", "off")
    s = wset(ns)
    assert 2772 not in s and 13335 not in s and 13518 in s
    W.SetState("faire", "auto")
    assert 2772 in wset(ns)
    assert W.SetState("other", "off") == (False, "other is always on")
    assert W.SetState("nolabel", "on") == (False, "unknown set")            # a malformed set can't be set
    assert W.SetState("faire", "maybe") == (False, "bad state")
    g.WuweiDB.wantedSets.faire = "garbage"                                  # a bad saved value reads as auto
    assert sets_by_id(ns)["faire"].state == "auto"
    # only WuweiDB.wantedSets was written
    assert sorted(g.WuweiDB.wantedSets.keys()) == ["faire", "luxury", "smuggle", "winter"]


def test_no_sets_field_is_0_24_behaviour():
    rt, ns, g = boot(sets=False)
    s = wset(ns)
    assert sorted(s) == [1001, 2589, 2772, 3357, 4304, 4338, 8153, 8485, 13335, 13518], sorted(s)
    assert s[4304].src == "wanted"
    assert [x.id for x in ns.Wanted.Sets().values()] == ["other"] and ns.Wanted.HasSets() is False
    assert ns.Wanted.SetState("faire", "off") == (False, "unknown set")
    for blob in ("5", '"x"', "{ 1, 2 }", "{ { id = 3 } }"):                  # malformed catalogs: same as none
        rt.execute("local ns = ... ns.WANTED.sets = %s" % blob, ns)
        assert len(wset(ns)) == 10, blob


def test_slash_sets_lines_and_commands():
    rt, ns, g = boot()
    slash = g.SlashCmdList["WUWEI"]
    before = len(g.printed)
    slash("sets")
    o = out(g, before)
    assert "wanted sets: 6 · /wuwei sets <id> auto|on|off" in o, o
    assert "faire: active · auto (until 11-14) · 1 items · Faire" in o, o
    assert "winter: inactive · auto (from 11-19) · 1 items · Winter" in o, o
    assert "luxury: inactive · auto (off) · 1 items · Luxury" in o, o
    assert "other: active · auto (always on) · 3 items" in o, o
    before = len(g.printed)
    slash("sets Luxury on")
    assert g.WuweiDB.wantedSets.luxury == "on"
    assert "wanted sets: luxury: active · on (your choice) · 1 items · Luxury" in out(g, before), out(g, before)
    before = len(g.printed)
    slash("sets nope on"); slash("sets other off"); slash("sets faire maybe")
    o = out(g, before)
    assert "wanted sets: unknown set (nope)" in o and "wanted sets: other is always on" in o
    assert "usage: /wuwei sets [<id> auto|on|off]" in o
    assert "sets [<id> auto|on|off]" in (lambda b: (slash("help"), out(g, b))[1])(len(g.printed))
    # /wuwei wanted marks a line of an inactive set
    before = len(g.printed)
    slash("wanted")
    assert "set off" in out(g, before)
    # no catalog: one line says so
    rt2, ns2, g2 = boot(sets=False)
    b = len(g2.printed)
    g2.SlashCmdList["WUWEI"]("sets")
    assert "wanted sets: none in the data (every line is active)" in out(g2, b)


def load_orrery_validator(rt):
    rt.execute("EventRegistry.RegisterCallback = EventRegistry.RegisterCallback or function() end")
    ons = rt.eval("{ L = setmetatable({}, { __index = function(_, k) return k end }), Say = function() end }")
    rt.execute("return function(src, ons) return assert(loadstring(src, 'Registry.lua'))('Orrery', ons) end")(
        ORRERY.read_text(), ons)
    return ons.Registry


def test_orrery_options_built_and_valid():
    rt, ns, g = boot()
    R = load_orrery_validator(rt)
    ns.RegisterOrrery()
    spec = g.REG[len(g.REG)].spec
    opts = list(spec.options.values())
    assert all(R.ValidOption(o) for o in opts), [o.label for o in opts if not R.ValidOption(o)]
    assert R.Register(spec) == len(opts)
    labels = [o.label for o in opts]
    h = labels.index("Wanted sets")
    assert opts[h].type == "header" and labels.index("Steals") < h < labels.index("Vendors")
    sets = opts[h + 1:h + 7]
    assert [o.label for o in sets] == ["Faire (1 items)", "Winter (1 items)", "Smuggling (1 items)", "Luxury (1 items)",
                                       "No kind (1 items)", "Ghost (1 items)"], [o.label for o in sets]
    assert all(o.type == "choice" for o in sets) and opts[h + 7].label == "Vendors"
    vals = lambda o: [(v[1], v[2]) for v in o["values"].values()]  # noqa: E731
    assert vals(sets[0]) == [("auto", "Auto (until 11-14)"), ("on", "On"), ("off", "Off")], vals(sets[0])
    assert vals(sets[1])[0] == ("auto", "Auto (from 11-19)") and vals(sets[2])[0] == ("auto", "Auto (on)")
    assert vals(sets[3])[0] == ("auto", "Auto (off)")
    assert "holiday" in sets[0].tip and "inputs" in sets[0].tip
    # get/set go through Do: chat line, saved choice
    assert sets[3].get() == "auto"
    before = len(g.printed)
    sets[3].set("on")
    assert g.WuweiDB.wantedSets.luxury == "on" and sets[3].get() == "on" and "luxury: active" in out(g, before)
    # the Auto label follows time when the menu reads it again (get first, then the values)
    g.server = SERVER + 6 * DAY
    sets[0].get()
    assert vals(sets[0])[0] == ("auto", "Auto (ended 11-14)"), vals(sets[0])
    # no catalog: no header, no set options
    rt2, ns2, g2 = boot(sets=False)
    ns2.RegisterOrrery()
    assert "Wanted sets" not in [o.label for o in g2.REG[len(g2.REG)].spec.options.values()]


def test_steals_status_suffix_in_wanted_mode():
    rt, ns, g = boot(mode="wanted")
    S = ns.Steals
    t = strip(S.StatusText())
    assert t.startswith("Wanted: ") and t.endswith(" · sets: faire, smuggle, nokind"), t
    ns.Panel.SetMode("steals")
    assert strip(ns.Panel.frame.steals.text).endswith("sets: faire, smuggle, nokind"), ns.Panel.frame.steals.text
    g.SlashCmdList["WUWEI"]("sets luxury on")                                  # the slash resets the cached set
    assert strip(S.StatusText()).endswith("sets: faire, smuggle, luxury, nokind"), S.StatusText()
    for i in ("faire", "smuggle", "luxury", "nokind"):
        ns.Wanted.SetState(i, "off")
    S.ResetWanted()
    assert strip(S.StatusText()).endswith("sets: none")                         # other and carry lines still scanned
    # All mode: no suffix; no catalog: no suffix
    g.WuweiDB.stealsMode = None
    assert "sets:" not in strip(S.StatusText())
    rt2, ns2, g2 = boot(sets=False, mode="wanted")
    assert "sets:" not in strip(ns2.Steals.StatusText()) and strip(ns2.Steals.StatusText()).startswith("Wanted: ")


def test_seller_sweep_list_leaves_out_inactive_sets():
    rt, ns, g = boot()
    ids, src = ns.Sellers.List()
    ids = [int(x) for x in ids.values()]
    assert src == "carry and wanted lists"
    assert 8485 not in ids and 1001 not in ids and 2772 in ids and 4304 in ids  # 4304: a carry line keeps it
    ns.Wanted.SetState("winter", "on")
    assert 8485 in [int(x) for x in ns.Sellers.List()[0].values()]


def test_only_wanted_saved_state_written():
    src = (ROOT / "Wanted.lua").read_text()
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    writes = sorted(set(__import__("re").findall(r"db\.(\w+)\s*=[^=]", code)))
    assert writes == ["wantedEdits", "wantedSets"], writes


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-106 harness: OK")


if __name__ == "__main__":
    main()
