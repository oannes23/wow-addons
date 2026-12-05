"""Offline harness for Drift (addons/Drift/SPEC.md): saved positions re-applied after Blizzard's layout, drag strips,
bags, combat queueing, the Orrery rows.

  uv run --no-project --with lupa python tools/luatest/drift_test.py
"""
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Drift"

MOCK = r"""
printed = {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
combat = false
function InCombatLockdown() return combat end
blizzardTouched = {} -- forbidden calls on Blizzard windows (D-002)
local function region(opts)
  local r = { shown = true, left = 0, top = 0, right = 0, bottom = 0, scale = 1, hooks = {}, protected = false }
  for k, v in pairs(opts or {}) do r[k] = v end
  function r:SetPoint(p, rel, rp, x, y)
    if self.protected and combat then error("ADDON_ACTION_BLOCKED SetPoint") end
    self.point = { p, rp, x, y }
    if p == "TOPLEFT" and rp == "BOTTOMLEFT" then self.left, self.top = x, y end
    if p == "BOTTOMRIGHT" and rp == "BOTTOMLEFT" then self.right, self.bottom = x, y end
  end
  function r:ClearAllPoints() if self.protected and combat then error("ADDON_ACTION_BLOCKED ClearAllPoints") end self.point = nil end
  function r:GetLeft() return self.left end function r:GetTop() return self.top end
  function r:GetRight() return self.right end function r:GetBottom() return self.bottom end
  function r:GetEffectiveScale() return self.scale end
  function r:IsShown() return self.shown end
  function r:IsProtected() return self.protected end
  function r:Show() self.shown = true for _, f in ipairs(self.hooks.OnShow or {}) do f(self) end end
  function r:Hide() self.shown = false for _, f in ipairs(self.hooks.OnHide or {}) do f(self) end end
  function r:HookScript(e, f) self.hooks[e] = self.hooks[e] or {} table.insert(self.hooks[e], f) end
  function r:SetScript(e, f) if self.blizzard then blizzardTouched[#blizzardTouched + 1] = "SetScript" end self.scripts = self.scripts or {} self.scripts[e] = f end
  function r:SetMovable() blizzardTouched[#blizzardTouched + 1] = "SetMovable" end
  function r:RegisterForDrag() if self.blizzard then blizzardTouched[#blizzardTouched + 1] = "RegisterForDrag" end end
  for _, m in ipairs({ "SetHeight", "SetFrameStrata", "RegisterForClicks", "SetAllPoints", "SetColorTexture", "SetText" }) do r[m] = function() end end
  function r:CreateTexture() return region() end function r:CreateFontString() return region() end
  function r:RegisterEvent(e) EVENTS[e] = self end
  return r
end
EVENTS = {}
named = {}
function CreateFrame(kind, name) if name then named[#named + 1] = name end return region({ shown = false }) end
function fire(e, ...) local f = EVENTS[e] if f then f.scripts.OnEvent(f, e, ...) end end
UIParent = region()
-- Blizzard windows: default place = left 20, top 700.
local function win(opts) local w = region(opts) w.blizzard = true w.shown = false return w end
CharacterFrame, MerchantFrame, CinematicFrame = win(), win({ scale = 0.8 }), win()
SpellBookFrame = win({ protected = true })
UIPanelWindows = { CharacterFrame = { area = "left" }, MerchantFrame = { area = "left" }, CinematicFrame = { area = "full" },
  SpellBookFrame = { area = "left" }, GhostFrame = { area = "left" } } -- GhostFrame: registered, never created
-- Blizzard's order (SetUIPanel): Show first, then securecall the global UpdateUIPanelPositions, which lays out every
-- open panel at its default slot.
function UpdateUIPanelPositions() for name in pairs(UIPanelWindows) do local f = _G[name]
  if f and f.shown and not (f.protected and combat) then f:ClearAllPoints() f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", 20, 700) end end end
function ShowUIPanel(f) f:Show() UpdateUIPanelPositions(f) end
function HideUIPanel(f) f:Hide() UpdateUIPanelPositions() end
function hooksecurefunc(name, post)
  local orig = _G[name]
  _G[name] = function(...) local a, b, c = orig(...) post(...) return a, b, c end
end
-- Bags: the first shown bag is anchored BOTTOMRIGHT at (1900, 100) by Blizzard.
Bag1 = win() Bag1.shown = true
BAGS = { Bag1 }
-- P-029: GetBagsShown fills a lazy cache; addon code must never call it (it would create the cache tainted).
GETBAGS_CALLS = 0
ContainerFrameSettingsManager = { GetBagsShown = function(self) GETBAGS_CALLS = GETBAGS_CALLS + 1
  self.bagsShown = BAGS return BAGS end }
ContainerFrameContainer = { ContainerFrames = BAGS }
function UpdateContainerFrameAnchors() Bag1:ClearAllPoints() Bag1:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMLEFT", 1900, 100) end
CURSOR = { 0, 0 }
function GetCursorPosition() return CURSOR[1], CURSOR[2] end
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
local loaded
EventUtil = { ContinueOnAddOnLoaded = function(_, f) loaded = f end }
function boot() loaded() end
SlashCmdList = {}
"""


def runtime(sv=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(MOCK)
    if sv:
        rt.execute(sv)
    before = set(rt.eval("(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()").values())
    ns = rt.table()
    toc = (ROOT / "Drift_Forever.toc").read_text().replace("\\", "/")
    for f in [l.strip() for l in toc.splitlines() if l.strip() and not l.startswith("#")]:
        rt.execute("return loadstring(...)", (ROOT / f).read_text(), "@" + f)("Drift", ns)
    g = rt.globals()
    g.boot()
    after = set(rt.eval("(function() local t = {} for k in pairs(_G) do t[#t + 1] = k end return t end)()").values())
    return rt, g, ns, after - before


def out(g, since=0):
    return "\n".join(list(g.printed.values())[since:])


def slash(g, msg):
    g.SlashCmdList.DRIFT(msg)


def drag(g, strip, start, end):
    g.CURSOR[1], g.CURSOR[2] = start
    strip.scripts.OnDragStart(strip)
    g.CURSOR[1], g.CURSOR[2] = end
    if strip.scripts.OnUpdate:
        strip.scripts.OnUpdate(strip)
    strip.scripts.OnDragStop(strip)


def test_scan_adopts_panels_minus_exclusions_and_late_ones():
    rt, g, ns, _ = runtime()
    t = set(dict(ns.Frames.targets.items()))
    assert t == {"CharacterFrame", "MerchantFrame", "SpellBookFrame"}, t           # D-004 + missing frame skipped
    g.AuctionHouseFrame = rt.eval("nil")
    rt.execute("AuctionHouseFrame = CharacterFrame and setmetatable({}, { __index = CharacterFrame })")
    rt.execute('AuctionHouseFrame.hooks = {} UIPanelWindows.AuctionHouseFrame = { area = "doublewide" }')
    g.fire("ADDON_LOADED", "Blizzard_AuctionHouseUI")                              # load-on-demand panel joins
    assert ns.Frames.targets.AuctionHouseFrame


def test_drag_saves_screen_pixels_and_survives_blizzard_layout():
    rt, g, ns, _ = runtime()
    slash(g, "unlock")
    g.ShowUIPanel(g.CharacterFrame)
    s = ns.Frames.strips.CharacterFrame
    assert s is not None and s.shown                                               # strip on the open window
    assert ns.Frames.strips.MerchantFrame is None                                  # none for closed windows
    drag(g, s, (500, 500), (560, 430))
    assert list(g.DriftDB.pos.CharacterFrame.values()) == [80, 630]                # 20+60, 700-70
    g.HideUIPanel(g.CharacterFrame)
    g.ShowUIPanel(g.CharacterFrame)                                                # Blizzard puts it back at 20,700 ...
    assert (g.CharacterFrame.left, g.CharacterFrame.top) == (80, 630)              # ... the post-hook wins (D-001)
    g.ShowUIPanel(g.MerchantFrame)                                                 # a second panel re-lays out both
    assert (g.CharacterFrame.left, g.CharacterFrame.top) == (80, 630)
    g.HideUIPanel(g.MerchantFrame)
    g.ShowUIPanel(g.MerchantFrame)                                                 # scale 0.8: pixels / scale
    drag(g, ns.Frames.strips.MerchantFrame, (0, 0), (8, 8))
    p = list(g.DriftDB.pos.MerchantFrame.values())
    assert abs(p[0] - (20 * 0.8 + 8)) < 1e-9 and abs(p[1] - (700 * 0.8 + 8)) < 1e-9, p
    g.ShowUIPanel(g.MerchantFrame)
    assert abs(g.MerchantFrame.left - p[0] / 0.8) < 1e-9
    assert len(g.blizzardTouched) == 0, list(g.blizzardTouched.values())            # D-002


def test_lock_hides_strips_but_positions_still_apply():
    rt, g, ns, _ = runtime(sv="DriftDB = { locked = false, pos = { CharacterFrame = { 300, 400 } } }")
    g.ShowUIPanel(g.CharacterFrame)
    assert ns.Frames.strips.CharacterFrame.shown
    slash(g, "lock")
    assert not ns.Frames.strips.CharacterFrame.shown
    g.ShowUIPanel(g.CharacterFrame)
    assert (g.CharacterFrame.left, g.CharacterFrame.top) == (300, 400)
    g.HideUIPanel(g.CharacterFrame)
    slash(g, "unlock")
    assert not ns.Frames.strips.CharacterFrame.shown                               # closed window: no strip


def test_protected_in_combat_is_queued_and_drag_refused():
    rt, g, ns, _ = runtime(sv="DriftDB = { locked = false, pos = { SpellBookFrame = { 111, 222 } } }")
    g.combat = True
    g.SpellBookFrame.Show(g.SpellBookFrame)                                        # OnShow hook: must not SetPoint
    assert ns.Frames.pending.SpellBookFrame
    before = len(g.printed)
    s = ns.Frames.strips.SpellBookFrame
    g.CURSOR[1], g.CURSOR[2] = 0, 0
    s.scripts.OnDragStart(s)
    assert "can't be moved in combat" in out(g, before) and not s.scripts.OnUpdate
    g.combat = False
    g.fire("PLAYER_REGEN_ENABLED")
    assert (g.SpellBookFrame.left, g.SpellBookFrame.top) == (111, 222) and not ns.Frames.pending.SpellBookFrame


def test_bags_move_as_a_column():
    rt, g, ns, _ = runtime()
    slash(g, "unlock")
    g.UpdateContainerFrameAnchors()
    s = ns.Frames.strips.bags
    assert s.shown
    drag(g, s, (10, 10), (-90, 60))
    assert list(g.DriftDB.bags.values()) == [1800, 150]
    g.UpdateContainerFrameAnchors()                                                # Blizzard re-anchors (new bag, reopen)
    assert (g.Bag1.right, g.Bag1.bottom) == (1800, 150)
    s.scripts.OnClick(s)                                                           # right-click: reset bags only
    assert g.DriftDB.bags is None
    g.UpdateContainerFrameAnchors()
    assert (g.Bag1.right, g.Bag1.bottom) == (1900, 100)


def test_bags_read_without_blizzard_lazy_getters():
    # P-029: the first shown bag comes from the existing cache (rawget) or the frames, never from GetBagsShown()
    rt, g, ns, _ = runtime()
    slash(g, "unlock")
    g.UpdateContainerFrameAnchors()
    drag(g, ns.Frames.strips.bags, (10, 10), (-90, 60))
    g.UpdateContainerFrameAnchors()
    assert (g.Bag1.right, g.Bag1.bottom) == (1800, 150)
    assert g.GETBAGS_CALLS == 0 and g.ContainerFrameSettingsManager.bagsShown is None   # cache never created by us
    rt.execute("Bag2 = { IsShown = function() return true end } ContainerFrameSettingsManager.bagsShown = { Bag2 }")
    assert rt.eval("function(ns) return ns.Frames.Frame('bags') == Bag2 end")(ns)   # an existing cache wins
    rt.execute("ContainerFrameSettingsManager.bagsShown = nil Bag1.shown = false")
    assert ns.Frames.Frame("bags") is None and g.GETBAGS_CALLS == 0                  # nothing shown: nothing to move


def test_reset_list_and_orrery_rows():
    rt, g, ns, _ = runtime(sv="DriftDB = { pos = { CharacterFrame = { 1, 2 }, MerchantFrame = { 3, 4 } }, bags = { 5, 6 } }")
    before = len(g.printed)
    slash(g, "list")
    assert "Moved: CharacterFrame, MerchantFrame, Bags" in out(g, before), out(g, before)
    regs = list(g.REG.values())
    assert len(regs) == 1 and regs[0].e == "Orrery.Register" and regs[0].spec.addon == "Drift"
    opts = {o.label: o for o in regs[0].spec.options.values()}
    assert opts["Unlocked (drag strips)"].get() is False
    n = len(g.printed)
    opts["Unlocked (drag strips)"].set(True)
    assert g.DriftDB.locked is False and "Unlocked:" in out(g, n)                  # same line as /drift unlock
    opts["Reset all positions"].run()
    assert len(dict(g.DriftDB.pos.items())) == 0 and g.DriftDB.bags is None
    n = len(g.printed)
    opts["List moved windows"].run()
    assert "No windows moved yet." in out(g, n)


def test_static_rules():
    rt, g, ns, new_globals = runtime()
    assert new_globals <= {"DriftDB", "SLASH_DRIFT1", "Drift_OnCompartmentClick"}, new_globals
    assert len(g.named) == 0
    src = "\n".join(p.read_text() for p in ROOT.rglob("*.lua"))
    assert "UIPanelWindows[" not in src and "UIPanelLayout" not in src and "SetAttribute" not in src   # D-001
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    assert "GetBagsShown" not in code and "EnumerateContainerFrames" not in code and "EnumerateBagFrames" not in code  # P-029
    assert set(dict(g.UIPanelWindows.items())) == {"CharacterFrame", "MerchantFrame", "CinematicFrame", "SpellBookFrame",
                                                   "GhostFrame"}


def main():
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
        print("ok", t.__name__)
    print(f"{len(tests)} passed")


if __name__ == "__main__":
    main()
