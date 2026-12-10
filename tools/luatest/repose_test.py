"""Offline harness for Repose (addons/Repose/SPEC.md): the rested model and Well Rested, calibration from logouts,
the XP bar text and tooltip lines, slash and Orrery, and no player state written.

  uv run --no-project --with lupa python tools/luatest/repose_test.py
"""
import re
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "Repose"

MOCK = r"""
printed = {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
-- game state
XP = { cur = 1000, max = 10000, pool = 0, level = 20, resting = false, now = 1000000, disabled = false, maxLevel = false }
function UnitXP(u) assert(u == "player") return XP.cur end
function UnitXPMax(u) assert(u == "player") return XP.max end
function UnitLevel(u) return XP.level end
function UnitGUID(u) return "Player-0000-0000A1" end
function GetXPExhaustion() if XP.pool > 0 then return XP.pool end return nil end
function IsResting() return XP.resting end
function IsXPUserDisabled() return XP.disabled end
GameRulesUtil = { IsPlayerAtEffectiveMaxLevel = function() return XP.maxLevel end }
function GetServerTime() return XP.now end
function BreakUpLargeNumbers(n) local s = tostring(n) local r = s:reverse():gsub("(%d%d%d)", "%1,"):reverse() return (r:gsub("^,", "")) end
-- Well Rested (Legacy Adventure tree)
WR = { rank = 0, spell = 1225478, cfg = 77 }
Constants = { LegacyConsts = { LEGACY_TREE_ADVENTURE_ID = 1188 } }
C_Traits = {
  GetConfigIDByTreeID = function(tree) assert(tree == 1188) return WR.cfg end,
  GetEntryInfo = function(cfg, entry) assert(entry == 136855) return { definitionID = 141618 } end,
  GetDefinitionInfo = function(def) assert(def == 141618) return { spellID = WR.spell } end,
  GetNodeInfo = function(cfg, node) assert(node == 110301) return { activeRank = WR.rank, ranksPurchased = WR.rank, maxRanks = 5 } end,
}
-- frames
EVENTS = {}
written = {} -- any call that would write player state
function SetCVar() written[#written + 1] = "SetCVar" end
function SetBinding() written[#written + 1] = "SetBinding" end
local function region()
  local r = { shown = true, hooks = {}, scripts = {} }
  function r:SetScript(e, f) self.scripts[e] = f end
  function r:HookScript(e, f) self.hooks[e] = self.hooks[e] or {} table.insert(self.hooks[e], f) end
  function r:RegisterEvent(e) EVENTS[e] = self end
  function r:SetShown(v) self.shown = v and true or false end
  function r:IsShown() return self.shown end
  function r:SetText(t) self.text = t end
  function r:GetFrameLevel() return 3 end
  function r:IsMouseOver() return self.over or false end
  for _, m in ipairs({ "SetAllPoints", "SetFrameLevel", "SetPoint", "SetJustifyH" }) do r[m] = function() end end
  function r:CreateFontString() local fs = region() FONTS[#FONTS + 1] = fs return fs end
  return r
end
FONTS = {}
function CreateFrame(kind, name, parent) local f = region() f.parent = parent return f end
function fire(e, ...) local f = EVENTS[e] if f then f.scripts.OnEvent(f, e, ...) end end
function hooksecurefunc(obj, name, post)
  local orig = obj[name]
  obj[name] = function(...) local a = orig(...) post(...) return a end
end
-- the tooltip and the XP bar inside the status-bar container
TIP = { lines = {}, shown = false }
function TIP:AddLine(t, r, g, b) self.lines[#self.lines + 1] = t end
function TIP:Show() self.shown = true end
function TIP:IsShown() return self.shown end
function GetAppropriateTooltip() return TIP end
StatusTrackingBarInfo = { BarsEnum = { Experience = 1, Reputation = 2 } }
XPBAR = region()
XPBAR.ExhaustionTick = { ExhaustionToolTipText = function(self) TIP.lines = { "XP: blizzard" } TIP.shown = true end }
MainStatusTrackingBarContainer = { bars = { [1] = XPBAR, [2] = region() } }
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
local loaded
EventUtil = { ContinueOnAddOnLoaded = function(_, f) loaded = f end }
TIMERS = {}
C_Timer = { After = function(s, f) TIMERS[#TIMERS + 1] = f end }
function runTimers() local t = TIMERS TIMERS = {} for _, f in ipairs(t) do f() end end
SlashCmdList = {}
function boot() loaded() end
"""


def load(db=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    g = rt.globals()
    rt.execute(MOCK)
    if db is not None:
        g.ReposeDB = db
    ns = rt.eval("{}")
    for f in ["Locales/enUS.lua", "Rested.lua", "Core.lua"]:
        rt.execute((ROOT / f).read_text(), "Repose", ns)
    g.boot()
    return rt, ns, g


def lua_list(t):
    return [t[i] for i in range(1, len(t) + 1)]


def out(g, since=0):
    return "\n".join(lua_list(g.printed)[since:])


def test_model_and_well_rested():
    rt, ns, g = load()
    R = ns.Rested
    assert abs(R.Bonus(5) - 1.2) < 1e-9 and R.Bonus(None) == 1 and abs(R.Bonus(9) - 1.2) < 1e-9
    r = R.Read(rt.eval("{ pool = 0, max = 10000, rank = 0 }"))
    assert abs(r.cap - 15000) < 1e-6 and r.pct == 0
    assert abs(r.innSecs - 30 * 8 * 3600) < 1, r.innSecs              # 1.5 levels at 5%/8 h = 30 periods = 10 days
    assert abs(r.outSecs - 4 * r.innSecs) < 1
    r5 = R.Read(rt.eval("{ pool = 9000, max = 10000, rank = 5 }"))
    assert abs(r5.cap - 18000) < 1e-6 and abs(r5.pct - 0.5) < 1e-9     # 180% at 5/5 (multiplicative model)
    assert abs(r5.innSecs - 9000 / (0.05 * 1.2 * 10000) * 8 * 3600) < 1
    full = R.Read(rt.eval("{ pool = 20000, max = 10000, rank = 0 }"))
    assert full.full and full.pct == 1 and full.innSecs == 0
    assert R.Read(rt.eval("{ pool = 5, max = 0 }")) is None
    assert R.Duration(3 * 86400 + 4 * 3600 + 59) == "3d 4h" and R.Duration(5 * 3600 + 20 * 60) == "5h 20m"
    assert R.Duration(720) == "12m" and R.Duration(30) == "<1m" and R.Duration(86400) == "1d"


def test_calibration_replaces_the_model():
    rt, ns, g = load()
    R = ns.Rested
    rec = rt.eval("{}")
    prev = lambda t, pool, resting=True, rank=0: rt.eval(
        "{ t = %d, pool = %d, max = 10000, level = 20, resting = %s, rank = %d }" % (t, pool, "true" if resting else "false", rank))
    now = lambda t, pool: rt.eval("{ t = %d, pool = %d, max = 10000, level = 20 }" % (t, pool))
    # 16 h at an inn measured 0.06 levels / 8 h, three times: the median replaces 0.05
    for i in range(3):
        assert R.Calibrate(rec, prev(0, 1000), now(16 * 3600, 2200))[0] == "inn"
    rate, n = R.BaseRate(rec, True)
    assert abs(rate - 0.06) < 1e-9 and n == 3
    out_rate, n_out = R.BaseRate(rec, False)
    assert abs(out_rate - 0.015) < 1e-9 and n_out == -3                # outside derived from the measured inn rate
    # rejected: short, level change, spent pool, near the cap
    assert R.Calibrate(rec, prev(0, 1000), now(600, 1100))[1] == "short"
    lv = rt.eval("{ t = 16 * 3600, pool = 2200, max = 12000, level = 21 }")
    assert R.Calibrate(rec, prev(0, 1000), lv)[1] == "level"
    assert R.Calibrate(rec, prev(0, 5000), now(16 * 3600, 4000))[1] == "spent"
    assert R.Calibrate(rec, prev(0, 14500), now(16 * 3600, 14900))[1] == "near cap"
    # Well Rested rank 5: the stored rate is normalised (÷ 1.2)
    rec2 = rt.eval("{}")
    R.Calibrate(rec2, prev(0, 1000, rank=5), now(8 * 3600, 1600))
    assert abs(rec2.rate.inn[1] - 0.05) < 1e-9


def test_plateau_records_the_cap():
    rt, ns, g = load()
    R = ns.Rested
    rec = rt.eval("{}")
    p = rt.eval("{ t = 0, pool = 17500, max = 10000, level = 20, resting = true, rank = 5 }")
    n = rt.eval("{ t = 86400, pool = 17500, max = 10000, level = 20 }")
    assert R.Calibrate(rec, p, n)[0] == "cap"
    cap, seen = R.CapLevels(rec, 5)
    assert abs(cap - 1.75) < 1e-9 and seen                             # e.g. the additive reading would show here
    assert R.CapLevels(rec, 4)[1] is False                             # a plateau at another rank isn't used


def test_bar_text_tooltip_and_slash():
    rt, ns, g = load()
    g.XP.pool, g.WR.rank = 9000, 5
    g.fire("PLAYER_ENTERING_WORLD", False, True)                       # a reload: find the bar, no calibration
    fs = g.FONTS[1]
    assert fs.text.startswith("Rested 50% · full in "), fs.text
    assert fs.shown
    g.XPBAR.ExhaustionTick.ExhaustionToolTipText(g.XPBAR.ExhaustionTick)
    lines = lua_list(g.TIP.lines)
    assert lines[0] == "XP: blizzard"
    assert lines[1].startswith("Rested pool: 0.90 levels (9,000 XP) of 1.80? (18,000) · 50%"), lines[1]
    assert lines[2] == "Well Rested: rank 5 (+20% rate, +20% cap)", lines[2]
    assert lines[3].startswith("Full in ") and " at an inn · " in lines[3] and lines[3].endswith(" outside"), lines[3]
    assert lines[4] == "not resting · rate: model · cap: model", lines[4]
    # the bar text modes
    g.SlashCmdList.REPOSE("bar hover")
    assert g.ReposeDB.bar == "hover" and not fs.shown
    g.XPBAR.over = True; g.fire("UPDATE_EXHAUSTION")
    assert fs.shown
    g.SlashCmdList.REPOSE("bar nonsense")
    assert g.ReposeDB.bar == "hover" and "usage: /repose bar" in out(g)
    # max level: nothing to show
    g.XP.maxLevel = True; g.fire("PLAYER_XP_UPDATE")
    assert not fs.shown
    k = len(lua_list(g.printed)); g.SlashCmdList.REPOSE("")
    assert "nothing to show" in out(g, k)


def test_unknown_rank_is_said():
    rt, ns, g = load()
    g.WR.spell = 1  # the hard-coded node no longer holds Well Rested
    assert ns.WellRestedRank() is None
    g.XP.pool = 1000
    lines = [l[1] for l in lua_list(ns.Lines(ns.Read()[0]))]
    assert lines[1] == "Well Rested: rank ? (modelled as none)", lines


def test_logout_then_login_measures():
    rt, ns, g = load()
    g.XP.pool, g.XP.resting = 1000, True
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    g.runTimers()
    g.fire("PLAYER_LOGOUT")
    rec = g.ReposeDB.chars["Player-0000-0000A1"]
    assert rec.last.pool == 1000 and rec.last.resting
    # the next login, 8 h later: the pool grew by 5% of a level
    g.XP.pool, g.XP.now = 1500, 1000000 + 8 * 3600
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    g.runTimers()
    inn = g.ReposeDB.chars["Player-0000-0000A1"].rate.inn
    assert abs(inn[1] - 0.05) < 1e-9


def test_orrery_and_no_player_state():
    rt, ns, g = load()
    reg = g.REG[1]
    assert reg.e == "Orrery.Register" and reg.spec.addon == "Repose"
    opts = lua_list(reg.spec.options)
    assert [o.type for o in opts] == ["choice", "action", "action"]
    opts[0].set("off")
    assert g.ReposeDB.bar == "off"
    assert len(lua_list(g.written)) == 0
    for f in ["Core.lua", "Rested.lua"]:
        src = re.sub(r"--[^\n]*", "", (ROOT / f).read_text())
        assert not re.search(r"SetCVar|C_CVar|SetBinding|SaveBindings|SetActionBar|PickupAction|CreateMacro", src), f
    toc = (ROOT / "Repose_Forever.toc").read_text()
    assert "## Interface: 16001" in toc and "## OptionalDeps: Orrery" in toc


def main():
    for k, t in list(globals().items()):
        if k.startswith("test_"):
            t()
            print("ok", k)
    print("Repose harness: OK")


if __name__ == "__main__":
    main()
