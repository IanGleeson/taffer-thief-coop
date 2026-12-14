-- Taffer's Co-op: the Co-op page (menu/coop.rml).
--
-- The page talks to the co-op proxy (dxgi.dll) with console commands (kex.execute "tfcoop_...") and reads
-- the proxy's answers from local/tfcoop/state_<key>.lua about four times a second. Lua has no timers, so
-- the poll is an animation that restarts itself (the same trick as base.kpf's dialog_saving.rml).
-- The game's own net_host / net_client / net_leave run the actual game session.

coop = {}

-- page mode: "choose", "host", "join", "settings"
coop.mode = "choose"
coop.back_mode = "choose"   -- where Settings returns to
coop.doc = nil
coop.ticks = 0
coop.last_buttons = nil
coop.joined_net = false
coop.scanning = false
coop.toast = nil
coop.toast_until = 0
coop.open_ping = {}   -- v29: the ping shown for each open game

local DIFFS = { [0] = "Normal", [1] = "Hard", [2] = "Expert" }

local function esc(s)
    s = tostring(s or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    s = string.gsub(s, "\"", "&quot;")
    return s
end

-- Only touch an element when its text changes: rebuilding text every tick makes RmlUi warn
-- ("No font face defined") and is wasted work.
coop.shown = {}
local function set_html(doc, id, html)   -- true when it rebuilt the element
    if coop.shown[id] == html then
        return false
    end
    local el = doc:GetElementById(id)
    if el ~= nil then
        el.inner_rml = html
        coop.shown[id] = html
        return true
    end
    return false
end

local function show(doc, id, visible)
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:SetClass("hidden", not visible)
    end
end

local function set_attr(doc, id, name, value)
    local key = id .. "." .. name
    if coop.shown[key] == value then
        return
    end
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:SetAttribute(name, value)
        coop.shown[key] = value
    end
end

-- Buttons on the right, built like the main menu's (first/last get the end caps).
-- Only rebuilt when they change, so keyboard focus stays put.
local function set_buttons(doc, list)
    local sig = ""
    for _, b in ipairs(list) do
        sig = sig .. b[1] .. "|" .. b[2] .. ";"
    end
    if sig == coop.last_buttons then
        return
    end
    coop.last_buttons = sig

    local html = ""
    for i, b in ipairs(list) do
        local cls = ""
        if i == 1 then
            cls = "first"
        end
        if i == #list then
            cls = cls .. " last"
        end
        html = html .. '<main_link class="' .. cls .. '" onclick="' .. b[2] .. '"><span>' .. esc(b[1]) .. '</span></main_link>'
    end
    local items = doc:GetElementById("coop_items")
    if items == nil then
        return
    end
    items.inner_rml = html
    local first = items.first_child
    if first ~= nil and not coop.form_open then   -- keep the address field's focus while the form is open
        first:Focus()
    end
end

-- The host address as typed: "name", "name:port" or "ip:port".
local function split_addr(addr)
    local host, port = string.match(addr, "^%s*([^:%s]+):(%d+)%s*$")
    if host == nil then
        host = string.match(addr, "^%s*(%S+)%s*$")
        port = nil
    end
    return host, port
end

local function toast(text)
    coop.toast = text
    coop.toast_until = coop.ticks + 16   -- about four seconds
end

-- The save the host picked, as the game's save list names it (bound in coop.rml).
function coop.slot_info(slot)
    if coop.doc == nil then
        return nil
    end
    local el = coop.doc:QuerySelector('coop_slot[slot="' .. tostring(slot) .. '"]')
    if el == nil then
        return nil
    end
    local mission = el:GetAttribute("mission") or ""
    local diff = DIFFS[tonumber(el:GetAttribute("diff") or "")] or ""
    if mission == "" then
        return nil
    end
    if diff ~= "" then
        return mission .. ", " .. diff
    end
    return mission
end

-- Buttons ----------------------------------------------------------------------------------------------

function coop.host()
    coop.mode = "host"
    tfcoop.notice = nil
    local st = tfcoop.read_state()
    if st == nil or st.role ~= 1 then
        kex.execute("net_host")
        kex.execute("tfcoop_host")
    end
    coop.refresh()
end

function coop.join_form()
    coop.mode = "join"
    tfcoop.notice = nil
    local input = coop.doc:GetElementById("coop_addr")
    local st = tfcoop.read_state()
    if input ~= nil and st ~= nil and st.last ~= nil and st.last ~= "" then
        input:SetAttribute("value", st.last)
    end
    coop.refresh()
    if input ~= nil then
        input:Focus()
    end
end

function coop.join_to(addr)
    local input = coop.doc:GetElementById("coop_addr")
    if input ~= nil then
        input:SetAttribute("value", addr)
    end
    coop.connect()
end

function coop.connect()
    local input = coop.doc:GetElementById("coop_addr")
    local addr = ""
    if input ~= nil then
        addr = input:GetAttribute("value") or ""
    end
    local host = split_addr(addr)
    if host == nil then
        tfcoop.notice = "Enter the host's code or address first, or pick a host below."
        coop.refresh()
        return
    end
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = addr
    kex.execute("tfcoop_join " .. addr)
    coop.refresh()
end

-- v18: Enter in the code/address field connects
function coop.addr_keydown(ev)
    local key = ev.parameters["key_identifier"]
    if key == rmlui.key_identifier["RETURN"] or key == rmlui.key_identifier["NUMPADENTER"] then
        coop.connect()
    end
end

function coop.copy()
    kex.execute("tfcoop_copy")
    local st = tfcoop.state
    if st ~= nil then
        local first = string.match(st.addrs or "", "^[^,]+") or ""
        toast("Copied " .. first .. ":" .. tostring(st.port) .. " to the clipboard.")
    end
end

-- v18: the Steam join code
function coop.copy_code()
    kex.execute("tfcoop_copy code")
    local st = tfcoop.state
    if st ~= nil and st.code ~= nil and st.code ~= "" then
        toast("Copied the code " .. st.code .. " to the clipboard.")
    end
end

-- v18: the Steam overlay's friends list, to invite one of them
function coop.invite()
    kex.execute("tfcoop_invite")
end

-- v18: a Steam invite or "Join Game" (st.invite = "steam:<lobby>"): join it, unless we already play with someone
function coop.take_invite(st, target)
    if st.peer then
        tfcoop.notice = "You were invited to another co-op game. Leave this one to join it."
        coop.refresh()
        return
    end
    if st.role ~= 0 then
        kex.execute("tfcoop_leave")
        kex.execute("net_leave")
    end
    coop.mode = "join"
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = target
    local input = coop.doc:GetElementById("coop_addr")
    if input ~= nil then
        input:SetAttribute("value", "")
    end
    kex.execute("tfcoop_log page joins the Steam invite " .. target)
    kex.execute("tfcoop_join " .. target)
end

-- v29: the open games list: search again now
function coop.refresh_open()
    kex.execute("tfcoop_scan r")
end

-- v29: a greyed open game: say why it can't be joined from here (by its lobby: the list is searched again every 10 s)
function coop.open_why(a)
    local st = tfcoop.state
    if st == nil or st.open == nil then return end
    for _, g in ipairs(st.open) do
        if g.a == a then
            tfcoop.notice = g.n .. ": " .. g.why
            coop.refresh()
            return
        end
    end
end

-- a join code ("K7M2-QX9") or a Steam lobby, not an address
local function is_code(addr)
    addr = addr or ""
    return string.sub(addr, 1, 6) == "steam:" or (string.find(addr, "-", 1, true) ~= nil and string.find(addr, "[%.:]") == nil)
end

function coop.load_game()
    kex.push_menu("load_game.rml")
end

function coop.new_game()
    kex.push_menu("mission_new.rml")
end

function coop.settings()
    coop.back_mode = coop.mode
    coop.mode = "settings"
    coop.refresh()
end

function coop.settings_done()
    coop.mode = coop.back_mode
    coop.refresh()
end

-- Settings rows cycle through their values.
local CHOICES = {
    onDeath = { { "respawn", "come back after a while" }, { "watch", "watch the other player" }, { "endMission", "the mission ends" } },
    respawnDelay = { { "5", "5 seconds" }, { "10", "10 seconds" }, { "20", "20 seconds" }, { "30", "30 seconds" }, { "60", "60 seconds" } },
    respawnAt = { { "partner", "near the other player" }, { "start", "where the mission started" }, { "deathSpot", "where they fell" } },
    watchView = { { "thirdPerson", "from behind them" }, { "firstPerson", "through their eyes" } },
    gold = { { "own", "what they stole themselves" }, { "shared", "everything both players stole" }, { "split", "half of what both players stole" } },
    shop = { { "separate", "each player has their own" }, { "shared", "shared: what one buys is gone for the other" } },
    upnp = { { "on", "yes, while hosting (UPnP)" }, { "off", "no" } },
    listing = { { "unlisted", "players you invite or give the code" }, { "listed", "anyone, in the open games list" } },   -- v29
    partnerMarker = { { "both", "name over them and an arrow" }, { "tag", "their name over them" }, { "arrow", "an arrow pointing their way" }, { "none", "nothing" } },
    partnerDistance = { { "on", "yes, in metres" }, { "off", "no" } },
    -- skins (written by make_skins.py)
    skin = { { "garrett", "Garrett" }, { "thief", "Hooded thief" }, { "guard", "City watch" }, { "bafford", "Bafford's guard" }, { "mage", "Mage tower guard" }, { "hammer", "Hammerite" } },
    colour = { { "original", "Original colours" }, { "red", "Crimson" }, { "blue", "Midnight blue" }, { "green", "Forest green" }, { "grey", "Ash grey" } },
    skin_colours = { garrett = { "original", "red", "blue", "green", "grey" }, thief = { "original", "red", "blue", "green", "grey" }, guard = { "original", "red", "blue", "green", "grey" }, bafford = { "original" }, mage = { "original", "red", "blue", "green", "grey" }, hammer = { "original", "blue", "green", "grey" } },
    -- end skins
}

local function choice_label(key, value)
    for _, c in ipairs(CHOICES[key]) do
        if c[1] == tostring(value) then
            return c[2]
        end
    end
    return tostring(value)
end

function coop.cycle(key)
    local st = tfcoop.state
    if st == nil then
        return
    end
    local list = CHOICES[key]
    if key == "colour" then   -- v17: only the colours this outfit takes
        local ok = CHOICES.skin_colours[st.skin or "garrett"] or { "original" }
        list = {}
        for _, c in ipairs(CHOICES.colour) do
            for _, k in ipairs(ok) do
                if k == c[1] then list[#list + 1] = c end
            end
        end
    end
    coop.cycled = key   -- v17: the Settings page puts the focus back on this row after it redraws
    local cur = tostring(st[key])
    local nxt = list[1][1]
    for i, c in ipairs(list) do
        if c[1] == cur then
            nxt = list[(i % #list) + 1][1]
        end
    end
    kex.execute("tfcoop_set " .. key .. "=" .. nxt)
end

-- v13: Leave and Esc ask first while someone is connected (an accidental Esc ended the session)
function coop.ask_leave()
    local st = tfcoop.read_state()
    if st ~= nil and st.peer then
        kex.open_dialog("dialog_coop_leave.rml")
    else
        coop.leave()
    end
end

function coop.fill_leave(doc)
    local st = tfcoop.read_state()
    local name = (st ~= nil and st.peername ~= nil and st.peername ~= "") and st.peername or "the other player"
    local el = doc:GetElementById("coop_leave_text")
    if el ~= nil then
        if st ~= nil and st.role == 1 then
            el.inner_rml = "Leave the co-op session? " .. name .. " will be disconnected."
        else
            el.inner_rml = "Leave " .. name .. "'s co-op session?"
        end
    end
end

function coop.leave()
    local st = tfcoop.read_state()
    if st ~= nil and st.role ~= 0 then
        kex.execute("tfcoop_leave")
        kex.execute("net_leave")
    end
    coop.mode = "choose"
    coop.joined_net = false
    tfcoop.notice = nil
    tfcoop.starting = nil
    tfcoop.chosen_slot = nil
    coop.refresh()
end

-- Close the page. Opened from a debrief (client between missions) it is the only page: then Back asks
-- "End Game?" like the debrief's own Esc does.
function coop.close_page()
    if kex.get_document_stack_depth() <= 1 then
        kex.open_dialog("dialog_end.rml")
    else
        kex.pop_menu()
    end
end

-- Esc / Back: Settings goes back; inside Host or Join, leave the session; otherwise close the page.
function coop.back()
    if coop.mode == "settings" then
        coop.settings_done()
    elseif coop.mode ~= "choose" then
        coop.ask_leave()
    else
        coop.close_page()
    end
end

-- Page --------------------------------------------------------------------------------------------------

function coop.on_load(doc)
    coop.doc = doc
    coop.last_buttons = nil
    coop.shown = {}
    if tfcoop.key == nil then
        -- one key per menu session (two copies on one PC each get their own state file)
        tfcoop.key = string.gsub(tostring({}), "[^%w]", "")
    end
    kex.execute("tfcoop_ui " .. tfcoop.key)
    kex.execute("tfcoop_log page opened (depth " .. tostring(kex.get_document_stack_depth()) .. ", seen " .. tostring(tfcoop.seen_cmd) .. ")")
    thief.refresh_save_slots()   -- the bound save list (names the host's choice)

    -- coming back after a mission: keep showing the session we're in
    local st = tfcoop.read_state()
    -- v18: the main menu opened the page for a Steam invite
    if tfcoop.invite_pending ~= nil and st ~= nil then
        local target = tfcoop.invite_pending
        tfcoop.invite_pending = nil
        coop.take_invite(st, target)
        st = tfcoop.read_state()
    end
    if st ~= nil and st.role == 1 then
        coop.mode = "host"
    elseif st ~= nil and st.role == 2 then
        coop.mode = "join"
        coop.joined_net = true
    end
    -- A command the proxy reported before the page opened: still to do if the proxy says "loading" and no
    -- mission is running (e.g. the host's next mission arrived while this player was on the debrief);
    -- otherwise it was handled already.
    if st ~= nil and tfcoop.seen_cmd == nil then
        if st.phase == "loading" and st.ingame ~= true then
            tfcoop.seen_cmd = -1
        else
            tfcoop.seen_cmd = st.cmdseq
        end
    end
    coop.refresh()
end

function coop.on_show(doc)
    kex.execute("tfcoop_page 1")
    coop.last_buttons = nil
    coop.refresh()
end

function coop.on_hide()
    kex.execute("tfcoop_page 0")
    if coop.scanning then
        coop.scanning = false
        kex.execute("tfcoop_scan 0")
    end
end

function coop.tick(ele)
    coop.ticks = coop.ticks + 1
    if ele:IsClassSet("a") then
        ele:SetClass("a", false)
        ele:SetClass("b", true)
    else
        ele:SetClass("b", false)
        ele:SetClass("a", true)
    end
    -- v19: an error in refresh used to repeat on every tick with the page frozen and nothing said
    local ok, err = pcall(coop.refresh)
    if ok and coop.last_error ~= nil then   -- working again: the problem line goes
        coop.last_error = nil
        tfcoop.notice = nil
    elseif not ok then
        if coop.last_error ~= tostring(err) then
            coop.last_error = tostring(err)
            kex.execute("tfcoop_log page error: " .. tostring(err))
        end
        tfcoop.notice = "The Co-op page hit a problem. Go Back and open it again, or restart the game if it keeps happening."
    end
end

-- Run a command the proxy reported (load or start), once.
local function run_command(st)
    if tfcoop.seen_cmd == nil then
        tfcoop.seen_cmd = st.cmdseq
        return
    end
    if st.cmdseq == tfcoop.seen_cmd then
        return
    end
    tfcoop.seen_cmd = st.cmdseq
    tfcoop.starting = nil
    kex.execute("tfcoop_log page runs " .. tostring(st.cmd) .. " " .. tostring(st.slot) .. " (cmd " .. tostring(st.cmdseq) .. ")")
    local ok, err = true, nil
    if st.cmd == "load" then
        thief.refresh_save_slots()
        ok, err = pcall(tfcoop.orig_load, st.slot)
    elseif st.cmd == "start" then
        kex.execute("tfcoop_where 3")   -- v13: our own briefing/shop for the host's new mission
        ok, err = pcall(tfcoop.orig_start, st.mission, st.diff, st.loot)
    end
    if not ok then
        kex.execute("tfcoop_log page: " .. tostring(st.cmd) .. " failed: " .. tostring(err))
        -- v19: plain words for the player (the Lua error is in the log), and the host is told
        if st.cmd == "load" then
            tfcoop.notice = "The host's save didn't load. Leave, then join again."
            kex.execute("tfcoop_note loadfail")
        else
            tfcoop.notice = "The host's mission didn't start here. Leave, then join again."
        end
    end
end

-- Pieces ------------------------------------------------------------------------------------------------

-- What the partner is doing, from their reported state.
local function partner_state_text(st)
    if not st.peer then
        return ""
    end
    if st.pstate == 1 then
        return "in the mission"
    elseif st.pstate == 2 then
        return "in the game menu"
    elseif st.pstate == 3 then
        return "in the briefing or the shop"
    elseif st.pstate == 4 then
        return "loading the mission"
    elseif st.pstate == 6 then
        return "watching the ending"
    elseif st.phase == "loading" or st.phase == "waiting" then
        return "loading"
    elseif st.ppage then
        return "on the Co-op page"
    end
    return "in the menus"
end

-- The latency shown changes only when it moves noticeably, at most every 5 s: every change rebuilds the
-- players panel, and rebuilt text blinks for a frame.
coop.ping_shown = -1
coop.ping_at = -100
local function ping_html(st)
    if not st.peer then
        return ""
    end
    local now = st.ping or -1
    local shown = coop.ping_shown
    if shown < 0 or now < 0 or (coop.ticks - coop.ping_at >= 20 and math.abs(now - shown) >= 15) then
        coop.ping_shown = now
        coop.ping_at = coop.ticks
    end
    local ms = coop.ping_shown
    if ms < 0 then
        return '<span class="fair">...</span>'
    elseif ms < 100 then
        return '<span class="good">' .. ms .. ' ms</span>'
    elseif ms < 250 then
        return '<span class="fair">' .. ms .. ' ms</span><img src="/gfx/medium_latency.png" />'
    end
    return '<span class="poor">' .. ms .. ' ms</span><img src="/gfx/high_latency.png" />'
end

-- v18: how the two copies are linked
local function link_text(st)
    local t = ""
    if st.via == "steam" then
        if st.relayed == 1 then
            t = "Linked through Steam's relay servers."
        elseif st.relayed == 0 then
            t = "Linked through Steam, directly."
        else
            t = "Linked through Steam."
        end
    elseif st.via == "test" then
        t = "Test link."
    elseif st.via == "direct" then
        t = "Direct connection."
    end
    if st.simlag ~= nil and (st.simlag > 0 or (st.simloss or 0) > 0) then
        t = t .. " Simulating " .. tostring(st.simlag) .. " ms lag and " .. tostring(st.simloss) .. "% loss."
    end
    return esc(t)
end

-- Both players: icon, name, role, what they are doing, latency.
local function players_html(st)
    local me = st.myname
    if me == nil or me == "" then
        me = "You"
    end
    local host_icon = '<img src="/gfx/player-host.png" />'
    local peer_icon = '<img src="/gfx/player-hostpeer.png" />'
    local rows = ""
    local my_icon = peer_icon
    local my_role = "joined"
    if st.role == 1 then
        my_icon, my_role = host_icon, "host"
    end
    rows = rows .. '<coop_player>' .. my_icon .. '<coop_pname>' .. esc(me) .. ' (you)</coop_pname><coop_prole>'
        .. my_role .. '</coop_prole><coop_pstate>on the Co-op page</coop_pstate><coop_pping></coop_pping></coop_player>'
    if st.peer then
        local icon, role = peer_icon, "joined"
        if st.role == 2 then
            icon, role = host_icon, "host"
        end
        rows = rows .. '<coop_player>' .. icon .. '<coop_pname>' .. esc(st.peername) .. '</coop_pname><coop_prole>' .. role
            .. '</coop_prole><coop_pstate>' .. partner_state_text(st) .. '</coop_pstate><coop_pping>' .. ping_html(st)
            .. '</coop_pping></coop_player>'
    elseif st.role == 1 then
        rows = rows .. '<coop_player><img src="/gfx/disconnect.png" /><coop_pname>waiting for a player</coop_pname></coop_player>'
    end
    return rows
end

-- "name:bytes,name:bytes" -> list of { name, bytes }
local function parse_mods(s)
    local list = {}
    for item in string.gmatch(s or "", "[^,]+") do
        local name, bytes = string.match(item, "^(.-):(%d+)$")
        if name ~= nil then
            table.insert(list, { name, tonumber(bytes) })
        end
    end
    return list
end

local function mb(bytes)
    if bytes == nil then
        return "not enabled"
    elseif bytes < 1048576 then
        return string.format("%d KB", math.floor(bytes / 1024 + 0.5))
    end
    return string.format("%.1f MB", bytes / 1048576)
end

-- Both mod lists side by side, differences marked.
local function mod_table_html(st)
    local mine, theirs = parse_mods(st.mods), parse_mods(st.peermods)
    local tmine, ttheirs, order = {}, {}, {}
    for i, m in ipairs(mine) do
        tmine[m[1]] = m[2]; table.insert(order, m[1])
    end
    for i, m in ipairs(theirs) do
        ttheirs[m[1]] = m[2]
        if tmine[m[1]] == nil then
            table.insert(order, m[1])
        end
    end
    local html = '<coop_modtable><coop_modrow><coop_mcell>Mod</coop_mcell><coop_mcell>This PC</coop_mcell><coop_mcell>'
        .. esc(st.peername ~= "" and st.peername or "Other PC") .. '</coop_mcell></coop_modrow>'
    for i, name in ipairs(order) do
        local a, b = tmine[name], ttheirs[name]
        local cls = ""
        -- a different size, a missing entry, or a different place in the list
        if a ~= b or (mine[i] or {})[1] ~= (theirs[i] or {})[1] then
            cls = ' class="diff"'
        end
        html = html .. '<coop_modrow' .. cls .. '><coop_mcell>' .. esc(string.upper(name)) .. '</coop_mcell><coop_mcell>'
            .. mb(a) .. '</coop_mcell><coop_mcell>' .. mb(b) .. '</coop_mcell></coop_modrow>'
    end
    return html .. '</coop_modtable>'
end

-- "When a player dies, ..." (the host's rule)
local function settings_summary(onDeath, delay, at)
    if onDeath == "respawn" then
        return "When a player dies, they come back after " .. tostring(delay) .. " seconds, " .. choice_label("respawnAt", at) .. "."
    elseif onDeath == "watch" then
        return "When a player dies, they watch the other one until the mission ends."
    end
    return "When a player dies, the mission ends for both."
end

-- "Each player shops with ..." (the host's rule)
local function gold_summary(gold, shop)
    local t = "Each player shops with " .. choice_label("gold", gold or "own") .. " in the last mission, plus any gold they saved."
    if shop == "shared" then
        t = t .. " The shop's stock is shared: what one player buys is gone for the other."
    end
    return t
end

-- What is being played: picture of the save, its name, the transfer.
local function now_playing(doc, st)
    local slot = nil
    if st.role == 1 then
        slot = tfcoop.chosen_slot
    elseif st.cmd == "load" and st.cmdseq > 0 then
        slot = st.slot
    end
    local title = st.info or ""
    local sub = ""
    -- the text stays the same for the whole transfer: replacing text blanks it for a frame (RmlUi
    -- "No font face defined"), so only the bar's width moves
    if st.xfer == 1 then
        sub = string.format("Sending the save (%.1f MB)", st.xtotal / 1048576)
    elseif st.xfer == 2 then
        sub = string.format("Receiving the save (%.1f MB)", st.xtotal / 1048576)
    elseif st.phase == "loading" then
        sub = "Loading..."
    elseif st.phase == "playing" then
        sub = "Being played now."
    elseif st.ingame ~= true and st.phase == "ready" and title ~= "" then
        sub = "Last played."
    end
    local visible = title ~= "" or st.xfer ~= 0
    show(doc, "coop_now", visible)
    if not visible then
        return
    end
    if slot ~= nil then
        set_attr(doc, "coop_thumb", "slot", tostring(slot))
    end
    set_html(doc, "coop_now_title", esc(title ~= "" and title or "The host's save"))
    set_html(doc, "coop_now_sub", esc(sub))
    show(doc, "coop_bar", st.xfer ~= 0)
    if st.xfer ~= 0 and st.xtotal > 0 then
        local pct = math.floor(st.xdone * 100 / st.xtotal)
        set_attr(doc, "coop_fill", "style", "width: " .. tostring(pct) .. "%;")
    end
end

local function notice_html()
    local html = ""
    if tfcoop.notice ~= nil then
        html = html .. '<br/><coop_notice>' .. esc(tfcoop.notice) .. '</coop_notice>'
    end
    if coop.toast ~= nil and coop.ticks < coop.toast_until then
        html = html .. '<br/><coop_ok>' .. esc(coop.toast) .. '</coop_ok>'
    end
    return html
end

-- v29: games anyone can join (the host listed them), found by a Steam search every 10 s while the Join page
-- is open. Friends' games are already listed above, so they are left out here. A game this PC can't join
-- (other mods, game version or co-op release) is greyed; clicking it says why.
local function open_games_html(st)
    local state = st.opensearch or 0
    if state < 0 then   -- this Steam has no lobby search
        return ""
    end
    local friends = {}
    for _, f in ipairs(st.friends or {}) do
        friends[f.a] = true
    end
    local rows = ""
    for i, g in ipairs(st.open or {}) do
        if not friends[g.a] then
            local what = g.i ~= "" and g.i or "choosing a mission"
            -- the estimate moves a little with every search; a redraw blinks, so it changes only by 30 ms or more
            local ping = ""
            local ms = g.ping or -1
            local shown = coop.open_ping[g.a]
            if ms >= 0 and (shown == nil or math.abs(ms - shown) >= 30) then
                coop.open_ping[g.a] = ms
                shown = ms
            end
            if ms >= 0 and shown ~= nil then
                local cls = shown < 100 and "good" or (shown < 250 and "fair" or "poor")
                ping = ' <span class="' .. cls .. '">' .. tostring(shown) .. ' ms</span>'
            end
            if g.why == "" then
                rows = rows .. '<coop_row onclick="coop.join_to(\'' .. esc(g.a) .. '\')">' .. esc(g.n)
                    .. '<coop_rowval>' .. esc(what) .. ping .. '</coop_rowval></coop_row>'
            else
                local note = g.own and "your own game" or "can't join"
                rows = rows .. '<coop_row class="off" onclick="coop.open_why(\'' .. esc(g.a) .. '\')">' .. esc(g.n)
                    .. '<coop_rowval>' .. esc(what) .. ', ' .. note .. '</coop_rowval></coop_row>'
            end
        end
    end
    local head = '<coop_heading>Open games<coop_link onclick="coop.refresh_open()">Refresh</coop_link></coop_heading>'
    if rows ~= "" then
        return head .. '<coop_openlist>' .. rows .. '</coop_openlist>'
    end
    -- nothing to show: say where the search is (a page without Steam stops saying "Looking" after a while)
    coop.scan_since = coop.scan_since or coop.ticks
    if state == 1 or (state == 0 and coop.ticks - coop.scan_since < 40) then
        return head .. "<coop_help>Looking for open games...</coop_help>"
    elseif state == 2 then
        return head .. "<coop_help>No open games right now. A game shows here when its host lets anyone join.</coop_help>"
    elseif state == 3 then
        return head .. "<coop_help>Steam didn't answer the search. It tries again every 10 seconds.</coop_help>"
    end
    return ""
end

-- Main refresh ------------------------------------------------------------------------------------------

function coop.refresh()
    local doc = coop.doc
    if doc == nil then
        return
    end
    local st = tfcoop.read_state()

    if st == nil then
        -- no answer from the proxy: dxgi.dll missing, or not switched on
        local px = coop.ticks > 8 and tfcoop.read_proxy() or nil
        if px ~= nil and px.ok == false then
            -- v19: the proxy says why (a newer game update, a hook that didn't go in)
            set_html(doc, "coop_status", "Co-op is off.")
            set_html(doc, "coop_info", esc(px.why))
        elseif coop.ticks > 8 then
            set_html(doc, "coop_status", "Co-op isn't running.")
            set_html(doc, "coop_info", "Co-op files are missing. Put dxgi.dll next to Thief1Remastered.exe, enable Taffer's Co-op in Extras &gt; Mods, then restart the game.")
        else
            set_html(doc, "coop_status", "Starting...")
            set_html(doc, "coop_info", "")
        end
        set_html(doc, "coop_players", "")
        set_html(doc, "coop_lists", "")
        set_html(doc, "coop_extra", "")
        show(doc, "coop_join", false)
        show(doc, "coop_now", false)
        set_buttons(doc, { { "Back", "coop.close_page()" } })
        return
    end

    run_command(st)
    coop.form_open = false

    -- v19: our handshake passed but the game's own session (UDP) hasn't joined up: after about 15 s, say what
    -- to try instead of "joining..." for ever
    if st.peer and (st.players or 0) < 2 then
        coop.netwait_since = coop.netwait_since or coop.ticks
    else
        coop.netwait_since = nil
    end
    local netwait_long = coop.netwait_since ~= nil and coop.ticks - coop.netwait_since > 60
    local NETWAIT_HELP = "The game's connection isn't getting through. Over the internet, join with the code, not an address. "
        .. "On one network, check that Windows Firewall lets Thief through on both PCs."

    -- v18: a Steam invite accepted (or "Join Game") while the page is open
    if st.inviteseq ~= nil and st.inviteseq > (tfcoop.invite_seen or 0) and st.invite ~= nil and st.invite ~= "" then
        tfcoop.invite_seen = st.inviteseq
        coop.take_invite(st, st.invite)
        return
    end

    -- LAN search runs while the join form is open
    local want_scan = coop.mode == "join" and st.role ~= 2 or (coop.mode == "join" and (st.phase == "failed" or st.phase == "mismatch" or st.phase == "left"))
    if want_scan ~= coop.scanning then
        coop.scanning = want_scan
        coop.scan_since = nil   -- v29: the open games list says "Looking..." again
        kex.execute("tfcoop_scan " .. (want_scan and "1" or "0"))
    end

    if coop.mode == "settings" then
        coop.refresh_settings(doc, st)
        return
    end

    if coop.mode == "choose" then
        set_html(doc, "coop_status", "Play a mission with a second player.")
        set_html(doc, "coop_players", "")
        set_html(doc, "coop_info", "One player hosts and picks a save or mission. The other joins by Steam invite, the host's code or their address, or finds the game in the open games list if the host allows it. Both need the same game version and mods." .. notice_html())
        set_html(doc, "coop_lists", "")
        set_html(doc, "coop_extra", "")
        show(doc, "coop_join", false)
        show(doc, "coop_now", false)
        set_buttons(doc, {
            { "Host", "coop.host()" },
            { "Join", "coop.join_form()" },
            { "Back", "coop.close_page()" },
        })

    elseif coop.mode == "host" then
        show(doc, "coop_join", false)
        set_html(doc, "coop_status", esc(st.msg))
        set_html(doc, "coop_players", players_html(st))
        local addrs = st.addrs
        if addrs == nil or addrs == "" then
            addrs = "(unknown)"
        end
        local info = ""
        local have_code = st.steam and st.code ~= nil and st.code ~= ""
        if not st.peer then
            -- v18: the router forward (UPnP) for address joins from outside
            local fwd = ""
            if st.upnpstate == 2 and st.extip ~= nil and st.extip ~= "" then
                fwd = "Port " .. tostring(st.port) .. " is forwarded to this PC, so from outside they can use " .. esc(st.extip) .. "."
            elseif st.upnpstate == 1 then
                fwd = "Asking your router to forward port " .. tostring(st.port) .. "..."
            elseif st.upnpstate == 3 then   -- v21: say why, and what still works
                local port = tostring(st.port)
                if st.upnpfail == 2 then
                    fwd = "Your router refused to forward port " .. port .. "."
                else
                    fwd = "Your router didn't answer the request for port " .. port .. " (UPnP may be off)."
                end
                if have_code then
                    fwd = fwd .. " From outside your network, use the code."
                else
                    fwd = fwd .. " From outside your network, forward port " .. port .. " (TCP and UDP) to this PC in your router."
                end
            end
            if have_code then
                info = "Use Invite Friend, or give the other player this code: <coop_addr_text>"
                    .. esc(st.code) .. '</coop_addr_text><coop_link onclick="coop.copy_code()">Copy</coop_link><br/>'
                    .. "On your network they can also use " .. esc(addrs) .. ". " .. fwd .. "<br/>"
            elseif st.steam and st.lobby == 1 then
                info = "Setting up the game on Steam...<br/>"
            else
                info = "Your address: <coop_addr_text>" .. esc(addrs) .. "</coop_addr_text> (port " .. tostring(st.port) .. ")"
                    .. '<coop_link onclick="coop.copy()">Copy</coop_link><br/>'
                if fwd ~= "" then
                    info = info .. "Steam isn't available here, so the other player needs an address. " .. fwd .. "<br/>"
                else
                    info = info .. "Steam isn't available here, so the other player needs this address. Over the internet, port "
                        .. tostring(st.port) .. " must be forwarded in your router (see the README).<br/>"
                end
            end
        end
        if st.peer then
            info = info .. '<coop_ok>Same game version and the same ' .. tostring(st.modcount) .. ' mods.</coop_ok> ' .. link_text(st) .. '<br/>'
            if st.phase == "ready" and st.players >= 2 then
                info = info .. "Pick a save with Load Game or a mission with New Game; it loads for " .. esc(st.peername) .. " too."
            elseif st.players < 2 then
                info = info .. esc(st.peername) .. " is joining..."
                if netwait_long then
                    info = info .. "<br/>" .. NETWAIT_HELP
                end
            end
        end
        set_html(doc, "coop_info", info .. notice_html())
        now_playing(doc, st)
        -- a player who couldn't join: both mod lists
        local extra = ""
        if not st.peer and st.peermods ~= nil and st.peermods ~= "" and st.peermods ~= st.mods then
            extra = '<coop_heading>Mods of the player who tried to join</coop_heading>' .. mod_table_html(st)
        end
        extra = extra .. '<coop_help>' .. esc(settings_summary(st.onDeath, st.respawnDelay, st.respawnAt)) .. ' '
            .. esc(gold_summary(st.gold, st.shop)) .. ' Change it in Settings.</coop_help>'
        -- v29: who can find the game. The code and invites always work; listed, it is also in other players'
        -- open games list until someone joins.
        local lists = ""
        if not st.peer and have_code then
            lists = '<coop_row id="coop_row_listing" onclick="coop.cycle(\'listing\')">Who can join<coop_rowval>'
                .. esc(choice_label("listing", st.listing or "unlisted")) .. '</coop_rowval></coop_row>'
            if st.listing == "listed" then
                lists = lists .. "<coop_help>Players with the same game version and mods see this game on their Join page until someone joins.</coop_help>"
            else
                lists = lists .. "<coop_help>Your Steam friends see this game on their Join page either way.</coop_help>"
            end
        end
        if set_html(doc, "coop_lists", lists) and coop.cycled == "listing" then   -- the redraw lost the focus
            local el = doc:GetElementById("coop_row_listing")
            if el ~= nil then el:Focus() end
        end
        set_html(doc, "coop_extra", extra)
        if st.peer and st.players >= 2 and st.phase == "ready" then
            set_buttons(doc, {
                { "Load Game", "coop.load_game()" },
                { "New Game", "coop.new_game()" },
                { "Settings", "coop.settings()" },
                { "Leave", "coop.ask_leave()" },
            })
        elseif not st.peer and have_code then
            set_buttons(doc, {
                { "Invite Friend", "coop.invite()" },
                { "Settings", "coop.settings()" },
                { "Leave", "coop.ask_leave()" },
            })
        else
            set_buttons(doc, {
                { "Settings", "coop.settings()" },
                { "Leave", "coop.ask_leave()" },
            })
        end

    elseif coop.mode == "join" then
        local connected = st.role == 2 and (st.phase == "ready" or st.phase == "loading" or st.phase == "waiting" or st.phase == "playing")
        local busy = st.role == 2 and (st.phase == "connecting" or st.phase == "handshake")
        show(doc, "coop_join", not connected and not busy)
        coop.form_open = not connected and not busy

        -- the host went away: leave the game's own session too, so a new join starts clean
        if st.role == 2 and (st.phase == "left" or st.phase == "failed") and coop.joined_net then
            coop.joined_net = false
            kex.execute("net_leave")
        end

        -- handshake passed: join the game's own session too
        if st.role == 2 and st.peer and not coop.joined_net then
            coop.joined_net = true
            if st.tport ~= nil and st.tport > 0 then   -- v18: linked through Steam: the game talks to the local bridge
                kex.execute("net_client 127.0.0.1:" .. tostring(st.tport))
            else
                local host, port = split_addr(coop.join_addr or st.last or "")
                if host ~= nil then
                    kex.execute("net_client " .. host .. ":" .. tostring(port or st.port))
                end
            end
        end

        if st.role ~= 2 then
            set_html(doc, "coop_status", "Join a game")
        else
            set_html(doc, "coop_status", esc(st.msg))
        end
        set_html(doc, "coop_players", (connected or busy) and players_html(st) or "")

        local info = ""
        if connected then
            info = '<coop_ok>Same game version and the same ' .. tostring(st.modcount) .. ' mods.</coop_ok> ' .. link_text(st) .. '<br/>'
                .. "Stay on this page: the host's choice loads by itself."
            if netwait_long then
                info = info .. "<br/>" .. NETWAIT_HELP
            end
        elseif st.role ~= 2 then
            info = "Enter the host's code or address, then Connect, or pick a game below. A Steam invite joins by itself."
        end
        set_html(doc, "coop_info", info .. notice_html())
        now_playing(doc, st)

        -- recent hosts and hosts on this network (only while not connected)
        local lists = ""
        if not connected and not busy then
            if st.friends ~= nil and #st.friends > 0 then   -- v18
                lists = lists .. '<coop_heading>Steam friends hosting</coop_heading>'
                for _, f in ipairs(st.friends) do
                    lists = lists .. '<coop_row onclick="coop.join_to(\'' .. esc(f.a) .. '\')">' .. esc(f.n)
                        .. '<coop_rowval>Steam</coop_rowval></coop_row>'
                end
            end
            lists = lists .. open_games_html(st)   -- v29
            if st.lan ~= nil and #st.lan > 0 then
                lists = lists .. '<coop_heading>On this network</coop_heading>'
                for _, h in ipairs(st.lan) do
                    local a = h.a .. ":" .. tostring(h.p)
                    local note = h.a
                    if h.busy then
                        note = note .. " (playing with someone)"
                    end
                    lists = lists .. '<coop_row onclick="coop.join_to(\'' .. esc(a) .. '\')">' .. esc(h.n)
                        .. '<coop_rowval>' .. esc(note) .. '</coop_rowval></coop_row>'
                end
            elseif st.scanning then
                lists = lists .. '<coop_heading>On this network</coop_heading><coop_help>Looking for hosts...</coop_help>'
            end
            if st.recent ~= nil and #st.recent > 0 then
                lists = lists .. '<coop_heading>Recent</coop_heading>'
                for _, r in ipairs(st.recent) do
                    local name = r.n ~= "" and r.n or r.a
                    lists = lists .. '<coop_row onclick="coop.join_to(\'' .. esc(r.a) .. '\')">' .. esc(name)
                        .. '<coop_rowval>' .. esc(r.a) .. '</coop_rowval></coop_row>'
                end
            end
        end
        set_html(doc, "coop_lists", lists)

        -- mismatch: both mod lists; a failed connect: how to reach a host elsewhere; connected: host's settings
        local extra = ""
        if st.role == 2 and st.phase == "mismatch" and st.peermods ~= "" then
            extra = mod_table_html(st)
        elseif st.role == 2 and st.phase == "failed" and is_code(coop.join_addr) then
            extra = "<coop_help>Is the host on the Co-op page with Host clicked? The code changes each time they click it, so check it with them.</coop_help>"
        elseif st.role == 2 and st.phase == "failed" then
            extra = "<coop_help>Is the host on the Co-op page with Host clicked? Over the internet, use the host's code: an address only works "
                .. "there with port " .. tostring(st.port) .. " (TCP and UDP) forwarded to the host's PC. See the README.</coop_help>"
        elseif connected and st.hostsettings ~= nil and st.hostsettings ~= "" then
            local d, delay, at, gold, shop = string.match(st.hostsettings, "^([^|]*)|([^|]*)|([^|]*)|?([^|]*)|?([^|]*)$")
            if d ~= nil then
                local g = (gold ~= nil and gold ~= "") and (' ' .. esc(gold_summary(gold, shop))) or ''
                extra = '<coop_help>' .. esc(settings_summary(d, delay, at)) .. g .. ' The host decides this.</coop_help>'
            end
        end
        set_html(doc, "coop_extra", extra)

        if connected or busy then
            set_buttons(doc, { { "Settings", "coop.settings()" }, { "Leave", "coop.ask_leave()" } })
        else
            set_buttons(doc, {
                { "Connect", "coop.connect()" },
                { "Back", "coop.leave()" },
            })
        end
    end
end

-- Settings view: the host sets the death rules for both; each player picks how they watch.
function coop.refresh_settings(doc, st)
    show(doc, "coop_join", false)
    show(doc, "coop_now", false)
    set_html(doc, "coop_status", "Settings")
    set_html(doc, "coop_players", "")
    local rows = ""
    local function row(key, label, value)
        rows = rows .. '<coop_row id="coop_row_' .. key .. '" onclick="coop.cycle(\'' .. key .. '\')">' .. esc(label) .. '<coop_rowval>'
            .. esc(choice_label(key, value)) .. '</coop_rowval></coop_row>'
    end
    -- v19: the host's lines on the client's page, greyed: shown, not clickable (the host decides them)
    local function fixed(key, label, value)
        rows = rows .. '<coop_rowfixed>' .. esc(label) .. '<coop_rowval>' .. esc(choice_label(key, value)) .. '</coop_rowval></coop_rowfixed>'
    end
    if st.role ~= 2 then   -- v19: two groups, so the host sees which lines are theirs to decide for both
        rows = rows .. '<coop_heading>For both players (the host decides)</coop_heading>'
        row("onDeath", "When a player dies", st.onDeath)
        if st.onDeath == "respawn" then
            row("respawnDelay", "They come back after", st.respawnDelay)
            row("respawnAt", "Where they come back", st.respawnAt)
        end
        row("gold", "Each player's shop money", st.gold)
        row("shop", "The shop's stock", st.shop)
        row("upnp", "Ask the router to forward port " .. tostring(st.port), st.upnp or "on")
        rows = rows .. '<coop_heading>Just for you (each player picks their own)</coop_heading>'
    else
        rows = rows .. '<coop_heading>For both players (the host decides)</coop_heading>'
        local d, delay, at, gold, shop
        if st.hostsettings ~= nil and st.hostsettings ~= "" then
            d, delay, at, gold, shop = string.match(st.hostsettings, "^([^|]*)|([^|]*)|([^|]*)|?([^|]*)|?([^|]*)$")
        end
        if d ~= nil then
            fixed("onDeath", "When a player dies", d)
            if d == "respawn" then
                fixed("respawnDelay", "They come back after", delay)
                fixed("respawnAt", "Where they come back", at)
            end
            if gold ~= nil and gold ~= "" then fixed("gold", "Each player's shop money", gold) end
            if shop ~= nil and shop ~= "" then fixed("shop", "The shop's stock", shop) end
        else
            rows = rows .. "<coop_help>The host's choices show here once you are connected.</coop_help>"
        end
        rows = rows .. '<coop_heading>Just for you (each player picks their own)</coop_heading>'
    end
    row("watchView", "While dead, watch the other player", st.watchView)
    row("partnerMarker", "Show where the other player is", st.partnerMarker or "both")
    row("partnerDistance", "Show how far away they are", st.partnerDistance or "on")
    -- v17: the outfit and its colour (a colour the outfit doesn't take shows as "Original colours")
    local skin, colour = "garrett", "original"
    for _, c in ipairs(CHOICES.skin) do if c[1] == st.skin then skin = c[1] end end
    for _, c in ipairs(CHOICES.skin_colours[skin] or {}) do if c == st.colour then colour = c end end
    row("skin", "How you look to the other player", skin)
    row("colour", "Colour", colour)
    local help = "Click a line to change it. Changes apply from the next mission."
    if st.role == 2 then
        help = "Click one of your lines to change it; the greyed lines are the host's. Changes apply from the next mission."
    end
    set_html(doc, "coop_info", "")
    if set_html(doc, "coop_lists", rows) and coop.cycled ~= nil then   -- the redraw lost the focus: back to that row
        local el = doc:GetElementById("coop_row_" .. coop.cycled)
        if el ~= nil then el:Focus() end
    end
    -- v17: a picture of the chosen look (make_skins.py previews: with a sword, and drawing a bow)
    local look = skin
    if colour ~= "original" then look = skin .. "_" .. colour end
    set_html(doc, "coop_extra", '<coop_skinprev><img src="/menu/skins/' .. look .. '.png" /><coop_frame /></coop_skinprev>'
        .. "<coop_help>" .. help .. "</coop_help>")
    set_buttons(doc, { { "Done", "coop.settings_done()" } })
end
