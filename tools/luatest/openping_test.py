"""Offline harness for OpenPing (addons/OpenPing/SPEC.md): payload encode/decode, peers and staleness, the channel and
Battle.net routes, group supersedes, map projection and pins, slash and Orrery, and no player state written.

  uv run --no-project --with lupa python tools/luatest/openping_test.py
"""
from pathlib import Path

from lupa import lua51

ROOT = Path(__file__).resolve().parents[2] / "addons" / "OpenPing"
ME = "Player-1-0000000A"
FRIEND = "Player-1-0000000B"

MOCK = r"""
printed = {}
function print(...) local t = {} for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end printed[#printed + 1] = table.concat(t, " ") end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
NOW = 1000
function GetTime() return NOW end
SECRET = {}
function issecretvalue(v) return SECRET[v] == true end
WOW_PROJECT_ID = 18
BNET_CLIENT_WOW = "WoW"
Enum = { SendAddonMessageResult = { Success = 0, InvalidChannel = 7 } }
-- the player
ST = { guid = "Player-1-0000000A", class = "MAGE", level = 30, map = 1429, x = 0.25, y = 0.5, inst = false,
       lockdown = false, group = {}, raid = false }
function UnitGUID(u)
  if u == "player" then return ST.guid end
  local i = tonumber(u:match("%d+$")) return ST.group[i]
end
function UnitClassBase(u) return ST.class, 8 end
function UnitClass(u) return "Mage", ST.class end
function UnitLevel(u) return ST.level end
function IsInInstance() return ST.inst, ST.inst and "party" or "none" end
function GetNumGroupMembers() return #ST.group end
function IsInRaid() return ST.raid end
-- maps: two zones on continent 0 (1429 left half, 1426 right half), 1415 = the continent, 1411 on continent 1
local function vec(x, y) return { x = x, y = y, GetXY = function(self) return self.x, self.y end } end
CreateVector2D = vec
ZONES = { [1429] = { c = 0, x0 = 0, w = 0.5, name = "Elwynn" }, [1426] = { c = 0, x0 = 0.5, w = 0.5, name = "Dun Morogh" },
          [1415] = { c = 0, x0 = 0, w = 1, name = "Eastern Kingdoms" }, [1411] = { c = 1, x0 = 0, w = 1, name = "Durotar" } }
C_Map = {
  GetBestMapForUnit = function(u) return ST.map end,
  GetPlayerMapPosition = function(m, u) if ST.inst then return nil end return vec(ST.x, ST.y) end,
  GetWorldPosFromMapPos = function(m, p) local z = ZONES[m] if not z then return nil end return z.c, vec(z.x0 + p.x * z.w, p.y) end,
  GetMapPosFromWorldPos = function(c, wp, m) local z = ZONES[m] return m, vec((wp.x - z.x0) / z.w, wp.y) end,
  GetMapInfo = function(m) return ZONES[m] and { name = ZONES[m].name } end,
}
C_ClassColor = { GetClassColor = function(c) return { GetRGB = function() return 0.25, 0.78, 0.92 end } end }
LOCALIZED_CLASS_NAMES_MALE = { MAGE = "Mage", WARRIOR = "Warrior" }
-- chat
SENT = {}
CHANNELS = {}
JOINS = {}
function GetChannelName(n) return CHANNELS[n:lower()] or 0 end
function JoinTemporaryChannel(n, pw, frameID) JOINS[#JOINS + 1] = { n = n, pw = pw, frame = frameID } CHANNELS[n:lower()] = 5 end
function LeaveChannelByName(n) CHANNELS[n:lower()] = nil end
FILTERS = {}
ChatFrameUtil = { AddMessageEventFilter = function(e, f) FILTERS[e] = f end }
C_ChatInfo = {
  RegisterAddonMessagePrefix = function(p) PREFIX = p return 0 end,
  InChatMessagingLockdown = function() return ST.lockdown end,
  SendAddonMessage = function(p, m, kind, target) SENT[#SENT + 1] = { route = "channel", p = p, m = m, kind = kind, target = target } return 0 end,
}
BN = { { { gameAccountID = 77, isOnline = true, clientProgram = "WoW", wowProjectID = 18, characterName = "Friend Bee" },
         { gameAccountID = 78, isOnline = true, clientProgram = "WoW", wowProjectID = 1 } },
       { { gameAccountID = 79, isOnline = false, clientProgram = "WoW", wowProjectID = 18 } } }
function BNGetNumFriends() return #BN, #BN end
C_BattleNet = {
  GetFriendNumGameAccounts = function(i) return #BN[i] end,
  GetFriendGameAccountInfo = function(i, j) return BN[i][j] end,
  GetGameAccountInfoByID = function(id) for _, f in ipairs(BN) do for _, g in ipairs(f) do if g.gameAccountID == id then return g end end end end,
  SendGameData = function(acct, p, m) SENT[#SENT + 1] = { route = "bnet", acct = acct, p = p, m = m } return 0 end,
}
-- player state that must never be written
written = {}
for _, n in ipairs({ "SetCVar", "SetBinding", "JoinPermanentChannel", "AddChatWindowChannel", "RemoveChatWindowChannel",
                     "SetActionBarToggles", "CreateMacro", "EditMacro", "SaveBindings" }) do
  _G[n] = function() written[#written + 1] = n end
end
-- frames, timers, events
EVENTS = {}
function CreateFrame(kind)
  local f = { scripts = {} }
  function f:SetScript(e, fn) self.scripts[e] = fn end
  function f:RegisterEvent(e) EVENTS[e] = self end
  return f
end
function fire(e, ...) local f = EVENTS[e] if f then f.scripts.OnEvent(f, e, ...) end end
TIMERS, TICKERS = {}, {}
C_Timer = { After = function(s, f) TIMERS[#TIMERS + 1] = f end, NewTicker = function(s, f) TICKERS[#TICKERS + 1] = f end }
function runTimers() local t = TIMERS TIMERS = {} for _, f in ipairs(t) do f() end end
function tick() for _, f in ipairs(TICKERS) do f() end end
LOADERS = {}
EventUtil = { ContinueOnAddOnLoaded = function(name, f) LOADERS[name] = f end }
REG = {}
EventRegistry = { TriggerEvent = function(self, e, spec) REG[#REG + 1] = { e = e, spec = spec } end }
SlashCmdList = {}
-- map canvas
function CreateFromMixins(...) local t = {} for i = 1, select("#", ...) do for k, v in pairs(select(i, ...)) do t[k] = v end end return t end
MapCanvasDataProviderMixin = { GetMap = function(self) return self.owningMap end }
local function tex()
  local t = {}
  for _, m in ipairs({ "SetAllPoints", "SetPoint", "SetColorTexture", "AddMaskTexture", "SetTexture" }) do t[m] = function() end end
  function t:SetVertexColor(r, g, b) self.rgb = { r, g, b } end
  return t
end
PINS = {}
local function newPin()
  local p = { scripts = {} }
  for _, m in ipairs({ "SetSize", "SetScalingLimits", "UseFrameLevelType", "SetMouseClickEnabled", "SetMouseMotionEnabled" }) do p[m] = function() end end
  function p:CreateMaskTexture() return tex() end
  function p:CreateTexture() return tex() end
  function p:SetScript(e, f) self.scripts[e] = f end
  function p:SetAlpha(a) self.alpha = a end
  function p:SetPosition(x, y) self.x, self.y = x, y end
  return p
end
WorldMapFrame = { mapID = 1429, shown = true, providers = {} }
function WorldMapFrame:AddDataProvider(dp) dp.owningMap = self self.providers[#self.providers + 1] = dp end
function WorldMapFrame:GetMapID() return self.mapID end
function WorldMapFrame:IsShown() return self.shown end
function WorldMapFrame:RemoveAllPinsByTemplate(t) PINS = {} end
POOL = {}
function WorldMapFrame:AcquirePin(t) assert(t == "OpenPingPinTemplate") local p = table.remove(POOL) or newPin() PINS[#PINS + 1] = p return p end
TIP = { lines = {} }
GameTooltip = { SetOwner = function() end, SetText = function(self, t) TIP.lines = { t } end,
                AddLine = function(self, t) TIP.lines[#TIP.lines + 1] = t end, Show = function() end, Hide = function() end }
function boot() LOADERS["OpenPing"]() LOADERS["Blizzard_WorldMap"]() end
"""


def load(db=None):
    rt = lua51.LuaRuntime(unpack_returned_tuples=True)
    g = rt.globals()
    rt.execute(MOCK)
    if db is not None:
        g.OpenPingDB = db
    ns = rt.eval("{}")
    for f in ["Locales/enUS.lua", "Ping.lua", "Comm.lua", "Map.lua", "Core.lua"]:
        rt.execute((ROOT / f).read_text(), "OpenPing", ns)
    g.boot()
    return rt, ns, g


def lst(t):
    return [t[i] for i in range(1, len(t) + 1)] if t else []


def out(g, since=0):
    return "\n".join(lst(g.printed)[since:])


def start(g):
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    g.runTimers()  # the 10 s join delay
    g.runTimers()  # the first ping


def test_encode_decode_round_trip_and_rejects():
    rt, ns, g = load()
    P = ns.Ping
    s = P.Encode(rt.eval('{ guid = "%s", mapID = 1429, x = 0.25, y = 0.5, level = 30, class = "MAGE" }' % ME))
    assert s == "1;%s;1429;2500;5000;;30;MAGE" % ME, s
    d = P.Decode(s)
    assert d.guid == ME and d.mapID == 1429 and abs(d.x - 2500 / 9999) < 1e-9 and d.level == 30 and d["class"] == "MAGE"
    assert not d.inst
    i = P.Encode(rt.eval('{ guid = "%s", mapID = 1581, inst = true, level = 30, class = "MAGE" }' % ME))
    assert i == "1;%s;1581;;;i;30;MAGE" % ME and P.Decode(i).inst
    for bad in ["", "2;%s;1429;1;1;;30;MAGE" % ME, "1;Creature-1-2;1429;1;1;;30;MAGE", "1;%s;-4;1;1;;30;MAGE" % ME,
                "1;%s;1429;10000;1;;30;MAGE" % ME, "1;%s;1429;;;;30;MAGE" % ME, "1;%s;1429;1;1;x;30;MAGE" % ME,
                "1;%s;1429;1;1;i;30;MAGE" % ME, "1;%s;1429;1;1;;30;mage" % ME, "1;%s;1429;1;1;;30" % ME, "x" * 300]:
        assert P.Decode(bad) is None, bad


def test_staleness_and_age():
    rt, ns, g = load()
    P = ns.Ping
    p = rt.eval("{ t = 1000, mapID = 1 }")
    assert P.State(p, 1050) == "fresh" and P.State(p, 1000 + 120) == "stale" and P.State(p, 1000 + 600) == "gone"
    assert P.Age(40) == "40 s" and P.Age(185) == "3 min"


def test_login_joins_quietly_then_pings_both_routes():
    rt, ns, g = load()
    assert g.PREFIX == "OpenPing"
    start(g)
    joins = lst(g.JOINS)
    assert len(joins) == 1 and joins[0].n == "OpenPing" and joins[0].pw is None and joins[0].frame is None
    sent = lst(g.SENT)
    routes = sorted((s.route, s.target or s.acct) for s in sent)
    assert routes == [("bnet", 77), ("channel", "5")], routes          # only the online Forever Battle.net account
    assert sent[0].m == "1;%s;1429;2500;5000;;30;MAGE" % ME
    # the join notice for our channel is hidden, others pass
    f = g.FILTERS["CHAT_MSG_CHANNEL_NOTICE"]
    assert f(None, "CHAT_MSG_CHANNEL_NOTICE", "YOU_CHANGED", "", "", "5. OpenPing", "", "", 0, 5, "OpenPing") is True
    assert f(None, "CHAT_MSG_CHANNEL_NOTICE", "YOU_CHANGED", "", "", "1. General", "", "", 1, 1, "General") is False
    assert lst(g.written) == []


def test_cadence_debounce_and_lockdown():
    rt, ns, g = load()
    start(g)
    n = len(lst(g.SENT))
    g.NOW = 1005; g.fire("ZONE_CHANGED_NEW_AREA")
    assert len(lst(g.SENT)) == n                                        # inside the 15 s gap
    g.NOW = 1020; g.fire("ZONE_CHANGED_NEW_AREA")
    assert len(lst(g.SENT)) == n + 2
    g.NOW = 1060; g.tick()
    assert len(lst(g.SENT)) == n + 2                                    # 40 s since the last: not yet
    g.NOW = 1081; g.tick()
    assert len(lst(g.SENT)) == n + 4
    g.ST.lockdown = True; g.NOW = 1200; g.tick()
    assert len(lst(g.SENT)) == n + 4                                    # instanced combat: nothing goes out
    g.ST.lockdown = False
    g.SlashCmdList.OPENPING("send off")
    g.NOW = 1400; g.tick()
    assert len(lst(g.SENT)) == n + 4 and g.OpenPingDB.send is False


def test_instance_ping_keeps_the_last_spot():
    rt, ns, g = load()
    start(g)
    g.ST.inst, g.ST.map = True, 1581
    assert ns.BuildPing() == "1;%s;1581;;;i;30;MAGE" % ME
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;5000;5000;;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    g.NOW = 1100
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1581;;;i;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    p = ns.peers[FRIEND]
    assert p.inst and p.mapID == 1426 and abs(p.x - 5000 / 9999) < 1e-9 and p.name == "Friend Bee"


def test_receive_dedup_self_and_bnet_name():
    rt, ns, g = load()
    start(g)
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1429;1;1;;30;MAGE" % ME, "CHANNEL", "Me Self", "", 0, 5)
    assert ns.peers[ME] is None                                         # our own ping echoes back: dropped
    g.fire("CHAT_MSG_ADDON", "OpenPing", "garbage", "CHANNEL", "Friend Bee", "", 0, 5)
    g.fire("CHAT_MSG_ADDON", "Other", "1;%s;1429;1;1;;30;MAGE" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1429;1;1;;30;MAGE" % FRIEND, "WHISPER", "Friend Bee", "", 0, 0)
    assert ns.peers[FRIEND] is None
    g.fire("BN_CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;100;200;;40;WARRIOR" % FRIEND, "WHISPER", 77)
    p = ns.peers[FRIEND]
    assert p.name == "Friend Bee" and p.route == "bnet" and p.mapID == 1426
    g.NOW = 1010
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;300;200;;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee-Realm", "", 0, 5)
    assert p.route == "channel" and abs(p.x - 300 / 9999) < 1e-9 and p.name == "Friend Bee" and p.t == 1010
    g.SlashCmdList.OPENPING("bnet off")
    g.fire("BN_CHAT_MSG_ADDON", "OpenPing", "1;%s;1429;1;1;;40;WARRIOR" % FRIEND, "WHISPER", 77)
    assert p.mapID == 1426                                              # Battle.net off: not received either
    n = len(lst(g.SENT)); g.NOW = 1100; g.tick()
    assert [s.route for s in lst(g.SENT)[n:]] == ["channel"]            # and not sent


def test_map_pins_projection_group_and_fade():
    rt, ns, g = load()
    start(g)
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;5000;4000;;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    g.WorldMapFrame.mapID = 1426; g.tick()
    pins = lst(g.PINS)
    assert len(pins) == 1 and abs(pins[0].x - 5000 / 9999) < 1e-9 and pins[0].alpha == 1
    g.WorldMapFrame.mapID = 1415; g.NOW = 1001; ns.Map.Refresh()         # the continent: projected
    pins = lst(g.PINS)
    assert len(pins) == 1 and abs(pins[0].x - (0.5 + 0.5 * 5000 / 9999)) < 1e-9, pins[0].x
    g.WorldMapFrame.mapID = 1429; ns.Map.Refresh()                      # another zone: off the map (x > 1)
    assert lst(g.PINS) == []
    g.WorldMapFrame.mapID = 1411; ns.Map.Refresh()                      # another continent
    assert lst(g.PINS) == []
    g.WorldMapFrame.mapID = 1426
    g.NOW = 1000 + 200; ns.Map.Refresh()
    assert lst(g.PINS)[0].alpha < 1                                     # stale: dimmed
    # tooltip
    pin = lst(g.PINS)[0]
    pin.scripts.OnEnter(pin)
    assert lst(g.TIP.lines) == ["Friend Bee", "Level 40 Warrior", "Dun Morogh", "seen 3 min ago via channel"], lst(g.TIP.lines)
    # group supersedes
    g.ST.group = rt.eval('{ "%s" }' % FRIEND); g.fire("GROUP_ROSTER_UPDATE"); g.tick()
    assert lst(g.PINS) == []
    g.ST.group = rt.eval("{}"); g.fire("GROUP_ROSTER_UPDATE"); g.tick()
    assert len(lst(g.PINS)) == 1
    # a secret GUID in the roster is skipped, not compared
    g.SECRET[FRIEND] = True
    g.ST.group = rt.eval('{ "%s" }' % FRIEND); g.fire("GROUP_ROSTER_UPDATE")
    assert ns.group[FRIEND] is None
    # gone after 10 minutes
    g.NOW = 1000 + 700; g.tick()
    assert lst(g.PINS) == [] and ns.peers[FRIEND] is None
    # pins off
    g.SECRET[FRIEND] = None
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;5000;4000;;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    g.SlashCmdList.OPENPING("pins off"); g.tick()
    assert lst(g.PINS) == []


def test_slash_list_channel_and_orrery():
    rt, ns, g = load()
    start(g)
    k = len(lst(g.printed)); g.SlashCmdList.OPENPING("")
    assert "no friends heard from yet." in out(g, k)
    g.fire("CHAT_MSG_ADDON", "OpenPing", "1;%s;1426;5000;4000;;40;WARRIOR" % FRIEND, "CHANNEL", "Friend Bee", "", 0, 5)
    g.NOW = 1045
    k = len(lst(g.printed)); g.SlashCmdList.OPENPING("")
    o = out(g, k)
    assert "sending on · Battle.net on · channel OpenPing" in o and "Friend Bee · Dun Morogh · 45 s via channel" in o, o
    g.SlashCmdList.OPENPING("channel Secret hunter2")
    assert g.OpenPingDB.channel == "Secret" and g.OpenPingDB.password == "hunter2"
    j = lst(g.JOINS)[-1]
    assert j.n == "Secret" and j.pw == "hunter2" and g.GetChannelName("OpenPing") == 0 and ns.peers[FRIEND] is None
    k = len(lst(g.printed)); g.SlashCmdList.OPENPING("channel bad-name!")
    assert "usage: /openping channel" in out(g, k) and g.OpenPingDB.channel == "Secret"
    spec = lst(g.REG)[0].spec
    assert lst(g.REG)[0].e == "Orrery.Register" and spec.addon == "OpenPing"
    labels = [o.label for o in lst(spec.options)]
    assert labels == ["Share my position", "Battle.net friends", "Map pins", "List friends on the map"]
    lst(spec.options)[0].set(False)
    assert g.OpenPingDB.send is False and lst(spec.options)[0].get() is False
    assert lst(g.written) == []


def test_saved_settings_survive_and_bad_values_reset():
    rt, ns, g = load(db=None)
    rt2 = lua51.LuaRuntime(unpack_returned_tuples=True)
    rt2.execute(MOCK)
    g2 = rt2.globals()
    g2.OpenPingDB = rt2.eval('{ send = false, channel = "", password = 5 }')
    ns2 = rt2.eval("{}")
    for f in ["Locales/enUS.lua", "Ping.lua", "Comm.lua", "Map.lua", "Core.lua"]:
        rt2.execute((ROOT / f).read_text(), "OpenPing", ns2)
    g2.boot()
    db = g2.OpenPingDB
    assert db.send is False and db.channel == "OpenPing" and db.password == "" and db.bnet is True and db.pins is True


if __name__ == "__main__":
    import sys
    tests = [v for k, v in dict(globals()).items() if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print("ok  ", t.__name__)
        except Exception as e:  # noqa: BLE001
            failed += 1
            print("FAIL", t.__name__, repr(e))
    print(f"{len(tests) - failed}/{len(tests)} passed")
    sys.exit(1 if failed else 0)
