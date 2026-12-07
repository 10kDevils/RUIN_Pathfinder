-- RUIN Pathfinder: quests with your group
-- In a party with other RUIN members, each one's RUIN shares their quest log
-- with the group: which quests, and how far along each objective is. The
-- Group tab shows the quests you share and who still needs which objective,
-- quests a member has that you could take too (so you can all do it), and
-- quests you have that the others don't (worth sharing).
local ADDON, ns = ...
local R = RUIN_API
if not R or (R.apiLevel or 1) < 8 then return end
local W = R.Widgets
local C = W.COLORS

local GS = {}
ns.Group = GS

local MAX_QUESTS = 25
local M
local peers = {}              -- lowercased short name -> { n, q = { [id] = { r = ready, o = { {f, n}, ... } } }, t }
local ui = {}

local function short(n) return R.Util.ShortName(n or "?") end
local function key(n) return short(n):lower() end
local function QB() return ns.QB end

-- the other members of your party: { lowercased short name = { name, level } }
function GS.Party()
    local out = {}
    if not (IsInGroup and IsInGroup()) then return out end
    for i = 1, 4 do
        local u = "party" .. i
        if UnitExists and UnitExists(u) then
            local n = UnitName(u)
            if n then out[key(n)] = { name = short(n), level = UnitLevel and UnitLevel(u) or 0 } end
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Your log, with objective progress
---------------------------------------------------------------------------
local function objectives(id)
    local out = {}
    if C_QuestLog and C_QuestLog.GetQuestObjectives then
        local ok, list = pcall(C_QuestLog.GetQuestObjectives, id)
        for _, o in ipairs(ok and list or {}) do
            out[#out + 1] = { tonumber(o.numFulfilled) or (o.finished and 1 or 0), tonumber(o.numRequired) or 1, o.text }
        end
    end
    return out
end

function GS.Mine()
    local out = {}
    for _, q in ipairs(QB() and QB().Log() or {}) do
        if #out >= MAX_QUESTS then break end
        local o = {}
        for _, x in ipairs(objectives(q.id)) do o[#o + 1] = x[1] .. "/" .. x[2] end
        out[#out + 1] = q.id
        out[#out + 1] = q.ready and 1 or 0
        out[#out + 1] = table.concat(o, ";")
    end
    return out
end

local lastSig
function GS.Send(force)
    if not (M and IsInGroup and IsInGroup()) or not next(GS.Party()) then return end
    local mine = GS.Mine()
    local sig = table.concat(mine, ",")
    if not force and sig == lastSig then return end
    lastSig = sig
    M:Send("GQLOG", { q = mine }, "PARTY", nil, R.PRIORITY.NORMAL)
end

-- a party member's log, from them
function GS.Add(d, sender)
    if type(d) ~= "table" or type(d.q) ~= "table" or type(sender) ~= "string" then return end
    if not GS.Party()[key(sender)] then return end
    local q = {}
    for i = 1, math.min(#d.q, MAX_QUESTS * 3), 3 do
        local id, ready, obj = tonumber(d.q[i]), d.q[i + 1], d.q[i + 2]
        if id and id > 0 then
            local o = {}
            for f, n in tostring(obj or ""):gmatch("(%d+)/(%d+)") do o[#o + 1] = { tonumber(f), tonumber(n) } end
            q[id] = { r = ready == 1 or ready == true, o = o }
        end
    end
    peers[key(sender)] = { n = short(sender), q = q, t = GetTime() }
    GS.Refresh()
end

-- forget members who left
local function prune()
    local party = GS.Party()
    for k in pairs(peers) do if not party[k] then peers[k] = nil end end
end

---------------------------------------------------------------------------
-- What the group has in common
---------------------------------------------------------------------------
local function title(id)
    if C_QuestLog and C_QuestLog.GetTitleForQuestID then
        local ok, t = pcall(C_QuestLog.GetTitleForQuestID, id)
        if ok and t then return t end
    end
    local qb = QB()
    return (qb and qb.Field and qb.Field(id, "name")) or ("Quest " .. id)
end
GS.Title = title

-- "3/8" for the first objective not done, or "done"
local function progress(rec)
    if not rec then return nil end
    if rec.r then return "done" end
    local f, n = 0, 0
    for _, o in ipairs(rec.o or {}) do f, n = f + math.min(o[1], o[2]), n + o[2] end
    if n == 0 then return "in progress" end
    return f .. "/" .. n
end
GS.Progress = progress

-- { shared = { { id, title, who = { {name, prog} } } }, canTake = { { id, title, from } }, share = { { id, title, missing } } }
function GS.Summary()
    prune()
    local qb = QB()
    local mine = {}
    for _, q in ipairs(qb and qb.Log() or {}) do
        local o = {}
        for _, x in ipairs(objectives(q.id)) do o[#o + 1] = { x[1], x[2] } end
        mine[q.id] = { r = q.ready, o = o }
    end
    local out = { shared = {}, canTake = {}, share = {} }
    local ids = {}
    for id in pairs(mine) do ids[id] = true end
    for _, p in pairs(peers) do for id in pairs(p.q) do ids[id] = true end end
    local me = short(UnitName and UnitName("player") or "You")
    for id in pairs(ids) do
        local who, missing = {}, {}
        if mine[id] then who[#who + 1] = { name = me, prog = progress(mine[id]), me = true } end
        for _, p in pairs(peers) do
            if p.q[id] then who[#who + 1] = { name = p.n, prog = progress(p.q[id]) } else missing[#missing + 1] = p.n end
        end
        if #who >= 2 then
            out.shared[#out.shared + 1] = { id = id, title = title(id), who = who }
        elseif mine[id] and #missing > 0 then
            out.share[#out.share + 1] = { id = id, title = title(id), missing = missing }
        elseif not mine[id] and qb and qb.CanTakeNow and qb.CanTakeNow(id) then
            out.canTake[#out.canTake + 1] = { id = id, title = title(id), from = who[1] and who[1].name or "?" }
        end
    end
    local function byTitle(a, b) return a.title < b.title end
    table.sort(out.shared, byTitle); table.sort(out.canTake, byTitle); table.sort(out.share, byTitle)
    return out
end

---------------------------------------------------------------------------
-- The Group tab
---------------------------------------------------------------------------
function GS.Build(page)
    ui.page = page
    ui.info = W.Label(page, "", "GameFontHighlightSmall")
    ui.info:SetPoint("TOPLEFT", 0, -4)
    ui.info:SetPoint("TOPRIGHT", page, "TOPRIGHT", -110, -4)
    ui.info:SetJustifyH("LEFT")
    ui.info:SetWordWrap(false)
    ui.sync = W.Button(page, "Update", 90, function() GS.Send(true); GS.Refresh() end)
    ui.sync:SetPoint("TOPRIGHT", page, "TOPRIGHT", -4, 2)
    ui.sync.tip = "Send your quest log to the group now (it's sent by itself as it changes)."
    ui.list = W.List(page, 22, function(row)
        row.a = W.Label(row, ""); row.a:SetPoint("LEFT", 6, 0); row.a:SetWidth(260); row.a:SetWordWrap(false)
        row.b = W.Label(row, "", "GameFontHighlightSmall"); row.b:SetPoint("LEFT", 270, 0); row.b:SetPoint("RIGHT", row, "RIGHT", -6, 0)
        row.b:SetWordWrap(false)
    end, function(row, e)
        if e.head then row.a:SetText(C.gold .. e.head .. "|r"); row.b:SetText(C.dim .. (e.sub or "") .. "|r"); return end
        row.a:SetText("   " .. C.white .. e.title .. "|r")
        if e.who then
            local parts = {}
            for _, w in ipairs(e.who) do
                local col = w.prog == "done" and C.good or C.white
                parts[#parts + 1] = (w.me and "You" or w.name) .. " " .. col .. w.prog .. "|r"
            end
            row.b:SetText(table.concat(parts, C.dim .. "  ·  |r"))
        elseif e.from then
            row.b:SetText(C.dim .. e.from .. " has it; you can take it too|r")
        elseif e.missing then
            row.b:SetText(C.dim .. "share it: " .. table.concat(e.missing, ", ") .. " don't have it|r")
        end
    end)
    ui.list.frame:SetPoint("TOPLEFT", 0, -28)
    ui.list.frame:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -24, 0)
    page:HookScript("OnShow", GS.Refresh)
end

function GS.Rows()
    local s = GS.Summary()
    local rows = {}
    local function section(head, sub, list)
        if #list == 0 then return end
        rows[#rows + 1] = { head = head, sub = sub }
        for _, e in ipairs(list) do rows[#rows + 1] = e end
    end
    section("Quests you share", "who still needs what", s.shared)
    section("Do it together", "a member has it and you can take it", s.canTake)
    section("Worth sharing", "you have it, they don't", s.share)
    return rows, s
end

function GS.Refresh()
    if not (ui.page and ui.page:IsVisible()) then return end
    local party = GS.Party()
    local n, heard = 0, 0
    for k in pairs(party) do n = n + 1; if peers[k] then heard = heard + 1 end end
    if n == 0 then
        ui.info:SetText(C.dim .. "Join a party: RUIN members in it share their quests here.|r")
        ui.list:SetEmptyText("Not in a party.")
        ui.list:SetItems({})
        return
    end
    ui.info:SetText(C.dim .. ("%d in your party, %d with RUIN's quest share.|r"):format(n, heard))
    ui.list:SetEmptyText(heard == 0 and "Nobody in your party has RUIN Pathfinder yet." or "No quests in common yet.")
    ui.list:SetItems((GS.Rows()))
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------
function GS.Init(module)
    M = module
    M:Listen("GQLOG", function(_, d, sender) GS.Add(d, sender) end)
    local pending = false
    local function soon(delay)
        if pending then return end
        pending = true
        C_Timer.After(delay or 3, function() pending = false; GS.Send() end)
    end
    pcall(M.RegisterEvent, M, "QUEST_LOG_UPDATE", function() soon(3) end)
    pcall(M.RegisterEvent, M, "GROUP_ROSTER_UPDATE", function()
        prune()
        lastSig = nil            -- someone new: they need the whole log
        soon(2)
        GS.Refresh()
    end)
end
