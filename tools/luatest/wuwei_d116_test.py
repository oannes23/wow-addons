"""Wuwei SPEC D-116: the Suggested frame keeps clear of the post box and the keys banner (placement), and says what
it is: title, before -> after, the why, Apply/Dismiss, the side filter (presentation).

  uv run --no-project --with lupa python tools/luatest/wuwei_d116_test.py
Reuses the loop harness (an open proposal, so the Suggested frame shows at the AH). Rectangles: the panel, the post
box (under it) and the banner (above it) get fixed screen rects; the Suggested frame's rect follows its anchor.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_loop_test as pl  # noqa: E402

RECTS = r"""
local function fixed(f, l, b, w, h)
  f.GetRect = function() return l, b, w, h end
  f.GetEffectiveScale = function() return 1 end
end
UIParent.GetRect = function() return 0, 0, 1920, 1080 end
UIParent.GetEffectiveScale = function() return 1 end
ContainerFrameSettingsManager = {}
ContainerFrameContainer = { ContainerFrames = {} }
fixed(WuweiPanelFrame, 1000, 500, 300, 400)          -- panel: x 1000..1300, y 500..900
fixed(WuweiKeysFrame, 1000, 904, 520, 54)            -- banner above it
POSTRECT = { 1000, 230, 380, 266 }                   -- a tall post box under it: y 230..496
local s = WuweiSuggestFrame
s.SetSize = function(self, w, h) self.w, self.h = w, h end
s.GetEffectiveScale = function() return 1 end
s.GetRect = function(self)
  local p = self.points[#self.points]
  local rl, rb, rw, rh = p[2]:GetRect()
  local w, h = self.w or 600, self.h or 48
  local x, y = p[4] or 0, p[5] or 0
  if p[1] == "TOPLEFT" and p[3] == "BOTTOMLEFT" then return rl + x, rb + y - h, w, h end
  if p[1] == "BOTTOMLEFT" and p[3] == "TOPLEFT" then return rl + x, rb + rh + y, w, h end
  if p[1] == "TOPRIGHT" and p[3] == "TOPLEFT" then return rl + x - w, rb + rh + y - h, w, h end
  if p[1] == "TOPLEFT" and p[3] == "TOPRIGHT" then return rl + rw + x, rb + rh + y - h, w, h end
  return 0, 0, w, h
end
function overlaps(a, b)
  local al, ab, aw, ah = a:GetRect()
  local bl, bb, bw, bh = b:GetRect()
  return al < bl + bw and bl < al + aw and ab < bb + bh and bb < ab + ah
end
"""


def show_post_box(rt, g):
    cf = g.AuctionHouseFrame.CommoditiesSellFrame
    cf.shown = True; cf.item = g.mkLoc(4338); cf.qty = 1; cf.price = 500
    cf.UpdatePostState(cf)
    rt.execute("WuweiPostFrame.GetRect = function() return unpack(POSTRECT) end "
               "WuweiPostFrame.GetEffectiveScale = function() return 1 end")
    return cf


PROP_4338 = r"""local ns = ...
table.insert(ns.PLAN.proposals.items, 1, { id = "p-4338-ask", item = 4338, action = "ask", ask = 900, why = "t" })"""


def test_suggested_avoids_the_post_box_and_banner():
    rt, ns, g = pl.boot()
    rt.execute(PROP_4338, ns)                       # a proposal for the item loaded below keeps the frame up (side filter)
    f = g.WuweiSuggestFrame
    assert f.shown and g.WuweiKeysFrame.shown
    rt.execute(RECTS)
    ns.Suggest.Refresh()
    assert not g.overlaps(f, g.WuweiKeysFrame) and not g.overlaps(f, g.WuweiPanelFrame)
    cf = show_post_box(rt, g)
    assert g.WuweiPostFrame.shown
    ns.Suggest.Refresh()
    assert f.place >= 1, f.place
    assert not g.overlaps(f, g.WuweiPostFrame), list(f.points[1].values())
    assert not g.overlaps(f, g.WuweiKeysFrame) and not g.overlaps(f, g.WuweiPanelFrame)
    assert f.points[1][2].name == "WuweiPostFrame", f.points[1][2].name   # first choice: under the post box
    # the post box goes away (item posted): the Suggested frame is re-placed by Post.Hide, back under the panel
    cf.item = None; cf.UpdatePostState(cf)
    assert not g.WuweiPostFrame.shown
    assert f.points[1][2].name == "WuweiPanelFrame" and f.points[1][3] == "BOTTOMLEFT", f.points[1][2].name


def test_post_box_appearing_moves_the_suggested_frame():
    """Post.Update tells Suggest when the box shows, without a Suggest event."""
    rt, ns, g = pl.boot()
    rt.execute(PROP_4338, ns)
    f = g.WuweiSuggestFrame
    rt.execute(RECTS)
    ns.Suggest.Refresh()
    assert f.points[1][2].name == "WuweiPanelFrame"
    show_post_box(rt, g)
    assert f.points[1][2].name == "WuweiPostFrame", f.points[1][2].name


def test_side_filter_loaded_item_and_post_box_note():
    rt, ns, g = pl.boot()
    f = g.WuweiSuggestFrame
    shown = lambda: [pl.strip(r.text.text).split(":")[0] for r in f.rows.values() if r.shown]
    g.WuweiDB.house = 117                                  # Blackwater, the sell side: ask changes and drops only
    ns.Suggest.Refresh()
    assert shown() == ["ASK item 16051", "DROP from carry"], shown()
    # the post box loads a carry item with an open ask proposal: only that one, and the box says so
    cf = g.AuctionHouseFrame.CommoditiesSellFrame
    cf.shown = True; cf.item = g.mkLoc(16051); cf.qty = 1; cf.price = 0
    cf.UpdatePostState(cf)
    assert shown() == ["ASK item 16051"], shown()
    box = pl.strip(g.WuweiPostFrame.text.text)
    assert "pipeline proposes ask 8g (now 8g 70s): Apply or Dismiss in the Suggested box" in box, box
    # an item with no proposal: the frame goes (nothing to show); posting it brings the side's list back
    cf.item = g.mkLoc(4338); cf.UpdatePostState(cf)
    assert not f.shown
    cf.item = None; cf.UpdatePostState(cf)
    assert f.shown and shown() == ["ASK item 16051", "DROP from carry"], shown()
    # applied: no open ask proposal is left for the box to name
    ok = ns.Proposals.Accept(ns.Proposals.For(16051, "ask"))
    assert ok and ns.Proposals.For(16051, "ask") is None


def test_stale_proposals_are_hidden_and_slash_apply_dismiss():
    rt, ns, g = pl.boot()
    g.SlashCmdList["WUWEI"]("suggest dismiss 1")
    assert g.WuweiDB.proposalDecisions["p-5555-add-20261109"].d == "reject"
    g.SlashCmdList["WUWEI"]("suggest apply 1")                                           # now the qty line
    assert ns.Carry.Item(7976).qty == 5 and "applied: QTY item 7976" in pl.say(g)
    f, rows = pl.rows(g)
    assert rows[0].accept.scripts.OnEnter and rows[0].reject.scripts.OnLeave                 # tooltips on both buttons
    # past the carry list's own limit (36 h) the proposals are hidden: their books are gone
    g.server = g.server + 40 * 3600
    assert ns.Proposals.Stale() and len(list(ns.Proposals.Open().values())) == 0
    ns.Suggest.Refresh()
    assert f.sync.shown and pl.strip(f.title.text) == "Wuwei" and not any(r.shown for r in f.rows.values())  # the sync stays


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-116 harness: OK")


if __name__ == "__main__":
    main()
