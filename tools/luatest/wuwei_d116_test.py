"""Wuwei SPEC D-116 (placement part): the Suggested frame keeps clear of the post box and the keys banner.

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


def test_suggested_avoids_the_post_box_and_banner():
    rt, ns, g = pl.boot()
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
    f = g.WuweiSuggestFrame
    rt.execute(RECTS)
    ns.Suggest.Refresh()
    assert f.points[1][2].name == "WuweiPanelFrame"
    show_post_box(rt, g)
    assert f.points[1][2].name == "WuweiPostFrame", f.points[1][2].name


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Wuwei D-116 harness: OK")


if __name__ == "__main__":
    main()
