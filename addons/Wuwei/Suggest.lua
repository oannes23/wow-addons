-- The "Suggested" frame (SPEC D-089, D-091): up to 5 open carry proposals with Accept and Reject, and the Sync button.
-- One small frame shown under the Wuwei panel at the auction house and beside the mailbox, on trading characters only
-- (Role.Trading, D-081). It shows only when there is something to show: an open proposal, or a pending sync.
-- Buttons here are plain clicks; nothing in this file calls a protected AH function.
local _, ns = ...
local L = ns.L

local ipairs, format = ipairs, string.format

local Suggest = {}
ns.Suggest = Suggest

local ROW_H, WIDTH = 20, 600
local ctx -- "ah" | "mail" | nil: which window the frame is attached to
local frame

local function Say(msg) print("|cff00ccffWuwei|r " .. msg) end

local function Build()
  local f = CreateFrame("Frame", "WuweiSuggestFrame", UIParent)
  f:SetFrameStrata("HIGH")
  local bg = f:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.8)
  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -6)
  f.sync = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  f.sync:SetSize(70, 18)
  f.sync:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -4)
  f.sync:SetText(L["Sync"])
  f.sync:SetScript("OnClick", function() ns.Sync.Run() end)
  f.rows = {}
  for i = 1, ns.Proposals.CAP do
    local row = CreateFrame("Frame", nil, f)
    row:SetSize(WIDTH - 16, ROW_H)
    row:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -(24 + (i - 1) * ROW_H))
    row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.text:SetWidth(WIDTH - 16 - 140)
    row.text:SetJustifyH("LEFT")
    row.accept = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.accept:SetSize(66, ROW_H - 2)
    row.accept:SetPoint("RIGHT", row, "RIGHT", -70, 0)
    row.accept:SetText(L["Accept"])
    row.accept:SetScript("OnClick", function() Suggest.Decide(row.entry, true) end)
    row.reject = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.reject:SetSize(66, ROW_H - 2)
    row.reject:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.reject:SetText(L["Reject"])
    row.reject:SetScript("OnClick", function() Suggest.Decide(row.entry, false) end)
    row:Hide()
    f.rows[i] = row
  end
  f:Hide()
  return f
end

function Suggest.Decide(entry, accept)
  if not entry then return false end
  local ok, why
  if accept then ok, why = ns.Proposals.Accept(entry) else ok, why = ns.Proposals.Reject(entry) end
  if not ok then Say(format(L["could not %s: %s"], accept and L["accept"] or L["reject"], tostring(why))) end
  Suggest.Refresh()
  return ok
end

local function Anchor(f)
  f:ClearAllPoints()
  local panel = ns.Panel and ns.Panel.frame
  if ctx == "ah" and panel and panel:IsShown() then f:SetPoint("TOPLEFT", panel, "BOTTOMLEFT", 0, -4)
  elseif ctx == "ah" and _G.AuctionHouseFrame then f:SetPoint("TOPLEFT", _G.AuctionHouseFrame, "BOTTOMRIGHT", 4, 0)
  elseif ctx == "mail" and _G.MailFrame then f:SetPoint("TOPLEFT", _G.MailFrame, "TOPRIGHT", 4, 0)
  else f:SetPoint("TOP", UIParent, "TOP", 0, -150) end -- the window closed with a sync still pending
end

-- Rows and button states for the current data, and show or hide the frame.
function Suggest.Refresh()
  local open = ns.Proposals.Open()
  local sync = ns.Sync.Pending() and (not ns.Keys or ns.Keys.state.phase == "idle")
  if #open == 0 and not sync then
    if frame then frame:Hide() end
    return
  end
  if not (ns.db and ns.db.enabled) then if frame then frame:Hide() end return end
  if not frame then frame = Build() Suggest.frame = frame end
  local f = frame
  f.title:SetText(#open > 0 and format(L["Suggested (%d)"], #open) or L["Wuwei"])
  if sync then f.sync:SetText(ns.Sync.Reloads() and L["Sync"] or L["Sync (/reload)"]) f.sync:Show() else f.sync:Hide() end
  for i, row in ipairs(f.rows) do
    local e = open[i]
    row.entry = e
    if e then row.text:SetText(ns.Proposals.Text(e)) row:Show() else row.text:SetText("") row:Hide() end
  end
  f:SetSize(WIDTH, 28 + #open * ROW_H)
  Anchor(f)
  f:Show()
end

function Suggest.Hide() if frame then frame:Hide() end end
function Suggest.Context() return ctx end

local H = {}
function H.AUCTION_HOUSE_SHOW() ctx = "ah" Suggest.Refresh() end
function H.AUCTION_HOUSE_CLOSED() if ctx == "ah" then ctx = nil end Suggest.Refresh() end
function H.MAIL_SHOW() ctx = "mail" Suggest.Refresh() end
function H.MAIL_CLOSED() if ctx == "mail" then ctx = nil end Suggest.Refresh() end
-- A buy, post, sale or mail may have added a ledger row: re-read the pending state.
function H.OWNED_AUCTIONS_UPDATED() if ctx then Suggest.Refresh() end end
function H.COMMODITY_PURCHASE_SUCCEEDED() if ctx then Suggest.Refresh() end end
function H.MAIL_INBOX_UPDATE() if ctx then Suggest.Refresh() end end
function H.BAG_UPDATE_DELAYED() if ctx then Suggest.Refresh() end end

function Suggest.Init()
  if Suggest.events then return end
  local ev = CreateFrame("Frame")
  for name in pairs(H) do ev:RegisterEvent(name) end
  ev:SetScript("OnEvent", function(_, event, ...)
    if ns.db and H[event] then H[event](...) end
  end)
  Suggest.events = ev
  ns.Proposals.Prune()
  ns.Sync.Init()
end
