-- Helm · edit mode (SPEC D-010, D-012): remap with the mouse on the legend itself. Never touches the action bars.
--   Drop a spell, item, macro or mount on a button -> that pad key holds it itself (this character's map).
--   Drag a button's icon off -> a copy goes on the cursor and the pad key is cleared; bars stay as they are.
--   Right-click a button (or L1/R1) -> menu: any bar slot, common actions, nothing, default. Uses the /helm set path.
--   Tabs above the legend pick the layer being edited, so no trigger needs holding.
-- Out of combat only: override bindings can't change in combat, so entering combat closes edit mode.
local _, ns = ...
local L = ns.L

local pairs, ipairs, type, format = pairs, ipairs, type, string.format

local E = { on = false, layer = "" }
ns.Edit = E
E.TABS = { "", "SHIFT-", "CTRL-", "CTRL-SHIFT-", "ALT-" }
E.REMAP_SIDES = { PADLSHOULDER = true, PADRSHOULDER = true } -- the triggers select layers; they aren't remapped here
-- Bars for the right-click menu: label, command pattern (Bindings_Camelot.xml [SRC]).
E.BARS = { { L["Main bar"], "ACTIONBUTTON%d" } }
for i, label in ipairs(ns.Map.BARLABEL) do E.BARS[#E.BARS + 1] = { label .. " " .. L["bar"], "MULTIACTIONBAR" .. i .. "BUTTON%d" } end
E.COMMON = { "JUMP", "INTERACTTARGET", "TOGGLEGAMEMENU", "STOPCASTING", "TOGGLEAUTORUN", "TARGETNEARESTENEMY",
  "TARGETPREVIOUSENEMY", "TARGETNEARESTFRIEND", "ASSISTTARGET", "FOCUSTARGET", "TARGETSELF", "TARGETPARTYMEMBER1",
  "TARGETPARTYMEMBER2", "TARGETPARTYMEMBER3", "TARGETPARTYMEMBER4", "OPENALLBAGS", "TOGGLEWORLDMAP" }

local function Say(msg) ns.Say(msg) end

function E.LayerLabel(layer)
  local n = ns.Legend.LayerName(layer)
  return n ~= "" and n or L["Base"]
end

-- What a key does on the edit layer, as an own action Helm could put on the cursor (nil if nothing bindable).
local function Holding(key)
  local cmd = ns.Map.Effective()[E.layer .. key]
  if ns.Map.Own(cmd) then return cmd end
  local b = cmd and ns.Map.Button(cmd)
  return type(b) == "table" and ns.Map.FromAction(b.action) or nil
end

-- Something on the cursor dropped on a key: the key holds it. The bars are never written (D-012).
function E.Drop(key)
  if not (E.on and GetCursorInfo()) then return false end
  local own = ns.Map.FromCursor()
  if not own then
    Say(L["Helm can hold spells, items, macros and mounts on a pad key; not that."])
    return false
  end
  ClearCursor()
  ns.Store(E.layer .. key, own)
  return true
end

-- Drag a key's icon off: a copy goes on the cursor (to drop on another key) and the key is cleared.
function E.Pickup(key)
  if not E.on then return false end
  local own = Holding(key)
  if not own then return false end
  ns.Map.PickupCopy(own)
  ns.Store(E.layer .. key, "none")
  return true
end

local function SlotTexture(cmd)
  local b = ns.Map.Button(cmd)
  local slot = type(b) == "table" and b.action or nil
  if type(slot) ~= "number" or not C_ActionBar.HasAction(slot) then return nil end
  return C_ActionBar.GetActionTexture(slot)
end

-- The right-click menu for a key on the edit layer. Every choice goes through ns.Do("set", ...) (= /helm set).
function E.BuildMenu(root, key)
  local full = E.layer .. key
  local cur = ns.Map.Effective()[full]
  local done = MenuResponse and MenuResponse.CloseAll
  local function pick(cmd) return function() ns.Do("set", full, cmd) return done end end
  local function is(cmd) return function() return cur == cmd end end
  root:CreateTitle(format("%s · %s", ns.Legend.Name(key), E.LayerLabel(E.layer)))
  for _, bar in ipairs(E.BARS) do
    local sub = root:CreateButton(bar[1])
    for i = 1, 12 do
      local cmd = format(bar[2], i)
      local r = sub:CreateRadio(format(L["Slot %d"], i), is(cmd), pick(cmd))
      local tex = SlotTexture(cmd)
      if tex and r.AddInitializer then
        r:AddInitializer(function(button)
          local t = button:AttachTexture()
          t:SetPoint("RIGHT")
          t:SetSize(16, 16)
          t:SetTexture(tex)
        end)
      end
    end
  end
  root:CreateDivider()
  for _, cmd in ipairs(E.COMMON) do root:CreateRadio(ns.Map.Label(cmd), is(cmd), pick(cmd)) end
  root:CreateDivider()
  root:CreateRadio(L["Nothing"], function() return cur == nil end, pick("none"))
  local def = ns.Map.DEFAULT[full]
  root:CreateButton(format(L["Default: %s"], def and ns.Map.Label(def) or L["nothing"]), pick("default"))
end

function E.Menu(owner, key)
  if not E.on then return end
  MenuUtil.CreateContextMenu(owner, function(_, root) E.BuildMenu(root, key) end)
end

function E.Tooltip(owner, key)
  local cmd = ns.Map.Effective()[E.layer .. key]
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip_SetTitle(GameTooltip, format("%s · %s", ns.Legend.Name(key), E.LayerLabel(E.layer)))
  GameTooltip_AddNormalLine(GameTooltip, cmd and ns.Map.Label(cmd) or L["Nothing"])
  if key == "PADLTRIGGER" or key == "PADRTRIGGER" then
    GameTooltip_AddNormalLine(GameTooltip, L["Selects a layer: use the tabs above to edit it."])
  else
    GameTooltip_AddNormalLine(GameTooltip, L["Drop a spell, item, macro or mount here: this button casts it. Your bars don't change."])
    GameTooltip_AddNormalLine(GameTooltip, L["Drag the icon off to move it. Right-click: choose what this button does."])
  end
  GameTooltip:Show()
end

local function Wire(region, key, remap)
  region:RegisterForDrag("LeftButton")
  region:SetScript("OnReceiveDrag", function() E.Drop(key) end)
  region:SetScript("OnDragStart", function() E.Pickup(key) end)
  region:SetScript("OnMouseUp", function(self, button)
    if button == "RightButton" then
      if remap then E.Menu(self, key) end
    else
      E.Drop(key) -- no-op unless something is on the cursor
    end
  end)
  region:SetScript("OnEnter", function(self) E.Tooltip(self, key) end)
  region:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- Layer tabs and a Done button, above the legend. Built once.
local function BuildTabs(f)
  local bar = CreateFrame("Frame", nil, f)
  bar:SetSize(1, 22)
  bar:SetPoint("BOTTOM", f, "TOP", 0, 2)
  bar.tabs = {}
  local prev
  local function tab(label, onClick)
    local b = CreateFrame("Button", nil, bar)
    b:SetSize(64, 22)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("LEFT", bar, "LEFT", 0, 0) end
    b.bg = b:CreateTexture(nil, "BACKGROUND")
    b.bg:SetAllPoints()
    b.bg:SetColorTexture(0, 0, 0, 0.6)
    b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    b.text:SetPoint("CENTER")
    b.text:SetText(label)
    b:SetScript("OnClick", onClick)
    prev = b
    return b
  end
  for _, layer in ipairs(E.TABS) do
    local b = tab(E.LayerLabel(layer), function() E.SetLayer(layer) end)
    b.layer = layer
    bar.tabs[#bar.tabs + 1] = b
  end
  bar.done = tab(L["Done"], function() E.Stop() end)
  bar:SetWidth(#E.TABS * 68 + 64)
  return bar
end

function E.PaintTabs()
  local bar = E.bar
  if not bar then return end
  for _, b in ipairs(bar.tabs) do
    b.text:SetText(E.LayerLabel(b.layer)) -- names follow the Xbox/PlayStation setting
    if b.layer == E.layer then b.bg:SetColorTexture(0.1, 0.6, 0.6, 0.9) else b.bg:SetColorTexture(0, 0, 0, 0.6) end
  end
end

function E.SetLayer(layer)
  E.layer = layer
  E.PaintTabs()
  ns.Legend.Refresh()
end

local function Attach(f)
  if f.editWired then return end
  for key, s in pairs(f.slots) do Wire(s, key, true) end
  for key, b in pairs(f.sides) do Wire(b, key, E.REMAP_SIDES[key] == true) end
  E.bar = BuildTabs(f)
  f.editWired = true
end

local function Interactive(on)
  local f = ns.Legend.frame
  if not f then return end
  for _, s in pairs(f.slots) do s:EnableMouse(on) end
  for _, b in pairs(f.sides) do b:EnableMouse(on) end
  if E.bar then if on then E.bar:Show() else E.bar:Hide() end end
end

function E.Start()
  if InCombatLockdown() then return Say(L["Can't edit the buttons in combat."]) end
  if not ns.Active() then return Say(L["Helm is off (or the gamepad UI is on): turn it on to edit its buttons."]) end
  E.on, E.layer = true, ""
  ns.Legend.Update()
  Attach(ns.Legend.frame)
  Interactive(true)
  E.PaintTabs()
  ns.Legend.Refresh()
  Say(L["Editing: drop spells, items, macros or mounts on a button (from the spellbook, bags or macro window; your bars don't change); drag icons off; right-click for other actions. The tabs pick the layer. Done (or /helm edit) to finish."])
end

function E.Stop(reason)
  if not E.on then return end
  E.on = false
  Interactive(false)
  GameTooltip:Hide()
  ns.Legend.Update()
  ns.Legend.Refresh()
  Say(reason or L["Editing done."])
end

function E.Toggle()
  if E.on then E.Stop() else E.Start() end
end
