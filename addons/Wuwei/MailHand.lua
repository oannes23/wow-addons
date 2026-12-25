-- Mailbox hand-off (SPEC D-086). At an open mailbox on the Send Mail tab, the Wuwei Accept key fills the recipient with
-- this character's partner alt and attaches the NEXT bag item that is on the carry plan and routed away from this
-- character's house; Skip moves past one. Sending stays Blizzard's Send button: nothing here calls SendMail (a test
-- greps for it).
-- Protection (SPEC D-086, verified against the Forever source): ClickSendMailItemButton, PickupContainerItem and
-- SendMailNameEditBox:SetText carry no HasRestrictions / secure-only flag, and Blizzard's own INSECURE mail code calls
-- the first and last (MailFrame.lua:1495 and :1093). They run only from a key press (a hardware event), one attach
-- per press, behind a runtime gate like Keys.lua's.
-- The partner's name is typed by the player (`/wuwei partner <Name Surname>`), lives only in WuweiDB.partners[GUID], and is
-- never exported (the pipeline reads ledger fields only).
local _, ns = ...
local L = ns.L

local format, type, ipairs, pcall = string.format, type, ipairs, pcall

local MailHand = {}
ns.MailHand = MailHand

local S = { done = 0, skipped = {}, nskipped = 0, last = nil }
MailHand.state = S

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

----------------------------------------------------------------------------------------------------
-- Partner config: WuweiDB.partners = { [UnitGUID("player")] = "Name Surname" }
----------------------------------------------------------------------------------------------------
local function Partners()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.partners) ~= "table" then db.partners = {} end
  return db.partners
end

function MailHand.Partner()
  local t, g = Partners(), ns.Role.GUID()
  local p = t and g and t[g]
  return type(p) == "string" and p ~= "" and p or nil
end

-- Forever names are "Name Surname" (separator: one space, CHARACTERNAME_SURNAME_SEPARATOR; reference/forever-vs-mainline.md),
-- optionally "-Realm". Spaces are normalised to single ones; no other whitespace, control characters or link escapes.
function MailHand.NormName(name)
  if type(name) ~= "string" then return nil end
  name = name:gsub(" +", " "):match("^ ?(.-) ?$")
  if #name < 2 or #name > 77 or name:find("[%c|\t\r\n]") then return nil end
  return name
end

function MailHand.ValidName(name) return MailHand.NormName(name) ~= nil end

function MailHand.SetPartner(name)
  local t, g = Partners(), ns.Role.GUID()
  if not (t and g) then return false, "id" end
  if name == nil or name == "" then t[g] = nil return true end
  name = MailHand.NormName(name)
  if not name then return false, "name" end
  t[g] = name
  return true
end

function MailHand.Slash(arg)
  arg = (arg or ""):match("^%s*(.-)%s*$")
  if arg == "" then
    local p = MailHand.Partner()
    return p and format(L["mail partner: %s (Accept at a mailbox attaches carry items routed away from this house)"], p)
      or L["mail partner: not set. /wuwei partner <Name Surname> (typed by you, stored only in your SavedVariables)"]
  elseif arg:lower() == "clear" or arg:lower() == "none" then
    MailHand.SetPartner(nil)
    MailHand.Refresh()
    return L["mail partner: cleared"]
  end
  local ok, why = MailHand.SetPartner(arg)
  if not ok then
    return why == "id" and L["mail partner: can't read this character's id right now; try again out of combat"]
      or L["usage: /wuwei partner <Name Surname> | clear"]
  end
  MailHand.Refresh()
  return format(L["mail partner set: %s"], arg)
end

----------------------------------------------------------------------------------------------------
-- State of the mailbox
----------------------------------------------------------------------------------------------------
local function SendTabOpen()
  local mf, sf = _G.MailFrame, _G.SendMailFrame
  return mf and mf.IsShown and mf:IsShown() and sf and sf.IsShown and sf:IsShown() and true or false
end

-- The accept/skip keys belong to the hand-off while the Send Mail tab is open on a trading character.
function MailHand.Active()
  if not (ns.db and ns.db.enabled and ns.Role and ns.Role.Trading()) then return false end
  return SendTabOpen()
end

local MAX_ATTACH = function() return tonumber(_G.ATTACHMENTS_MAX_SEND) or 12 end

local function Attached()
  if not _G.HasSendMailItem then return 0 end
  local n = 0
  for i = 1, MAX_ATTACH() do
    local ok, has = pcall(_G.HasSendMailItem, i)
    if ok and has then n = n + 1 end
  end
  return n
end

local function ItemName(id) return C_Item.GetItemNameByID(id) or ("item:" .. id) end

-- Bag items to hand off, in bag order: on the carry plan with qty > 0 and routed to a house other than this one. Locked slots
-- (already attached) and skipped ones are left out. Each: { bag, slot, id, count, to, key }.
function MailHand.Scan()
  local out, house = {}, ns.House.Detect()
  local C = _G.C_Container
  if not (C and C.GetContainerNumSlots and C.GetContainerItemID and ns.Carry and house) then return out end
  local last = tonumber(_G.NUM_TOTAL_EQUIPPED_BAG_SLOTS) or 4
  for bag = 0, last do
    for slot = 1, C.GetContainerNumSlots(bag) or 0 do
      local id = C.GetContainerItemID(bag, slot)
      local e = id and ns.Carry.Item(id)
      local key = bag .. ":" .. slot
      -- qty 0 or `hold` (D-128): stock the owner keeps by hand (a stockpile), never offered for hand-off
      if e and not e.hold and (tonumber(e.qty) or 0) > 0 and e.to ~= house and not S.skipped[key] and not ns.Polestar.Needed(id) then -- D-113
        local info = C.GetContainerItemInfo and C.GetContainerItemInfo(bag, slot)
        if not (info and info.isLocked) then
          out[#out + 1] = { bag = bag, slot = slot, id = id, count = info and info.stackCount or 1, to = e.to, key = key }
        end
      end
    end
  end
  return out
end

-- Pure: the banner lines for a scan.
function MailHand.BannerText()
  local partner = MailHand.Partner()
  if not partner then
    return L["Wuwei mail: no partner alt set."], L["/wuwei partner <Name Surname>, then press Accept here."]
  end
  local list = MailHand.Scan()
  local pos = S.done + S.nskipped + 1
  local total = pos - 1 + #list
  if #list == 0 then
    return format(L["Wuwei mail: nothing left to hand off (%d attached, %d skipped)"], S.done, S.nskipped),
      L["Click Send. Accept does nothing more here."]
  end
  local it = list[1]
  local head = format(L["mail %d/%d: %s ×%d → partner"], pos, total, ItemName(it.id), it.count)
  local step = Attached() > 0 and L["Accept: attach the next · Click Send when done"] or L["Accept: attach and fill the recipient"]
  return head, step .. " · " .. format(L["Skip: pass over this one"])
end

----------------------------------------------------------------------------------------------------
-- Banner (Keys.lua's look)
----------------------------------------------------------------------------------------------------
local function BuildBanner()
  local f = CreateFrame("Frame", "WuweiMailHandFrame", UIParent)
  f:SetSize(420, 54)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.85)
  f.head = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.head:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -6)
  f.step = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.step:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -22)
  f.step:SetWidth(404)
  f:Hide()
  return f
end

function MailHand.Refresh()
  local f = MailHand.frame
  if not MailHand.Active() then
    if f then f:Hide() end
    return
  end
  if not f then f = BuildBanner() MailHand.frame = f end
  local mf = _G.MailFrame
  f:ClearAllPoints()
  if mf then f:SetPoint("TOPLEFT", mf, "BOTTOMLEFT", 0, -4) else f:SetPoint("CENTER", UIParent, "CENTER") end
  f:Show()
  local head, step = MailHand.BannerText()
  f.head:SetText(head)
  f.step:SetText(step)
end

----------------------------------------------------------------------------------------------------
-- PRESS-PATH: the only code allowed to touch the mail box's attach and recipient calls. BEGIN
-- S.pressing is true only while MailHand.Accept / Skip run (called by Keys' binding handlers); S.used allows one attach
-- per press.
----------------------------------------------------------------------------------------------------
local function Guard()
  if not S.pressing then error("Wuwei: mail attach outside a key press") end
  if S.used then error("Wuwei: second mail attach in one key press") end
  S.used = true
end

local function Attach(it)
  Guard()
  C_Container.PickupContainerItem(it.bag, it.slot)
  _G.ClickSendMailItemButton() -- no id: the first free attachment slot, as Blizzard's drop-anywhere does (MailFrame.lua:1499)
end

local function FillRecipient(partner)
  local box = _G.SendMailNameEditBox
  if box and box.GetText and box:GetText() ~= partner then box:SetText(partner) end
end
-- PRESS-PATH END

local function Press(fn)
  S.pressing, S.used = true, false
  local ok, err = pcall(fn)
  S.pressing = false
  if not ok then Say(L["error: "] .. tostring(err)) end
  MailHand.Refresh()
end

local function AcceptImpl()
  local partner = MailHand.Partner()
  if not partner then
    Say(L["mail partner: not set. /wuwei partner <Name Surname> (typed by you, stored only in your SavedVariables)"])
    return
  end
  if not (_G.ClickSendMailItemButton and C_Container and C_Container.PickupContainerItem) then
    Say(L["mail attach: this client has no attach call; drag items by hand."])
    return
  end
  if CursorHasItem and CursorHasItem() then
    Say(L["mail: your cursor is holding something; put it down first."])
    return
  end
  if Attached() >= MAX_ATTACH() then
    Say(L["mail: all attachment slots are full; click Send."])
    return
  end
  local list = MailHand.Scan()
  local it = list[1]
  if not it then
    Say(L["mail: nothing left to hand off here."])
    return
  end
  FillRecipient(partner)
  Attach(it)
  if CursorHasItem and CursorHasItem() then -- the drop didn't take: don't leave the stack on the cursor
    ClearCursor()
    Say(format(L["mail: couldn't attach %s."], ItemName(it.id)))
    return
  end
  S.done = S.done + 1
  S.last = it.id
end

local function SkipImpl()
  local it = MailHand.Scan()[1]
  if not it then Say(L["mail: nothing left to skip."]) return end
  S.skipped[it.key] = true
  S.nskipped = S.nskipped + 1
end

function MailHand.Accept() Press(AcceptImpl) end
function MailHand.Skip() Press(SkipImpl) end

function MailHand.Reset()
  S.done, S.skipped, S.nskipped, S.last = 0, {}, 0, nil
end

local H = {}
function H.MAIL_SHOW() MailHand.Reset() MailHand.Refresh() end
function H.MAIL_CLOSED() MailHand.Reset() MailHand.Refresh() end
function H.MAIL_SEND_INFO_UPDATE() MailHand.Refresh() end
function H.MAIL_SEND_SUCCESS() MailHand.Refresh() end
function H.BAG_UPDATE_DELAYED() if MailHand.frame and MailHand.frame:IsShown() then MailHand.Refresh() end end

function MailHand.Init()
  if MailHand.events then return end
  local ev = CreateFrame("Frame")
  for name in pairs(H) do ev:RegisterEvent(name) end
  ev:SetScript("OnEvent", function(_, event) if ns.db then H[event]() end end)
  MailHand.events = ev
  if hooksecurefunc and _G.MailFrameTab_OnClick then
    hooksecurefunc("MailFrameTab_OnClick", function() MailHand.Refresh() end) -- post-hook: the send tab shows or hides
  end
end
