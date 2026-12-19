-- Taffer's Co-op: the Co-op page (menu/coop.rml).
--
-- The page talks to the co-op DLL (tfcoop.dll) with console commands (kex.execute "tfcoop_...") and reads
-- the proxy's answers from tfengine/tfcoop/state_<key>.lua about four times a second. Lua has no timers, so
-- the poll is an animation that restarts itself (the same trick as base.kpf's dialog_saving.rml).
-- The game's own net_host / net_client / net_leave run the actual game session.
--
-- v43: one page, four views in the game's own frames (coop.rml): the hub (main menu button column), Join Game
-- (Options frame with tabs), the lobby (Mods frame) and Settings (Options frame). The lobby has a ready check: the
-- host's Load Game / New Game only chooses (tfcoop.pending, modscript.lua), the players press Ready, and the host's
-- Start runs the choice.

coop = {}

-- page mode: "choose" (hub), "host", "join", "settings". The view shown follows from it (coop.view_of).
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
coop.view = nil       -- v43: the view on screen
coop.jtab = nil       -- v43: Join Game's tab ("friends", "public", "lan", "recent")
coop.stab = "rules"   -- v43: Settings' tab ("rules", "thief", "mission", "net")
coop.sel = nil        -- v43: the focused row of the Join Game list (its index)
coop.direct_open = false
coop.focus_key = nil  -- v43: the focused Settings row

local DIFFS = { [0] = "Normal", [1] = "Hard", [2] = "Expert" }

local function esc(s)
    s = tostring(s or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    s = string.gsub(s, "\"", "&quot;")
    return s
end

-- a value inside a quoted Lua string in an onclick attribute
local function q(s)
    s = string.gsub(tostring(s or ""), "\\", "\\\\")
    s = string.gsub(s, "'", "\\'")
    return esc(s)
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
    local key = id .. ".hidden"
    if coop.shown[key] == not visible then
        return
    end
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:SetClass("hidden", not visible)
        coop.shown[key] = not visible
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

local function set_class(doc, id, cls, on)
    local key = id .. "." .. cls
    if coop.shown[key] == on then
        return
    end
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:SetClass(cls, on)
        coop.shown[key] = on
    end
end

local function focus(doc, id)
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:Focus()
    end
end

-- The hub's buttons, built like the main menu's (first/last get the end caps).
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
    if first ~= nil and coop.view == "hub" then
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

-- v33: "Copied" beside the Copy button for about four seconds. Always in the markup and only shown or hidden: a
-- change to the markup would rebuild the line and lose the button's focus.
coop.copied_until = 0
local function copied_html()
    return '<coop_copied id="coop_copied" class="hidden">Copied</coop_copied>'
end

-- v32: a status line is red for a problem and amber for a warning. Most problems come with their own phase;
-- a few arrive while the session goes on ("ready", "listening") and only their wording tells them apart.
local function status_tone(st)
    if st.phase == "failed" or st.phase == "mismatch" then
        return "err"
    elseif st.phase == "left" then
        return "warn"
    end
    -- the proxy's own sentences (tfc_session.c, tfc_tunnel.c, tfcoop.c); something still works after a warning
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

-- the hub's status line
local function set_status(doc, text, tone)
    set_html(doc, "coop_status", text)
    set_attr(doc, "coop_status", "class", tone or "")
end

-- a view's one message line (coop_jmsg, coop_lmsg): text and tone ("", "err", "warn")
local function set_msg(doc, id, html, tone)
    set_html(doc, id, html)
    set_attr(doc, id, "class", tone or "")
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

-- v43: "Assassins, Expert" (coop.slot_info, the host's tfcoop_info) -> "Assassins", "Expert"
local function split_info(info)
    info = info or ""
    local m, d = string.match(info, "^(.*), ([^,]+)$")
    if m ~= nil and (d == "Normal" or d == "Hard" or d == "Expert") then
        return m, d
    end
    return info, ""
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
        tfcoop.pending = nil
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
    coop.jtab = nil   -- picked again: Friends when a friend hosts, else Public
    tfcoop.notice = nil
    -- v40: the address field starts empty (a code typed over a remembered address would have gone to that address);
    -- the last host is under Recent
    coop.refresh()
    focus(coop.doc, "coop_code")
end

-- A Steam game from a list ("steam:<lobby>"), or a game on this network that anyone may join: no code needed
function coop.join_to(addr, open)
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = addr
    tfcoop.join_target = addr        -- campaign check: joined again after a campaign loads (coop.fm_switch)
    tfcoop.mod_done_seen = (tfcoop.state or {}).moddone   -- the host's mods: only a download from this join switches
    tfcoop.join_open = open == true  -- a game anyone may join: a fan mission download asks first
    if string.sub(addr, 1, 6) ~= "steam:" then
        set_field("coop_addr", addr)
    end
    kex.execute("tfcoop_joinopen " .. (open == true and "1" or "0"))   -- 0.23.0: no plugins from a game in the public list
    kex.execute("tfcoop_join " .. addr)
    coop.refresh()
end

-- v40: a host on this network or a recent one: the address goes in its field, and the host's code is needed too
function coop.fill_addr(addr)
    set_field("coop_addr", addr)
    coop.direct_open = true
    if field("coop_code") ~= "" then
        coop.connect()
        return
    end
    tfcoop.notice = "Enter the host's lobby code too, then Join."
    coop.warn_notice = tfcoop.notice
    coop.refresh()
    focus(coop.doc, "coop_code")
end

function coop.toggle_direct()
    coop.direct_open = not coop.direct_open
    coop.refresh()
    if coop.direct_open then
        focus(coop.doc, "coop_addr")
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
        tfcoop.notice = "Enter the host's lobby code first."
        coop.refresh()
        return
    end
    local target
    if addr == "" then
        if code_len(code) < 12 then
            tfcoop.notice = "That code is too short. A short code only works with the host's address (Direct Connect)."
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

-- v18: Enter in the code/address field connects. v43: the text box keeps PageUp/PageDown (and the shoulder buttons) to
-- itself, so the tabs are switched here too
function coop.addr_keydown(ev)
    local key = ev.parameters["key_identifier"]
    local K = rmlui.key_identifier
    if key == K["RETURN"] or key == K["NUMPADENTER"] then
        coop.connect()
    elseif key == K["PRIOR"] or key == K["NEXT"] or key == K["JOY_LEFTSHOULDER"] or key == K["JOY_RIGHTSHOULDER"] then
        ev:StopPropagation()   -- (the page's own handler would switch a second time if it hears it as well)
        coop.on_keydown(ev)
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
        toast("Steam is still setting up the lobby. Try again in a moment.")
        coop.refresh()
        return
    end
    kex.execute("tfcoop_invite")
end

-- v18: a Steam invite or "Join Game" (st.invite = "steam:<lobby>", v40: then the key if the invite had it): join it,
-- unless we already play with someone
function coop.take_invite(st, target)
    if st.peer then
        tfcoop.notice = "You were invited to another lobby. Leave this one to join it."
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
    tfcoop.pending = nil
    coop.joined_net = false
    coop.join_addr = target
    set_field("coop_addr", "")
    set_field("coop_code", "")
    kex.execute("tfcoop_log page joins the Steam invite " .. target)
    tfcoop.join_target = target   -- campaign check (coop.fm_switch)
    tfcoop.join_open = false
    kex.execute("tfcoop_join " .. target)
end

-- v29: the public games: search again now
function coop.refresh_open()
    kex.execute("tfcoop_scan r")
end

-- v29: a greyed public game: say why it can't be joined from here (by its lobby: the list is searched again every 10 s)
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

-- v43: the lobby's Load Game / New Game: only once someone has joined (alone, the game would load or start for the
-- host only), and the choice they lead to waits for Ready and Start (tfcoop.lobby_pick, modscript.lua)
local function lobby_pick_ok()
    local st = tfcoop.read_state()
    if st == nil or st.role ~= 1 or not st.peer then
        toast("Wait for the other players to join first.")
        coop.refresh()
        return false
    end
    tfcoop.lobby_pick = true
    return true
end

function coop.load_game()
    if lobby_pick_ok() then kex.push_menu("load_game.rml") end
end

function coop.new_game()
    if lobby_pick_ok() then kex.push_menu("mission_new.rml") end
end

function coop.settings(tab)
    if coop.mode ~= "settings" then
        coop.back_mode = coop.mode
    end
    coop.mode = "settings"
    coop.stab = tab or coop.stab or "rules"
    coop.refresh()
end

function coop.settings_done()
    coop.mode = coop.back_mode
    coop.refresh()
end

-- Settings rows cycle through their values. The labels are short (the help line under the rows explains them).
local CHOICES = {
    onDeath = { { "endMission", "Mission fails" }, { "respawn", "Respawn" }, { "watch", "Spectate" } },
    respawnDelay = { { "5", "5 seconds" }, { "10", "10 seconds" }, { "20", "20 seconds" }, { "30", "30 seconds" }, { "60", "60 seconds" } },
    respawnAt = { { "partner", "Near a player" }, { "start", "Mission start" }, { "deathSpot", "Where they fell" } },
    watchView = { { "thirdPerson", "Behind them" }, { "firstPerson", "Through their eyes" } },
    gold = { { "own", "Own loot" }, { "shared", "Shared" }, { "split", "Split evenly" } },
    shop = { { "separate", "Separate" }, { "shared", "Shared" } },
    upnp = { { "on", "On" }, { "off", "Off" } },
    listing = { { "unlisted", "Private" }, { "listed", "Public" } },   -- v29
    lateJoin = { { "ask", "Ask me" }, { "yes", "Always" }, { "no", "Between missions" } },   -- v42
    shareMods = { { "on", "Any mod" }, { "off", "Taffer's only" } },
    acceptPlugins = { { "off", "Off" }, { "on", "From Steam friends" } },   -- 0.23.0: plugins from a host (tfc_plugget.c)
    maxPlayers = { { "2", "2" }, { "3", "3" }, { "4", "4" } },   -- phase 2b
    partnerMarker = { { "both", "Name and arrow" }, { "tag", "Name" }, { "arrow", "Arrow" }, { "none", "Off" } },
    partnerDistance = { { "on", "On" }, { "off", "Off" } },
    -- skins (written by make_skins.py)
    skin = { { "garrett", "Garrett" }, { "thief", "Hooded thief" }, { "guard", "City watch" }, { "bafford", "Bafford's guard" }, { "mage", "Mage tower guard" }, { "hammer", "Hammerite" } },
    colour = { { "original", "Original colours" }, { "red", "Crimson" }, { "blue", "Midnight blue" }, { "green", "Forest green" }, { "grey", "Ash grey" } },
    skin_colours = { garrett = { "original", "red", "blue", "green", "grey" }, thief = { "original", "red", "blue", "green", "grey" }, guard = { "original", "red", "blue", "green", "grey" }, bafford = { "original" }, mage = { "original", "red", "blue", "green", "grey" }, hammer = { "original", "blue", "green", "grey" } },
    -- end skins
}

-- v43: Settings rows: the name shown, and what the help line says while the row has the focus
local SETTING_NAME = {
    onDeath = "On death", respawnDelay = "Respawn delay", respawnAt = "Respawn at", gold = "Shop gold", shop = "Shop stock",
    lateJoin = "Join in progress", maxPlayers = "Max players", listing = "Who can join", upnp = "UPnP port forwarding", shareMods = "Share mods", acceptPlugins = "Accept plugins",
    skin = "Outfit", colour = "Colour", watchView = "Spectate view", partnerMarker = "Player markers", partnerDistance = "Distance",
}
local SETTING_HELP = {
    onDeath = '<coop_hk>Mission fails:</coop_hk> the host loads a save or restarts, for everyone. <coop_hk>Spectate:</coop_hk> the dead player watches the others until the mission ends. <coop_hk>Respawn:</coop_hk> they come back after a delay.',
    respawnDelay = "How long a dead player waits before coming back.",
    respawnAt = "Where a dead player comes back: near another player, where the mission started, or where they fell.",
    gold = '<coop_hk>Own loot:</coop_hk> each player shops with what they stole. <coop_hk>Shared:</coop_hk> everyone shops with everything stolen. <coop_hk>Split evenly:</coop_hk> the loot is divided between the players.',
    shop = '<coop_hk>Separate:</coop_hk> each player has the full stock. <coop_hk>Shared:</coop_hk> what one player buys is gone for the others.',
    lateJoin = 'Whether players can join a mission that is already running. <coop_hk>Ask me:</coop_hk> you answer in the game menu.',
    maxPlayers = "How many players the lobby takes, you included. Players already in stay.",
    listing = '<coop_hk>Private:</coop_hk> players join with your lobby code or a Steam invite. <coop_hk>Public:</coop_hk> it is also listed under Public for players with the same game version and mods. Steam friends see it either way.',
    upnp = "When you host. Asks your router to forward the co-op port. Only needed when players join by address (Direct Connect).",
    shareMods = 'When you host. <coop_hk>Any mod:</coop_hk> a player who is missing one of your mods, or has another version, can download it from you. <coop_hk>Taffer\'s only:</coop_hk> only Taffer\'s packs are sent. Mods that come with the game never are.',
    acceptPlugins = 'When you join. Plugins are DLLs that run with full access to your PC. <coop_hk>From Steam friends:</coop_hk> in a game hosted by a Steam friend, you can download the plugins you are missing, after a list of them asks you. The game then restarts with them. <coop_hk>Off:</coop_hk> you install plugins yourself.',
    skin = "How the other players see you.",
    colour = "The outfit's colour. Some outfits come in one colour only.",
    watchView = "How you watch another player while you are dead.",
    partnerMarker = "What shows over the other players during a mission.",
    partnerDistance = "Whether their markers say how far away they are.",
}

local function choice_label(key, value)
    for _, c in ipairs(CHOICES[key] or {}) do
        if c[1] == tostring(value) then
            return c[2]
        end
    end
    return tostring(value)
end

-- dir 1 = the next value (click, Right), -1 = the one before (Left)
function coop.cycle(key, dir)
    local st = tfcoop.state
    if st == nil or CHOICES[key] == nil then
        return
    end
    if st.role == 2 and (key == "onDeath" or key == "respawnDelay" or key == "respawnAt" or key == "gold" or key == "shop"
        or key == "lateJoin" or key == "maxPlayers" or key == "listing" or key == "upnp" or key == "shareMods") then
        return   -- the host's choice on a client's page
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
    local at = 0
    for i, c in ipairs(list) do
        if c[1] == cur then
            at = i
        end
    end
    local n = #list
    local nxt = list[((at - 1 + (dir or 1)) % n) + 1][1]
    if at == 0 then
        nxt = list[1][1]
    end
    kex.execute("tfcoop_set " .. key .. "=" .. nxt)
end

function coop.set_focus(key)
    if coop.focus_key ~= key then
        coop.focus_key = key
        coop.refresh()
    end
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
    local name = (st ~= nil and st.peername ~= nil and st.peername ~= "") and st.peername or "the other players"
    local el = doc:GetElementById("coop_leave_text")
    if el ~= nil then
        if st ~= nil and st.role == 1 then
            el.inner_rml = "Leave the lobby? " .. esc(name) .. " will be disconnected."
        else
            el.inner_rml = "Leave " .. esc(name) .. "'s lobby?"
        end
    end
end

function coop.leave()
    local st = tfcoop.read_state()
    if st ~= nil and st.role ~= 0 then
        kex.execute("tfcoop_leave")
        kex.execute("net_leave")
    end
    pcall(tfcoop.mods_restore)   -- the host's mods were only for this game: the player's own back
    coop.mode = "choose"
    coop.joined_net = false
    coop.host_since = nil
    tfcoop.notice = nil
    tfcoop.starting = nil
    tfcoop.chosen_slot = nil
    tfcoop.pending = nil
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

-- Esc / Back: Settings goes back; Join Game goes back to the hub (a download stops first); the lobby is left (asks
-- first while others are in); the hub closes the page.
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

-- v43: the ready check -------------------------------------------------------------------------------------

-- "2:1,3:0," -> { [2] = true, [3] = false }
local function ready_map(st)
    local t = {}
    for seat, r in string.gmatch(st.ready or "", "(%d+):(%d)") do
        t[tonumber(seat)] = r == "1"
    end
    return t
end

-- host: can Start run now? Returns true, or false and why (for the lobby's message line)
local function can_start(st)
    if st.role ~= 1 then
        return false, ""
    end
    if not st.peer then
        return false, "Waiting for players to join."
    end
    if st.joining == true or (st.handshaking or 0) > 0 then
        return false, "A player is still joining."
    end
    if tfcoop.pending == nil then
        return false, "Choose a save with Load Game, or start a New Game."
    end
    local rm = ready_map(st)
    local waiting = {}
    for _, p in ipairs(st.peers or {}) do
        if not rm[p.seat] then
            waiting[#waiting + 1] = p.n
        end
    end
    if #waiting > 0 then
        local names = waiting[#waiting]
        if #waiting > 1 then
            names = table.concat(waiting, ", ", 1, #waiting - 1) .. " and " .. names
        end
        return false, "Waiting for " .. names .. " to be ready."
    end
    if (st.players or 0) < #(st.peers or {}) + 1 then
        return false, "The players' games are still connecting."
    end
    if (st.readygen or 0) < (tfcoop.ready_need or 0) then
        return false, ""   -- our new choice's reset hasn't reached the proxy's file yet
    end
    if st.phase ~= "ready" then
        return false, ""
    end
    return true, "Everyone is ready."
end

-- the host's Start: runs the choice Load Game / New Game stored (modscript.lua, tfcoop.host_start / start_game)
function coop.start_go()
    local st = tfcoop.read_state()
    if st == nil then return end
    local ok, why = can_start(st)
    if not ok then
        if why ~= "" then toast(why) end
        coop.refresh()
        return
    end
    local p = tfcoop.pending
    tfcoop.pending = nil
    tfcoop.notice = nil
    kex.execute("tfcoop_log page: Start (" .. tostring(p.kind) .. ")")
    if p.kind == "save" then
        tfcoop.starting = p.describe
        tfcoop.chosen_slot = p.slot
        kex.execute("tfcoop_start " .. p.spec)
    else
        -- the mission script names it when it begins; the picture is the relay save (slot 21)
        tfcoop.chosen_slot = 21
        kex.execute("tfcoop_where 3")   -- v13: in the briefing/shop (the partner's HUD says so)
        -- the clients start the same mission themselves for their own briefing and shop (v12)
        kex.execute("tfcoop_start fresh:" .. tostring(p.mission) .. ":" .. tostring(p.diff) .. ":" .. tostring(p.loot))
        tfcoop.orig_start(p.mission, p.diff, p.loot)
    end
    coop.refresh()
end

-- v43 review: a client can press Ready while connected, in the menus, with nothing on its way (its phase can stay
-- "loading" or "waiting" when the host backed out of a start it never played)
local function can_ready(st)
    return st.role == 2 and st.peer and st.ingame ~= true and (st.xfer or 0) == 0
        and (st.phase == "ready" or st.phase == "loading" or st.phase == "waiting")
end

-- a client's Ready / Not Ready
function coop.ready_toggle()
    local st = tfcoop.read_state()
    if st == nil or not can_ready(st) then return end
    local me = ready_map(st)[st.seat] == true
    kex.execute("tfcoop_ready " .. (me and "0" or "1"))
end

-- Page --------------------------------------------------------------------------------------------------

function coop.on_load(doc)
    coop.doc = doc
    coop.last_buttons = nil
    coop.shown = {}
    coop.view = nil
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
    elseif coop.mode == "host" or coop.mode == "join" and (st == nil or st.role == 0) then
        coop.mode = "choose"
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

-- the first thing to focus in a view
local function focus_view(doc, view)
    if view == "hub" then
        local items = doc:GetElementById("coop_items")
        local first = items ~= nil and items.first_child or nil
        if first ~= nil then first:Focus() end
    elseif view == "join" then
        focus(doc, "coop_code")
    elseif view == "lobby" then
        -- the host with a save chosen: Start (back from Load Game / New Game); otherwise Load Game, or a client's Ready
        local st = tfcoop.state
        focus(doc, (st ~= nil and st.role == 1 and tfcoop.pending ~= nil) and "coop_act3" or "coop_act1")
    elseif view == "settings" then
        local rows = doc:GetElementById("coop_setrows")
        local el = rows ~= nil and rows.first_child or nil
        while el ~= nil and el.tag_name ~= "coop_srow" do el = el.next_sibling end
        if el ~= nil then el:Focus() end
    end
end

function coop.on_show(doc)
    kex.execute("tfcoop_page 1")
    tfcoop.lobby_pick = nil   -- back from Load Game / New Game (a choice made there has used it already)
    -- back from Load Game / New Game: focus the view again. Not on the first show: on_load has just built it, and
    -- the focus set then doesn't take (the page isn't shown yet), so it is given here.
    coop.was_hidden = false
    coop.refresh()
    focus_view(doc, coop.view)
end

function coop.on_hide()
    coop.was_hidden = true
    kex.execute("tfcoop_page 0")
    if coop.scanning then
        coop.scanning = false
        kex.execute("tfcoop_scan 0")
    end
end

-- v43: PageUp/PageDown and the shoulder buttons switch tabs (as on the game's Options pages); Left/Right change the
-- focused setting; F5 searches again for public games
local JOIN_TABS = { "friends", "public", "lan", "recent" }
local SET_TABS = { "rules", "thief", "mission", "net" }
local function next_in(list, cur, d)
    local at = 1
    for i, v in ipairs(list) do if v == cur then at = i end end
    return list[((at - 1 + d) % #list) + 1]
end

function coop.on_keydown(ev)
    local key = ev.parameters["key_identifier"]
    local K = rmlui.key_identifier
    local d = 0
    if key == K["PRIOR"] or key == K["JOY_LEFTSHOULDER"] then
        d = -1
    elseif key == K["NEXT"] or key == K["JOY_RIGHTSHOULDER"] then
        d = 1
    end
    if d ~= 0 then
        if coop.view == "join" then
            coop.join_tab(next_in(JOIN_TABS, coop.jtab, d))
        elseif coop.view == "settings" then
            coop.set_tab(next_in(SET_TABS, coop.stab, d))
        end
        return
    end
    if coop.view == "lobby" and (key == K["S"] or key == K["JOY_FACE_UP"]) then
        coop.settings(tfcoop.state ~= nil and tfcoop.state.role == 2 and "thief" or "rules")
    elseif coop.view == "join" and key == K["F5"] then
        coop.refresh_open()
    elseif coop.view == "settings" and coop.focus_key ~= nil and (key == K["LEFT"] or key == K["RIGHT"]) then
        coop.cycle(coop.focus_key, key == K["LEFT"] and -1 or 1)
    end
end

function coop.join_tab(tab)
    coop.jtab = tab
    coop.sel = nil
    coop.refresh()
end

function coop.set_tab(tab)
    coop.stab = tab
    coop.focus_key = nil
    coop.refresh()
    focus_view(coop.doc, "settings")
end

function coop.sel_row(i)
    if coop.sel ~= i then
        coop.sel = i
        coop.refresh()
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
        return "In the mission"
    elseif pstate == 2 then
        return "In the game menu"
    elseif pstate == 3 then
        return "In the shop"
    elseif pstate == 4 then
        return "Loading"
    elseif pstate == 6 then
        return "Watching the ending"
    elseif st.phase == "loading" or st.phase == "waiting" then
        return "Loading"
    elseif ppage then
        return "In the lobby"
    end
    return "In the menus"
end

-- The latency shown changes only when it moves noticeably, at most every 5 s: every change rebuilds the
-- players list, and rebuilt text blinks for a frame. Phase 2b: kept per player (key = their name).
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
        return ''
    elseif ms < 100 then
        return '<span class="good">' .. ms .. ' ms</span>'
    elseif ms < 250 then
        return '<span class="fair">' .. ms .. ' ms</span>'
    end
    return '<span class="poor">' .. ms .. ' ms</span>'
end

-- v18: how the copies are linked
local function link_text(st)
    local t = ""
    if st.via == "steam" then
        if st.relayed == 1 then
            t = "Steam relay"
        elseif st.relayed == 0 then
            t = "Steam, direct"
        else
            t = "Steam"
        end
    elseif st.via == "test" then
        t = "Test link"
    elseif st.via == "direct" then
        t = "Direct connection"
    end
    if st.simlag ~= nil and (st.simlag > 0 or (st.simloss or 0) > 0) then
        t = t .. ", simulating " .. tostring(st.simlag) .. " ms lag and " .. tostring(st.simloss) .. "% loss"
    end
    return esc(t)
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
-- the version and the size when the versions match (or the other side has none) so the files can still be told
-- apart; the size alone for a mod without a version.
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

-- Both mod lists side by side, only the mods that differ (missing on one side, or another file); a different order alone
-- is one line, not a red row for every mod that moved. The rows are in coop_modrows (they scroll past six). After the
-- table: what the fix does (the host's mods: modsum), else how many mods are the same. Returns the html and the rows.
local function mod_table_html(st)
    local mine, theirs = parse_mods(st.mods), parse_mods(st.peermods)
    local vmine, vtheirs = parse_vers(st.modver), parse_vers(st.peermodver)
    local tmine, ttheirs, order = {}, {}, {}
    for _, m in ipairs(mine) do
        tmine[m[1]] = m[2]; table.insert(order, m[1])
    end
    for _, m in ipairs(theirs) do
        ttheirs[m[1]] = m[2]
        if tmine[m[1]] == nil then
            table.insert(order, m[1])
        end
    end
    -- the order of the mods both have
    local cm, ct = {}, {}
    for _, m in ipairs(mine) do if ttheirs[m[1]] == tmine[m[1]] then cm[#cm + 1] = m[1] end end
    for _, m in ipairs(theirs) do if ttheirs[m[1]] == tmine[m[1]] then ct[#ct + 1] = m[1] end end
    local reordered = false
    for i = 1, #cm do if cm[i] ~= ct[i] then reordered = true end end
    local other = (st.peername ~= nil and st.peername ~= "") and st.peername or "Host"
    local html = '<coop_modtable><coop_modrow class="head"><coop_mcell class="first">Mod</coop_mcell><coop_mcell>Yours</coop_mcell><coop_mcell>'
        .. esc(other) .. '</coop_mcell></coop_modrow>'
    local same, shown = 0, 0
    html = html .. '<coop_modrows>'
    for _, name in ipairs(order) do
        local a, b = tmine[name], ttheirs[name]
        if a ~= b then
            shown = shown + 1
            html = html .. '<coop_modrow class="diff"><coop_mcell class="first">' .. esc(name) .. '</coop_mcell><coop_mcell>'
                .. mod_cell(a, vmine[name], b, vtheirs[name]) .. '</coop_mcell><coop_mcell>'
                .. mod_cell(b, vtheirs[name], a, vmine[name]) .. '</coop_mcell></coop_modrow>'
        else
            same = same + 1
        end
    end
    html = html .. '</coop_modrows></coop_modtable>'
    local notes = {}
    if reordered then
        notes[#notes + 1] = 'The mods you both have are in a different order.'
    end
    if st.fmoffer == "mods" and st.modsum ~= nil and st.modsum ~= "" then
        notes[#notes + 1] = esc(st.modsum)
    elseif same > 0 then
        notes[#notes + 1] = tostring(same) .. (same == 1 and ' other mod is' or ' other mods are') .. ' the same.'
    end
    if #notes > 0 then
        html = html .. '<coop_help>' .. table.concat(notes, ' ') .. '</coop_help>'
    end
    return html, shown
end

-- the rules as rows (lobby): host's own settings, or the host's on a client (hostsettings "d|delay|at|gold|shop")
local function rules_rows(st)
    local d, delay, at, gold, shop
    if st.role == 2 then
        if st.hostsettings ~= nil and st.hostsettings ~= "" then
            d, delay, at, gold, shop = string.match(st.hostsettings, "^([^|]*)|([^|]*)|([^|]*)|?([^|]*)|?([^|]*)$")
        end
        if d == nil then
            return {}
        end
    else
        d, delay, at, gold, shop = st.onDeath, st.respawnDelay, st.respawnAt, st.gold, st.shop
    end
    local death = choice_label("onDeath", d)
    if d == "respawn" then
        death = "Respawn after " .. tostring(delay) .. " s, " .. string.lower(choice_label("respawnAt", at))
    end
    local rows = { { "On death", death } }
    if gold ~= nil and gold ~= "" then rows[#rows + 1] = { "Shop gold", choice_label("gold", gold) } end
    if shop ~= nil and shop ~= "" then rows[#rows + 1] = { "Shop stock", choice_label("shop", shop) } end
    if st.role ~= 2 then
        rows[#rows + 1] = { "Join in progress", choice_label("lateJoin", st.lateJoin or "ask") }
        rows[#rows + 1] = { "Who can join", choice_label("listing", st.listing or "unlisted") }
    end
    return rows
end

-- v32: notices: red (amber when it is only a heads-up, the page's own colour when it only says what happened), then
-- a short toast ("Co-op is still starting...")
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

-- Campaign check: the host's campaign for a list row ("" = the original one), amber when it isn't the one loaded here
local function camp_html(c, diff)
    local t = (c ~= nil and c ~= "") and esc(c) or "The Dark Project"
    if diff then
        return '<span class="fair">' .. t .. '</span>'
    end
    return t
end

-- Campaign check: what the page offers when the campaign is all that differs from the host's (the proxy's fmoffer:
-- tfc_fmget.c). Label for the mismatch dialog's button.
local function fm_offer_label(st)
    if st.fmoffer == "get" then
        return "Get Host's Version" .. ((st.fmsize ~= nil and st.fmsize ~= "") and (" (" .. st.fmsize .. ")") or "")
    elseif st.fmoffer == "wsget" then
        return "Subscribe on the Workshop"
    elseif st.fmoffer == "wsupd" then
        return "Update from the Workshop"
    elseif st.fmoffer == "load" then
        return "Load It and Join"
    elseif st.fmoffer == "reset" then
        return "Load the Original Campaign"
    elseif st.fmoffer == "plugins" then   -- 0.23.0: the host's plugins (tfc_plugget.c): download what's missing, then restart
        if st.plugget ~= nil and st.plugget ~= "" then
            return "Get Host's Plugins" .. ((st.fmsize ~= nil and st.fmsize ~= "") and (" (" .. st.fmsize .. ")") or "")
        end
        return "Restart with Host's Plugins"
    elseif st.fmoffer == "mods" then   -- the host's mods (tfc_modget.c): download what's missing, or only switch
        if st.fmsize ~= nil and st.fmsize ~= "" then
            return "Get Host's Mods (" .. st.fmsize .. ")"
        end
        return "Use Host's Mods"
    end
    return ""
end

-- A game from the public list (or an open game on this network) is anyone's: ask first (dialog_coop_fmget.rml)
function coop.fm_get_click()
    local st = tfcoop.read_state() or {}
    if st.fmoffer == "plugins" then   -- 0.23.0: every plugin that comes from the host is named and asked about first
        if st.fmauto and (st.plugask or "") ~= "" then   -- test only (coop_run fmauto): as if Download was pressed
            kex.execute("tfcoop_log page: test - the plugins asked about: " .. tostring(st.plugask))
            coop.fm_get()
        elseif (st.plugask or "") ~= "" then
            kex.open_dialog("dialog_coop_plugins.rml")
        else
            coop.fm_get()
        end
        return
    end
    if tfcoop.join_open and (st.fmoffer == "get" or (st.fmoffer == "mods" and (st.modget or "") ~= "")) then   -- (a Workshop item comes from Steam, not from the host)
        kex.open_dialog("dialog_coop_fmget.rml")
    else
        coop.fm_get()
    end
end

function coop.fill_fmget(doc)
    local st = tfcoop.read_state() or {}
    local el = doc:GetElementById("coop_fmget_text")
    if el ~= nil and st.fmoffer == "mods" then
        local names = {}
        for item in string.gmatch(st.modget or "", "[^,]+") do
            names[#names + 1] = esc((string.match(item, "^(.-):%d+$")) or item)
        end
        el.inner_rml = "Download " .. (#names == 1 and "the mod " or "the mods ") .. table.concat(names, ", ") .. " (" .. esc(st.fmsize or "") .. ") from this host? "
            .. "You found the game in the public list. Mods bring their own scripts, so only take them from someone you trust."
    elseif el ~= nil then
        el.inner_rml = "Download " .. esc(st.fmlabel or "the fan mission") .. " (" .. esc(st.fmsize or "") .. ") from this host? "
            .. "You found the game in the public list. A fan mission brings its own scripts, so only take one from someone you trust."
    end
end

function coop.fm_get()
    local st = tfcoop.read_state()
    if st == nil or (st.fmoffer ~= "get" and st.fmoffer ~= "wsget" and st.fmoffer ~= "wsupd" and st.fmoffer ~= "mods" and st.fmoffer ~= "plugins") then
        return
    end
    tfcoop.notice = nil
    kex.execute("tfcoop_log page: downloading " .. tostring(st.fmlabel) .. ((st.fmoffer == "get" or st.fmoffer == "mods" or st.fmoffer == "plugins") and " from the host" or " from the Steam Workshop"))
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

-- Cancel while a fan mission downloads or loads: the download connection closes (its .part goes), Join Game stays.
-- A Workshop item stays subscribed and Steam finishes it by itself.
function coop.fm_cancel()
    local st = tfcoop.read_state() or {}
    kex.execute("tfcoop_log page: download cancelled")
    tfcoop.fm_pending = nil
    kex.execute("tfcoop_leave")
    coop.mode = "join"
    if st.fmws then
        tfcoop.notice = "Download cancelled. You're still subscribed on the Steam Workshop, so Steam finishes the download."
    else
        tfcoop.notice = "Download cancelled."
    end
    coop.info_notice = tfcoop.notice   -- not an error: the page's own colour
    coop.refresh()
end

function coop.fm_act(st)
    st = st or tfcoop.read_state() or {}
    if st.fmoffer == "get" or st.fmoffer == "wsget" or st.fmoffer == "wsupd" or st.fmoffer == "mods" or st.fmoffer == "plugins" then
        coop.fm_get_click()
    elseif st.fmoffer == "load" or st.fmoffer == "reset" then
        coop.fm_load()
    end
end

-- 0.23.0: the plugins a host's game would send (dialog_coop_plugins.rml): each named, with its size and SHA-256, before
-- anything is downloaded. A plugin is a DLL: it runs with the player's full rights, so this is the player's own yes.
function coop.fill_plugins(doc)
    local st = tfcoop.read_state() or {}
    local el = doc:GetElementById("coop_plug_text")
    if el == nil then return end
    local rows, items = {}, 0
    for item in string.gmatch(st.plugask or "", "[^;]+") do
        items = items + 1
        local name, ver, bytes, sha = string.match(item, "^([^|]*)|([^|]*)|([^|]*)|([^|]*)$")
        if name ~= nil and name ~= "" and sha ~= "" then
            local kb = math.floor((tonumber(bytes) or 0) / 1024 + 0.5)
            rows[#rows + 1] = '<coop_hk>' .. esc(name) .. (ver ~= "" and (' ' .. esc(ver)) or '') .. '</coop_hk> (' .. tostring(kb) .. ' KB, SHA-256 ' .. esc(string.sub(sha, 1, 16)) .. '...)'
        end
    end
    -- (review) Download only when every file the fix would fetch is named here
    coop.plug_ok = #rows > 0 and #rows == items
    if not coop.plug_ok then
        el.inner_rml = "The list of the host's plugins couldn't be read, so nothing is downloaded. Install them yourself, or join again."
        return
    end
    el.inner_rml = esc(st.plugfrom or "The host") .. "'s game runs " .. (#rows == 1 and "a plugin" or "plugins") .. " you don't have: " .. table.concat(rows, ", ") .. ". "
        .. "A plugin is a program that runs with full access to your PC. Only download it if you trust " .. esc(st.plugfrom or "the host")
        .. " and where they got it. The game then restarts with it and joins again; your own plugin settings count again the start after."
end

-- 0.23.0: the restart for the host's plugins (dialog_coop_restart.rml). Restart: the game to join is kept, a helper starts
-- the game again once it has closed, and the game quits (kex "quit": the session is left first). Not now: the next start
-- runs the player's own plugins, and the join is given up.
function coop.plug_download()
    if coop.plug_ok then
        coop.fm_get()
    end
end
-- (review) the next start's choices are written only now, on Restart; the game quits only when they were kept
coop.plug_nonce = coop.plug_nonce or 0
function coop.plug_restart()
    local target = tfcoop.join_target or ""
    coop.plug_nonce = coop.plug_nonce + 1
    local nonce = tostring(coop.plug_nonce) .. "x" .. tostring(math.random(100000, 999999))
    tfc_plugapply = nil
    kex.execute("tfcoop_plugapply " .. nonce)
    pcall(dofile, "tfengine/tfcoop/plugapply.lua")
    local r = tfc_plugapply
    if type(r) ~= "table" or r.nonce ~= nonce or not r.ok then
        local why = (type(r) == "table" and r.nonce == nonce and r.why ~= nil and r.why ~= "") and r.why or "the co-op files didn't answer"
        kex.execute("tfcoop_log page: no restart - " .. why)
        tfcoop.notice = "Not restarted: " .. why .. "."
        coop.refresh()
        return
    end
    kex.execute("tfcoop_log page: restarting for the host's plugins, then joining " .. tostring(target))
    kex.execute("tfcoop_restart " .. target)
    kex.execute("quit")
end
function coop.plug_not_now()
    kex.execute("tfcoop_plugcancel")
    kex.execute("tfcoop_leave")
    coop.mode = "join"
    tfcoop.notice = "Not restarted. The downloaded plugins stay switched off (Extras > Taffer's Engine > Plugins)."
    coop.info_notice = tfcoop.notice
    coop.refresh()
end
function coop.fill_restart(doc)
    local st = tfcoop.read_state() or {}
    local el = doc:GetElementById("coop_restart_text")
    if el ~= nil then
        el.inner_rml = esc(st.msg or "The host's plugins are ready.") .. " The game closes and starts again by itself; this takes a moment."
    end
end

-- v43: the mismatch dialog (dialog_coop_mismatch.rml): why, the mods that differ, and the one fix when there is one
function coop.fill_mismatch(doc)
    local st = tfcoop.read_state() or {}
    local tall = false
    local el = doc:GetElementById("coop_mm_text")
    if el ~= nil then
        local html = esc(st.msg or "")
        if st.peermods ~= nil and st.peermods ~= "" and st.peermods ~= st.mods then
            local t, rows = mod_table_html(st)
            html = html .. t
            tall = rows >= 2   -- one row fits the game's own box; more get the taller one
        end
        if st.fmoffer == "plugins" and st.modsum ~= nil and st.modsum ~= "" then   -- 0.23.0: what the plugins' fix does
            html = html .. '<coop_help>' .. esc(st.modsum) .. '</coop_help>'
        end
        el.inner_rml = html
    end
    local fix = doc:GetElementById("coop_mm_fix")
    local label = fm_offer_label(st)
    if fix ~= nil then
        if label == "" then
            fix.parent_node:RemoveChild(fix)   -- gone, not hidden: the lone Back then fills the row as in dialog_coop.rml
        else
            fix.inner_rml = esc(label)
            fix:SetClass("hidden", false)
        end
    end
    -- one button: the one-wide-frame box (coop.rcss, as dialog_coop.rml). The class goes on <body>, a child of the
    -- document's root here, not on the document itself
    local body = doc:QuerySelector("body") or doc
    body:SetClass("coop_one", label == "")
    body:SetClass("coop_tall", tall)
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
            kex.execute("tfcoop_joinopen " .. (tfcoop.join_open and "1" or "0"))   -- (review) still the same game: public or not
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

-- The host's mods are here (downloaded, or in the cache): switch to them (modscript.lua tfcoop.mods_use), then join the
-- same game again; the menus reload on the next frame as after a campaign load. Leaving co-op puts the player's own
-- mods back (tfcoop.mods_restore: coop.leave, and the main menu outside a session).
function coop.mods_switch()
    local target = tfcoop.join_target
    kex.execute("tfcoop_log page: switching to the host's mods, then joining " .. tostring(target) .. " again")
    local ok, why = tfcoop.mods_use()
    if not ok then
        kex.execute("tfcoop_leave")
        coop.mode = "join"
        tfcoop.notice = why
        coop.refresh()
        return
    end
    if target ~= nil and target ~= "" then
        coop.mode = "join"
        kex.execute("tfcoop_joinopen " .. (tfcoop.join_open and "1" or "0"))   -- (review) still the same game: public or not
        kex.execute("tfcoop_join " .. target)
    end
    tfcoop.fm_refill = target   -- the rebuilt page shows it in the code field (coop.on_load)
    kex.execute("tfcoop_menureload")
end

-- Views ---------------------------------------------------------------------------------------------------

-- which view a mode shows: a client that is connected sees the lobby
local function client_connected(st)
    return st ~= nil and st.role == 2 and (st.phase == "ready" or st.phase == "loading" or st.phase == "waiting" or st.phase == "playing")
end

local function view_of(st)
    if coop.mode == "settings" then
        return "settings"
    elseif coop.mode == "host" then
        return "lobby"
    elseif coop.mode == "join" then
        return client_connected(st) and "lobby" or "join"
    end
    return "hub"
end

local VIEW_IDS = { hub = "v_hub", join = "v_join", lobby = "v_lobby", settings = "v_settings" }
local BACK_LABEL = { hub = "Back", join = "Back", lobby = "Leave Lobby", settings = "Back" }

local function apply_view(doc, view)
    if coop.view == view then
        return
    end
    local first = coop.view == nil
    coop.view = view
    for v, id in pairs(VIEW_IDS) do
        show(doc, id, v == view)
    end
    show(doc, "coop_bg", view ~= "hub")   -- the framed views: the Options/Mods background
    set_html(doc, "coop_backlabel", BACK_LABEL[view])
    show(doc, "coop_tabhint", view == "join" or view == "settings")
    show(doc, "coop_refhint", view == "join")
    show(doc, "coop_sethint", view == "lobby")
    if view == "hub" then
        coop.last_buttons = nil   -- built again (and focused) by the hub view
    end
    if not first and not coop.was_hidden then
        coop.pending_focus = view   -- after this refresh has built the view
    end
end

-- the hub: the button column and a small panel (Steam friends hosting)
local function hub_view(doc, st)
    set_status(doc, "Play the campaign or a fan mission with up to three friends.")
    local lists = ""
    if st ~= nil and st.friends ~= nil and #st.friends > 0 then
        lists = '<coop_heading>Friends hosting</coop_heading>'
        for i, f in ipairs(st.friends) do
            if i > 3 then break end
            local mission = split_info(f.i)
            local sub = mission ~= "" and mission or "In the lobby"
            if f.pl ~= nil and f.pl ~= "" then sub = sub .. " · " .. f.pl end
            lists = lists .. '<coop_hrow><coop_hname>' .. esc(f.n) .. '</coop_hname><coop_hsub>' .. esc(sub) .. '</coop_hsub>'
                .. '<coop_link onclick="coop.mode=\'join\'; coop.join_to(\'' .. q(f.a) .. '\')">Join</coop_link></coop_hrow>'
        end
    end
    set_html(doc, "coop_hublists", lists)
    set_buttons(doc, {
        { "Host Game", "coop.host()" },
        { "Join Game", "coop.join_form()" },
        { "Your Thief", "coop.settings('thief')" },
        { "Back", "coop.close_page()" },
    })
end

-- one Join Game row: { host, campaign html, mission, players, difficulty, ping html, status html, off, click, detail }
local function row_html(i, r)
    local cls = r.off and ' class="off"' or ''
    return '<coop_row' .. cls .. ' onfocus="coop.sel_row(' .. i .. ')" onclick="' .. r.click .. '">'
        .. '<coop_c class="c1">' .. esc(r.host) .. '</coop_c>'
        .. '<coop_c class="c2">' .. r.camp .. '<coop_sub>' .. esc(r.mission) .. '</coop_sub></coop_c>'
        .. '<coop_c class="c3">' .. esc(r.players) .. '</coop_c>'
        .. '<coop_c class="c4">' .. esc(r.diff) .. '</coop_c>'
        .. '<coop_c class="c5">' .. r.ping .. '</coop_c>'
        .. '<coop_c class="c6">' .. r.status .. '</coop_c></coop_row>'
end

local function ping_cell(key, ms)
    ms = ms or -1
    local shown = coop.open_ping[key]
    -- the estimate moves a little with every search; a redraw blinks, so it changes only by 30 ms or more
    if ms >= 0 and (shown == nil or math.abs(ms - shown) >= 30) then
        coop.open_ping[key] = ms
        shown = ms
    end
    if ms < 0 or shown == nil then
        return ""
    end
    local cls = shown < 100 and "good" or (shown < 250 and "fair" or "poor")
    return '<span class="' .. cls .. '">' .. tostring(shown) .. '</span>'
end

-- the rows of a Join Game tab, and what the empty list says
local function join_rows(st, tab)
    local rows = {}
    if tab == "friends" then
        for _, f in ipairs(st.friends or {}) do
            local mission, diff = split_info(f.i)
            rows[#rows + 1] = { host = f.n, camp = "", mission = mission ~= "" and mission or "In the lobby", players = f.pl or "", diff = diff,
                ping = "", status = '<span class="good">Friend</span>', click = "coop.join_to('" .. q(f.a) .. "')",
                detail = "Steam friend" }
        end
        return rows, "No Steam friends are hosting right now."
    elseif tab == "public" then
        local friends = {}
        for _, f in ipairs(st.friends or {}) do friends[f.a] = true end
        for _, g in ipairs(st.open or {}) do
            if not friends[g.a] then
                local mission, diff = split_info(g.i)
                local status, click, off = '<span class="good">Open</span>', "coop.join_to('" .. q(g.a) .. "', true)", false
                if g.why ~= "" then
                    status = g.own and "Your game" or '<span class="poor">Can\'t join</span>'
                    click, off = "coop.open_why('" .. q(g.a) .. "')", true
                elseif g.cd then
                    status = '<span class="fair">Other campaign</span>'
                end
                rows[#rows + 1] = { host = g.n, camp = camp_html(g.c, g.cd), mission = mission ~= "" and mission or "In the lobby", players = g.pl or "",
                    diff = diff, ping = ping_cell(g.a, g.ping), status = status, click = click, off = off,
                    detail = g.why ~= "" and g.why or "Same game version and mods as yours." }
            end
        end
        local state = st.opensearch or 0
        local empty
        coop.scan_since = coop.scan_since or coop.ticks
        if state < 0 then
            empty = "This Steam can't search for lobbies."
        elseif state == 1 or (state == 0 and coop.ticks - coop.scan_since < 40) then
            empty = "Looking..."
        elseif state == 3 then
            empty = "<coop_warn>Steam didn't answer the search.</coop_warn> Trying again every 10 seconds."
        else
            empty = "No public games right now. A game shows here when its host sets Who can join to Public."
        end
        return rows, empty
    elseif tab == "lan" then
        for _, h in ipairs(st.lan or {}) do
            local a = h.a .. ":" .. tostring(h.p)
            local mission, diff = split_info(h.i)
            local status, off = '<span class="good">Open</span>', false
            if h.busy then
                status, off = "Full", true
            elseif not h.open then
                status = "Needs code"
            elseif h.cd then
                status = '<span class="fair">Other campaign</span>'
            end
            -- v40: a public game joins at once; any other needs the host's code as well
            local click = h.open and ("coop.join_to('" .. q(a) .. "', true)") or ("coop.fill_addr('" .. q(a) .. "')")
            rows[#rows + 1] = { host = h.n, camp = camp_html(h.c, h.cd), mission = mission ~= "" and mission or "In the lobby", players = h.pl or "",
                diff = diff, ping = "", status = status, click = click, off = off, detail = h.a }
        end
        return rows, "Looking for games on this network..."
    end
    for _, r in ipairs(st.recent or {}) do
        local name = r.n ~= "" and r.n or r.a
        rows[#rows + 1] = { host = name, camp = "", mission = r.a, players = "", diff = "", ping = "", status = "Needs code",
            click = "coop.fill_addr('" .. q(r.a) .. "')", detail = r.a }
    end
    return rows, "No recent hosts."
end

local function join_view(doc, st, busy)
    -- the tab: Friends when a friend hosts, else Public (until the player picks one)
    if coop.jtab == nil then
        coop.jtab = (st.friends ~= nil and #st.friends > 0) and "friends" or "public"
    end
    for _, t in ipairs(JOIN_TABS) do
        set_class(doc, "jt_" .. t, "on", t == coop.jtab)
    end
    local rows, empty = join_rows(st, coop.jtab)
    local html = ""
    for i, r in ipairs(rows) do
        html = html .. row_html(i, r)
    end
    if html == "" then
        html = '<coop_empty>' .. empty .. '</coop_empty>'
    end
    set_html(doc, "coop_rows", html)
    local r = coop.sel ~= nil and rows[coop.sel] or nil
    local detail = ""
    if r ~= nil then
        detail = '<coop_dname>' .. esc(r.host) .. '</coop_dname><br/>' .. esc(r.detail or "")
    end
    set_html(doc, "coop_detail", detail)

    -- the message line: a notice, else what the join is doing (red when it failed)
    local note = notice_html()
    if note ~= "" then
        set_msg(doc, "coop_jmsg", note)
    elseif st.role == 2 and st.phase == "mismatch" then   -- v43 review: the box (and its fix) again after Back
        set_msg(doc, "coop_jmsg", esc(st.msg) .. ' <coop_link onclick="kex.open_dialog(\'dialog_coop_mismatch.rml\')">Details</coop_link>', "err")
    elseif st.role == 2 and st.msg ~= nil and st.msg ~= "" then
        set_msg(doc, "coop_jmsg", esc(st.msg), status_tone(st))
    else
        set_msg(doc, "coop_jmsg", "")
    end

    -- campaign check: a fan mission on its way, with a bar
    local fm = st.role == 2 and (st.phase == "downloading" or st.phase == "fmready")
    show(doc, "coop_jnow", fm)
    if fm then
        local label = st.fmlabel or ""
        set_html(doc, "coop_jnow_title", esc(label ~= "" and (string.upper(string.sub(label, 1, 1)) .. string.sub(label, 2)) or "The fan mission"))
        local size = (st.fmsize ~= nil and st.fmsize ~= "") and (" (" .. st.fmsize .. ")") or ""
        local ready = st.modflow and "Switching to them..." or "Downloaded. Loading it..."
        set_html(doc, "coop_jnow_sub", esc(st.phase == "fmready" and ready or ((st.fmws and "From the Steam Workshop" or "Downloading") .. size)))
        if st.xfer ~= 0 and (st.xtotal or 0) > 0 then
            set_attr(doc, "coop_jfill", "style", "width: " .. tostring(math.floor(st.xdone * 100 / st.xtotal)) .. "%;")
        end
    end
    show(doc, "coop_join", not busy)
    show(doc, "coop_direct", coop.direct_open)
end

-- one lobby row
local function player_html(seat, name, tag, state, cls)
    local mark = seat ~= nil and ('<coop_pmark class="s' .. seat .. '" />') or '<coop_pmark class="none" />'
    local t = tag ~= nil and ('<coop_ptag>' .. tag .. '</coop_ptag>') or ''
    return '<coop_player' .. (cls ~= nil and (' class="' .. cls .. '"') or '') .. '>' .. mark .. '<coop_pname>' .. esc(name) .. '</coop_pname>' .. t
        .. '<coop_pstate>' .. state .. '</coop_pstate></coop_player>'
end

local function join_state(r)
    if r then return '<span class="good">Ready</span>' end
    return "Not ready"
end

local function lobby_players(st)
    local rm = ready_map(st)
    local me = (st.myname ~= nil and st.myname ~= "") and st.myname or "You"
    local html, n = "", 0
    if st.role == 1 or coop.mode == "host" then
        html = html .. player_html(1, me, "Host", tfcoop.pending ~= nil and '<span class="good">Ready</span>' or "Choosing", "me")
        n = 1
        for _, p in ipairs(st.peers or {}) do
            local state
            -- 0 = in the menus, 5 = back in the menus by End Game, 3 with the page open = in the lobby: their ready flag.
            -- Anything else says where they are.
            local lobby = p.st == nil or p.st == 0 or p.st == 5 or (p.st == 3 and p.pg)
            if not lobby then
                state = state_text(st, p.st, p.pg)
            else
                state = join_state(rm[p.seat])
            end
            local ping = ping_html(p.n, p.ping)
            if ping ~= "" then state = state .. " · " .. ping end
            html = html .. player_html(p.seat, p.n, nil, state, nil)
            n = n + 1
        end
        local maxp = st.maxPlayers or 4
        for _ = n + 1, maxp do
            local invite = (st.code ~= nil and st.code ~= "") and '<coop_link onclick="coop.invite()">Invite</coop_link>' or ''
            html = html .. '<coop_player class="open"><coop_pmark class="none" /><coop_pname>Open slot</coop_pname>' .. invite .. '</coop_player>'
        end
        return html, tostring(n) .. " / " .. tostring(maxp)
    end
    -- a client: the host's roster (host first), with our own row marked
    local host = (st.peers or {})[1]
    for _, r in ipairs(st.roster or {}) do
        n = n + 1
        if r.seat == 1 then
            -- where the host is, unless in the lobby (the row says Host already), then the round trip
            local state = host ~= nil and state_text(st, host.st, host.pg) or ""
            if state == "In the lobby" or state == "In the menus" then state = "" end
            local ping = host ~= nil and ping_html(r.n, host.ping) or ""
            if ping ~= "" then state = state ~= "" and (state .. " · " .. ping) or ping end
            html = html .. player_html(1, r.n, "Host", state, nil)
        elseif r.seat == st.seat then
            html = html .. player_html(r.seat, r.n, nil, join_state(rm[r.seat]), "me")
        else
            html = html .. player_html(r.seat, r.n, nil, join_state(rm[r.seat]), nil)
        end
    end
    if n == 0 then   -- the roster comes a moment after the handshake
        html = player_html(1, st.peername or "Host", "Host", "", nil) .. player_html(st.seat ~= 0 and st.seat or nil, me, nil, join_state(rm[st.seat]), "me")
        n = 2
    end
    return html, tostring(n)
end

-- the host's code or address under the players list (client: who and how we are linked)
local function lobby_order(st, no_steam)
    if st.role == 2 or coop.mode ~= "host" then
        return '<coop_code>Connected</coop_code><coop_code><coop_addr_text>' .. link_text(st) .. '</coop_addr_text></coop_code>'
    end
    if not no_steam then
        local have_code = st.code ~= nil and st.code ~= ""
        return '<coop_code>Lobby code<coop_addr_text>' .. (have_code and esc(st.code) or "...") .. '</coop_addr_text>' .. copied_html() .. '</coop_code>'
            .. '<coop_obtns><coop_link onclick="coop.copy_code()">Copy Code</coop_link><coop_link onclick="coop.invite()">Invite Friend</coop_link></coop_obtns>'
    end
    -- v18: without Steam an address is the only way in (v40: with the key beside it, unless the game is public)
    local addrs = (st.addrs ~= nil and st.addrs ~= "") and st.addrs or "(unknown)"
    local key = (st.key ~= nil and st.key ~= "" and st.listing ~= "listed") and (" code " .. st.key) or ""
    return '<coop_code>Address<coop_addr_text>' .. esc(addrs) .. ':' .. tostring(st.port) .. esc(key) .. '</coop_addr_text>' .. copied_html() .. '</coop_code>'
        .. '<coop_obtns><coop_link onclick="coop.copy()">Copy</coop_link></coop_obtns>'
end

-- what the host's game publishes when there's no Steam (shown in the lobby's message line)
local function no_steam_text(st)
    local port = tostring(st.port)
    local fwd
    if st.upnpstate == 2 and st.extip ~= nil and st.extip ~= "" then
        fwd = "From outside your network: " .. esc(st.extip) .. " (port " .. port .. " is forwarded)."
    elseif st.upnpstate == 3 then   -- v21: say why, and what still works
        local why = st.upnpfail == 2 and "Your router refused to forward port " .. port .. "."
            or "Your router didn't answer the request for port " .. port .. " (UPnP may be off)."
        fwd = "<coop_warn>" .. why .. "</coop_warn> Over the internet, forward port " .. port .. " (TCP and UDP) to this PC."
    elseif st.upnpstate == 1 then
        fwd = "Asking your router to forward port " .. port .. "..."
    else
        fwd = "Over the internet, port " .. port .. " must be forwarded in your router (see the README)."
    end
    local why = st.steam and "Steam didn't make the lobby, so players join by address. " or "Steam isn't running, so players join by address. "
    return why .. fwd
end

-- the mission card: the save's picture, its name, the difficulty, what is happening to it
local function lobby_mission(doc, st)
    local slot = nil
    if st.role == 1 then
        slot = tfcoop.chosen_slot
    elseif st.cmd == "load" and (st.cmdseq or 0) > 0 and (st.phase == "loading" or st.phase == "playing") then
        slot = st.slot   -- (a later choice of the host's has no picture here: the old one would be wrong)
    end
    local mission, diff = split_info(st.info)
    local title = mission
    if title == "" then
        title = st.role == 1 and "No save chosen" or "The host is choosing"
    end
    local sub = ""
    local up = st.xfer == 0 and (st.uptotal or 0) > 0   -- host: someone downloads our fan mission or mods
    if up then
        local who = (st.upname ~= nil and st.upname ~= "") and st.upname or "A player"
        if (st.upcount or 1) > 1 then
            who = who .. " and " .. tostring(st.upcount - 1) .. ((st.upcount - 1) == 1 and " other" or " others")
        end
        sub = string.format("%s downloading your %s (%.0f of %.0f MB)", who .. ((st.upcount or 1) > 1 and " are" or " is"),
            st.upmods and "mods" or "fan mission", (st.updone or 0) / 1048576, st.uptotal / 1048576)
    elseif st.xfer == 1 then
        sub = string.format("Sending the save (%.1f MB)", st.xtotal / 1048576)
    elseif st.xfer == 2 then
        sub = string.format("Getting the save (%.1f MB)", st.xtotal / 1048576)
    elseif st.phase == "loading" then
        sub = "Loading..."
    elseif st.phase == "playing" then
        sub = "Being played now"
    elseif st.role == 1 and tfcoop.pending ~= nil then
        sub = tfcoop.pending.kind == "save" and "Loads when you press Start" or "Starts when you press Start"
    end
    show(doc, "coop_thumbbox", slot ~= nil)
    show(doc, "coop_noimg", slot == nil)
    if slot ~= nil then
        set_attr(doc, "coop_thumb", "slot", tostring(slot))
    end
    set_html(doc, "coop_now_title", esc(title))
    set_html(doc, "coop_now_camp", esc(diff))
    set_html(doc, "coop_now_sub", esc(sub))
    show(doc, "coop_bar", st.xfer ~= 0 or up)
    if st.xfer ~= 0 and (st.xtotal or 0) > 0 then
        set_attr(doc, "coop_fill", "style", "width: " .. tostring(math.floor(st.xdone * 100 / st.xtotal)) .. "%;")
    elseif up then
        set_attr(doc, "coop_fill", "style", "width: " .. tostring(math.floor((st.updone or 0) * 100 / st.uptotal)) .. "%;")
    end
end

-- an action slot of the Mods frame: text, onclick, class ("off", "on", "")
local function set_act(doc, n, text, click, cls)
    local id = "coop_act" .. n
    set_html(doc, id, esc(text))
    set_attr(doc, id, "onclick", click)
    show(doc, id, text ~= "")
    set_class(doc, id, "off", cls == "off")
    set_class(doc, id, "on", cls == "on")
end

local function lobby_view(doc, st, netwait_long, no_steam)
    local players, count = lobby_players(st)
    set_html(doc, "coop_players", players)
    set_html(doc, "coop_pcount", count)
    set_html(doc, "coop_order", lobby_order(st, no_steam))
    show(doc, "coop_copied", coop.ticks < coop.copied_until)
    lobby_mission(doc, st)

    -- rules, with Change for the host
    local rules = '<coop_rhead><span>Rules</span>' .. (st.role ~= 2 and '<coop_link onclick="coop.settings(\'rules\')">Change</coop_link>' or '') .. '</coop_rhead>'
    for _, r in ipairs(rules_rows(st)) do
        rules = rules .. '<coop_rrow><coop_rkey>' .. esc(r[1]) .. '</coop_rkey><coop_rval>' .. esc(r[2]) .. '</coop_rval></coop_rrow>'
    end
    if st.peer and st.phase ~= "mismatch" then
        rules = rules .. '<coop_rrow><coop_rkey>Mods</coop_rkey><coop_rval><span class="good">Same for everyone</span></coop_rval></coop_rrow>'
    end
    set_html(doc, "coop_rules", rules)

    -- the message line: a notice; a problem the proxy reports; the ready check; the proxy's own words
    local note = notice_html()
    local tone = status_tone(st)
    local msg, mtone = "", ""
    if note ~= "" then
        msg = note
    elseif netwait_long then
        msg, mtone = "The game's connection isn't getting through. Over the internet, join with the code, not an address. On one network, check that Windows Firewall lets Thief through on all PCs.", "warn"
    elseif tone ~= "" then
        msg, mtone = esc(st.msg), tone
    elseif st.role == 1 and not st.peer and no_steam then
        msg = no_steam_text(st)
    elseif st.role == 1 then
        local _, why = can_start(st)
        msg = why ~= "" and esc(why) or esc(st.msg)
    elseif can_ready(st) then
        msg = ready_map(st)[st.seat] and "Waiting for the host to start." or "Press Ready when you're set."
    else
        msg = esc(st.msg)
    end
    set_msg(doc, "coop_lmsg", msg, mtone)

    -- the three action slots
    if st.role == 2 then
        -- always there (greyed outside the lobby's "ready" phase), so it can take the focus when the lobby opens
        local me = ready_map(st)[st.seat] == true
        set_act(doc, 1, me and "Not Ready" or "Ready", "coop.ready_toggle()", not can_ready(st) and "off" or (me and "on" or ""))
        set_act(doc, 2, "Settings", "coop.settings('thief')", "")
        set_act(doc, 3, "", "", "")
    else
        local ok = can_start(st)
        set_act(doc, 1, "Load Game", "coop.load_game()", st.peer and "" or "off")
        set_act(doc, 2, "New Game", "coop.new_game()", st.peer and "" or "off")
        set_act(doc, 3, "Start", "coop.start_go()", ok and "" or "off")
    end
end

-- Settings: one tab's rows (the host's rows greyed on a client)
local TAB_KEYS = {
    rules = { "onDeath", "respawnDelay", "respawnAt", "gold", "shop", "lateJoin", "maxPlayers", "listing" },
    thief = { "skin", "colour" },
    mission = { "watchView", "partnerMarker", "partnerDistance" },
    net = { "shareMods", "upnp", "acceptPlugins" },
}
local TAB_HEAD = {
    rules = "For everyone · the host decides",
    thief = "How the other players see you",
    mission = "During a mission",
    net = "Connection",
}

local function settings_view(doc, st)
    for _, t in ipairs(SET_TABS) do
        set_class(doc, "st_" .. t, "on", t == coop.stab)
    end
    local client = st.role == 2
    local hs = {}
    if client and st.hostsettings ~= nil and st.hostsettings ~= "" then
        hs.onDeath, hs.respawnDelay, hs.respawnAt, hs.gold, hs.shop = string.match(st.hostsettings, "^([^|]*)|([^|]*)|([^|]*)|?([^|]*)|?([^|]*)$")
    end
    local rows = '<coop_sethead>' .. esc(TAB_HEAD[coop.stab]) .. '</coop_sethead>'
    local skin, colour = "garrett", "original"
    for _, c in ipairs(CHOICES.skin) do if c[1] == st.skin then skin = c[1] end end
    for _, c in ipairs(CHOICES.skin_colours[skin] or {}) do if c == st.colour then colour = c end end
    for _, key in ipairs(TAB_KEYS[coop.stab]) do
        local value = st[key]
        if key == "skin" then value = skin elseif key == "colour" then value = colour end
        if key == "lateJoin" then value = value or "ask" elseif key == "maxPlayers" then value = value or 4
        elseif key == "upnp" then value = value or "off" elseif key == "listing" then value = value or "unlisted"
        elseif key == "shareMods" then value = value or "on" elseif key == "acceptPlugins" then value = value or "off" end
        local fixed = client and coop.stab == "rules"
        if fixed then value = hs[key] end
        -- the respawn rows only with Respawn chosen (as before); a host's line a client doesn't have is left out
        local respawn_only = (key == "respawnDelay" or key == "respawnAt")
        local hidden = respawn_only and ((fixed and hs.onDeath or st.onDeath) ~= "respawn")
        if not hidden and not (fixed and (value == nil or value == "")) then
            -- (RmlUi drops bare text in a flex box: every piece of text has its own element)
            local inner = '<coop_slabel>' .. esc(SETTING_NAME[key]) .. '</coop_slabel><coop_sval><coop_arr>‹</coop_arr><coop_svtext>'
                .. esc(choice_label(key, value)) .. '</coop_svtext><coop_arr>›</coop_arr></coop_sval>'
            if fixed then
                rows = rows .. '<coop_srow class="off" onfocus="coop.set_focus(\'' .. key .. '\')">' .. inner .. '</coop_srow>'
            else
                rows = rows .. '<coop_srow id="coop_row_' .. key .. '" onfocus="coop.set_focus(\'' .. key .. '\')" onclick="coop.cycle(\'' .. key .. '\', 1)">'
                    .. inner .. '</coop_srow>'
            end
        end
    end
    if client and coop.stab == "rules" and st.hostsettings == nil then
        rows = rows .. '<coop_help>The host\'s choices show here once you are connected.</coop_help>'
    end
    if coop.stab == "thief" then
        -- v17: a picture of the chosen look (make_skins.py previews: with a sword, and drawing a bow)
        local look = skin
        if colour ~= "original" then look = skin .. "_" .. colour end
        rows = rows .. '<coop_skinprev><img src="/mods/tfcoop/menu/skins/' .. look .. '.png" /><coop_frame /></coop_skinprev>'
    end
    if set_html(doc, "coop_setrows", rows) and coop.cycled ~= nil then   -- the redraw lost the focus: back to that row
        focus(doc, "coop_row_" .. coop.cycled)
    end
    local help
    if coop.focus_key ~= nil and SETTING_HELP[coop.focus_key] ~= nil then
        help = SETTING_HELP[coop.focus_key]
    else
        help = "Select a setting to change it. Changes apply from the next mission."
    end
    if client and coop.stab == "rules" then
        help = help .. " Only the host can change these."
    end
    set_html(doc, "coop_sethelp", help)
end

-- Main refresh ------------------------------------------------------------------------------------------

function coop.refresh()
    local doc = coop.doc
    if doc == nil then
        return
    end
    local st = tfcoop.read_state()
    -- 0.23.0 (run pl1d): a join waiting from the main menu (a Steam invite, or the rejoin after a restart for the host's
    -- plugins) that came while the page's state wasn't written yet: taken as soon as it is
    if tfcoop.invite_pending ~= nil and st ~= nil then
        local target = tfcoop.invite_pending
        tfcoop.invite_pending = nil
        coop.take_invite(st, target)
        st = tfcoop.read_state()
    end

    if st == nil then
        -- no answer from the proxy: dxgi.dll or tfcoop.dll missing, or not switched on
        apply_view(doc, "hub")
        local px = coop.ticks > 8 and tfcoop.read_proxy() or nil
        local note = notice_html()
        set_html(doc, "coop_note", note)
        show(doc, "coop_note", note ~= "")
        if px ~= nil and px.ok == false then
            -- v19: the proxy says why (a newer game update, a hook that didn't go in)
            set_status(doc, "Co-op is off.", "err")
            set_html(doc, "coop_hublists", '<coop_help>' .. esc(px.why) .. '</coop_help>')
        elseif coop.ticks > 8 then
            set_status(doc, "Co-op isn't running.", "err")
            set_html(doc, "coop_hublists", "<coop_help>Co-op files are missing. Unpack the whole Taffer's Co-op download into the game folder (dxgi.dll next to Thief1Remastered.exe, tfcoop.dll in tfengine\\plugins), enable Taffer's Co-op in Extras &gt; Mods, then restart the game.</coop_help>")
        else
            hub_view(doc, nil)
            return
        end
        set_buttons(doc, { { "Back", "coop.close_page()" } })
        return
    end

    run_command(st)

    -- v19: our handshake passed but the game's own session (UDP) hasn't joined up: after about 15 s, say what
    -- to try instead of "joining..." for ever
    -- v42: a client counts from the host's go (before it, a host in a mission may still be deciding)
    if st.peer and (st.role ~= 2 or st.netgo == true) and (st.players or 0) < 2 then
        coop.netwait_since = coop.netwait_since or coop.ticks
    else
        coop.netwait_since = nil
    end
    local netwait_long = coop.netwait_since ~= nil and coop.ticks - coop.netwait_since > 60

    -- v18: a Steam invite accepted (or "Join Game") while the page is open
    if st.inviteseq ~= nil and st.inviteseq > (tfcoop.invite_seen or 0) and st.invite ~= nil and st.invite ~= "" then
        tfcoop.invite_seen = st.inviteseq
        coop.take_invite(st, st.invite)
        return
    end

    -- the search (friends hosting, public games, this network) runs on the hub and Join Game
    local view = view_of(st)
    local want_scan = (view == "hub" or view == "join") and (st.role ~= 2 or st.phase == "failed" or st.phase == "mismatch" or st.phase == "left")
    if want_scan ~= coop.scanning then
        coop.scanning = want_scan
        coop.scan_since = nil   -- v29: the public list says "Looking..." again
        kex.execute("tfcoop_scan " .. (want_scan and "1" or "0"))
    end

    if coop.mode == "join" or (coop.mode == "settings" and coop.back_mode == "join") then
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
        -- the host's mods: downloaded (or all in the cache): switch to them and join again (once per download)
        if (st.moddone or 0) > (tfcoop.mod_done_seen or 0) then
            tfcoop.mod_done_seen = st.moddone
            if st.phase == "fmready" and st.modflow then   -- (not one left over from an earlier join)
                coop.mods_switch()
                return
            end
        end
        -- 0.23.0: the host's plugins are set up for the next start: ask for the restart (once per offer)
        if (st.plugready or 0) > (tfcoop.plug_ready_seen or 0) and st.phase == "restart" then
            tfcoop.plug_ready_seen = st.plugready   -- (review) only once the question is really asked
            if st.fmauto then   -- test only (coop_run fmauto): as if Restart Game was pressed
                kex.execute("tfcoop_log page: test - restart taken by itself")
                coop.plug_restart()
                return
            else
                kex.open_dialog("dialog_coop_restart.rml")
                return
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
            tfcoop.join_open = true   -- test only (coop_run fmopen): as if joined from the public list
        end
        if st.fmauto and st.role == 2 and st.phase == "mismatch" and st.fmoffer ~= "" and not tfcoop.fm_auto_done then
            tfcoop.fm_auto_done = true   -- test only (coop_run fmauto): once, as if the button was clicked
            kex.execute("tfcoop_log page: test - the offer \"" .. st.fmoffer .. "\" taken by itself")
            coop.fm_act(st)
        end
        -- v43: a refused join opens the mismatch dialog once (why, the mods that differ, the fix)
        if st.role == 2 and st.phase == "mismatch" then
            if not coop.mm_shown and not st.fmauto then
                coop.mm_shown = true
                kex.open_dialog("dialog_coop_mismatch.rml")
            end
        else
            coop.mm_shown = false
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
    end

    view = view_of(st)
    apply_view(doc, view)

    if view == "settings" then
        settings_view(doc, st)
    elseif view == "hub" then
        local note = notice_html()
        set_html(doc, "coop_note", note)
        show(doc, "coop_note", note ~= "")
        hub_view(doc, st)
    elseif view == "join" then
        local busy = st.role == 2 and (st.phase == "connecting" or st.phase == "handshake" or st.phase == "downloading" or st.phase == "fmready")
        join_view(doc, st, busy)
    else
        -- the proxy says steam = false until Steam has started, so "no Steam" only after 2 s of that, or when
        -- Steam couldn't make the game (lobby 3)
        coop.host_since = coop.host_since or coop.ticks
        local no_steam = st.role == 1 and (st.lobby == 3 or (not st.steam and coop.ticks - coop.host_since > 8))
        lobby_view(doc, st, netwait_long, no_steam)
    end

    if coop.pending_focus ~= nil then
        local v = coop.pending_focus
        coop.pending_focus = nil
        focus_view(doc, v)
    end
end
