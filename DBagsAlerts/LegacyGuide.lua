-- Read-only Legacy advice. Never buys, refunds, stages or applies talents.
--
-- How ranks are read: the same way the game's own Legacy window does it
-- (Gethe/wow-ui-source, forever branch):
--   Blizzard_LegacySystem/Blizzard_LegacyTree.lua  SelectTree: C_Traits.GetConfigIDByTreeID(treeID)
--   Blizzard_LegacySystem/Blizzard_LegacyTree.lua  UpdateSpendText: nodeInfo.currentRank / nodeInfo.maxRanks
--   Blizzard_LegacySystem/Blizzard_LegacyTree.lua  HasAnyConfigChanges: C_Traits.ConfigHasStagedChanges(configID)
--   Blizzard_SharedTalentUI/Blizzard_SharedTalentFrame.lua  C_Traits.GetNodeInfo(configID, nodeID)
-- currentRank already counts ranks that are clicked but not applied yet.
-- Trees: Constants.LegacyConsts LEGACY_TREE_PROFESSIONS_ID / _ADVENTURE_ID / _PROGRESSION_ID
-- (guides call the third tree Resourcefulness).
--
-- Spell IDs, ranks and point requirements checked 2026-11-28 against the game data of build
-- 1.60.1.71139 (TraitNode, TraitDefinition, TraitCond, TraitEdge).
-- Builds checked 2026-11-28 against:
--   Method      "The Best Way to Spend Your Legacy Points in WoW Forever"   (leveling, professions, gatherer builds)
--   Icy Veins   "WoW Forever Legacy System Guide"                          (every talent, ranks, what each needs)
--   Mobalytics  "Legacy Points While Leveling"                             (Thrill first; Talented needs Well Rested)
--   Wowhead     "Legacy System Overview for Forever"                       (ranks, 16 point cap, best leveling perks)
-- All four agree: 16 points per character; Thrill of Adventure first for outdoor leveling; Talented
-- needs 5 points in Well Rested and does nothing at level 60.
-- Where they differ:
--   Icy Veins lists Master Chef and Luremaster as needing 10 points in Professions. The game data
--   says 5, and Method's gatherer build only works with 5. We use 5.
--   Bountiful Harvest: Icy Veins and Wowhead say "more Scarce materials", Mobalytics and the game
--   tooltip say "more likely to find". We use the tooltip's wording.
--   The dungeon build is our own cut of Method's pure leveling build (Thrill does not work in dungeons).
local S = { rows = {}, elapsed = 0 }
DBagsAlertsState.legacyGuide = S
local secret = issecretvalue or function() return false end
local function plain(v) if not secret(v) then return v end end
local function num(v) v = plain(v); if type(v) == "number" then return v end end
local function read(fn, ...)
    if type(fn) ~= "function" then return end
    local ok, value = pcall(fn, ...)
    if ok then return plain(value) end
end

-- A pick is found in the game by its spell ID. If the game ever changes the ID, its name is used.
local function pick(name, goal, max, why, id) return { name = name, goal = goal, max = max, why = why, id = id } end
local THRILL = pick("Thrill of Adventure", 5, 5, "Health and mana back after outdoor kills. Less eating and drinking.", 1225472)
local RESTED = pick("Well Rested", 5, 5, "Build rested XP faster. Also unlocks Talented.", 1225478)
local TALENTED = pick("Talented", 5, 5, "Get class talents earlier. No extra talents at level 60.", 1225474)

local builds = {
    { key = "outdoor", label = "Outdoor leveling", talented = true,
      footer = "Thrill works outdoors, not in dungeons. Talented stops helping at level 60.",
      picks = { THRILL, RESTED, TALENTED,
          pick("Field Medicine", 1, 2, "Bandage again sooner outdoors. Take one rank with your last point.", 1225475) } },
    { key = "dungeon", label = "Dungeon leveling", talented = true,
      footer = "Thrill does not work in dungeons. This route uses 10 points; save the rest for your needs.",
      picks = { RESTED, TALENTED } },
    { key = "trade", label = "Leveling + professions",
      footer = "No Talented here. The points go to faster skill-ups and cheaper, faster flights.",
      picks = { THRILL,
          pick("Working Overtime", 5, 5, "20% better chance of a skill-up in every profession.", 1225451),
          pick("Field Guide", 3, 3, "Campsite features come back sooner. Needed for Frequent Flier.", 1225479),
          pick("Field Medicine", 2, 2, "Bandage again 10 seconds sooner outdoors.", 1225475),
          pick("Frequent Flier", 1, 1, "Flights cost half and fly 20% faster.", 1225490) } },
    { key = "gather", label = "Gathering and gold",
      footer = "For farming at any level. Master Chef and Luremaster only help if you cook and fish.",
      picks = {
          pick("Bountiful Harvest", 5, 5, "Find Scarce materials twice as often: mining, herbs, skinning.", 1225435),
          pick("Bartering", 2, 2, "Vendors charge 10% less. Needed for Dedicated Study.", 1225459),
          pick("Master Chef", 5, 5, "Half your cooking makes an extra dish.", 1225457),
          pick("Dedicated Study", 1, 1, "Once a day: a free skill point in your lowest profession.", 1225469),
          pick("Luremaster", 2, 2, "Half your casts with a lure catch an extra fish.", 1225455),
          pick("The Quick and the Dead", 1, 2, "Run faster as a ghost. Take one rank with your last point.", 1225500) } },
}
local MAX_ROWS = 6

local function settings()
    DBagsAlertsDB = DBagsAlertsDB or {}
    DBagsAlertsDB.legacyGuide = DBagsAlertsDB.legacyGuide or {}
    local s = DBagsAlertsDB.legacyGuide
    if s.dungeons then s.mode = "dungeon" end   -- the old two-way switch
    s.dungeons = nil
    return s
end
local function build()
    local mode = settings().mode
    for _, b in ipairs(builds) do if b.key == mode then return b end end
    return builds[1]
end
local function nextBuild()
    local current = build()
    for i, b in ipairs(builds) do
        if b == current then settings().mode = builds[i % #builds + 1].key return end
    end
end

local function spellName(id)
    local name = C_Spell and read(C_Spell.GetSpellName, id)
    if type(name) == "string" then return name end
    name = read(GetSpellInfo, id)
    if type(name) == "string" then return name end
end

-- Legacy trees: the game's own list first (LegacyTreeData), then its constants.
local function trees()
    local list, seen = {}, {}
    local function add(id)
        id = num(id)
        if id and not seen[id] then seen[id] = true; list[#list + 1] = id end
    end
    local data = LegacyTreeData
    if type(data) == "table" then
        for _, tree in pairs(data) do if type(tree) == "table" then add(tree.treeID) end end
    end
    local consts = Constants and Constants.LegacyConsts
    if type(consts) == "table" then
        for key, id in pairs(consts) do
            -- LEGACY_TREE_ADVENTURE_TALENTED_NODE_ID is a node, not a tree.
            if type(key) == "string" and key:find("^LEGACY_TREE_") and not key:find("NODE") then add(id) end
        end
    end
    return list
end

-- The config the open Legacy window is showing, if it will say.
local function panelConfig()
    local page = LegacySystemFrame and LegacySystemFrame.TreePage
    local panel = type(page) == "table" and page.LegacyTreeTraitPanel
    if type(panel) == "table" and type(panel.GetConfigID) == "function" then
        return num(read(panel.GetConfigID, panel))
    end
end

-- One talent as the game reports it. currentRank is what the Legacy window prints; it counts
-- clicked-but-not-applied ranks. The other two fields are only used when it cannot be read.
local function nodeState(api, config, nodeID)
    local node = read(api.GetNodeInfo, config, nodeID)
    if type(node) ~= "table" then return end
    local current, bought, active = num(node.currentRank), num(node.ranksPurchased), num(node.activeRank)
    local rank = current or bought or active
    local entries = plain(node.entryIDs)
    if not rank or type(entries) ~= "table" then return end
    local state = { rank = rank, canBuy = plain(node.canPurchaseRank), node = nodeID,
        pending = current ~= nil and active ~= nil and current > active,
        raw = (current or "?") .. "/" .. (bought or "?") .. "/" .. (active or "?") }
    -- A talent with one entry has the game's own max. Talented has one entry per rank, so its max stays ours.
    local max = num(node.maxRanks)
    if #entries == 1 and max and max > 0 then state.max = max end
    for _, entryID in ipairs(entries) do
        local entry = read(api.GetEntryInfo, config, entryID)
        local defID = type(entry) == "table" and num(entry.definitionID)
        local def = defID and read(api.GetDefinitionInfo, defID)
        local spell = type(def) == "table" and num(def.spellID)
        if spell then
            state.spell = state.spell or spell
            local name = plain(def.overrideName)
            if type(name) ~= "string" or name == "" then name = spellName(spell) end
            if type(name) == "string" and name ~= "" then state.name = state.name or name end
        end
    end
    if state.spell then return state end
end

-- Ranks in every Legacy tree: found[spellID] and found[talent name], plus found.list (every talent)
-- and found.staged (something is clicked but not applied). If the same talent is reported more than
-- once (two trees or two configs), the highest rank wins; a lower one never replaces it.
local function ranks()
    local api = C_Traits
    if type(api) ~= "table" then return end
    local found, any, probe = { list = {} }, false, {}
    local function keep(key, state)
        local old = found[key]
        if not old or state.rank > old.rank then found[key] = state end
    end
    local shown = panelConfig()
    for _, tree in ipairs(trees()) do
        local nodes = read(api.GetTreeNodes, tree)
        local own = num(read(api.GetConfigIDByTreeID, tree))
        local configs = {}
        if own then configs[#configs + 1] = own end
        if shown and shown ~= own then configs[#configs + 1] = shown end
        if type(nodes) == "table" then
            for _, config in ipairs(configs) do
                any = true
                if read(api.ConfigHasStagedChanges, config) == true then found.staged = true end
                for _, nodeID in ipairs(nodes) do
                    local state = nodeState(api, config, nodeID)
                    if state then
                        keep(state.spell, state)
                        if state.name then keep(state.name, state) end
                        if state.rank > 0 then probe[#probe + 1] = (state.name or state.spell) .. "=" .. state.raw .. "@" .. config end
                    end
                end
            end
        end
    end
    if not any then return end
    local seen = {}
    for key, state in pairs(found) do
        if type(key) == "number" and not seen[state] then seen[state] = true; found.list[#found.list + 1] = state end
    end
    table.sort(found.list, function(a, b) if a.rank ~= b.rank then return a.rank > b.rank end return a.spell < b.spell end)
    table.sort(probe)
    -- What the game told us, kept in the saved settings so a wrong panel can be checked after /reload.
    -- Each talent: name=currentRank/ranksPurchased/activeRank@config.
    found.probe = (found.staged and "staged " or "") .. (#probe > 0 and table.concat(probe, "; ") or "no ranks")
    return found
end

-- Talents with points in them that this build does not use.
local function outside(current, learned)
    local used, extra = {}, {}
    for _, p in ipairs(current.picks) do used[p.id] = true; used[p.name] = true end
    for _, state in ipairs(learned and learned.list or {}) do
        if state.rank > 0 and state.name and not used[state.spell] and not used[state.name] then
            extra[#extra + 1] = state
        end
    end
    return extra
end
local function buildWith(state)
    for _, b in ipairs(builds) do
        for _, p in ipairs(b.picks) do if p.id == state.spell or p.name == state.name then return b, p end end
    end
end

function S.update()
    if not S.frame then return end
    local current, learned = build(), ranks()
    local list = current.picks
    local level = read(UnitLevel, "player")
    local capped = current.talented and type(level) == "number" and level >= 60
    local staged = learned and learned.staged or false
    S.staged = staged
    if learned and learned.probe ~= S.probe then S.probe = learned.probe; settings().probe = learned.probe end
    -- The next pick is the first one not yet at its goal. A pick whose rank cannot be read stops the
    -- search there (it might be the real next one), but does not hide a next pick found before it.
    local nextPick, complete, allKnown = nil, true, true
    for i, p in ipairs(list) do
        local row = S.rows[i]
        local info = learned and (learned[p.id] or learned[p.name])
        local rank = info and info.rank
        local max = info and info.max or p.max
        local goal = math.min(p.goal, max)
        p.info = info
        if rank == nil then
            complete = false
            if not nextPick then allKnown = false end
        end
        if rank and rank < goal and not nextPick and allKnown then nextPick = p; S.nextRank = rank + 1; S.nextMax = max end
        if rank and rank < goal then complete = false end
        row.name:SetText(p.name)
        row.rank:SetText((rank and tostring(rank) or "?") .. "/" .. max)
        row.why:SetText(p.why)
        row.name:SetTextColor(0.85, 0.81, 0.72)
        -- Green = clicked but not applied yet, like the game's own tree.
        if staged and info and info.pending then row.rank:SetTextColor(0.3, 1, 0.3) else row.rank:SetTextColor(0.85, 0.81, 0.72) end
        row.frame:Show()
    end
    for i = #list + 1, #S.rows do S.rows[i].frame:Hide() end
    if not allKnown then nextPick = nil end
    S.nextID = nextPick and (nextPick.id or nextPick.name) or nil
    S.mode:SetText(current.label .. "  (click to change)")
    local note = "Advice only. Your current choices are kept."
    if capped then
        S.nextID = nil
        S.head:SetText("Leveling finished")
        S.reason:SetText("Talented does nothing at 60. Click the button above for a build without it, like Gathering and gold.")
    elseif not allKnown then
        S.head:SetText("Your order")
        S.reason:SetText("Waiting for Legacy ranks. Open the Legacy trees; ? means unreadable, not zero. You can still follow the order below.")
    elseif nextPick then
        S.head:SetText("Next: " .. nextPick.name)
        S.reason:SetText("Take rank " .. S.nextRank .. "/" .. S.nextMax .. ". " .. nextPick.why)
        for i, p in ipairs(list) do
            if p == nextPick then S.rows[i].name:SetTextColor(1, 0.82, 0.3) end
        end
        -- A goal is not necessarily purchasable: respect points and prerequisites.
        note = nextPick.info.canBuy == true and "Click the talent yourself, then Apply."
            or "Next goal. You may need more points or its prerequisites."
    else
        S.head:SetText(complete and "Picks complete" or "Your order")
        S.reason:SetText(complete and "These picks are filled. Keep earning Legacy points as you play."
            or "Some ranks are unavailable. Follow the order below once they load.")
    end
    -- Points outside this build and unsaved clicks matter more than the general hint.
    local extra = outside(current, learned)
    S.extra = extra[1] and extra[1].spell or nil
    if extra[1] then
        local first = extra[1]
        local other, known = buildWith(first)
        local max = first.max or (known and known.max)
        note = "Not in this build: " .. first.name .. " " .. first.rank .. (max and ("/" .. max) or "")
            .. (#extra > 1 and (" +" .. (#extra - 1) .. " more") or "") .. "."
        if other and not staged then note = note .. " It is in " .. other.label .. "." end
    end
    if staged then note = (extra[1] and (note .. " ") or "") .. "Press Apply Changes to keep it." end
    S.note:SetText(note)
    S.footer:SetText(current.footer)
end

local function label(parent, size, x, y, width)
    local f = parent:CreateFontString(nil, "OVERLAY")
    f:SetFont((DragbagEmporiumTheme and DragbagEmporiumTheme.bold or "Fonts\\FRIZQT__.TTF"), size, "")
    f:SetPoint("TOPLEFT", x, y); f:SetWidth(width)
    f:SetJustifyH("LEFT"); f:SetWordWrap(true)
    f:SetTextColor(0.85, 0.81, 0.72)
    return f
end
local function attach()
    if S.frame then return end
    local owner = LegacySystemFrame
    if not owner or not owner.TreePage then return end
    local f = CreateFrame("Frame", "DBagsLegacyGuide", owner.TreePage, "BackdropTemplate")
    S.frame = f
    f:SetSize(280, 606)
    f:SetPoint("TOPLEFT", owner, "TOPRIGHT", 8, -32)
    f:SetClampedToScreen(true)
    f:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8", edgeFile="Interface\\Tooltips\\UI-Tooltip-Border", edgeSize=16, insets={left=4,right=4,top=4,bottom=4}})
    f:SetBackdropColor(0.030, 0.040, 0.090, 0.94); f:SetBackdropBorderColor(0.730, 0.740, 0.780)
    local title = label(f, 16, 14, -14, 250)
    title:SetText("Battle Buddy  |  Legacy picks"); title:SetTextColor(1, 0.82, 0.3)
    local mode = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    mode:SetSize(250, 24); mode:SetPoint("TOPLEFT", 14, -42)
    S.mode = mode
    mode:SetScript("OnClick", function() nextBuild(); S.update() end)
    S.head = label(f, 14, 14, -80, 250); S.head:SetTextColor(1, 0.82, 0.3)
    S.reason = label(f, 13, 14, -104, 250)
    for i = 1, MAX_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(250, 56); row:SetPoint("TOPLEFT", 14, -172 - (i - 1) * 56)
        local name = label(row, 14, 0, 0, 205)
        local rank = label(row, 14, 215, 0, 35)
        local why = label(row, 12, 0, -20, 250)
        S.rows[i] = {frame=row, name=name, rank=rank, why=why}
    end
    S.note = label(f, 12, 14, -512, 250)
    S.footer = label(f, 11, 14, -562, 250)
    f:SetScript("OnShow", S.update)
    -- Only polls while the talent page is visible, including staged purchases/refunds.
    f:SetScript("OnUpdate", function(_, dt)
        S.elapsed = S.elapsed + dt
        if S.elapsed >= 0.35 then S.elapsed = 0; S.update() end
    end)
    S.update()
end
local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
-- The events the game's own tree redraws on. The poll above still covers a client without them.
for _, event in ipairs({ "TRAIT_NODE_CHANGED", "TRAIT_NODE_CHANGED_PARTIAL", "TRAIT_CONFIG_UPDATED", "TRAIT_TREE_CURRENCY_INFO_UPDATED" }) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "ADDON_LOADED" or event == "PLAYER_LOGIN" then attach()
    elseif S.frame and S.frame:IsVisible() then S.update() end
end)
attach()
