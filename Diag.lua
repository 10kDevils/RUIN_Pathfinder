-- RUIN Pathfinder: memory check (/path memcheck [seconds])
-- Measures how much memory Pathfinder's handlers create while you play:
-- every event handler, frame update, timer and module function, for a short
-- while (30 seconds unless you say), then lists the busiest in chat. Off the
-- rest of the time: a wrapped handler only checks one flag.
local _, ns = ...
local D = { on = false, stats = {} }
ns.Diag = D

local count = collectgarbage

local function finish(name, before, ...)
    local s = D.stats[name]
    if not s then s = { kb = 0, n = 0 }; D.stats[name] = s end
    s.kb = s.kb + (count("count") - before)
    s.n = s.n + 1
    return ...
end

-- fn, measured under name while a check runs
function D.Hot(name, fn)
    if type(fn) ~= "function" then return fn end
    return function(...)
        if not D.on then return fn(...) end
        return finish(name, count("count"), fn(...))
    end
end

-- the module's events and timers go through D.Hot
function D.Attach(M)
    local reg = M.RegisterEvent
    if type(reg) == "function" then
        M.RegisterEvent = function(self, event, fn) return reg(self, event, D.Hot("event " .. tostring(event), fn)) end
    end
end

-- while a check runs, the functions in these tables are measured too
local function wrapAll(list)
    local undo = {}
    for label, t in pairs(list) do
        if type(t) == "table" then
            for k, v in pairs(t) do
                if type(v) == "function" and type(k) == "string" and k ~= "Print" then
                    undo[#undo + 1] = { t, k, v }
                    t[k] = D.Hot(label .. "." .. k, v)
                end
            end
        end
    end
    return function() for _, u in ipairs(undo) do u[1][u[2]] = u[3] end end
end

local function addonKB()
    if UpdateAddOnMemoryUsage and GetAddOnMemoryUsage then
        UpdateAddOnMemoryUsage()
        return GetAddOnMemoryUsage("RUIN_Pathfinder")
    end
end

function D.Run(M, secs)
    if D.on then return M:Print("A memory check is already running.") end
    secs = math.max(5, math.min(300, tonumber(secs) or 30))
    D.stats = {}
    local unwrap = wrapAll({ Pathfinder = M, QuestDB = ns.QB, Plan = ns.Plan, Group = ns.Group })
    local before, total0, t0 = addonKB(), count("count"), GetTime()
    count("stop")                       -- so the counts aren't taken back by a cleanup mid-way
    D.on = true
    M:Print(("Memory check: measuring for %d seconds. Play as you normally would."):format(secs))
    C_Timer.After(secs, function()
        D.on = false
        local made = count("count") - total0
        count("restart")
        unwrap()
        local after = addonKB()
        local took = math.max(1, GetTime() - t0)
        local rows = {}
        for name, s in pairs(D.stats) do if s.kb > 1 then rows[#rows + 1] = { name = name, kb = s.kb, n = s.n } end end
        table.sort(rows, function(a, b) return a.kb > b.kb end)
        M:Print(("Memory check done: %.1f MB made in %d s (%.1f MB a minute, all addons)."):format(made / 1024, took, made / 1024 / took * 60))
        if before and after then
            M:Print(("Pathfinder: %.1f MB at the start, %.1f MB now."):format(before / 1024, after / 1024))
        end
        for i = 1, math.min(12, #rows) do
            local r = rows[i]
            M:Print(("%2d. %s: %.0f KB in %d calls (%.1f KB each)"):format(i, r.name, r.kb, r.n, r.kb / r.n))
        end
        if #rows == 0 then M:Print("Pathfinder's handlers made almost nothing.") end
        count("collect")
        local clean = addonKB()
        if clean then M:Print(("After a cleanup: Pathfinder %.1f MB."):format(clean / 1024)) end
    end)
end
