"""Wuwei (SPEC D-105): seller sightings from item and commodity search results, and the seller sweep.

  uv run --no-project --with lupa python tools/luatest/wuwei_d105_test.py
Reuses the steals harness (fake AH frame, throttle, display modes). Adds item and commodity search results with owners,
a SendSearchQuery that answers as the right event, and a secret value (P-019). Every name below is a placeholder token;
the tests assert none of them is printed, reaches the ledger, or is stored anywhere but WuweiDB.sellers.names (and the
own-name map WuweiDB.names, D-104).
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wuwei_steals_test as st  # noqa: E402
import wuwei_test as p1  # noqa: E402

ROOT = st.ROOT
SERVER = 1794210120  # the harness's GetServerTime

ME, ALT = "Tokenone Placeholder", "Tokentwo Placeholder"
S5, S6, S7, S8 = "Tokenfive Zedplace", "Tokensix Zedplace", "Tokenseven Zedplace", "Tokeneight Zedplace"
TOKENS = ("Tokenone", "Tokentwo", "Tokenfive", "Tokensix", "Tokenseven", "Tokeneight", "Placeholder", "Zedplace")

EXTRA = r"""
SECRET = newproxy(true)
do
  local mt = getmetatable(SECRET)
  local function boom() error("secret value used") end
  mt.__lt, mt.__le, mt.__add, mt.__sub, mt.__eq, mt.__concat, mt.__div = boom, boom, boom, boom, boom, boom, boom
  local rawtype = type
  type = function(v) if rawequal(v, SECRET) then return "number" end return rawtype(v) end
  function issecretvalue(v) return rawequal(v, SECRET) end
end
-- IRES[itemID] / CRES[itemID]: the loaded item / commodity search results (fields as ItemSearchResultInfo /
-- CommoditySearchResultInfo).
IRES = {}; CRES = {}
C_AuctionHouse.GetNumItemSearchResults = function(key) return #(IRES[key.itemID] or {}) end
C_AuctionHouse.GetItemSearchResultInfo = function(key, i)
  local r = (IRES[key.itemID] or {})[i]
  if r then r.itemKey = key end
  return r
end
C_AuctionHouse.HasFullItemSearchResults = function() return true end
C_AuctionHouse.GetNumCommoditySearchResults = function(id) return #(CRES[id] or {}) end
C_AuctionHouse.GetCommoditySearchResultInfo = function(id, i) return (CRES[id] or {})[i] end
-- SendSearchQuery answers synchronously as the commodity or item event (sqReply = "sync"), or never.
sq = {}; sqReply = "sync"
C_AuctionHouse.SendSearchQuery = function(key, sorts, sep)
  sq[#sq + 1] = { id = key.itemID, ilvl = key.itemLevel, t = now, sep = sep, sorts = sorts }
  aq[#aq + 1] = { kind = "item", id = key.itemID, t = now }
  if sqReply == "sync" then
    if COMMOD[key.itemID] then fire("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID)
    else fire("ITEM_SEARCH_RESULTS_UPDATED", key, nil) end
  end
end
C_Item.GetItemInfoInstant = function(id) return id, "t", "s", "", 0, (CLASS[id] or {})[1], (CLASS[id] or {})[2] end
"""


def boot(house=114, names=True):
    rt, ns, g = st.boot2(st.plan_by_house(), house)
    rt.execute(EXTRA)
    if names:  # this character and another own character, as they recorded themselves at login (D-104)
        rt.execute("""return function(ns)
          ns.db.names = { ["Player-1-00000001"] = "%s", ["Player-1-000000BB"] = "%s" }
        end""" % (ME, ALT))(ns)
    ns.Sellers.ResetSession()
    return rt, ns, g


def lua_rows(rt, rows):
    """rows: list of dicts -> a Lua array of result tables (values are Lua source snippets or Python values)."""
    def val(v):
        if isinstance(v, bool):
            return "true" if v else "false"
        if isinstance(v, (list, tuple)):
            return "{" + ",".join(val(x) for x in v) + "}"
        if isinstance(v, str) and not v.startswith("@"):
            return '"%s"' % v
        if isinstance(v, str):
            return v[1:]  # "@SECRET" -> SECRET
        return str(v)
    return rt.eval("{" + ",".join("{" + ",".join("%s = %s" % (k, val(v)) for k, v in r.items()) + "}" for r in rows) + "}")


def irow(auc, qty=1, buyout=10000, band=3, owners=(), total=None, own=False, **kw):
    r = {"auctionID": auc, "quantity": qty, "timeLeft": band, "owners": list(owners),
         "totalNumberOfOwners": len(owners) if total is None else total, "containsOwnerItem": own,
         "containsAccountItem": False, "containsSocketedItem": False}
    if buyout is not None:
        r["buyoutAmount"] = buyout
    r.update(kw)
    return r


def crow(auc, qty, unit, owners=(), total=None, own=False, mine=0, **kw):
    r = {"itemID": 0, "auctionID": auc, "quantity": qty, "unitPrice": unit, "owners": list(owners),
         "totalNumberOfOwners": len(owners) if total is None else total, "numOwnerItems": mine,
         "containsOwnerItem": own, "containsAccountItem": False, "timeLeftSeconds": 7200}
    r.update(kw)
    return r


def item_search(rt, g, id, rows):
    g.IRES[id] = lua_rows(rt, rows)
    g.fire("ITEM_SEARCH_RESULTS_UPDATED", rt.eval("{ itemID = %d, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 }" % id), None)


def commodity_search(rt, g, id, rows):
    g.COMMOD[id] = True
    g.CRES[id] = lua_rows(rt, rows)
    g.fire("COMMODITY_SEARCH_RESULTS_UPDATED", id)


def stored(g):
    s = g.WuweiDB.sellers
    if s is None:
        return [], []
    return list(s.rows.values()), list(s.names.values())


def printed(g, since=0):
    return "\n".join(st.strip(x) for x in list(g.printed.values())[since:])


def no_names(text):
    for t in TOKENS:
        assert t.lower() not in text.lower(), (t, text)


def test_item_and_commodity_rows_packed_exactly():
    rt, ns, g = boot()
    item_search(rt, g, 13518, [
        irow(1001, 1, 250000, 3, [S5]),
        irow(1002, 2, 501, 1, [S6, S7], total=5),           # grouped "5 sellers" cell: names still listed
        irow(1003, 1, None, 0, [], total=0),                # bid only: unit 0, no owner
    ])
    rows, names = stored(g)
    assert g.WuweiDB.sellers.v == 2
    assert rows == ["%d,114,search,i,13518,1,250000,3,1001,1,1" % SERVER,
                    "%d,114,search,i,13518,2,501,1,1002,5,2;3" % SERVER,   # buyoutAmount is per unit (P-028)
                    "%d,114,search,i,13518,1,0,0,1003,0," % SERVER], rows
    assert names == [S5, S6, S7], names
    commodity_search(rt, g, 2772, [crow(2001, 200, 4000, [S5]), crow(2002, 20, 4100, [S8, S6], total=2)])
    rows, names = stored(g)
    assert rows[3:] == ["%d,114,search,c,2772,200,4000,,2001,1,1" % SERVER,
                        "%d,114,search,c,2772,20,4100,,2002,2,4;2" % SERVER], rows   # names interned once
    assert names == [S5, S6, S7, S8]
    for r in rows:
        assert len(r.split(",")) == 11, r
    # Blackwater: the house field follows the detected house; an unknown or other house records nothing
    g.WuweiDB.house = 117
    commodity_search(rt, g, 2589, [crow(3001, 5, 40, [S5])])
    assert stored(g)[0][-1] == "%d,117,search,c,2589,5,40,,3001,1,1" % SERVER
    g.WuweiDB.house = 111
    commodity_search(rt, g, 2589, [crow(3002, 5, 40, [S5])])
    g.WuweiDB.house = None
    g.C_AuctionHouse.CalculateCommodityDeposit = None         # no deposit quote (D-057) ...
    ns.House.ResetProbe()
    g.zone = "Ratchet"                                        # ... and the faction fallback outside a capital: not confident
    commodity_search(rt, g, 2589, [crow(3003, 5, 40, [S5])])
    assert len(stored(g)[0]) == 6
    assert ns.Sellers.lastError is None
    st.no_forbidden(g)


def test_own_auctions_removed_and_dropped():
    rt, ns, g = boot()
    item_search(rt, g, 13518, [
        irow(1, owners=["player"], own=True),                                   # ours: dropped
        irow(2, owners=["  tokenone   PLACEHOLDER "]),                          # our own name, any spelling: dropped
        irow(3, owners=["player", S5], total=2, own=True),                      # ours and another: kept, ours removed
        irow(4, owners=[ALT], total=3),                                         # ours named, 2 others unnamed: kept
        irow(5, owners=[ALT + "-Realm"]),                                       # realm suffix: still ours
        irow(6, owners=[], total=0, own=True),                                  # flagged ours, no names: dropped
    ])
    commodity_search(rt, g, 2772, [crow(7, 10, 500, [], total=0, mine=10),    # our units: dropped
                                   crow(8, 10, 500, [S6], total=1, mine=0)])
    rows, names = stored(g)
    got = [(r.split(",")[8], r.split(",")[9], r.split(",")[10]) for r in rows]
    assert got == [("3", "2", "1"), ("4", "3", ""), ("8", "1", "2")], got
    assert names == [S5, S6], names
    no_names(" ".join(n for n in names if n not in (S5, S6)))
    assert ME not in names and ALT not in names


def test_secret_values_skipped():
    rt, ns, g = boot()
    item_search(rt, g, 13518, [
        irow(11, owners=[S5], auctionID="@SECRET"),
        irow(12, owners=[S5], buyoutAmount="@SECRET"),
        irow(13, owners=[S5], timeLeft="@SECRET"),
        irow(14, owners=["@SECRET", S6]),                   # a secret name is left out, the rest is kept
        irow(15, owners=[S5], quantity="@SECRET"),
        irow(16, owners=[S5], totalNumberOfOwners="@SECRET"),
        irow(17, owners=[S7], containsOwnerItem="@SECRET"),  # a secret flag reads as not ours
    ])
    commodity_search(rt, g, 2772, [crow(21, 5, "@SECRET", [S5]), crow(22, 5, 9, [S5], numOwnerItems="@SECRET")])
    rows, names = stored(g)
    got = [r.split(",")[8] for r in rows]
    assert got == ["14", "17", "22"], (got, rows)
    assert rows[0].endswith(",2,1") and names[0] == S6, (rows, names)   # owners: only the readable name; total as reported
    assert ns.Sellers.lastError is None, ns.Sellers.lastError


def test_dedup_window_and_reload_seed():
    rt, ns, g = boot()
    rows = [irow(31, 1, 1000, 3, [S5]), irow(32, 1, 1200, 3, [S6])]
    item_search(rt, g, 13518, rows)
    item_search(rt, g, 13518, rows)                            # Blizzard's UI refreshes: no doubles
    g.fire("ITEM_SEARCH_RESULTS_ADDED", rt.eval("{ itemID = 13518, itemLevel = 0 }"))
    assert len(stored(g)[0]) == 2
    item_search(rt, g, 13518, [irow(31, 1, 900, 3, [S5])])     # repriced (same auction, new unit): a new sighting
    assert len(stored(g)[0]) == 3
    commodity_search(rt, g, 2772, [crow(41, 100, 50, [S5])])
    commodity_search(rt, g, 2772, [crow(41, 60, 50, [S5])])     # partly bought: a new sighting
    assert len(stored(g)[0]) == 5
    # A /reload forgets the in-memory window; it is seeded again from the stored rows of the last hour
    ns.Sellers.ResetSession()
    ns.Sellers.Seed()
    item_search(rt, g, 13518, rows)
    assert len(stored(g)[0]) == 5
    g.server = SERVER + ns.Sellers.DEDUP                         # an hour on: seen again, recorded again
    item_search(rt, g, 13518, rows)
    assert len(stored(g)[0]) == 7
    assert stored(g)[0][-1].startswith("%d," % (SERVER + 3600))


def test_late_names_upgrade_the_row_and_diag_counts_shapes():
    """In game 12-02 every row had an empty owner list while the AH showed names: names that arrive on a later read
    rewrite the stored row in place; the diagnostic records owner-list shapes (counts only)."""
    rt, ns, g = boot()
    item_search(rt, g, 13518, [irow(51, 1, 1000, 3, [""], total=1), irow(52, 1, 1100, 3, [], total=2)])
    rows, names = stored(g)
    assert len(rows) == 2 and rows[0].endswith(",1,") and rows[1].endswith(",2,") and names == [], (rows, names)
    item_search(rt, g, 13518, [irow(51, 1, 1000, 3, [S5]), irow(52, 1, 1100, 3, [S6, S7])])
    rows, names = stored(g)
    assert len(rows) == 2 and rows[0].endswith(",1,1") and rows[1].endswith(",2,2;3"), rows
    assert names == [S5, S6, S7]
    caps = list(g.WuweiDB.sellers.diag.caps.values())
    assert caps[0].rows == 2 and caps[0].empty == 1 and caps[0].str == 0 and caps[0].total == 3
    assert caps[1].str == 3 and caps[1].upgraded == 2 and caps[1].added == 0
    item_search(rt, g, 13518, [irow(53, 1, 1200, 3, [], total=1)])   # saved without names, then a /reload
    ns.Sellers.ResetSession()
    ns.Sellers.Seed()
    item_search(rt, g, 13518, [irow(53, 1, 1200, 3, [S5])])
    assert stored(g)[0][-1].endswith(",1,1"), stored(g)[0]          # the stored row gained its name after the reload
    out = "\n".join(ns.Sellers.DebugLines().values())
    assert "names 0, empty 1" in out and "upgraded 2" in out
    no_names(out)


def test_keep_cap_drops_oldest():
    rt, ns, g = boot()
    ns.Sellers.KEEP = 5
    item_search(rt, g, 13518, [irow(100 + i, 1, 1000 + i, 3, [S5]) for i in range(8)])
    rows, _ = stored(g)
    assert [r.split(",")[8] for r in rows] == ["103", "104", "105", "106", "107"], rows
    ns.Sellers.KEEP = 30000


def test_prune_through_and_names_compaction():
    rt, ns, g = boot()
    g.WuweiDB.sellers = rt.eval("""{ v = 1, names = { "%s", "%s", "%s", "%s" }, rows = {
      "100,114,search,i,1,1,5,3,9001,2,1;2",
      "200,117,sweep,c,2,9,7,,9002,1,3",
      "300,117,search,c,2,9,7,,9003,2,4;2",
      "301,114,search,i,1,1,5,3,9004,0,",
      "garbage" }, lastSweep = { ts = 250, house = 117, done = 3, total = 9 } }""" % (S5, S6, S7, S8))
    ns.SELLERS = rt.eval("{ through = 200, items = { 2772 } }")
    dropped = ns.Sellers.Prune()
    rows, names = stored(g)
    assert dropped == 3 and rows == ["300,117,search,c,2,9,7,,9003,2,1;2", "301,114,search,i,1,1,5,3,9004,0,"], rows
    assert names == [S8, S6], names
    assert g.WuweiDB.sellers.lastSweep.done == 3                 # untouched
    # Without a stamp nothing is pruned; names are still compacted
    ns.SELLERS = None
    g.WuweiDB.sellers.names[3] = S7
    assert ns.Sellers.Prune() == 0 and stored(g)[1] == [S8, S6]
    # New sightings intern after the compacted names
    item_search(rt, g, 13518, [irow(9100, owners=[S7])])
    assert stored(g)[0][-1].endswith(",3") and stored(g)[1] == [S8, S6, S7]


def test_v1_store_migrates_item_units_back_to_per_unit():
    # P-028: v1 stored floor(buyoutAmount / quantity) for item rows; at load the units of item rows with qty > 1 are
    # multiplied back by qty. Commodity rows, qty-1 rows, bid-only rows and unparseable rows are left alone.
    rt, ns, g = boot()
    g.WuweiDB.sellers = rt.eval("""{ v = 1, names = { "%s" }, rows = {
      "500,117,search,i,6663,5,1999,3,7001,1,1",
      "501,117,sweep,i,250382,3,6666,2,7002,1,1",
      "502,117,search,i,8491,1,34900,3,7003,1,1",
      "503,117,search,i,8491,4,0,3,7004,0,",
      "504,114,search,c,2772,20,4100,,7005,1,1",
      "garbage" } }""" % S5)
    s = ns.Sellers.Store()
    assert s.v == 2
    rows = [s.rows[i] for i in range(1, len(s.rows) + 1)]
    assert rows == ["500,117,search,i,6663,5,9995,3,7001,1,1",
                    "501,117,sweep,i,250382,3,19998,2,7002,1,1",
                    "502,117,search,i,8491,1,34900,3,7003,1,1",
                    "503,117,search,i,8491,4,0,3,7004,0,",
                    "504,114,search,c,2772,20,4100,,7005,1,1",
                    "garbage"], rows
    assert ns.Sellers.Store().rows[1] == rows[0]          # migrated once: a second Store() leaves v2 rows alone


def sweep_list(rt, ns, ids):
    ns.SELLERS = rt.eval("{ through = 0, items = { %s } }" % ",".join(str(i) for i in ids))


def drive(g, ns, step=0.1, limit=40000, until=None):
    n = 0
    while ns.Sellers.Active() and n < limit:
        g.now += step
        ns.Sellers.Tick()
        n += 1
        if until and until():
            return
    assert not ns.Sellers.Active(), "sweep never ended"


def max_in_window(times, window=60.0):
    best, j = 0, 0
    for i in range(len(times)):
        while times[i] - times[j] >= window:
            j += 1
        best = max(best, i - j + 1)
    return best


def test_sweep_paced_through_the_shared_throttle():
    rt, ns, g = boot()
    ids = list(range(50001, 50101))                             # 100 placeholder items
    sweep_list(rt, ns, ids)
    for i in ids[:3]:
        g.IRES[i] = lua_rows(rt, [irow(i * 10, 1, 777, 2, [S5])])
    g.COMMOD[ids[3]] = True
    g.CRES[ids[3]] = lua_rows(rt, [crow(ids[3] * 10, 20, 33, [S6])])
    before = len(g.printed)
    assert ns.Sellers.Toggle() is True
    S = ns.Sellers
    free_min = [ns.Throttle.Free()]
    searched = []

    def watch():
        free_min[0] = min(free_min[0], ns.Throttle.Free())
        if len(g.sq) == 30 and not searched:                    # the player searches mid-sweep: a token is there
            searched.append(g.now)
            ok, how = ns.Panel.Search(13518)
            assert ok is True, how
        return False
    drive(g, ns, until=watch)
    sends = [q.t for q in g.sq.values()]
    swept = [int(q.id) for q in g.sq.values()]
    assert swept == ids, swept[:5]                              # each item once, in list order
    assert all(q.sep is True for q in g.sq.values())            # own auctions as separate rows
    assert max_in_window(sends) <= ns.Throttle.limit - S.RESERVE, max_in_window(sends)
    assert free_min[0] >= S.RESERVE, free_min
    assert all(b - a >= S.GAP - 1e-9 for a, b in zip(sends, sends[1:]))
    after = [t for t in sends if t > searched[0]][0]                 # the first send after the search
    assert after - searched[0] >= S.YIELD - 1e-9                # held back after the player's own search
    rows, _ = stored(g)
    assert [r.split(",")[2] for r in rows] == ["sweep"] * 4 and rows[3].split(",")[3] == "c", rows
    ls = g.WuweiDB.sellers.lastSweep
    assert (ls.house, ls.done, ls.total) == (114, 100, 100)
    o = printed(g, before)
    assert "Seller sweep started: 100 items at house 114." in o and "Seller sweep done at house 114: 100/100 items · 4 sightings" in o, o
    no_names(o)
    st.no_forbidden(g)


def test_sweep_waits_for_reply_or_timeout():
    rt, ns, g = boot()
    sweep_list(rt, ns, [60001, 60002, 60003])
    g.sqReply = "never"
    ns.Sellers.StartSweep()
    drive(g, ns)
    sends = [q.t for q in g.sq.values()]
    assert len(sends) == 3 and all(b - a >= ns.Sellers.TIMEOUT - 1e-9 for a, b in zip(sends, sends[1:])), sends
    assert ns.Sellers.sweep.timeouts == 3
    # A late reply to a skipped item is still a sighting, as "search"
    g.IRES[60001] = lua_rows(rt, [irow(1, owners=[S5])])
    st.search_event(rt, g, 60001)
    assert stored(g)[0][-1].split(",")[2] == "search"


def test_sweep_waits_for_key_info_and_resends_dropped_searches():
    """0.24.0 fix (first in-game sweep, 12-02: 102 of 144 unanswered): an item without cached AH key info waits
    KEYINFO_WAIT s for it (then is skipped as 'no key info'); a search the client drops is sent again, RETRIES times."""
    rt, ns, g = boot()
    sweep_list(rt, ns, [60101, 60102, 60103])
    rt.execute("""
      KI_POLLS = 0
      local orig = C_AuctionHouse.GetItemKeyInfo
      C_AuctionHouse.GetItemKeyInfo = function(key)
        if key.itemID == 60101 then KI_POLLS = KI_POLLS + 1; if KI_POLLS < 3 then return nil end end
        if key.itemID == 60102 then return nil end
        return orig(key)
      end""")
    g.sqReply = "never"
    ns.Sellers.StartSweep()
    drive(g, ns, until=lambda: len(g.sq) >= 1)
    assert [int(q.id) for q in g.sq.values()] == [60101]        # sent once its key info arrived
    g.fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")              # dropped: the same item goes out again
    drive(g, ns, until=lambda: len(g.sq) >= 2)
    assert [int(q.id) for q in g.sq.values()] == [60101, 60101]
    assert ns.Sellers.sweep.drops == 1
    drive(g, ns)
    ids = [int(q.id) for q in g.sq.values()]
    assert 60102 not in ids and ids[-1] == 60103, ids              # no key info: skipped without a send
    miss = g.WuweiDB.sellers.diag.miss
    assert miss[60102] == "no key info" and miss[60101] == "no answer" and miss[60103] == "no answer"
    assert g.WuweiDB.sellers.lastSweep.nokey == 1 and g.WuweiDB.sellers.lastSweep.drops == 1


def test_sweep_stops_on_close_and_resumes():
    rt, ns, g = boot()
    ids = list(range(70001, 70011))
    sweep_list(rt, ns, ids)
    ns.Sellers.Toggle()
    drive(g, ns, until=lambda: ns.Sellers.sweep.done >= 4)
    assert ns.Sellers.sweep.done == 4 and ns.Sellers.Active()
    g.fire("AUCTION_HOUSE_CLOSED")
    assert not ns.Sellers.Active() and g.WuweiDB.sellers.lastSweep.done == 4
    assert "Seller sweep paused at 4/10 (auction house closed)" in printed(g)
    n = len(g.sq)
    ns.Sellers.Tick()
    assert len(g.sq) == n                                       # nothing after close
    g.fire("AUCTION_HOUSE_SHOW")
    ns.Sellers.Toggle()
    assert "Seller sweep resumed at 4/10 (house 114)." in printed(g)
    assert int(g.sq[n + 1].id) == ids[4]
    ns.Sellers.Toggle()                                         # stop again (button)
    assert "Seller sweep stopped at 5/10" in printed(g)
    # After a /reload: the saved progress resumes the same-length list at the same house
    ns.Sellers.ResetSession()
    ns.Sellers.Toggle()
    assert int(g.sq[len(g.sq)].id) == ids[5], [int(q.id) for q in g.sq.values()]
    ns.Sellers.Toggle()
    # Another house, or another list: from the start
    ns.Sellers.ResetSession()
    g.WuweiDB.house = 117
    ns.Sellers.Toggle()
    assert int(g.sq[len(g.sq)].id) == ids[0]
    ns.Sellers.Toggle()
    g.WuweiDB.house = 114
    sweep_list(rt, ns, ids[:7])
    ns.Sellers.Toggle()
    assert int(g.sq[len(g.sq)].id) == ids[0]
    drive(g, ns)
    ns.Sellers.Toggle()                                         # a finished sweep starts over
    assert int(g.sq[len(g.sq)].id) == ids[0]


def test_sweep_and_steals_scan_and_item_pages():
    rt, ns, g = boot()
    sweep_list(rt, ns, [80001, 80002, 80003])
    ns.Steals.state.active = True
    before = len(g.printed)
    assert ns.Sellers.StartSweep() is False
    assert "a steals scan is running" in printed(g, before)
    ns.Steals.state.active = False
    assert ns.Sellers.StartSweep() is True
    n = len(g.sq)
    ns.Steals.state.active = True                               # a scan started during the sweep: the sweep waits
    for _ in range(30):
        g.now += 0.5
        ns.Sellers.Tick()
    assert len(g.sq) == n and ns.Sellers.sweep.paused == "steals scan"
    ns.Steals.state.active = False
    st.display_modes(rt, "ItemBuy")                              # D-069: a Blizzard item page is open
    for _ in range(30):
        g.now += 0.5
        ns.Sellers.Tick()
    assert len(g.sq) == n and ns.Sellers.sweep.paused == "item page open"
    ns.Panel.SetMode("steals")
    assert "sweep 1/3 (waiting: item page open)" in st.strip(ns.Panel.frame.steals.text), ns.Panel.frame.steals.text
    assert ns.Panel.frame.sweep.shown and ns.Panel.frame.sweep.text == "Stop sweep"
    st.display_modes(rt, "Buy")
    drive(g, ns)
    assert len(g.sq) == 3
    ns.Panel.Refresh()
    assert "sweep done 3/3" in st.strip(ns.Panel.frame.steals.text) and ns.Panel.frame.sweep.text == "Seller sweep"
    ns.Panel.SetMode("plays")
    assert not ns.Panel.frame.sweep.shown
    # Not at an AH, or a house that isn't ours: refused
    ns.Panel.SetMode("steals")
    g.WuweiDB.house = 111
    before = len(g.printed)
    assert ns.Sellers.StartSweep() is False and "isn't known" in printed(g, before)
    # The button starts it
    g.WuweiDB.house = 114
    ns.Panel.Refresh()
    ns.Panel.frame.sweep.scripts.OnClick()
    assert ns.Sellers.Active()
    ns.Panel.frame.sweep.scripts.OnClick()
    assert not ns.Sellers.Active()


def test_fallback_list_is_carry_and_wanted():
    rt, ns, g = boot()
    rt.execute("""return function(ns)
      ns.CARRY = { generated = "2026-11-09T06:00:00Z", items = { { id = 2772, buyMax = 100, qty = 1, ask = 900 }, { id = 3357, ask = 9 } } }
      ns.WANTED = { generated = "2026-11-09T06:00:00Z", items = { { id = 8485, set = 5 }, { id = 2772, set = 5 } } }
    end""")(ns)
    ns.SELLERS = None
    ids, src = ns.Sellers.List()
    assert [int(x) for x in ids.values()] == [2772, 3357, 8485] and src == "carry and wanted lists"
    sweep_list(rt, ns, [5, 6])
    ids, src = ns.Sellers.List()
    assert [int(x) for x in ids.values()] == [5, 6] and src == "seller list"


def test_slash_prints_counts_never_names():
    rt, ns, g = boot()
    item_search(rt, g, 13518, [irow(1, owners=[S5]), irow(2, owners=[S6, S7], total=4)])
    g.WuweiDB.house = 117
    commodity_search(rt, g, 2772, [crow(3, 5, 5, [S5])])
    g.WuweiDB.house = 114
    ns.SELLERS = rt.eval("{ through = %d, items = { 1, 2 } }" % (SERVER - 7200))
    before = len(g.printed)
    g.SlashCmdList.WUWEI("sellers")
    o = printed(g, before)
    assert "sellers: 3 sightings stored (114: 2 · 117: 1) · 3 distinct sellers" in o, o
    assert "sellers: no sweep yet" in o and "imported by the pipeline through 2h ago" in o
    assert "sweep list 2 items (seller list)" in o
    no_names(o)
    g.SlashCmdList.WUWEI("sellers sweep")
    drive(g, ns)
    before = len(g.printed)
    g.SlashCmdList.WUWEI("sellers")
    o = printed(g, before)
    assert "last sweep at house 114: 2/2 items, 0m ago" in o, o
    no_names(o)
    g.SlashCmdList.WUWEI("sellers bogus")
    assert "usage: /wuwei sellers [sweep | study | stop | debug]" in printed(g, before)
    g.SlashCmdList.WUWEI("help")
    assert "sellers [sweep|study|stop|debug]" in printed(g, before)
    no_names(printed(g))


def walk(t, path=""):
    """Every (path, string) in a Lua table, recursively."""
    out = []
    for k, v in t.items():
        p = "%s.%s" % (path, k)
        if isinstance(k, str):
            out.append((p + "#key", k))
        if hasattr(v, "items") and callable(getattr(v, "items", None)):
            out.extend(walk(v, p))
        elif isinstance(v, str):
            out.append((p, v))
    return out


def test_ledger_and_exports_carry_no_seller_data():
    rt, ns, g = boot()
    n0 = len(g.WuweiDB.ledger or {})
    item_search(rt, g, 13518, [irow(1, owners=[S5]), irow(2, owners=[S6])])
    commodity_search(rt, g, 2772, [crow(3, 5, 5, [S7, S8], total=2)])
    sweep_list(rt, ns, [13518, 2772])
    ns.Sellers.StartSweep()
    drive(g, ns)
    assert len(g.WuweiDB.ledger or {}) == n0                     # no ledger row from any of it
    strings = walk(g.WuweiDB, "WuweiDB")
    assert sum(1 for p, _ in strings if p.startswith("WuweiDB.sellers.names.")) == 4   # the walk sees the store
    assert sum(1 for p, _ in strings if p.startswith("WuweiDB.sellers.rows.")) == 3
    for path, s in strings:
        if any(t.lower() in s.lower() for t in ("Tokenfive", "Tokensix", "Tokenseven", "Tokeneight")):
            assert path.startswith("WuweiDB.sellers.names."), path
        if any(t.lower() in s.lower() for t in ("Tokenone", "Tokentwo")):
            assert path.startswith("WuweiDB.names."), path
    # The ledger summary and status print nothing of it either
    before = len(g.printed)
    g.SlashCmdList.WUWEI("ledger")
    g.SlashCmdList.WUWEI("status")
    no_names(printed(g, before))


def test_source_writes_and_sends():
    src = (ROOT / "Sellers.lua").read_text()
    lines = src.splitlines()
    code = "\n".join(l.split("--", 1)[0] for l in lines)
    for n, line in enumerate(lines, 1):
        c = line.split("--", 1)[0]
        assert not st.FORBIDDEN.search(c), f"Sellers.lua:{n}: {line.strip()}"
        for bad in (r"SetCVar", r"SetBinding", r"PickupAction", r"EditMacro", r"CreateMacro", r"SendChatMessage",
                    r"ReplicateItems", r"SendBrowseQuery\s*\(", r"SearchForItemKeys", r"\bQueryItem\s*\("):
            assert not re.search(bad, c), f"Sellers.lua:{n}: {bad}: {line.strip()}"
    # db writes: db.sellers only (the store), and nothing addresses WuweiDB directly
    assert set(re.findall(r"\bdb\.(\w+)\s*=", code)) <= {"sellers"}, set(re.findall(r"\bdb\.(\w+)\s*=", code))
    assert "WuweiDB" not in code
    assert not re.search(r"\bns\.db\.\w+\s*=", code)
    # Writes into the store go to its own fields
    assert set(re.findall(r"\bs\.(\w+)\s*=", code)) <= {"names", "rows", "lastSweep", "diag", "v", "study"}, set(re.findall(r"\bs\.(\w+)\s*=", code))
    # One SendSearchQuery call site, inside Sellers.Tick; event handlers (after `local H = {}`) never send
    calls = [n for n, l in enumerate(lines, 1) if re.search(r"SendSearchQuery\s*[,(]", l.split("--", 1)[0])]
    tick = next(i for i, l in enumerate(lines, 1) if l.startswith("function Sellers.Tick"))
    end = next(i for i, l in enumerate(lines, 1) if i > tick and l.startswith("end"))
    assert len(calls) == 1 and tick < calls[0] < end, calls
    h = next(i for i, l in enumerate(lines, 1) if l.startswith("local H = {}"))
    for n, line in enumerate(lines[h:], h + 1):
        c = line.split("--", 1)[0]
        assert not re.search(r"SendSearchQuery|Sellers\.Tick|StartSweep|Sellers\.Toggle", c), f"Sellers.lua:{n}: {line.strip()}"
    # Chat goes through Say with ns.L, and no message formats an owner name
    for n, line in enumerate(lines, 1):
        c = line.split("--", 1)[0]
        if re.search(r"\bSay\(", c) and not re.match(r"\s*local function Say", c):
            assert "L[" in c, f"Sellers.lua:{n}: message without ns.L"
    assert not re.search(r"\bprint\(", code.replace('print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg)', ""))
    # TOC: after everything it reads, before Core (which calls Sellers.Init)
    toc = p1.toc_files()
    assert toc.index("Sellers.lua") > max(toc.index(f) for f in ("MailLog.lua", "House.lua", "Panel.lua", "Steals.lua",
                                                                   "Wanted.lua", "Carry.lua", "Data/Carry.lua"))
    assert toc.index("Sellers.lua") < toc.index("Core.lua")
    assert re.search(r"^## Version: 0\.2[45]\.\d+$", (ROOT / "Wuwei_Forever.toc").read_text(), re.M)
    assert re.search(r"^## 0\.24\.0", (ROOT / "CHANGELOG.md").read_text(), re.M)


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
            print("ok", name)
    print("Wuwei D-105 harness: OK")


if __name__ == "__main__":
    main()
