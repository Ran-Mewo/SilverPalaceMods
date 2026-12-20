-- MoreLikeAAA interaction prompt ("F | Sit"): moved from the middle of the screen to the
-- bottom-right corner, right above the control hints (Grab, Inspect...). It follows them: one gap
-- above the topmost hint shown, or on the hints' bottom line when there are none. Only its place
-- and size change; it keeps the game's look.
-- Settings: PromptInCorner, PromptScale, PromptGap, PromptRight.
-- Debug log (off unless LOGGING is set in MoreLikeAAA_Config): PromptLayout.txt.
--
-- The game's layout (seen in game, Dec 2026): the list UniFallView_Interacting sits in the SizeBox
-- SB_Root, which sits in the full-screen Overlay_0. Both slots are aligned right/bottom once;
-- SB_Root's padding then places the list. What you see of a list entry is smaller than the entry:
-- the frame (Image_Bg_Normal) ends before the entry's right edge and there is empty space below
-- it. Those two insets are estimated first, then measured once the prompt stands on screen.
-- The control hints stack up from the bottom: row 1 is the lowest and never moves.
local Config = require("MoreLikeAAA_Config")

local M = {}
local LOG = "PromptLayout.txt"
local SETTLE = 40 -- frames a prompt is left alone (its show animation) before it is measured
-- Estimates, in UI units at scale 1: from the list's right / bottom edge to the frame's right end
-- / its visible bottom line.
local FRAME_RIGHT, FRAME_BOTTOM = 71, 63
local FRAME_MARGIN = 0.12 -- the empty share of the frame picture's height below the visible frame
-- The control hints until seen on screen: gap below row 1, a row's height; space between rows.
local HINT_BOTTOM, HINT_HEIGHT, HINT_SPACING = 40, 62, 8

local hints = {count = 0}                        -- the hint widget, its rows shown, whether it shows
local insets = {}                                -- choices in the list -> {right, bottom}, measured
local layouts = setmetatable({}, {__mode = "k"}) -- prompt widget -> its layout; false = unknown
local active                                     -- the layout of the prompt on screen
local noted = {}

-- A line for the log (string.format), once. Nothing happens unless logs are on.
local function Note(format, ...)
  if Config.LOGGING then
    local text = string.format(format, ...)
    if not noted[text] then
      noted[text] = true
      Config.Log(LOG, text)
    end
  end
end

-- Where a widget was last drawn, as gaps in UI units: from its right edge to the panel's right
-- edge, and from its top and from its bottom edge to the panel's bottom edge. nil: not drawn yet.
local function Box(widget, panel)
  local Slate = UE.USlateBlueprintLibrary
  local geometry, screen = widget:GetCachedGeometry(), panel:GetCachedGeometry()
  local size, all = Slate.GetLocalSize(geometry), Slate.GetLocalSize(screen)
  if size.X <= 0 or size.Y <= 0 or all.X <= 0 then
    return nil
  end
  local a = Slate.AbsoluteToLocal(screen, Slate.LocalToAbsolute(geometry, UE.FVector2D(0, 0)))
  local b = Slate.AbsoluteToLocal(screen, Slate.LocalToAbsolute(geometry, size))
  return all.X - math.max(a.X, b.X), all.Y - math.min(a.Y, b.Y), all.Y - math.max(a.Y, b.Y)
end

-- Once per prompt widget: the list goes to the bottom-right corner of the screen and shrinks
-- toward that corner. Nothing is touched unless the widgets are the ones known here.
local function Layout(root)
  local view = root.UniFallView_Interacting
  local box = view:GetParent()
  local panel = box:GetParent()
  local inner, outer = view.Slot, box.Slot
  if not (panel and inner.SetVerticalAlignment and outer.SetVerticalAlignment and outer.SetPadding) then
    error("the list is not in a box in a screen panel any more")
  end
  for _, slot in ipairs({inner, outer}) do
    slot:SetHorizontalAlignment(UE.EHorizontalAlignment.HAlign_Right)
    slot:SetVerticalAlignment(UE.EVerticalAlignment.VAlign_Bottom)
  end
  local scale = Config.Number("PromptScale")
  view:SetRenderTransformPivot(UE.FVector2D(1, 1))
  view:SetRenderScale(UE.FVector2D(scale, scale))
  return {root = root, view = view, slot = outer, panel = panel}
end

-- Puts the list where it belongs now: the frame's right end PromptRight from the screen edge,
-- its bottom line one gap above the topmost hint (on the hints' bottom line without hints).
local function Place(l)
  local rows = hints.shown and hints.count or 0
  local bottom, height = HINT_BOTTOM, HINT_HEIGHT
  local row = hints.widget and hints.widget.UMG_CommonActionEntry_Operation1
  if row then
    local _, top, low = Box(row, l.panel)
    if top then
      bottom, height = low, top - low
    end
  end
  local line = bottom
  if rows > 0 then
    line = bottom + rows * (height + HINT_SPACING) - HINT_SPACING + Config.Number("PromptGap")
  end
  local scale = Config.Number("PromptScale")
  local inset = insets[l.count]
  local right = Config.Number("PromptRight") - (inset and inset.right or FRAME_RIGHT * scale)
  local down = line - (inset and inset.bottom or FRAME_BOTTOM * scale)
  local measure = not inset and l.count > 0 -- an empty list has no frame to measure
  l.settle = measure and (l.settle or SETTLE) or nil
  if l.right and math.abs(right - l.right) < 0.5 and math.abs(down - l.down) < 0.5 then
    return
  end
  local padding = UE.FMargin()
  padding.Right, padding.Bottom = right, down
  l.slot:SetPadding(padding)
  l.right, l.down = right, down
  l.settle = measure and SETTLE or nil
  Note("%d hint rows, %d choices: frame %.0f above the screen's bottom edge%s (list %.0f from the right, %.0f from the bottom)",
    rows, l.count, line, inset and "" or ", estimated", right, down)
end

-- Measures, on screen, where the frame is inside the list. With several choices the lowest counts.
local function Measure(l)
  local listRight, _, listBottom = Box(l.view, l.panel)
  local right, bottom
  for entry in pairs(l.prompt.BindIndexMap) do
    local frameRight, top, low = Box(entry:GetWidgetFromName("Image_Bg_Normal"), l.panel)
    if frameRight and (not bottom or low < bottom) then
      right, bottom = frameRight, low + (top - low) * FRAME_MARGIN
    end
  end
  if not (listRight and bottom) then
    return
  end
  right, bottom = right - listRight, bottom - listBottom
  if right > -50 and right < 400 and bottom > -50 and bottom < 400 then -- inside the list, near its corner
    insets[l.count] = {right = right, bottom = bottom}
    Note("measured with %d choices: frame ends %.1f before the list's right edge, %.1f above its bottom edge",
      l.count, right, bottom)
  end
end

-- Places the prompt on screen. An engine error ends the moving for this prompt widget.
local function Move(l)
  l.count = l.prompt.ItemCount or 1
  local ok, err = pcall(Place, l)
  if not ok then
    layouts[l.root], active = false, nil
    Note("stopped moving the prompt: %s", err)
  end
end

local function Show(self) -- the prompt opened, or its list was rebuilt
  local root = self.WidgetBP
  if not root or not Config.Flag("PromptInCorner") then
    return
  end
  local l = layouts[root]
  if l == nil then
    local ok, made = pcall(Layout, root)
    l = ok and made
    layouts[root] = l
    Note(l and "prompt list aligned to the bottom-right corner of the screen"
      or "prompt left where the game puts it: %s", made)
  end
  if l then
    l.prompt, active = self, l
    Move(l)
  end
end

function M.Wrap(C)
  Config.After(C, "OnShow", Show)
  Config.After(C, "OnListInitFinished", Show)
  Config.After(C, "OnHidden", function() active = nil end)
end

-- From the control-hint widget: its rows changed, or it was shown (true) or hidden (false).
function M.Hints(widget, count, shown)
  hints.widget, hints.count = widget, count
  if shown ~= nil then
    hints.shown = shown
  end
  if active then
    Move(active)
  end
end

-- Every frame, from the control-hint widget. Does nothing unless a prompt is on screen and either
-- its number of choices changed or it still waits to be measured.
function M.Tick()
  local l = active
  if not l then
    return
  end
  if (l.prompt.ItemCount or 1) ~= l.count then
    Move(l)
  elseif l.settle then
    l.settle = l.settle - 1
    if l.settle <= 0 then
      l.settle = nil
      pcall(Measure, l)
      Move(l)
    end
  end
end

return M
