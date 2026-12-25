-- Carry list window (SPEC D-082): review and hand-edit the smuggle plan in game, anywhere (not only at the AH).
-- One row per line in plan order: item, route, buy <=, ask, min, qty, have (D-119: account-wide stock, the parts on
-- hover), remove. Edits go through
-- Carry.Edit/Remove/Add into the WuweiDB.carryEdits overlay (Carry.lua); Data/Carry.lua is never rewritten. No AH
-- action here: it reads bag counts and writes only Wuwei's own saved variables.
local _, ns = ...
local L = ns.L

local type, ipairs, tonumber, floor, format = type, ipairs, tonumber, math.floor, string.format

local CarryList = {}
ns.CarryList = CarryList

local ROWS, ROW_H, WIDTH = 14, 24, 660
local TOP = 56 -- y offset of the first row: title/age line and the column headings
local MAX_COPPER = 1e10 -- 1,000,000g: anything above is a typo

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

----------------------------------------------------------------------------------------------------
-- Pure helpers
----------------------------------------------------------------------------------------------------
local UNIT = { g = 10000, s = 100, c = 1 }

-- "4g90s", "95s", "1g2s3c", "1g 2s", "12345" (copper) -> copper, or nil for anything else. Units run g, s, c in that
-- order, each at most once; trailing digits without a unit are not accepted (ambiguous).
function CarryList.ParseMoney(t)
  if type(t) ~= "string" then return nil end
  t = t:lower():gsub("%s+", "")
  if t == "" then return nil end
  local total, pos
  if t:match("^%d+$") then
    total = tonumber(t)
  else
    total, pos = 0, 1
    local order, last = { g = 1, s = 2, c = 3 }, 0
    while pos <= #t do
      local n, u, e = t:match("^(%d+)([gsc])()", pos)
      if not n or order[u] <= last then return nil end
      last = order[u]
      total, pos = total + tonumber(n) * UNIT[u], e
    end
  end
  if not total or total ~= total or total > MAX_COPPER then return nil end
  return total
end

-- Quantity: a whole number 0..1,000,000 (D-119: 0 is the hold state: the buy key buys none and the mail hand-off
-- never offers the line, MailHand.lua Scan).
function CarryList.ParseQty(t)
  if type(t) ~= "string" then return nil end
  t = t:gsub("%s+", "")
  local n = t:match("^%d+$") and tonumber(t)
  if not n or n < 0 or n > 1e6 then return nil end
  return n
end

-- D-119: what a line's qty does, in words (qty means three things: the buy cap, the mail hand-off's test, the ×N).
function CarryList.QtyText(q)
  if (q or 0) <= 0 then return L["qty 0 = hold: the buy key buys none, the mail hand-off never offers it"] end
  return format(L["qty %d: the buy key buys up to %d, less what was bought since the list was set (or is in these bags); the mail hand-off offers the line"], q, q)
end

-- copper -> compact edit-box text ("4g90s"); blank for nothing.
function CarryList.FormatMoney(c)
  if type(c) ~= "number" or c <= 0 then return "" end
  return (ns.Plan.Money(c):gsub(" ", ""))
end

-- The other end of the route: 114 -> 117, anything else -> 114 (flip, D-079).
function CarryList.RouteLabel(from, to)
  local lab = ns.Carry.LABEL
  return format("%s → %s", L[lab[from] or tostring(from)], L[lab[to] or tostring(to)])
end

function CarryList.Flip(from, to) return to, from end

local function Held(id) return ns.Inventory.BagCount(id) end -- D-125: equipped copies are not stock

-- Rows in plan order, no frames: { id, name, from, to, buyMax, ask, min, qty, held (this character's bags), note,
-- have (Stock.Have, D-119) }.
function CarryList.Rows()
  local c, out = ns.Carry.Get(), {}
  for _, e in ipairs(c and c.items or {}) do
    if type(e) == "table" and type(e.id) == "number" then
      out[#out + 1] = { id = e.id, name = C_Item.GetItemNameByID(e.id), from = tonumber(e.from) or ns.Carry.FROM,
        to = tonumber(e.to) or ns.Carry.TO, buyMax = tonumber(e.buyMax), ask = tonumber(e.ask), min = tonumber(e.min),
        qty = tonumber(e.qty) or 1, held = Held(e.id), hold = e.hold == 1 or e.hold == true or nil, note = e.note, have = ns.Stock and ns.Stock.Have(e.id) or nil }
    end
  end
  return out
end

-- D-119: the hover lines for a row's Have column. Pure.
function CarryList.HaveLines(r)
  if type(r) ~= "table" then return {} end
  local out = {}
  if r.have then out[#out + 1] = ns.Stock.Text(r.have) end
  if r.held then out[#out + 1] = format(L["in this character's bags: %d"], r.held) end
  out[#out + 1] = CarryList.QtyText(r.qty)
  if r.hold then out[#out + 1] = L["marked hold: never offered for sale, relist or mail hand-off"] end -- D-128
  return out
end

function CarryList.HeaderText()
  local Carry = ns.Carry
  local c = Carry.Get()
  if not c then return L["carry list: none"] end
  local age = Carry.Age()
  local parts = { format(L["%d lines"], #c.items), format(L["%s old"], age and ns.Plan.AgeText(age) or "?") }
  if Carry.Edited() then parts[#parts + 1] = L["edited (not yet imported)"] end
  if not Carry.On() then parts[#parts + 1] = L["stale, ignored"] end
  return table.concat(parts, " · ")
end

----------------------------------------------------------------------------------------------------
-- Window
----------------------------------------------------------------------------------------------------
local frame, offset = nil, 0
local requested = {}

local function ItemName(id, name)
  if name then return name end
  if not requested[id] then
    requested[id] = true
    C_Item.RequestLoadItemDataByID(id)
  end
  return "item:" .. id
end

local function ItemIcon(id)
  return C_Item.GetItemIconByID and C_Item.GetItemIconByID(id) or nil
end

local function MaxOffset(n) return math.max(0, n - ROWS) end

-- Commit a money/qty box: unchanged text does nothing, garbage is reported and the box restored.
local function Commit(box, row, key, parse, blankOk)
  local text = box:GetText() or ""
  local shown = box.shown or ""
  if text == shown then return end
  local v
  if text:gsub("%s+", "") == "" then
    if not blankOk then Say(format(L["%s: a value is needed"], box.label or key)) box:SetText(shown) return end
    v = 0
  else
    v = parse(text)
  end
  if v == nil or not row.id then
    Say(format(L["can't read %q as %s; use 4g90s, 95s, 1g2s3c or copper"], text, box.label or key))
    box:SetText(shown)
    return
  end
  local ok, why = ns.Carry.Edit(row.id, { [key] = v })
  if not ok then Say(tostring(why)) end
  CarryList.Refresh()
end

local function MakeBox(row, width, x, key, parse, blankOk, label)
  local box = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
  box:SetSize(width, ROW_H - 4)
  box:SetPoint("LEFT", row, "LEFT", x, 0)
  box:SetAutoFocus(false)
  box:SetMaxLetters(16)
  box.label = label
  box:SetScript("OnEnterPressed", function(self) Commit(self, row, key, parse, blankOk) self:ClearFocus() end)
  box:SetScript("OnEscapePressed", function(self) self:SetText(self.shown or "") self:ClearFocus() end)
  box:SetScript("OnEditFocusLost", function(self) Commit(self, row, key, parse, blankOk) end)
  return box
end

local function MakeRow(parent, i)
  local row = CreateFrame("Frame", nil, parent)
  row:SetSize(WIDTH - 16, ROW_H)
  row:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, -(TOP + (i - 1) * ROW_H))
  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(ROW_H - 4, ROW_H - 4)
  row.icon:SetPoint("LEFT", row, "LEFT", 0, 0)
  row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.name:SetPoint("LEFT", row, "LEFT", ROW_H, 0)
  row.name:SetWidth(150)
  row.name:SetJustifyH("LEFT")
  row.route = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.route:SetSize(104, ROW_H - 4)
  row.route:SetPoint("LEFT", row, "LEFT", 176, 0)
  row.route:SetScript("OnClick", function()
    if not row.id then return end
    local from, to = CarryList.Flip(row.from, row.to)
    ns.Carry.Edit(row.id, { from = from, to = to })
    CarryList.Refresh()
  end)
  row.buy = MakeBox(row, 62, 290, "buyMax", CarryList.ParseMoney, true, L["buy limit"])
  row.ask = MakeBox(row, 62, 358, "ask", CarryList.ParseMoney, false, L["ask"])
  row.min = MakeBox(row, 62, 426, "min", CarryList.ParseMoney, true, L["min"])
  row.qty = MakeBox(row, 34, 494, "qty", CarryList.ParseQty, true, L["qty"]) -- blank = 0 = hold (D-119)
  row.have = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.have:SetPoint("LEFT", row, "LEFT", 532, 0)
  row.have:SetWidth(56)
  row.have:SetJustifyH("RIGHT")
  -- D-119: the parts of "have" on hover (bags, bank, mail, listed, returning, transit, and how old the snapshots are)
  row.haveHit = CreateFrame("Frame", nil, row)
  row.haveHit:SetSize(56, ROW_H)
  row.haveHit:SetPoint("LEFT", row, "LEFT", 532, 0)
  row.haveHit:EnableMouse(true)
  row.haveHit:SetScript("OnEnter", function(self)
    local tip = GameTooltip
    if not (tip and row.id) then return end
    tip:SetOwner(self, "ANCHOR_RIGHT")
    for _, l in ipairs(CarryList.HaveLines(row.r)) do tip:AddLine(l, 1, 1, 1, true) end
    tip:Show()
  end)
  row.haveHit:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.remove:SetSize(24, ROW_H - 4)
  row.remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
  row.remove:SetText("X")
  row.remove:SetScript("OnClick", function()
    if not row.id then return end
    ns.Carry.Remove(row.id)
    CarryList.Refresh()
  end)
  return row
end

local function SetBox(box, value)
  box.shown = CarryList.FormatMoney(value)
  box:SetText(box.shown)
end

function CarryList.Refresh()
  if not frame then return end
  local rows = CarryList.Rows()
  offset = math.min(offset, MaxOffset(#rows))
  frame.header:SetText(CarryList.HeaderText())
  for i = 1, ROWS do
    local row, r = frame.rows[i], rows[offset + i]
    if not r then
      row.id = nil
      row:Hide()
    else
      row.id, row.from, row.to = r.id, r.from, r.to
      local icon = ItemIcon(r.id)
      if icon then row.icon:SetTexture(icon) end
      row.name:SetText(ItemName(r.id, r.name) .. ((r.hold or (r.qty or 0) <= 0) and ("|cffa0a0a0" .. L[" (hold)"] .. "|r") or ""))
      row.route:SetText(CarryList.RouteLabel(r.from, r.to))
      SetBox(row.buy, r.buyMax)
      SetBox(row.ask, r.ask)
      SetBox(row.min, r.min)
      row.qty.shown = tostring(r.qty)
      row.qty:SetText(row.qty.shown)
      row.r = r
      row.have:SetText(r.have and ns.Stock.Text(r.have, true):gsub("^have ", "") or (r.held and tostring(r.held) or "?"))
      row:Show()
    end
  end
  frame.count:SetText(#rows > ROWS and format(L["rows %d-%d of %d (mouse wheel)"], offset + 1,
    math.min(#rows, offset + ROWS), #rows) or "")
end

local function AddId(id)
  local ok, why = ns.Carry.Add(id)
  if not ok then
    Say(why == "already" and format(L["item %d is already on the list"], id or 0)
      or format(L["can't add %q"], tostring(id)))
    return false
  end
  local n = #CarryList.Rows()
  offset = MaxOffset(n) -- show the new line at the bottom
  CarryList.Refresh()
  return true
end

local function TakeCursor()
  if not GetCursorInfo then return end
  local kind, id = GetCursorInfo()
  if kind ~= "item" or type(id) ~= "number" then return end
  AddId(id)
  ClearCursor()
end

local function Build()
  local f = CreateFrame("Frame", "WuweiCarryListFrame", UIParent) -- named for /fstack; not an API surface
  f:SetSize(WIDTH, TOP + 12 + ROWS * ROW_H + 50)
  f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  f:SetFrameStrata("HIGH")
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:EnableMouseWheel(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", function(self) self:StartMoving() end)
  f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
  f:SetScript("OnMouseWheel", function(_, delta)
    local n = #CarryList.Rows()
    offset = math.max(0, math.min(MaxOffset(n), offset - (delta > 0 and 1 or -1) * 3))
    CarryList.Refresh()
  end)
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.85)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -8)
  f.title:SetText(L["Wuwei carry list"])
  f.header = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.header:SetPoint("TOPLEFT", f, "TOPLEFT", 150, -10)
  local close = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  close:SetSize(24, 18)
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -6)
  close:SetText("X")
  close:SetScript("OnClick", function() f:Hide() end)
  -- Column headings, over the row columns.
  local function head(text, x, w, justify)
    local fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOPLEFT", f, "TOPLEFT", 8 + x, -(TOP - 16))
    fs:SetWidth(w)
    fs:SetJustifyH(justify or "LEFT")
    fs:SetText(text)
  end
  head(L["Item"], ROW_H, 150)
  head(L["Route (click)"], 176, 104)
  head(L["Buy ≤"], 290, 62)
  head(L["Ask"], 358, 62)
  head(L["Min"], 426, 62)
  head(L["Qty"], 494, 34) -- D-119: 0 = hold, explained in the footer and on the Have hover
  head(L["Have"], 532, 56, "RIGHT")
  f.rows = {}
  for i = 1, ROWS do f.rows[i] = MakeRow(f, i) end
  f.count = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.count:SetPoint("TOPRIGHT", f, "TOPRIGHT", -40, -10)
  -- Add slot: drop an item from the cursor, or type an item id.
  local y = TOP + 8 + ROWS * ROW_H
  f.slot = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.slot:SetSize(190, 22)
  f.slot:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -y)
  f.slot:SetText(L["Drop an item here to add"])
  f.slot:SetScript("OnReceiveDrag", TakeCursor)
  f.slot:SetScript("OnClick", TakeCursor)
  local idbox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
  idbox:SetSize(80, 20)
  idbox:SetPoint("TOPLEFT", f, "TOPLEFT", 214, -y)
  idbox:SetAutoFocus(false)
  idbox:SetMaxLetters(10)
  local function commitId(self)
    local text = (self:GetText() or ""):gsub("%s+", "")
    if text == "" then return end
    local id = text:match("^%d+$") and tonumber(text)
    if not id then
      Say(format(L["can't read %q as an item id"], text))
    else
      AddId(id)
    end
    self:SetText("")
  end
  idbox:SetScript("OnEnterPressed", function(self) commitId(self) self:ClearFocus() end)
  idbox:SetScript("OnEscapePressed", function(self) self:SetText("") self:ClearFocus() end)
  f.idbox = idbox
  f.idlabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.idlabel:SetPoint("LEFT", idbox, "RIGHT", 8, 0)
  f.idlabel:SetText(L["item id, Enter"])
  f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.hint:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -(y + 26))
  f.hint:SetWidth(WIDTH - 16)
  f.hint:SetJustifyH("LEFT")
  f.hint:SetText(L["Qty: units the buy key buys (less what is already bought). 0 = hold: not bought, not mailed. Have: every bank alt's stock (hover)."])
  f:SetScript("OnShow", function() CarryList.Refresh() end)
  f:Hide()
  if UISpecialFrames then table.insert(UISpecialFrames, "WuweiCarryListFrame") end
  return f
end

function CarryList.Show()
  if not frame then frame = Build() end
  frame:Show()
  CarryList.Refresh()
end

function CarryList.Hide() if frame then frame:Hide() end end

function CarryList.Toggle()
  if frame and frame:IsShown() then return CarryList.Hide() end
  CarryList.Show()
end

function CarryList.Frame() return frame end

-- Item data arrives later than the first draw: refresh names and icons while the window is open.
local ev = CreateFrame and CreateFrame("Frame")
if ev then
  ev:RegisterEvent("ITEM_DATA_LOAD_RESULT")
  ev:RegisterEvent("BAG_UPDATE_DELAYED")
  ev:SetScript("OnEvent", function() if frame and frame:IsShown() then CarryList.Refresh() end end)
end
