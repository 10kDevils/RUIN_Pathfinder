-- RUIN Pathfinder: the waypoint pin.
--
-- A RUIN-styled marker over whatever the game is navigating to: the quest
-- you've selected in the objective tracker, a map waypoint, or Pathfinder's
-- own step. It rides the game's navigation frame (C_Navigation), so it sits
-- on the spot in the world; when the spot is off screen it waits at the edge
-- with an arrow pointing the way. Under it: what it is, how far, and roughly
-- how long on foot. A tracked quest also lists its objectives.

local _, ns = ...
local R = RUIN_API
if not R then return end
local M = R:GetModule("Pathfinder")
if not M then return end
local W = R.Widgets
local C = W.COLORS

local PIN, EDGE_ARROW, EDGE_INSET = 38, 18, 44
local RUN_SPEED = 7            -- yards per second on foot
local FAR = 600                -- shrink a little beyond this
local STEM = 26               -- the stem from the marker down to the dot
local FOOT_LIFT = 4            -- the dot sits this far above the spot
local FADE = 0.5              -- seconds to fade out in the quest's area
local NEAR = 12                -- fade the card when you're on top of it
local OBJ_LINES = 5
local CARD_MIN, CARD_MAX, PAD = 40, 250, 10   -- the card hugs its text, up to the max
-- the look's colors (the game's own to start; Customization > Waypoint > Style)
local GOLD = { 0.90, 0.72, 0.38 }
local INK = { 0.035, 0.045, 0.075 }
local built = {}       -- every pin built (the live one, the editor's preview)
local function takeLook()
    local L = ns and ns.Looks
    if not (L and M.PinStyle) then return end
    local sc = L.Scheme(M.PinStyle())
    GOLD[1], GOLD[2], GOLD[3] = sc.accent[1], sc.accent[2], sc.accent[3]
    INK[1], INK[2], INK[3] = sc.ink[1], sc.ink[2], sc.ink[3]
end
local MEDIA = "Interface\\AddOns\\RUIN_Core\\Media\\"
local GAME_PARTS = { "Icon", "Arrow", "DistanceText", "IconBorder" }

local pin, navFrame, hidGame
local events = CreateFrame("Frame")

local function opt(key, default)
    local v = M.PinSetting and M.PinSetting(key)
    if v == nil then return default end
    return v
end

-- In the area: the game says you're there (in range), or you're nearer than
-- the chosen distance.
local function inArea(yards, qid)
    -- in the tracked quest's objective area: always out of the way
    if qid and M.InQuestArea and M.InQuestArea(qid) then return true end
    if not opt("pinHideInArea", true) then return false end
    local states = Enum and Enum.NavigationState
    if states and states.InRange and C_Navigation.GetTargetState and C_Navigation.GetTargetState() == states.InRange then return true end
    local near = opt("pinHideYards", 15) or 0
    return near > 0 and yards <= near
end
M.PinInArea = inArea

local function on()
    return M.PinOn and M.PinOn() and C_Navigation and C_Navigation.GetFrame and C_SuperTrack ~= nil
end

-- How far the whole waypoint rises over a faraway spot (screen units): a
-- faraway spot's height isn't known and the game puts it low on the ground,
-- so the waypoint eases up toward the horizon: nothing close by, growing
-- from 100 yards to a twentieth of the screen at 800 yards and beyond.
local LIFT_FROM, LIFT_FULL, LIFT_SHARE = 100, 800, 0.05
function M.PinLift(yards, screenH)
    if (issecretvalue and issecretvalue(yards)) or type(yards) ~= "number" then return 0 end
    local t = ((tonumber(yards) or 0) - LIFT_FROM) / (LIFT_FULL - LIFT_FROM)
    t = math.max(0, math.min(1, t))
    return t * (screenH or 768) * LIFT_SHARE
end

local function yardsText(y)
    if y >= 1000 then return ("%.1fk yd"):format(y / 1000) end
    return ("%d yd"):format(y)
end

-- How long the trip takes at the speed you're going (on foot, mounted,
-- swimming, flying, or with a speed boost: the game's own numbers). Distance
-- is a straight line, so: on the ground you take the roads for the long part
-- and cut straight across, around what's in the way, for the last stretch;
-- flying follows the flight path's curves.
local function secret(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local lastSpeed, lastFlying = RUN_SPEED, false   -- the last speed the game would tell us (in combat it may not)
local NEAR_STRETCH = 150       -- yards you'd cut straight across to get there
local ROADS, ACROSS, FLIGHT = 1.35, 1.15, 1.25   -- the way you go, against a straight line
function M.TravelSpeed()
    local cur, run, fly, swim = 0, RUN_SPEED, nil, nil
    if GetUnitSpeed then
        local ok, a, b, c, d = pcall(GetUnitSpeed, "player")
        -- in combat, Retail 12 hides these numbers: touching one is an error,
        -- so the last speed it did tell us stands in
        if not ok or secret(a) or secret(b) or secret(c) or secret(d) then
            return lastSpeed, lastFlying
        end
        cur, run, fly, swim = tonumber(a) or 0, tonumber(b) or RUN_SPEED, tonumber(c), tonumber(d)
    end
    local function yes(f)
        if not f then return false end
        local ok, v = pcall(f, "player")
        if not ok or secret(v) then return false end
        return v and true or false
    end
    local flying = yes(UnitOnTaxi) or yes(IsFlying)
    local speed
    if flying then speed = (fly and fly > 0) and fly or run
    elseif yes(IsSwimming) then speed = (swim and swim > 0) and swim or run
    else speed = run end
    if cur > speed then speed = cur end                    -- a charge, a taxi, a boost the numbers above miss
    if not speed or speed <= 0 then speed = RUN_SPEED end
    lastSpeed, lastFlying = speed, flying and true or false
    return speed, flying and true or false
end
function M.TravelSeconds(y)
    if secret(y) or type(y) ~= "number" then return nil end
    local speed, flying = M.TravelSpeed()
    local way
    if flying then way = y * FLIGHT
    else way = math.min(y, NEAR_STRETCH) * ACROSS + math.max(0, y - NEAR_STRETCH) * ROADS end
    return way / speed
end

local function walkText(y)
    local t = M.TravelSeconds(y)
    if not t then return nil end
    local secs = math.floor(t + 0.5)
    if secs < 5 then return nil end
    if secs < 60 then return ("%d sec"):format(secs) end
    return ("%d min %02d"):format(math.floor(secs / 60), secs % 60)
end

-- What's being navigated to, as a small label, a title, and a quest id.
local function target()
    local types = Enum and Enum.SuperTrackingType
    local kind = C_SuperTrack.GetHighestPrioritySuperTrackingType and C_SuperTrack.GetHighestPrioritySuperTrackingType()
    local info = M.PinInfo and M.PinInfo()
    if types and kind == types.Quest then
        local qid = C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
        local title = qid and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(qid) or "Quest"
        local sub = (info and info.quest == qid) and ("PATHFINDER  ·  " .. info.act:upper()) or "TRACKED QUEST"
        return title, sub, qid
    end
    if info and info.title then return info.title, "PATHFINDER  ·  " .. info.act:upper(), nil end
    if types and kind == types.UserWaypoint then return "Map pin", "WAYPOINT", nil end
    return "Destination", "WAYPOINT", nil
end

local function objectives(qid)
    if not (qid and M.ObjectiveLines) then return "" end
    return M.ObjectiveLines(qid, OBJ_LINES)
end

local function fill(frame, layer, r, g, b, a)
    local t = frame:CreateTexture(nil, layer)
    t:SetColorTexture(r, g, b, a)
    return t
end

-- Show or hide (one call, so it works the same everywhere).
local function vis(r, on) if on then r:Show() else r:Hide() end end

local DISC = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local TITLE_FONTS = { small = "GameFontHighlightSmall", normal = "GameFontHighlight", large = "GameFontHighlightLarge" }

-- The look, from the Waypoint Editor's settings (all on to start).
local function look()
    return {
        card = opt("pinShowCard", true), label = opt("pinShowLabel", true), title = opt("pinShowTitle", true),
        objectives = opt("pinObjectives", true), marker = opt("pinShowMarker", true), stem = opt("pinShowStem", true),
        distance = opt("pinShowDistance", true), walk = opt("pinWalk", true), edge = opt("pinEdge", true), edgeCard = opt("pinEdgeCard", true),
        markerStyle = opt("pinMarkerStyle", "emblem"), textSize = opt("pinTextSize", "normal"),
        cardAlpha = opt("pinCardAlpha", 0.86), size = opt("pinScale", 1) or 1,
        alpha = opt("pinAlpha", 1) or 1,      -- the whole waypoint's opacity (Customization > Waypoint > Background)
    }
end
M.PinLook = look

-- One pin's frames. The live pin sits on UIParent; the Waypoint Editor
-- builds another as its preview.
local function build(parent, name)
    takeLook()
    local p = CreateFrame("Frame", name, parent)
    built[#built + 1] = p
    p:SetSize(PIN, PIN)
    if parent == UIParent then p:SetFrameStrata("LOW") end
    p:EnableMouse(false)
    p:Hide()

    -- the marker: the RUIN emblem (or a plain gold dot) on a soft shadow
    p.shadow = p:CreateTexture(nil, "BACKGROUND")
    p.shadow:SetTexture(DISC)
    p.shadow:SetVertexColor(0, 0, 0, 0.55)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.check = p:CreateTexture(nil, "OVERLAY")
    p.check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
    p.check:SetPoint("CENTER"); p.check:SetSize(PIN - 12, PIN - 12)
    p.check:Hide()

    -- a fine stem down to a small dot on the ground
    p.beam = p:CreateTexture(nil, "BACKGROUND")
    p.beam:SetColorTexture(1, 1, 1, 1)
    if p.beam.SetGradient and CreateColor then
        p.beam:SetGradient("VERTICAL", CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.15), CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.85))
    else
        p.beam:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.5)
    end
    p.beam:SetSize(1, STEM)
    p.beam:SetPoint("TOP", p, "BOTTOM", 0, 0)
    p.foot = p:CreateTexture(nil, "BACKGROUND")
    p.foot:SetTexture(DISC)
    p.foot:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 0.9)
    p.foot:SetSize(5, 5)
    p.foot:SetPoint("CENTER", p.beam, "BOTTOM", 0, 0)

    -- the edge arrow, when the spot is off screen
    p.arrow = p:CreateTexture(nil, "OVERLAY")
    if not (p.arrow.SetAtlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo("Navigation-Tracked-Arrow")
            and p.arrow:SetAtlas("Navigation-Tracked-Arrow") ~= false) then
        p.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
    end
    -- the game's arrow is drawn gold: grey first, so the style's accent shows true
    if p.arrow.SetDesaturated then p.arrow:SetDesaturated(true) end
    p.arrow:SetSize(EDGE_ARROW, EDGE_ARROW)
    p.arrow:SetVertexColor(GOLD[1], GOLD[2], GOLD[3])
    p.arrow:Hide()

    -- the card above the marker: a dark panel with a gold rule along the top
    local card = CreateFrame("Frame", nil, p)
    p.card = card
    card:SetPoint("BOTTOM", p, "TOP", 0, 7)
    card:SetSize(CARD_MIN, 40)
    card.bg = fill(card, "BACKGROUND", INK[1], INK[2], INK[3], 0.86); card.bg:SetAllPoints()
    card.top = fill(card, "BORDER", GOLD[1], GOLD[2], GOLD[3], 0.95)
    card.top:SetPoint("TOPLEFT"); card.top:SetPoint("TOPRIGHT"); card.top:SetHeight(2)
    card.edges = {}
    for _, side in ipairs({ "BOTTOM", "LEFT", "RIGHT" }) do
        local e = fill(card, "BORDER", GOLD[1], GOLD[2], GOLD[3], 0.28)
        card.edges[#card.edges + 1] = e
        if side == "BOTTOM" then e:SetPoint("BOTTOMLEFT"); e:SetPoint("BOTTOMRIGHT"); e:SetHeight(1)
        else e:SetPoint("TOP" .. side); e:SetPoint("BOTTOM" .. side); e:SetWidth(1) end
    end
    p.sub = W.Label(card, "", "GameFontNormalSmall")
    p.sub:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
    p.sub:SetWordWrap(false)
    p.title = W.Label(card, "", "GameFontHighlight")
    p.title:SetWordWrap(false)
    p.rule = fill(card, "ARTWORK", 1, 1, 1, 0.10)
    p.rule:SetHeight(1)
    p.obj = W.Label(card, "", "GameFontHighlightSmall")
    p.obj:SetJustifyV("TOP")
    p.obj:SetSpacing(3)

    -- the distance, in a small pill under the dot
    local tag = CreateFrame("Frame", nil, p)
    p.tag = tag
    tag:SetSize(80, 18)
    tag.bg = fill(tag, "BACKGROUND", INK[1], INK[2], INK[3], 0.80); tag.bg:SetAllPoints()
    tag.edge = fill(tag, "BORDER", GOLD[1], GOLD[2], GOLD[3], 0.30)
    tag.edge:SetPoint("BOTTOMLEFT"); tag.edge:SetPoint("BOTTOMRIGHT"); tag.edge:SetHeight(1)
    p.dist = W.Label(tag, "", "GameFontHighlightSmall")
    p.dist:SetPoint("CENTER", 0, 1)
    p.dist:SetJustifyH("CENTER")
    p.ruinNeedsLook = true
    return p
end

-- A new look's colors on the pins already built.
local function recolor(p)
    if p.beam.SetGradient and CreateColor then
        p.beam:SetGradient("VERTICAL", CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.15), CreateColor(GOLD[1], GOLD[2], GOLD[3], 0.85))
    else
        p.beam:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.5)
    end
    p.foot:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 0.9)
    p.arrow:SetVertexColor(GOLD[1], GOLD[2], GOLD[3])
    p.card.top:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.95)
    for _, e in ipairs(p.card.edges or {}) do e:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.28) end
    p.sub:SetTextColor(GOLD[1], GOLD[2], GOLD[3])
    p.tag.bg:SetColorTexture(INK[1], INK[2], INK[3], 0.80)
    p.tag.edge:SetColorTexture(GOLD[1], GOLD[2], GOLD[3], 0.30)
    if p.markerStyle == "dot" then p.icon:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 1) end
    -- the game's own look: edged like its tooltips
    local game = M.PinStyle and M.PinStyle() == "blizzard"
    p.card.top:SetShown(not game)
    for _, e in ipairs(p.card.edges or {}) do e:SetShown(not game) end
    p.tag.edge:SetShown(not game)
    if ns and ns.Looks then
        ns.Looks.GameEdge(p.card, game); ns.Looks.GameEdge(p.tag, game)
        ns.Looks.FitInside(p.card.bg, p.card, game); ns.Looks.FitInside(p.tag.bg, p.tag, game)
    end
end
function M.PinRestyle()
    takeLook()
    for _, p in ipairs(built) do recolor(p) end
end

-- The marker's style: the emblem, or a small gold dot.
local function paintMarker(p, lk)
    if p.markerStyle ~= lk.markerStyle then
        p.markerStyle = lk.markerStyle
        p.icon:ClearAllPoints(); p.shadow:ClearAllPoints()
        if lk.markerStyle == "dot" then
            p.icon:SetTexture(DISC); p.icon:SetVertexColor(GOLD[1], GOLD[2], GOLD[3], 1)
            p.icon:SetPoint("CENTER"); p.icon:SetSize(14, 14)
            p.shadow:SetPoint("CENTER", 0, -1); p.shadow:SetSize(20, 20)
        else
            p.icon:SetTexture(MEDIA .. "EmblemIcon"); p.icon:SetVertexColor(1, 1, 1, 1)
            p.icon:SetAllPoints()
            p.shadow:SetPoint("CENTER", 0, -1); p.shadow:SetSize(PIN + 8, PIN + 8)
        end
    end
    vis(p.icon, lk.marker); vis(p.shadow, lk.marker)
end

-- Stacks the card's parts that are on (label, title, objectives) and sizes
-- the card to its text, within limits. Returns false when nothing is on.
local function layoutCard(p, lk, hasObj)
    if p.ruinNeedsLook then p.ruinNeedsLook = nil; recolor(p) end
    local card = p.card
    local showSub, showTitle = lk.label and (p.sub:GetText() or "") ~= "", lk.title and (p.title:GetText() or "") ~= ""
    hasObj = hasObj and lk.objectives
    vis(p.sub, showSub); vis(p.title, showTitle); vis(p.obj, hasObj)
    vis(p.rule, hasObj and (showSub or showTitle))
    if not (showSub or showTitle or hasObj) then return false end
    if p.titleFont ~= lk.textSize and p.title.SetFontObject then
        p.titleFont = lk.textSize
        p.title:SetFontObject(TITLE_FONTS[lk.textSize] or TITLE_FONTS.normal)
    end
    card.bg:SetColorTexture(INK[1], INK[2], INK[3], lk.cardAlpha or 0.86)
    local function w(fs) return (fs.GetStringWidth and fs:GetStringWidth()) or 0 end
    local function h(fs) return (fs.GetStringHeight and fs:GetStringHeight()) or 12 end
    local width = math.max(showSub and w(p.sub) or 0, showTitle and w(p.title) or 0)
    p.obj:SetWidth(CARD_MAX - PAD * 2)
    if hasObj then width = math.max(width, math.min(w(p.obj), CARD_MAX - PAD * 2)) end
    width = math.max(CARD_MIN, math.min(CARD_MAX, math.ceil(width) + 2 + PAD * 2))
    p.title:SetWidth(width - PAD * 2)
    p.obj:SetWidth(width - PAD * 2)
    local y = PAD - 1
    local function place(fs, gap)
        fs:ClearAllPoints()
        fs:SetPoint("TOPLEFT", card, "TOPLEFT", PAD, -y)
        y = y + h(fs) + gap
    end
    if showSub then place(p.sub, 3) end
    if showTitle then place(p.title, 6) end
    if hasObj then
        if showSub or showTitle then
            p.rule:ClearAllPoints()
            p.rule:SetPoint("TOPLEFT", card, "TOPLEFT", PAD, -y)
            p.rule:SetPoint("RIGHT", card, "RIGHT", -PAD, 0)
            y = y + 1 + 6
        end
        place(p.obj, 0)
    end
    card:SetSize(width, y + PAD - 2)
    return true
end

-- What a pin shows, for a target: d = { title, sub, obj (text), yards,
-- clamped, angle }. Positioning is the caller's; this sets what's visible.
local function paint(p, d, lk, relayout)
    paintMarker(p, lk)
    p.tag:ClearAllPoints()
    if d.clamped then
        p.arrow:SetRotation((d.angle or 0) - math.pi / 2)
        p.arrow:Show()            -- placed below, once the parts around it are laid out
        p.beam:Hide(); p.foot:Hide()
        p.tag:SetPoint("TOP", p, "BOTTOM", 0, -6)
        -- the card at the edge too: beside the marker, on the side toward the
        -- middle of the screen, so it stays on screen
        if relayout then
            p.sub:SetText(d.sub or "")
            p.title:SetText(d.title or "")
            p.obj:SetText(d.obj or "")
            p.hasCard = layoutCard(p, lk, (d.obj or "") ~= "")
        end
        vis(p.card, lk.edgeCard and lk.card and p.hasCard and true or false)
        p.card:SetAlpha(1)
    else
        p.arrow:Hide()
        vis(p.beam, lk.stem); vis(p.foot, lk.stem)
        -- top to bottom: the card, the distance right under it, then the
        -- marker, the stem and the dot. The stack sits on the marker; without
        -- it, on top of the stem; without both, where the ground dot would be
        local base, rel, y
        if lk.marker then base, rel, y = p, "TOP", 7
        elseif lk.stem then base, rel, y = p.beam, "TOP", 4
        else base, rel, y = p.beam, "BOTTOM", 2 end
        p.card:ClearAllPoints()
        if lk.distance then
            p.tag:SetPoint("BOTTOM", base, rel, 0, y)
            p.card:SetPoint("BOTTOM", p.tag, "TOP", 0, 2)
        else
            p.card:SetPoint("BOTTOM", base, rel, 0, y)
        end
        if relayout then
            p.sub:SetText(d.sub or "")
            p.title:SetText(d.title or "")
            p.obj:SetText(d.obj or "")
            p.hasCard = layoutCard(p, lk, (d.obj or "") ~= "")
        end
        vis(p.card, lk.card and p.hasCard and true or false)
        p.card:SetAlpha((d.yards or 999) < NEAR and 0.35 or 1)
    end
    local yards = d.yards or 0
    local walk = lk.walk and walkText(yards) or nil
    p.dist:SetText(C.white .. yardsText(yards) .. "|r" .. (walk and ("   " .. C.dim .. walk .. "|r") or ""))
    local tagW = math.max(56, ((p.dist.GetStringWidth and p.dist:GetStringWidth()) or 60) + 18)
    p.tag:SetWidth(tagW)
    vis(p.tag, lk.distance)
    if d.clamped then
        -- The card: beside the marker on the side toward the middle of the
        -- screen (so it stays on screen), or in the marker's place without it.
        -- Each part's box is kept (x, y from the pin's middle, y up) so the
        -- arrow can sit right on the edge of whatever is showing.
        local cw, ch = p.card:GetWidth() or 0, p.card:GetHeight() or 0
        local tagH = p.tag:GetHeight() or 18
        local tagHalf = lk.distance and tagW / 2 or 0
        local tagTop = -PIN / 2 - 6
        local gap = math.max(6, (lk.distance and (tagW / 2 - PIN / 2) or 0) + 6)
        local above = -PIN / 2 - 2                           -- just above the distance tag
        local below = lk.distance and (tagTop - tagH - 6) or (-PIN / 2 - 6)
        local box                                            -- the card's box: x0, y0, x1, y1
        p.card:ClearAllPoints()
        if d.side == "top" then
            p.card:SetPoint("TOP", lk.distance and p.tag or p, "BOTTOM", 0, -6)
            box = { -cw / 2, below - ch, cw / 2, below }
        elseif not lk.marker and d.side == "right" then
            p.card:SetPoint("BOTTOMRIGHT", p, "CENTER", tagHalf, above)
            box = { tagHalf - cw, above, tagHalf, above + ch }
        elseif not lk.marker and d.side == "left" then
            p.card:SetPoint("BOTTOMLEFT", p, "CENTER", -tagHalf, above)
            box = { -tagHalf, above, -tagHalf + cw, above + ch }
        elseif not lk.marker then
            p.card:SetPoint("BOTTOM", p, "CENTER", 0, above)
            box = { -cw / 2, above, cw / 2, above + ch }
        elseif d.side == "right" then
            p.card:SetPoint("RIGHT", p, "LEFT", -gap, 0)
            box = { -PIN / 2 - gap - cw, -ch / 2, -PIN / 2 - gap, ch / 2 }
        elseif d.side == "left" then
            p.card:SetPoint("LEFT", p, "RIGHT", gap, 0)
            box = { PIN / 2 + gap, -ch / 2, PIN / 2 + gap + cw, ch / 2 }
        else
            p.card:SetPoint("BOTTOM", p, "TOP", 0, 7)
            box = { -cw / 2, PIN / 2 + 7, cw / 2, PIN / 2 + 7 + ch }
        end
        local parts = {}
        if lk.marker then parts[#parts + 1] = { -PIN / 2, -PIN / 2, PIN / 2, PIN / 2 } end
        if lk.distance then parts[#parts + 1] = { -tagW / 2, tagTop - tagH, tagW / 2, tagTop } end
        if p.card:IsShown() and cw > 0 then parts[#parts + 1] = box end
        local ax, ay = M.EdgeArrowSpot(parts, d.angle or 0)
        p.arrowX, p.arrowY = ax, ay
        p.arrow:ClearAllPoints()
        p.arrow:SetPoint("CENTER", p, "CENTER", ax, ay)
    end
end

-- Where the edge arrow goes: just outside the box around the parts showing
-- (each { x0, y0, x1, y1 } from the pin's middle), in the direction it points.
function M.EdgeArrowSpot(parts, angle)
    local x0, y0, x1, y1
    for _, b in ipairs(parts) do
        x0 = x0 and math.min(x0, b[1]) or b[1]; y0 = y0 and math.min(y0, b[2]) or b[2]
        x1 = x1 and math.max(x1, b[3]) or b[3]; y1 = y1 and math.max(y1, b[4]) or b[4]
    end
    if not x0 then x0, y0, x1, y1 = -PIN / 4, -PIN / 4, PIN / 4, PIN / 4 end
    local cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    local hw, hh = (x1 - x0) / 2, (y1 - y0) / 2
    local dx, dy = math.cos(angle), math.sin(angle)
    local t = math.huge
    if math.abs(dx) > 1e-6 then t = math.min(t, hw / math.abs(dx)) end
    if math.abs(dy) > 1e-6 then t = math.min(t, hh / math.abs(dy)) end
    if t == math.huge then t = 0 end
    -- the arrow's own half-width beyond the edge, along its direction
    local r = t + EDGE_ARROW / 2 + 1
    return cx + dx * r, cy + dy * r
end

local function setGameMarker(hide)
    if hide == hidGame or not SuperTrackedFrame then return end
    hidGame = hide
    for _, key in ipairs(GAME_PARTS) do
        local part = SuperTrackedFrame[key]
        if part and part.SetAlpha then part:SetAlpha(hide and 0 or 1) end
    end
end

-- The rectangle the pin stays inside: each side's boundary is a share of the
-- screen (Options: pinEdgeTop/Bottom/Left/Right, in percent), never closer to
-- the border than the edge pin needs.
local function pct(key)
    local v = tonumber(opt(key, 10)) or 10
    return math.max(0, math.min(45, v)) / 100
end
function M.EdgeBounds(w, h)
    return { left = math.max(EDGE_INSET, w * pct("pinEdgeLeft")), right = math.min(w - EDGE_INSET, w * (1 - pct("pinEdgeRight"))),
             bottom = math.max(EDGE_INSET, h * pct("pinEdgeBottom")), top = math.min(h - EDGE_INSET, h * (1 - pct("pinEdgeTop"))) }
end
-- which boundary the edge pin sits on (where its card goes)
function M.EdgeSide(x, y, b)
    if x >= b.right - 1 then return "right" end
    if x <= b.left + 1 then return "left" end
    if y >= b.top - 1 then return "top" end
    return "bottom"
end

local lastQuest, objTick, lastText = nil, 0, nil
local frameLook, frameAt, frameTarget, frameD = nil, 0, {}, {}
local function update(_, elapsed)
    if not (navFrame and C_Navigation.HasValidScreenPosition and C_Navigation.HasValidScreenPosition()) then
        pin:Hide(); return
    end
    local scale = (navFrame:GetEffectiveScale() or 1) / (UIParent:GetEffectiveScale() or 1)
    local nx, ny = navFrame:GetCenter()
    if not nx then pin:Hide(); return end
    nx, ny = nx * scale, ny * scale
    local yards = C_Navigation.GetDistance and C_Navigation.GetDistance() or 0
    -- a hidden distance (Retail 12 in combat) can't be compared or shown: keep the last one
    if secret(yards) or type(yards) ~= "number" then yards = pin and pin.lastYards or 0 else if pin then pin.lastYards = yards end end
    local clamped = C_Navigation.WasClampedToScreen and C_Navigation.WasClampedToScreen()
    -- what's tracked and the pin's settings change rarely: read them four times a second, not every frame
    local now = GetTime()
    if not frameLook or M.pinDirty or now - frameAt > 0.25 then
        frameAt = now
        frameLook = look()
        frameTarget[1], frameTarget[2], frameTarget[3] = target()
    end
    local title, sub, qid = frameTarget[1], frameTarget[2], frameTarget[3]
    local lk = frameLook
    -- the edge boundaries (Options): a spot this close to a side of the screen
    -- already counts as off screen, and the edge pin waits at that line
    local w, h = UIParent:GetWidth(), UIParent:GetHeight()
    local b = M.EdgeBounds(w, h)
    if not clamped and (nx < b.left or nx > b.right or ny < b.bottom or ny > b.top) then clamped = true end
    if clamped and not lk.edge then pin:Hide(); return end
    -- inside the quest's area the pin fades away over half a second (and back when you leave)
    local want = inArea(yards, qid) and 0 or 1
    local f = pin.fade or 0
    if f ~= want then
        local step = (elapsed or 0) / FADE
        f = want > f and math.min(want, f + step) or math.max(want, f - step)
        pin.fade = f
    end
    if f <= 0 then pin:Hide(); return end
    pin:SetAlpha(f * (lk.alpha or 1))

    pin:ClearAllPoints()
    local d = frameD                    -- one table, reused each frame
    d.title, d.sub, d.yards, d.clamped, d.angle, d.side = title, sub, yards, clamped, nil, nil
    if clamped then
        -- at the edge: pull the marker in from the border and point the arrow at the spot
        d.angle = math.atan2(ny - h / 2, nx - w / 2)
        local ex = math.max(b.left, math.min(b.right, nx))
        local ey = math.max(b.bottom, math.min(b.top, ny))
        d.side = M.EdgeSide(ex, ey, b)
        local sc = 0.8 * lk.size
        pin:SetScale(sc)
        -- keep the arrow (on the edge of the card, marker and distance) on screen too
        local m = EDGE_ARROW * sc / 2 + 4
        local ax, ay = (pin.arrowX or 0) * sc, (pin.arrowY or 0) * sc
        ex = math.max(m - math.min(0, ax), math.min(w - m - math.max(0, ax), ex))
        ey = math.max(m - math.min(0, ay), math.min(h - m - math.max(0, ay), ey))
        -- offsets are in the pin's own (scaled) units
        pin:SetPoint("CENTER", UIParent, "BOTTOMLEFT", ex / sc, ey / sc)
    else
        -- the dot at the stem's foot sits on the spot, a touch above rather than below,
        -- plus the nudge from the options (screen pixels)
        local sc = (yards > FAR and 0.85 or 1) * lk.size
        pin:SetScale(sc)
        local fx = nx + (opt("pinOffsetX", 0) or 0)
        local fy = ny + FOOT_LIFT + (opt("pinOffsetY", 0) or 0)
        -- far away the spot sits low on the ground: the whole waypoint eases up
        local lift = M.PinLift(yards, h) / sc
        pin:SetPoint("CENTER", UIParent, "BOTTOMLEFT", fx / sc, fy / sc + lift + STEM + PIN / 2)
    end

    objTick = objTick + (elapsed or 0)
    local relayout = qid ~= lastQuest or objTick > 1 or title ~= lastText or M.pinDirty
    if relayout then
        M.pinDirty = nil
        objTick, lastQuest, lastText = 0, qid, title
        d.obj = objectives(qid)
    end
    paint(pin, d, lk, relayout)
    pin:Show()
end

-- The pin hides itself when there's nothing to show, and a hidden frame gets
-- no OnUpdate, so an always-visible driver runs it. The driver also looks
-- for the game's navigation frame twice a second, in case an event is missed.
local driver = CreateFrame("Frame", nil, UIParent)
local lookTick = 0

local function detach()
    navFrame = nil
    if pin then pin:Hide() end
    setGameMarker(false)
end

local function attach()
    if not on() then return detach() end
    local f = C_Navigation.GetFrame()
    if not f then return detach() end
    if f ~= navFrame then
        navFrame = f
        if not pin then pin = build(UIParent, "RUIN_PathfinderPin") end
        pin.check:Hide()
        pin.icon:SetAlpha(1)
    end
    setGameMarker(true)
end

driver:SetScript("OnUpdate", (ns.Diag and ns.Diag.Hot or function(_, f) return f end)("waypoint pin update", function(self, elapsed)
    -- leave the game's navigation alone through a loading screen: the driver
    -- stops (hidden) and starts again once the world has settled
    if R.InTransition and R.InTransition() then
        if self and self.Hide then self:Hide() end
        return
    end
    lookTick = lookTick + (elapsed or 0)
    if lookTick > 0.5 then
        lookTick = 0
        local f = on() and C_Navigation.GetFrame() or nil
        if f ~= navFrame then if f then attach() else detach() end end
    end
    if navFrame and pin then update(nil, elapsed) end
end))

-- reached: a moment's check mark, then the game moves on (or Pathfinder does)
local function reached()
    if not pin or not pin:IsShown() then return end
    pin.check:Show()
    pin.icon:SetAlpha(0.35)
    C_Timer.After(3, function() if pin then pin.check:Hide(); pin.icon:SetAlpha(1) end end)
end

if R.Subscribe then R:Subscribe("WORLD_SETTLED", function() driver:Show() end) end

events:SetScript("OnEvent", function(_, event)
    if event == "NAVIGATION_FRAME_CREATED" then attach()
    elseif event == "NAVIGATION_FRAME_DESTROYED" then detach()
    elseif event == "NAVIGATION_DESTINATION_REACHED" then reached()
    elseif event == "PLAYER_LOGIN" or event == "SUPER_TRACKING_CHANGED" then
        frameLook = nil                 -- read what's tracked again on the next frame
        if C_Navigation and C_Navigation.GetFrame and C_Navigation.GetFrame() then attach() else detach() end
    end
end)
for _, e in ipairs({ "NAVIGATION_FRAME_CREATED", "NAVIGATION_FRAME_DESTROYED", "NAVIGATION_DESTINATION_REACHED",
                     "PLAYER_LOGIN", "SUPER_TRACKING_CHANGED" }) do
    pcall(events.RegisterEvent, events, e)
end

function M.RefreshPin()
    M.pinDirty = true
    if C_Navigation and C_Navigation.GetFrame and C_Navigation.GetFrame() then attach() else detach() end
end

M.Pin = { Update = function() if pin and navFrame then update(nil, 0) end end, Frame = function() return pin end,
    Driver = driver,
    State = function()
        return ("pin %s, attached %s, shown %s, nav frame %s, on screen %s, clamped %s, distance %s, nav state %s (2 = in range), tracking type %s"):format(
            tostring(M.PinOn and M.PinOn()), tostring(navFrame ~= nil), tostring(pin and pin:IsShown() or false),
            tostring(C_Navigation and C_Navigation.GetFrame and C_Navigation.GetFrame() ~= nil),
            tostring(C_Navigation and C_Navigation.HasValidScreenPosition and C_Navigation.HasValidScreenPosition()),
            tostring(C_Navigation and C_Navigation.WasClampedToScreen and C_Navigation.WasClampedToScreen()),
            tostring(C_Navigation and C_Navigation.GetDistance and C_Navigation.GetDistance()),
            tostring(C_Navigation and C_Navigation.GetTargetState and C_Navigation.GetTargetState()),
            tostring(C_SuperTrack and C_SuperTrack.GetHighestPrioritySuperTrackingType and C_SuperTrack.GetHighestPrioritySuperTrackingType()))
    end }

---------------------------------------------------------------------------
-- Waypoint Editor: choose what the pin shows and how it looks, with a live
-- preview of it on screen and at the screen edge. /path editor
---------------------------------------------------------------------------
local editor
local SAMPLE = {
    title = "Soothing Turtle Bisque", sub = "TRACKED QUEST", yards = 97,
    obj = C.white .. "- 6/10 Turtle Meat|r\n" .. C.white .. "- 0/1 Soothing Spices|r",
}
-- the look's settings and their defaults (Reset puts these back)
local LOOK_KEYS = { pinShowCard = true, pinShowLabel = true, pinShowTitle = true, pinObjectives = true,
    pinShowMarker = true, pinShowStem = true, pinShowDistance = true, pinWalk = true, pinEdge = true, pinEdgeCard = true,
    pinMarkerStyle = "emblem", pinTextSize = "normal", pinCardAlpha = 0.86, pinScale = 1,
    pinOffsetX = 0, pinOffsetY = 0, pinHideInArea = true, pinHideYards = 15,
    pinEdgeTop = 10, pinEdgeBottom = 10, pinEdgeLeft = 10, pinEdgeRight = 10 }

local function refreshEditor()
    if not (editor and editor:IsShown()) then return end
    local lk = look()
    -- on screen: the dot near the bottom of the preview, as it would sit on the spot
    local p = editor.preview
    if p.SetAlpha then p:SetAlpha(look().alpha or 1) end
    p:SetScale(lk.size)
    p:ClearAllPoints()
    -- the nudges move it off the shadow on the ground, as they would in the world
    local ox, oy = opt("pinOffsetX", 0) or 0, opt("pinOffsetY", 0) or 0
    p:SetPoint("CENTER", editor.area, "BOTTOM", ox / lk.size, ((64 + FOOT_LIFT + oy) / lk.size) + STEM + PIN / 2)
    paint(p, SAMPLE, lk, true)
    vis(p, true)
    -- at the edge: the marker with the arrow pointing off to the right
    local e = editor.edgePreview
    e:SetScale(0.8 * lk.size)
    e:ClearAllPoints()
    e:SetPoint("RIGHT", editor.edgeArea, "RIGHT", -56 / (0.8 * lk.size), -8 / (0.8 * lk.size))   -- room for the arrow beyond the distance
    paint(e, { yards = 420, clamped = true, angle = 0, side = "right", title = SAMPLE.title, sub = SAMPLE.sub, obj = SAMPLE.obj }, lk, true)
    vis(e, lk.edge)
    editor.edgeOff:SetText(lk.edge and "" or (C.dim .. "Off: the pin hides when the spot is off screen.|r"))
    for _, c in ipairs(editor.checks) do c:Refresh() end
    for _, row in ipairs(editor.choices) do row.sync() end
    for _, show in ipairs(editor.nudges or {}) do show() end
end

local function setLook(key, v)
    if M.SetPinSetting then M.SetPinSetting(key, v) end
    if M.RefreshPin then M.RefreshPin() end
    refreshEditor()
end

local function buildEditor()
    local f = CreateFrame("Frame", "RUIN_PathfinderWaypointEditor", UIParent)
    editor = f
    f:SetSize(980, 520)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    if W.Themed then W.Themed(f, "Pathfinder") end       -- Pathfinder's green on its controls
    W.Skin(f, "bg", 0.96, "border")
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:SetScript("OnShow", refreshEditor)
    if UISpecialFrames then table.insert(UISpecialFrames, "RUIN_PathfinderWaypointEditor") end   -- Esc closes it
    f:Hide()

    local h = W.Header(f, "Waypoint Editor")
    h:SetPoint("TOPLEFT", 14, -12)
    local hint = W.Label(f, C.dim .. "What the RUIN Waypoint shows, how it looks, and where and when it shows.|r", "GameFontHighlightSmall")
    hint:SetPoint("LEFT", h, "RIGHT", 10, 0)
    local close = W.Button(f, "x", 22, function() f:Hide() end)
    close:SetPoint("TOPRIGHT", -8, -8)
    close.tip = "Close"

    -- preview: a patch of "world" with the pin on it, and one at the screen edge
    local area = CreateFrame("Frame", nil, f)
    f.area = area
    area:SetPoint("TOPLEFT", 14, -40)
    area:SetSize(300, 290)
    local sky = area:CreateTexture(nil, "BACKGROUND")
    sky:SetAllPoints()
    sky:SetColorTexture(1, 1, 1, 1)
    if sky.SetGradient and CreateColor then
        sky:SetGradient("VERTICAL", CreateColor(0.10, 0.14, 0.09, 1), CreateColor(0.13, 0.17, 0.22, 1))
    else
        sky:SetColorTexture(0.11, 0.15, 0.14, 1)
    end
    local spot = area:CreateTexture(nil, "BORDER")
    spot:SetTexture(DISC)
    spot:SetVertexColor(0, 0, 0, 0.35)
    spot:SetSize(46, 14)
    spot:SetPoint("CENTER", area, "BOTTOM", 0, 64)
    local lbl = W.Label(area, C.dim .. "On screen|r", "GameFontHighlightSmall")
    lbl:SetPoint("TOPLEFT", 6, -5)
    f.preview = build(area)

    local edgeArea = CreateFrame("Frame", nil, f)
    f.edgeArea = edgeArea
    edgeArea:SetPoint("TOPLEFT", area, "BOTTOMLEFT", 0, -6)
    edgeArea:SetSize(300, 124)
    local esky = edgeArea:CreateTexture(nil, "BACKGROUND")
    esky:SetAllPoints()
    esky:SetColorTexture(0.10, 0.12, 0.15, 1)
    local elbl = W.Label(edgeArea, C.dim .. "Off screen (at the edge)|r", "GameFontHighlightSmall")
    elbl:SetPoint("TOPLEFT", 6, -5)
    f.edgeOff = W.Label(edgeArea, "", "GameFontHighlightSmall")
    f.edgeOff:SetPoint("CENTER", 0, -6)
    f.edgePreview = build(edgeArea)

    -- the settings
    f.checks, f.choices = {}, {}
    local X0, y = 334, -44   -- the second column; the third starts at 660
    local function section(text)
        local s = W.Label(f, C.gold .. text .. "|r", "GameFontNormal")
        s:SetPoint("TOPLEFT", X0, y)
        y = y - 20
    end
    local function check(label, key, tip, indent)
        local c = W.Check(f, label, function() return opt(key, LOOK_KEYS[key]) ~= false end, function(v) setLook(key, v) end)
        c:SetPoint("TOPLEFT", X0 + (indent and 18 or 0), y)
        c.tip = tip
        f.checks[#f.checks + 1] = c
        y = y - 22
        return c
    end
    local function choice(label, key, options)
        local l = W.Label(f, label, "GameFontHighlight")
        l:SetPoint("TOPLEFT", X0 + 2, y - 4)
        local btns = {}
        local row = { sync = function()
            local cur = opt(key, LOOK_KEYS[key])
            for _, b in ipairs(btns) do
                local on = (type(cur) == "number" and math.abs(cur - b.value) < 0.01) or cur == b.value
                if on then b:LockHighlight() else b:UnlockHighlight() end      -- the picked one is filled
            end
        end }
        for i, o in ipairs(options) do
            local b = W.Button(f, o[2], 62, function() setLook(key, o[1]) end)
            b.value, b.name = o[1], o[2]
            b:SetPoint("TOPLEFT", X0 + 104 + (i - 1) * 66, y)
            btns[i] = b
        end
        f.choices[#f.choices + 1] = row
        y = y - 26
        return row
    end

    section("Card")
    check("Card above the marker", "pinShowCard", "The dark card with what you're heading to.")
    check("Label (TRACKED QUEST, PATHFINDER...)", "pinShowLabel", "The small gold line saying what kind of target it is.", true)
    check("Name", "pinShowTitle", "The quest's or step's name.", true)
    check("Quest objectives", "pinObjectives", "A tracked quest's objectives, like the quest log.", true)
    y = y - 4
    section("Marker")
    check("Marker", "pinShowMarker", "The emblem (or dot) over the spot.")
    check("Stem and ground dot", "pinShowStem", "The fine line down to the dot on the spot.")
    check("Distance", "pinShowDistance", "How far it is, in the small tag under the dot.")
    check("Travel time", "pinWalk", "Roughly how long it takes to get there at the speed you're going (on foot, mounted, swimming or flying, with any speed boost), beside the distance: by road on the ground, straight across for the last stretch, along the flight path in the air.", true)
    check("Show at the screen edge when off screen", "pinEdge", "When the spot is behind you or off screen, the pin waits at the edge with an arrow pointing the way.")
    check("Card at the edge too", "pinEdgeCard", "The card (with the parts ticked above) beside the pin while it waits at the screen edge.", true)
    y = y - 4
    choice("Marker style", "pinMarkerStyle", { { "emblem", "Emblem" }, { "dot", "Dot" } })
    choice("Name size", "pinTextSize", { { "small", "Small" }, { "normal", "Normal" }, { "large", "Large" } })
    choice("Card", "pinCardAlpha", { { 0.55, "Light" }, { 0.86, "Normal" }, { 1, "Solid" } })
    choice("Pin size", "pinScale", { { 0.8, "Small" }, { 1, "Normal" }, { 1.25, "Large" } })

    -- third column: where it sits, when it hides, when it moves to the edge
    X0, y = 660, -44
    -- where the pin sits over the spot: nudges in screen pixels
    section("Position")
    f.nudges = {}
    local function nudge(label, key, upWord, downWord)
        local l = W.Label(f, "", "GameFontHighlight")
        l:SetPoint("TOPLEFT", X0 + 2, y - 4)
        local function show()
            local v = opt(key, 0) or 0
            l:SetText(("%s %s%s|r"):format(label, C.gold, v == 0 and "centered" or (("%d %s"):format(math.abs(v), v > 0 and upWord or downWord))))
        end
        local function set(v) setLook(key, math.max(-150, math.min(150, v))) end
        local minus = W.Button(f, "-", 24, function() set((opt(key, 0) or 0) - 5) end)
        minus:SetPoint("TOPLEFT", X0 + 170, y)
        local plus = W.Button(f, "+", 24, function() set((opt(key, 0) or 0) + 5) end)
        plus:SetPoint("LEFT", minus, "RIGHT", 2, 0)
        local zero = W.Button(f, "0", 24, function() set(0) end)
        zero:SetPoint("LEFT", plus, "RIGHT", 2, 0)
        minus.tip, plus.tip, zero.tip = "Move it " .. downWord .. " 5 pixels.", "Move it " .. upWord .. " 5 pixels.", "Back to the spot."
        f.nudges[#f.nudges + 1] = show
        y = y - 26
    end
    nudge("Up / down:", "pinOffsetY", "up", "down")
    nudge("Left / right:", "pinOffsetX", "right", "left")

    -- a number with - and + beside it
    local function stepper(label, key, default, step, lo, hi, fmt, tip)
        local l = W.Label(f, "", "GameFontHighlight")
        l:SetPoint("TOPLEFT", X0 + 2, y - 4)
        local function show() l:SetText(("%s %s" .. fmt .. "|r"):format(label, C.gold, opt(key, default) or default)) end
        local function set(v) setLook(key, math.max(lo, math.min(hi, v))) end
        local minus = W.Button(f, "-", 24, function() set((opt(key, default) or default) - step) end)
        minus:SetPoint("TOPLEFT", X0 + 170, y)
        local plus = W.Button(f, "+", 24, function() set((opt(key, default) or default) + step) end)
        plus:SetPoint("LEFT", minus, "RIGHT", 2, 0)
        minus.tip, plus.tip = tip, tip
        f.nudges[#f.nudges + 1] = show
        y = y - 26
    end

    y = y - 10
    section("Hiding")
    check("Hide when the game says you're there", "pinHideInArea", "The pin always steps aside in the tracked quest's objective area. This also hides it when the game says you've arrived, or within the distance below.")
    stepper("Hide within", "pinHideYards", 15, 5, 0, 100, "%d yd", "Nearer than this, the pin hides (0: never).")

    y = y - 10
    section("Screen edge")
    local el = W.Label(f, C.dim .. "The pin moves to the edge once the spot comes this close to that side of the screen (0%: only when it's off screen).|r", "GameFontHighlightSmall")
    el:SetPoint("TOPLEFT", X0 + 2, y)
    el:SetWidth(290)
    el:SetJustifyH("LEFT")
    y = y - 32
    local edgeTip = "Each step is 5% of the screen; 0%: only when the spot is off screen that way."
    stepper("Top:", "pinEdgeTop", 10, 5, 0, 45, "%d%%", edgeTip)
    stepper("Bottom:", "pinEdgeBottom", 10, 5, 0, 45, "%d%%", edgeTip)
    stepper("Left:", "pinEdgeLeft", 10, 5, 0, 45, "%d%%", edgeTip)
    stepper("Right:", "pinEdgeRight", 10, 5, 0, 45, "%d%%", edgeTip)

    local reset = W.Button(f, "Reset", 80, function()
        for k in pairs(LOOK_KEYS) do if M.SetPinSetting then M.SetPinSetting(k, nil) end end
        if M.RefreshPin then M.RefreshPin() end
        refreshEditor()
    end)
    reset:SetPoint("BOTTOMLEFT", 14, 12)
    reset.tip = "Everything back to how the pin first looked."
    local done = W.Button(f, "Done", 80, function() f:Hide() end)
    done:SetPoint("BOTTOMRIGHT", -14, 12)
end

function M.OpenWaypointEditor()
    if not editor then buildEditor() end
    editor:Show()
    refreshEditor()
end
M.WaypointEditor = function() return editor end
