"""Polestar integration harness for addons/Wuwei (Polestar.lua, SPEC D-113).

  uv run --no-project --with lupa python tools/luatest/wuwei_d113_test.py
Covers: Polestar absent (nothing changes); present at API version 1 with an item needed (a sell play is not queued, the
Plays panel row says a quest needs it, the tooltip's best-exit row and plan line are replaced, the post box warns, the
mailbox hand-off skips it); buys are untouched; API version 2, an erroring IsItemNeeded and non-boolean answers are
ignored; the queue follows a hand-in at the next rebuild. Synthetic ids only.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_keys_test as wk  # noqa: E402
import wuwei_mailhand_test as wm  # noqa: E402
import wuwei_test as p1  # noqa: E402

ROOT = p1.ROOT

POLESTAR = """
needed, asked = { [4304] = true }, 0
Polestar = { API = { version = VERSION, IsItemNeeded = function(id)
  asked = asked + 1
  if MODE == "error" then error("boom") end
  if MODE == "nonbool" then return 1 end
  return needed[id] == true
end } }
"""


def install(rt, version=1, mode="ok"):
    rt.execute(f'VERSION, MODE = {version}, "{mode}"')
    rt.execute(POLESTAR)


def queue_ids(ns):
    return [int(p.id) for p in ns.Keys.state.queue.values()]


def test_absent_changes_nothing():
    rt, ns, g = wk.boot3(shuttle=False)
    assert queue_ids(ns) == [8153, 4304, 4338, 2589]
    assert ns.Polestar.Available() is False and ns.Polestar.Needed(4304) is False


def test_needed_sell_play_is_not_queued():
    rt, ns, g = wk.boot3(shuttle=False)
    install(rt)
    ns.Keys.Rebuild()
    ids = queue_ids(ns)
    assert 4304 not in ids and ids == [8153, 4338, 2589], ids
    assert ns.Keys.Mode(ns.Plan.Plays(114)[1], 114) in ("sell", "buy")
    # a hand-in: the next rebuild offers it again
    rt.execute("needed[4304] = nil")
    ns.Keys.Rebuild()
    assert queue_ids(ns) == [8153, 4304, 4338, 2589]
    # a needed item the plan wants to BUY is still queued (only exits are blocked)
    rt.execute("needed[2589] = true")
    ns.Keys.Rebuild()
    assert 2589 in queue_ids(ns)


def test_panel_row_and_tooltip_and_post_say_a_quest_needs_it():
    rt, ns, g = wk.boot3(shuttle=False)
    install(rt)
    rows = ns.Panel.PlayRows(114, 20)
    row = [r for r in rows.values() if int(r.id) == 4304]
    assert row and "needed by a quest (Polestar)" in row[0].rule and row[0].signal == "INFO" and row[0].gainText == "", row
    others = [r for r in rows.values() if int(r.id) != 4304]
    assert others and all("Polestar" not in r.rule for r in others)
    line = ns.Tooltip.Line(4304)
    assert line and "needed by a quest (Polestar)" in p1.strip_colors(line)
    assert ns.Polestar.Line(4304, None) is None                                # no plan line: nothing invented
    row = ns.Polestar.Row()
    assert "needed by a quest" in p1.strip_colors(row[2]) and p1.strip_colors(row[1]) == "Quest"
    c = ns.Post.Compute(rt.table_from({"itemID": 4304, "qty": 1, "house": 114, "duration": 2}))
    assert any("a quest still needs this item (Polestar)" in w.text for w in c.warnings.values()), c.warnings
    c = ns.Post.Compute(rt.table_from({"itemID": 4338, "qty": 1, "house": 114, "duration": 2}))
    assert not any("Polestar" in w.text for w in c.warnings.values())


def test_ignored_when_not_trustworthy():
    for version, mode in ((2, "ok"), (1, "error"), (1, "nonbool")):
        rt, ns, g = wk.boot3(shuttle=False)
        install(rt, version, mode)
        ns.Keys.Rebuild()
        assert queue_ids(ns) == [8153, 4304, 4338, 2589], (version, mode)
        line = ns.Tooltip.Line(4304)
        assert not line or "Polestar" not in line
    rt, ns, g = wk.boot3(shuttle=False)
    rt.execute("Polestar = { API = 5 }")
    assert ns.Polestar.Needed(4304) is False
    rt.execute("Polestar = { API = { version = 1, IsItemNeeded = 5 } }")
    assert ns.Polestar.Needed(4304) is False
    assert ns.Polestar.Needed("4304") is False


def test_mailbox_handoff_skips_needed_items():
    rt, ns, g = wm.boot()
    wm.setup(rt, ns, g)
    assert [it.id for it in ns.MailHand.Scan().values()] == [7976, 16051, 999]
    rt.execute('VERSION, MODE = 1, "ok"')
    rt.execute("needed = { [16051] = true }\nPolestar = { API = { version = 1, IsItemNeeded = function(id) return needed[id] == true end } }")
    assert [it.id for it in ns.MailHand.Scan().values()] == [7976, 999]


def test_static_polestar_is_only_called_through_the_adapter():
    for f in ROOT.glob("*.lua"):
        if f.name == "Polestar.lua":
            continue
        assert not re.search(r"\bPolestar\.API\b|rawget\(_G, ?\"Polestar\"\)", f.read_text()), f.name


def main():
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-113 harness: OK")


if __name__ == "__main__":
    main()
