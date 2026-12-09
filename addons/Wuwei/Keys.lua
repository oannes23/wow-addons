-- Keyboard sign-off flow: a play queue, a focus banner, and two key bindings (Bindings.xml): WUWEI_ACCEPT, WUWEI_SKIP.
-- Accept advances the current play by exactly ONE step per press (one key press = one server action):
--   BUY / SHUTTLE at the source house, commodities:  search -> StartCommoditiesPurchase -> (quote arrives) -> Confirm
--   SELL / SHUTTLE at the destination:               open Blizzard's sell flow (post helper shows fees); posting stays
--                                                    Blizzard's Post button (SPEC D-025)
-- Safety (SPEC D-022): the HasRestrictions purchase calls live ONLY in the PRESS-PATH block below, are reachable only
-- from Keys.Accept / Keys.Skip (called by the binding handlers), and a runtime gate refuses them outside a press and
-- after the first one in a press. Event handlers only read state and update the banner. tools/luatest/wuwei_keys_test.py
-- greps for all of this.
local _, ns = ...
local L = ns.L

local format, min, ipairs, floor = string.format, math.min, ipairs, math.floor
local GetTime = GetTime

local Keys = {}
ns.Keys = Keys

Keys.DEFAULTS = { WUWEI_ACCEPT = "]", WUWEI_SKIP = "[", WUWEI_SNIPE = "\\" } -- offered by `/wuwei keys default`, never forced (D-023)
Keys.PURCHASE_WAIT = 10 -- s: Skip refuses to move on while a sent purchase has had less than this to answer (D-031)
Keys.SEARCH_RETRY = 5 -- s: a search that never produced COMMODITY_SEARCH_RESULTS_UPDATED may be re-sent after this

-- phase: idle -> searching -> ready -> quoting -> quoted -> purchasing -> idle
local S = { queue = {}, idx = 1, phase = "idle" }
Keys.state = S

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

----------------------------------------------------------------------------------------------------
-- Queue
----------------------------------------------------------------------------------------------------
local ACTIONABLE = { BUY = true, SELL = true, SHUTTLE = true }
Keys.HOUSE_RECHECK = 1.5 -- s after AUCTION_HOUSE_SHOW (D-080)
-- CARRY plays (Carry.lua, D-073) lead the queue: the smuggle list, bought at each line's `from` house, posted at its `to` (D-079).

-- "buy" (search/quote/confirm) or "sell" (open the sell flow). SHUTTLE buys at the source, sells at the destination.
function Keys.Mode(play, house)
  local sig = play.item.signal
  if sig == "BUY" then return "buy" end
  if sig == "SELL" then return "sell" end
  if sig == "REPOST" then return "repost" end -- D-090
  if sig == "CARRY" and play.item.mode then return play.item.mode end -- per route and house (D-079)
  if sig == "SHUTTLE" or sig == "CARRY" then return (house == ns.Plan.BLACKWATER) and "sell" or "buy" end
end

-- Bag count (bags only: the bank can't be posted from), or nil when the API is missing (D-080).
local function Held(id)
  local CI = C_Item
  if not (CI and CI.GetItemCount) then return nil end
  local ok, n = pcall(CI.GetItemCount, id, false)
  return ok and type(n) == "number" and n or nil
end

-- D-113: a sell play for an item a quest still needs is never queued.
local function QuestNeeds(p, house) return Keys.Mode(p, house) == "sell" and ns.Polestar.Needed(p.id) end

-- D-080: sells only while you hold the item; carry buys until your bags hold their qty. Sells first, then buys.
-- Returns the play to queue (a carry buy is copied with its cap lowered to what's left), or nil.
local function Gate(p, house)
  if p.item and p.item.signal == "REPOST" then return p, "repost" end -- D-090: the auction, not the bags, gates it
  local mode, held = Keys.Mode(p, house), Held(p.id)
  if QuestNeeds(p, house) then return nil, mode end
  if held == nil then return p, mode end
  if mode == "sell" then return held > 0 and p or nil, mode end
  local it = p.item
  if it.signal == "CARRY" and it.qtyCap then
    local got = ns.Carry.Acquired and ns.Carry.Acquired(p.id) or 0 -- D-083: bought by any bank alt, maybe mailed on
    local left = it.qtyCap - math.max(held, got)
    if left <= 0 then return nil, mode end
    if left < it.qtyCap then
      local item = {}
      for k, v in pairs(it) do item[k] = v end
      item.qtyCap = left
      return { id = p.id, gain = p.gain, item = item }, mode
    end
  end
  return p, mode
end

-- D-087: the daily plan's BUY rows (strategy B, endgame accumulation) join the queue only with plan buys on
-- (WuweiDB.planBuys, default off); the carry list is the curated buy list. Plan SELL and SHUTTLE rows are unchanged.
function Keys.PlanPlay(p)
  local sig = p.item and p.item.signal
  if not ACTIONABLE[sig] then return false end
  if sig == "BUY" and not (ns.db and ns.db.planBuys) then return false end
  return true
end

function Keys.Rebuild()
  local house = ns.House.Detect()
  if ns.Role and not ns.Role.Trading() then -- D-081: trading runs on the bank alt; the snipe key still works here
    S.queue, S.house, S.idx = {}, house, 1
    Keys.Reset()
    return
  end
  local oldIdx = S.idx or 1
  local keepID = S.queue[S.idx] and S.queue[S.idx].id
  local sells, buys = {}, {}
  local reposts = (ns.Repost and ns.Repost.Plays(house)) or {} -- D-090: undercut auctions of ours, at the head
  local carried = {}
  local function Add(p)
    local g, mode = Gate(p, house)
    if g then local t = mode == "sell" and sells or buys t[#t + 1] = g end
  end
  for _, p in ipairs(ns.Carry and ns.Carry.Plays(house) or {}) do carried[p.id] = true Add(p) end
  for _, p in ipairs(ns.Plan.Plays(house)) do
    if Keys.PlanPlay(p) and not carried[p.id] then Add(p) end
  end
  local q = {}
  for _, p in ipairs(reposts) do q[#q + 1] = p end
  for _, p in ipairs(sells) do q[#q + 1] = p end
  for _, p in ipairs(buys) do q[#q + 1] = p end
  if Held(0) == nil then -- no bag API: the plan order as before (sells weren't gated, so don't reorder them)
    q = {}
    for _, p in ipairs(reposts) do q[#q + 1] = p end
    for _, p in ipairs(ns.Carry and ns.Carry.Plays(house) or {}) do
      if not QuestNeeds(p, house) then q[#q + 1] = p end
    end
    for _, p in ipairs(ns.Plan.Plays(house)) do
      if Keys.PlanPlay(p) and not carried[p.id] and not QuestNeeds(p, house) then q[#q + 1] = p end
    end
  end
  S.queue, S.house, S.idx = q, house, 1
  local kept = false
  for i, p in ipairs(q) do if p.id == keepID then S.idx, kept = i, true end end
  if not kept then
    if keepID and #q > 0 then S.idx = math.min(oldIdx, #q) end -- the current play dropped: the next one moves up
    Keys.Reset()
  end
end

-- Mid-purchase or with a quote pending, the queue must not move (D-031/D-080).
local function Busy() return S.phase == "purchasing" or S.phase == "quoting" or S.phase == "quoted" end

local function Current()
  if #S.queue == 0 then Keys.Rebuild() end
  return S.queue[S.idx]
end

function Keys.Reset()
  S.phase, S.qty, S.unit, S.total, S.searchAt, S.note, S.purchasingAt = "idle", nil, nil, nil, nil, nil, nil
  S.offer = nil
end

local function AHOpen()
  local ahf = _G.AuctionHouseFrame
  return ahf and ahf:IsShown() and ahf or nil
end

-- true commodity, false gear (item endpoint), nil unknown (item key not cached yet).
local function IsCommodity(id)
  local info = C_AuctionHouse.GetItemKeyInfo(C_AuctionHouse.MakeItemKey(id))
  if not info then return nil end
  return info.isCommodity and true or false
end

-- Units listed at or below `limit` (copper per unit), across the cached commodity search results.
local function Available(id, limit)
  local avail = 0
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(id) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
    if r and r.unitPrice <= limit then avail = avail + r.quantity end
  end
  return avail
end

local function ItemName(id)
  return C_Item.GetItemNameByID(id) or ("item:" .. id)
end

----------------------------------------------------------------------------------------------------
-- Banner
----------------------------------------------------------------------------------------------------
local Banner = {}
Keys.Banner = Banner

-- Pure: the two banner lines for the current state.
function Keys.BannerText()
  if Keys.snipe and Keys.snipe.id then return Keys.SnipeBanner() end
  local Plan = ns.Plan
  local play = S.queue[S.idx]
  if not play then
    if ns.Role and not ns.Role.Trading() then
      return L["Wuwei keys: trading runs on the bank alt."], L["Snipe key works here (/wuwei snipe <item>)."]
    end
    return L["Wuwei keys: no actionable plays for this house."], ""
  end
  local it, house = play.item, S.house
  local mode = Keys.Mode(play, house)
  local n = #S.queue
  -- A sell line counts what's in your bags (its qtyCap is the buy side's quantity: "×0" on a line bought out).
  local held = mode == "sell" and Held(play.id) or nil
  local count = held and format(L[" ×%d in bags"], held) or (it.qtyCap and (" ×" .. it.qtyCap) or "")
  local head = format("[%d/%d] %s %s%s · %s", S.idx, n, Plan.Colorize(it.signal, it.signal), ItemName(play.id),
    count, Plan.Rule(it, house))
  if it.signal == "REPOST" then head = format("[%d/%d] %s %s · %s", S.idx, n, Plan.Colorize("REPOST", "REPOST"),
    ItemName(play.id), Plan.Rule(it, house)) end
  local skip = format(L["Skip: next (%d/%d)"], S.idx % n + 1, n)
  local step
  if mode == "repost" then
    step = S.offer or (S.phase == "searching" and L["Searching... (Accept re-sends after a few seconds)"])
      or L["Accept: check the live floor (a search), then it says what to cancel and post"]
  elseif mode == "sell" then
    step = format(L["Accept: open the sell flow (post with Blizzard's Post button, sell ≥ %s)"], Plan.Money(it.sellMin))
  elseif S.gear then
    step = it.buyMax and format(L["Gear: Blizzard's list is open; click Buyout on a listing ≤ %s (Accept searches again)"],
      Plan.Money(it.buyMax)) or L["Gear: click in Blizzard UI (keyboard buy supports commodities only)"]
  elseif not it.buyMax then
    step = L["No buy limit in the plan; nothing to accept"]
  elseif S.phase == "idle" then
    step = L["Accept: search"]
  elseif S.phase == "searching" then
    step = L["Searching... (Accept re-sends after a few seconds)"]
  elseif S.phase == "ready" then
    local avail = Available(play.id, it.buyMax)
    if avail > 0 then
      step = format(L["Accept: buy up to %d at ≤ %s"], min(it.qtyCap or avail, avail), Plan.Money(it.buyMax))
    else
      step = format(L["Nothing listed at ≤ %s; Accept searches again"], Plan.Money(it.buyMax))
    end
  elseif S.phase == "quoting" then
    step = L["Waiting for the price quote..."]
  elseif S.phase == "quoted" then
    if S.unit and S.unit <= it.buyMax and S.total <= it.buyMax * S.qty then
      step = format(L["Accept: CONFIRM %d for %s (%s each, ≤ %s)"], S.qty, Plan.Money(S.total), Plan.Money(S.unit),
        Plan.Money(it.buyMax))
    else
      step = format(L["Quote %s each is over ≤ %s: Accept cancels"], Plan.Money(S.unit or 0), Plan.Money(it.buyMax))
    end
  else -- purchasing
    step = L["Purchase sent; waiting for the server..."]
  end
  return head, step .. " · " .. skip .. (S.note and ("\n" .. S.note) or "")
end

local function BuildBanner()
  local f = CreateFrame("Frame", "WuweiKeysFrame", UIParent)
  f:SetSize(520, 54)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.85)
  f.head = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.head:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -6)
  f.step = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.step:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -22)
  f.step:SetWidth(504)
  -- D-092: the snipe rate gauge: our searches in the last 60 s against the throttle limit, and the session line
  f.gauge = CreateFrame("StatusBar", nil, f)
  f.gauge:SetSize(300, 10)
  f.gauge:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 8, 20)
  f.gauge:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  f.gauge:SetMinMaxValues(0, ns.Throttle and ns.Throttle.limit or 90)
  f.gaugeBG = f.gauge:CreateTexture(nil, "BACKGROUND")
  f.gaugeBG:SetAllPoints()
  f.gaugeBG:SetColorTexture(0.2, 0.2, 0.2, 0.8)
  f.gaugeText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.gaugeText:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 316, 18)
  f.session = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.session:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 8, 6)
  f.session:SetWidth(504)
  f.gauge:Hide()
  -- 1 s ticker while shown (the banner is shown only with the AH open): idle close, peak, redraw. Reads only.
  local acc = 0
  f:SetScript("OnUpdate", function(_, elapsed)
    acc = acc + (elapsed or 0)
    if acc < 1 then return end
    acc = 0
    if Keys.snipe and Keys.snipe.id then ns.SnipeLog.Tick() Banner.Refresh() end
  end)
  f:Hide()
  return f
end

function Banner.Refresh()
  local f = Banner.frame
  if not (f and f:IsShown()) then return end
  local head, step = Keys.BannerText()
  f.head:SetText(head)
  f.step:SetText(step)
  local Tele = ns.SnipeLog
  if Keys.snipe and Keys.snipe.id and f.gauge then -- D-092
    local used, limit = Tele.Used(), Tele.Limit()
    local c = Tele.RGB[Tele.Level(used)]
    f:SetSize(520, 84)
    f.gauge:SetValue(used)
    f.gauge:SetStatusBarColor(c[1], c[2], c[3])
    f.gauge:Show()
    f.gaugeText:SetText(format(L["%d/%d searches/min"], used, limit))
    f.session:SetText(Tele.Current() and Tele.SessionLine() or "")
  elseif f.gauge then
    f:SetSize(520, 54)
    f.gauge:Hide()
    f.gaugeText:SetText("")
    f.session:SetText("")
  end
end

function Banner.Show()
  if not (ns.db and ns.db.enabled and ns.db.keys ~= false) then return end
  local ahf = _G.AuctionHouseFrame
  if not ahf then return end
  if not Banner.frame then Banner.frame = BuildBanner() end
  local f = Banner.frame
  f:ClearAllPoints()
  local panel = ns.Panel.frame
  if panel then f:SetPoint("BOTTOMLEFT", panel, "TOPLEFT", 0, 4) else f:SetPoint("TOPLEFT", ahf, "TOPRIGHT", 4, 0) end
  f:Show()
  Banner.Refresh()
  if ns.Suggest and ns.Suggest.Replace then ns.Suggest.Replace() end -- D-116: Suggested keeps clear of the banner
end

function Banner.Hide() if Banner.frame then Banner.frame:Hide() end end

----------------------------------------------------------------------------------------------------
-- PRESS-PATH: the only code in the addon allowed to call purchase APIs. BEGIN
-- Runtime gate: S.pressing is true only while Keys.Accept / Keys.Skip run; S.used allows one gated call per press.
----------------------------------------------------------------------------------------------------
local function Gate()
  if not S.pressing then error("Wuwei: purchase API outside a key press") end
  if S.used then error("Wuwei: second purchase API call in one key press") end
  S.used = true
end

local function StartQuote(id, qty) Gate() C_AuctionHouse.StartCommoditiesPurchase(id, qty) end
local function ConfirmQuote(id, qty) Gate() C_AuctionHouse.ConfirmCommoditiesPurchase(id, qty) end
local function CancelQuote() Gate() C_AuctionHouse.CancelCommoditiesPurchase() end
-- PRESS-PATH END

-- One press = at most one gated call. Never reached from events.
local function Press(fn, ...)
  S.pressing, S.used = true, false
  local ok, err = pcall(fn, ...)
  S.pressing = false
  if not ok then -- e.g. the gate refused: drop any half-made state so the next press starts clean
    Keys.Reset()
    ns.Ledger.EndBuy()
    Say(L["error: "] .. tostring(err))
  end
  Banner.Refresh()
end

----------------------------------------------------------------------------------------------------
-- Accept: one step
----------------------------------------------------------------------------------------------------
local function OpenSell(play)
  local ahf = _G.AuctionHouseFrame
  local it = play.item
  -- Select the first matching stack from the bags so Blizzard's sell frame (and our post helper) show it. Posting
  -- stays Blizzard's Post button: no PostCommodity/PostItem call exists in this addon.
  if ns.db.keysSellSelect == true and ahf.SetPostItem then -- opt-in until the taint check (checklist) passes in game
    for bag = 0, NUM_TOTAL_EQUIPPED_BAG_SLOTS or 4 do
      for slot = 1, C_Container.GetContainerNumSlots(bag) do
        if C_Container.GetContainerItemID(bag, slot) == play.id then
          local ok = pcall(ahf.SetPostItem, ahf, ItemLocation:CreateFromBagAndSlot(bag, slot))
          Say(format(L["%s: sell flow opened. Floor ≥ %s; press Accept to set the carry price, then use Blizzard's Post button."],
            ItemName(play.id), ns.Plan.Money(it.sellMin)))
          if not ok then Say(L["Could not select the item automatically; pick it in the Sell tab."]) end
          return
        end
      end
    end
    Say(format(L["No %s in your bags."], ItemName(play.id)))
    return
  end
  Say(format(L["Open the Sell tab and pick %s (floor ≥ %s)."], ItemName(play.id), ns.Plan.Money(it.sellMin)))
end

local function DoSearch(play)
  local ok, how = ns.Panel.Search(play.id)
  if not ok then
    if how ~= "throttled" then Say(L["Search not sent: "] .. tostring(how)) end
    return
  end
  if how ~= "itemkey" then
    Say(L["Item data was not cached, so only a name search ran. Press Accept again."])
    return
  end
  S.phase, S.searchAt, S.note = "searching", GetTime(), nil
end

local function DoStart(play)
  local it = play.item
  local avail = Available(play.id, it.buyMax)
  if avail <= 0 then
    S.phase = "idle"
    Say(format(L["Nothing listed at ≤ %s for %s; not starting a purchase."], ns.Plan.Money(it.buyMax), ItemName(play.id)))
    return
  end
  local qty = min(it.qtyCap or avail, avail)
  ns.Ledger.BeginBuy(play.id, qty) -- direct API call bypasses Blizzard's frame method the ledger hooks (D-024)
  S.qty, S.unit, S.total, S.phase = qty, nil, nil, "quoting"
  StartQuote(play.id, qty)
end

local function DoQuoted(play)
  local it = play.item
  local left = C_AuctionHouse.GetQuoteDurationRemaining()
  if not left or left <= 0 then
    Say(L["Quote expired; requesting a new one."])
    ns.Ledger.EndBuy()
    return DoStart(play) -- restart from step 2 (one purchase call this press)
  end
  if S.unit and S.unit <= it.buyMax and S.total <= it.buyMax * S.qty then
    S.phase, S.purchasingAt = "purchasing", GetTime()
    ConfirmQuote(play.id, S.qty)
    Say(format(L["Confirming %d × %s for %s."], S.qty, ItemName(play.id), ns.Plan.Money(S.total)))
  else
    local unit = S.unit or 0
    CancelQuote()
    ns.Ledger.EndBuy()
    Keys.Reset()
    Say(format(L["Cancelled: quote %s each exceeds your limit %s."], ns.Plan.Money(unit), ns.Plan.Money(it.buyMax)))
  end
end

-- D-090: one repost entry. idle: search; ready: judge live and either say what to cancel and post, or drop the entry.
-- Nothing here cancels or posts (CancelAuction and Post* are HasRestrictions; the player clicks Blizzard's buttons).
local function DropRepost(play)
  ns.Repost.Skip(play.item.repost.auction)
  Keys.Rebuild()
end

local function AcceptRepost(play)
  local e = play.item.repost
  if S.phase == "idle" then
    if IsCommodity(play.id) == false then return DropRepost(play) end -- gear: no commodity floor to read
    return DoSearch(play)
  elseif S.phase == "searching" then
    if S.searchAt and GetTime() - S.searchAt > Keys.SEARCH_RETRY then return DoSearch(play) end
    Say(L["Still searching; wait for the results."])
    return
  end
  local live = ns.Carry.Live(nil, true, play.id, nil)
  local r = ns.Repost.Judge(e, ns.Repost.Owned(e.auction), { floor = live.ready and live.lowest or nil,
    cancel = ns.Repost.CancelCost(e.auction) }, ns.Carry.CutAt(e.house))
  if r.action == "skip" then return DropRepost(play) end -- stale: silent
  local Money = ns.Plan.Money
  if r.action == "guard" then
    Say(format(L["Repost %s not offered: deposit %s + cancel cost %s is over 10%% of the gain %s (rule 11)."],
      ItemName(play.id), Money(e.deposit), r.cancelKnown and Money(r.cost - e.deposit) or "?", Money(floor(r.gain))))
    return DropRepost(play)
  end
  S.offer = format(L["Cancel it in Blizzard's Auctions tab, then post at %s"], Money(r.price))
  Say(format(L["Repost %s: cancel your auction in Blizzard's Auctions tab (cancel cost %s, deposit %s), then post at %s."],
    ItemName(play.id), r.cancelKnown and Money(r.cost - e.deposit) or "?", Money(e.deposit), Money(r.price)))
end

local function AcceptImpl()
  if not AHOpen() then Say(L["Open the auction house first."]) return end
  if ns.Post and ns.Post.KeyPress() then return end -- D-101: an item in the Sell tab: Accept sets its carry price
  if Keys.snipe.phase ~= "idle" then Say(L["A snipe is in progress; press the snipe key to finish it."]) return end
  local play = Current()
  if not play then
    Say((ns.Role and not ns.Role.Trading()) and L["Trading runs on the bank alt; the snipe key works here."]
      or L["No actionable plays for this house."])
    return
  end
  local it = play.item
  if Keys.Mode(play, S.house) == "repost" then return AcceptRepost(play) end -- D-090: checks and prices only
  if Keys.Mode(play, S.house) == "sell" then return OpenSell(play) end
  if not it.buyMax then Say(L["No buy limit in the plan; nothing to accept"]) return end
  if S.phase == "idle" then
    if IsCommodity(play.id) == false then
      -- Gear (item endpoint): Accept opens Blizzard's buy list for it (a search, not a purchase: D-073); you click
      -- Buyout on a listing at or under the limit. Each further press searches again.
      S.gear = true
      local ok, how = ns.Panel.Search(play.id)
      if not ok and how ~= "throttled" then Say(L["Search not sent: "] .. tostring(how)) end
      return
    end
    S.gear = nil
    return DoSearch(play)
  elseif S.phase == "searching" then
    if S.searchAt and GetTime() - S.searchAt > Keys.SEARCH_RETRY then return DoSearch(play) end
    Say(L["Still searching; wait for the results."])
  elseif S.phase == "ready" then
    return DoStart(play)
  elseif S.phase == "quoting" then
    Say(L["Waiting for the price quote."])
  elseif S.phase == "quoted" then
    return DoQuoted(play)
  else
    Say(L["Purchase already sent; waiting for the server."])
  end
end

local function SkipImpl()
  -- A purchase is in flight: moving on could let the next buy's BeginBuy overwrite the ledger context before this
  -- one's COMMODITY_PURCHASE_SUCCEEDED arrives. Wait for the server, up to PURCHASE_WAIT. D-031.
  if S.phase == "purchasing" and S.purchasingAt and GetTime() - S.purchasingAt < Keys.PURCHASE_WAIT then
    Say(L["Purchase sent; waiting for the server before skipping."])
    return
  end
  local n = #S.queue
  if n == 0 then Keys.Rebuild() n = #S.queue end
  if S.phase == "quoting" or S.phase == "quoted" then
    CancelQuote()
    Say(L["Skipped: pending quote cancelled."])
  end
  -- A purchase already sent still completes on the server: keep its ledger context so SUCCEEDED records the buy.
  if S.phase ~= "purchasing" then ns.Ledger.EndBuy() end
  Keys.Reset()
  S.gear = nil
  if n > 0 then S.idx = S.idx % n + 1 end
end

-- D-086: at an open mailbox's Send Mail tab the same two keys drive the mail hand-off instead.
function Keys.Accept()
  if ns.MailHand and ns.MailHand.Active() then return ns.MailHand.Accept() end
  Press(AcceptImpl)
end
function Keys.Skip()
  if ns.MailHand and ns.MailHand.Active() then return ns.MailHand.Skip() end
  Press(SkipImpl)
end

-- The names Bindings.xml calls (SPEC D-023: the only addon-specific globals besides the compartment function).
function Wuwei_Accept() Keys.Accept() end
function Wuwei_Skip() Keys.Skip() end

----------------------------------------------------------------------------------------------------
-- Snipe (SPEC D-074): one bound key (WUWEI_SNIPE), mashed, on one commodity set with `/wuwei snipe <item>`.
-- A press with fresh results holding units under the snipe price starts a quote for exactly those units; a press while
-- a quote is held confirms it if the total is still under qty x snipe price, else cancels (someone took the cheap
-- stacks first). Any other press refreshes the search. One server action per press, through the same gated wrappers.
-- The snipe price comes from the live book: wall = the unit price at depth max(WALL_MIN, WALL_SHARE x units listed);
-- max = min(DISCOUNT x wall, (wall x (1 - cut) - expected deposit loss) / (1 + MARGIN)), refused when the wall is over
-- INFLATED x the 7-day sales in Data/Prices.lua (an inflated wall makes everything look cheap). The deposit is refunded
-- on a sale, so only its expected loss counts: an 8 h relist's deposit x the chance it expires, from days of supply
-- (D-076; 0.14.0 charged the whole 24 h deposit, which put Silk Cloth's snipe price at 86c against a 2s market).
-- `/wuwei snipe <item> <price>` sets the snipe price by hand instead.
-- Vendor floor (D-077): units under the item's vendor price (ItemSparse) are a profit with no relist at all, so the snipe
-- price is never under vendor - 1c, and the inflation guard and a hand-set price don't stop those units.
----------------------------------------------------------------------------------------------------
Keys.SNIPE = { WALL_MIN = 100, WALL_SHARE = 0.10, DISCOUNT = 0.80, MARGIN = 0.10, INFLATED = 1.2, FRESH = 2,
  RETRY = 3, QUOTE_WAIT = 4, GOLD = 200000, LOG = 5000, RELIST_HOURS = 8 }

-- Chance an 8 h relist at the wall expires, from days of supply (units listed / units sold per day). [INFER] shape;
-- our own faction-house sell-through is 66 % overall (invoices to 11-28), floor-priced deep commodities sell faster.
function Keys.SnipeExpiry(listed, perDay)
  if not (perDay and perDay > 0) then return 0.5 end
  local days = listed / perDay
  return days <= 1 and 0.1 or (days <= 3 and 0.3 or 0.5)
end
local SN = { phase = "idle" }
Keys.snipe = SN

-- Pure. results = { {unitPrice, quantity, numOwnerItems}, ... } sorted cheapest first; o = { cut, depUnit (an 8 h
-- relist's deposit per unit), perDay, sells, n, fixed (a hand-set snipe price), vendor (true vendor price) }.
-- Returns { wall, max, avail, cost, listed, inflated, fixed, vendorMax, vendorUnits } or nil when the book is empty.
function Keys.SnipeJudge(results, o)
  local C, listed = Keys.SNIPE, 0
  for _, r in ipairs(results) do listed = listed + math.max(0, (r.quantity or 0) - (r.numOwnerItems or 0)) end
  if listed == 0 then return nil end
  local depth, cum, wall = math.min(listed, math.max(C.WALL_MIN, math.floor(C.WALL_SHARE * listed))), 0, nil
  for _, r in ipairs(results) do
    cum = cum + math.max(0, (r.quantity or 0) - (r.numOwnerItems or 0))
    if cum >= depth then wall = r.unitPrice break end
  end
  wall = wall or results[#results].unitPrice
  local depLoss = (o.depUnit or 0) * Keys.SnipeExpiry(listed, o.perDay)
  local mx = math.floor(math.min(C.DISCOUNT * wall, (wall * (1 - (o.cut or 0.05)) - depLoss) / (1 + C.MARGIN)))
  local j = { wall = wall, max = mx, avail = 0, cost = 0, listed = listed }
  if o.fixed then
    j.max, j.fixed = o.fixed, true -- your price: no inflation guard either (you've looked at the market)
  elseif o.sells and (o.n or 0) >= 5 and wall > C.INFLATED * o.sells then j.inflated, j.max = true, 0 end
  if o.vendor and o.vendor > 1 then
    j.vendorMax = o.vendor - 1
    if j.vendorMax > j.max then j.max = j.vendorMax end
  end
  if j.inflated and not j.vendorMax then j.max = mx return j end -- the banner still shows what it would have been
  j.vendorUnits = 0
  for _, r in ipairs(results) do
    if r.unitPrice > j.max then break end
    local q = math.max(0, (r.quantity or 0) - (r.numOwnerItems or 0))
    j.avail, j.cost = j.avail + q, j.cost + q * r.unitPrice
    if j.vendorMax and r.unitPrice <= j.vendorMax then j.vendorUnits = j.vendorUnits + q end
  end
  return j
end

local function SnipeResults(id)
  local out = {}
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(id) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
    if r then out[#out + 1] = { unitPrice = r.unitPrice, quantity = r.quantity, numOwnerItems = r.numOwnerItems or 0 } end
  end
  table.sort(out, function(a, b) return a.unitPrice < b.unitPrice end)
  return out
end

function Keys.SnipeLive()
  if not SN.id then return nil end
  local house = ns.House.Detect()
  local dec = ns.Prices and ns.Prices.Decode(SN.id)
  local d = dec and house and dec[house]
  local sell = ns.Vendor and ns.Vendor.SellPrice(SN.id) or 0
  return Keys.SnipeJudge(SnipeResults(SN.id), { cut = (ns.Post.Cut(house)),
    depUnit = sell * ns.Post.DepositRate(house) * Keys.SNIPE.RELIST_HOURS, perDay = d and d.perDay10 and d.perDay10 / 10,
    sells = d and d.sells, n = d and d.n, fixed = SN.fixed, vendor = ns.Vendor and ns.Vendor.TrueSell(SN.id) })
end

function Keys.SnipeReset()
  SN.phase, SN.qty, SN.unit, SN.total, SN.max, SN.searchAt, SN.readyAt, SN.quoteAt, SN.purchasingAt =
    "idle", nil, nil, nil, nil, nil, nil, nil, nil
end

-- D-094: the wall (the snipe judge's reference price) for an item whose commodity book is already loaded, else nil.
-- Reads the cached results only: no search.
function Keys.KnownWall(id)
  local ok, results = pcall(SnipeResults, id)
  if not (ok and type(results) == "table" and #results > 0) then return nil end
  local j = Keys.SnipeJudge(results, { cut = 0.05 })
  return j and j.wall or nil
end

function Keys.SnipeSet(id, fixed)
  Keys.SnipeReset()
  if SN.id ~= id then ns.SnipeLog.Close() end -- D-092: a change of item (or snipe off) ends the session
  SN.id, SN.fixed = id, fixed
  if ns.Panel and ns.Panel.Refresh then ns.Panel.Refresh() end -- D-094: the Snipes tab highlights the target
end

-- "1s60" (1s 60c), "2g50" (2g 50s), "1s 56c", "2g", "156" (copper) -> copper, or nil. Trailing digits without a
-- unit take the unit below the last one written.
local MONEY_UNIT, MONEY_NEXT = { g = 10000, s = 100, c = 1 }, { g = "s", s = "c" }
function Keys.ParseMoney(t)
  if type(t) ~= "string" then return nil end
  t = t:lower():gsub("%s+", "")
  if t == "" then return nil end
  if t:match("^%d+$") then return tonumber(t) end
  local total, last, pos = 0, nil, 1
  while pos <= #t do
    local n, u, e = t:match("^(%d+)([gsc]?)()", pos)
    if not n then return nil end
    if u == "" then
      u = last and MONEY_NEXT[last]
      if not u or e <= #t then return nil end
    end
    total, last, pos = total + tonumber(n) * MONEY_UNIT[u], u, e
  end
  return total
end

local function SnipeImpl()
  local Tele = ns.SnipeLog
  Tele.Press(SN.id) -- D-092: every press counts, whatever it does
  local function Wait(phase) Tele.Event("wait", SN.id, { phase = phase }) end
  if not AHOpen() then Wait("blocked") Say(L["Open the auction house first."]) return end
  if not SN.id then Say(L["No snipe item: /wuwei snipe <item link or id>"]) return end
  if S.phase ~= "idle" then Wait("blocked") Say(L["A play purchase is in progress; finish or Skip it first."]) return end
  local now = GetTime()
  if SN.phase == "purchasing" then
    if now - (SN.purchasingAt or 0) < Keys.PURCHASE_WAIT then Wait("purchasing") Say(L["Purchase sent; waiting for the server."]) return end
    Keys.SnipeReset()
  end
  if SN.phase == "quoting" then
    if now - (SN.quoteAt or 0) < Keys.SNIPE.QUOTE_WAIT then Wait("quoting") Say(L["Waiting for the price quote."]) return end
    CancelQuote() -- no quote came back in time: drop it so the next press starts clean
    ns.Ledger.EndBuy()
    Tele.Event("timeout", SN.id, { qty = SN.qty })
    Keys.SnipeReset()
    return
  end
  if SN.phase == "quoted" then
    if SN.unit and SN.total and SN.total <= SN.max * SN.qty then
      SN.phase, SN.purchasingAt = "purchasing", now
      ConfirmQuote(SN.id, SN.qty)
      Tele.Event("confirm", SN.id, { qty = SN.qty, total = SN.total })
      Say(format(L["Snipe: confirming %d × %s for %s."], SN.qty, ItemName(SN.id), ns.Plan.Money(SN.total)))
    else
      CancelQuote()
      ns.Ledger.EndBuy()
      Tele.Event("miss", SN.id, { qty = SN.qty, unit = SN.unit, max = SN.max })
      Say(format(L["Snipe missed: quote %s each is over %s (someone was faster)."], ns.Plan.Money(SN.unit or 0),
        ns.Plan.Money(SN.max or 0)))
      Keys.SnipeReset()
    end
    return
  end
  if SN.phase == "ready" and SN.readyAt and now - SN.readyAt <= Keys.SNIPE.FRESH then
    local j = Keys.SnipeLive()
    if j and j.avail > 0 then -- an inflated wall leaves max at the vendor floor or 0 (D-077)
      local qty = math.min(j.avail, math.max(1, math.floor((ns.db.snipeGold or Keys.SNIPE.GOLD) / math.max(1, j.max))))
      ns.Ledger.BeginBuy(SN.id, qty, nil, nil, "snipe") -- D-098: the ledger row carries via = "snipe"
      SN.qty, SN.max, SN.unit, SN.total, SN.phase, SN.quoteAt = qty, j.max, nil, nil, "quoting", now
      StartQuote(SN.id, qty)
      Tele.Event("quote", SN.id, { qty = qty, max = j.max })
      return
    end
  end
  if SN.phase == "searching" and SN.searchAt and now - SN.searchAt < Keys.SNIPE.RETRY then Wait("searching") return end
  local ok, how = ns.Panel.Search(SN.id)
  if ok then
    SN.phase, SN.searchAt, SN.readyAt = "searching", now, nil
    Tele.Event("refresh", SN.id, { free = ns.Throttle.Free() })
  elseif how == "throttled" then Tele.Event("throttled", SN.id, { free = 0 })
  else Wait("blocked") Say(L["Search not sent: "] .. tostring(how)) end
end


function Keys.Snipe() Press(SnipeImpl) end
function Wuwei_Snipe() Keys.Snipe() end

-- Banner text while sniping (shown instead of the play queue when a snipe item is set).
function Keys.SnipeBanner()
  local Plan = ns.Plan
  local j = SN.phase ~= "idle" and Keys.SnipeLive() or nil
  local head = format(L["SNIPE %s"], ItemName(SN.id)) .. (j and format(L[" · wall %s · snipe ≤ %s%s · %d listed"],
    Plan.Money(j.wall), Plan.Money(j.max), j.fixed and L[" (set)"] or (j.vendorMax and j.max == j.vendorMax
    and L[" (vendor)"] or ""), j.listed) or "")
    .. ((j and (j.vendorUnits or 0) > 0) and ("|cff00ffcc" .. format(L[" · %d under vendor %s"], j.vendorUnits,
    Plan.Money(j.vendorMax + 1)) .. "|r") or "")
  local step
  if SN.phase == "quoted" then
    step = (SN.total and SN.max and SN.total <= SN.max * SN.qty)
      and format(L["Snipe key: CONFIRM %d for %s"], SN.qty, Plan.Money(SN.total or 0))
      or format(L["Snipe key: quote %s each is over %s, cancels"], Plan.Money(SN.unit or 0), Plan.Money(SN.max or 0))
  elseif SN.phase == "quoting" then step = L["Waiting for the quote..."]
  elseif SN.phase == "purchasing" then step = L["Purchase sent..."]
  elseif j and j.inflated and j.avail == 0 then
    step = L["Wall is over 1.2x the 7-day sales: no snipe price (refresh only)"]
  elseif j and j.avail > 0 and SN.phase == "ready" then
    step = format(L["HIT: %d at ≤ %s (%s): press the snipe key"], j.avail, Plan.Money(j.max), Plan.Money(j.cost))
  else step = L["Snipe key: refresh"] end
  return head, step
end

----------------------------------------------------------------------------------------------------
-- Events: read-only. They move the state machine's phase and the banner; they never call an AH action.
----------------------------------------------------------------------------------------------------
local H = {}

function H.AUCTION_HOUSE_SHOW()
  if ns.Repost then ns.Repost.ResetSkipped() end
  local AH = C_AuctionHouse
  -- D-090's live check needs the owned list. The ledger already queries it at AUCTION_HOUSE_SHOW; a second query made
  -- the server answer twice, and an in-between list was read as everything sold (D-095). Query here only when the
  -- ledger's query is switched off.
  if ns.db.ledgerQuery == false and ns.Repost and ns.Repost.On() and #ns.Repost.All() > 0 and AH and AH.QueryOwnedAuctions then
    pcall(AH.QueryOwnedAuctions, {})
  end
  Keys.Rebuild()
  Banner.Show()
  local T = _G.C_Timer
  if T and T.After then -- the deposit probe can resolve late (probe item data): re-read the house once (D-080)
    T.After(Keys.HOUSE_RECHECK, function()
      if AHOpen() and not Busy() and ns.House.Detect() ~= S.house then Keys.Rebuild() Banner.Refresh() end
    end)
  end
end

-- Posting or buying changes the bags: re-gate the queue (D-080).
function H.BAG_UPDATE_DELAYED()
  if AHOpen() and not Busy() then Keys.Rebuild() end
end

-- The owned list loaded or changed: a repost entry appears when its auction is ours, leaves when it is gone (D-090).
function H.OWNED_AUCTIONS_UPDATED()
  if AHOpen() and not Busy() and ns.Repost and #ns.Repost.All() > 0 then Keys.Rebuild() end
end

function H.AUCTION_HOUSE_CLOSED()
  ns.SnipeLog.Close() -- D-092
  Keys.Reset()
  Keys.SnipeReset()
  S.gear = nil
  Banner.Hide()
end

function H.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
  local play = S.queue[S.idx]
  if play and play.id == itemID and S.phase == "searching" then S.phase = "ready" end
  if SN.id == itemID and (SN.phase == "searching" or SN.phase == "ready") then -- snipe results: judge, log, alert
    SN.phase, SN.readyAt = "ready", GetTime()
    local j = Keys.SnipeLive()
    ns.SnipeLog.Event("seen", SN.id, { wall = j and j.wall, max = j and j.max, avail = j and j.avail or 0,
      listed = j and j.listed }) -- D-092
    if j and j.avail > 0 then -- an inflated wall leaves max at the vendor floor or 0 (D-077)
      local snd, kits = _G.C_Sound, _G.SOUNDKIT
      if snd and snd.PlaySound then pcall(snd.PlaySound, (kits and kits.MAP_PING) or 3175) end
    end
  end
end

function H.COMMODITY_PRICE_UPDATED(unit, total)
  if SN.phase == "quoting" or SN.phase == "quoted" then SN.unit, SN.total, SN.phase = unit, total, "quoted" return end
  if S.phase == "quoting" then
    S.unit, S.total, S.phase = unit, total, "quoted"
  elseif S.phase == "quoted" then
    -- A re-quote while we hold one (Blizzard's BuyDialog handles this as PriceUpdated): Confirm must judge the
    -- latest price against buyMax, never the first one.
    S.unit, S.total = unit, total
  end
end

function H.COMMODITY_PURCHASE_SUCCEEDED()
  if SN.phase == "purchasing" then
    ns.SnipeLog.Event("bought", SN.id, { qty = SN.qty, total = SN.total })
    Say(format(L["Snipe: bought %d × %s for %s."], SN.qty or 0, ItemName(SN.id), ns.Plan.Money(SN.total or 0)))
    Keys.SnipeReset()
    return
  end
  if S.phase == "purchasing" or S.phase == "quoted" then
    Say(L["Purchase complete. Accept searches again; Skip moves on."])
    Keys.Reset()
  end
end

function H.COMMODITY_PURCHASE_FAILED()
  if SN.phase ~= "idle" then
    if SN.phase == "quoting" or SN.phase == "quoted" or SN.phase == "purchasing" then
      ns.SnipeLog.Event("failed", SN.id, { qty = SN.qty })
    end
    Say(L["Snipe: purchase failed or the price is gone."])
    Keys.SnipeReset()
    return
  end
  if S.phase ~= "idle" then Say(L["Purchase failed or the price is no longer available."]) end
  Keys.Reset()
end
H.COMMODITY_PRICE_UNAVAILABLE = H.COMMODITY_PURCHASE_FAILED

function H.ITEM_DATA_LOAD_RESULT() end

----------------------------------------------------------------------------------------------------
-- /wuwei keys [default]
----------------------------------------------------------------------------------------------------
local ACTIONS = { "WUWEI_ACCEPT", "WUWEI_SKIP", "WUWEI_SNIPE" }

function Keys.Slash(arg)
  if arg == "default" then
    if InCombatLockdown() then Say(L["Not in combat."]) return end
    local changed
    for _, action in ipairs(ACTIONS) do
      local key = Keys.DEFAULTS[action]
      local k1, k2 = GetBindingKey(action)
      local owner = GetBindingAction(key)
      if k1 or k2 then
        Say(format(L["%s already bound (%s); left alone."], action, tostring(k1 or k2)))
      elseif owner and owner ~= "" then
        Say(format(L["%s not set: %s is already bound to %s."], action, key, owner))
      elseif SetBinding(key, action) then
        changed = true
        Say(format(L["%s bound to %s."], action, key))
      end
    end
    if changed then SaveBindings(GetCurrentBindingSet()) end
    return
  end
  for _, action in ipairs(ACTIONS) do
    local k1, k2 = GetBindingKey(action)
    Say(format("%s: %s", action, k1 and (k2 and (k1 .. ", " .. k2) or k1) or L["unbound (Game Menu > Options > Keybindings > Wuwei, or /wuwei keys default)"]))
  end
end

function Keys.Init()
  if Keys.events then return end
  local ev = CreateFrame("Frame")
  for name in pairs(H) do ev:RegisterEvent(name) end
  ev:SetScript("OnEvent", function(_, event, ...)
    if ns.db and H[event] then H[event](...) end
    if event ~= "AUCTION_HOUSE_CLOSED" then Banner.Refresh() end
  end)
  Keys.events = ev
end

-- /wuwei snipe log: what the refreshes saw (D-074: measure the hit rate before trusting the sniper).
function Keys.SnipeLogLines()
  local log = type(ns.db.snipeLog) == "table" and ns.db.snipeLog or {}
  local by = {}
  local function B(id)
    local b = by[id or 0] or { n = 0, hits = 0, units = 0, bought = 0, quotes = 0, misses = 0, timeouts = 0 }
    by[id or 0] = b
    return b
  end
  for _, e in ipairs(log) do
    local b, ev = B(e.id), e.ev
    if ev == "bought" or (not ev and e.bought) then b.bought = b.bought + (e.qty or e.bought or 0)
    elseif ev == "seen" or not ev then
      b.n = b.n + 1
      if (e.avail or 0) > 0 then b.hits, b.units = b.hits + 1, b.units + e.avail end
    elseif ev == "quote" then b.quotes = b.quotes + 1
    elseif ev == "miss" then b.misses = b.misses + 1
    elseif ev == "timeout" then b.timeouts = b.timeouts + 1 end
  end
  local out = {}
  for id, b in pairs(by) do
    out[#out + 1] = format(L["%s: %d refreshes, %d with cheap units (%d units seen), %d bought"],
      ItemName(id), b.n, b.hits, b.units, b.bought)
    if b.n > 0 or b.quotes > 0 then
      out[#out + 1] = format(L["  hit rate %s · conversion %s · %d misses over %d quotes · %d timeouts"],
        b.n > 0 and format("%.1f%%", 100 * b.hits / b.n) or "-",
        b.units > 0 and format("%.0f%%", 100 * b.bought / b.units) or "-", b.misses, b.quotes, b.timeouts)
    end
  end
  if #out == 0 then out[1] = L["snipe log: empty"] end
  -- the last 5 sessions (D-092)
  local sessions = type(ns.db.snipeSessions) == "table" and ns.db.snipeSessions or {}
  for i = math.max(1, #sessions - 4), #sessions do
    local s = sessions[i]
    if type(s) == "table" then
      local hu, bu = 0, 0
      for _, e in ipairs(log) do
        if e.id == s.id and e.t and e.t >= s.s and e.t <= s.e then
          if e.ev == "seen" and (e.avail or 0) > 0 then hu = hu + e.avail end
          if e.ev == "bought" then bu = bu + (e.qty or 0) end
        end
      end
      out[#out + 1] = format(L["session %s (%s, %s): %d presses · %d searches · hit rate %s · conversion %s · %s misses/quote · peak %d/%d"],
        ItemName(s.id), tostring(s.book or "-"), ns.Plan.AgeText(math.max(0, ns.Plan.Now() - (s.s or 0))) .. " ago",
        s.presses or 0, s.seen or 0, (s.seen or 0) > 0 and format("%.1f%%", 100 * (s.hits or 0) / s.seen) or "-",
        hu > 0 and format("%.0f%%", 100 * bu / hu) or "-",
        (s.quotes or 0) > 0 and format("%.2f", (s.misses or 0) / s.quotes) or "-", s.peak or 0, ns.SnipeLog.Limit())
    end
  end
  return out
end
