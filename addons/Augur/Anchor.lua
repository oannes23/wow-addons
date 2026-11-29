-- Augur · the default tooltip at the cursor (SPEC D-003): a post-hook on GameTooltip_SetDefaultAnchor, GameTooltip only.
local _, ns = ...

local A = {}
ns.Anchor = A

function A.OnDefaultAnchor(tooltip, parent)
  local mode = ns.db and ns.db.anchor
  if tooltip ~= GameTooltip or not mode or mode == "off" then return end
  if mode == "world" and parent ~= nil and parent ~= UIParent and parent ~= WorldFrame then return end
  -- Blizzard's SetDefaultAnchor did SetOwner(parent, "ANCHOR_NONE") + SetPoint; nothing is on the tooltip yet.
  tooltip:ClearAllPoints()
  tooltip:SetOwner(parent or UIParent, "ANCHOR_CURSOR_RIGHT")
end

function A.Init()
  if A.hooked or type(GameTooltip_SetDefaultAnchor) ~= "function" then return end
  hooksecurefunc("GameTooltip_SetDefaultAnchor", A.OnDefaultAnchor)
  A.hooked = true
end
