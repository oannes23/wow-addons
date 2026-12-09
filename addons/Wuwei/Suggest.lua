-- The "Suggested" frame (SPEC D-089, D-091): up to 5 open carry proposals with Accept and Reject, and the Sync button.
-- One small frame shown under the Wuwei panel at the auction house and beside the mailbox, on trading characters only
-- (Role.Trading, D-081). It shows only when there is something to show: an open proposal, or a pending sync.
-- Buttons here are plain clicks; nothing in this file calls a protected AH function.
local _, ns = ...
local L = ns.L

local ipairs, format, type, pcall, rawget = ipairs, string.format, type, pcall, rawget

local Suggest = {}
ns.Suggest = Suggest

local ROW_H, WIDTH = 20, 600
local ctx -- "ah" | "mail" | nil: which window the frame is attached to
local frame

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end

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

-- Placement (D-110, D-116). The frame tries each candidate place in turn and keeps the first one that is fully on
-- screen and clear of every shown bag and of our own post box and keys banner, so its rows never sit over the
-- backpack (bags are often moved, e.g. by Drift) or over the box you are posting with.
-- If no candidate is clear, the first one is used. Rectangles are compared in screen pixels (GetRect x effective
-- scale), so frames at different scales compare correctly. Read-only on Blizzard frames.
local function Rect(fr)
  if not (fr and fr.GetRect) then return nil end
  local l, b, w, h = fr:GetRect()
  if not (l and b and w and h) then return nil end
  local s = fr:GetEffectiveScale() or 1
  return { l * s, b * s, (l + w) * s, (b + h) * s }
end
Suggest.Rect = Rect

local function Overlap(a, b) return a[1] < b[3] and b[1] < a[3] and a[2] < b[4] and b[2] < a[4] end

local function Inside(a, outer) return a[1] >= outer[1] and a[2] >= outer[2] and a[3] <= outer[3] and a[4] <= outer[4] end

-- The shown bag frames, read only (P-029). Blizzard's ContainerFrameSettingsManager:GetBagsShown() and
-- ContainerFrameUtil_EnumerateContainerFrames() fill caches lazily (ContainerFrame.lua:2615, 2367 [SRC]): called from
-- addon code while a cache is empty, they would create it tainted, and Blizzard's secure bag and AH code reads it next
-- (ADDON_ACTION_BLOCKED on posting or using items). So read the cache only if it already exists (rawget), and
-- otherwise look at the frames themselves: the combined bag, then ContainerFrameContainer.ContainerFrames in order.
local function ShownBags()
  local m = _G.ContainerFrameSettingsManager
  local cached = type(m) == "table" and rawget(m, "bagsShown")
  if type(cached) == "table" then return cached end
  local out = {}
  local combined = _G.ContainerFrameCombinedBags
  if type(combined) == "table" and combined.IsShown and combined:IsShown() then out[1] = combined end
  local c = _G.ContainerFrameContainer
  local list = type(c) == "table" and rawget(c, "ContainerFrames")
  if type(list) == "table" then
    for i = 1, 32 do
      local f = list[i]
      if f == nil then break end
      if f ~= combined and type(f) == "table" and f.IsShown and f:IsShown() then out[#out + 1] = f end
    end
  end
  return out
end
Suggest.ShownBags = ShownBags

local function BagRects()
  local out = {}
  for _, b in ipairs(ShownBags()) do
    local r = b.IsShown and b:IsShown() and Rect(b)
    if r then out[#out + 1] = r end
  end
  return out
end
Suggest.BagRects = BagRects

-- D-116 (placement): our own boxes that share the panel's edges. The post box sits under the panel (Post.lua Place)
-- and the keys banner above it (Keys.lua Banner.Show), exactly where the first two places were, so the Suggested
-- rows covered the post box mid-posting. Shown ones are kept clear like the bags, and the places move past them.
local function Shown(f) return f and f.IsShown and f:IsShown() and f or nil end
local function OurBoxes()
  local post = Shown(ns.Post and ns.Post.frame)
  local banner = Shown(ns.Keys and ns.Keys.Banner and ns.Keys.Banner.frame)
  return post, banner
end

local function Candidates()
  local panel = ns.Panel and ns.Panel.frame
  if ctx == "ah" and panel and panel:IsShown() then
    local post, banner = OurBoxes()
    return { { "TOPLEFT", post or panel, "BOTTOMLEFT", 0, -4 }, { "BOTTOMLEFT", banner or panel, "TOPLEFT", 0, 4 },
             { "TOPRIGHT", panel, "TOPLEFT", -4, 0 }, { "TOPLEFT", panel, "TOPRIGHT", 4, 0 } }
  elseif ctx == "ah" and _G.AuctionHouseFrame then
    local ah = _G.AuctionHouseFrame
    return { { "TOPLEFT", ah, "BOTTOMRIGHT", 4, 0 }, { "TOPLEFT", ah, "BOTTOMLEFT", 0, -4 },
             { "BOTTOMLEFT", ah, "TOPLEFT", 0, 4 } }
  elseif ctx == "mail" and _G.MailFrame then
    local mf = _G.MailFrame
    return { { "TOPLEFT", mf, "TOPRIGHT", 4, 0 }, { "TOPLEFT", mf, "BOTTOMLEFT", 0, -4 },
             { "TOPRIGHT", mf, "TOPLEFT", -4, 0 } }
  end
  return { { "TOP", UIParent, "TOP", 0, -150 } } -- the window closed with a sync still pending
end

local function Anchor(f)
  local cands, bags, screen = Candidates(), BagRects(), Rect(UIParent)
  if ctx == "ah" then -- D-116: the post box and the keys banner are kept clear too
    local post, banner = OurBoxes()
    for _, b in ipairs({ post or false, banner or false }) do
      local r = b and Rect(b)
      if r then bags[#bags + 1] = r end
    end
  end
  for i, c in ipairs(cands) do
    f:ClearAllPoints()
    f:SetPoint(c[1], c[2], c[3], c[4], c[5])
    local r = Rect(f)
    local clear = r ~= nil and (screen == nil or Inside(r, screen))
    for _, b in ipairs(bags) do if clear and Overlap(r, b) then clear = false end end
    if clear then f.place = i return i end
  end
  local c = cands[1]
  f:ClearAllPoints()
  f:SetPoint(c[1], c[2], c[3], c[4], c[5])
  f.place = 0 -- nowhere clear: the first place, overlapping
  return 0
end
Suggest.Anchor = Anchor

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

-- D-116: re-place the frame when one of our boxes beside it appears, disappears or changes height (Post.Update/Hide).
function Suggest.Replace() if frame and frame:IsShown() then Anchor(frame) end end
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
  -- D-110: re-place the frame when a bag opens or closes. Blizzard triggers these from ContainerFrame.lua [SRC] and
  -- runs callbacks through securecallfunction / secureexecuterange (CallbackRegistry.lua [SRC]): no taint leaks back.
  local reg = _G.EventRegistry
  if type(reg) == "table" and type(reg.RegisterCallback) == "function" then
    -- deferred a frame: OpenBag fires from the bag's OnShow, before the bag column is (re)anchored
    local function now() if frame and frame:IsShown() then Anchor(frame) end end
    local function replace()
      if C_Timer and C_Timer.After then C_Timer.After(0, now) else now() end
    end
    for _, e in ipairs({ "ContainerFrame.OpenBag", "ContainerFrame.CloseBag", "ContainerFrame.OpenAllBags",
                         "ContainerFrame.CloseAllBags" }) do
      pcall(reg.RegisterCallback, reg, e, replace, Suggest)
    end
  end
end
