"""Wuwei (SPEC D-102): inventory snapshot of the bank alts: bags, the bank when it's open, mailbox attachments, each part
stamped with its scan time.

  uv run --no-project --with lupa python tools/luatest/wuwei_d102_test.py
Reuses the Phase 1 mocks; adds containers, bank tabs, an inbox and a secret value (loaded before the addon, P-019).
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_test as p1  # noqa: E402

WORLD = r"""
-- P-017/P-019: a secret is a userdata whose comparisons and arithmetic error, and type() reports it as a number.
SECRET = newproxy(true)
do
  local mt = getmetatable(SECRET)
  local function boom() error("secret value used") end
  mt.__lt, mt.__le, mt.__add, mt.__sub, mt.__eq, mt.__concat = boom, boom, boom, boom, boom, boom
  local rawtype = type
  type = function(v) if rawequal(v, SECRET) then return "number" end return rawtype(v) end
  function issecretvalue(v) return rawequal(v, SECRET) end
end
Enum.BagIndex = { Keyring = -1, Backpack = 0, CharacterBankTab_1 = 6, AccountBankTab_1 = 15 }
Enum.BankType = { Character = 0, Guild = 1, Account = 2 }
Enum.PlayerInteractionType = { Banker = 8, MailInfo = 17 }
NUM_TOTAL_EQUIPPED_BAG_SLOTS = 5
-- BAGS[bag] = array of slots: { id, n } or false (empty). Bank tabs (6.., 15..) read only while bankReadable.
BAGS = {}
bankReadable = false
local function isBank(bag) return bag >= 6 end
C_Container = {
  GetContainerNumSlots = function(bag)
    if isBank(bag) and not bankReadable then return 0 end
    return BAGS[bag] and #BAGS[bag] or 0
  end,
  GetContainerItemInfo = function(bag, slot)
    local s = BAGS[bag] and BAGS[bag][slot]
    if not s then return nil end
    return { itemID = s[1], stackCount = s[2], isLocked = false, iconFileID = 1 }
  end,
}
TABS = { [0] = { 6, 7 }, [2] = { 15 } }
canView = { [0] = true, [2] = true }
C_Bank = {
  FetchPurchasedBankTabData = function(t)
    local out = {}
    for _, id in ipairs(TABS[t] or {}) do out[#out + 1] = { ID = id, bankType = t, name = "tab" } end
    return out
  end,
  CanViewBank = function(t) return canView[t] == true end,
}
-- Inbox: MAIL[i] = { cod = c, items = { { id, n } ... } }; INBOX_TOTAL > #MAIL = the client shows only part.
MAIL = {}
INBOX_TOTAL = nil
function GetInboxNumItems() return #MAIL, INBOX_TOTAL or #MAIL end
function GetInboxHeaderInfo(i)
  local m = MAIL[i]
  if not m then return nil end
  return nil, nil, "Sender", "subject", 0, m.cod or 0, 30, #m.items
end
function GetInboxItem(i, a)
  local s = MAIL[i] and MAIL[i].items[a]
  if not s then return nil end
  return "name", s[1], 1, s[2], 1, true, false
end
timers = {}
C_Timer = C_Timer or {}
C_Timer.After = function(_, f) timers[#timers + 1] = f end
function runTimers() local t = timers timers = {} for _, f in ipairs(t) do f() end end
"""


def boot(bank=True, house=114):
    rt, ns = p1.boot(extra=WORLD)
    g = rt.globals()
    if bank:
        assert ns.Role.Set("bank")
    if house:
        ns.Ledger.NoteHouse(house)
    return rt, ns, g


def bags(rt, lua):
    rt.execute("BAGS = " + lua)


def snap(ns):
    return ns.Inventory.Mine()


def items(part):
    return {k: v for k, v in part["items"].items()} if part else None


def test_only_bank_alts_take_snapshots():
    rt, ns, g = boot(bank=False)
    bags(rt, "{ [0] = { { 4338, 20 } } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert snap(ns) is None and g.WuweiDB.inventory is None
    g.fire("BAG_UPDATE_DELAYED")
    assert len(list(g.timers.values())) == 0                     # not even a timer on a non-bank character


def test_login_counts_the_bags_and_stamps_time_and_house():
    rt, ns, g = boot()
    bags(rt, "{ [-1] = { { 9999, 1 } }, [0] = { { 4338, 20 }, false, { 4338, 5 } }, [1] = { { 2772, 10 } }, [5] = { { 3357, 3 } } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    assert snap(ns) is None                                      # 0.23.1: scheduled, not read mid-load
    g.runTimers()
    s = snap(ns)
    assert items(s.bags) == {4338: 25, 2772: 10, 3357: 3}       # stacks summed, keyring left out, reagent bag in
    assert s.bags.ts == g.server and s.ts == g.server and s.why == "login"
    assert s.house == 114 and s.role == "bank" and s.v == 1
    assert s.bank is None and s.mail is None                     # never seen: absent, not empty


def test_bag_changes_are_debounced_into_one_scan():
    rt, ns, g = boot()
    bags(rt, "{ [0] = { { 4338, 20 } } }")
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    g.runTimers()
    bags(rt, "{ [0] = { { 4338, 7 } } }")
    for _ in range(5):
        g.fire("BAG_UPDATE_DELAYED")
    assert items(snap(ns).bags) == {4338: 20}                    # nothing scanned per event
    g.server = g.server + 30
    g.runTimers()                                                # five timers, only the newest scans
    s = snap(ns)
    assert items(s.bags) == {4338: 7} and s.bags.ts == g.server and s.why == "change"


def test_bank_is_read_only_while_open_and_kept_after():
    rt, ns, g = boot()
    bags(rt, "{ [0] = { { 4338, 1 } }, [6] = { { 2772, 20 }, { 2772, 20 } }, [7] = { { 3357, 4 } }, [15] = { { 8153, 2 } } }")
    g.bankReadable = True                                        # readable, but the bank isn't open: not read
    g.fire("PLAYER_ENTERING_WORLD", True, False)
    g.runTimers()
    assert snap(ns).bank is None
    g.fire("BANKFRAME_OPENED")
    g.runTimers()
    s = snap(ns)
    assert items(s.bank) == {2772: 40, 3357: 4} and s.bank.ts == g.server
    assert items(g.WuweiDB.inventory.account) == {8153: 2}       # the account bank is the account's, not this alt's
    t0 = s.bank.ts
    g.fire("BANKFRAME_CLOSED")
    g.bankReadable = False
    g.server = g.server + 3600
    g.fire("BAG_UPDATE_DELAYED")
    g.runTimers()
    s = snap(ns)
    assert items(s.bank) == {2772: 40, 3357: 4} and s.bank.ts == t0   # away: the last visit stands, with its age
    assert s.bags.ts == g.server


def test_an_unviewable_or_empty_bank_keeps_the_last_counts():
    rt, ns, g = boot()
    bags(rt, "{ [6] = { { 2772, 20 } } }")
    g.bankReadable = True
    g.fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 8)          # the interaction event opens the bank too
    g.runTimers()
    assert items(snap(ns).bank) == {2772: 20}
    g.fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 8)
    rt.execute("canView[0] = false")
    g.fire("BANKFRAME_OPENED")
    g.runTimers()
    assert items(snap(ns).bank) == {2772: 20}
    g.fire("BANKFRAME_CLOSED")
    g.fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 17)         # a mailbox interaction is not the bank
    assert tuple(ns.Inventory.Open()) == (False, False)


def test_mail_attachments_count_and_cod_is_skipped():
    rt, ns, g = boot()
    bags(rt, "{ [0] = { false } }")
    rt.execute("MAIL = { { items = { { 13518, 1 }, { 13518, 1 } } }, { cod = 5000, items = { { 4338, 20 } } }, "
               "{ items = {} }, { items = { { 2772, 15 } } } } INBOX_TOTAL = 60")
    g.fire("MAIL_SHOW")
    g.fire("MAIL_INBOX_UPDATE")
    g.runTimers()
    s = snap(ns)
    assert items(s.mail) == {13518: 2, 2772: 15} and s.mail.partial is True and s.mail.ts == g.server


def test_taking_mail_and_closing_at_once_counts_it_once():
    rt, ns, g = boot()
    bags(rt, "{ [0] = { false } }")
    rt.execute("MAIL = { { items = { { 13518, 1 } } } }")
    g.fire("MAIL_SHOW")
    g.runTimers()
    assert items(snap(ns).mail) == {13518: 1}
    rt.execute("MAIL = {} BAGS[0][1] = { 13518, 1 }")             # taken ...
    g.fire("MAIL_INBOX_UPDATE")
    g.fire("BAG_UPDATE_DELAYED")
    g.fire("MAIL_CLOSED")                                        # ... and closed before the debounce ran
    s = snap(ns)
    assert items(s.mail) == {} and items(s.bags) == {13518: 1} and s.why == "mail"
    g.fire("MAIL_CLOSED")                                        # the second close Blizzard sends changes nothing
    g.runTimers()                                                # the voided timers don't scan the inbox again
    assert tuple(ns.Inventory.Open()) == (False, False)
    rt.execute("MAIL = { { items = { { 4338, 3 } } } }")          # arrives while away: not seen until the next visit
    g.fire("BAG_UPDATE_DELAYED")
    g.runTimers()
    assert items(snap(ns).mail) == {}


def test_closing_with_nothing_pending_does_not_rescan():
    rt, ns, g = boot()
    rt.execute("MAIL = { { items = { { 13518, 1 } } } }")
    g.fire("MAIL_SHOW")
    g.runTimers()
    t0 = snap(ns).ts
    g.server = g.server + 60
    g.fire("MAIL_CLOSED")
    assert snap(ns).ts == t0


def test_logout_reads_nothing_and_secret_values_are_skipped():
    """0.23.1 (P-026): at PLAYER_LOGOUT the client reads empty bags and 0 gold, so logout keeps the last counts."""
    rt, ns, g = boot()
    bags(rt, "{ [0] = { { 4338, SECRET }, { SECRET, 3 }, { 2772, 4 } } }")
    rt.execute("MAIL = { { items = { { 13518, SECRET }, { 3357, 2 } } } }")
    g.fire("MAIL_SHOW")
    g.runTimers()
    s = snap(ns)
    assert ns.Inventory.lastError is None, ns.Inventory.lastError
    assert items(s.bags) == {2772: 4} and items(s.mail) == {3357: 2}
    t0 = s.ts
    bags(rt, "{ [0] = {} }")                     # what the client shows at logout
    rt.execute("MAIL = {}")
    g.server = g.server + 30
    g.fire("PLAYER_LOGOUT")
    g.runTimers()
    s = snap(ns)
    assert items(s.bags) == {2772: 4} and items(s.mail) == {3357: 2} and s.ts == t0


def test_stock_lines():
    rt, ns, g = boot()
    bags(rt, "{ [0] = { { 4338, 20 }, { 2772, 5 } } }")
    lines = [p1.strip_colors(x) for x in ns.Inventory.Slash("").values()]
    assert lines[0] == "stock bags: 2 items, 25 units (0m ago)", lines
    assert lines[1] == "stock bank: not seen yet (open the bank)" and lines[2] == "stock mail: not seen yet (open a mailbox)"
    assert lines[3] == "stock gold: not read yet" and lines[4] == "stock house: Horde (114)", lines  # D-104
    lines = list(ns.Inventory.Slash("|cff|Hitem:4338::|h[Mageweave Cloth]|h|r").values())
    assert lines[0] == "Mageweave Cloth:" and lines[1] == "stock bags: 20 (0m ago)", lines
    rt2, ns2, g2 = boot(bank=False)
    assert list(ns2.Inventory.Slash("").values()) == ["stock: snapshots run on bank alts only (/wuwei role bank)"]
    rt3, ns3, g3 = boot(house=None)
    assert list(ns3.Inventory.Slash("").values())[-1] == "stock house: not known yet (buy or post here once)"
    g.SlashCmdList.WUWEI("stock")
    assert any("stock bags" in p for p in g.printed.values())


def test_writes_only_saved_variables_and_moves_nothing():
    src = (p1.ROOT / "Inventory.lua").read_text()
    for n, line in enumerate(src.splitlines(), 1):
        code = line.split("--", 1)[0]
        assert not re.search(r"PickupContainerItem|UseContainerItem|TakeInbox|AutoLootMailItem|DeleteInboxItem|"
                             r"GetInboxText|SetCVar|SetBinding|PlaceAction|AutoDeposit|SplitContainerItem|"
                             r"SortBags|SortBankBags|PurchaseBankTab|C_Container\.Pickup", code), f"{n}: {code}"
    writes = set(re.findall(r"(?:ns\.)?db\.(\w+)\s*=", src))
    assert writes == {"inventory"}, writes


def main() -> None:
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)
    print("Wuwei D-102 harness: OK")


if __name__ == "__main__":
    main()
