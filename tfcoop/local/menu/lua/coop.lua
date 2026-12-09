-- Taffer's Co-op: the Co-op page (menu/coop.rml).
--
-- The page talks to the co-op proxy (dxgi.dll) with console commands (kex.execute "tfcoop_...") and reads
-- the proxy's answers from local/tfcoop/state_<key>.lua about four times a second. Lua has no timers, so
-- the poll is an animation that restarts itself (the same trick as base.kpf's dialog_saving.rml).
-- The game's own net_host / net_client / net_leave run the actual game session.

coop = {}

-- page mode: "choose", "host", "join"
coop.mode = "choose"
coop.doc = nil
coop.ticks = 0
coop.last_buttons = nil
coop.joined_net = false

local function esc(s)
    s = tostring(s or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    return s
end

-- Only touch an element when its text changes: rebuilding text every tick makes RmlUi warn
-- ("No font face defined") and is wasted work.
coop.shown = {}
local function set_html(doc, id, html)
    if coop.shown[id] == html then
        return
    end
    local el = doc:GetElementById(id)
    if el ~= nil then
        el.inner_rml = html
        coop.shown[id] = html
    end
end

local function show(doc, id, visible)
    local el = doc:GetElementById(id)
    if el ~= nil then
        el:SetClass("hidden", not visible)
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
    if first ~= nil then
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

function coop.connect()
    local input = coop.doc:GetElementById("coop_addr")
    local addr = ""
    if input ~= nil then
        addr = input:GetAttribute("value") or ""
    end
    local host = split_addr(addr)
    if host == nil then
        tfcoop.notice = "Type the host's address first (for example 192.168.1.20)."
        coop.refresh()
        return
    end
    tfcoop.notice = nil
    coop.joined_net = false
    coop.join_addr = addr
    kex.execute("tfcoop_join " .. addr)
    coop.refresh()
end

function coop.load_game()
    kex.push_menu("load_game.rml")
end

function coop.new_game()
    kex.push_menu("mission_new.rml")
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

-- Esc / Back: inside Host or Join, leave the session and go back to the choice; otherwise close the page.
function coop.back()
    if coop.mode ~= "choose" then
        coop.leave()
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

    -- coming back after a mission: keep showing the session we're in
    local st = tfcoop.read_state()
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

function coop.tick(ele)
    coop.ticks = coop.ticks + 1
    if ele:IsClassSet("a") then
        ele:SetClass("a", false)
        ele:SetClass("b", true)
    else
        ele:SetClass("b", false)
        ele:SetClass("a", true)
    end
    coop.refresh()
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
        ok, err = pcall(tfcoop.orig_start, st.mission, st.diff, st.loot)
    end
    if not ok then
        kex.execute("tfcoop_log page: " .. tostring(st.cmd) .. " failed: " .. tostring(err))
        tfcoop.notice = "Loading failed: " .. tostring(err)
    end
end

function coop.refresh()
    local doc = coop.doc
    if doc == nil then
        return
    end
    local st = tfcoop.read_state()

    if st == nil then
        -- no answer from the proxy: dxgi.dll missing, or not switched on
        if coop.ticks > 8 then
            set_html(doc, "coop_status", "Co-op isn't running.")
            set_html(doc, "coop_info", "The co-op files are incomplete: dxgi.dll must be in the game folder next to Thief1Remastered.exe, and Taffer's Co-op must be enabled in Extras &gt; Mods. Then restart the game.")
        else
            set_html(doc, "coop_status", "Starting...")
            set_html(doc, "coop_info", "")
        end
        show(doc, "coop_join", false)
        set_buttons(doc, { { "Back", "coop.close_page()" } })
        return
    end

    run_command(st)

    local notice = ""
    if tfcoop.notice ~= nil then
        notice = '<br/><coop_notice>' .. esc(tfcoop.notice) .. '</coop_notice>'
    end

    if coop.mode == "choose" then
        set_html(doc, "coop_status", "Play a mission together with a second player.")
        set_html(doc, "coop_info", "One player hosts and picks the save or mission. The other joins with the host's address. Both need the same game version and the same mods." .. notice)
        show(doc, "coop_join", false)
        set_buttons(doc, {
            { "Host", "coop.host()" },
            { "Join", "coop.join_form()" },
            { "Back", "coop.close_page()" },
        })

    elseif coop.mode == "host" then
        show(doc, "coop_join", false)
        local addrs = st.addrs
        if addrs == nil or addrs == "" then
            addrs = "(unknown)"
        end
        local info = "Your address: <coop_addr_text>" .. esc(addrs) .. "</coop_addr_text> (port " .. tostring(st.port) .. ")<br/>"
        if st.phase == "ready" or st.phase == "sending" or st.phase == "waiting" or st.phase == "loading" then
            if st.players >= 2 then
                info = info .. "Player 2 has joined.<br/>"
                if st.phase == "ready" then
                    info = info .. "Choose a save with Load Game, or a mission with New Game. The other player loads the same one."
                end
            else
                info = info .. "Player 2 is joining the game session..."
            end
        end
        set_html(doc, "coop_status", esc(st.msg))
        set_html(doc, "coop_info", info .. notice)
        if st.peer and st.players >= 2 and st.phase == "ready" then
            set_buttons(doc, {
                { "Load Game", "coop.load_game()" },
                { "New Game", "coop.new_game()" },
                { "Leave", "coop.leave()" },
            })
        else
            set_buttons(doc, { { "Leave", "coop.leave()" } })
        end

    elseif coop.mode == "join" then
        local connected = st.role == 2 and (st.phase == "ready" or st.phase == "loading" or st.phase == "waiting" or st.phase == "playing")
        local busy = st.role == 2 and (st.phase == "connecting" or st.phase == "handshake")
        show(doc, "coop_join", not connected and not busy)

        -- the host went away: leave the game's own session too, so a new join starts clean
        if st.role == 2 and (st.phase == "left" or st.phase == "failed") and coop.joined_net then
            coop.joined_net = false
            kex.execute("net_leave")
        end

        -- handshake passed: join the game's own session too
        if st.role == 2 and st.peer and not coop.joined_net then
            coop.joined_net = true
            local host, port = split_addr(coop.join_addr or st.last or "")
            if host ~= nil then
                kex.execute("net_client " .. host .. ":" .. tostring(port or st.port))
            end
        end

        if st.role ~= 2 then
            set_html(doc, "coop_status", "Join a game")
            set_html(doc, "coop_info", "Type the address the host's Co-op page shows, then Connect." .. notice)
        else
            set_html(doc, "coop_status", esc(st.msg))
            local info = ""
            if connected or st.phase == "waiting" then
                info = "Stay on this page: the host's choice loads by itself."
            end
            set_html(doc, "coop_info", info .. notice)
        end
        if connected or busy then
            set_buttons(doc, { { "Leave", "coop.leave()" } })
        else
            set_buttons(doc, {
                { "Connect", "coop.connect()" },
                { "Back", "coop.leave()" },
            })
        end
    end
end
