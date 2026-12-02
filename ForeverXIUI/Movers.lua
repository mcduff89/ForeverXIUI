-- Drag-to-place for every ForeverXIUI frame. /fxiui move toggles it, and it
-- also turns on while Blizzard's Edit Mode is open so everything can be laid
-- out in one pass. Out of combat only: some roots hold secure buttons.
local _, ns = ...

local Movers = {}
ns.Movers = Movers

local list, byKey = {}, {}
local shown = false
local hovered

-- Grid: positions are saved as offsets from the screen centre, so rounding
-- them to the grid step keeps mirrored frames exactly even on both sides.
local function Grid()
  local g = ns.db.move or {}
  return g.snap and math.max(2, g.size or 16) or nil, g
end

local function Snap(v, step)
  if not step then return v end
  return math.floor(v / step + 0.5) * step
end

-- A frame's box in UIParent units, as offsets from the screen centre.
local function Box(f)
  local l, r, t, b = f:GetLeft(), f:GetRight(), f:GetTop(), f:GetBottom()
  if not (l and r and t and b) then return nil end
  local s = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
  local ux, uy = UIParent:GetCenter()
  return { l = l * s - ux, r = r * s - ux, t = t * s - uy, b = b * s - uy }
end

-- Frame-to-frame snap: the nearest edge (side by side with the padding gap,
-- or lined up edge to edge or centre to centre) within RANGE on each axis.
-- Returns the shift to apply to the dropped frame's centre, or nil.
local RANGE = 14
local function SnapToFrames(m, box)
  local g = ns.db.move or {}
  if g.snapFrames == false then return nil, nil end
  local pad = g.pad or 4
  local bestX, bestY
  local function Try(cur, d, want)
    if math.abs(d) <= RANGE and (not cur or math.abs(d) < math.abs(cur)) then return d end
    return cur
  end
  local mcx, mcy = (box.l + box.r) / 2, (box.t + box.b) / 2
  for _, o in ipairs(list) do
    if o ~= m and o.frame:IsShown() then
      local ob = Box(o.frame)
      if ob then
        local ocx, ocy = (ob.l + ob.r) / 2, (ob.t + ob.b) / 2
        -- Only frames near each other count, so far-off ones don't pull.
        local nearY = box.b <= ob.t + pad + RANGE and box.t >= ob.b - pad - RANGE
        local nearX = box.l <= ob.r + pad + RANGE and box.r >= ob.l - pad - RANGE
        if nearY then
          bestX = Try(bestX, (ob.r + pad) - box.l)  -- to its right
          bestX = Try(bestX, (ob.l - pad) - box.r)  -- to its left
        end
        if nearX then
          bestY = Try(bestY, (ob.b - pad) - box.t)  -- under it
          bestY = Try(bestY, (ob.t + pad) - box.b)  -- above it
        end
        if nearX or nearY then
          bestX = Try(bestX, ob.l - box.l)          -- left edges
          bestX = Try(bestX, ob.r - box.r)          -- right edges
          bestX = Try(bestX, ocx - mcx)             -- centres
          bestY = Try(bestY, ob.t - box.t)          -- tops
          bestY = Try(bestY, ob.b - box.b)          -- bottoms
          bestY = Try(bestY, ocy - mcy)             -- centres
        end
      end
    end
  end
  return bestX, bestY
end

local gridFrame
local function DrawGrid()
  local step, g = Grid()
  local size = math.max(2, g.size or 16)
  if not gridFrame then
    gridFrame = CreateFrame("Frame", nil, UIParent)
    gridFrame:SetFrameStrata("HIGH")   -- over the UI, under the movers
    gridFrame:EnableMouse(false)
    gridFrame:SetAllPoints(UIParent)
    gridFrame.lines = {}
  end
  for _, t in ipairs(gridFrame.lines) do t:Hide() end
  local n = 0
  local function Line(vertical, off, centre)
    n = n + 1
    local t = gridFrame.lines[n]
    if not t then
      t = gridFrame:CreateTexture(nil, "BACKGROUND")
      gridFrame.lines[n] = t
    end
    t:ClearAllPoints()
    if vertical then
      t:SetPoint("TOP", UIParent, "TOP", off, 0)
      t:SetPoint("BOTTOM", UIParent, "BOTTOM", off, 0)
      t:SetWidth(centre and 2 or 1)
    else
      t:SetPoint("LEFT", UIParent, "LEFT", 0, off)
      t:SetPoint("RIGHT", UIParent, "RIGHT", 0, off)
      t:SetHeight(centre and 2 or 1)
    end
    if centre then ns.Style.Fill(t, "accent", 0.7)
    else ns.Style.Fill(t, "title", (n % 4 == 0) and 0.16 or 0.08) end
    t:Show()
  end
  local w, h = UIParent:GetWidth() / 2, UIParent:GetHeight() / 2
  -- Every 4th line a little brighter, counted out from the centre lines.
  local i = 1
  while i * size <= w do Line(true, i * size, false); Line(true, -i * size, false); i = i + 1 end
  i = 1
  while i * size <= h do Line(false, i * size, false); Line(false, -i * size, false); i = i + 1 end
  Line(true, 0, true); Line(false, 0, true)
  gridFrame:SetShown(shown and g.showGrid ~= false)
end

-- default = { point, relativePoint, x, y } against UIParent.
function Movers.Register(key, label, frame, default)
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  local m = { key = key, label = label, frame = frame, default = default }

  local o = CreateFrame("Frame", nil, UIParent)
  o:SetFrameStrata("DIALOG")
  o:SetAllPoints(frame)
  o:EnableMouse(true)
  o:Hide()
  local bg = o:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  ns.Style.Fill(bg, "accentSel", 0.35)
  local edge = o:CreateTexture(nil, "BORDER")
  edge:SetPoint("TOPLEFT", -1, 1)
  edge:SetPoint("BOTTOMRIGHT", 1, -1)
  ns.Style.Fill(edge, "title", 0.8)
  edge:SetDrawLayer("BACKGROUND", -1)
  local text = ns.Style.Text(o, 11)
  text:SetPoint("CENTER")
  text:SetText(label)

  o:SetScript("OnMouseDown", function(_, button)
    if InCombatLockdown() then return end
    if button == "RightButton" then
      ns.db.positions[key] = nil
      if m.default then Movers.Apply(m)
      else ns.Print("%s reset. Type /reload to put it back in its normal spot.", label) end
      return
    end
    m.downX, m.downY = GetCursorPosition()
    m.dragging = true
    frame:StartMoving()
  end)
  o:SetScript("OnMouseUp", function(_, button)
    if not m.dragging then return end
    m.dragging = nil
    if InCombatLockdown() then return end
    frame:StopMovingOrSizing()
    -- A click without a drag opens this frame's options instead.
    local x, y = GetCursorPosition()
    if button == "LeftButton" and m.downX and math.abs(x - m.downX) + math.abs(y - m.downY) < 4 then
      Movers.Apply(m)
      if ns.OpenConfig then ns.OpenConfig(key) end
      return
    end
    Movers.Save(m)
  end)
  o:SetScript("OnEnter", function()
    hovered = m
    o:EnableKeyboard(true)
    GameTooltip:SetOwner(o, "ANCHOR_TOP")
    GameTooltip:AddLine(label)
    GameTooltip:AddLine("Drag to move. Click for its options. Right-click to reset.", 1, 1, 1)
    GameTooltip:AddLine("Arrow keys nudge 1, Shift+arrow one grid step.", 1, 1, 1)
    GameTooltip:Show()
  end)
  o:SetScript("OnLeave", function()
    if hovered == m then hovered = nil end
    o:EnableKeyboard(false)
    GameTooltip:Hide()
  end)
  -- Arrow keys while hovering nudge the frame; every other key goes on to
  -- the game as normal.
  local NUDGE = { UP = { 0, 1 }, DOWN = { 0, -1 }, LEFT = { -1, 0 }, RIGHT = { 1, 0 } }
  o:SetScript("OnKeyDown", function(self, key)
    local d = NUDGE[key]
    if not d or InCombatLockdown() then
      if not InCombatLockdown() then self:SetPropagateKeyboardInput(true) end
      return
    end
    self:SetPropagateKeyboardInput(false)
    local pos = ns.db.positions[m.key]
    if not pos then Movers.Save(m, true); pos = ns.db.positions[m.key] end
    if not pos then return end
    local step = IsShiftKeyDown() and math.max(2, (ns.db.move and ns.db.move.size) or 16) or 1
    pos[3], pos[4] = (pos[3] or 0) + d[1] * step, (pos[4] or 0) + d[2] * step
    Movers.Apply(m)
  end)

  m.overlay = o
  list[#list + 1] = m
  byKey[key] = m
  Movers.Apply(m)
  return m
end

-- Save as an offset from the screen centre, in UIParent units, so the frame's
-- own scale can change without it drifting.
function Movers.Save(m, noSnap)
  local f = m.frame
  local cx, cy = f:GetCenter()
  if not cx then return end
  local s = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
  local ux, uy = UIParent:GetCenter()
  local step = not noSnap and Grid() or nil
  local x, y = cx * s - ux, cy * s - uy
  -- Another frame's edge wins; the grid takes whichever axis is left.
  local dx, dy
  if not noSnap then
    local box = Box(f)
    if box then dx, dy = SnapToFrames(m, box) end
  end
  x = dx and (x + dx) or Snap(x, step)
  y = dy and (y + dy) or Snap(y, step)
  ns.db.positions[m.key] = { "CENTER", "CENTER", x, y }
  Movers.Apply(m)
end

-- A mover with no default (the minimap) stays where the game put it until
-- it has been dragged once.
function Movers.Apply(m)
  ns.AfterCombat("move:" .. m.key, function()
    local f = m.frame
    local pos = ns.db.positions[m.key] or m.default
    if not pos then return end
    -- Offsets are in the frame's own units, which include its parents'
    -- scale (the minimap sits inside Blizzard's scaled cluster).
    local s = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
    if not s or s == 0 then s = 1 end
    m.applying = true
    f:ClearAllPoints()
    f:SetPoint(pos[1], UIParent, pos[2], (pos[3] or 0) / s, (pos[4] or 0) / s)
    m.applying = nil
  end)
end

function Movers.Saved(key) return ns.db.positions[key] ~= nil end

function Movers.ApplyAll()
  for _, m in ipairs(list) do Movers.Apply(m) end
end

function Movers.ResetAll()
  wipe(ns.db.positions)
  Movers.ApplyAll()
end

function Movers.Show(on)
  if on and InCombatLockdown() then
    ns.Print("can't move frames in combat.")
    return
  end
  local was = shown
  shown = on and true or false
  for _, m in ipairs(list) do m.overlay:SetShown(shown) end
  if shown or gridFrame then DrawGrid() end
  -- Pretend target and casts so the empty frames can be placed.
  if was ~= shown and not ns.previewOn then ns.ForEachModule("Preview", shown) end
end

-- Redraw after the grid options change.
function Movers.RefreshGrid()
  if gridFrame or shown then DrawGrid() end
end

-- Round every saved frame to the grid in one go.
function Movers.SnapAll()
  if InCombatLockdown() then ns.Print("not in combat.") return end
  local step = math.max(2, (ns.db.move and ns.db.move.size) or 16)
  local n = 0
  for _, m in ipairs(list) do
    local pos = ns.db.positions[m.key]
    if pos then
      pos[3], pos[4] = Snap(pos[3] or 0, step), Snap(pos[4] or 0, step)
      Movers.Apply(m)
      n = n + 1
    end
  end
  ns.Print("%d frames lined up to the %d grid.", n, step)
end

function Movers.Toggle()
  Movers.Show(not shown)
  if shown then ns.Print("drag frames to move, click one for its options, right-click one to reset it. /fxiui move again to lock.") end
end

ns.On("PLAYER_REGEN_DISABLED", function()
  if shown then
    Movers.Show(false)
  end
end)

-- Follow Edit Mode. EventRegistry callbacks exist on the Mainline engine;
-- guarded in case Forever renames them.
ns.On("PLAYER_LOGIN", function()
  if EventRegistry and EventRegistry.RegisterCallback then
    pcall(EventRegistry.RegisterCallback, EventRegistry, "EditMode.Enter", function() Movers.Show(true) end, Movers)
    pcall(EventRegistry.RegisterCallback, EventRegistry, "EditMode.Exit", function() Movers.Show(false) end, Movers)
  end
end)
