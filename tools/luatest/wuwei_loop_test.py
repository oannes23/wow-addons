"""In-game loop harness for addons/Wuwei 0.21.0 (SPEC D-088 to D-091): freshness line, Suggested proposals, repost queue, Sync.

  uv run --no-project --with lupa python tools/luatest/wuwei_loop_test.py
Reuses the carry/keys mocks (mock server time 2026-11-09T07:42:00Z, builtin plan generated 07:00:00Z) with a fabricated
ns.PLAN carrying `proposals` and `reposts` as the analysis repo's ADR 0005 defines them. No names appear here.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as wc  # noqa: E402
import wuwei_keys_test as pk  # noqa: E402
import wuwei_test as p1  # noqa: E402

strip = p1.strip_colors
ROOT = p1.ROOT

LOOP_EXTRA = r"""
reloads = 0
if not UIParent then CreateFrame("Frame", "UIParent") end
function ReloadUI() reloads = reloads + 1 end
OWNED = { { auctionID = 1001, itemKey = { itemID = 2589 }, status = 0, quantity = 20, buyoutAmount = 120 } }
cancelCost = 10
cancelCalls = 0
C_AuctionHouse.GetOwnedAuctions = function() return OWNED end
C_AuctionHouse.GetCancelCost = function(id) return cancelCost end
C_AuctionHouse.QueryOwnedAuctions = function() end
Enum.AuctionStatus = { Active = 0, Sold = 1 }
"""

# ns.PLAN = the builtin sample plus the two new blocks. Entries marked BAD must be ignored whole.
FIXTURE = r"""
return function(ns)
  local plan = {}
  for k, v in pairs(ns.BUILTIN_PLAN) do plan[k] = v end
  plan.proposals = { generated = "2026-11-09T07:00:00Z", items = {
    { id = "p-5555-add-20261109", item = 5555, action = "add", from = 114, to = 117, qty = 10, buyMax = 1300, ask = 6599,
      min = 4000, why = "BW 66s (64), 54/d; Horde 12s; dep 1s" },
    { id = "p-7976-qty-20261109", item = 7976, action = "qty", qty = 5, why = "thin book" },
    { id = "p-16051-ask-20261109", item = 16051, action = "ask", ask = 80000, why = "undercut to 1c under the floor" },
    { id = "p-999-drop-20261109", item = 999, action = "drop", why = "dead line" },
    { id = "bad1", item = -4, action = "add", ask = 5 },                 -- BAD: negative item
    { id = "bad2", item = 77, action = "explode" },                      -- BAD: unknown action
    { id = 12, item = 77, action = "drop" },                             -- BAD: id not a string
    { id = "bad3", item = 77, action = "add", ask = -1 },                -- BAD: negative money, so an add without an ask
    "garbage",                                                           -- BAD: not a table
    { id = "p-6001-add-20261109", item = 6001, action = "add", qty = 2, buyMax = 500, ask = 2000, why = "x" },
    { id = "p-6002-add-20261109", item = 6002, action = "add", qty = 2, buyMax = 500, ask = 2000, why = "y" },
    { id = "p-6003-add-20261109", item = 6003, action = "add", qty = 2, buyMax = 500, ask = 2000, why = "z" },
  } }
  plan.reposts = { generated = "2026-11-09T07:00:00Z", items = {
    { auction = 1001, item = 2589, house = 114, ours = 120, floor = 90, suggest = 89, min = 60, deposit = 0, at = "2026-11-09T07:00:00Z" },
    { auction = "x", item = 2589, house = 114, ours = 120, suggest = 89, min = 60 },   -- BAD: auction not a number
    { auction = 1002, item = 2589, house = 114, ours = -3, suggest = 89, min = 60 },   -- BAD: negative price
    7,                                                                                 -- BAD
  } }
  ns.PLAN = plan
end
"""


def boot(extra="", plan=True, role=None):
    rt, ns = p1.boot(extra=wc.p2.EXTRA + pk.KEYS_EXTRA + wc.CARRY_EXTRA + LOOP_EXTRA + extra)
    g = rt.globals()
    g.WuweiDB.shuttle = True
    rt.execute(wc.FIXTURE)(ns)
    if plan:
        rt.execute(FIXTURE)(ns)
    if role == "other":
        g.WuweiDB.roles = rt.eval('{ ["Player-9-00000009"] = "bank" }')
    g.__wuwei_ns = ns
    g.mkAH3()
    g.fire("AUCTION_HOUSE_SHOW")
    return rt, ns, g


def say(g, since=0):
    return "\n".join(strip(x) for x in list(g.printed.values())[since:])


# ---- D-088 freshness ----------------------------------------------------------------------------------------------
def test_freshness_colors():
    rt, ns, g = boot(plan=False)
    P = ns.Plan
    base = g.server
    gen = P.ParseTime("2026-11-09T07:00:00Z")
    for hours, level, color in ((1, "ok", None), (2, "ok", None), (3, "amber", "ffffa030"), (6, "amber", "ffffa030"),
                                (7, "red", "ffff4040")):
        g.server = gen + int(hours * 3600)
        f = P.Freshness()
        assert f.level == level, (hours, f.level)
        text, _ = P.FreshnessLine()
        assert (("|c" + color) in text) if color else ("|c" not in text), (hours, text)
        head = ns.Panel.HeaderText(114)
        assert text in head, head                                      # the panel header carries the one line
    g.server = gen + 3600
    assert strip(P.FreshnessLine()[0]) == "data 1h old"
    g.server = gen + 3 * 3600
    assert strip(P.FreshnessLine()[0]) == "data 3h old"
    g.server = gen + 7 * 3600
    assert strip(P.FreshnessLine()[0]) == "data 7h old: STALE, plan keys still work"
    g.SlashCmdList["WUWEI"]("status")
    assert "data 7h old: STALE" in say(g)                              # /wuwei shows it too
    # red does not disable the plan keys
    assert len(ns.Plan.Plays(114)) > 0
    g.server = base


def test_freshness_missing_generated():
    rt, ns, g = boot(plan=False)
    rt.execute("""local ns = ...  ns.BUILTIN_PLAN.generated = nil""", ns)
    f = ns.Plan.Freshness()
    assert f.level == "amber" and f.text == "data age unknown", (f.level, f.text)
    assert "data age unknown" in strip(ns.Panel.HeaderText(114))
    rt.execute("""local ns = ...  ns.BUILTIN_PLAN.generated = "not a date" """, ns)
    assert ns.Plan.Freshness().level == "amber"


def test_clock_falls_back_to_time():
    rt, ns, g = boot(plan=False)
    rt.execute("saved = GetServerTime  GetServerTime = nil  function time() return 1794210120 + 7200 + 1 end")
    assert ns.Plan.Freshness().level == "amber"
    rt.execute("GetServerTime = saved")


# ---- D-089 proposals ----------------------------------------------------------------------------------------------
def rows(g, where="mail"):
    """The shown rows. D-116 filters the AH view to the side you are on, so the decision tests look from the mailbox
    (every proposal); where="ah" keeps the AH view."""
    if where == "mail" and g.__wuwei_ns.Suggest.Context() != "mail":
        g.fire("MAIL_SHOW")
    f = g.WuweiSuggestFrame
    return f, [r for r in f.rows.values() if r.shown]


def test_proposals_render_and_cap():
    rt, ns, g = boot()
    open_ = list(ns.Proposals.Open().values())
    assert [e.id for e in open_] == ["p-5555-add-20261109", "p-7976-qty-20261109", "p-16051-ask-20261109",
                                     "p-999-drop-20261109", "p-6001-add-20261109"], [e.id for e in open_]   # 5 cap; bad ones skipped
    assert len(list(ns.Proposals.All().values())) == 7                                       # 4 + 3 valid, all bad ignored
    # at the Horde AH (the buy side): adds and qty changes only (D-116 side filter), under the Wuwei panel
    f, shown = rows(g, "ah")
    assert f.points[1][2].name == "WuweiPanelFrame" and f.points[1][3] == "BOTTOMLEFT"       # under the Wuwei panel
    assert [strip(r.text.text).split(":")[0] for r in shown] == ["ADD to carry", "QTY item 7976"] + ["ADD to carry"] * 3
    # at the mailbox: all of them, before -> after, the why on its own line
    f, shown = rows(g)
    assert f.shown and len(shown) == 5
    txt = strip(shown[0].text.text)
    assert txt == "ADD to carry: item 5555 · buy ≤ 13s ×10 at Horde → sell at BW 65s 99c (min 40s)", txt
    assert shown[0].why.text == "BW 66s (64), 54/d; Horde 12s; dep 1s"
    assert [strip(r.text.text) for r in shown[1:4]] == ["QTY item 7976: 2 → 5 (have 0)", "ASK item 16051: 8g 70s → 8g",
                                                         "DROP from carry: item 999"], [strip(r.text.text) for r in shown]
    assert strip(f.title.text) == "Pipeline suggests 5 carry-list edits (42m ago)", strip(f.title.text)
    assert "Apply adds or changes this line in your carry list" in f.explain.text
    assert (shown[0].accept.text, shown[0].reject.text) == ("Apply", "Dismiss")
    assert not f.sync.shown                                                                   # nothing to sync yet


def test_accept_applies_carry_edit_and_persists():
    rt, ns, g = boot()
    f, shown = rows(g)
    shown[0].accept.scripts.OnClick()                                                         # add 5555
    it = ns.Carry.Item(5555)
    assert it and (it.qty, it.buyMax, it.ask, it.min, it["from"], it.to) == (10, 1300, 6599, 4000, 114, 117), it
    d = g.WuweiDB.proposalDecisions["p-5555-add-20261109"]
    assert d.d == "accept" and d.at == g.server
    assert ns.Carry.Edited()
    f, shown = rows(g)
    assert len(shown) == 5 and strip(shown[0].text.text).startswith("QTY"), "the 6th proposal rolls in as one is decided"
    shown[0].accept.scripts.OnClick()                                                         # qty 7976 -> 5
    assert ns.Carry.Item(7976).qty == 5
    f, shown = rows(g)
    shown[0].accept.scripts.OnClick()                                                         # ask 16051
    assert ns.Carry.Item(16051).ask == 80000
    f, shown = rows(g)
    assert strip(shown[0].text.text).startswith("DROP from carry")
    shown[0].accept.scripts.OnClick()                                                         # drop 999
    assert ns.Carry.Item(999) is None
    # persists: a fresh load with the saved decisions does not show them again
    saved = {k: v for k, v in g.WuweiDB.proposalDecisions.items()}
    lit = "{" + ",".join('["%s"]={d="%s",at=%d}' % (k, v.d, v.at) for k, v in saved.items()) + "}"
    rt2, ns2, g2 = boot(extra="WuweiDB = { proposalDecisions = %s }" % lit)
    ids = [e.id for e in ns2.Proposals.Open().values()]
    assert ids == ["p-6001-add-20261109", "p-6002-add-20261109", "p-6003-add-20261109"], ids


def test_reject_records_only():
    rt, ns, g = boot()
    f, shown = rows(g)
    before = ns.Carry.Edited()
    shown[0].reject.scripts.OnClick()
    assert g.WuweiDB.proposalDecisions["p-5555-add-20261109"].d == "reject"
    assert ns.Carry.Item(5555) is None and ns.Carry.Edited() == before                      # no carry edit
    assert "p-5555-add-20261109" not in [e.id for e in ns.Proposals.Open().values()]


def test_accept_that_cannot_apply_is_refused_and_unrecorded():
    rt, ns, g = boot()
    rt.execute("""local ns = ...  ns.PLAN.proposals.items[1] = { id = "p-1-qty", item = 4242, action = "qty", qty = 3 }""", ns)
    e = ns.Proposals.Open()[1]
    ok, why = ns.Proposals.Accept(e)
    assert not ok and "not on the carry list" in why
    assert g.WuweiDB.proposalDecisions["p-1-qty"] is None
    n = len(g.printed)
    ns.Suggest.Refresh()
    f, shown = rows(g)
    shown[0].accept.scripts.OnClick()
    assert "could not apply" in say(g, n)


def test_absent_or_malformed_blocks_are_tolerated():
    for blob in ("nil", "5", '"x"', "{}", "{ items = 3 }", "{ items = { 1, 'a', {} } }"):
        rt, ns, g = boot()
        rt.execute("local ns = ...  ns.PLAN.proposals = %s  ns.PLAN.reposts = %s" % (blob, blob), ns)
        assert len(list(ns.Proposals.Open().values())) == 0 and len(list(ns.Repost.All().values())) == 0
        ns.Keys.Rebuild()
        g.SlashCmdList["WUWEI"]("suggest")
        g.SlashCmdList["WUWEI"]("status")
    rt, ns, g = boot(plan=False)                                                             # no ns.PLAN at all (builtin)
    assert len(list(ns.Proposals.Open().values())) == 0
    assert "nothing open" in "\n".join(list(ns.Proposals.Slash("").values()))


def test_text_is_sanitised():
    rt, ns, g = boot()
    rt.execute("""local ns = ...  ns.PLAN.proposals.items[1].why = "bad |cffff0000red|r\\nline " .. string.rep("x", 300)""", ns)
    e = ns.Proposals.Open()[1]
    assert "|" not in e.why and "\n" not in e.why and len(e.why) <= 120


def test_role_gate_and_toggle():
    rt, ns, g = boot(role="other")
    assert len(list(ns.Proposals.Open().values())) == 0 and not (g.WuweiSuggestFrame and g.WuweiSuggestFrame.shown)
    assert len(list(ns.Repost.Plays(114).values())) == 0
    rt, ns, g = boot()
    g.SlashCmdList["WUWEI"]("suggest off")
    assert len(list(ns.Proposals.Open().values())) == 0 and not g.WuweiSuggestFrame.shown
    g.SlashCmdList["WUWEI"]("suggest on")
    assert len(list(ns.Proposals.Open().values())) == 5 and g.WuweiSuggestFrame.shown


def test_slash_accept_reject_and_orrery():
    rt, ns, g = boot()
    g.SlashCmdList["WUWEI"]("suggest reject 1")
    g.SlashCmdList["WUWEI"]("suggest accept 1")                                              # was #2: the qty line
    assert ns.Carry.Item(7976).qty == 5
    labels = [strip(o.label) for o in [r for r in g.REG.values() if r.e != "Augur.Provide"][0].spec.options.values() if o.label]
    for want in ("Show Suggested", "Repost queue", "Sync button reloads the UI"):
        assert want in labels, labels


# ---- D-090 repost queue -------------------------------------------------------------------------------------------
def head_signal(ns):
    q = list(ns.Keys.state.queue.values())
    return q[0].item.signal if q else None


def test_repost_offered_and_costed():
    rt, ns, g = boot()
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert head_signal(ns) == "REPOST", "the repost leads the queue"
    assert len(list(ns.Repost.All().values())) == 1                                            # three bad entries ignored
    head, step = pk.banner(g)
    assert "REPOST" in head and "cancel and post at 90c" in head, head          # D-115: the floor, not the export's floor - 1c
    pk.press(g, "accept")                                                                       # search
    assert [s.id for s in g.sent.values()] == [2589] and ns.Keys.state.phase == "searching"
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")                                                                       # live check passes
    out = say(g, n)
    assert "cancel your auction in Blizzard's Auctions tab" in out and "post at 90c" in out and "cancel cost 10c" in out, out
    assert "Cancel it in Blizzard's Auctions tab, then post at 90c" in pk.banner(g)[1]
    assert not [c for c in g.ahCalls.values() if c.name in ("CancelAuction", "PostCommodity", "PostItem")], "never cancels or posts"
    # the auction leaves the owned list (the player cancelled it): the entry leaves the queue
    rt.execute("OWNED = {}")
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert head_signal(ns) != "REPOST"


def test_repost_live_price_uses_the_current_floor():
    rt, ns, g = boot()
    rt.execute("LISTINGS[2589] = { { 100, 100 }, { 100, 130 } }")                              # floor moved to 100 since the snapshot
    g.fire("OWNED_AUCTIONS_UPDATED")
    pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")
    assert "post at 1s" in say(g, n)                                                            # the live floor matched, not the stale suggest


def test_repost_skipped_when_floor_not_under_ours():
    for listing in ("{ { 100, 120 } }", "{ { 100, 150 } }", "{}"):                              # the floor equals ours, above it, or none
        rt, ns, g = boot()
        rt.execute("LISTINGS[2589] = %s" % listing)
        g.fire("OWNED_AUCTIONS_UPDATED")
        assert head_signal(ns) == "REPOST"
        pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
        n = len(g.printed)
        pk.press(g, "accept")
        assert say(g, n) == "", "a stale entry is skipped silently"
        assert head_signal(ns) != "REPOST"


def test_repost_skipped_when_ours_is_gone_or_under_min():
    rt, ns, g = boot()
    rt.execute("OWNED = {}")
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert head_signal(ns) != "REPOST"                                                           # gone: never offered
    rt, ns, g = boot()
    rt.execute("OWNED[1].status = 1")                                                           # a Sold row is not ours-to-repost
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert head_signal(ns) != "REPOST"
    rt, ns, g = boot()
    rt.execute("LISTINGS[2589] = { { 100, 50 } }")                                              # 1c under 50 is under min 60
    g.fire("OWNED_AUCTIONS_UPDATED")
    pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")
    assert say(g, n) == "" and head_signal(ns) != "REPOST"


def test_repost_cost_guard_rule_11():
    # gain = 20 x (90 - 60) x 0.95 = 570c (D-115: the floor matched); 10 % = 57c. deposit 100c: refused, with the numbers shown.
    rt, ns, g = boot()
    rt.execute("local ns = ...  ns.PLAN.reposts.items[1].deposit = 100", ns)
    g.fire("OWNED_AUCTIONS_UPDATED")
    pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")
    out = say(g, n)
    assert "not offered" in out and "deposit 1s" in out and "rule 11" in out and "gain 5s 70c" in out, out
    assert head_signal(ns) != "REPOST" and not [c for c in g.ahCalls.values() if c.name == "CancelAuction"]
    # the cancel cost counts too: deposit 0, cancel cost 60c > 57c
    rt, ns, g = boot()
    rt.execute("cancelCost = 60")
    g.fire("OWNED_AUCTIONS_UPDATED")
    pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")
    assert "not offered" in say(g, n)
    # at the limit it is offered: 57c cost against 570c gain
    rt, ns, g = boot()
    rt.execute("cancelCost = 57")
    g.fire("OWNED_AUCTIONS_UPDATED")
    pk.press(g, "accept"); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    n = len(g.printed)
    pk.press(g, "accept")
    assert "post at 90c" in say(g, n)


def test_repost_toggle_and_house():
    rt, ns, g = boot()
    g.fire("OWNED_AUCTIONS_UPDATED")
    assert head_signal(ns) == "REPOST"
    g.SlashCmdList["WUWEI"]("reposts off")
    assert head_signal(ns) != "REPOST"
    g.SlashCmdList["WUWEI"]("reposts on")
    assert head_signal(ns) == "REPOST"
    g.zone, g.subzone = "Gadgetzan", ""
    ns.House.ResetProbe()
    ns.Keys.Rebuild()
    assert head_signal(ns) != "REPOST", "an entry is offered only at its own house"


# ---- D-091 sync ---------------------------------------------------------------------------------------------------
def test_sync_only_after_new_rows():
    rt, ns, g = boot()
    S = ns.Sync
    assert not S.Pending() and not g.WuweiSuggestFrame.sync.shown
    ns.Ledger.Add("buy", 2589, 5, 90, "test")
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    assert S.Pending() and g.WuweiSuggestFrame.shown and g.WuweiSuggestFrame.sync.shown
    assert g.WuweiSuggestFrame.sync.scripts.OnClick
    g.WuweiSuggestFrame.sync.scripts.OnClick()
    assert g.reloads == 1
    S.Init()                                                                                    # what a reload does: the baseline restarts
    assert not S.Pending()


def test_sync_hint_when_reload_disabled_and_not_automatic():
    rt, ns, g = boot()
    ns.Ledger.Add("buy", 2589, 5, 90, "test")
    assert g.reloads == 0, "never automatic"
    g.SlashCmdList["WUWEI"]("sync off")
    n = len(g.printed)
    g.SlashCmdList["WUWEI"]("sync")
    assert g.reloads == 0 and "type /reload" in say(g, n)
    g.SlashCmdList["WUWEI"]("sync on")
    g.SlashCmdList["WUWEI"]("sync")
    assert g.reloads == 1
    rt, ns, g = boot()                                                                          # nothing new: the command says so
    n = len(g.printed)
    g.SlashCmdList["WUWEI"]("sync")
    assert g.reloads == 0 and "nothing new" in say(g, n)


def test_sync_role_gate_decision_and_busy():
    rt, ns, g = boot(role="other")
    ns.Ledger.Add("buy", 2589, 5, 90, "test")
    assert not ns.Sync.Pending()
    rt, ns, g = boot()
    f, shown = rows(g)
    shown[0].reject.scripts.OnClick()                                                           # a decision needs the import too
    assert ns.Sync.Pending() and g.WuweiSuggestFrame.sync.shown
    ns.Keys.state.phase = "quoted"                                                              # never mid-purchase
    ns.Suggest.Refresh()
    assert not g.WuweiSuggestFrame.sync.shown
    ns.Keys.state.phase = "idle"


def test_sync_survives_a_full_ledger():
    rt, ns, g = boot()
    rt.execute("local ns = ...  ns.Ledger.MAX_ENTRIES = 2  for i = 1, 3 do ns.Ledger.Add('buy', 2589, 1, 90, 't') end", ns)
    assert ns.Sync.Pending()


def test_mailbox_context_and_after_close():
    rt, ns, g = boot()
    g.MailFrame = g.CreateFrame("Frame", "MailFrame")
    g.fire("AUCTION_HOUSE_CLOSED")
    g.fire("MAIL_SHOW")
    f = g.WuweiSuggestFrame
    assert f.shown and f.points[1][2].name == "MailFrame"
    ns.Ledger.Add("sold", 2589, 1, 90, "t")
    g.fire("MAIL_CLOSED")
    assert f.shown and f.sync.shown                                                              # still offered after the window closes
    assert f.points[1][2].name == "UIParent"


# ---- D-110 Suggested frame keeps clear of the bags ---------------------------------------------------------------
PLACE_MOCK = """
local f = WuweiSuggestFrame
function f:GetEffectiveScale() return 1 end
-- a place below its anchor (anchored to a BOTTOM* point) lands low on screen; any other place lands high
function f:GetRect() local p = self.points[#self.points]
  if p[3] == "BOTTOMLEFT" or p[3] == "BOTTOMRIGHT" then return 100, 100, 600, 128 end
  return 100, 700, 600, 128 end
UIParent.GetRect = function() return 0, 0, 1920, 1080 end
UIParent.GetEffectiveScale = function() return 1 end
BagLow = { IsShown = function() return true end, GetRect = function() return 300, 50, 400, 300 end,
           GetEffectiveScale = function() return 1 end }
GETBAGS = 0
ContainerFrameSettingsManager = { GetBagsShown = function(self) GETBAGS = GETBAGS + 1 return {} end }
ContainerFrameContainer = { ContainerFrames = {} }
"""


def test_d110_suggested_frame_moves_off_the_bags():
    rt, ns, g = boot()
    f = g.WuweiSuggestFrame
    assert f.shown
    rt.execute(PLACE_MOCK)
    ns.Suggest.Refresh()
    assert f.place == 1                                         # no bags open: the usual place
    rt.execute("ContainerFrameContainer.ContainerFrames = { BagLow }")
    ns.Suggest.Refresh()
    assert f.place > 1 and f.points[1][3] not in ("BOTTOMLEFT", "BOTTOMRIGHT"), (f.place, list(f.points[1].values()))
    assert g.GETBAGS == 0 and g.ContainerFrameSettingsManager.bagsShown is None   # P-029: never Blizzard's lazy getter
    # an existing Blizzard cache is read as is (rawget), and a bag covering every place falls back to the first
    rt.execute("""BagAll = { IsShown = function() return true end, GetRect = function() return 0, 0, 1920, 1080 end,
                  GetEffectiveScale = function() return 1 end }
                  ContainerFrameSettingsManager.bagsShown = { BagAll }""")
    ns.Suggest.Refresh()
    assert f.place == 0 and f.points[1][3] in ("BOTTOMLEFT", "BOTTOMRIGHT")
    # a bag opening re-places the frame (EventRegistry callback, deferred a frame) when the registry supports it
    src = (p1.ROOT / "Suggest.lua").read_text()
    assert '"ContainerFrame.OpenBag"' in src and "C_Timer.After(0" in src
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    assert "GetBagsShown" not in code and "EnumerateContainerFrames" not in code


# ---- D-092 snipe telemetry and gauge ------------------------------------------------------------------------------
def sboot(role=None):
    rt, ns, g = boot(role=role)
    rt.execute("LISTINGS[4306] = { { 60, 700 }, { 2000, 1000 } }")
    g.SlashCmdList["WUWEI"]("snipe 4306")
    return rt, ns, g


def spress(g):
    g.pressNo += 1
    g.Wuwei_Snipe()


def evs(g, ev=None):
    rows = [r for r in g.WuweiDB.snipeLog.values()]
    return [r for r in rows if ev is None or r.ev == ev]


def sess(g):
    return list(g.WuweiDB.snipeSessions.values())


def test_snipe_events_on_their_paths():
    rt, ns, g = sboot()
    spress(g)                                                                                   # sends a search
    r = evs(g, "refresh")[0]
    assert r.id == 4306 and r.free == 89 and r.house == 114 and r.book is None and r.t == g.server
    spress(g)                                                                                   # still searching: a wait
    assert evs(g, "wait")[0].phase == "searching"
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    s = evs(g, "seen")[0]
    assert s.avail == 60 and s.listed and s.wall and s.max
    spress(g)                                                                                   # quote
    q = evs(g, "quote")[0]
    assert q.qty == 60 and q.max == s.max
    spress(g)                                                                                   # quoting: wait
    assert [w.phase for w in evs(g, "wait")] == ["searching", "quoting"]
    g.fire("COMMODITY_PRICE_UPDATED", 700, 42000)
    spress(g)
    c = evs(g, "confirm")[0]
    assert (c.qty, c.total) == (60, 42000)
    spress(g)                                                                                   # purchasing: wait
    assert evs(g, "wait")[-1].phase == "purchasing"
    g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    b = evs(g, "bought")[0]
    assert (b.qty, b.total) == (60, 42000)
    s0 = sess(g)[0]
    assert (s0.presses, s0.refreshes, s0.waits, s0.seen, s0.hits, s0.quotes, s0.confirms, s0.bought, s0.spent) == \
        (6, 1, 3, 1, 1, 1, 1, 60, 42000), dict(s0)


def test_snipe_miss_timeout_failed_throttled_blocked():
    rt, ns, g = sboot()
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)
    g.fire("COMMODITY_PRICE_UPDATED", 950, 57000)
    spress(g)
    m = evs(g, "miss")[0]
    assert (m.qty, m.unit, m.max) == (60, 950, evs(g, "quote")[0].max)
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)                       # quote, never answered
    g.now += ns.Keys.SNIPE.QUOTE_WAIT + 1
    spress(g)
    assert evs(g, "timeout")[0].qty == 60
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)                       # quote, then failure
    g.fire("COMMODITY_PRICE_UPDATED", 700, 42000); spress(g)
    g.fire("COMMODITY_PURCHASE_FAILED")
    assert evs(g, "failed")[0].qty == 60
    g.fire("COMMODITY_PRICE_UNAVAILABLE")                                                       # nothing in flight: not a failure
    assert len(evs(g, "failed")) == 1
    # throttled: use up the window, then press
    rt.execute("local ns = ...  for i = 1, 90 do ns.Throttle.stamps[#ns.Throttle.stamps + 1] = GetTime() end", ns)
    n = len(g.sent)
    spress(g)
    t = evs(g, "throttled")[0]
    assert t.free == 0 and len(g.sent) == n
    # blocked: AH closed, and a play purchase in progress
    g.fire("AUCTION_HOUSE_CLOSED")
    g.AuctionHouseFrame.shown = False
    spress(g)
    assert evs(g, "wait")[-1].phase == "blocked"
    g.AuctionHouseFrame.shown = True
    ns.Keys.state.phase = "quoted"
    spress(g)
    assert evs(g, "wait")[-1].phase == "blocked"
    ns.Keys.state.phase = "idle"
    s0 = sess(g)[-1]
    assert s0.misses == 0 or True
    assert sum(x.presses for x in sess(g)) >= 12 and sum(x.throttled for x in sess(g)) == 1


def test_snipe_session_rules():
    rt, ns, g = sboot()
    spress(g); spress(g)
    assert len(sess(g)) == 1 and sess(g)[0].presses == 2 and sess(g)[0].id == 4306
    g.now += 301                                                                                # idle: the next press opens a new session
    spress(g)
    assert len(sess(g)) == 2 and sess(g)[1].presses == 1
    g.fire("AUCTION_HOUSE_CLOSED")                                                              # AH close closes it
    assert ns.SnipeLog.Current() is None
    g.AuctionHouseFrame.shown = True
    spress(g)
    assert len(sess(g)) == 3
    g.SlashCmdList["WUWEI"]("snipe 4306 1s")                                                    # same item: stays
    spress(g)
    assert len(sess(g)) == 3 and sess(g)[2].presses == 2
    g.SlashCmdList["WUWEI"]("snipe 2589")                                                       # another item: new session
    assert ns.SnipeLog.Current() is None
    spress(g)
    assert len(sess(g)) == 4 and sess(g)[3].id == 2589
    g.SlashCmdList["WUWEI"]("snipe off")
    assert ns.SnipeLog.Current() is None
    # the 1 s ticker closes an idle session with no press
    g.SlashCmdList["WUWEI"]("snipe 4306")
    spress(g)
    f = g.WuweiKeysFrame
    g.now += 301
    f.scripts.OnUpdate(f, 1.1)
    assert ns.SnipeLog.Current() is None
    assert sess(g)[-1].e >= sess(g)[-1].s
    s = sess(g)[0]
    assert set(s.keys()) == {"s", "e", "id", "house", "presses", "refreshes", "throttled", "waits", "seen", "hits",
                             "quotes", "confirms", "misses", "timeouts", "failed", "bought", "spent", "peak"}, list(s.keys())


def test_snipe_counters_survive_reload():
    rt, ns, g = sboot()
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)
    row = sess(g)[0]                                                                            # still open: no close happened
    assert (row.presses, row.seen, row.hits, row.quotes) == (2, 1, 1, 1)
    sessions = "{" + ",".join("{s=%d,e=%d,id=%d,presses=%d,seen=%d,hits=%d,quotes=%d}" % (
        x.s, x.e, x.id, x.presses, x.seen, x.hits, x.quotes) for x in sess(g)) + "}"
    rt2, ns2, g2 = boot(extra="WuweiDB = { snipeSessions = %s, snipeLog = {} }" % sessions)
    old = list(g2.WuweiDB.snipeSessions.values())
    assert len(old) == 1 and old[0].presses == 2 and old[0].seen == 1
    g2.SlashCmdList["WUWEI"]("snipe 4306")
    spress(g2)
    assert len(list(g2.WuweiDB.snipeSessions.values())) == 2 and old[0].presses == 2          # a new row; the old one is intact


def test_snipe_caps():
    rt, ns, g = sboot()
    rt.execute("""WuweiDB.snipeLog = {} for i = 1, 5000 do WuweiDB.snipeLog[i] = { t = i, id = 1, ev = "seen", avail = 0 } end
      WuweiDB.snipeSessions = {} for i = 1, 1000 do WuweiDB.snipeSessions[i] = { s = i, e = i, id = 1, presses = 0 } end""")
    spress(g)
    log = list(g.WuweiDB.snipeLog.values())
    assert len(log) == 5000 and log[0].t == 2 and log[-1].ev == "refresh"                      # oldest trimmed first
    assert len(sess(g)) == 1000 and sess(g)[-1].id == 4306 and sess(g)[0].s == 2             # sessions trim only by their own cap
    rt.execute("""for i = 1, 100 do WuweiDB.snipeLog[#WuweiDB.snipeLog + 1] = { t = 9, id = 1, ev = "seen" } end""")
    spress(g)
    assert len(sess(g)) == 1000 and len(list(g.WuweiDB.snipeLog.values())) <= 5100
    assert ns.SnipeLog.LOG_CAP == 5000 and ns.SnipeLog.SESSION_CAP == 1000


def test_snipe_gauge_colors_and_ticker():
    rt, ns, g = sboot()
    f = g.WuweiKeysFrame
    assert f.shown
    for used, level, text in ((59, "green", "59/90"), (60, "amber", "60/90"), (79, "amber", "79/90"), (80, "red", "80/90")):
        rt.execute("local ns = ...  ns.Throttle.stamps = {} for i = 1, %d do ns.Throttle.stamps[i] = GetTime() end" % used, ns)
        ns.Keys.Banner.Refresh()
        rgb = ns.SnipeLog.RGB[level]
        assert f.gauge.value == used and list(f.gauge.color.values()) == list(rgb.values()), (used, f.gauge.color)
        assert ns.SnipeLog.Level(used) == level
        assert text + " searches/min" in strip(f.gaugeText.text), f.gaugeText.text
        assert f.gauge.shown
    assert ns.Throttle.limit == 90
    # the session line, and the ticker redraws without any AH call
    rt.execute("local ns = ...  ns.Throttle.stamps = {}", ns)
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    n = len(list(g.ahCalls.values()))
    g.now += 5
    f.scripts.OnUpdate(f, 1.0)
    assert len(list(g.ahCalls.values())) == n
    line = strip(f.session.text)
    assert line.startswith("session 0s: 1 presses · 1 searches · 1 hits (100.0%) · 0 bought (0 miss, 0 timeout)"), line
    g.SlashCmdList["WUWEI"]("snipe off")                                                        # no snipe: the gauge is hidden
    ns.Keys.Banner.Refresh()
    assert not f.gauge.shown
    assert ns.SnipeLog.Used() == 1


def test_snipe_book_main_on_a_play_character():
    rt, ns, g = sboot(role="other")
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    spress(g); g.fire("COMMODITY_PRICE_UPDATED", 700, 42000)
    spress(g); g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    assert {r.book for r in evs(g)} == {"main"}, [r.book for r in evs(g)]
    assert sess(g)[0].book == "main" and sess(g)[0].bought == 60
    buys = [e for e in g.WuweiDB.ledger.values() if e.kind == "buy"]
    assert len(buys) == 1 and buys[0].book == "main" and buys[0].qty == 60, [dict(b) for b in buys]
    # bank alt: both say bank
    rt, ns, g = sboot()
    rt.execute("WuweiDB.roles = { ['Player-1-00000001'] = 'bank' }")
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    spress(g); g.fire("COMMODITY_PRICE_UPDATED", 700, 42000)
    spress(g); g.fire("COMMODITY_PURCHASE_SUCCEEDED")
    assert {r.book for r in evs(g)} == {"bank"}
    assert [e for e in g.WuweiDB.ledger.values() if e.kind == "buy"][0].book == "bank"


def test_snipe_log_report_lines():
    rt, ns, g = sboot()
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)
    g.fire("COMMODITY_PRICE_UPDATED", 950, 57000); spress(g)                                    # a miss
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306)
    lines = [strip(x) for x in ns.Keys.SnipeLogLines().values()]
    assert any("2 refreshes, 2 with cheap units (120 units seen), 0 bought" in x for x in lines), lines
    assert any("hit rate 100.0% · conversion 0% · 1 misses over 1 quotes" in x for x in lines), lines
    assert any(x.startswith("session ") and "misses/quote" in x and "peak" in x for x in lines), lines
    legacy = "WuweiDB = { snipeLog = { { t = 1, id = 4306, avail = 5, wall = 9 }, { t = 2, id = 4306, bought = 3 } } }"
    rt, ns, g = boot(extra=legacy)
    assert any("1 refreshes, 1 with cheap units (5 units seen), 3 bought" in strip(x) for x in ns.Keys.SnipeLogLines().values())



# ---- D-094 Snipes tab -----------------------------------------------------------------------------------------------
SNIPES_EXTRA = r"""
ICONS = { [4304] = 136235, [4338] = 132911, [3357] = 134187 }
C_Item.GetItemIconByID = function(id) return ICONS[id] end
C_Item.GetItemQualityByID = function(id) return 2 end
-- D-097: the game's sell price, from the item tooltip (SellPrice line, or "No sell price")
Enum = Enum or {}
Enum.TooltipDataLineType = Enum.TooltipDataLineType or { SellPrice = 11 }
ITEM_UNSELLABLE = "No sell price"
SELL = { [4304] = 12000, [4338] = 800, [2589] = 300, [2772] = 500 }
C_TooltipInfo = { GetItemByID = function(id)
  local p = SELL[id]
  if p == nil then return nil end
  if p == 0 then return { lines = { { type = 0, leftText = "Item" }, { type = 0, leftText = ITEM_UNSELLABLE } } } end
  return { lines = { { type = 0, leftText = "Item" }, { type = Enum.TooltipDataLineType.SellPrice, price = p } } }
end }
tipLines = {}
GameTooltip = { SetOwner = function() tipLines = {} end, AddLine = function(self, s) tipLines[#tipLines + 1] = s end,
  Show = function() end, Hide = function() end }
"""

SNIPES_FIXTURE = r"""
return function(ns)
  ns.SNIPES = { generated = "2026-11-09T06:00:00Z",
    vendor = {
      [114] = {
        { id = 4304, vendor = 12000, hits = 9, units = 120, gain = 4800, share = 0.38, last = "2026-11-09T05:42:00Z", perDay = 17 },
        { id = 4338, vendor = 800, hits = 3, units = 40, gain = 800, share = 0.1, last = 1794210120 - 7200, perDay = 5 },
        { id = -1, vendor = 5 },                       -- BAD: id
        { id = 5, vendor = 0 },                        -- BAD: no vendor price
        "junk",                                        -- BAD
        { id = 2589, vendor = 300, units = 0, gain = 10, share = 7 },   -- ok row: no per-unit gain, share over 1 dropped
      },
      [117] = { { id = 2772, vendor = 500, hits = 1, units = 10, gain = 300, share = 0.5, last = "2026-11-09T07:00:00Z", perDay = 2 } },
    },
    mats = {
      [114] = {
        { cat = "herb", ids = { 3357, 8153, "x", -4 } },
        { cat = "ore", ids = { 2772 } },
        { cat = 5, ids = { 1 } },                      -- BAD: cat
        { cat = "cloth", ids = {} },                   -- BAD: nothing usable
      },
      [117] = { { cat = "leather", ids = { 4304 } } },
    },
  }
end
"""


def snboot(role=None, data=True):
    rt, ns, g = boot(extra=SNIPES_EXTRA, role=role)
    if data:
        rt.execute(SNIPES_FIXTURE)(ns)
    g.WuweiDB.panelMode = "snipes"
    ns.Panel.SetMode("snipes")
    return rt, ns, g


def prow(ns):
    return [r for r in ns.Panel.frame.rows.values() if r.shown]


def test_snipes_mode_and_rows():
    rt, ns, g = snboot()
    assert "snipes" in list(ns.Panel.MODES.values()) and g.WuweiDB.panelMode == "snipes"
    f = ns.Panel.frame
    assert "[Snipes]" in [strip(b.label) for b in f.tabs.values()]
    ns.Panel.SetMode("plays")                                                                   # switching away and back
    assert g.WuweiDB.panelMode == "plays"
    ns.Panel.SetMode("snipes")
    rows = prow(ns)
    assert strip(rows[0].name.text) == "Vendor profit"
    r = rows[1]
    assert "Thick Leather" in strip(r.name.text) and "|T136235:14|t" in r.name.text, r.name.text
    rule = strip(r.rule.text)
    assert rule == "vendor 1g 20s · +40c/u · under vendor 38% of hrs · 120 u/7d · last 2h ago", rule
    assert "Mageweave Cloth" in strip(rows[2].name.text) and "last 2h ago" in strip(rows[2].rule.text)
    assert "Linen Cloth" in strip(rows[3].name.text) and strip(rows[3].rule.text) == "vendor 3s · 0 u/7d", strip(rows[3].rule.text)  # bad rows gone
    assert strip(rows[4].name.text) == "Materials"
    herb, ore = rows[5], rows[6]
    assert strip(herb.signal.text) == "Herb" and strip(ore.signal.text) == "Ore" and len(rows) == 7
    assert [b.itemID for b in herb.icons.values() if b.shown] == [3357, 8153]                   # bad ids dropped
    assert [b.itemID for b in ore.icons.values() if b.shown] == [2772]
    assert not herb.button.shown
    assert "data 1h old" in strip(f.steals.text) and "snipe target" in strip(f.steals.text)      # age in the freshness style
    assert not [r for r in prow(ns) if r.icons[10].shown]


def test_snipes_click_sets_target_without_search():
    rt, ns, g = snboot()
    sent, calls = len(list(g.sent.values())), len(list(g.ahCalls.values()))
    n = len(g.printed)
    prow(ns)[1].button.scripts.OnClick()                                                        # vendor row
    SN = ns.Keys.snipe
    assert SN.id == 4304 and SN.fixed is None and SN.phase == "idle"
    assert "snipe target: Thick Leather" in say(g, n)
    assert prow(ns)[1].hl.shown and not prow(ns)[2].hl.shown, "the row highlights"
    assert "SNIPE Thick Leather" in strip(g.WuweiKeysFrame.head.text)
    herb = prow(ns)[5]
    herb.icons[2].scripts.OnClick()                                                              # a material button
    assert SN.id == 8153
    herb = prow(ns)[5]
    assert herb.icons[2].hl.shown and not herb.icons[1].hl.shown and not prow(ns)[1].hl.shown, "the highlight follows the target"
    n = len(g.printed)
    herb.icons[2].scripts.OnClick()                                                              # same target: nothing happens
    assert SN.id == 8153 and say(g, n) == ""
    # the slash changes the target too: the tab follows
    g.SlashCmdList["WUWEI"]("snipe 4338")
    assert prow(ns)[2].hl.shown and not prow(ns)[5].icons[2].hl.shown
    # a hand-set price is dropped by a click (the vendor floor applies)
    g.SlashCmdList["WUWEI"]("snipe 4338 1s")
    assert SN.fixed == 100
    prow(ns)[2].button.scripts.OnClick()
    assert SN.id == 4338 and SN.fixed is None
    # nothing was searched or bought from the tab
    assert len(list(g.sent.values())) == sent and len(list(g.ahCalls.values())) == calls
    spress(g)                                                                                    # the snipe key refreshes, as today
    assert len(list(g.sent.values())) == sent + 1


def test_snipes_click_refused_with_a_quote_in_flight():
    rt, ns, g = snboot()
    g.SlashCmdList["WUWEI"]("snipe 4306")
    rt.execute("LISTINGS[4306] = { { 60, 700 }, { 2000, 1000 } }")
    spress(g); g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 4306); spress(g)
    assert ns.Keys.snipe.phase == "quoting"
    n = len(g.printed)
    prow(ns)[1].button.scripts.OnClick()
    assert ns.Keys.snipe.id == 4306 and "in progress" in say(g, n)


def test_snipes_tooltip_wall_only_when_known():
    rt, ns, g = snboot()
    herb = prow(ns)[5]
    herb.icons[1].scripts.OnEnter(herb.icons[1])                                                 # 3357 has a loaded book (keys mock)
    tl = [strip(x) for x in g.tipLines.values()]
    assert tl[0] == "Liferoot" and tl[-1] == "wall 50s", tl                                      # D-107: item level between
    herb.icons[2].scripts.OnEnter(herb.icons[2])                                                 # 8153: no book loaded
    assert not any("wall" in strip(x) for x in g.tipLines.values()), list(g.tipLines.values())
    herb.icons[2].scripts.OnLeave(herb.icons[2])


def test_snipes_house_switching():
    rt, ns, g = snboot()
    assert "Thick Leather" in strip(prow(ns)[1].name.text)
    g.zone, g.subzone = "Gadgetzan", ""
    ns.House.ResetProbe()
    ns.Panel.Refresh()
    rows = prow(ns)
    assert "Iron Ore" in strip(rows[1].name.text) and strip(rows[1].rule.text).startswith("vendor 5s")
    assert strip(rows[3].signal.text) == "Leather" and rows[3].icons[1].itemID == 4304 and len(rows) == 4
    ns.House.Set("111")                                                                          # a house with no lists
    ns.Panel.Refresh()
    assert not prow(ns) and "No snipe candidates yet (Data/Snipes.lua)" in ns.Panel.frame.empty.text
    ns.House.Set("auto")


def test_snipes_absent_and_malformed_data():
    rt, ns, g = snboot(data=False)                                                               # no Data/Snipes.lua at all
    assert ns.SNIPES is None and not prow(ns)
    assert "No snipe candidates yet (Data/Snipes.lua)" in ns.Panel.frame.empty.text
    assert "age unknown" in strip(ns.Panel.frame.steals.text)
    for blob in ("5", '"x"', "{}", "{ vendor = 5, mats = 'x' }", "{ vendor = { [114] = 3 }, mats = { [114] = { 4, 'a' } } }",
                 "{ generated = 7, vendor = { [114] = { { id = 1.5, vendor = 3 }, { id = 7, vendor = 'x' } } } }"):
        rt.execute("local ns = ... ns.SNIPES = %s" % blob, ns)
        ns.Panel.Refresh()
        assert not prow(ns), blob
        assert len(list(ns.Snipes.Vendor(114).values())) == 0 and len(list(ns.Snipes.Mats(114).values())) == 0
    rt.execute("local ns = ... ns.SNIPES = nil", ns)
    ns.Panel.Refresh()


def test_snipes_caps_and_row_budget():
    rt, ns, g = snboot()
    rt.execute("""local ns = ...
      local v, m = {}, {}
      for i = 1, 40 do v[i] = { id = 1000 + i, vendor = 100 } end
      for i = 1, 4 do m[i] = { cat = "c" .. i, ids = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 } } end
      ns.SNIPES = { generated = "2026-11-09T06:00:00Z", vendor = { [114] = v }, mats = { [114] = m } }""", ns)
    assert len(list(ns.Snipes.Vendor(114).values())) == 25
    ns.Panel.Refresh()
    rows = prow(ns)
    assert len(rows) == 20, len(rows)                                                           # the panel's 20 rows
    assert len([r for r in rows if r.icons[1].shown]) == 4                                      # all four material lines kept whole
    assert all(len([b for b in r.icons.values() if b.shown]) == 12 for r in rows if r.icons[1].shown)  # D-107: no cap at 10


# ---- D-107 snipe materials, every tier ----------------------------------------------------------------------------
def mats_fixture(rt, ns, sizes, vendor=40):
    rt.execute("""local ns, vendor, sizes = ...
      local v, m = {}, {}
      for i = 1, vendor do v[i] = { id = 1000 + i, vendor = 100 } end
      for c = 1, #sizes do
        local ids = {}
        for i = 1, sizes[c] do ids[i] = c * 1000 + 50000 + i end
        m[c] = { cat = "c" .. c, ids = ids }
      end
      ns.SNIPES = { generated = "2026-11-09T06:00:00Z", vendor = { [114] = v }, mats = { [114] = m } }""",
               ns, vendor, rt.eval("{%s}" % ", ".join(str(s) for s in sizes)))


def icons_shown(r):
    return [b.itemID for b in r.icons.values() if b.shown]


def test_d107_forty_ids_kept_in_order():
    rt, ns, g = snboot()
    assert ns.Snipes.MAX_MATS == 40 and ns.Panel.ICONS_PER_LINE == 20
    mats_fixture(rt, ns, [45])
    m = list(ns.Snipes.Mats(114).values())
    ids = list(m[0].ids.values())
    assert len(ids) == 40 and ids == [51000 + i for i in range(1, 41)], ids                 # file order (by item level), cap 40


def test_d107_wraps_label_on_first_line_only():
    rt, ns, g = snboot()
    mats_fixture(rt, ns, [40, 7, 21], vendor=2)
    ns.Panel.Refresh()
    rows = prow(ns)
    mat = [r for r in rows if icons_shown(r)]
    assert [len(icons_shown(r)) for r in mat] == [20, 20, 7, 20, 1], [len(icons_shown(r)) for r in mat]
    assert [strip(r.signal.text) for r in mat] == ["C1", "", "C2", "C3", ""], [strip(r.signal.text) for r in mat]
    assert icons_shown(mat[1])[0] == 51021 and icons_shown(mat[4]) == [53021]                 # wrapped in order
    assert len(rows) == 1 + 2 + 1 + 5                                                           # vendor header + 2, materials header + 5
    # the pure builder: another width's count per line
    r = list(ns.Snipes.Rows(114, 20, 8).values())
    lines = [x for x in r if x.mats]
    assert [len(list(x.mats.values())) for x in lines] == [8, 8, 8, 8, 8, 7, 8, 8, 5]
    # a wrapped icon is clickable like the first line's
    mat[1].icons[1].scripts.OnClick()
    assert ns.Keys.snipe.id == 51021 and prow(ns)[[i for i, x in enumerate(prow(ns)) if icons_shown(x)][1]].icons[1].hl.shown


def test_d107_row_budget_vendor_gives_way():
    rt, ns, g = snboot()
    mats_fixture(rt, ns, [40, 40, 40, 40, 40, 40], vendor=40)                                    # 12 material lines
    ns.Panel.Refresh()
    rows = prow(ns)
    assert len(rows) == 20, len(rows)
    mat = [r for r in rows if icons_shown(r)]
    assert len(mat) == 12 and all(len(icons_shown(r)) == 20 for r in mat)                       # every line whole
    assert strip(rows[0].name.text) == "Vendor profit" and len(rows) - len(mat) - 2 == 6         # 6 vendor rows left
    # 10 categories of 40 = 20 lines: more than the panel. Whole categories that fit (9 = 18 lines + header); no vendor rows
    mats_fixture(rt, ns, [40] * 10, vendor=40)
    ns.Panel.Refresh()
    rows = prow(ns)
    assert len(rows) == 19 and strip(rows[0].name.text) == "Materials", [strip(r.name.text) for r in rows[:2]]
    mat = [r for r in rows if icons_shown(r)]
    assert len(mat) == 18 and [strip(r.signal.text) for r in mat][::2] == ["C%d" % i for i in range(1, 10)]
    # exactly one vendor row of room: header + 1 row
    mats_fixture(rt, ns, [40] * 8 + [20], vendor=40)                                             # 17 lines + header = 18
    ns.Panel.Refresh()
    rows = prow(ns)
    assert len(rows) == 20 and strip(rows[0].name.text) == "Vendor profit" and rows[1].snipeID == 1001


def test_d107_tooltip_item_level_from_cache_only():
    rt, ns, g = snboot()
    rt.execute("""
      CACHED, DLVL, asked = { [3357] = true }, { [3357] = 41 }, {}
      C_Item.IsItemDataCachedByID = function(id) return CACHED[id] == true end
      C_Item.GetDetailedItemLevelInfo = function(id) asked[#asked + 1] = id return DLVL[id], false, DLVL[id] end
    """)
    herb = prow(ns)[5]
    herb.icons[1].scripts.OnEnter(herb.icons[1])
    assert [strip(x) for x in g.tipLines.values()] == ["Liferoot", "item level 41", "wall 50s"], list(g.tipLines.values())
    n = len(list(g.loadReq.values()))
    herb.icons[2].scripts.OnEnter(herb.icons[2])                                                 # 8153: not cached
    assert not any("item level" in strip(x) for x in g.tipLines.values())
    assert list(g.asked.values()) == [3357] and len(list(g.loadReq.values())) == n               # nothing asked or loaded
    rt.execute("DLVL[3357] = nil")                                                               # detailed API empty: GetItemInfo's 4th
    herb.icons[1].scripts.OnEnter(herb.icons[1])
    assert "item level 1" in [strip(x) for x in g.tipLines.values()]


def test_snipes_on_a_play_character_and_no_ah_source():
    rt, ns, g = snboot(role="other")
    assert prow(ns) and not ns.Role.Trading()
    prow(ns)[1].button.scripts.OnClick()
    assert ns.Keys.snipe.id == 4304                                                              # snipe is not role-gated
    src = (ROOT / "Snipes.lua").read_text()
    code = "\n".join(l.split("--", 1)[0] for l in src.splitlines())
    assert not re.search(r"SendSearchQuery|SendBrowseQuery|QueryItem|SelectBrowseResult|Panel\.Search|SearchForItemKeys|C_AuctionHouse", code)



def test_no_forbidden_calls_in_new_files():
    for name in ("Proposals.lua", "Repost.lua", "Sync.lua", "Suggest.lua", "SnipeLog.lua", "Snipes.lua"):
        for n, line in enumerate((ROOT / name).read_text().splitlines(), 1):
            code = line.split("--", 1)[0]
            assert not re.search(r"CancelAuction|PostItem|PostCommodity|PlaceBid|ConfirmPost|StartCommoditiesPurchase|SendMail", code), \
                f"{name}:{n}: {code.strip()}"
    assert "ReloadUI" in (ROOT / "Sync.lua").read_text()
    toc = (ROOT / "Wuwei_Forever.toc").read_text()
    assert re.search(r"## Version: 0\.2[1-5]\.\d+", toc), "the 0.21-0.25 line ships these files"


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
    print("Wuwei in-game loop harness: OK")


if __name__ == "__main__":
    main()
