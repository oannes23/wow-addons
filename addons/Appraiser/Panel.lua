-- The Appraiser window (SPEC UX): three tabs (Bags, Worth, Session) of text rows, a header with the price age and a
-- footer. The *Lines functions are pure (tests call them); Build/Refresh draw them. No buttons act on items.
local _, ns = ...
local L = ns.L

local format, floor, ipairs, pairs, type, max, min, sort, concat =
  string.format, math.floor, ipairs, pairs, type, math.max, math.min, table.sort, table.concat
local Value = ns.Value

local Panel = {}
ns.Panel = Panel

local WIDTH, ROWS, ROW_H, TOP = 480, 20, 15, 62
Panel.TABS = { "bags", "worth", "session" }
local TAB_LABEL = { bags = "Bags", worth = "Worth", session = "Session" }
local GREY, GOLD = "ffa0a0a0", "ffffd200"

local function Money(c) return Value.Money(c) end
local function C(color, t) return "|c" .. color .. t .. "|r" end

local function Dur(sec)
  sec = floor(sec or 0)
  if sec < 3600 then return format("%dm", floor(sec / 60)) end
  return format("%dh %02dm", floor(sec / 3600), floor(sec / 60) % 60)
end
Panel.Dur = Dur

local function ItemText(id, r)
  if r and r.link then return r.link end
  local n = r and r.name
  if not n and C_Item and C_Item.GetItemNameByID then
    local ok, x = pcall(C_Item.GetItemNameByID, id)
    n = ok and Value.Str(x) or nil
  end
  return n or ("item:" .. id)
end

-- Prices line from ns.VALUES.snap.
function Panel.PriceAge(now)
  local V = ns.VALUES
  if not (V and type(V.items) == "table") then return C(GREY, L["no price data: run wowf-analysis export-addon"]) end
  local parts = {}
  for _, h in ipairs(V.houses or Value.HOUSES) do
    parts[#parts + 1] = format("%s %s", L[Value.HOUSE[h] or tostring(h)], Value.AgeText(Value.Age(V.snap and V.snap[h], now)))
  end
  return C(GREY, L["prices"] .. " " .. concat(parts, " · "))
end

local WHY = { pinned = "pinned", quest = "quest item", polestar = "a quest needs it (Polestar)", consumable = "consumable", novalue = "nothing to sell",
              cheap = "not worth listing" }

-- What to do with a verdict's units, in words.
local function Doing(v, n)
  if v.kind == "keep" then
    if v.why == "upgrade" then
      return v.empty and L["keep: upgrade (empty slot)"] or format(L["keep: upgrade, ilvl +%d"], v.delta or 0)
    end
    return L["keep"] .. ": " .. L[WHY[v.why] or v.why or "?"]
  elseif v.kind == "ah" then
    local d = format(L["AH %s ~%s"], L[Value.HOUSE[v.house] or "?"], Money(v.value))
    if v.ahUnits and v.ahUnits < n then d = d .. " " .. format(L["(%d at the AH, the rest lower)"], v.ahUnits) end
    return d
  elseif v.kind == "de" then
    return format(L["disenchant ~%s"], Money(v.value))
  end
  return format(L["vendor %s"], Money(v.value))
end

-- One Bags row for an item: tag, name and count, then what to do with it.
function Panel.BagRow(id, r, v)
  local tag, color = ns.Inventory.Tag(v)
  local plan = ns.Tags and ns.Tags.Carry and ns.Tags.Carry()
  local entry = plan and plan[id]
  if entry then tag, color = ns.Tags.CARRY_TEXT, ns.Tags.CARRY_COLOR end -- D-012
  local head = format("%s %s%s", tag and C(color, format("[%s]", tag)) or "   ", ItemText(id, r), r.n > 1 and format(" ×%d", r.n) or "")
  local d
  if not v then
    d = "?"
  else
    d = Doing(v, v.n or r.n)
    if v.bound then d = d .. " · " .. format(L["%d soulbound: %s"], v.bound.n or 0, Doing(v.bound, v.bound.n or 0)) end
  end
  if v and v.deNote and v.kind ~= "de" then
    d = d .. C(GREY, " · " .. format(L["DE value %s (enchanter)"], Money(v.deNote * (v.n or r.n))))
  end
  if v and v.be then -- D-010: how close the AH is
    d = d .. C(GREY, " · " .. format(L["AH at %s if %d%%+ sell (now %d%%)"], L[Value.HOUSE[v.beHouse] or "?"],
                                     floor(v.be * 100 + 0.5), floor((v.beNow or 0) * 100 + 0.5)))
  end
  if entry and entry.ask then -- the line's sell house (Wuwei D-079; blank = Blackwater)
    local to = ({ [114] = "Horde", [111] = "Alliance" })[tonumber(entry.to)] or "BW"
    d = C(GOLD, format(L["plan: post at %s %s"], L[to], Money(entry.ask))) .. " · " .. d
  end
  return head .. "  " .. d
end

function Panel.BagLines(bag)
  local rows, sums, keep = {}, { ah = 0, de = 0, vendor = 0 }, 0
  for _, row in ipairs(bag and bag.rows or {}) do
    rows[#rows + 1] = Panel.BagRow(row.id, row.r, row.v)
    for _, v in ipairs({ row.v or false, row.v and row.v.bound or false }) do
      if v and v.kind == "keep" then
        if v == row.v then keep = keep + 1 end
      elseif v and sums[v.kind] then
        sums[v.kind] = sums[v.kind] + v.value
      end
    end
  end
  local footer = format(L["AH %s · DE %s · vendor %s · keep %d"], Money(sums.ah), Money(sums.de), Money(sums.vendor), keep)
  if #rows == 0 then rows[1] = C(GREY, L["Your bags are empty (or not scanned yet)."]) end
  local stale = false
  if ns.Tags and ns.Tags.Carry then stale = select(2, ns.Tags.Carry()) end -- (an `and` chain would drop return 2)
  if stale then footer = footer .. C(GREY, " · " .. L["plan list stale"]) end
  return rows, footer
end

local function PartText(label, value, at, now)
  if not at then return format("%s %s", L[label], C(GREY, "—")) end
  return format("%s %s %s", L[label], Money(value), C(GREY, "(" .. Value.AgeText(now - at) .. ")"))
end

-- Worth tab: this character, the others, the account bank. Returns rows, footer. The footer values everything as one
-- holding (Inventory.Grand: one demand cap per item, the best enchanter's skill), so it can be less than the rows' sum.
function Panel.WorthLines(db, me, now)
  local rows = {}
  local houses = ns.Ctx and ns.Ctx().houses
  local list = {}
  for key, rec in pairs(db.chars or {}) do
    if type(rec) == "table" then
      local total, parts = ns.Inventory.Worth(rec, { deSkill = rec.de, houses = houses }, now)
      list[#list + 1] = { key = key, rec = rec, total = total, parts = parts }
    end
  end
  sort(list, function(a, b)
    if (a.key == me) ~= (b.key == me) then return a.key == me end
    if a.total ~= b.total then return a.total > b.total end
    return a.key < b.key
  end)
  for _, x in ipairs(list) do
    local rec, p = x.rec, x.parts
    local _, ahAt = ns.Inventory.LiveAuctions(rec.auctions, now)
    rows[#rows + 1] = format("%s%s  %s", C(x.key == me and GOLD or "ffffffff", x.key),
      rec.level and C(GREY, format(" (%d)", rec.level)) or "", Money(x.total))
    rows[#rows + 1] = "   " .. concat({
      format("%s %s", L["money"], Money(p.money)), PartText("bags", p.bags, rec.bagsAt, now),
      PartText("bank", p.bank, rec.bankAt, now), PartText("mail", p.mail, rec.mailAt, now),
      PartText("auctions", p.auctions, ahAt, now) }, " · ")
    if rec.mailPartial then rows[#rows] = rows[#rows] .. C(GREY, " " .. L["(mail: more than shown)"]) end
  end
  local acct = db.account
  local acctBank = type(acct) == "table" and type(acct.bank) == "table" and acct.bank or nil
  if acctBank then
    local _, t = ns.Inventory.ValueParts({ bank = acctBank }, ns.Ctx and ns.Ctx() or {})
    rows[#rows + 1] = PartText("account bank", t, acct.at, now)
  end
  if #rows == 0 then rows[1] = C(GREY, L["Nothing recorded yet."]) end
  local grand = ns.Inventory.Grand(db.chars, acctBank, { houses = houses }, now)
  return rows, format(L["all characters, valued together: %s"], Money(grand))
end

-- Session tab: the current session, its zones, recent sessions.
function Panel.SessionLines(rec)
  local S = ns.Session
  local rows = {}
  local s = rec and rec.session
  local sum = S.Summary(s)
  if not sum then return { C(GREY, L["No session yet."]) }, "" end
  rows[#rows + 1] = format(L["This session %s · earned %s · %s/h"], Dur(sum.dur), Money(sum.earned),
    sum.perHour and Money(sum.perHour) or "—")
  rows[#rows + 1] = "   " .. format(L["money %s · items %s"], Money(sum.money), Money(sum.items))
  for _, z in ipairs(S.ZoneRows(s)) do
    rows[#rows + 1] = format("   %s  %s  %s  %s", z.name, Dur(z.t), Money(z.e),
      (z.t >= 300 and z.perHour) and (Money(z.perHour) .. "/h") or C(GREY, "—"))
  end
  if type(rec.sessions) == "table" and #rec.sessions > 0 then
    rows[#rows + 1] = C(GREY, L["Recent sessions"])
    for _, h in ipairs(rec.sessions) do
      local ok, when = pcall(date, "%m-%d %H:%M", h.start)
      local e = (h.money or 0) + (h.items or 0)
      local ph = S.PerHour(e, h.dur)
      rows[#rows + 1] = format("   %s  %s  %s  %s", ok and when or "?", Dur(h.dur), Money(e), ph and (Money(ph) .. "/h") or "—")
    end
  end
  return rows, C(GREY, L["Earnings: money and item value gained; bank, mail, AH and trade are transfers."])
end

-- ---------------------------------------------------------------------------------------------------------------
-- Frame

Panel.offset = 0

local function Build()
  local f = CreateFrame("Frame", nil, UIParent)
  f:SetSize(WIDTH, TOP + ROWS * ROW_H + 28)
  f:SetFrameStrata("HIGH")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    if ns.db then ns.db.point = { p, rp, x, y } end
  end)
  local pt = ns.db and ns.db.point
  if type(pt) == "table" and pt[1] then f:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4]) else f:SetPoint("CENTER") end
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.85)
  local function Text(font, x, y, w)
    local t = f:CreateFontString(nil, "OVERLAY", font)
    t:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
    t:SetWidth(w or (WIDTH - 16))
    t:SetJustifyH("LEFT")
    t:SetWordWrap(false)
    return t
  end
  f.title = Text("GameFontNormal", 8, -8, 220)
  f.age = Text("GameFontHighlightSmall", 230, -10, WIDTH - 260)
  f.age:SetJustifyH("RIGHT")
  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", 2, 2)
  f.tabs = {}
  for i, key in ipairs(Panel.TABS) do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(80, 20)
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 8 + (i - 1) * 84, -30)
    b:SetText(L[TAB_LABEL[key]])
    b:SetScript("OnClick", function() Panel.Show(key) end)
    f.tabs[key] = b
  end
  f.rows = {}
  for i = 1, ROWS do f.rows[i] = Text("GameFontHighlightSmall", 8, -(TOP + (i - 1) * ROW_H)) end
  f.footer = Text("GameFontHighlightSmall", 8, -(TOP + ROWS * ROW_H + 6))
  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    Panel.offset = max(0, Panel.offset - delta * 3)
    Panel.Refresh()
  end)
  f:Hide()
  return f
end

function Panel.Lines(tab)
  local now = GetServerTime and GetServerTime() or 0
  if tab == "worth" then return Panel.WorthLines(ns.db, ns.me, now) end
  if tab == "session" then return Panel.SessionLines(ns.Rec and ns.Rec()) end
  return Panel.BagLines(ns.EnsureBag and ns.EnsureBag())
end

function Panel.Refresh()
  local f = Panel.frame
  if not (f and f:IsShown() and ns.db) then return end
  local tab = ns.db.tab or "bags"
  local rows, footer = Panel.Lines(tab)
  Panel.offset = min(Panel.offset, max(0, #rows - ROWS))
  f.title:SetText(format("Appraiser · %s", L[TAB_LABEL[tab] or tab]))
  f.age:SetText(Panel.PriceAge(GetServerTime and GetServerTime() or 0))
  for i = 1, ROWS do f.rows[i]:SetText(rows[i + Panel.offset] or "") end
  f.footer:SetText(footer or "")
  for key, b in pairs(f.tabs) do
    if b.SetEnabled then b:SetEnabled(key ~= tab) end
  end
end

function Panel.Show(tab)
  if not ns.db then return end
  Panel.frame = Panel.frame or Build()
  if tab and tab ~= ns.db.tab then Panel.offset = 0 end
  ns.db.tab = tab or ns.db.tab or "bags"
  Panel.frame:Show()
  Panel.Refresh()
end

function Panel.Toggle()
  if Panel.frame and Panel.frame:IsShown() then Panel.frame:Hide() else Panel.Show() end
end
