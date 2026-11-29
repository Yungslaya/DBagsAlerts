-- Cooldown Manager auras: the one list of buffs (on you) and debuffs (yours, on the target) that Battle Buddy
-- cares about, each one watched in the game's Cooldown Manager through CooldownManagerReader.lua.
--
-- DBagsAlerts.lua hands in the list (A.Set) at login, when spells change and after a fight, never per frame.
-- Its alert code then asks A.Get(unit, key) and gets PLAIN answers:
--   up      true = the Cooldown Manager shows it, false = it shows it is gone, nil = it does not say
--           (not placed by the player, Edit Mode, a new target not read yet ...). On nil the caller keeps its own
--           cast timer, exactly as before.
--   e.lo, e.hi   seconds left, as a band (lo <= left < hi): only from Tracked Bars
--   e.seconds    the plain seconds, when the game gives them
--   e.count      stacks (Tracked Bars / Tracked Buffs)
-- A group ("any seal", "any blessing") has one watch per member: up when any member is up, gone only when
-- every member is placed and dark. Other names of the same aura go in one member (names = { ... }).
if not DBagsAlertsState then return end

local A = { list = {}, by = { player = {}, target = {} } }
DBagsAlertsState.auras = A

local function signature(s)
    local parts = { s.unit, s.key, tostring(s.stacks or "") }
    for _, m in ipairs(s.members) do
        parts[#parts + 1] = "m:" .. table.concat(m.names, "/") .. "#" .. table.concat(m.ids or {}, ",")
    end
    for _, e in ipairs(s.edges or {}) do parts[#parts + 1] = string.format("e%.2f", e) end
    return table.concat(parts, "|")
end

local function drop(e)
    for _, m in ipairs(e.m) do
        if m.up then m.up:Release() end
        if m.left then m.left:Release() end
        if m.stacks then m.stacks:Release() end
    end
    e.m = {}
end

local function build(s, sig)
    local cdm = DBagsAlertsState.cdm
    local e = { key = s.key, unit = s.unit, sig = sig, m = {} }
    local edges = {}
    for _, sec in ipairs(s.edges or {}) do
        if type(sec) == "number" and sec > 0.05 then edges[#edges + 1] = sec end
    end
    e.wantsTime, e.wantsStacks = #edges > 0, s.stacks ~= nil
    if not (cdm and cdm.Watch) then return e end
    for _, mem in ipairs(s.members) do
        local m = { name = mem.names[1] }
        local ids = mem.ids or {}
        m.up = cdm.Watch(ids, "up", nil, { unit = s.unit, names = mem.names })
        if e.wantsTime then
            m.left = cdm.Watch(ids, "left", nil, { unit = s.unit, names = mem.names, edges = edges })
        end
        if e.wantsStacks then
            m.stacks = cdm.Watch(ids, "stacks", nil, { unit = s.unit, names = mem.names, max = s.stacks })
        end
        e.m[#e.m + 1] = m
    end
    return e
end

-- The whole list at once. Watches that did not change are kept; the rest are released / made.
-- spec = { key, unit = "player" | "target", label, members = { { names = { .. }, ids = { .. } }, .. },
--          edges = { seconds, .. }, stacks = max, gone = false (never believe "not up" for this one) }
function A.Set(specs)
    local by, list = { player = {}, target = {} }, {}
    for _, s in ipairs(specs) do
        if not by[s.unit][s.key] then              -- the first one of a key wins
            local sig = signature(s)
            local e = A.by[s.unit] and A.by[s.unit][s.key]
            if e and e.sig ~= sig then drop(e); e = nil end
            if not e then e = build(s, sig) end
            e.label, e.gone = s.label or s.key, s.gone
            by[s.unit][s.key] = e
            list[#list + 1] = e
        end
    end
    for unit, old in pairs(A.by) do
        for key, e in pairs(old) do
            if by[unit][key] ~= e then drop(e) end
        end
    end
    A.by, A.list = by, list
end

local function value(w)
    if w and w.state == "ready" then return w.value end
    return nil
end

function A.Get(unit, key)
    local e = A.by[unit] and A.by[unit][key]
    if not e then return nil end
    e.lo, e.hi, e.seconds, e.count, e.active = nil, nil, nil, nil, nil
    local gone = #e.m > 0
    for i = 1, #e.m do
        local m = e.m[i]
        local v = value(m.up)
        if v == true then
            local left = value(m.left)
            if type(left) == "number" then
                e.lo, e.hi = left, m.left.hi or math.huge
                if type(m.left.seconds) == "number" then e.seconds = m.left.seconds end
            end
            local n = value(m.stacks)
            if type(n) == "number" and n >= 1 then e.count = n end
            e.active = m.name
            return true, e
        elseif v ~= false then
            gone = false
        end
    end
    if gone then return false, e end
    return nil, e
end

-- /bb cdm, second part: for each aura Battle Buddy cares about, where its answer comes from.
function A.Report(say)
    say = say or print
    local cdm = DBagsAlertsState.cdm
    if #A.list == 0 or not cdm then return end
    if not C_CooldownViewer or cdm.broken or cdm.off then
        say("Battle Buddy uses its own timers for now.")
        return
    end
    cdm.Refresh()
    local reads, add, never, waiting = {}, {}, {}, 0
    for _, e in ipairs(A.list) do
        local ready, missing, cannot, pending = {}, {}, {}, false
        local time, stacks = e.wantsTime, e.wantsStacks
        for _, m in ipairs(e.m) do
            local w = m.up
            if w.state == "ready" then
                ready[#ready + 1] = m.name
                if m.left and m.left.state ~= "ready" then time = false end
                if m.stacks and m.stacks.state ~= "ready" then stacks = false end
            elseif w.state == "pending" then pending = true
            elseif w.reason == "no-entry" then cannot[#cannot + 1] = m.name
            else missing[#missing + 1] = m.name end
        end
        local where = e.wantsTime and "Tracked Bars" or "Tracked Buffs"
        if #ready > 0 then
            local line = "  " .. e.label .. ": on/off"
            if stacks then line = line .. ", stacks" end
            if time then line = line .. ", time left" end
            if #e.m > 1 and #ready < #e.m then
                -- a group: "gone" is only known once every member is in there
                line = "  " .. e.label .. ": " .. table.concat(ready, ", ") .. " only."
                if #missing > 0 then line = line .. " Also add: " .. table.concat(missing, ", ") .. "." end
                if #cannot > 0 then line = line .. " Cannot track: " .. table.concat(cannot, ", ") .. "." end
            elseif e.wantsTime and not time then
                local more = (e.wantsStacks and not stacks) and "stacks and the time left" or "the time left"
                line = line .. ". Move it to Tracked Bars for " .. more .. " too."
            elseif e.wantsStacks and not stacks then
                line = line .. ". Move it to Tracked Buffs for stacks too."
            end
            reads[#reads + 1] = line
        elseif pending then
            waiting = waiting + 1
        elseif #missing > 0 then
            local names = #e.m > 1 and (": " .. table.concat(missing, ", ")) or ""
            add[#add + 1] = "  " .. e.label .. names .. ": add to " .. where
        else
            never[#never + 1] = e.label
        end
    end
    if #reads > 0 then
        say("Battle Buddy reads these from it (" .. #reads .. "):")
        for _, line in ipairs(reads) do say(line) end
    end
    if #add > 0 then
        say("Battle Buddy times these itself (" .. #add .. "). Add them to make it exact:")
        for _, line in ipairs(add) do say(line) end
    end
    if #never > 0 then say("The Cooldown Manager cannot track: " .. table.concat(never, ", ") .. ".") end
    if waiting > 0 then say(waiting .. " not read yet. Try again after the fight.") end
end
