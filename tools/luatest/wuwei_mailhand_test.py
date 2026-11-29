"""Mailbox hand-off harness for addons/Wuwei (MailHand.lua, SPEC D-086).

  uv run --no-project --with lupa python tools/luatest/wuwei_mailhand_test.py
Covers: partner config (per GUID, validation, clear, never in anything the pipeline reads); routed-item selection by
house (114 and 117 alts, reverse lines, never to its own house); the role gate (solo/bank yes, other no); Accept fills
the recipient and attaches one item per press; Skip; the queue emptying; Keys delegates only on the open Send tab; and
that SendMail and any protected path is never called (runtime mocks + a source grep).
No character name appears here: the partner is a placeholder token.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_carry_test as wc  # noqa: E402
import wuwei_test as p1  # noqa: E402

ME = "Player-1-00000001"
PARTNER = "Partnerx-Realmx"  # placeholder token, not a character

MAIL_EXTRA = r"""
mailLog = {}
local function rec(n, ...) mailLog[#mailLog+1] = { n = n, args = { ... } } end
-- bag 0 slot 1..: items. isLocked set once picked up and dropped on a send slot.
BAGS = { [0] = { [1] = { 7976, 2 }, [2] = { 16051, 1 }, [3] = { 4338, 20 }, [4] = { 1180, 3 }, [5] = { 999, 1 } } }
NUM_TOTAL_EQUIPPED_BAG_SLOTS = 4
ATTACHMENTS_MAX_SEND = 12
attached = {}
cursor = nil
protectedCalls = 0
C_Container = {
  GetContainerNumSlots = function(b) return b == 0 and 6 or 0 end,
  GetContainerItemID = function(b, s) local t = BAGS[b] and BAGS[b][s] return t and t[1] end,
  GetContainerItemInfo = function(b, s)
    local t = BAGS[b] and BAGS[b][s]
    return t and { stackCount = t[2], isLocked = lockedSlots and lockedSlots[b .. ":" .. s] or false } or nil
  end,
  PickupContainerItem = function(b, s) rec("Pickup", b, s) if not cursor then cursor = { b, s } end end,
  UseContainerItem = function(b, s) protectedCalls = protectedCalls + 1 rec("UseContainerItem", b, s) end,
}
lockedSlots = {}
dropFails = false
function ClickSendMailItemButton(id)
  rec("ClickSendMailItemButton", id)
  if dropFails or not cursor then return end
  attached[#attached+1] = cursor
  lockedSlots[cursor[1] .. ":" .. cursor[2]] = true
  cursor = nil
end
function CursorHasItem() return cursor ~= nil end
function ClearCursor() cursor = nil rec("ClearCursor") end
function HasSendMailItem(i) return attached[i] ~= nil end
function SendMail(...) protectedCalls = protectedCalls + 1 rec("SendMail", ...) end
-- a send completes: attached items leave the bags
function completeSend()
  for _, a in ipairs(attached) do BAGS[a[1]][a[2]] = nil lockedSlots[a[1] .. ":" .. a[2]] = nil end
  attached = {}
end
MailFrame = CreateFrame("Frame", "MailFrame")
SendMailFrame = CreateFrame("Frame", "SendMailFrame")
SendMailNameEditBox = CreateFrame("EditBox", "SendMailNameEditBox")
function openMail(sendTab)
  MailFrame.shown = true
  SendMailFrame.shown = sendTab and true or false
  fire("MAIL_SHOW")
end
"""


def boot():
    rt, ns, g = wc.boot()
    rt.execute(MAIL_EXTRA)
    rt.execute("""CARRY_NS = ...""", ns)
    # a reverse line: bought at Blackwater (117), posted at Horde (114)
    g.CARRY_NS.CARRY["items"][6] = rt.eval("{ id = 1180, from = 117, to = 114, buyMax = 8900, qty = 1, ask = 25000 }")
    g.NAMES[7976] = "Mithril Spike"
    g.NAMES[16051] = "Schematic"
    g.NAMES[1180] = "Scroll"
    g.NAMES[999] = "Nothing"
    return rt, ns, g


def log(g):
    t = g.mailLog
    return [(t[i].n, *list(t[i].args.values())) if t[i].args else (t[i].n,) for i in range(1, len(t) + 1)]


def said(g):
    return [p1.strip_colors(g.printed[i]) for i in range(1, len(g.printed) + 1)]


def setup(rt, ns, g, role="bank", partner=PARTNER, sendTab=True):
    if role == "bank":
        g.SlashCmdList["WUWEI"]("role bank")
    if partner:
        g.SlashCmdList["WUWEI"]("partner " + partner)
    g.openMail(sendTab)


def accept(g):
    g.Wuwei_Accept()


def skip(g):
    g.Wuwei_Skip()


def banner(g):
    f = g.WuweiMailHandFrame
    return p1.strip_colors(f.head.text), p1.strip_colors(f.step.text)


def test_partner_config():
    rt, ns, g = boot()
    H = ns.MailHand
    assert H.Partner() is None
    g.SlashCmdList["WUWEI"]("partner")
    assert "not set" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("partner " + PARTNER)
    assert g.WuweiDB.partners[ME] == PARTNER and H.Partner() == PARTNER           # keyed by GUID
    assert "partner set" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("partner Placeholder   Surnamex")                       # Forever "Name Surname"
    assert H.Partner() == "Placeholder Surnamex", H.Partner()                      # spaces collapsed to one
    g.SlashCmdList["WUWEI"]("partner " + PARTNER)
    g.SlashCmdList["WUWEI"]("partner a")                                           # too short
    g.SlashCmdList["WUWEI"]("partner bad|name")
    assert H.Partner() == PARTNER and "usage" in said(g)[-1]
    g.SlashCmdList["WUWEI"]("partner clear")
    assert H.Partner() is None and g.WuweiDB.partners[ME] is None
    g.SlashCmdList["WUWEI"]("partner " + PARTNER)
    # the name is stored under WuweiDB.partners and nowhere else in the saved tables
    rt.execute("""
      function findName(t, needle, path, out, seen)
        seen = seen or {} if seen[t] then return out end seen[t] = true
        for k, v in pairs(t) do
          local p = path .. "." .. tostring(k)
          if type(v) == "string" and v:find(needle, 1, true) then out[#out+1] = p end
          if type(v) == "table" then findName(v, needle, p, out, seen) end
        end
        return out
      end""")
    where = list(rt.eval("findName")(g.WuweiDB, PARTNER, "WuweiDB", rt.table()).values())
    assert where == ["WuweiDB.partners." + ME], where


def test_routing_by_house():
    rt, ns, g = boot()
    setup(rt, ns, g)
    H = ns.MailHand
    assert [it.id for it in H.Scan().values()] == [7976, 16051, 999]   # at 114: lines routed to 117; 1180 posts here (to == 114); 4338 isn't on the plan
    wc.at_blackwater(g)
    assert [it.id for it in H.Scan().values()] == [1180]               # at 117: only the reverse line goes; the 114->117 lines post here
    g.WuweiDB.carry = False
    assert len(H.Scan()) == 0                                           # carry plan off: nothing is routed


def test_never_routes_to_self():
    rt, ns, g = boot()
    setup(rt, ns, g)
    g.CARRY_NS.CARRY["items"][2] = rt.eval("{ id = 16051, from = 114, to = 114, buyMax = 8900, qty = 1, ask = 87000 }")
    assert 16051 not in [it.id for it in ns.MailHand.Scan().values()]


def test_role_gate():
    rt, ns, g = boot()
    setup(rt, ns, g, role="solo")
    assert ns.Role.Me() == "solo" and ns.MailHand.Active()              # solo: yes
    g.SlashCmdList["WUWEI"]("role bank")
    assert ns.Role.Me() == "bank" and ns.MailHand.Active()              # bank: yes
    rt.execute("WuweiDB.roles = { ['Player-1-0000BBBB'] = 'bank' }")    # another bank alt exists: this is 'other'
    ns.Keys.Rebuild(); ns.MailHand.Refresh()
    assert ns.Role.Me() == "other" and not ns.MailHand.Active()
    accept(g)                                                           # falls through to the AH flow: no mail activity
    assert [c for c in log(g) if c[0] != "Pickup"] == [] and not g.WuweiMailHandFrame.shown
    assert "Trading runs on the bank alt" in said(g)[-1]


def test_tab_gate():
    rt, ns, g = boot()
    setup(rt, ns, g, sendTab=False)                                     # mailbox open on the inbox tab
    assert not ns.MailHand.Active() and g.WuweiMailHandFrame is None
    g.SendMailFrame.shown = True
    g.fire("MAIL_SEND_INFO_UPDATE")
    assert ns.MailHand.Active() and g.WuweiMailHandFrame.shown
    g.MailFrame.shown = False
    assert not ns.MailHand.Active()
    g.fire("MAIL_CLOSED")
    assert not g.WuweiMailHandFrame.shown


def test_accept_fills_recipient_and_attaches_one_per_press():
    rt, ns, g = boot()
    setup(rt, ns, g)
    head, step = banner(g)
    assert head == "mail 1/3: Mithril Spike ×2 → partner", head
    accept(g)
    assert g.SendMailNameEditBox.text == PARTNER
    assert [c[0] for c in log(g)] == ["Pickup", "ClickSendMailItemButton"], log(g)
    assert banner(g)[0] == "mail 2/3: Schematic ×1 → partner", banner(g)
    accept(g)
    assert [c for c in log(g) if c[0] == "Pickup"] == [("Pickup", 0, 1), ("Pickup", 0, 2)]
    assert "Click Send" in banner(g)[1] or "Accept" in banner(g)[1]
    assert g.protectedCalls == 0


def test_recipient_retyped_by_the_player_is_replaced_on_attach():
    rt, ns, g = boot()
    setup(rt, ns, g)
    g.SendMailNameEditBox.text = "Someoneelse"
    accept(g)
    assert g.SendMailNameEditBox.text == PARTNER


def test_skip_and_queue_empties():
    rt, ns, g = boot()
    setup(rt, ns, g)
    skip(g)                                                             # past Mithril Spike
    assert banner(g)[0] == "mail 2/3: Schematic ×1 → partner", banner(g)
    assert [c for c in log(g) if c[0] == "Pickup"] == []                # skipping attaches nothing
    assert g.SendMailNameEditBox.text in (None, "")                             # ...and doesn't touch the recipient
    accept(g)                                                           # Schematic
    accept(g)                                                           # Nothing (999)
    head, step = banner(g)
    assert "nothing left to hand off (2 attached, 1 skipped)" in head, head
    n = len(log(g))
    accept(g)
    assert len(log(g)) == n and "nothing left to hand off here" in said(g)[-1]
    skip(g)
    assert "nothing left to skip" in said(g)[-1]
    g.completeSend()                                                    # a send went through: bags lose the two
    g.fire("MAIL_SEND_SUCCESS")
    assert "nothing left" in banner(g)[0]
    g.fire("MAIL_CLOSED"); g.openMail(True)                             # a new visit starts over; the skipped stack is still there
    assert banner(g)[0] == "mail 1/1: Mithril Spike ×2 → partner", banner(g)


def test_full_attachments_and_busy_cursor():
    rt, ns, g = boot()
    setup(rt, ns, g)
    rt.execute("for i = 1, 12 do attached[i] = { 9, i } end")
    accept(g)
    assert "attachment slots are full" in said(g)[-1] and log(g) == []
    rt.execute("attached = {} cursor = { 5, 5 }")
    accept(g)
    assert "cursor is holding something" in said(g)[-1] and log(g) == []


def test_failed_drop_clears_cursor():
    rt, ns, g = boot()
    setup(rt, ns, g)
    g.dropFails = True
    accept(g)
    assert [c[0] for c in log(g)] == ["Pickup", "ClickSendMailItemButton", "ClearCursor"], log(g)
    assert g.cursor is None and "couldn't attach Mithril Spike" in said(g)[-1]
    assert banner(g)[0].startswith("mail 1/3: Mithril Spike")           # not counted as done


def test_no_partner_says_so():
    rt, ns, g = boot()
    setup(rt, ns, g, partner=None)
    assert "no partner alt set" in banner(g)[0]
    accept(g)
    assert "partner" in said(g)[-1] and log(g) == []


def test_protected_paths_never_called():
    rt, ns, g = boot()
    setup(rt, ns, g)
    for _ in range(6):
        accept(g); skip(g)
    assert g.protectedCalls == 0
    assert not [c for c in log(g) if c[0] in ("SendMail", "UseContainerItem")]
    src = (p1.ROOT / "MailHand.lua").read_text()
    lines = src.splitlines()
    live = [(n, l) for n, l in enumerate(lines) if not l.strip().startswith("--")]
    code = "\n".join(l for _, l in live)
    assert not re.search(r"\bSendMail\s*\(", code), "MailHand must never call SendMail"
    assert not re.search(r"UseContainerItem|C_SecureTransfer|AutoStoreContainerItem", code)
    begin = next(n for n, l in enumerate(lines) if "PRESS-PATH: the only" in l)
    end = next(n for n, l in enumerate(lines) if "PRESS-PATH END" in l)
    for tok in ("ClickSendMailItemButton(", "PickupContainerItem(", "box:SetText("):
        hits = [n for n, l in live if tok in l and "Say(" not in l and "not (" not in l]
        assert hits and all(begin < n < end for n in hits), (tok, hits, begin, end)
    # Keys.lua reaches MailHand only from the two binding entry points, never from an event handler
    keys = (p1.ROOT / "Keys.lua").read_text()
    assert keys.count("ns.MailHand.Accept()") == 1 and keys.count("ns.MailHand.Skip()") == 1


def test_attach_refused_outside_press():
    rt, ns, g = boot()
    setup(rt, ns, g)
    # drive the guarded helper the way an event handler would: not reachable, since only Press sets pressing
    st = ns.MailHand.state
    assert not st.pressing
    for ev in ("MAIL_SHOW", "MAIL_SEND_INFO_UPDATE", "BAG_UPDATE_DELAYED", "MAIL_SEND_SUCCESS", "MAIL_CLOSED"):
        g.fire(ev)
    assert [c for c in log(g) if c[0] != "x"] == []                       # events never attach or pick up


def test_hold_lines_are_not_offered():
    """A qty-0 (hold) line is a stockpile the owner keeps by hand: never offered, even when routed away."""
    rt, ns, g = boot()
    items = g.CARRY_NS.CARRY["items"]
    for i in range(1, len(items) + 1):
        if items[i].id == 7976:
            items[i].qty = 0
    setup(rt, ns, g)
    assert all(it.id != 7976 for it in ns.MailHand.Scan().values()), "hold line offered"


def main():
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei mailhand harness: OK")


if __name__ == "__main__":
    main()
