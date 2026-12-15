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

-- v33: "Copied" beside the Copy link for about four seconds (it used to be a note under the status, which
-- needed a line kept free for it: an empty gap under the status most of the time). Always in the code line's
-- markup and only shown or hidden: a change to the markup would rebuild the line and lose the Copy link's focus.
coop.copied_until = 0
local function copied_html()
    return '<coop_copied id="coop_copied" class="hidden">Copied</coop_copied>'
end

-- v32: the status line, red for a problem and amber for a warning. Most problems come with their own phase;
-- a few arrive while the session goes on ("ready", "listening") and only their wording tells them apart.
local function status_tone(st)
    if st.phase == "failed" or st.phase == "mismatch" then
        return "err"
    elseif st.phase == "left" then
        return "warn"
    end
    -- the proxy's own sentences (tfc_session.c, tfc_tunnel.c, dxgi_proxy.c); something still works after a warning
    local m = st.msg or ""
    local function has(t) return string.find(m, t, 1, true) ~= nil end
    if has("Steam didn't set up the game") or has("Steam couldn't set up the game") or has("Steam overlay is off")
        or has("is already in use on this PC") or has("started to connect but didn't finish") or has("without the right code") then
        return "warn"
    elseif has("couldn't") or has("Couldn't") or has("hasn't confirmed") or has("didn't load") then
        return "err"
    end
    return ""
end

local function set_status(doc, text, tone)
    set_html(doc, "coop_status", text)
    set_attr(doc, "coop_status", "class", tone or "")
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

-- v32: the first view is drawn before the proxy's first state file; until that file is there, Host and Join wait
-- (a Host then ran the game's net_host on a PC without a working proxy, and nothing ever left that session)
local function proxy_ready()
    if tfcoop.read_state() ~= nil then
        return true
    end
    toast("Co-op is still starting. Try again in a moment.")
    coop.refresh()
    return false
end

function coop.host()
    if not proxy_ready() then return end
    coop.mode = "host"
    coop.host_since = nil
    tfcoop.notice = nil
    local st = tfcoop.read_state()
    if st == nil or st.role ~= 1 then
        kex.execute("net_host")
        kex.execute("tfcoop_host")
    end
    coop.refresh()
end

local function field(id)
    local el = coop.doc:GetElementById(id)
    local v = el ~= nil and (el:GetAttribute("value") or "") or ""
    return (string.gsub(v, "^%s*(.-)%s*$", "%1"))
end

local function set_field(id, v)
    local el = coop.doc:GetElementById(id)
    if el ~= nil then
        el:SetAttribute("value", v)
    end
end

-- v40: base32 characters in a code as typed (a full code has 12: the game's 7, then the host's key)
local function code_len(code)
    local n = 0
    for c in string.gmatch(code or "", "[%w]") do n = n + 1 end
    return n
end

function coop.join_form()
    if not proxy_ready() then return end
    coop.mode = "join"
    tfcoop.notice = nil
    -- v40: the address field starts empty (a code typed over a remembered address would have gone to that address);
    -- the last host is under Recent
    coop.refresh()
    local input = coop.doc:GetElementById("coop_code")
    if input ~= nil then
        input:Focus()
    end
end

-- A Steam game from a list ("steam:<lobby>"), or a game on this network that anyone may join: no code needed
function coop.join_to(addr, open)
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = addr
    tfcoop.join_target = addr        -- campaign check: joined again after a campaign loads (coop.fm_switch)
    tfcoop.join_open = open == true  -- a game anyone may join: a fan mission download asks first
    if string.sub(addr, 1, 6) ~= "steam:" then
        set_field("coop_addr", addr)
    end
    kex.execute("tfcoop_join " .. addr)
    coop.refresh()
end

-- v40: a host on this network or a recent one: the address goes in its field, and the host's code is needed too
function coop.fill_addr(addr)
    set_field("coop_addr", addr)
    if field("coop_code") ~= "" then
        coop.connect()
        return
    end
    tfcoop.notice = "Enter the host's code too, then Connect."
    coop.warn_notice = tfcoop.notice
    coop.refresh()
    local input = coop.doc:GetElementById("coop_code")
    if input ~= nil then
        input:Focus()
    end
end

function coop.connect()
    local code, addr = field("coop_code"), field("coop_addr")
    -- an address typed into the code field, or pasted with its code into the address field ("1.2.3.4:5069 R4TD5")
    if addr == "" and string.find(code, "[%.:]") ~= nil then
        addr, code = code, ""
    end
    -- v41: an address field with a space always holds "address code" (the clipboard text pasted whole). A code in
    -- its own field wins over the pasted one; a wrong code is reported by the host as usual.
    local a, c = string.match(addr, "^(%S+)%s+(.+)$")
    if a ~= nil then
        addr = a
        if code == "" then
            code = c
        end
    end
    if code == "" and addr == "" then
        tfcoop.notice = "Enter the host's code first."
        coop.refresh()
        return
    end
    local target
    if addr == "" then
        if code_len(code) < 12 then
            tfcoop.notice = "That code is too short. A short code only works together with the host's address."
            coop.refresh()
            return
        end
        target = code
        coop.join_addr = code
    else
        if split_addr(addr) == nil then
            tfcoop.notice = "Enter the host's address, or leave it empty to join with the code alone."
            coop.refresh()
            return
        end
        target = addr
        if code ~= "" then
            target = addr .. " " .. string.gsub(code, "%s", "")
        end
        coop.join_addr = addr
    end
    tfcoop.notice = nil
    coop.joined_net = false
    tfcoop.join_target = target   -- campaign check (coop.fm_switch)
    tfcoop.join_open = false
    kex.execute("tfcoop_join " .. target)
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
    if tfcoop.state ~= nil then
        coop.copied_until = coop.ticks + 16
        coop.refresh()
    end
end

-- v18: the Steam join code
function coop.copy_code()
    kex.execute("tfcoop_copy code")
    local st = tfcoop.state
    if st ~= nil and st.code ~= nil and st.code ~= "" then
        coop.copied_until = coop.ticks + 16
        coop.refresh()
    end
end

-- v18: the Steam overlay's friends list, to invite one of them
function coop.invite()
    local st = tfcoop.state
    if st == nil or st.code == nil or st.code == "" then   -- v32: the button shows before Steam has made the game
        toast("Steam is still setting up the game. Try again in a moment.")
        coop.refresh()
        return
    end
    kex.execute("tfcoop_invite")
end

-- v18: a Steam invite or "Join Game" (st.invite = "steam:<lobby>", v40: then the key if the invite had it): join it,
-- unless we already play with someone
function coop.take_invite(st, target)
    if st.peer then
        tfcoop.notice = "You were invited to another co-op game. Leave this one to join it."
        coop.warn_notice = tfcoop.notice   -- v32: amber, not red
        coop.refresh()
        return
    end
    if st.role ~= 0 then
        kex.execute("tfcoop_leave")
        kex.execute("net_leave")
    end
    coop.mode = "join"
    coop.host_since = nil
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = target
    set_field("coop_addr", "")
    set_field("coop_code", "")
    kex.execute("tfcoop_log page joins the Steam invite " .. target)
    tfcoop.join_target = target   -- campaign check (coop.fm_switch)
    tfcoop.join_open = false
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

-- a join code ("K7M2-QX9R-4TD5") or a Steam lobby, not an address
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
    onDeath = { { "endMission", "the mission fails (restart or load)" }, { "respawn", "come back after a while" }, { "watch", "watch another player" } },
    respawnDelay = { { "5", "5 seconds" }, { "10", "10 seconds" }, { "20", "20 seconds" }, { "30", "30 seconds" }, { "60", "60 seconds" } },
    respawnAt = { { "partner", "near another player" }, { "start", "where the mission started" }, { "deathSpot", "where they fell" } },
    watchView = { { "thirdPerson", "from behind them" }, { "firstPerson", "through their eyes" } },
    gold = { { "own", "what they stole themselves" }, { "shared", "everything everyone stole" }, { "split", "an equal share of what everyone stole" } },
    shop = { { "separate", "each player has their own" }, { "shared", "shared: what one buys is gone for the other" } },
    upnp = { { "on", "yes, while hosting (UPnP)" }, { "off", "no" } },
    listing = { { "unlisted", "players you invite or give the code" }, { "listed", "anyone, in the open games list" } },   -- v29
    lateJoin = { { "ask", "yes, if you let them in" }, { "yes", "yes, straight in" }, { "no", "no, only between missions" } },   -- v42
    maxPlayers = { { "2", "2" }, { "3", "3" }, { "4", "4" } },   -- phase 2b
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
    coop.host_since = nil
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
    local st = tfcoop.state or {}
    if coop.mode == "settings" then
        coop.settings_done()
    elseif coop.mode == "join" and st.role == 2 and (st.phase == "downloading" or st.phase == "fmready") then
        coop.fm_cancel()   -- campaign check: like the Cancel button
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
    coop.was_hidden = false   -- v32: in case the engine keeps this table between loads of the page
    coop.host_since = nil
    if tfcoop.key == nil then
        -- one key per menu session (two copies on one PC each get their own state file)
        tfcoop.key = string.gsub(tostring({}), "[^%w]", "")
    end
    kex.execute("tfcoop_ui " .. tfcoop.key)
    kex.execute("tfcoop_log page opened (depth " .. tostring(kex.get_document_stack_depth()) .. ", seen " .. tostring(tfcoop.seen_cmd) .. ")")
    thief.refresh_save_slots()   -- the bound save list (names the host's choice)

    -- coming back after a mission: keep showing the session we're in
    local st = tfcoop.read_state()
    -- campaign check: the page was rebuilt (the menus reloaded after a campaign loaded): the code or address that was
    -- joined is back in its field, in case the join again needs a retry
    local jt = tfcoop.fm_refill
    tfcoop.fm_refill = nil
    if jt ~= nil and jt ~= "" and string.sub(jt, 1, 6) ~= "steam:" and field("coop_code") == "" and field("coop_addr") == "" then
        set_field("coop_code", jt)
    end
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
        -- v42: still waiting for the host to let us in: not joined yet. After the host went (left, failed: netgo is
        -- reset then) the game's own session may still be up, so it counts as joined and is left below.
        coop.joined_net = st.netgo == true or st.phase == "left" or st.phase == "failed"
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
    -- back from Load Game / New Game: rebuild the buttons so the first one has the focus again. Not on the
    -- first show: on_load has just built them, and building them twice made them blink (v32).
    if coop.was_hidden then
        coop.was_hidden = false
        coop.last_buttons = nil
    else
        -- the focus set while on_load built them doesn't take (the page isn't shown yet): give it now
        local items = doc:GetElementById("coop_items")
        local first = items ~= nil and items.first_child or nil
        if first ~= nil and not coop.form_open then
            first:Focus()
        end
    end
    coop.refresh()
end

function coop.on_hide()
    coop.was_hidden = true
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

-- What a player is doing, from their reported state (phase 2b: each connection's own).
local function state_text(st, pstate, ppage)
    if pstate == 1 then
        return "in the mission"
    elseif pstate == 2 then
        return "in the game menu"
    elseif pstate == 3 then
        return "in the briefing or the shop"
    elseif pstate == 4 then
        return "loading the mission"
    elseif pstate == 6 then
        return "watching the ending"
    elseif st.phase == "loading" or st.phase == "waiting" then
        return "loading"
    elseif ppage then
        return "on the Co-op page"
    end
    return "in the menus"
end

-- The latency shown changes only when it moves noticeably, at most every 5 s: every change rebuilds the
-- players panel, and rebuilt text blinks for a frame. Phase 2b: kept per player (key = their name).
coop.ping_shown = {}
coop.ping_at = {}
local function ping_html(key, now)
    now = now or -1
    local shown = coop.ping_shown[key] or -1
    if shown < 0 or now < 0 or (coop.ticks - (coop.ping_at[key] or -100) >= 20 and math.abs(now - shown) >= 15) then
        coop.ping_shown[key] = now
        coop.ping_at[key] = coop.ticks
    end
    local ms = coop.ping_shown[key]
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

-- Every player: icon, name, role, what they are doing, latency. Phase 2b: the host lists each client it is
-- connected to; a client lists the host and, from the host's roster, the other clients (no state or ping: their
-- connections are the host's).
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
    if st.role == 1 or coop.mode == "host" then   -- v32: also in the moment before the proxy has started hosting
        my_icon, my_role = host_icon, "host"
    end
    local function row(icon, name, role, what, ping)
        return '<coop_player>' .. icon .. '<coop_pname>' .. name .. '</coop_pname><coop_prole>' .. role
            .. '</coop_prole><coop_pstate>' .. what .. '</coop_pstate><coop_pping>' .. ping .. '</coop_pping></coop_player>'
    end
    rows = rows .. row(my_icon, esc(me) .. " (you)", my_role, "on the Co-op page", "")
    if st.peer then
        for _, q in ipairs(st.peers or {}) do
            local icon, role = peer_icon, "joined"
            if st.role == 2 then
                icon, role = host_icon, "host"
            end
            rows = rows .. row(icon, esc(q.n), role, state_text(st, q.st, q.pg), ping_html(q.n, q.ping))
        end
        if st.role == 2 then
            for _, r in ipairs(st.roster or {}) do
                if r.seat ~= 1 and r.seat ~= st.seat then
                    rows = rows .. row(peer_icon, esc(r.n), "joined", "playing with the host", "")
                end
            end
        end
    end   -- v32: no "waiting for a player" row: the status line says it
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

-- v33: "name:version,..." (from each mod's modinfo.json) -> { name = version }
local function parse_vers(s)
    local t = {}
    for item in string.gmatch(s or "", "[^,]+") do
        local name, ver = string.match(item, "^(.-):(.+)$")
        if name ~= nil then
            t[name] = ver
        end
    end
    return t
end

-- v33: one side's cell: the version alone when the two versions differ or the other PC doesn't have the mod;
-- the version and the size when the versions match (or the other side has none: an older co-op, or a mod
-- without a version) so the files can still be told apart; the size alone for a mod without a version.
local function mod_cell(bytes, ver, other_bytes, other_ver)
    if bytes == nil then
        return "not enabled"
    elseif ver ~= nil and (other_bytes == nil or (other_ver ~= nil and other_ver ~= ver)) then
        return esc(ver)
    elseif ver ~= nil then
        return esc(ver) .. ", " .. mb(bytes)
    end
    return mb(bytes)
end

-- Both mod lists side by side, differences marked.
local function mod_table_html(st)
    local mine, theirs = parse_mods(st.mods), parse_mods(st.peermods)
    local vmine, vtheirs = parse_vers(st.modver), parse_vers(st.peermodver)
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
    local html = '<coop_modtable><coop_modrow class="head"><coop_mcell>Mod</coop_mcell><coop_mcell>This PC</coop_mcell><coop_mcell>'
        .. esc(st.peername ~= "" and st.peername or "Other PC") .. '</coop_mcell></coop_modrow>'
    -- v32: only the mods that differ (a different size, a missing entry, or a different place in the list);
    -- the ones that match are counted in one line under the table
    local same = 0
    for i, name in ipairs(order) do
        local a, b = tmine[name], ttheirs[name]
        if a ~= b or (mine[i] or {})[1] ~= (theirs[i] or {})[1] then
            html = html .. '<coop_modrow class="diff"><coop_mcell>' .. esc(string.upper(name)) .. '</coop_mcell><coop_mcell>'
                .. mod_cell(a, vmine[name], b, vtheirs[name]) .. '</coop_mcell><coop_mcell>'
                .. mod_cell(b, vtheirs[name], a, vmine[name]) .. '</coop_mcell></coop_modrow>'
        else
            same = same + 1
        end
    end
    html = html .. '</coop_modtable>'
    if same > 0 then
        html = html .. '<coop_help>' .. tostring(same) .. (same == 1 and ' other mod is' or ' other mods are') .. ' the same on both PCs.</coop_help>'
    end
    return html
end

-- v32: the game's rules as a list under a "Rules" heading (host: with a Change link to Settings).
-- delay/at/gold/shop may be nil or "" (an older host's settings line).
local function rules_html(onDeath, delay, at, gold, shop, host)
    local death
    if onDeath == "respawn" then
        death = "they come back after " .. tostring(delay) .. " seconds, " .. choice_label("respawnAt", at)
    elseif onDeath == "watch" then
        death = "they watch another player until the mission ends"
    else
        death = "the mission fails for everyone (the host restarts or loads)"
    end
    local rows = { { "When a player dies", death } }
    if gold ~= nil and gold ~= "" then
        rows[#rows + 1] = { "Shop money", choice_label("gold", gold) }
    end
    if shop ~= nil and shop ~= "" then
        rows[#rows + 1] = { "Shop stock", choice_label("shop", shop) }
    end
    local head = '<coop_heading>Rules'
    if host then
        head = head .. '<coop_link onclick="coop.settings()">Change</coop_link>'
    else
        head = head .. " (the host's choice)"
    end
    local html = head .. '</coop_heading><coop_summary>'
    for _, r in ipairs(rows) do
        html = html .. '<coop_sumrow><coop_sumkey>' .. esc(r[1]) .. '</coop_sumkey><coop_sumval>' .. esc(r[2])
            .. '</coop_sumval></coop_sumrow>'
    end
    return html .. '</coop_summary>'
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
    -- campaign check: a fan mission on its way (tfc_fmget.c) uses the same bar, without a save's picture
    local fm = st.role == 2 and (st.phase == "downloading" or st.phase == "fmready")
    if fm then
        local label = st.fmlabel or ""
        title = label ~= "" and (string.upper(string.sub(label, 1, 1)) .. string.sub(label, 2)) or "The fan mission"
    end
    -- the text stays the same for the whole transfer: replacing text blanks it for a frame (RmlUi
    -- "No font face defined"), so only the bar's width moves
    if fm then
        local size = (st.fmsize ~= nil and st.fmsize ~= "") and (" (" .. st.fmsize .. ")") or ""
        sub = st.phase == "fmready" and "Downloaded. Loading it..." or ((st.fmws and "From the Steam Workshop" or "Downloading") .. size)
    elseif st.xfer == 1 then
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
    show(doc, "coop_thumbbox", not fm)
    local box = doc:GetElementById("coop_now")
    if box ~= nil then
        box:SetClass("nothumb", fm)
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

-- v32: the line under the status (coop_note): a notice in red (amber when it is only a heads-up, the page's own
-- colour when it only says what happened), then a short note ("Co-op is still starting...")
local function notice_html()
    local html = ""
    if tfcoop.notice ~= nil and tfcoop.notice == coop.info_notice then
        html = esc(tfcoop.notice)
    elseif tfcoop.notice ~= nil then
        local tag = tfcoop.notice == coop.warn_notice and "coop_warn" or "coop_err"
        html = '<' .. tag .. '>' .. esc(tfcoop.notice) .. '</' .. tag .. '>'
    end
    if coop.toast ~= nil and coop.ticks < coop.toast_until then
        if html ~= "" then
            html = html .. "<br/>"
        end
        html = html .. '<coop_ok>' .. esc(coop.toast) .. '</coop_ok>'
    end
    return html
end

-- v32: game version, mods and link, as one small line once both copies match (campaign check: and the campaign)
local function match_html(st)
    return '<coop_help><coop_ok>Same game version, campaign and mods (' .. tostring(st.modcount) .. ').</coop_ok> ' .. link_text(st) .. '</coop_help>'
end

-- v29: games anyone can join (the host listed them), found by a Steam search every 10 s while the Join page
-- is open. Friends' games are already listed above, so they are left out here. A game this PC can't join
-- (other mods, game version or co-op release) is greyed; clicking it says why.
-- Campaign check: the host's campaign at the start of a list row's value ("" when it is the original one and so is
-- ours), in amber when it isn't the one loaded here: joining says so and offers what fixes it
local function camp_text(c, diff)
    if (c == nil or c == "") and not diff then
        return ""
    end
    local t = (c ~= nil and c ~= "") and esc(c) or "Original campaign"
    if diff then
        return '<span class="fair">' .. t .. '</span>, '
    end
    return t .. ", "
end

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
                rows = rows .. '<coop_row onclick="coop.join_to(\'' .. esc(g.a) .. '\', true)">' .. esc(g.n)
                    .. '<coop_rowval>' .. camp_text(g.c, g.cd) .. esc(what) .. ping .. '</coop_rowval></coop_row>'
            else
                local note = g.own and "your own game" or "can't join"
                rows = rows .. '<coop_row class="off" onclick="coop.open_why(\'' .. esc(g.a) .. '\')">' .. esc(g.n)
                    .. '<coop_rowval>' .. camp_text(g.c, g.cd) .. esc(what) .. ', ' .. note .. '</coop_rowval></coop_row>'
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
        return head .. "<coop_help>Looking...</coop_help>"
    elseif state == 2 then
        return head .. "<coop_help>None right now. A game shows here when its host lets anyone join.</coop_help>"
    elseif state == 3 then
        return head .. "<coop_help><coop_warn>Steam didn't answer the search.</coop_warn> Trying again every 10 seconds.</coop_help>"
    end
    return ""
end

-- The first view: Host or Join. It needs nothing from the proxy, so it is also drawn before the proxy's
-- first state file exists (v32: the page used to open on "Starting..." and fill in a moment later, a jump).
local function choose_view(doc)
    set_status(doc, "Play the campaign with a second player.")
    set_html(doc, "coop_players", "")
    set_html(doc, "coop_info", "One player hosts and loads a save or starts a new game, and you go on together from mission to mission. The other player joins with an invite, the host's code or the open games list."
        .. "<coop_help>Both need the same game version and mods. The host's saves keep each player's own gear and loot.</coop_help>")
    set_html(doc, "coop_lists", "")
    set_html(doc, "coop_extra", "")
    show(doc, "coop_join", false)
    show(doc, "coop_now", false)
    set_buttons(doc, {
        { "Host", "coop.host()" },
        { "Join", "coop.join_form()" },
        { "Back", "coop.close_page()" },
    })
end

-- Main refresh ------------------------------------------------------------------------------------------

-- Campaign check: what the page offers when the campaign is all that differs from the host's (the proxy's fmoffer:
-- tfc_fmget.c)
local function fm_offer_html(st)
    if st.fmoffer == "get" then
        return '<coop_link onclick="coop.fm_get_click()">Download it from the host (' .. esc(st.fmsize or "") .. ')</coop_link>'
    elseif st.fmoffer == "wsget" then
        local size = (st.fmsize ~= nil and st.fmsize ~= "") and (" (" .. esc(st.fmsize) .. ")") or ""
        return '<coop_link onclick="coop.fm_get_click()">Subscribe on the Steam Workshop and join again' .. size .. '</coop_link>'
    elseif st.fmoffer == "wsupd" then
        return '<coop_link onclick="coop.fm_get_click()">Update it from the Steam Workshop and join again</coop_link>'
    elseif st.fmoffer == "load" then
        return '<coop_link onclick="coop.fm_load()">Load ' .. esc(st.fmlabel or "it") .. ' and join again</coop_link>'
    elseif st.fmoffer == "reset" then
        return '<coop_link onclick="coop.fm_load()">Load the original campaign and join again</coop_link>'
    end
    return ""
end

-- A game from the open games list (or an open game on this network) is anyone's: ask first (dialog_coop_fmget.rml)
function coop.fm_get_click()
    local st = tfcoop.read_state() or {}
    if tfcoop.join_open and st.fmoffer == "get" then   -- (a Workshop item comes from Steam, not from the host)
        kex.open_dialog("dialog_coop_fmget.rml")
    else
        coop.fm_get()
    end
end

function coop.fill_fmget(doc)
    local st = tfcoop.read_state() or {}
    local el = doc:GetElementById("coop_fmget_text")
    if el ~= nil then
        el.inner_rml = "Download " .. esc(st.fmlabel or "the fan mission") .. " (" .. esc(st.fmsize or "") .. ") from this host? "
            .. "You found the game in the open games list. A fan mission brings its own scripts, so only take one from someone you trust."
    end
end

function coop.fm_get()
    local st = tfcoop.read_state()
    if st == nil or (st.fmoffer ~= "get" and st.fmoffer ~= "wsget" and st.fmoffer ~= "wsupd") then
        return
    end
    tfcoop.notice = nil
    kex.execute("tfcoop_log page: downloading " .. tostring(st.fmlabel) .. (st.fmoffer == "get" and " from the host" or " from the Steam Workshop"))
    kex.execute("tfcoop_fmget")
end

function coop.fm_load()
    local st = tfcoop.read_state()
    if st ~= nil and st.fmoffer == "load" and st.fmfile ~= nil and st.fmfile ~= "" then
        coop.fm_switch(st.fmfile)
    elseif st ~= nil and st.fmoffer == "reset" then
        coop.fm_switch("")   -- the original campaign
    end
end

-- Cancel while a fan mission downloads or loads: the download connection closes (its .part goes), the Join page stays.
-- A Workshop item stays subscribed and Steam finishes it by itself.
function coop.fm_cancel()
    local st = tfcoop.read_state() or {}
    kex.execute("tfcoop_log page: download cancelled")
    tfcoop.fm_pending = nil
    kex.execute("tfcoop_leave")
    coop.mode = "join"
    if st.fmws then
        tfcoop.notice = "Download cancelled. You're still subscribed to it on the Steam Workshop, so Steam finishes the download by itself."
    else
        tfcoop.notice = "Download cancelled."
    end
    coop.info_notice = tfcoop.notice   -- not an error: the page's own colour
    coop.refresh()
end

function coop.fm_act(st)
    if st.fmoffer == "get" or st.fmoffer == "wsget" or st.fmoffer == "wsupd" then
        coop.fm_get_click()
    elseif st.fmoffer == "load" or st.fmoffer == "reset" then
        coop.fm_load()
    end
end

-- The campaign in fms\<file> (or "workshop:<id>"), loaded as the game's Campaign list does it (dialog_campaigns.rml:
-- select, load), then the same game joined again and the menus reloaded so they take the campaign's own files. The
-- reload comes on the next frame from the game's own update (tfcoop_menureload), not with kex.reload_all_documents from
-- here: that ran inside this page's event and crashed the game (runs fg1, fg4). Whether the load took is asked of the
-- proxy (tfcoop.fm_current): a Workshop item Steam has only just installed reaches the game's own list a moment later
-- (with Steam's "download finished"), so it is tried again every two seconds for up to half a minute.
-- file "" is the original campaign: the Campaign list calls it by the game's name, and loading it resets the fan mission
-- (thief.load_campaign compares the choice with that name and runs mod_fm_reset).
local ORIGINAL_CAMPAIGN = "The Dark Project"

function coop.fm_switch(file)
    tfcoop.fm_pending = { file = file, target = tfcoop.join_target, tries = 0, wait = 0 }
    kex.execute("tfcoop_log page: loading the campaign " .. (file ~= "" and file or ORIGINAL_CAMPAIGN) .. ", then joining " .. tostring(tfcoop.join_target) .. " again")
    coop.fm_try()
end

function coop.fm_try()
    local p = tfcoop.fm_pending
    if p == nil then
        return
    end
    p.tries = p.tries + 1
    local name = p.file ~= "" and p.file or ORIGINAL_CAMPAIGN
    kex.execute("mod_fm_list")
    thief.select_campaign(name)
    thief.load_campaign()
    local cur = tfcoop.fm_current()
    if tfcoop.fm_same(cur, p.file) then
        tfcoop.fm_pending = nil
        kex.execute("tfcoop_log page: the campaign " .. name .. " loaded (try " .. p.tries .. ")")
        if p.target ~= nil and p.target ~= "" then
            coop.mode = "join"
            kex.execute("tfcoop_join " .. p.target)
        end
        tfcoop.fm_refill = p.target   -- the rebuilt page shows it in the code field (coop.on_load)
        kex.execute("tfcoop_menureload")
    elseif p.tries >= 15 then
        tfcoop.fm_pending = nil
        if p.file == "" then
            tfcoop.notice = "The original campaign didn't load. Load it from the main menu (Campaign), then join again."
        else
            tfcoop.notice = "The fan mission didn't load. Load it from the main menu (Campaign), then join again."
        end
        kex.execute("tfcoop_log page: the campaign " .. name .. " didn't load in " .. p.tries .. " tries (the game has \"" .. tostring(cur) .. "\")")
    else
        p.wait = 8   -- page ticks (about four a second) until the next try
    end
end

function coop.refresh()
    local doc = coop.doc
    if doc == nil then
        return
    end
    local st = tfcoop.read_state()
    local note = notice_html()
    set_html(doc, "coop_note", note)   -- v32: its own line under the status
    show(doc, "coop_note", note ~= "")   -- v33: only while it has something to say (no gap under the status)

    if st == nil then
        -- no answer from the proxy: dxgi.dll missing, or not switched on
        local px = coop.ticks > 8 and tfcoop.read_proxy() or nil
        if px ~= nil and px.ok == false then
            -- v19: the proxy says why (a newer game update, a hook that didn't go in)
            set_status(doc, "Co-op is off.", "err")
            set_html(doc, "coop_info", esc(px.why))
        elseif coop.ticks > 8 then
            set_status(doc, "Co-op isn't running.", "err")
            set_html(doc, "coop_info", "Co-op files are missing. Put dxgi.dll next to Thief1Remastered.exe, enable Taffer's Co-op in Extras &gt; Mods, then restart the game.")
        elseif coop.mode == "choose" then
            choose_view(doc)
            return
        else
            set_status(doc, "Starting...")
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
    -- v42: a client counts from the host's go (before it, a host in a mission may still be deciding)
    if st.peer and (st.role ~= 2 or st.netgo == true) and (st.players or 0) < 2 then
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
        choose_view(doc)

    elseif coop.mode == "host" then
        show(doc, "coop_join", false)
        if st.role == 1 then
            set_status(doc, esc(st.msg), status_tone(st))
        else   -- v32: the first moment after Host, before the proxy has started (its line was still empty). v39: the
            -- proxy's own words, so the line isn't redrawn (and blank for a frame) when they arrive
            set_status(doc, "Waiting for a player to join.")
        end
        set_html(doc, "coop_players", players_html(st))
        local addrs = st.addrs
        if addrs == nil or addrs == "" then
            addrs = "(unknown)"
        end
        local info = ""
        local have_code = st.steam and st.code ~= nil and st.code ~= ""
        -- the proxy says steam = false until Steam has started, so "no Steam" only after 2 s of that, or when
        -- Steam couldn't make the game (lobby 3)
        coop.host_since = coop.host_since or coop.ticks
        local no_steam = st.lobby == 3 or (not st.steam and coop.ticks - coop.host_since > 8)
        if not st.peer then
            -- v32: the code line keeps its place and size from the first frame ("..." until Steam has made the
            -- code), and the help under it keeps one length, so nothing jumps while Steam and the router answer.
            local port = tostring(st.port)
            if not no_steam then
                local code = have_code and esc(st.code) or '<coop_addr_text>...</coop_addr_text>'
                local copy = have_code and ('<coop_link onclick="coop.copy_code()">Copy</coop_link>' .. copied_html()) or ''
                -- v39: the network address has its own line from the first frame ("..." until the proxy has
                -- hosted): added to the end of the first line it made that line wrap a moment after Host, a jump
                -- v40: an address join needs the code too, unless the game is listed
                local with = st.listing == "listed" and "." or ", with the code."
                local lan = "<br/>On your network they can also use ..."
                if st.addrs ~= nil and st.addrs ~= "" then
                    lan = "<br/>On your network they can also use " .. esc(st.addrs) .. with
                elseif st.role == 1 then   -- hosting and this PC has no address to give
                    lan = ""
                end
                info = '<coop_code>' .. code .. copy .. '</coop_code>'
                    .. '<coop_help' .. (lan ~= "" and ' class="two"' or '') .. '>Give the other players this code, or use Invite Friend.' .. lan .. "</coop_help>"
            else
                -- v18: the router forward (UPnP) matters here: without Steam an address is the only way in
                local fwd
                if st.upnpstate == 2 and st.extip ~= nil and st.extip ~= "" then
                    fwd = "From outside your network: " .. esc(st.extip) .. " (port " .. port .. " is forwarded)."
                elseif st.upnpstate == 3 then   -- v21: say why, and what still works
                    local why = st.upnpfail == 2 and "Your router refused to forward port " .. port .. "."
                        or "Your router didn't answer the request for port " .. port .. " (UPnP may be off)."
                    fwd = "<coop_warn>" .. why .. "</coop_warn> Over the internet, forward port " .. port .. " (TCP and UDP) to this PC in your router."
                elseif st.upnpstate == 1 then
                    fwd = "Asking your router to forward port " .. port .. "..."
                else
                    fwd = "Over the internet, port " .. port .. " must be forwarded in your router (see the README)."
                end
                -- Steam can be running and still have made no game (lobby 3): the status line says why
                -- v40: the code is then only the host's key, typed with the address (Copy takes both)
                local key = (st.key ~= nil and st.key ~= "" and st.listing ~= "listed") and st.key or ""
                local needs = key ~= "" and "this address and the code beside it. " or "this address. "
                local why = st.steam and "Steam didn't make the game, so the other players need " .. needs
                    or "Steam isn't running, so the other players need " .. needs
                local keytext = key ~= "" and (' <coop_addr_text>code</coop_addr_text> ' .. esc(key)) or ''
                info = '<coop_code>' .. esc(addrs) .. ' <coop_addr_text>port ' .. port .. '</coop_addr_text>' .. keytext
                    .. '<coop_link onclick="coop.copy()">Copy</coop_link>' .. copied_html() .. '</coop_code>'
                    .. "<coop_help>" .. why .. fwd .. "</coop_help>"
            end
        end
        if st.peer then
            -- v32: the status line already says who joined; the players panel shows them
            if st.phase == "ready" and st.players >= 2 then
                info = "Load a save with Load Game, or start a new game with New Game. It loads for " .. esc(st.peername) .. " too."
            elseif netwait_long then
                info = "<coop_warn>" .. NETWAIT_HELP .. "</coop_warn>"
            end
            info = info .. match_html(st)
        end
        set_html(doc, "coop_info", info)
        show(doc, "coop_copied", coop.ticks < coop.copied_until)   -- v33 (after a rebuild too: it comes back hidden)
        now_playing(doc, st)
        -- a player who couldn't join: both mod lists
        local extra = ""
        if not st.peer and st.peermods ~= nil and st.peermods ~= "" and st.peermods ~= st.mods then
            extra = '<coop_heading>Mods of the player who tried to join</coop_heading>' .. mod_table_html(st)
        end
        extra = extra .. rules_html(st.onDeath, st.respawnDelay, st.respawnAt, st.gold, st.shop, true)
        -- v29: who can find the game. The code and invites always work; listed, it is also in other players'
        -- open games list until someone joins.
        local lists = ""
        if not st.peer and not no_steam then   -- v32: from the start, not only once the code is there
            lists = '<coop_row id="coop_row_listing" onclick="coop.cycle(\'listing\')">Who can join<coop_rowval>'
                .. esc(choice_label("listing", st.listing or "unlisted")) .. '</coop_rowval></coop_row>'
            if st.listing == "listed" then
                lists = lists .. "<coop_help>Players with the same game version and mods find it under Open games until someone joins.</coop_help>"
            else
                lists = lists .. "<coop_help>Your Steam friends see it on their Join page either way.</coop_help>"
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
        elseif not st.peer and not no_steam then   -- v32: from the start (coop.invite waits for the code)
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
        local busy = st.role == 2 and (st.phase == "connecting" or st.phase == "handshake" or st.phase == "downloading" or st.phase == "fmready")
        show(doc, "coop_join", not connected and not busy)
        coop.form_open = not connected and not busy

        -- the host went away: leave the game's own session too, so a new join starts clean
        if st.role == 2 and (st.phase == "left" or st.phase == "failed") and coop.joined_net then
            coop.joined_net = false
            kex.execute("net_leave")
        end

        -- campaign check: a campaign load still trying (coop.fm_try)
        if tfcoop.fm_pending ~= nil then
            tfcoop.fm_pending.wait = tfcoop.fm_pending.wait - 1
            if tfcoop.fm_pending.wait <= 0 then
                coop.fm_try()
            end
        end
        -- campaign check: a downloaded fan mission is in fms\ now: load it and join again (once per download)
        if (st.fmdone or 0) > (tfcoop.fm_done_seen or 0) then
            tfcoop.fm_done_seen = st.fmdone
            if st.fmdonefile ~= nil and st.fmdonefile ~= "" then
                coop.fm_switch(st.fmdonefile)
                return
            end
        end
        if st.fmtestopen then
            tfcoop.join_open = true   -- test only (coop_run fmopen): as if joined from the open games list
        end
        if st.fmauto and st.role == 2 and st.phase == "mismatch" and st.fmoffer ~= "" and not tfcoop.fm_auto_done then
            tfcoop.fm_auto_done = true   -- test only (coop_run fmauto): once, as if the link was clicked
            kex.execute("tfcoop_log page: test - the offer \"" .. st.fmoffer .. "\" taken by itself")
            coop.fm_act(st)
        end

        -- handshake passed and the host says go (v42: a host in a mission first lets us in): join the game's own session too
        if st.role == 2 and st.peer and st.netgo == true and not coop.joined_net then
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
            set_status(doc, "Join a game")
        else
            set_status(doc, esc(st.msg), status_tone(st))
        end
        local fmget = st.role == 2 and (st.phase == "downloading" or st.phase == "fmready")   -- campaign check: no session yet
        set_html(doc, "coop_players", (connected or busy) and not fmget and players_html(st) or "")

        local info = ""
        if connected then
            info = "Stay on this page: the host's choice loads by itself."
            if netwait_long then
                info = "<coop_warn>" .. NETWAIT_HELP .. "</coop_warn>"
            end
            info = info .. match_html(st)
        elseif st.role == 2 and st.phase == "failed" and not string.find(st.msg or "", "already playing", 1, true)
            and not string.find(st.msg or "", "code", 1, true)   -- v40: a refused code says what to do itself
            and not string.find(st.msg or "", "is in a mission", 1, true)   -- v42: the host's mission: refused, not lost
            and not string.find(st.msg or "", "said not now", 1, true) and not string.find(st.msg or "", "didn't answer", 1, true)
            and not string.find(st.msg or "", "s mission:", 1, true) then
            -- v32: what to check, right under the red status (it was at the foot of the page, under the lists)
            if is_code(coop.join_addr) then
                info = "<coop_help>Check that the host is still hosting. The code changes each time they click Host.</coop_help>"
            else
                info = "<coop_help>Check that the host is still hosting. Over the internet, use their code: an address needs port "
                    .. tostring(st.port) .. " (TCP and UDP) forwarded to the host's PC.</coop_help>"
            end
        end
        if st.role == 2 and st.phase == "mismatch" then
            info = fm_offer_html(st)   -- campaign check: what fixes a different campaign
        end
        set_html(doc, "coop_info", info)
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
                    -- v40: a listed game joins at once; any other needs the host's code as well
                    local call = h.open and ("coop.join_to('" .. esc(a) .. "', true)") or ("coop.fill_addr('" .. esc(a) .. "')")
                    lists = lists .. '<coop_row onclick="' .. call .. '">' .. esc(h.n)
                        .. '<coop_rowval>' .. camp_text(h.c, h.cd) .. esc(note) .. '</coop_rowval></coop_row>'
                end
            else   -- v39: from the first frame, not once the proxy reports the search (it pushed Recent down)
                lists = lists .. '<coop_heading>On this network</coop_heading><coop_help>Looking for hosts...</coop_help>'
            end
            if st.recent ~= nil and #st.recent > 0 then
                lists = lists .. '<coop_heading>Recent</coop_heading>'
                for _, r in ipairs(st.recent) do
                    local name = r.n ~= "" and r.n or r.a
                    lists = lists .. '<coop_row onclick="coop.fill_addr(\'' .. esc(r.a) .. '\')">' .. esc(name)
                        .. '<coop_rowval>' .. esc(r.a) .. '</coop_rowval></coop_row>'
                end
            end
        end
        set_html(doc, "coop_lists", lists)

        -- mismatch: the mods that differ; connected: the host's rules
        local extra = ""
        if st.role == 2 and st.phase == "mismatch" and st.peermods ~= "" and st.peermods ~= st.mods then
            extra = mod_table_html(st)
        elseif connected and st.hostsettings ~= nil and st.hostsettings ~= "" then
            local d, delay, at, gold, shop = string.match(st.hostsettings, "^([^|]*)|([^|]*)|([^|]*)|?([^|]*)|?([^|]*)$")
            if d ~= nil then
                extra = rules_html(d, delay, at, gold, shop, false)
            end
        end
        set_html(doc, "coop_extra", extra)

        if fmget then   -- campaign check: a download stops; the page stays on Join
            set_buttons(doc, { { "Cancel", "coop.fm_cancel()" } })
        elseif connected or busy then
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
    set_status(doc, "Settings")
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
        rows = rows .. '<coop_heading>For everyone (the host decides)</coop_heading>'
        row("onDeath", "When a player dies", st.onDeath)
        if st.onDeath == "respawn" then
            row("respawnDelay", "They come back after", st.respawnDelay)
            row("respawnAt", "Where they come back", st.respawnAt)
        end
        row("gold", "Each player's shop money", st.gold)
        row("shop", "The shop's stock", st.shop)
        row("upnp", "Ask the router to forward port " .. tostring(st.port), st.upnp or "off")
        row("lateJoin", "Players can join a running mission", st.lateJoin or "ask")   -- v42
        row("maxPlayers", "Players in a game, you included", st.maxPlayers or 4)   -- phase 2b
        rows = rows .. '<coop_heading>Just for you</coop_heading>'
    else
        rows = rows .. '<coop_heading>For everyone (the host decides)</coop_heading>'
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
        rows = rows .. '<coop_heading>Just for you</coop_heading>'
    end
    row("watchView", "While dead, watch another player", st.watchView)
    row("partnerMarker", "Show where the other players are", st.partnerMarker or "both")
    row("partnerDistance", "Show how far away they are", st.partnerDistance or "on")
    -- v17: the outfit and its colour (a colour the outfit doesn't take shows as "Original colours")
    local skin, colour = "garrett", "original"
    for _, c in ipairs(CHOICES.skin) do if c[1] == st.skin then skin = c[1] end end
    for _, c in ipairs(CHOICES.skin_colours[skin] or {}) do if c == st.colour then colour = c end end
    row("skin", "How you look to the other players", skin)
    row("colour", "Colour", colour)
    local help = "Click a line to change it. Changes apply from the next mission."
    if st.role == 2 then
        help = "Click one of your lines to change it. Changes apply from the next mission."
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
