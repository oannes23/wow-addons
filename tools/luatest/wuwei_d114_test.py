"""Used-in block harness for addons/Wuwei (UsedIn.lua, Tooltip.lua; SPEC D-114).

  uv run --no-project --with lupa python tools/luatest/wuwei_d114_test.py
Covers: recipes grouped by profession, professions and recipes ordered from highest skill to lowest, the per-profession
cap with "+N more", spell name / output item name / "item <id>" fallbacks for uncached names, no block without data, the
Augur provider (order 75, depth 1 only) and the fallback path's Shift gate. Fabricated ids only.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402

# recipe = prof,req,out,perInput,vendorRoute,v114,t114,v117,t117,pattern,spell
def rec(prof, req, out, spell=""):
    return f"{prof},{req},{out},1000,,1,a,1,a,,{spell}"


RECIPES = [rec(171, 40, 9101, 5001), rec(165, 150, 9102, 5002), rec(165, 20, 9103, 5003), rec(197, 300, 9104, 5004),
           rec(165, 150, 9099, 5005)] + [rec(185, 10 + i, 9200 + i, 6000 + i) for i in range(11)]
FIXTURE = f"""
return function(ns)
  ns.USES = {{ generated = "x", build = "b", houses = {{ 114, 117 }},
    profs = {{ [171] = "Alchemy", [165] = "Leatherworking", [197] = "Tailoring", [185] = "Cooking" }},
    items = {{ [7001] = "1|,|,|{';'.join(RECIPES)}", [7002] = "1|,|,|", [7003] = "1|,|,|{rec(197, 5, 9300, 5006)}" }} }}
end
"""
EXTRA = """
SPELLNAMES = { [5001] = "Spell Draught", [5002] = "Spell Boots", [5004] = "Spell Robe" }
C_Spell = { GetSpellName = function(id) if id == 5003 then error("boom") end return SPELLNAMES[id] end }
"""


def boot(shift=False):
    rt, ns = p1.boot(extra=EXTRA)
    g = rt.globals()
    rt.execute(f"IsShiftKeyDown = function() return {str(shift).lower()} end")
    rt.execute(FIXTURE)(ns)
    # Item names: only some outputs are cached.
    rt.execute("NAMES[9099] = 'Output Gloves' NAMES[9102] = 'Output Boots' NAMES[9300] = 'Output Sash' for i = 0, 10 do NAMES[9200 + i] = 'Cook ' .. i end")
    ns.db.tooltip = True
    return rt, ns, g


def rows(ns, id):
    r = ns.UsedIn.Rows(id)
    return [(p1.strip_colors(x[1]), x.depth) for x in r.values()] if r else None


def test_grouping_order_and_names():
    rt, ns, g = boot()
    got = rows(ns, 7001)
    texts = [t for t, _ in got]
    assert got[0] == ("Used in", 1) and all(d == 1 for _, d in got)
    profs = [t for t in texts if t in ("Tailoring", "Leatherworking", "Alchemy", "Cooking")]
    assert profs == ["Tailoring", "Leatherworking", "Alchemy", "Cooking"], profs        # by each profession's top skill
    i = texts.index("Leatherworking")
    assert texts[i + 1:i + 4] == ["150  Spell Boots", "150  Output Gloves", "20  item 9103"] or \
        texts[i + 1:i + 4] == ["150  Output Gloves", "150  Spell Boots", "20  item 9103"], texts[i:i + 4]
    assert "300  Spell Robe" in texts and "40  Spell Draught" in texts
    # recipe 5003's spell lookup errors: falls back to the output item, then "item <id>" (9103 uncached)
    assert "20  item 9103" in texts
    assert list(g.loadReq.values()) == [9103], g.loadReq                                   # asked the client to load it


def test_cap_per_profession():
    rt, ns, g = boot()
    texts = [t for t, _ in rows(ns, 7001)]
    c = texts.index("Cooking")
    cook = texts[c + 1:]
    assert len(cook) == ns.UsedIn.CAP + 1 and cook[-1] == "+3 more", cook                # 11 recipes, cap 8
    assert cook[0].startswith("20  ") and cook[7].startswith("13  "), cook                # highest skill first


def test_no_data_and_bad_ids():
    rt, ns, g = boot()
    assert rows(ns, 7002) is None and rows(ns, 99999) is None
    assert ns.UsedIn.Groups("x") is None and ns.UsedIn.Rows(None) is None
    g.issecretvalue = rt.eval("function(v) return v == 7003 end")
    assert ns.UsedIn.AugurRows(rt.eval("{ id = 7003 }")) is None                            # a secret id: nothing
    rt.eval("function(ns) ns.USES = nil end")(ns)
    assert ns.UsedIn.Groups(7001) is None                                                  # no Uses.lua at all


def test_group_cache_is_bounded_and_follows_the_data():
    rt, ns, g = boot()
    first = ns.UsedIn.Groups(7001)
    assert rt.eval("rawequal")(ns.UsedIn.Groups(7001), first)                               # cached: the same table
    for i in range(1, ns.UsedIn.MAX_CACHED + 5):
        ns.UsedIn.Groups(100000 + i)
    assert ns.UsedIn.Groups(7003) is not None


def test_augur_provider_and_fallback():
    # With Augur accepting: a second spec, order 75, key usedin; its rows are depth 1.
    rt, ns = p1.boot(extra=EXTRA + "\nEventRegistry.TriggerEvent = function(self, e, spec) REG[#REG+1] = { e = e, spec = spec } if e == 'Augur.Provide' then spec.accepted = true end end")
    g = rt.globals()
    rt.execute(FIXTURE)(ns)
    ns.db.tooltip = True
    specs = [r.spec for r in g.REG.values() if r.e == "Augur.Provide"]
    used = [s for s in specs if s.key == "usedin"]
    assert len(specs) == 2 and len(used) == 1 and used[0].order == 75 and used[0].kind == "item", specs
    out = used[0].rows(rt.eval("{ id = 7003, depth = 0 }"))
    assert [(p1.strip_colors(r[1]), r.depth) for r in out.values()] == [("Used in", 1), ("Tailoring", 1), ("5  item 9300", 1)]
    ns.db.tooltip = False
    assert used[0].rows(rt.eval("{ id = 7003 }")) is None
    # Without Augur: the post-call draws the block only while Shift is held.
    for shift, expect in ((False, False), (True, True)):
        rt, ns = p1.boot(extra=EXTRA)
        g = rt.globals()
        rt.execute(FIXTURE)(ns)
        rt.execute(f"IsShiftKeyDown = function() return {str(shift).lower()} end")
        ns.db.tooltip = True
        tt = rt.eval("{ lines = {}, AddLine = function(self, t) self.lines[#self.lines+1] = t end, AddDoubleLine = function(self, l, r) self.lines[#self.lines+1] = l end }")
        post = g.postCalls[1][2]
        post(tt, rt.eval("{ id = 7003 }"))
        texts = [p1.strip_colors(t) for t in tt.lines.values()]
        assert ("Used in" in texts) is expect, (shift, texts)


REAGENT_OF = """
return function(ns)
  ns.USES.reagentOf = { [7001] = "165:150:5002:9102,165:20:5003:9103,171:40:5001:9101,197:300:5004:9104,165:60:5009:9109,165:1:5010:9110",
    [7004] = "185:5:6100:9400" }
end
"""


def test_reagent_of_is_preferred_and_unfiltered():
    rt, ns, g = boot()
    rt.execute(REAGENT_OF)(ns)
    texts = [t for t, _ in rows(ns, 7001)]
    i = texts.index("Leatherworking")
    assert texts[i + 1:i + 5] == ["150  Spell Boots", "60  item 9109", "20  item 9103", "1  item 9110"], texts
    assert "Cooking" not in texts and "300  Spell Robe" in texts and "40  Spell Draught" in texts   # not the USES rows
    assert rows(ns, 7004)[-1] == ("5  item 9400", 1)                                  # an item that only reagentOf knows
    assert rows(ns, 7003) is None                                                     # reagentOf present: no row fallback
    assert rows(ns, 7002) is None


def test_old_format_falls_back_to_the_uses_rows():
    rt, ns, g = boot()
    assert ns.USES.reagentOf is None
    assert len(rows(ns, 7001)) > 10, rows(ns, 7001)
    assert rows(ns, 7003)[-1] == ("5  Output Sash", 1), rows(ns, 7003)
    rt.execute(REAGENT_OF)(ns)
    rt.eval("function(ns) ns.USES.reagentOf = 5 end")(ns)                               # junk: still the fallback, no error
    assert rows(ns, 7003)[-1] == ("5  Output Sash", 1)


def test_static_rules():
    text = (p1.ROOT / "UsedIn.lua").read_text()
    assert "Data/Uses" not in text and "supply" not in text.lower()                        # nothing copied from the pipeline
    assert "print(" not in text and "SendChatMessage" not in text


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print(f"wuwei d114: {len(tests)} tests ok")
