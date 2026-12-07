-- Appraiser · WoW: Forever (Interface 16001). Values what you carry at its best exit: quest reward picks, bag triage
-- labels, net worth and gold per hour (SPEC.md). Labels only: no protected or state-changing call anywhere (D-008).
-- No secret-flagged API is used; every game value still goes through Value.Num/Str/Bool first (P-017).
local addonName, ns = ...
local L = ns.L

local type, pairs, ipairs, pcall, format, tonumber = type, pairs, ipairs, pcall, string.format, tonumber
local Value = ns.Value
local Num, Str = Value.Num, Value.Str

local DEFAULTS = {
  version = 1,
  tags = true,       -- bag-slot tags
  questChat = true,  -- one chat line on a reward page with choices
  tab = "bags",
  chars = {},        -- [key] = character record (SPEC data model)
  account = {},      -- { bank = counts, at }
}
local ENCHANTING = { [333] = true, [2940] = true } -- base skill line and Forever's child line (Wuwei Exits.CHILD)
local TICK = 60

local function Now() return GetServerTime and GetServerTime() or 0 end
-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

local function Say(msg) print(Stamp() .. "|cffd0b060Appraiser|r: " .. msg) end
ns.Say = Say

local function InitDB()
  AppraiserDB = AppraiserDB or {}
  local db = AppraiserDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = type(v) == "table" and {} or v end
  end
  ns.db = db
end

-- "Name Surname - Realm" (Forever names have a surname as UnitName's 2nd return). nil when anything is secret.
function ns.CharKey()
  if not UnitName then return nil end
  local ok, name, second = pcall(UnitName, "player")
  name, second = ok and Str(name), ok and Str(second)
  if not name or name == "" then return nil end
  local realm = GetRealmName and Str(GetRealmName()) or nil
  if second and second ~= "" then name = name .. " " .. second end
  return realm and realm ~= "" and (name .. " - " .. realm) or name
end

function ns.Rec()
  if not (ns.db and ns.me) then return nil end
  local r = ns.db.chars[ns.me]
  if not r then
    r = { keep = {} }
    ns.db.chars[ns.me] = r
  end
  r.keep = r.keep or {}
  return r
end

-- Your Enchanting skill (rank + modifier) or nil. GetProfessions/GetProfessionInfo are undocumented: pcall (P-009).
function ns.EnchantingSkill()
  if not (GetProfessions and GetProfessionInfo) then return nil end
  local ok, a, b, c, d, e, f, g = pcall(GetProfessions)
  if not ok then return nil end
  for _, idx in ipairs({ Num(a) or false, Num(b) or false, Num(c) or false, Num(d) or false, Num(e) or false,
                         Num(f) or false, Num(g) or false }) do
    if idx then
      local ok2, _, _, rank, _, _, _, line, mod = pcall(GetProfessionInfo, idx)
      rank, line = ok2 and Num(rank), ok2 and Num(line)
      if rank and line and ENCHANTING[line] then return rank + (Num(mod) or 0) end
    end
  end
  return nil
end

local deSkill
function ns.Ctx()
  local rec = ns.Rec()
  return { deSkill = deSkill, houses = (ns.VALUES and ns.VALUES.houses) or Value.HOUSES, keep = rec and rec.keep or {} }
end

local function Zone()
  local z = GetZoneText and Str(GetZoneText())
  if not z or z == "" then return "?" end
  return z
end

-- The bag scan, refreshed when dirty (or forced).
local dirty = true
function ns.EnsureBag(force)
  if not ns.db then return ns.bag end
  if force or dirty or not ns.bag then
    dirty = false
    local bag = ns.Inventory.ScanBags(ns.Ctx())
    local rec = ns.Rec()
    if rec then rec.bags, rec.bagsAt = ns.Inventory.Counts(bag.items), Now() end
  end
  return ns.bag
end
function ns.MarkDirty() dirty = true end

local function Repaint()
  if ns.Tags then ns.Tags.RepaintAll() end
  if ns.Panel then ns.Panel.Refresh() end
end

local function Refresh()
  ns.EnsureBag(true)
  Repaint()
end

-- This auction house visit (D-006): which house, and how many owned-list updates since AUCTION_HOUSE_SHOW.
local ah = { updates = 0, house = nil }
ns.ah = ah

local function Snapshot(kind)
  local rec = ns.Rec()
  if not rec then return end
  local I = ns.Inventory
  if kind == "bank" then
    local mine, acct = I.ReadBank()
    rec.bank, rec.bankAt = mine, Now()
    if acct then ns.db.account = { bank = acct, at = Now() } end
  elseif kind == "mail" then
    rec.mail, rec.mailMoney, rec.mailCODs, rec.mailPartial = I.ReadMail()
    rec.mailCOD, rec.mailAt = nil, Now()
  elseif kind == "auctions" then
    if not ns.Session.open.ah then return end -- the owned list is only this house's while its AH is open
    ah.updates = ah.updates + 1
    local rows, n = I.ReadAuctions(Now())
    if not rows then return end
    if n == 0 and ah.updates == 1 then return end -- the first list of a visit can arrive empty (Wuwei D-047)
    local h = ah.house
    if not h then
      local how
      h, how = ns.House.Detect()
      if not h then return end
      if how == "deposit" then ah.house = h end -- a fallback guess is retried at the next update
    end
    if type(rec.auctions) ~= "table" or rec.auctionsAt then rec.auctions, rec.auctionsAt = {}, nil end -- pre-house format
    rec.auctions[h] = { at = Now(), rows = rows }
  end
  if ns.Panel then ns.Panel.Refresh() end
end

-- One bag scan per burst of bag/equipment events (C_Timer.After(0) coalesces them): it feeds earnings, the bank
-- snapshot, the tags and the window (D-007, SPEC performance).
local updatePending = false
local function Update()
  updatePending = false
  if not ns.me then return end
  local bag = ns.EnsureBag(true)
  ns.Session.OnItems(ns.session, ns.Inventory.Carried(bag))
  if ns.Session.open.bank then Snapshot("bank") end
  Repaint()
end
local function QueueUpdate()
  if updatePending then return end
  if C_Timer and C_Timer.After then
    updatePending = true
    C_Timer.After(0, Update)
  else
    Update()
  end
end

-- Polestar loads before us (OptionalDeps) but is only trusted at login: its guide moves re-ask the bags (D-013).
local polestarHooked = false
local function HookPolestar()
  if polestarHooked or not (ns.Polestar and ns.Polestar.Available()) then return end
  polestarHooked = true
  ns.Polestar.Subscribe(QueueUpdate)
end

local function Login()
  ns.me = ns.CharKey()
  local rec = ns.Rec()
  if not rec then return end -- no usable name: nothing is stored this session
  local okc, className = pcall(UnitClass, "player")
  rec.class = okc and Str(className) or rec.class
  rec.level = UnitLevel and Num(UnitLevel("player")) or rec.level
  deSkill = ns.EnchantingSkill()
  rec.de = deSkill
  rec.money = GetMoney and Num(GetMoney()) or rec.money
  rec.at = Now()
  local S = ns.Session
  local s = S.Resume(rec, Now(), Zone())
  S.base.money, S.base.counts = rec.money, ns.Inventory.Carried(ns.EnsureBag(true))
  S.settleUntil = (GetTime and GetTime() or 0) + S.SETTLE -- bags and money may still be filling in: re-baseline only
  ns.session = s
  if ns.Tags then ns.Tags.Init() end
  if ns.Rewards then ns.Rewards.Init() end
  Repaint()
  if C_Timer and C_Timer.NewTicker and not ns.ticker then
    ns.ticker = C_Timer.NewTicker(TICK, function()
      if ns.session then S.Tick(ns.session, Now(), Zone()) end
      local r = ns.Rec()
      if r then r.at = Now() end
      if ns.Panel and ns.db and ns.db.tab == "session" then ns.Panel.Refresh() end
    end)
  end
end

local WINDOWS = {
  BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
  MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
  AUCTION_HOUSE_SHOW = { "ah", true }, AUCTION_HOUSE_CLOSED = { "ah", false },
  TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
  GUILDBANKFRAME_OPENED = { "gbank", true }, GUILDBANKFRAME_CLOSED = { "gbank", false },
}

local itemInfoPending = false
local handlers = {}
function handlers.PLAYER_ENTERING_WORLD()
  if not ns.me then Login() end
  HookPolestar()
end
function handlers.PLAYER_MONEY()
  local rec = ns.Rec()
  if rec then rec.money = Num(GetMoney()) or rec.money end
  ns.Session.OnMoney(ns.session)
  if ns.Panel then ns.Panel.Refresh() end
end
function handlers.BAG_UPDATE()
  if ns.bag then ns.bag.stale = true end -- tags check slots against the client until the next scan
end
function handlers.BAG_UPDATE_DELAYED() QueueUpdate() end
function handlers.QUEST_LOG_UPDATE() -- D-013: Polestar's answer follows the quest log; only worth a rescan when it is there
  if ns.Polestar and ns.Polestar.Available() then QueueUpdate() end
end
function handlers.PLAYER_EQUIPMENT_CHANGED() QueueUpdate() end -- upgrade verdicts follow what you wear
function handlers.MAIL_INBOX_UPDATE()
  if ns.Session.open.mail then Snapshot("mail") end
end
function handlers.OWNED_AUCTIONS_UPDATED() Snapshot("auctions") end
function handlers.ZONE_CHANGED_NEW_AREA()
  if ns.session then ns.Session.Tick(ns.session, Now(), Zone()) end
end
function handlers.SKILL_LINES_CHANGED()
  deSkill = ns.EnchantingSkill()
  local rec = ns.Rec()
  if rec then rec.de = deSkill end
  ns.MarkDirty()
end
function handlers.PLAYER_LEVEL_UP(level)
  local rec = ns.Rec()
  if rec then rec.level = Num(level) or rec.level end
end
function handlers.QUEST_ITEM_UPDATE()
  if ns.Rewards and ns.Rewards.Active() then ns.Rewards.Refresh() end
end
function handlers.GET_ITEM_INFO_RECEIVED(itemID)
  if ns.Rewards and ns.Rewards.Active() then ns.Rewards.Refresh() end
  local id = Num(itemID)
  local mine = id and ns.bag and ns.bag.items[id] -- only items in your bags change a verdict (AH browsing streams hundreds)
  if mine and not itemInfoPending and C_Timer and C_Timer.After then -- item levels for the upgrade check arrive late: one rescan
    itemInfoPending = true
    C_Timer.After(0.5, function() itemInfoPending = false Refresh() end)
  end
end
function handlers.QUEST_FINISHED()
  if ns.Rewards then
    ns.Rewards.Clear()
    ns.Rewards.said = nil
  end
end
function handlers.PLAYER_LOGOUT()
  if ns.session then ns.Session.Tick(ns.session, Now()) end
  local rec = ns.Rec()
  if rec then rec.at = Now() end
end

local events = CreateFrame("Frame")
ns.events = events
events:SetScript("OnEvent", function(_, event, ...)
  local w = WINDOWS[event]
  if w then
    ns.Session.SetOpen(w[1], w[2])
    if event == "BANKFRAME_OPENED" then Snapshot("bank") end -- mail waits for MAIL_INBOX_UPDATE (the inbox loads late)
    if event == "AUCTION_HOUSE_SHOW" or event == "AUCTION_HOUSE_CLOSED" then ah.updates, ah.house = 0, nil end
    return
  end
  local h = handlers[event]
  if h then h(...) end
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  for e in pairs(WINDOWS) do pcall(events.RegisterEvent, events, e) end
  for e in pairs(handlers) do pcall(events.RegisterEvent, events, e) end
  ns.RegisterOrrery()
end)

local function ItemFromLink(s)
  local id = s and s:match("item:(%d+)")
  return id and tonumber(id) or nil
end

local function Usage()
  Say(L["/appraiser (window) · bags | worth | session · tags on|off · quest on|off · keep <item> · triage <item> · newsession · forget <character>"])
end

-- A stored character by its full key or a unique start of it, case-insensitive. Returns key, or nil and the matches.
function ns.FindChar(arg)
  local want, hits = (arg or ""):lower(), {}
  if want == "" then return nil, hits end
  for key in pairs(ns.db.chars) do
    if type(key) == "string" then
      if key:lower() == want then return key, { key } end
      if key:lower():sub(1, #want) == want then hits[#hits + 1] = key end
    end
  end
  table.sort(hits)
  if #hits == 1 then return hits[1], hits end
  return nil, hits
end

-- One path for the slash command and the Orrery menu (repo ADR 0003, rule 3).
local function Do(cmd, arg)
  local db = ns.db
  if not db then return end
  cmd, arg = (cmd or ""):lower(), arg or ""
  if cmd == "" then
    ns.Panel.Toggle()
  elseif cmd == "bags" or cmd == "worth" or cmd == "session" then
    ns.Panel.Show(cmd)
  elseif cmd == "tags" then
    db.tags = arg:lower() ~= "off"
    if not db.tags then ns.Tags.HideAll() end
    ns.Tags.RepaintAll()
    Say(db.tags and L["bag tags on"] or L["bag tags off"])
  elseif cmd == "quest" then
    db.questChat = arg:lower() ~= "off"
    Say(db.questChat and L["reward chat line on"] or L["reward chat line off"])
  elseif cmd == "keep" or cmd == "triage" then
    local id, rec = ItemFromLink(arg), ns.Rec()
    if not (id and rec) then return Say(L["Shift-click an item into the command: /appraiser keep [item]"]) end
    local want = cmd == "keep"
    if rec.keep[id] == want then rec.keep[id] = nil else rec.keep[id] = want end
    Say(format(L["%s: %s"], arg, rec.keep[id] == true and L["always keep"] or rec.keep[id] == false and L["always triage"]
      or L["default rules"]))
    Refresh()
  elseif cmd == "newsession" then
    local rec = ns.Rec()
    if rec then
      ns.session = ns.Session.Restart(rec, Now(), Zone())
      Say(L["new session started"])
      if ns.Panel then ns.Panel.Refresh() end
    end
  elseif cmd == "forget" then
    local key, hits = ns.FindChar(arg)
    if not key then
      if #hits > 1 then return Say(format(L["which one? %s"], table.concat(hits, ", "))) end
      return Say(format(L["no stored character matches \"%s\""], arg))
    end
    if key == ns.me then return Say(L["that is the character you are playing"]) end
    db.chars[key] = nil
    Say(format(L["forgot %s"], key))
    if ns.Panel then ns.Panel.Refresh() end
  else
    Usage()
  end
end

SLASH_APPRAISER1 = "/appraiser"
SlashCmdList.APPRAISER = function(msg)
  msg = type(msg) == "string" and msg or ""
  Do(msg:match("^%s*(%S*)%s*(.-)%s*$"))
end

-- Orrery's menu (repo ADR 0003): every row runs the same Do() as the slash command.
local function OrreryOptions()
  local db = ns.db
  return {
    { type = "toggle", label = L["Bag tags"], get = function() return db.tags end,
      set = function(v) Do("tags", v and "on" or "off") end, tip = L["A small value label on each bag slot."] },
    { type = "toggle", label = L["Reward chat line"], get = function() return db.questChat end,
      set = function(v) Do("quest", v and "on" or "off") end,
      tip = L["One chat line naming the best pick on a quest reward page."] },
    { type = "action", label = L["Window: bags"], run = function() Do("bags") end },
    { type = "action", label = L["Window: net worth"], run = function() Do("worth") end },
    { type = "action", label = L["Window: session"], run = function() Do("session") end },
    { type = "action", label = L["New session"], run = function() Do("newsession") end,
      tip = L["Restart the gold-per-hour session from now."] },
  }
end

function ns.RegisterOrrery()
  EventRegistry:TriggerEvent("Orrery.Register", { addon = addonName, options = OrreryOptions(),
    open = function() Do("") end })
end

function Appraiser_OnCompartmentClick()
  SlashCmdList.APPRAISER("")
end
