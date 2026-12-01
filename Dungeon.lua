-- LevelScout dungeon prep: /scout dungeon <name> (or /levelscout dungeon <name>)
-- Opens a window with every quest for that dungeon (Questie data): the ones in your log,
-- the ones you can pick up now (nearest giver first) and the ones still locked behind a
-- pre-quest or level. Click a quest for a waypoint to its giver (or turn-in).

local LS = LevelScout
if not LS then return end
local S, try, msg = LS.S, LS.try, LS.msg

local function color(hex, s) return "|c" .. hex .. s .. "|r" end
local DIM, WHITE, GOLD, GREEN, RED, CYAN, ORANGE = "ffa0a0a0", "ffffffff", "ffffd100", "ff40c040", "ffff6060", "ff66ccff", "ffff8040"

local function ui() return LS.GetUI and LS.GetUI() end

-------------------------------------------------------------------------------
-- dungeon lookup (Questie ZoneDB)
-------------------------------------------------------------------------------
local function dungeonsTable()
    local Q = LS.Q
    if not (LS.questieReady() and Q.Zone and Q.Zone.GetDungeons) then return nil end
    return try(Q.Zone.GetDungeons, Q.Zone)
end

-- returns { name, areaIds = {set}, entrance = { areaId, x, y } } or nil, plus a list of all names
local function findDungeon(query)
    local list = dungeonsTable()
    if not list then return nil end
    query = query:lower():gsub("^%s+", ""):gsub("%s+$", "")
    local exact, partial = {}, {}
    local allNames = {}
    for areaId, d in pairs(list) do
        local english = d[1]
        local localized = S(try(C_Map.GetAreaInfo, areaId))
        local names = { english and english:lower(), localized and localized:lower() }
        allNames[english or localized or tostring(areaId)] = true
        for _, n in ipairs(names) do
            if n == query then exact[#exact + 1] = { areaId, d } break
            elseif n:find(query, 1, true) then partial[#partial + 1] = { areaId, d } break end
        end
    end
    local hits = #exact > 0 and exact or partial
    if #hits == 0 then return nil, allNames end
    -- several hits can be the same dungeon (Dire Maul wings): merge those sharing a name
    local name = hits[1][2][1]
    local out = { name = S(try(C_Map.GetAreaInfo, hits[1][1])) or name, areaIds = {} }
    for _, h in ipairs(hits) do
        if h[2][1] == name then
            out.areaIds[h[1]] = true
            for _, alt in ipairs(h[2][2] or {}) do out.areaIds[alt] = true end
            local loc = h[2][4] and h[2][4][1]
            if loc and not out.entrance then
                out.entrance = { areaId = loc[1], x = loc[2], y = loc[3], name = out.name .. " entrance",
                                 zone = S(try(C_Map.GetAreaInfo, loc[1])) }
            end
        end
    end
    return out
end

-------------------------------------------------------------------------------
-- distance
-------------------------------------------------------------------------------
local function worldPos(uiMap, x, y)
    if not (C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D and uiMap and x and y) then return end
    local cont, pos = try(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(x, y))
    if cont and pos then
        local px, py = pos:GetXY()
        return cont, px, py
    end
end

local function playerWorld()
    local m = C_Map and S(try(C_Map.GetBestMapForUnit, "player"))
    if not m then return end
    local p = try(C_Map.GetPlayerMapPosition, m, "player")
    if p and p.GetXY then
        local x, y = p:GetXY()
        if S(x) and S(y) then return worldPos(m, x, y) end
    end
end

local function distanceTo(loc, me)
    if not (loc and loc.areaId and loc.x and me and me[1]) then return nil end
    local uiMap = LS.UiMapFor and LS.UiMapFor(loc.areaId)
    local cont, x, y = worldPos(uiMap, loc.x / 100, loc.y / 100)
    if not cont then return nil end
    if cont ~= me[1] then return 1e9 end
    local dx, dy = x - me[2], y - me[3]
    return math.sqrt(dx * dx + dy * dy)
end

local function fmtDist(d)
    if not d then return "" end
    if d >= 1e9 then return "other continent" end
    if d >= 1000 then return ("%.1fk yd"):format(d / 1000) end
    return ("%d yd"):format(d)
end

-------------------------------------------------------------------------------
-- model
-------------------------------------------------------------------------------
local function objectives(id)
    local objs = C_QuestLog and try(C_QuestLog.GetQuestObjectives, id)
    local out = {}
    if type(objs) == "table" then
        for _, o in ipairs(objs) do
            local t = S(o.text)
            if t and t ~= "" then out[#out + 1] = { text = t, done = S(o.finished) and true or false } end
        end
    end
    return out
end

local function buildModel(dg)
    local Q = LS.Q
    local m = { dungeon = dg, inLog = {}, available = {}, locked = {} }
    -- the dungeon's quest ids are found once; refreshes only re-check those
    if not dg.questIds then
        local pointers = Q.DB.QuestPointers
        if type(pointers) ~= "table" then return m end
        dg.questIds = {}
        for id in pairs(pointers) do
            local zos = LS.qField(id, "zoneOrSort")
            if type(zos) == "number" and dg.areaIds[zos] then dg.questIds[#dg.questIds + 1] = id end
        end
    end
    local w = { playerWorld() }
    local me = w[1] and w or nil
    local complete = Questie.db and Questie.db.char and Questie.db.char.complete or {}
    local level = S(UnitLevel("player")) or 1
    for _, id in ipairs(dg.questIds) do
        if Q.Player.HasRequiredRace(LS.qField(id, "requiredRaces"))
            and Q.Player.HasRequiredClass(LS.qField(id, "requiredClasses"))
            and not complete[id] and not try(C_QuestLog.IsQuestFlaggedCompleted, id) then
            local q = {
                id = id,
                name = LS.qField(id, "name") or ("Quest " .. id),
                level = LS.qField(id, "questLevel"),
                reqLevel = LS.qField(id, "requiredLevel"),
                xp = LS.questXP(id),
            }
            if try(C_QuestLog.IsOnQuest, id) then
                q.complete = try(C_QuestLog.IsComplete, id) and true or false
                q.objectives = objectives(id)
                local logXP = S(try(GetQuestLogRewardXP, id))
                if logXP and logXP > 0 then q.xp = logXP end
                q.ender = LS.enderFor(id)
                m.inLog[#m.inLog + 1] = q
            else
                q.starters = LS.startersFor(id) or {}
                -- nearest giver with a known location
                for _, st in ipairs(q.starters) do
                    if st.areaId and st.x then
                        local d = distanceTo(st, me)
                        if not q.giver or (d or 1e12) < (q.dist or 1e12) then q.giver, q.dist = st, d end
                    end
                end
                if not q.giver then q.giver = q.starters[1] end
                if try(Q.DB.IsDoable, id) then
                    m.available[#m.available + 1] = q
                else
                    q.why = S(try(Q.DB.IsDoableVerbose, id, false, true, true))
                    local pre = LS.qField(id, "preQuestSingle") or LS.qField(id, "preQuestGroup")
                    if type(pre) == "table" and pre[1] then
                        q.pre = {}
                        for _, pid in ipairs(pre) do
                            if not complete[pid] then
                                q.pre[#q.pre + 1] = LS.qField(pid, "name") or ("#" .. pid)
                            end
                        end
                    end
                    q.levelLocked = type(q.reqLevel) == "number" and q.reqLevel > level
                    m.locked[#m.locked + 1] = q
                end
            end
        end
    end
    table.sort(m.inLog, function(a, b)
        if a.complete ~= b.complete then return not a.complete end
        return (a.level or 0) < (b.level or 0)
    end)
    table.sort(m.available, function(a, b)
        -- givers with a location first, nearest first; item-started quests last
        return (a.dist or 1e12) < (b.dist or 1e12)
    end)
    table.sort(m.locked, function(a, b) return (a.level or 0) < (b.level or 0) end)
    return m
end

-------------------------------------------------------------------------------
-- window
-------------------------------------------------------------------------------
local F, scroll, child, header
local rows, rowCount = {}, 0
local ROW_H = 14
local current -- resolved dungeon

local function tooltip(row)
    local d = row.data
    if not d or not d.q then return end
    local q = d.q
    GameTooltip:SetOwner(row, "ANCHOR_LEFT")
    GameTooltip:AddLine(("[%s] %s"):format(tostring(q.level or "?"), q.name), 1, 0.82, 0)
    if q.reqLevel then GameTooltip:AddDoubleLine("Requires level", tostring(q.reqLevel), 1, 1, 1, 1, 1, 1) end
    if q.xp and q.xp > 0 then GameTooltip:AddDoubleLine("XP", tostring(q.xp), 1, 1, 1, 1, 1, 1) end
    if q.objectives then
        for _, o in ipairs(q.objectives) do
            GameTooltip:AddLine("  " .. o.text, o.done and 0.3 or 0.85, o.done and 0.9 or 0.85, o.done and 0.3 or 0.85)
        end
    end
    if q.starters and #q.starters > 0 then
        GameTooltip:AddLine("Starts from:", 1, 0.82, 0)
        for _, st in ipairs(q.starters) do
            local where = st.zone and (" - %s %s,%s"):format(st.zone, tostring(st.x), tostring(st.y))
                or (st.kind == "item" and " (item - usually drops inside)" or "")
            GameTooltip:AddLine("  " .. tostring(st.name or ("#" .. tostring(st.id))) .. where, 0.4, 0.8, 1)
        end
    end
    if q.ender and q.ender.name then
        GameTooltip:AddLine(("Turn in: %s - %s %s,%s"):format(q.ender.name, tostring(q.ender.zone), tostring(q.ender.x), tostring(q.ender.y)), 0.4, 0.8, 1)
    end
    if q.pre and #q.pre > 0 then
        GameTooltip:AddLine("Needs first: " .. table.concat(q.pre, ", "), 1, 0.5, 0.3, true)
    end
    if q.why then GameTooltip:AddLine(q.why, 0.7, 0.7, 0.7, true) end
    if d.loc then GameTooltip:AddLine("Click: waypoint", 0.5, 0.5, 0.5) end
    GameTooltip:Show()
end

local function getRow(i)
    local r = rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, child)
    r:SetHeight(ROW_H)
    r.left = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.left:SetPoint("LEFT", 2, 0); r.left:SetJustifyH("LEFT"); r.left:SetWordWrap(false)
    r.right = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.right:SetPoint("RIGHT", -2, 0); r.right:SetJustifyH("RIGHT")
    r.left:SetPoint("RIGHT", r.right, "LEFT", -4, 0)
    r.hl = r:CreateTexture(nil, "HIGHLIGHT"); r.hl:SetAllPoints(); r.hl:SetColorTexture(1, 1, 1, 0.08)
    r:SetScript("OnEnter", tooltip)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    r:SetScript("OnClick", function(self)
        local d = self.data
        if d and d.loc then LS.SetWaypoint(d.loc, d.label) end
    end)
    rows[i] = r
    return r
end

local function addRow(left, right, data, indent)
    rowCount = rowCount + 1
    local r = getRow(rowCount)
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", child, "TOPLEFT", indent or 0, -(rowCount - 1) * ROW_H)
    r:SetPoint("RIGHT", child, "RIGHT", 0, 0)
    r.left:SetText(left or ""); r.right:SetText(right or "")
    r.data = data
    r:Show()
end

local function levelColor(lvl)
    local L = S(UnitLevel("player")) or 1
    if type(lvl) ~= "number" then return WHITE end
    local d = lvl - L
    if d >= 5 then return RED elseif d >= 3 then return ORANGE elseif d >= -2 then return "ffffff00"
    elseif d >= -8 then return GREEN else return "ff808080" end
end

local function render()
    rowCount = 0
    if not current then
        header:SetText(color(DIM, "/scout dungeon <name>"))
    elseif not LS.questieReady() then
        header:SetText(color(RED, "Questie isn't ready yet"))
    else
        local m = buildModel(current)
        header:SetText(("%s  |cffa0a0a0%d in log, %d to pick up, %d locked|r"):format(
            current.name, #m.inLog, #m.available, #m.locked))
        if current.entrance then
            local e = current.entrance
            addRow(color(CYAN, ("Entrance: %s %.1f, %.1f"):format(e.zone or "?", e.x, e.y)), "",
                { loc = e, label = current.name })
        end
        addRow(color(GOLD, "In your log"), color(GOLD, tostring(#m.inLog)))
        if #m.inLog == 0 then addRow(color(DIM, "  none yet"), "") end
        for _, q in ipairs(m.inLog) do
            local state = q.complete and color(GREEN, "done") or ""
            if not q.complete then
                local done, total = 0, #q.objectives
                for _, o in ipairs(q.objectives) do if o.done then done = done + 1 end end
                state = total > 0 and color(DIM, ("%d/%d"):format(done, total)) or ""
            end
            addRow(color(GREEN, "v ") .. color(levelColor(q.level), ("[%s] %s"):format(tostring(q.level or "?"), q.name)), state,
                { q = q, loc = q.complete and q.ender or nil, label = q.name })
        end
        addRow(" ", "")
        addRow(color(GOLD, "Pick up now"), color(GOLD, tostring(#m.available)))
        if #m.available == 0 then addRow(color(DIM, "  nothing else available right now"), "") end
        for _, q in ipairs(m.available) do
            local g = q.giver
            addRow(color(ORANGE, "o ") .. color(levelColor(q.level), ("[%s] %s"):format(tostring(q.level or "?"), q.name)),
                color(DIM, fmtDist(q.dist)), { q = q, loc = g and g.areaId and g or nil, label = q.name })
            local where
            if g and g.zone then
                where = ("%s - %s %s,%s"):format(g.name or "?", g.zone, tostring(g.x), tostring(g.y))
            elseif g and g.kind == "item" then
                where = (g.name or "an item") .. " (drops inside)"
            else
                where = "giver location unknown"
            end
            addRow(color(CYAN, where), "", { q = q, loc = g and g.areaId and g or nil, label = q.name }, 14)
        end
        if #m.locked > 0 then
            addRow(" ", "")
            addRow(color(GOLD, "Not available yet"), color(GOLD, tostring(#m.locked)))
            for _, q in ipairs(m.locked) do
                local why
                if q.pre and #q.pre > 0 then why = "after: " .. q.pre[1] .. (#q.pre > 1 and (" +" .. (#q.pre - 1)) or "")
                elseif q.levelLocked then why = "level " .. tostring(q.reqLevel)
                else why = "locked" end
                addRow(color(DIM, ("[%s] %s"):format(tostring(q.level or "?"), q.name)), color(DIM, why),
                    { q = q, loc = q.giver and q.giver.areaId and q.giver or nil, label = q.name })
            end
        end
    end
    for i = rowCount + 1, #rows do rows[i]:Hide(); rows[i].data = nil end
    child:SetHeight(math.max(1, rowCount * ROW_H))
    child:SetWidth(scroll:GetWidth())
end

local function savePos()
    local u = ui(); if not u then return end
    local p, _, rp, x, y = F:GetPoint(1)
    u.dgPoint = { p, rp, x, y }
    u.dgW, u.dgH = F:GetWidth(), F:GetHeight()
end

local function createFrame()
    local u = ui()
    F = CreateFrame("Frame", "LevelScoutDungeon", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    F:SetSize(u.dgW or 340, u.dgH or 400)
    if u.dgPoint then F:SetPoint(u.dgPoint[1], UIParent, u.dgPoint[2], u.dgPoint[3], u.dgPoint[4])
    else F:SetPoint("CENTER", UIParent, "CENTER", -200, 0) end
    F:SetFrameStrata("MEDIUM"); F:SetClampedToScreen(true); F:SetMovable(true); F:SetResizable(true)
    if F.SetResizeBounds then F:SetResizeBounds(260, 160, 800, 1200) elseif F.SetMinResize then F:SetMinResize(260, 160) end
    if F.SetBackdrop then
        F:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 } })
        F:SetBackdropColor(0, 0, 0, u.alpha or 0.85); F:SetBackdropBorderColor(0.7, 0.4, 0.9, 1)
    end
    local title = CreateFrame("Button", nil, F)
    title:SetPoint("TOPLEFT", 4, -4); title:SetPoint("TOPRIGHT", -26, -4); title:SetHeight(16)
    title:RegisterForDrag("LeftButton")
    title:SetScript("OnDragStart", function() if not u.locked then F:StartMoving() end end)
    title:SetScript("OnDragStop", function() F:StopMovingOrSizing(); savePos() end)
    local tt = title:CreateFontString(nil, "OVERLAY", "GameFontNormal"); tt:SetPoint("LEFT", 2, 0); tt:SetText("Dungeon quests")
    local close = CreateFrame("Button", nil, F, "UIPanelCloseButton")
    close:SetSize(20, 20); close:SetPoint("TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() u.dgShown = false; F:Hide() end)
    header = F:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    header:SetPoint("TOPLEFT", 8, -24); header:SetPoint("RIGHT", F, "RIGHT", -8, 0); header:SetJustifyH("LEFT")
    scroll = CreateFrame("ScrollFrame", nil, F)
    scroll:SetPoint("TOPLEFT", 6, -40); scroll:SetPoint("BOTTOMRIGHT", -6, 10)
    child = CreateFrame("Frame", nil, scroll); child:SetSize(320, 10)
    scroll:SetScrollChild(child)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, child:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.min(maxScroll, math.max(0, self:GetVerticalScroll() - delta * ROW_H * 3)))
    end)
    scroll:SetScript("OnSizeChanged", function() child:SetWidth(scroll:GetWidth()) end)
    local grip = CreateFrame("Button", nil, F)
    grip:SetSize(14, 14); grip:SetPoint("BOTTOMRIGHT", -2, 2)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetScript("OnMouseDown", function() if not u.locked then F:StartSizing("BOTTOMRIGHT") end end)
    grip:SetScript("OnMouseUp", function() F:StopMovingOrSizing(); savePos(); LS.RefreshDungeon(true) end)
    F:Hide()
end

-------------------------------------------------------------------------------
-- refresh (throttled; the model walks Questie's whole quest list)
-------------------------------------------------------------------------------
local pending, pendingAt = false, 0
function LS.RefreshDungeon(immediate)
    if not F or not F:IsShown() then return end
    local function go()
        pending = false
        local ok, err = pcall(render)
        if not ok then
            local cdb = LS.GetCharDB()
            if cdb then
                cdb.errors = cdb.errors or {}
                cdb.errors[#cdb.errors + 1] = { time(), "dungeon", tostring(err) }
            end
        end
    end
    if immediate then go() return end
    if pending and GetTime() - pendingAt < 3 then return end
    pending, pendingAt = true, GetTime()
    C_Timer.After(1, go)
end

function LS.ShowDungeon(query)
    if not F then return end
    local u = ui()
    if not LS.questieReady() then msg("Questie isn't ready yet - try again in a few seconds") return end
    if query and query ~= "" then
        local dg, names = findDungeon(query)
        if not dg then
            local list = {}
            for n in pairs(names or {}) do list[#list + 1] = n end
            table.sort(list)
            msg(("no dungeon matches '%s'. Known: %s"):format(query, table.concat(list, ", ")))
            return
        end
        current = dg
        u.dgQuery = query
    elseif not current and u.dgQuery then
        current = findDungeon(u.dgQuery)
    end
    u.dgShown = true
    F:Show()
    LS.RefreshDungeon(true)
end

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN", "QUEST_LOG_UPDATE",
    "ZONE_CHANGED_NEW_AREA", "PLAYER_LEVEL_UP" }) do
    pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, e)
    if e == "PLAYER_LOGIN" then
        C_Timer.After(1, function()
            local ok, err = pcall(createFrame)
            if not ok then msg("dungeon window failed to build: " .. tostring(err)) return end
            -- reopen after a reload if it was open (Questie needs a moment first)
            local u = ui()
            if u and u.dgShown and u.dgQuery then
                C_Timer.After(20, function() LS.ShowDungeon(u.dgQuery) end)
            end
        end)
        return
    end
    LS.RefreshDungeon()
end)

-- /scout dungeon <name>: chain onto Tracker's slash extension
local prevExtra = LS.SlashExtra
function LS.SlashExtra(arg)
    local q = arg and arg:match("^dungeon%s*(.*)$")
    if q then
        if q == "" and F and F:IsShown() then
            F:Hide(); ui().dgShown = false
        else
            LS.ShowDungeon(q)
        end
        return true
    end
    return prevExtra and prevExtra(arg) or false
end
