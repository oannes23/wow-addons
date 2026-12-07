-- Quest reward picker (SPEC scope 1, D-004, D-008): on the reward page, label each item choice with its value, mark
-- the best and any item-level upgrade. Never selects a reward (QuestInfoFrame.itemChoice is Blizzard's alone) and
-- never completes the quest. Evaluate/Label/ChatLine are pure; Collect/Refresh read the client.
local _, ns = ...
local L = ns.L

local type, ipairs, pairs, max, format, concat, pcall = type, ipairs, pairs, math.max, string.format, table.concat, pcall
local Value = ns.Value
local Num, Str, Bool = Value.Num, Value.Str, Value.Bool
-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date, pcall, type = date, pcall, type
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end


local Rewards = {}
ns.Rewards = Rewards

local GOLD, GREEN, GREY = "ffffd200", "ff40e060", "ffa0a0a0"
local overlays = setmetatable({}, { __mode = "k" }) -- reward button -> our overlay frame

-- Sets c.value and c.exit on every choice; returns the best choice (highest value > 0, first on ties) or nil.
function Rewards.Evaluate(choices, ctx)
  ctx = ctx or {}
  local best
  for _, c in ipairs(choices) do
    c.value, c.exit = Value.Exit(c.id, c.count or 1, { deSkill = ctx.deSkill, bound = c.bound, houses = ctx.houses })
    if c.value > 0 and (not best or c.value > best.value) then best = c end
  end
  return best
end

-- Where the value comes from, in words: "AH Horde", "DE", "vendor".
function Rewards.Where(e)
  if not e then return "" end
  if e.kind == "ah" then return format(L["AH %s"], L[Value.HOUSE[e.house] or "?"]) end
  if e.kind == "de" then return L["DE"] end
  if e.kind == "vendor" then return L["vendor"] end
  return ""
end

-- The two texts on a choice button: value line (bottom right), mark (top right).
function Rewards.Label(c, isBest)
  local line
  if (c.value or 0) > 0 then
    line = format("|c%s%s|r %s", isBest and GOLD or "ffffffff", Value.Money(c.value), Rewards.Where(c.exit))
    if isBest then line = format("|c%s%s|r ", GOLD, L["BEST"]) .. line end
  elseif c.exit and c.exit.deNote then
    line = format("|c%s%s %s|r", GREY, L["DE"], Value.Money(c.exit.deNote * (c.count or 1)))
  end
  local mark
  if c.upgrade then
    mark = c.empty and format("|c%s%s|r", GREEN, L["UP (empty slot)"]) or format("|c%s%s +%d|r", GREEN, L["UP"], c.upgrade)
  end
  return line, mark
end

-- One chat line, or nil when nothing is worth saying.
function Rewards.ChatLine(choices, best)
  local parts = {}
  if best then
    parts[#parts + 1] = format(L["best value %s %s (%s)"], best.link or best.name or "?", Value.Money(best.value), Rewards.Where(best.exit))
  end
  local ups = {}
  for _, c in ipairs(choices) do
    if c.upgrade then
      ups[#ups + 1] = c.empty and format(L["%s (empty slot)"], c.link or c.name or "?")
        or format(L["%s (ilvl +%d)"], c.link or c.name or "?", c.upgrade)
    end
  end
  if #ups > 0 then parts[#parts + 1] = L["upgrade"] .. " " .. concat(ups, ", ") end
  if #parts == 0 then return nil end
  return "|cffd0b060Appraiser|r: " .. concat(parts, " · ")
end

-- ---------------------------------------------------------------------------------------------------------------
-- Client side

-- Bound once taken: the data file's flags (binds on pickup, quest item), else the client's bindType (1, 4).
function Rewards.Bound(id, link)
  local it = Value.Decode(id)
  if it and (Value.Has(it.f, Value.FLAG_BOP) or Value.Has(it.f, Value.FLAG_QUEST)) then return true end
  if C_Item and C_Item.GetItemInfo then
    local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(C_Item.GetItemInfo, link or id)
    local bt = ok and Num(bindType)
    return bt == 1 or bt == 4
  end
  return false
end

-- The reward page's item choices (undocumented C functions: pcall, P-009), and how many item choices the page has.
-- A choice whose item data hasn't arrived yet (no name) is still listed, with loading = true.
function Rewards.Collect()
  local out, items = {}, 0
  if not (GetNumQuestChoices and GetQuestItemInfo) then return out, 0 end
  local ok, n = pcall(GetNumQuestChoices)
  n = ok and Num(n) or 0
  for i = 1, n do
    local lt = 0
    if GetQuestItemInfoLootType then
      local okl, t = pcall(GetQuestItemInfoLootType, "choice", i)
      lt = okl and Num(t) or 0
    end
    if lt == 0 then -- LOOT_LIST_ITEM (currencies are not items)
      items = items + 1
      local oki, name, _, count, _, isUsable, itemID = pcall(GetQuestItemInfo, "choice", i)
      local id = oki and Num(itemID)
      if id then
        local link
        if GetQuestItemLink then
          local okk, l = pcall(GetQuestItemLink, "choice", i)
          link = okk and Str(l) or nil
        end
        name = Str(name)
        out[#out + 1] = { index = i, id = id, count = max(1, Num(count) or 1), usable = Bool(isUsable), link = link,
                          name = name, loading = not name or name == "" }
      end
    end
  end
  return out, items
end

function Rewards.Active()
  return QuestFrameRewardPanel and QuestFrameRewardPanel.IsShown and QuestFrameRewardPanel:IsShown() and true or false
end

local function Buttons()
  local rf = QuestInfoFrame and QuestInfoFrame.rewardsFrame
  return rf and type(rf.RewardButtons) == "table" and rf.RewardButtons or {}
end

local function Overlay(btn)
  local o = overlays[btn]
  if o then return o end
  o = CreateFrame("Frame", nil, btn)
  o:SetAllPoints(btn)
  o:SetFrameLevel((btn:GetFrameLevel() or 1) + 3)
  o.tint = o:CreateTexture(nil, "ARTWORK")
  o.tint:SetAllPoints(o)
  o.tint:SetColorTexture(1, 0.82, 0, 0.12)
  o.line = o:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  o.line:SetPoint("BOTTOMRIGHT", o, "BOTTOMRIGHT", -3, 2)
  o.line:SetJustifyH("RIGHT")
  o.mark = o:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  o.mark:SetPoint("TOPRIGHT", o, "TOPRIGHT", -3, -2)
  o.mark:SetJustifyH("RIGHT")
  overlays[btn] = o
  return o
end

function Rewards.Clear()
  for _, o in pairs(overlays) do o:Hide() end
end

Rewards.said = nil -- key of the last chat line (one per reward page)

function Rewards.Refresh()
  Rewards.Clear()
  if not (ns.db and Rewards.Active()) then return end
  local choices, items = Rewards.Collect()
  if items < 2 then return end -- nothing to choose between
  local loading = #choices < items -- some choices are still loading: values only, no BEST and no chat line (yet)
  for _, c in ipairs(choices) do loading = loading or c.loading end
  local ctx = ns.Ctx()
  if ns.Gear and ns.Gear.ResetWorn then ns.Gear.ResetWorn() end
  for _, c in ipairs(choices) do
    c.bound = Rewards.Bound(c.id, c.link)
    if ns.Gear then c.upgrade, c.empty = ns.Gear.Check(c.id, c.link, c.usable) end
  end
  local best = Rewards.Evaluate(choices, ctx)
  if loading then best = nil end
  local byIndex = {}
  for _, c in ipairs(choices) do byIndex[c.index] = c end
  for _, btn in ipairs(Buttons()) do
    if btn.type == "choice" and btn.objectType == "item" and btn:IsShown() then
      local c = byIndex[btn:GetID()]
      if c then
        local line, mark = Rewards.Label(c, c == best)
        local o = Overlay(btn)
        o.line:SetText(line or "")
        o.mark:SetText(mark or "")
        o.tint:SetShown(c == best)
        o:Show()
      end
    end
  end
  if ns.db.questChat and not loading then
    local key = {}
    for _, c in ipairs(choices) do key[#key + 1] = c.id end
    local qok, qid = pcall(GetQuestID or function() return 0 end)
    key = tostring(qok and Num(qid) or 0) .. ":" .. concat(key, ",")
    local text = Rewards.ChatLine(choices, best)
    if text and Rewards.said ~= key then
      Rewards.said = key
      print(Stamp() .. text)
    end
  end
end

function Rewards.Init()
  if Rewards.hooked then return end
  local function Hook()
    if Rewards.hooked or type(QuestInfo_Display) ~= "function" then return end
    hooksecurefunc("QuestInfo_Display", function(template)
      if template ~= nil and template == QUEST_TEMPLATE_REWARD then Rewards.Refresh() else Rewards.Clear() end
    end)
    if QuestFrameRewardPanel and QuestFrameRewardPanel.HookScript then -- leaving the reward page any other way
      QuestFrameRewardPanel:HookScript("OnHide", Rewards.Clear)
    end
    Rewards.hooked = true
  end
  Hook()
  if not Rewards.hooked and EventUtil and EventUtil.ContinueOnAddOnLoaded then
    EventUtil.ContinueOnAddOnLoaded("Blizzard_UIPanels_Game", Hook)
  end
end
