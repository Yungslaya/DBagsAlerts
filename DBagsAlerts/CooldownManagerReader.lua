-- Cooldown Manager reader: Battle Buddy's own way to see buffs and debuffs in a fight.
--
-- WHY: in combat the game hides aura data from add-ons. But the game's own Cooldown Manager (Tracked Bars,
-- Tracked Buffs, Essential, Utility) keeps showing the auras the player put there. This file only LOOKS at those
-- icons and bars. It never shows, hides, moves or refreshes anything of the Cooldown Manager: every hook is a
-- post-hook (hooksecurefunc), and all of our state lives in our own tables, never on Blizzard frames.
--
-- HOW a watch gets its answer:
--   up      the item's auraInstanceID: nil = not up, set (hidden in combat) = up. Only tested, never compared.
--   stacks  the item's count text. Out of combat it is plain ("" or "3"). In combat it is hidden, so it is fed as it
--           is into hidden StatusBars, one per count (2, 3, ...), each ranged (n-1, n): empty below n, full from n up.
--           A small frame anchored to the bar's fill gets OnSizeChanged when the fill flips; we only count the flips.
--           The game writes no count at 1 (or 0): up with no bar full = 1.
--   left    Tracked Bars only: the bar's value is the seconds left, written every frame. For each asked edge (say 3 s)
--           a hidden bar ranged just under it is sampled: held low two frames, then fed the live value three frames.
--           A flip in that window = at or above the edge. No history to lose, about 5 frames behind.
-- Anything the game does not show is UNKNOWN (nil), never a guess: Edit Mode, a hidden viewer, an item on another
-- unit, bars still settling, a count the game has not written yet.
--
-- API (DBagsAlertsState.cdm):
--   w = cdm.Watch(spellIds, what, callback, opts)
--        what: "up" | "stacks" | "left".  opts: unit = "player" (default) or "target", names = { "Flurry" } (extra
--        names to match, the spell ids' own names are matched already; byName = false turns name matching off),
--        max = 5 (stacks: highest count told apart), edges = { 3, 6 } (left: seconds, required).
--        callback(value, w) on every change of the value or of w.state / w.reason:
--          up:     true / false / nil (unknown)
--          stacks: a number (0 = not up, 1 = up with no count, w.max = that many or more) / nil
--          left:   false = not up; a number lo = at least lo seconds and under w.hi (0 = under the lowest edge,
--                  w.hi = math.huge above the highest); nil = unknown. w.seconds = the plain seconds when the game
--                  gives them (out of combat), else nil.
--        w.state: "ready" | "pending" (not read yet) | "unavailable"; w.reason when unavailable:
--          "no-api" (this client has no Cooldown Manager), "off" (switched off), "no-entry" (the Cooldown Manager
--          cannot track this spell), "not-tracked" (the player has not placed it), "cooldown-only" (stacks / left on
--          an Essential or Utility item), "icon-only" (left needs Tracked Bars), "error".
--        w.cooldownID, w.viewer (1 Tracked Bars, 2 Tracked Buffs, 3 Essential, 4 Utility), w.viewerName, w:Release().
--        Callers keep their own fallback for any state but "ready" and any nil value.
--   cdm.Status(spellIds, what, opts) -> state, reason, cooldownID, viewer      (the same answer, without a watch)
--   cdm.Find(spellIds, opts)  -> { { cooldownID, spells = {..}, name, viewer, viewerName }, ... } catalogue entries
--   cdm.List()                -> { { cooldownID, spellID, name, viewer, viewerName, up, unit }, ... } items on screen
--   cdm.Report(say)           -> prints what the Cooldown Manager tracks now (for /bb cdm)
--   cdm.Refresh()             -> read everything again now
if not DBagsAlertsState then return end

local cdm = { watches = {}, stats = { texts = 0, values = 0, refused = 0, reprimes = 0, scans = 0 } }
DBagsAlertsState.cdm = cdm

local secret = issecretvalue or function() return false end
local FRAMES = { "BuffBarCooldownViewer", "BuffIconCooldownViewer", "EssentialCooldownViewer", "UtilityCooldownViewer" }
local NAMES = { "Tracked Bars", "Tracked Buffs", "Essential", "Utility" }
cdm.VIEWERS = NAMES
local AURA_VIEWERS = 2      -- viewers 1 and 2 show auras with a count; 3 and 4 only light up
local CATEGORIES = 8        -- Enum.CooldownViewerCategory runs 0..8
local HOLD = 4              -- frames a new stack bar is held low before it may be fed
local SETTLE = 4            -- frames a flip may trail the value that caused it
local LOW_FRAMES, LIVE_FRAMES = 2, 3   -- the seconds sampler: low, then live
local NARROW = 0.01         -- seconds: how far under its edge a seconds bar starts
local RESCAN = 60           -- frames between quiet re-reads while a watch has no item

local watches = cdm.watches
local viewers, viewerIndex = {}, {}     -- index -> viewer frame (once hooked), viewer frame -> index
local itemViewer = {}                   -- item frame -> viewer index (once hooked)
local widgetItem = {}                   -- hooked count FontString / StatusBar -> its item frame
local shown, shownIn = {}, {}           -- cooldownID -> item frame showing it now, and that viewer's index
local catalogue                         -- cooldownID -> { spell ids }, read out of combat; nil until read
local nameOf = {}                       -- spell id -> name or false
local unknownTried = {}                 -- cooldownIDs seen on screen but not in the catalogue (one re-read each)
local lost = 0                          -- items whose cooldownID was hidden at the last read
local stale, dirty = true, true         -- the catalogue / the layout must be read again
local frameNo = 0
local swapNo, doubt = 0, false          -- target changes, and "the new target's auras have not arrived yet"
local driver = CreateFrame("Frame")
local events = CreateFrame("Frame")
local root, freeBars = nil, {}

-- ------------------------------------------------------------------ safety
local function tell(w)
    w.told, w.toldState, w.toldReason = true, w.state, w.reason
    if w.fn then
        local ok, err = pcall(w.fn, w.value, w)
        if not ok then cdm.callbackError = tostring(err) end
    end
end

-- A mistake in here must never spam errors in a fight: the reader switches off and every watch says so.
local function fail(err)
    if cdm.broken then return end
    cdm.broken, cdm.error = true, tostring(err)
    for i = 1, #watches do
        local w = watches[i]
        w.state, w.reason, w.item, w.value, w.hi, w.seconds = "unavailable", "error", nil, nil, nil, nil
        tell(w)
    end
end

local function guarded(fn)
    return function(...)
        if cdm.broken then return end
        local ok, err = pcall(fn, ...)
        if not ok then fail(err) end
    end
end

local function child(t, a, b)
    local x = rawget(t, a)
    if secret(x) or type(x) ~= "table" then return nil end
    local y = rawget(x, b)
    if secret(y) or type(y) ~= "table" then return nil end
    return y
end

-- ------------------------------------------------------------------ hidden bars
local function newBar(lo, hi)
    local rec = table.remove(freeBars)
    if not rec then
        if not root then
            root = CreateFrame("Frame", nil, UIParent)
            root:SetSize(20, 2)
            root:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
            root:SetAlpha(0)            -- invisible, but still laid out, so the fill still flips
            root:Show()
        end
        local bar = CreateFrame("StatusBar", nil, root)
        bar:SetSize(20, 2)
        bar:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
        bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        local clip = CreateFrame("Frame", nil, bar)
        clip:SetPoint("TOPLEFT", bar, "TOPLEFT")
        clip:SetPoint("BOTTOMRIGHT", bar:GetStatusBarTexture(), "BOTTOMRIGHT")
        rec = { bar = bar }
        -- the flip: its arguments may be hidden and are never read
        clip:SetScript("OnSizeChanged", function() rec.full = not rec.full; rec.flips = rec.flips + 1 end)
    end
    rec.lo, rec.full, rec.flips, rec.prime, rec.above = lo, false, 0, HOLD, nil
    rec.bar:SetMinMaxValues(lo, hi)
    rec.bar:SetValue(lo)
    return rec
end

-- Feed one value (plain or hidden) to every bar of a watch. False when a bar would not take it.
local function feed(w, v)
    local ok = true
    for i = 1, #w.bars do
        if not pcall(w.bars[i].bar.SetValue, w.bars[i].bar, v) then
            ok = false
            cdm.stats.refused = cdm.stats.refused + 1
        end
    end
    return ok
end

local function reprime(w)
    cdm.stats.reprimes = cdm.stats.reprimes + 1
    for i = 1, #w.bars do w.bars[i].prime = HOLD end
    w.fed, w.bad = nil, 0
end

-- ------------------------------------------------------------------ hooks (post-hooks only)
-- The count text of an item: "" or digits out of combat, a hidden value in combat.
local onText = guarded(function(fs, text)
    local item = widgetItem[fs]
    if not item then return end
    local id = rawget(item, "cooldownID")
    if secret(id) or id == nil then return end
    local held = rawget(item, "auraInstanceID")
    local blank = not secret(held) and held == nil      -- written while the item holds no aura: not a count of one
    local value, isPlain = text, false
    if not secret(text) then value, isPlain = tonumber(text) or 0, true end
    for i = 1, #watches do
        local w = watches[i]
        if w.what == "stacks" and w.item == item and w.cd == id then
            cdm.stats.texts = cdm.stats.texts + 1
            w.plain = (isPlain and not blank) and value or nil
            if w.priming then
                w.fed = nil                              -- the bars are not ready: this count is not seen
            elseif not feed(w, value) or blank then
                w.fed = nil
            elseif not w.fed then
                w.fed = frameNo                          -- read SETTLE frames from here
            end
        end
    end
end)

-- A Tracked Bars item's bar: the seconds left, every frame while the aura is up.
local onBarValue = guarded(function(bar, v)
    local item = widgetItem[bar]
    if not item then return end
    local id = rawget(item, "cooldownID")
    if secret(id) or id == nil then return end
    for i = 1, #watches do
        local w = watches[i]
        if w.what == "left" and w.item == item and w.cd == id then
            cdm.stats.values = cdm.stats.values + 1
            if secret(v) then w.seconds = nil
            elseif type(v) == "number" then w.seconds = v end
            w.pushedAt = frameNo
            if w.phase and w.phase >= LOW_FRAMES and feed(w, v) and not w.liveAt then
                w.liveAt = w.phase                       -- the first live value of this sample
            end
        end
    end
end)

-- A Tracked Buffs icon switched to another linked aura and wrote no count for it.
local onMarkDirty = guarded(function(item)
    for i = 1, #watches do
        local w = watches[i]
        if w.what == "stacks" and w.item == item then w.fed, w.plain = nil, nil end
    end
end)

local function wake() dirty = true end
local onLayout = guarded(wake)

local function hookItem(item, k)
    if itemViewer[item] then return end
    itemViewer[item] = k
    if k > AURA_VIEWERS then return end
    local fs = child(item, "Applications", "Applications") or child(item, "Icon", "Applications")
    if fs and type(fs.SetText) == "function" then
        widgetItem[fs] = item
        hooksecurefunc(fs, "SetText", onText)
    end
    local bar = rawget(item, "Bar")
    if not secret(bar) and type(bar) == "table" and type(bar.SetValue) == "function" then
        widgetItem[bar] = item
        hooksecurefunc(bar, "SetValue", onBarValue)
    end
    if k == 2 and type(item.MarkDirty) == "function" then
        hooksecurefunc(item, "MarkDirty", onMarkDirty)
    end
end

-- A viewer handed out an item frame. Its cooldownID is set a little later, so just hook it and read next frame.
local onAcquire = guarded(function(viewer, item)
    local k = viewerIndex[viewer]
    if k and type(item) == "table" then hookItem(item, k) end
    dirty = true
end)

local function viewerFrame(k)
    local v = viewers[k]
    if v then return v end
    v = _G[FRAMES[k]]
    if type(v) ~= "table" or type(v.OnAcquireItemFrame) ~= "function" then return nil end
    if not cdm.used then return v end                    -- nobody watches yet: look, hook nothing
    viewers[k], viewerIndex[v] = v, k
    hooksecurefunc(v, "OnAcquireItemFrame", onAcquire)
    if type(v.RefreshData) == "function" then hooksecurefunc(v, "RefreshData", onLayout) end
    return v
end

-- ------------------------------------------------------------------ reading the Cooldown Manager
-- Every item on the four viewers: cooldownID -> item. Fine in combat too.
local function scan()
    cdm.stats.scans = cdm.stats.scans + 1
    for cd in pairs(shown) do shown[cd], shownIn[cd] = nil, nil end
    lost = 0
    local any = false
    for k = 1, #FRAMES do
        local v = viewerFrame(k)
        local pool = v and rawget(v, "itemFramePool")
        if v then any = true end
        if pool and not secret(pool) and type(pool.EnumerateActive) == "function" then
            for item in pool:EnumerateActive() do
                if cdm.used then hookItem(item, k) end
                local id = rawget(item, "cooldownID")
                if secret(id) then
                    lost = lost + 1                      -- it shows something, but the game will not say what
                elseif id ~= nil and shown[id] == nil then
                    shown[id], shownIn[id] = item, k
                end
            end
        end
    end
    return any
end

local function addSpell(list, id)
    if secret(id) or type(id) ~= "number" or id <= 0 then return end
    for i = 1, #list do if list[i] == id then return end end
    list[#list + 1] = id
end

-- Every entry the Cooldown Manager can show and the spells it names. Out of combat only.
local function readCatalogue()
    local CV = C_CooldownViewer
    local cat = {}
    for c = 0, CATEGORIES do
        local ok, set = pcall(CV.GetCooldownViewerCategorySet, c, true)
        if ok and not secret(set) and type(set) == "table" then
            for n = 1, #set do
                local id = set[n]
                if not secret(id) and id ~= nil and not cat[id] then
                    local spells = {}
                    cat[id] = spells
                    local okI, info = pcall(CV.GetCooldownViewerCooldownInfo, id)
                    if okI and not secret(info) and type(info) == "table" then
                        addSpell(spells, info.spellID)
                        addSpell(spells, info.overrideSpellID)
                        addSpell(spells, info.overrideTooltipSpellID)
                        local links = info.linkedSpellIDs
                        if not secret(links) and type(links) == "table" then
                            for j = 1, #links do addSpell(spells, links[j]) end
                        end
                    end
                end
            end
        end
    end
    catalogue, stale = cat, false
end

local function isOff(anyViewer)
    if C_CVar and C_CVar.GetCVarBool then
        local ok, on = pcall(C_CVar.GetCVarBool, "cooldownViewerEnabled")
        if ok and not secret(on) and on == false then return true end
    end
    if C_CooldownViewer.IsCooldownViewerAvailable then
        local ok, avail = pcall(C_CooldownViewer.IsCooldownViewerAvailable)
        if ok and not secret(avail) and avail == false then return true end
    end
    return not anyViewer
end

local function spellName(id)
    local n = nameOf[id]
    if n == nil then
        n = false
        if C_Spell and C_Spell.GetSpellName then
            local ok, got = pcall(C_Spell.GetSpellName, id)
            if ok and not secret(got) and type(got) == "string" and got ~= "" then n = got end
        end
        nameOf[id] = n
    end
    return n
end

local function matches(spells, ids, names)
    for i = 1, #spells do
        if ids[spells[i]] then return true end
        if names then
            local n = spellName(spells[i])
            if n and names[n] then return true end
        end
    end
    return false
end

-- The answer for one set of spells: state, reason, cooldownID, viewer index.
local function resolve(ids, names, what)
    if cdm.broken then return "unavailable", "error" end
    if not C_CooldownViewer then return "unavailable", "no-api" end
    if cdm.off then return "unavailable", "off" end
    if not catalogue then return "pending" end
    local cd, k, known
    for id, spells in pairs(catalogue) do
        if matches(spells, ids, names) then
            known = true
            local p = shownIn[id]
            if p and (not k or p < k or (p == k and id < cd)) then cd, k = id, p end
        end
    end
    if not cd then
        if lost > 0 then return "pending" end            -- a hidden item could be ours
        return "unavailable", known and "not-tracked" or "no-entry"
    end
    if what ~= "up" and k > AURA_VIEWERS then return "unavailable", "cooldown-only", cd, k end
    if what == "left" and k ~= 1 then return "unavailable", "icon-only", cd, k end
    return "ready", nil, cd, k
end

local function place()
    for i = 1, #watches do
        local w = watches[i]
        local state, reason, cd, k = resolve(w.ids, w.names, w.what)
        local item = state == "ready" and shown[cd] or nil
        if item ~= w.item or cd ~= w.cd then
            -- another item: what was read from the last one says nothing about this one
            w.up, w.fed, w.plain, w.seconds, w.pushedAt, w.phase, w.band = nil, nil, nil, nil, nil, nil, nil
        end
        w.state, w.reason, w.cd, w.viewer, w.item = state, reason, cd, k, item
        w.cooldownID, w.viewerName = cd, k and NAMES[k] or nil
    end
end

local function read()
    dirty = false
    if cdm.broken or not C_CooldownViewer then place() return end
    local any = scan()
    cdm.off = isOff(any)
    if stale and not cdm.off and not InCombatLockdown() then readCatalogue() end
    if catalogue then
        for cd in pairs(shown) do
            if not catalogue[cd] and not unknownTried[cd] then
                unknownTried[cd] = true                  -- on screen but not in our list: the list is old
                stale, dirty = true, true
            end
        end
    end
    place()
end
local safeRead = guarded(read)

-- ------------------------------------------------------------------ one frame of a watch
-- Does the item's data flow? Not while its viewer is hidden or in Edit Mode (placeholder data).
local function live(item)
    local v = viewers[itemViewer[item]]
    if not v then return false end
    local editing = rawget(v, "isEditing")
    if secret(editing) or editing then return false end
    local vis = v:IsVisible()
    return not secret(vis) and vis == true
end

local function presence(w)
    local item = w.item
    if not item then return nil end
    local id = rawget(item, "cooldownID")
    if secret(id) or id ~= w.cd then dirty = true return nil end     -- the pooled frame shows something else now
    if not live(item) then return nil end
    local a = rawget(item, "auraInstanceID")
    if secret(a) or a ~= nil then
        local u = rawget(item, "auraDataUnit")
        if secret(u) or u ~= w.unit then return nil end                -- lit for another unit: says nothing of ours
        w.litAt = swapNo
        return true
    end
    -- right after a target change a dark item says nothing about the new target yet
    if w.unit == "target" and doubt and w.litAt ~= swapNo then return nil end
    return false
end

local function stackCount(w)        -- from the bars: 1 + how many are full, or nil when they disagree
    local n = 1
    for i = 1, #w.bars do
        if w.bars[i].full then
            if n ~= i then return nil end
            n = i + 1
        end
    end
    return n
end

local function stepStacks(w, up)
    local priming = false
    for i = 1, #w.bars do
        local rec = w.bars[i]
        if rec.prime > 0 then
            rec.bar:SetValue(rec.lo)
            rec.prime = rec.prime - 1
            if rec.prime == 0 then rec.full = false else priming = true end
        end
    end
    if w.priming and not priming and w.plain then
        if feed(w, w.plain) then w.fed = frameNo end     -- a plain count is safe to keep: hand it to the new bars
    end
    w.priming = priming
    if priming then w.fed = nil end
    if up ~= true then
        w.fed, w.plain = nil, nil
        if up == false then return 0 end
        return nil
    end
    local settled = w.fed and frameNo - w.fed >= SETTLE
    local n = settled and stackCount(w) or nil
    if w.plain then
        -- out of combat the game says the count plainly; the bars must agree, or they start over
        local want = math.min(math.max(w.plain, 1), w.max)
        if settled and frameNo - w.fed > SETTLE + 2 and n ~= want and not priming then reprime(w) end
        return math.max(w.plain, 1)
    end
    if not settled then return nil end
    if n then w.bad = 0 return n end
    w.bad = (w.bad or 0) + 1                             -- the flips of one change can land in two frames
    if w.bad > SETTLE + 2 then reprime(w) return nil end
    return w.value
end

local function bandOf(w, test)
    local lo, hi = 0, math.huge
    for i = 1, #w.edges do
        if test(i) then lo = w.edges[i] else hi = w.edges[i] break end
    end
    return lo, hi
end

local function stepLeft(w, up)
    if up ~= true then
        w.phase, w.band, w.seconds = nil, nil, nil
        if up == false then return false end
        return nil
    end
    -- the sampler: frames 0..LOW-1 held low, frames LOW..LOW+LIVE-1 fed live, then read
    local phase = (w.phase or -1) + 1
    if phase >= LOW_FRAMES + LIVE_FRAMES then
        -- a live value must have come early enough for its flip to have arrived
        if w.liveAt and w.liveAt < LOW_FRAMES + LIVE_FRAMES - 1 then
            local okBand, last = true, true
            for i = 1, #w.bars do
                local above = w.bars[i].flips > 0
                if above and not last then okBand = false end
                w.bars[i].above, last = above, above
            end
            if okBand then
                local lo, hi = bandOf(w, function(i) return w.bars[i].above end)
                w.band = { lo, hi }
            end
        else
            w.band = nil
        end
        phase = 0
    end
    if phase < LOW_FRAMES then
        for i = 1, #w.bars do w.bars[i].bar:SetValue(w.bars[i].lo) end
    elseif phase == LOW_FRAMES then
        for i = 1, #w.bars do w.bars[i].flips = 0 end
        w.liveAt = nil
    end
    w.phase = phase
    if w.pushedAt and frameNo - w.pushedAt > LOW_FRAMES + LIVE_FRAMES then w.seconds = nil end   -- the bar went quiet
    if w.seconds then
        local s = w.seconds
        local lo, hi = bandOf(w, function(i) return s >= w.edges[i] end)
        w.hi = hi
        return lo
    end
    if w.band then
        w.hi = w.band[2]
        return w.band[1]
    end
    return nil
end

local function step(w)
    local value
    local oldHi = w.hi
    w.hi = nil
    if w.state == "ready" then
        local up = presence(w)
        w.up = up
        if w.what == "up" then value = up
        elseif w.what == "stacks" then value = stepStacks(w, up)
        else value = stepLeft(w, up) end
    elseif w.what == "stacks" then
        stepStacks(w, nil)                               -- keep new bars priming while we wait
    end
    if not w.told or value ~= w.value or w.hi ~= oldHi or w.state ~= w.toldState or w.reason ~= w.toldReason then
        w.value = value
        tell(w)
    end
end

local onUpdate = guarded(function()
    frameNo = frameNo + 1
    if lost > 0 and frameNo % 10 == 0 then dirty = true end             -- a hidden entry: look again soon
    if not dirty and frameNo % RESCAN == 0 then
        for i = 1, #watches do
            if watches[i].state ~= "ready" then dirty = true break end   -- a change no hook or event told us
        end
    end
    if dirty then read() end
    for i = 1, #watches do
        if cdm.broken then return end
        step(watches[i])
    end
end)

-- ------------------------------------------------------------------ the API
local function sets(spellIds, opts)
    local ids, names = {}, nil
    if type(spellIds) == "number" then spellIds = { spellIds } end
    for _, id in ipairs(spellIds or {}) do
        if type(id) == "number" then ids[id] = true end
    end
    if not (opts and opts.byName == false) then
        names = {}
        for id in pairs(ids) do
            local n = spellName(id)
            if n then names[n] = true end
        end
        for _, n in ipairs(opts and opts.names or {}) do names[n] = true end
    end
    return ids, names
end

local function release(w)
    for i = #watches, 1, -1 do
        if watches[i] == w then table.remove(watches, i) end
    end
    for i = 1, #(w.bars or {}) do freeBars[#freeBars + 1] = w.bars[i] end
    w.bars, w.item, w.fn, w.released, w.value, w.state, w.reason = {}, nil, nil, true, nil, "unavailable", "released"
    if #watches == 0 then driver:SetScript("OnUpdate", nil) end
end

function cdm.Watch(spellIds, what, fn, opts)
    if what ~= "up" and what ~= "stacks" and what ~= "left" then error("cdm.Watch: what must be up, stacks or left", 2) end
    opts = opts or {}
    local w = { what = what, fn = fn, unit = opts.unit or "player", state = "pending", bars = {}, Release = release }
    w.ids, w.names = sets(spellIds, opts)
    if what == "stacks" then
        w.max = math.max(1, math.floor(tonumber(opts.max) or 5))
        for n = 2, w.max do w.bars[#w.bars + 1] = newBar(n - 1, n) end
        w.priming = #w.bars > 0
    elseif what == "left" then
        w.edges = {}
        for _, e in ipairs(opts.edges or {}) do
            if type(e) == "number" and e > NARROW then w.edges[#w.edges + 1] = e end
        end
        table.sort(w.edges)
        if #w.edges == 0 then error("cdm.Watch: left needs opts.edges (seconds)", 2) end
        for i = 1, #w.edges do w.bars[i] = newBar(w.edges[i] - NARROW, w.edges[i]) end
    end
    watches[#watches + 1] = w
    cdm.used = true
    safeRead()                                           -- w.state is right when Watch returns; the callback comes next frame
    driver:SetScript("OnUpdate", onUpdate)
    return w
end

function cdm.Refresh()
    stale = stale or not InCombatLockdown()
    safeRead()
end

function cdm.Status(spellIds, what, opts)
    cdm.Refresh()
    local ids, names = sets(spellIds, opts)
    local state, reason, cd, k = resolve(ids, names, what or "up")
    return state, reason, cd, k
end

function cdm.Find(spellIds, opts)
    cdm.Refresh()
    local ids, names = sets(spellIds, opts)
    local out = {}
    for id, spells in pairs(catalogue or {}) do
        if matches(spells, ids, names) then
            local k = shownIn[id]
            out[#out + 1] = { cooldownID = id, spells = spells, name = spells[1] and spellName(spells[1]) or nil,
                              viewer = k, viewerName = k and NAMES[k] or nil }
        end
    end
    table.sort(out, function(a, b) return a.cooldownID < b.cooldownID end)
    return out
end

function cdm.List()
    cdm.Refresh()
    local out = {}
    if cdm.broken then return out end
    for cd, item in pairs(shown) do
        local spells = catalogue and catalogue[cd] or {}
        local up, unit
        local a = rawget(item, "auraInstanceID")
        if secret(a) or a ~= nil then
            up = true
            local u = rawget(item, "auraDataUnit")
            if not secret(u) and type(u) == "string" then unit = u end
        else
            up = false
        end
        out[#out + 1] = { cooldownID = cd, spellID = spells[1], name = spells[1] and spellName(spells[1]) or nil,
                          viewer = shownIn[cd], viewerName = NAMES[shownIn[cd]], up = up, unit = unit }
    end
    table.sort(out, function(a, b)
        if a.viewer ~= b.viewer then return a.viewer < b.viewer end
        return a.cooldownID < b.cooldownID
    end)
    return out
end

-- /bb cdm: what the Cooldown Manager tracks now, in plain words.
function cdm.Report(say)
    say = say or print
    if not C_CooldownViewer then say("Cooldown Manager: this game version has none.") return end
    local list = cdm.List()
    if cdm.broken then say("Cooldown Manager: reading stopped after an error. /reload to try again.") return end
    if cdm.off then say("Cooldown Manager: it is off. Turn it on in the game's Options.") return end
    if not catalogue then say("Cooldown Manager: not read yet. Try again after the fight.") end
    if #list == 0 then say("Cooldown Manager: nothing is tracked.") return end
    say("Cooldown Manager tracks " .. #list .. ":")
    for _, e in ipairs(list) do
        local what = e.name or (e.spellID and ("spell " .. e.spellID)) or ("entry " .. e.cooldownID)
        local tail = ""
        if e.viewer <= AURA_VIEWERS and e.up then tail = e.unit == "target" and " (up on target)" or " (up)" end
        say("  " .. e.viewerName .. ": " .. what .. tail)
    end
    if lost > 0 then say("  " .. lost .. " more the game will not name right now.") end
end

-- ------------------------------------------------------------------ events
local CATALOGUE_EVENTS = {
    "COOLDOWN_VIEWER_DATA_LOADED", "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED", "COOLDOWN_VIEWER_TABLE_HOTFIXED",
    "PLAYER_LEVEL_CHANGED", "SPELLS_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "TRAIT_CONFIG_UPDATED",
    "ACTIVE_PLAYER_SPECIALIZATION_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD",
}
local RELAYOUT = { UI_SCALE_CHANGED = true, DISPLAY_SIZE_CHANGED = true, LOADING_SCREEN_DISABLED = true }
local isCatalogue = {}
for _, e in ipairs(CATALOGUE_EVENTS) do isCatalogue[e] = true; pcall(events.RegisterEvent, events, e) end
for e in pairs(RELAYOUT) do pcall(events.RegisterEvent, events, e) end
for _, e in ipairs({ "PLAYER_REGEN_ENABLED", "CVAR_UPDATE", "PLAYER_TARGET_CHANGED" }) do
    pcall(events.RegisterEvent, events, e)
end
if events.RegisterUnitEvent then pcall(events.RegisterUnitEvent, events, "UNIT_AURA", "target") end

events:SetScript("OnEvent", guarded(function(_, event, arg)
    if event == "CVAR_UPDATE" and arg ~= "cooldownViewerEnabled" then return end
    if event == "PLAYER_TARGET_CHANGED" then
        swapNo, doubt = swapNo + 1, true
        -- what a target watch said was about the old target: unknown from this moment, not from the next frame
        -- (other code may ask before our next OnUpdate)
        for i = 1, #watches do
            local w = watches[i]
            if w.unit == "target" and w.value ~= nil then
                w.value, w.hi, w.seconds, w.band = nil, nil, nil, nil
                tell(w)
            end
        end
        return
    end
    if event == "UNIT_AURA" then
        if arg == "target" then doubt = false end
        return
    end
    if isCatalogue[event] then
        stale = true
        for cd in pairs(unknownTried) do unknownTried[cd] = nil end
    end
    if RELAYOUT[event] then
        -- our hidden bars were laid out again: their flips mean nothing until they start over
        for i = 1, #watches do
            if watches[i].what == "stacks" then reprime(watches[i]) end
        end
    end
    dirty = true
end))

-- ------------------------------------------------------------------ invisible Cooldown Manager
-- Setting DB.cdmInvisible: Blizzard's Cooldown Manager stays on (Battle Buddy reads it) but you never see
-- it. Its four bars are made fully see-through and their icons stop catching the mouse (no stray
-- tooltips). In Edit Mode it shows again so it can be moved. Only see-through and mouse are touched, and
-- nothing is stored on Blizzard's frames (our own tables only). A bar set to "Hidden" in Edit Mode
-- cannot be read at all, so in a fight that gets one plain tip.
do
    local NAMES = { "BuffBarCooldownViewer", "BuffIconCooldownViewer", "EssentialCooldownViewer", "UtilityCooldownViewer" }
    local inv = { faded = {}, hooked = {}, told = false }
    DBagsAlertsState.cdmInvisible = inv
    local busy = false

    local function want() local db = DBagsAlertsDB; return db ~= nil and db.cdmInvisible == true end
    local function editing(v)
        local e = rawget(v, "isEditing")
        if e == nil and EditModeManagerFrame and EditModeManagerFrame.IsEditModeActive then
            local ok, a = pcall(EditModeManagerFrame.IsEditModeActive, EditModeManagerFrame)
            e = ok and a
        end
        return e == true
    end
    local function mouse(v, on)
        if InCombatLockdown() or not v.GetChildren then return end
        for _, child in ipairs({ v:GetChildren() }) do
            if child.EnableMouse then pcall(child.EnableMouse, child, on) end
        end
    end

    local function apply(v)
        if busy then return end
        busy = true
        if want() and not editing(v) then
            local okA, a = pcall(v.GetAlpha, v)
            if not okA or type(a) ~= "number" or a > 0 then pcall(v.SetAlpha, v, 0) end
            inv.faded[v] = true
            mouse(v, false)
        elseif inv.faded[v] then
            pcall(v.SetAlpha, v, 1)            -- Blizzard puts its own opacity back on its next layout
            inv.faded[v] = nil
            mouse(v, true)
        end
        busy = false
    end

    function inv.Update()
        for _, name in ipairs(NAMES) do
            local v = _G[name]
            if v and v.SetAlpha then
                if not inv.hooked[v] and hooksecurefunc then
                    inv.hooked[v] = true
                    -- Blizzard sets the opacity again on layouts: put ours back right after
                    hooksecurefunc(v, "SetAlpha", function(self) if not busy and want() then apply(self) end end)
                end
                apply(v)
                -- a bar set to Hidden cannot be read: tell once, in a fight (outside one a bar set to
                -- "In Combat" is hidden on purpose)
                if want() and not inv.told and InCombatLockdown() and (name == "BuffIconCooldownViewer" or name == "BuffBarCooldownViewer") then
                    local okS, shown = pcall(v.IsShown, v)
                    if okS and shown == false and not editing(v) then
                        inv.told = true
                        print("|cffff7d0aBattle Buddy:|r your Cooldown Manager buff bars are set to Hidden, so Battle Buddy cannot read them. In Edit Mode set them to Always Visible; Battle Buddy keeps them invisible.")
                    end
                end
            end
        end
    end

    local f = CreateFrame("Frame")
    local wait = 0
    f:SetScript("OnUpdate", function(_, elapsed)
        wait = wait + elapsed
        if wait < 0.5 then return end
        wait = 0
        inv.Update()
    end)
end
