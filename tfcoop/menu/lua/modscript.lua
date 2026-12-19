-- Taffer's Co-op: menu hook.
-- base.kpf's menu/lua/modscript.lua is empty ("Mods can override this file"). v55: this one is in tfcoop.kpf, and
-- Taffer's Engine (1.2.0) runs the game's or the fan mission's copy first, then every enabled mod's from the bottom of
-- the mod list up (tfcoop, listed first, runs last and wraps what the others set up), so this copy no longer hides any
-- of them. main.rml, main_extras.rml and tpl_dialog.rml load it, so everything here must
-- cope with running many times. The co-op DLL's files for this page are in <game>\tfengine\tfcoop.

-- Shared state, kept across documents (Lua globals persist between pages).
tfcoop = tfcoop or { state = nil, seen_cmd = nil, wrapped = false }

-- Read the proxy's state file for this menu session. Returns the table or nil.
function tfcoop.read_state()
    if tfcoop.key == nil then
        return nil
    end
    tfc_state = nil
    local ok = pcall(dofile, "tfengine/tfcoop/state_" .. tfcoop.key .. ".lua")
    if ok and tfc_state ~= nil then
        tfcoop.state = tfc_state
    end
    return tfcoop.state
end

-- Campaign check: the game's campaign now ("" = the original one) and, for a test, the one this copy should load (coop_run
-- campA=). The proxy writes them when asked (tfcoop_fmcur); nil while its commands don't exist yet.
function tfcoop.fm_current()
    tfc_fmcur, tfc_fmtest = nil, nil
    pcall(kex.execute, "tfcoop_fmcur")
    pcall(dofile, "tfengine/tfcoop/fmcur.lua")
    return tfc_fmcur, tfc_fmtest
end

-- the same campaign? (names without .kpf/.zip, any case: the menu loads "thief-ttm" for thief-ttm.kpf)
function tfcoop.fm_same(a, b)
    local function bare(x)
        x = string.lower(tostring(x or ""))
        x = string.gsub(x, "%.kpf$", "")
        x = string.gsub(x, "%.zip$", "")
        return x
    end
    return bare(a) == bare(b)
end

-- The host's mods (tfc_modget.c): one step of a switch. The proxy writes the console commands for it to
-- tfengine/tfcoop/modplan.lua (nonce: this call's, so a file left from before is never run); they run here, in order.
-- Returns ok, plan (plan.active: there was something to do; plan.fail: why it stopped).
tfcoop.mod_nonce = tfcoop.mod_nonce or 0
function tfcoop.mod_run(step)
    tfcoop.mod_nonce = tfcoop.mod_nonce + 1
    local nonce = tostring(tfcoop.mod_nonce) .. "x" .. tostring(math.random(100000, 999999))
    tfc_modplan = nil
    pcall(kex.execute, "tfcoop_modplan " .. step .. " " .. nonce)
    pcall(dofile, "tfengine/tfcoop/modplan.lua")
    local p = tfc_modplan
    if type(p) ~= "table" or p.nonce ~= nonce then
        return false, nil
    end
    if p.fail ~= nil and p.fail ~= "" then
        return false, p
    end
    for _, c in ipairs(p.cmds or {}) do
        kex.execute(c)
    end
    return true, p
end

-- Switch to the host's mods (the files are in place or in the cache): the files that change are let go, swapped, and the
-- host's list is applied (mod_apply: the game remounts and writes cam_mod.ini). On a failure the player's own list goes
-- back. Returns ok, why.
function tfcoop.mods_use()
    local ok, p = tfcoop.mod_run("use1")
    if ok then
        ok, p = tfcoop.mod_run("use2")
    end
    pcall(kex.execute, "tfcoop_modplan done")
    if not ok then
        local why = (p ~= nil and p.fail ~= nil and p.fail ~= "") and p.fail or "the co-op files didn't answer"
        kex.execute("tfcoop_log menu: switching to the host's mods failed - " .. why)
        tfcoop.mods_restore()
        return false, "Your mods couldn't be switched to the host's: " .. why .. "."
    end
    return true, nil
end

-- Leaving co-op: the player's own mods back, if a switch changed them (Saved Games/tfcoop_mods/own.txt). back3 removes
-- own.txt only once back2's commands have run (a crash before that leaves it for the next try). Returns true when
-- something went back. tfcoop.mods_checked: the proxy has answered once (the start-up check is done).
function tfcoop.mods_restore()
    local ok, p = tfcoop.mod_run("back1")
    if p ~= nil then
        tfcoop.mods_checked = true
    end
    if not ok or p == nil or not p.active then
        return false
    end
    ok, p = tfcoop.mod_run("back2")
    if ok then
        ok, p = tfcoop.mod_run("back3")
    end
    pcall(kex.execute, "tfcoop_modplan done")
    if ok then
        kex.execute("tfcoop_log menu: your own mods are back")
        kex.execute("tfcoop_menureload")
    end
    return ok
end

-- The main menu outside a session (nothing joined or on its way): the player's own mods back
local MODS_BUSY = { connecting = true, handshake = true, downloading = true, fmready = true, ready = true, loading = true,
    waiting = true, playing = true, sending = true, listening = true }
function tfcoop.mods_restore_idle()
    if tfcoop.rejoin_pending() ~= nil then   -- 0.23.0: back after a restart for the host's plugins: the join comes first (the host's mods stay)
        return false
    end
    local st = tfcoop.read_state()
    if st ~= nil and (st.peer or MODS_BUSY[st.phase or ""]) then
        return false
    end
    return tfcoop.mods_restore()
end

-- v19: what the proxy found at start-up (tfengine/tfcoop/proxy.lua): { ok = true|false, why = text }, or nil.
function tfcoop.read_proxy()
    tfc_proxy = nil
    local ok = pcall(dofile, "tfengine/tfcoop/proxy.lua")
    if ok and type(tfc_proxy) == "table" then
        return tfc_proxy
    end
    return nil
end

-- v19: the game's Quit runs kex.execute("quit") (dialog_quit.rml). Leave the co-op session first, so the
-- partner sees "<name> left." at once rather than a lost connection, and the router forward comes off.
-- tfcoop_quit returns at once outside a session and waits at most about a second in one.
if not tfcoop.exec_wrapped and kex ~= nil and kex.execute ~= nil then
    tfcoop.exec_wrapped = true
    local orig_execute = kex.execute
    kex.execute = function(cmd, ...)
        if type(cmd) == "string" and string.match(cmd, "^%s*quit%s*$") then
            pcall(orig_execute, "tfcoop_quit")
        end
        return orig_execute(cmd, ...)
    end
end

-- True while this copy hosts a co-op session with a partner connected.
function tfcoop.hosting_with_partner()
    local st = tfcoop.read_state()
    return st ~= nil and st.role == 1 and st.peer
end

-- Pop menus until the co-op page is on top again.
function tfcoop.back_to_page()
    for _ = 1, 6 do
        if kex.get_document_path() == "menu/coop.rml" or kex.get_document_stack_depth() <= 1 then
            return
        end
        kex.pop_menu()
    end
end

-- The host picks a save or a mission with the game's own screens. v43: picked from the lobby (its Load Game / New
-- Game set tfcoop.lobby_pick) that only chooses it (tfcoop.pending): the lobby shows it to everyone, the players press
-- Ready, and the host's Start runs it (coop.start_go). Picked anywhere else (the debrief, the main menu's Continue or
-- Load Game) it starts at once as before: the others may be in their own briefing and shop, waiting for it, with no
-- Ready to press. A start sends the save to the others first; every copy loads once they have it (coop.lua runs the
-- command when the proxy reports it). A new choice asks everyone for Ready again.
function tfcoop.choose(pending, info)
    tfcoop.notice = nil
    tfcoop.pending = pending
    tfcoop.chosen_slot = pending.slot
    kex.execute("tfcoop_info " .. ((info ~= nil and info ~= "") and info or "A saved game"))   -- names it on every lobby (never the last one's name)
    -- Start waits until the proxy has cleared the old flags (its reset count goes past what it is now)
    local st = tfcoop.read_state() or {}
    tfcoop.ready_need = (st.readygen or 0) + 1
    kex.execute("tfcoop_ready reset")
    kex.execute("tfcoop_log menu: the host chose " .. tostring(pending.spec or pending.kind))
    tfcoop.back_to_page()
    if kex.get_document_path() ~= "menu/coop.rml" then
        kex.push_menu("coop.rml")   -- e.g. chosen from the main menu's Continue: the lobby starts it
    end
end

function tfcoop.host_start(spec, describe, slot)
    local info = nil
    if slot ~= nil and coop ~= nil and coop.slot_info ~= nil then
        info = coop.slot_info(slot)   -- the Co-op page reads the game's save list
    end
    if tfcoop.lobby_pick then
        tfcoop.lobby_pick = nil
        tfcoop.choose({ kind = "save", spec = spec, describe = describe, slot = slot }, info)
        return
    end
    -- not from the lobby: at once, as before v43
    local st = tfcoop.state
    if st.players == nil or st.players < 2 then
        tfcoop.refuse("The other players haven't joined yet. Try again in a moment.")
        return
    end
    tfcoop.notice = nil
    tfcoop.pending = nil
    tfcoop.starting = describe
    tfcoop.chosen_slot = slot
    if info ~= nil then
        kex.execute("tfcoop_info " .. info)
    end
    kex.execute("tfcoop_start " .. spec)
    tfcoop.back_to_page()
    if kex.get_document_path() ~= "menu/coop.rml" then
        kex.push_menu("coop.rml")   -- e.g. started from the main menu's Continue: the page runs the load
    end
end

-- A notice in a small dialog (dialog_coop.rml), e.g. why a load was refused.
function tfcoop.refuse(msg)
    tfcoop.notice = msg
    kex.open_dialog("dialog_coop.rml")
end

function tfcoop.fill_notice(doc)
    local el = doc:GetElementById("coop_notice_text")
    if el ~= nil then
        el.inner_rml = tostring(tfcoop.notice or "")
    end
end

-- v37: the host's Load Game during a co-op mission loads the save for both players (dialog_coop_reload.rml).
-- With confirmLoad "on" in tp_coop.json the dialog asks first. Then the proxy sends the save; once the partner has
-- it (reloadready in the state file) the dialog closes and the game's own load runs here. If the dialog is gone
-- by then, the proxy loads after 3 s. The proxy reports the slot it sent (reloadslot): that one is loaded, even if
-- the host picked another save meanwhile (the second pick is refused while one is under way).
local function rml_text(t)
    return (string.gsub(string.gsub(string.gsub(tostring(t), "&", "&amp;"), "<", "&lt;"), ">", "&gt;"))
end

local function partner_name(st)
    if st ~= nil and st.peername ~= nil and st.peername ~= "" then
        return rml_text(st.peername)
    end
    return "the other player"
end
-- phase 2b: "is" for one name, "are" for several ("Player 2 and Player 3"); review 2: by the count (a name can hold " and ")
local function partner_is(st)
    return (st ~= nil and #(st.peers or {}) > 1) and "are" or "is"
end

function tfcoop.reload_ask(slot, st)
    if st.reloading == true then
        tfcoop.refuse("A load for everyone is already under way.")
        return
    end
    tfcoop.reload_slot = slot
    if st.confirmLoad == "on" then
        tfcoop.reload_mode = "ask"
    else
        tfcoop.reload_go()
    end
    kex.open_dialog("dialog_coop_reload.rml")
end

function tfcoop.reload_go()
    local st = tfcoop.read_state()
    tfcoop.reload_mode = "wait"
    tfcoop.reload_failbase = (st ~= nil and st.reloadfail) or 0
    tfcoop.reload_readybase = (st ~= nil and st.reloadready) or 0
    kex.execute("tfcoop_reload " .. tostring(tfcoop.reload_slot))
end

function tfcoop.fill_reload(doc, fromClick)
    tfcoop.reload_doc = doc
    local st = tfcoop.read_state()
    local name = partner_name(st)
    local text
    if tfcoop.reload_mode == "ask" then
        text = "Load this save? " .. name .. "'s game loads it too."
    elseif tfcoop.reload_mode == "failed" then
        local why = (st ~= nil and st.reloadwhy ~= nil and st.reloadwhy ~= "") and rml_text(st.reloadwhy) or "no answer"
        text = "Nothing was loaded (" .. why .. ")."
    else
        text = "Sending the save to " .. name .. ". Both games load it once it arrives."
    end
    local el = doc:GetElementById("coop_reload_text")
    if el ~= nil then
        el.inner_rml = text
    end
    -- Load is offered only when asking, and preselected then (as the game's own Restart dialog does; the autofocus
    -- attribute is read when the dialog is shown, after this onload). Otherwise it is taken out, so it can't keep
    -- the focus while hidden, and Back has it.
    local yes = doc:GetElementById("coop_reload_yes")
    if yes ~= nil and tfcoop.reload_mode == "ask" then
        local back = doc:GetElementById("coop_reload_back")
        pcall(function() yes:SetAttribute("autofocus", "") end)
        if back ~= nil then pcall(function() back:RemoveAttribute("autofocus") end) end
    end
    if tfcoop.reload_mode ~= "ask" then   -- Back alone: the box with one wide button frame (coop.rcss)
        pcall(function() doc:SetClass("coop_one", true) end)
    end
    if yes ~= nil and tfcoop.reload_mode ~= "ask" then
        -- not removed from inside its own click (Load pressed): hidden then
        if fromClick or not pcall(function() yes.parent_node:RemoveChild(yes) end) then
            yes.style.display = "none"
        end
        local back = doc:GetElementById("coop_reload_back")
        if back ~= nil then
            pcall(function() back:Focus() end)
        end
    end
end

function tfcoop.reload_yes()
    if tfcoop.reload_mode ~= "ask" then
        return
    end
    local on = tfcoop.in_session()
    if not on then   -- the partner went while the dialog asked: an ordinary load
        kex.close_dialog()
        return tfcoop.orig_load(tfcoop.reload_slot)
    end
    tfcoop.reload_go()
    if tfcoop.reload_doc ~= nil then
        tfcoop.fill_reload(tfcoop.reload_doc, true)
    end
end

function tfcoop.reload_tick(ele)
    if ele:IsClassSet("a") then
        ele:SetClass("a", false)
        ele:SetClass("b", true)
    else
        ele:SetClass("b", false)
        ele:SetClass("a", true)
    end
    if tfcoop.reload_mode ~= "wait" then
        return
    end
    local st = tfcoop.read_state()
    if st == nil then
        return
    end
    if (st.reloadready or 0) ~= tfcoop.reload_readybase then
        tfcoop.reload_mode = nil
        kex.close_dialog()
        thief.refresh_save_slots()
        local slot = (st.reloadslot ~= nil and st.reloadslot >= 0) and st.reloadslot or tfcoop.reload_slot
        local ok, err = pcall(tfcoop.orig_load, slot)
        if ok then
            kex.execute("tfcoop_reload started")
        else   -- the proxy loads it in 3 s
            kex.execute("tfcoop_log reload: the game's load failed: " .. tostring(err))
        end
    elseif (st.reloadfail or 0) ~= tfcoop.reload_failbase then
        tfcoop.reload_mode = "failed"
        if tfcoop.reload_doc ~= nil then
            tfcoop.fill_reload(tfcoop.reload_doc)
        end
    end
end

-- The waiting dialog (dialog_coop_wait.rml) on the client's own shop screen. v21: says what the host is doing
-- (their reported state) and how long this has taken; Leave ends the co-op session and keeps the shop.
local function wait_text(st)
    local host = (st ~= nil and st.peername ~= nil and st.peername ~= "") and st.peername or "The host"
    host = string.gsub(string.gsub(string.gsub(host, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")
    local ps = st ~= nil and st.pstate or 0
    local t
    if ps == 3 then
        t = host .. " is still in the briefing or shop. You start when they do."
    elseif ps == 4 then
        t = host .. " is loading the mission. You'll start in a moment."
    elseif ps == 1 or ps == 2 then
        t = host .. " is in the mission. You'll start once their save arrives."
    else
        t = host .. " is in the menus. You start when they do."
    end
    local secs = math.floor((tfcoop.wait_ticks or 0) / 4)
    if secs >= 5 then
        t = t .. string.format("<br/><br/>Waiting %d:%02d", math.floor(secs / 60), secs % 60)
    end
    return t
end

function tfcoop.fill_wait(doc)
    tfcoop.wait_ticks = 0
    tfcoop.wait_doc = doc
    tfcoop.wait_last = nil
    local el = doc:GetElementById("coop_wait_text")
    if el ~= nil then
        tfcoop.wait_last = wait_text(tfcoop.read_state())
        el.inner_rml = tfcoop.wait_last
    end
end

function tfcoop.wait_leave()
    kex.close_dialog()
    local st = tfcoop.read_state()
    if st ~= nil and st.role ~= 0 then
        kex.execute("tfcoop_leave")
        kex.execute("net_leave")
    end
    tfcoop.refuse("You left the co-op game. Press Play to start this mission on your own.")
end

function tfcoop.wait_tick(ele)
    if ele:IsClassSet("a") then
        ele:SetClass("a", false)
        ele:SetClass("b", true)
    else
        ele:SetClass("b", false)
        ele:SetClass("a", true)
    end
    tfcoop.wait_ticks = (tfcoop.wait_ticks or 0) + 1
    local on, st = tfcoop.in_session()
    if not on then   -- the host left: stay on the shop screen (Play now starts a mission alone)
        kex.close_dialog()
        tfcoop.refuse("The host left the co-op session.")
    elseif st.kitready or st.savewaiting then
        kex.close_dialog()
        thief.loadout_play()
    elseif tfcoop.wait_doc ~= nil then
        local t = wait_text(st)
        if t ~= tfcoop.wait_last then
            local el = tfcoop.wait_doc:GetElementById("coop_wait_text")
            if el ~= nil then
                el.inner_rml = t
                tfcoop.wait_last = t
            end
        end
    end
end

-- v12: shared shop stock ---------------------------------------------------------------------------------
function tfcoop.plain(rml)
    local t = string.gsub(tostring(rml or ""), '"[^"]*"', "")   -- attribute values can hold ">" (data-if="it.price > 0")
    t = string.gsub(t, "<[^>]*>", "")
    t = string.gsub(t, '[";]', "")
    t = string.gsub(t, "^%s+", "")
    t = string.gsub(t, "%s+$", "")
    return t
end

-- the host's setting: shared stock?
function tfcoop.shop_shared()
    local on, st = tfcoop.in_session()
    if not on then
        return false
    end
    if st.role == 1 then
        return st.shop == "shared"
    end
    local fields = {}
    for f in string.gmatch((st.hostsettings or "") .. "|", "([^|]*)|") do
        fields[#fields + 1] = f
    end
    return fields[5] == "shared"
end

-- the shop page, if it is on top
function tfcoop.shop_doc()
    local d = kex.get_document_from_top(0)
    local doc = d and d.document
    if doc ~= nil and doc:GetElementById("LEFT") ~= nil then
        return doc
    end
    return nil
end

function tfcoop.shop_row(doc, objid, side)
    local sel = side and ("#" .. side .. " shop_item") or "shop_item"
    for _, it in ipairs(doc:QuerySelectorAll(sel)) do
        if tostring(it:GetAttribute("objid")) == tostring(objid) then
            return it
        end
    end
    return nil
end

function tfcoop.row_key(row)
    local n = row:QuerySelector("shop_name span") or row:QuerySelector("shop_name")
    local p = row:QuerySelector("shop_price span") or row:QuerySelector("shop_price")
    return tfcoop.plain(n and n.inner_rml) .. "|" .. tfcoop.plain(p and p.inner_rml)
end

-- The partner's moves since this storefront was built, applied to our shop (sums per item first: a row
-- can disappear after the first change).
function tfcoop.shop_apply()
    local doc = tfcoop.shop_doc()
    if doc == nil then
        return
    end
    local st = tfcoop.read_state()
    local log = (st and st.shoplog) or {}
    -- v18: items we gave back to the host's purchase: now back on our shelf, they come off it
    if tfcoop.shop_deny ~= nil and #tfcoop.shop_deny > 0 then
        local left = {}
        for _, d in ipairs(tfcoop.shop_deny) do
            local hit = nil
            for _, row in ipairs(doc:QuerySelectorAll("#LEFT shop_item")) do
                if tfcoop.row_key(row) == d[1] then hit = row break end
            end
            if hit ~= nil then
                kex.execute("tfcoop_shopsub " .. tostring(hit:GetAttribute("objid")) .. " " .. tostring(d[2]) .. " " .. d[1])
            elseif (d[3] or 0) < 8 then   -- not redrawn yet: try again next tick (2 s at most)
                d[3] = (d[3] or 0) + 1
                table.insert(left, d)
            end
        end
        tfcoop.shop_deny = left
    end
    tfcoop.shop_applied = tfcoop.shop_applied or 0
    if tfcoop.shop_applied > #log then
        tfcoop.shop_applied = 0
    end
    if tfcoop.shop_applied == #log then
        return
    end
    local sums, order = {}, {}
    for i = tfcoop.shop_applied + 1, #log do
        local sign, n, key = string.match(log[i], "^([%+%-])(%d+)|(.*)$")
        if sign ~= nil then
            if sums[key] == nil then
                sums[key] = 0
                order[#order + 1] = key
            end
            sums[key] = sums[key] + ((sign == "+") and tonumber(n) or -tonumber(n))
        end
    end
    tfcoop.shop_applied = #log
    for _, key in ipairs(order) do
        if sums[key] ~= 0 then
            local hit = nil
            for _, row in ipairs(doc:QuerySelectorAll("#LEFT shop_item")) do
                if tfcoop.row_key(row) == key then
                    hit = row
                    break
                end
            end
            if hit ~= nil then
                kex.execute("tfcoop_shopsub " .. tostring(hit:GetAttribute("objid")) .. " " .. tostring(sums[key]) .. " " .. key)
            elseif sums[key] < 0 then
                -- batch D: the partner sold back something sold out here: the proxy kept it off the shelf
                kex.execute("tfcoop_shopsub 0 " .. tostring(sums[key]) .. " " .. key)
            elseif sums[key] > 0 and st ~= nil and st.role == 2 then
                -- v18: both players bought the last of it within the network's delay. The host's purchase stands:
                -- ours goes back (money refunded, nothing sent to the host), then off our shelf on the next tick
                local undone = 0
                for _, row in ipairs(doc:QuerySelectorAll("#RIGHT shop_item")) do
                    if undone < sums[key] and tfcoop.row_key(row) == key then
                        local id = row:GetAttribute("objid")
                        while undone < sums[key] and tfcoop.orig_move(id, -1) do
                            undone = undone + 1
                        end
                    end
                end
                if undone > 0 then
                    tfcoop.shop_deny = tfcoop.shop_deny or {}
                    table.insert(tfcoop.shop_deny, { key, undone })
                    pcall(thief.sfx_play, "atten1")
                end
                kex.execute("tfcoop_log shop: the host bought the last " .. key .. " too - ours goes back (" .. tostring(undone) .. ")")
            else
                kex.execute("tfcoop_log shop: the partner's " .. key .. " (" .. tostring(sums[key]) .. ") isn't on this shelf")
            end
        end
    end
end

-- A tick for the shop page (it has no timer of its own): an element whose opacity transition keeps
-- restarting itself (RmlUi transitions need no stylesheet, unlike keyframe animations).
function tfcoop.shop_attach()
    local doc = tfcoop.shop_doc()
    if doc == nil then
        return
    end
    local el = doc:GetElementById("tfc_shop_poll")
    if el == nil then
        el = doc:AppendChild(doc:CreateElement("tfc_poll"))
        el.id = "tfc_shop_poll"
        el:SetAttribute("style", "display: block; position: absolute; left: 0dp; top: 0dp; width: 1dp; height: 1dp; opacity: 1; transition: opacity 0.25s linear-in-out;")
        el:SetAttribute("onanimationend", "tfcoop.shop_tick(element, 'a')")
        el:SetAttribute("ontransitionend", "tfcoop.shop_tick(element, 't')")
        tfcoop.shop_mode = nil   -- a new shop page: not ticking yet
        kex.execute("tfcoop_log shop: shared stock - tick attached to the shop page")
    end
    -- A brand-new element has no styled value yet, so the first change may not start anything: kick it
    -- again on every select/buy until a tick arrives. Both kinds are tried; the first one to fire is kept.
    if tfcoop.shop_mode == nil then
        tfcoop.shop_flip = not tfcoop.shop_flip
        local target = tfcoop.shop_flip and "0.99" or "1"
        pcall(kex.animate, el, "opacity", target, 0.25)
        el.style.opacity = target
    end
    tfcoop.shop_apply()
end

function tfcoop.shop_tick(el, kind)
    if tfcoop.shop_mode == nil then
        tfcoop.shop_mode = kind
        kex.execute("tfcoop_log shop: the shop page tick runs (" .. ((kind == "a") and "animation" or "transition") .. ")")
    elseif tfcoop.shop_mode ~= kind then
        return
    end
    tfcoop.shop_flip = not tfcoop.shop_flip
    local target = tfcoop.shop_flip and "0.99" or "1"
    if kind == "a" then
        pcall(kex.animate, el, "opacity", target, 0.25)
    else
        el.style.opacity = target
    end
    pcall(tfcoop.shop_apply)
end

-- In a co-op session (partner connected)? Returns the flag and the state.
function tfcoop.in_session()
    local st = tfcoop.read_state()
    return st ~= nil and st.peer and st.role ~= 0, st
end

if not tfcoop.wrapped and thief ~= nil then
    tfcoop.wrapped = true
    tfcoop.orig_load = thief.load_game
    tfcoop.orig_start = thief.start_game
    tfcoop.orig_save = thief.save_game

    -- Host at the menu: loading goes to the partner first (host_start). v37: the host during a co-op mission
    -- loads for both (tfcoop.reload): the proxy sends the save, the partner loads it, and so do we. The client
    -- plays what the host chooses (the Co-op page loads it with tfcoop.orig_load, bypassing this).
    thief.load_game = function(slot)
        local on, st = tfcoop.in_session()
        if on then
            if st.role == 1 and (st.synching == true or st.joining == true) then   -- v37: our mission waits for the partner to load it; v42: or a player joins it
                tfcoop.refuse("Wait until " .. partner_name(st) .. " " .. partner_is(st) .. " in the mission, then load.")
            elseif st.role == 1 and st.ingame ~= true then
                tfcoop.host_start("save:" .. tostring(slot), "save", slot)
            elseif st.role == 1 then
                tfcoop.reload_ask(slot, st)
            elseif st.ingame == true then
                tfcoop.refuse("In co-op only the host can load a save.")
            else
                tfcoop.refuse("The host chooses what to play. To load your own saves, leave the lobby first.")
            end
            return
        end
        return tfcoop.orig_load(slot)
    end

    -- Host: a new mission starts on the host only; when it begins, the proxy saves it and sends it to
    -- the client, which loads that save (two copies starting a mission each would give the players
    -- different object ids).
    thief.start_game = function(mission, diff, loot)
        local on, st = tfcoop.in_session()
        if on then
            if st.role == 1 and st.ingame ~= true and tfcoop.lobby_pick then
                -- v43: chosen in the lobby; Start runs it (coop.start_go: the clients start the same mission for their
                -- own briefing and shop, the host's copy starts it, the mission script names it when it begins)
                tfcoop.lobby_pick = nil
                local diffs = { [0] = "Normal", [1] = "Hard", [2] = "Expert" }
                local d = diffs[tonumber(diff) or -1]
                local info = "New game, mission " .. tostring(mission) .. (d ~= nil and (", " .. d) or "")
                tfcoop.choose({ kind = "fresh", spec = "fresh", mission = mission, diff = diff, loot = loot }, info)
                return
            elseif st.role == 1 and st.ingame ~= true then
                -- not from the lobby: at once, as before v43
                if st.players == nil or st.players < 2 then
                    tfcoop.refuse("The other players haven't joined yet. Try again in a moment.")
                    return
                end
                tfcoop.pending = nil
                -- the mission script names it when it begins; the picture is the relay save (slot 21)
                tfcoop.chosen_slot = 21
                kex.execute("tfcoop_info A new mission")
                kex.execute("tfcoop_where 3")   -- v13: in the briefing/shop (the partner's HUD says so)
                -- the clients start the same mission themselves for their own briefing and shop (v12)
                kex.execute("tfcoop_start fresh:" .. tostring(mission) .. ":" .. tostring(diff) .. ":" .. tostring(loot))
                return tfcoop.orig_start(mission, diff, loot)
            end
            tfcoop.refuse("In co-op the host chooses what to play.")
            return
        end
        return tfcoop.orig_start(mission, diff, loot)
    end

    -- Client, on the debrief. After a completed mission Continue goes on as usual, to the client's own
    -- briefing and shop (its own gold and gear); Play there loads the host's mission (loadout_play below).
    -- After a failed mission the host decides what comes next: the game ignores loads from a debrief (run
    -- c18), so Continue ends the campaign like End Game does and the Co-op page loads the host's choice.
    -- End Game on the client's own shop screen also lands on the Co-op page (reopen_page).
    -- After the campaign's last mission (st.final, from the mission script) Continue plays the ending and the
    -- credits on each copy; both players then land on the Co-op page (main.on_show below).
    tfcoop.orig_continue = thief.continue
    thief.continue = function(...)
        local on, st = tfcoop.in_session()
        local ending = on and st.final == true and st.hostend == 2 and st.ingame ~= true
        if ending then
            tfcoop.watching_end = true
            tfcoop.reopen_page = true
            kex.execute("tfcoop_log menu: the campaign is complete - this player watches the ending")
            kex.execute("tfcoop_where 4")
            return tfcoop.orig_continue(...)
        end
        if on and st.role == 2 and st.ingame ~= true then
            tfcoop.reopen_page = true
            if st.hostend == 2 then
                kex.execute("tfcoop_log menu: the client goes on to its own briefing and shop")
                kex.execute("tfcoop_where 3")
                return tfcoop.orig_continue(...)
            end
            -- v38: the host has already restarted the failed mission: our Restart restarts it here too, to our own
            -- briefing and shop (own money and purchases); Play there joins the host's relayed start. Before the host
            -- has chosen, the Co-op page waits as before (the host may load a save instead).
            if st.hostend == 1 and st.hostrestart == true then
                kex.execute("tfcoop_log menu: the host restarted - the client restarts to its own briefing and shop")
                kex.execute("tfcoop_where 3")
                return tfcoop.orig_continue(...)
            end
            thief.end_game()
            return
        end
        if on and st.role == 1 then
            -- Batch D: Restart on a failed mission's debrief starts the mission again from the beginning. The new
            -- start is relayed like any fresh one; telling the partner now also clears an earlier "went to the
            -- menus" count (the client's Restart takes it to the Co-op page, where it waits for this).
            if st.hostend == 1 then
                kex.execute("tfcoop_start restart")
            end
            kex.execute("tfcoop_where 3")   -- v13: the host goes to its briefing/shop (or restarts the mission)
        end
        return tfcoop.orig_continue(...)
    end

    -- v37: the host restarts a co-op mission for both. v38: the client's game restarts too (the proxy), to its own
    -- briefing and shop, and joins the host's relayed start from there. The client can't start a restart itself.
    tfcoop.orig_restart = thief.restart
    thief.restart = function(...)
        local on, st = tfcoop.in_session()
        if on and st.role == 1 and (st.reloading == true or st.synching == true or st.joining == true) then
            kex.close_dialog()
            tfcoop.refuse(st.reloading == true and "A load for everyone is already under way."
                          or "Wait until " .. partner_name(st) .. " " .. partner_is(st) .. " in the mission, then restart.")
            return
        end
        if on and st.ingame == true then
            if st.role == 1 then
                kex.execute("tfcoop_reload restart")
                kex.execute("tfcoop_where 3")   -- the partner's HUD: in the briefing or shop
                return tfcoop.orig_restart(...)
            end
            kex.close_dialog()
            tfcoop.refuse("In co-op only the host can restart the mission.")
            return
        end
        return tfcoop.orig_restart(...)
    end
    -- v13: the client's own briefing screen: the host's difficulty is the one played
    tfcoop.orig_restart_diff = thief.restart_diff
    thief.restart_diff = function(...)
        local on, st = tfcoop.in_session()
        if on and st.role == 2 then
            kex.close_dialog()
            tfcoop.refuse("In co-op the host chooses the difficulty.")
            return
        end
        return tfcoop.orig_restart_diff(...)
    end
    tfcoop.orig_end_game = thief.end_game
    thief.end_game = function(...)
        if tfcoop.in_session() then
            kex.execute("tfcoop_where -1")   -- v20: back to the menus (a partner waiting in the mission plays on)
        end
        return tfcoop.orig_end_game(...)
    end

    -- Campaign check: the host's saves and mission starts belong to its campaign, so the proxy lets only players
    -- with the same one join. Loading another campaign (main menu > Campaign) with players connected leaves the
    -- co-op game first; the Co-op page says why. A host waiting alone keeps hosting (the proxy reads the campaign
    -- again for each player who joins).
    tfcoop.orig_load_campaign = thief.load_campaign
    if tfcoop.orig_load_campaign ~= nil then
        thief.load_campaign = function(...)
            if tfcoop.in_session() then
                kex.execute("tfcoop_log menu: another campaign loads - this player leaves the co-op game")
                kex.execute("tfcoop_leave")
                kex.execute("net_leave")
                tfcoop.notice = "You loaded another campaign, so you left the co-op game. Everyone has to play the same campaign."
                if coop ~= nil then
                    coop.warn_notice = tfcoop.notice   -- amber: it says what happened, nothing failed
                end
            end
            return tfcoop.orig_load_campaign(...)
        end
    end

    -- Client, Play on its own shop screen: this mission start is only for the shop (the "shop run"). The
    -- proxy takes the gear the client ended up with and loads the host's mission instead. Until the host's
    -- mission has arrived, a small dialog waits and then starts by itself.
    tfcoop.orig_play = thief.loadout_play
    thief.loadout_play = function(...)
        local on, st = tfcoop.in_session()
        if on then
            kex.execute("tfcoop_where 0")
        end
        if on and (st.role == 1 or st.kitready) then
            kex.execute("tfcoop_shopdone")   -- batch D: sold-out items kept for a sell-back go now
        end
        if on and st.role == 2 and st.ingame ~= true then
            if st.kitready then
                tfcoop.reopen_page = nil
                kex.execute("tfcoop_kitarm")
                return tfcoop.orig_play(...)
            end
            if st.savewaiting then   -- the host picked a saved game instead: the Co-op page loads it
                tfcoop.reopen_page = true
                thief.end_game()
                return
            end
            kex.open_dialog("dialog_coop_wait.rml")
            return
        end
        return tfcoop.orig_play(...)
    end

    -- In a co-op session only the host saves: the client's mission is a copy of the host's save and would
    -- drift from it. The save screens close themselves right after this call, so the notice is shown on
    -- the HUD by the mission script (through the proxy's link file).
    thief.save_game = function(slot, name)
        local on, st = tfcoop.in_session()
        if on and st.role == 2 then
            kex.execute("tfcoop_note nosave")
            return
        end
        local r = tfcoop.orig_save(slot, name)
        if on and st.role == 1 then   -- v12: the client's gear is kept with this save
            kex.execute("tfcoop_saved " .. tostring(slot))
        end
        return r
    end

    -- v12: shared shop stock (host's Settings). Our buys and sells go to the partner by the row's name and
    -- price; the partner's take items off our storefront (tfcoop_shopsub, the proxy redraws the shop).
    tfcoop.orig_move = thief.loadout_move_merchandise
    thief.loadout_move_merchandise = function(objid, dir, ...)
        local key = nil
        if tfcoop.shop_shared() then
            pcall(tfcoop.shop_attach)
            local doc = tfcoop.shop_doc()
            local row = doc and tfcoop.shop_row(doc, objid, nil)
            key = row and tfcoop.row_key(row)
        end
        local ok = tfcoop.orig_move(objid, dir, ...)
        if ok and key ~= nil and dir ~= 0 then
            kex.execute("tfcoop_shopbuy " .. ((dir > 0) and "+" or "-") .. tostring(math.abs(dir)) .. "|" .. key)
        end
        return ok
    end
    tfcoop.orig_clear = thief.loadout_clear_cart
    thief.loadout_clear_cart = function(...)
        if tfcoop.shop_shared() then   -- everything in the cart goes back on the shelf
            local doc = tfcoop.shop_doc()
            if doc ~= nil then
                for _, row in ipairs(doc:QuerySelectorAll("#RIGHT shop_item")) do
                    local key = tfcoop.row_key(row)
                    if not string.find(key, "|$") then   -- starting gear has no price
                        local n = tonumber(tfcoop.plain(row:QuerySelector("shop_count") and row:QuerySelector("shop_count").inner_rml)) or 1
                        -- batch D: a single item's count cell reads "-1" (run d9 sent "--1|Hot Tip|300", which the
                        -- partner couldn't read: a single item never went back on their shelf)
                        n = math.abs(n)
                        if n < 1 then n = 1 end
                        kex.execute("tfcoop_shopbuy -" .. tostring(n) .. "|" .. key)
                    end
                end
            end
        end
        return tfcoop.orig_clear(...)
    end
    tfcoop.orig_select = thief.loadout_select_merchandise
    thief.loadout_select_merchandise = function(...)
        if tfcoop.shop_shared() then pcall(tfcoop.shop_attach) end
        return tfcoop.orig_select(...)
    end
    tfcoop.orig_build = thief.loadout_build_containers
    thief.loadout_build_containers = function(...)
        tfcoop.shop_applied = 0   -- a new storefront: the partner's moves apply again
        return tfcoop.orig_build(...)
    end
    tfcoop.orig_push = kex.push_menu
    kex.push_menu = function(path, ...)
        local r = tfcoop.orig_push(path, ...)
        if path == "pre_shop.rml" and tfcoop.shop_shared() then pcall(tfcoop.shop_attach) end
        return r
    end
end

-- v15: the mission's stats page in a co-op session. Each copy of the game only counts what its own player
-- did, and on the host the stand-in purses for the partner's loot were counted as the host's. The proxy
-- (tfcoop_stats) reads this player's numbers on the post-mission pages, takes the stand-ins off, swaps them
-- with the partner and writes both sets to the state file ("key=value;..."). The stats page is then rebuilt:
-- You and the partner side by side, a Together section, and this player's campaign numbers.

-- The menu document holding an element matching sel (a page's onload runs before it is on the menu stack).
function tfcoop.find_doc(sel)
    local found = nil
    pcall(function()
        for _, d in pairs(rmlui.contexts.main.documents) do
            if d ~= nil and d:QuerySelector(sel) ~= nil then
                found = d
            end
        end
    end)
    if found == nil then
        local t = kex.get_document_from_top(0)
        if t ~= nil and t.document ~= nil and t.document:QuerySelector(sel) ~= nil then
            found = t.document
        end
    end
    return found
end

function tfcoop.stats_parse(s)
    local t = {}
    for k, v in string.gmatch(tostring(s or ""), "(%w+)=(%-?%d+);") do
        t[k] = tonumber(v)
    end
    if next(t) == nil then
        return nil
    end
    return t
end

local function esc(s)
    s = string.gsub(tostring(s or ""), "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    return (string.gsub(s, ">", "&gt;"))
end

-- game time in milliseconds -> 0:12:31, as the game's own page shows it
local function hms(ms)
    local s = math.floor((ms or 0) / 1000)
    return string.format("%d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

-- the host's gold setting applies to both ("onDeath|delay|at|gold|shop" on the client)
local function gold_mode(st)
    if st.role == 1 then
        return st.gold or "own"
    end
    local g = string.match(tostring(st.hostsettings or ""), "^[^|]*|[^|]*|[^|]*|([^|]*)")
    return (g ~= nil and g ~= "") and g or "own"
end

local SUB = ' style="font-size: 13pt; color: #b8b0a0;"'

-- Phase 2b: You, every other player, and Together. st.others = every other player's name, mission stats and (on the
-- host) live loot; a player whose numbers haven't come shows "..." (or "-" once they left or we stopped waiting).
-- The columns narrow as players are added.
function tfcoop.stats_rml(st, waited)
    local me = tfcoop.stats_parse(st.mystats)
    if me == nil then
        return nil
    end
    local others = {}
    for _, o in ipairs(st.others or {}) do
        others[#others + 1] = { name = (o.n ~= nil and o.n ~= "") and o.n or "Partner", p = tfcoop.stats_parse(o.s), live = o.live or { 0, 0, 0 }, gone = (o.gone == true) }
    end
    -- review 2: a player who left and came back has a live entry too: the old one goes (one column each)
    for i = #others, 1, -1 do
        if others[i].gone then
            for _, q in ipairs(others) do
                if not q.gone and q.name == others[i].name then
                    table.remove(others, i)
                    break
                end
            end
        end
    end
    if #others == 0 and st.pstats ~= nil and st.pstats ~= "" then   -- they left, their numbers kept (the session's last)
        others[1] = { name = (st.peername ~= nil and st.peername ~= "") and st.peername or "Partner", p = tfcoop.stats_parse(st.pstats), live = { 0, 0, 0 } }
    end
    if #others == 0 then
        others[1] = { name = (st.peername ~= nil and st.peername ~= "") and st.peername or "Partner", p = nil, live = { 0, 0, 0 } }
    end
    for _, o in ipairs(others) do   -- gone, or back on the Co-op page already
        local here = false
        for _, q in ipairs(st.peers or {}) do
            if q.n == o.name then here = not q.pg end
        end
        if st.role == 2 and st.peer then   -- a client: the host, and whoever is on the host's roster (review 2)
            here = true
            if st.roster ~= nil and #st.roster > 0 then
                here = false
                for _, r in ipairs(st.roster) do
                    if r.n == o.name then here = true end
                end
            end
        end
        o.left = o.gone or ((o.p == nil) and not here)
    end
    local VAL = ' style="width: ' .. ((#others <= 1) and 230 or (#others == 2) and 190 or 160) .. 'dp;"'
    local function yn(v) return (v or 0) ~= 0 and "Yes" or "No" end
    local function n(t, k) return (t ~= nil) and (t[k] or 0) or 0 end
    local function lootOf(o) return (o.p ~= nil) and n(o.p, "loot") or (o.live[1] + o.live[2] + o.live[3]) end
    local function pv(o, k, f)
        if o.p == nil then
            if k == "loot" and lootOf(o) > 0 then
                return tostring(lootOf(o))
            end
            return (o.left or waited) and "-" or "..."
        end
        return f and f(o.p[k] or 0) or tostring(o.p[k] or 0)
    end
    local function sum(k)
        local t = n(me, k)
        for _, o in ipairs(others) do t = t + n(o.p, k) end
        return t
    end
    local rows = {}
    local function row(label, mine, theirs, together, extra)   -- theirs: one value per other player
        local cells = ""
        for _, v in ipairs(theirs) do cells = cells .. "<td" .. VAL .. ">" .. v .. "</td>" end
        rows[#rows + 1] = "<tr" .. (extra or "") .. "><td>" .. label .. "</td><td" .. VAL .. ">" .. mine .. "</td>" .. cells
            .. "<td" .. VAL .. ">" .. (together or "") .. "</td></tr>"
    end
    local function each(f) local t = {} for _, o in ipairs(others) do t[#t + 1] = f(o) end return t end
    local function blank() return each(function() return "" end) end
    local function count(label, k)
        row(label, tostring(n(me, k)), each(function(o) return pv(o, k) end), tostring(sum(k)))
    end
    row("Completion Time", hms(me.time), each(function(o) return pv(o, "time", hms) end), "")
    row("Detected?", yn(me.det), each(function(o) return pv(o, "det", yn) end), yn(sum("det")))
    local avail = n(me, "avail")
    for _, o in ipairs(others) do   -- every copy counts the same mission; the smallest has nothing extra in it
        if o.p ~= nil and n(o.p, "avail") > 0 and (avail == 0 or o.p.avail < avail) then avail = o.p.avail end
    end
    local allLoot = n(me, "loot")
    for _, o in ipairs(others) do allLoot = allLoot + lootOf(o) end
    row("Loot Collected", tostring(n(me, "loot")), each(function(o) return pv(o, "loot") end), string.format("%d / %d", allLoot, avail))
    local function ggg(a, b, c) return string.format("%d / %d / %d", a, b, c) end
    local tg = { n(me, "lg"), n(me, "lgm"), n(me, "lgd") }
    local kinds = each(function(o)
        local g = (o.p ~= nil) and { n(o.p, "lg"), n(o.p, "lgm"), n(o.p, "lgd") } or o.live
        for i = 1, 3 do tg[i] = tg[i] + g[i] end
        return ((o.p ~= nil) or (g[1] + g[2] + g[3]) > 0) and ggg(g[1], g[2], g[3]) or ""
    end)
    row("&nbsp;&nbsp;Gold / Gems / Goods", ggg(n(me, "lg"), n(me, "lgm"), n(me, "lgd")), kinds, ggg(tg[1], tg[2], tg[3]), SUB)
    row("Pockets Picked", tostring(n(me, "pok")), each(function(o) return pv(o, "pok") end), string.format("%d / %d", sum("pok"), n(me, "pcnt")))
    count("Locks Picked", "lock")
    count("Backstabs", "bs")
    count("Knockouts", "ko")
    count("Aerials", "aer")
    count("Damage Dealt", "dd")
    count("Damage Taken", "dt")
    count("Healing Taken", "heal")
    count("Kills", "kill")
    count("Innocent Kills", "inn")
    local bodies = n(me, "body")
    for _, o in ipairs(others) do   -- the guards live on the host's copy, so that is where bodies get found
        if n(o.p, "body") > bodies then bodies = o.p.body end
    end
    row("Bodies Discovered", "", blank(), tostring(bodies))
    if n(me, "done") ~= 0 then
        local mode = gold_mode(st)
        local money, how = n(me, "loot"), "what you stole yourself"
        if mode == "shared" then
            money, how = allLoot, (#others == 1) and "everything you both stole" or "everything you all stole"
        elseif mode == "split" then
            money = math.floor(allLoot / (#others + 1))
            how = (#others == 1) and "half of what you both stole" or "an equal share of what you all stole"
        end
        row("Your shop money", tostring(money), blank(), "<span" .. SUB .. ">" .. how .. "</span>")
    end
    local complete = true
    for _, o in ipairs(others) do
        if o.p == nil then
            local note = o.left and (esc(o.name) .. " left before the mission ended.")
                or (waited and ("No stats from " .. esc(o.name) .. ".") or ("Waiting for " .. esc(o.name) .. "'s stats..."))
            row(note, "", blank(), "", SUB)
            if not o.left then complete = false end
        end
    end
    local head = ""
    for _, o in ipairs(others) do head = head .. "<td" .. VAL .. ">" .. esc(o.name) .. "</td>" end
    local h = '<stat_header>Mission Stats</stat_header><stat_table style="font-size: 16pt;"><thead><tr><td></td><td' .. VAL
        .. ">You</td>" .. head .. "<td" .. VAL .. ">Together</td></tr></thead><tbody>"
        .. table.concat(rows) .. "</tbody></stat_table>"

    -- this player's campaign (the host's without the stand-ins)
    h = h .. '<stat_header style="margin-top: 14dp;">Campaign Stats</stat_header><stat_table style="font-size: 16pt;"><tbody>'
        .. "<tr><td>Campaign Time</td><td>" .. hms(me.ctime) .. "</td></tr>"
        .. "<tr><td>Campaign Loot</td><td>" .. tostring(n(me, "cloot")) .. "</td></tr>"
        .. "<tr><td>Campaign Damage Dealt</td><td>" .. tostring(n(me, "cdd")) .. "</td></tr>"
        .. "<tr><td>Campaign Damage Taken</td><td>" .. tostring(n(me, "cdt")) .. "</td></tr>"
        .. "</tbody></stat_table>"
    return h, complete
end

-- (Re)draw the page from the state file; only when something changed (new text blinks for a frame).
function tfcoop.stats_render(doc, waited)
    local st = tfcoop.read_state()
    if st == nil or st.role == nil or st.role == 0 then
        return true
    end
    local box = doc:QuerySelector("objectives")
    if box == nil then
        return true
    end
    local rml, complete = tfcoop.stats_rml(st, waited)
    if rml == nil then
        return false
    end
    if rml ~= tfcoop.stats_last or box:QuerySelector("#tfc_stats") == nil then
        tfcoop.stats_last = rml
        box.inner_rml = '<tfc_stats id="tfc_stats" style="display: block;">' .. rml .. '</tfc_stats>'
    end
    return complete
end

-- A tick on the stats page (kex.animate -> animationend, as on the shop page) until the partner's numbers
-- are in, about 20 seconds at most.
function tfcoop.stats_attach(doc)
    tfcoop.stats_doc = doc
    tfcoop.stats_ticks = 0
    tfcoop.stats_last = nil
    local done = tfcoop.stats_render(doc, false)
    if done then
        return
    end
    local el = doc:GetElementById("tfc_stats_poll")
    if el == nil then
        el = doc:AppendChild(doc:CreateElement("tfc_poll"))
        el.id = "tfc_stats_poll"
        el:SetAttribute("style", "display: block; position: absolute; left: 0dp; top: 0dp; width: 1dp; height: 1dp; opacity: 1;")
        el:SetAttribute("onanimationend", "tfcoop.stats_tick(element)")
    end
    tfcoop.stats_flip = not tfcoop.stats_flip
    pcall(kex.animate, el, "opacity", tfcoop.stats_flip and "0.99" or "1", 0.25)
end

function tfcoop.stats_tick(el)
    tfcoop.stats_ticks = (tfcoop.stats_ticks or 0) + 1
    local waited = tfcoop.stats_ticks >= 80
    local ok, done = pcall(tfcoop.stats_render, tfcoop.stats_doc, waited)
    if (ok and done) or waited then
        return
    end
    tfcoop.stats_flip = not tfcoop.stats_flip
    pcall(kex.animate, el, "opacity", tfcoop.stats_flip and "0.99" or "1", 0.25)
end

if thief ~= nil and thief.refresh_stats ~= nil and not tfcoop.stats_wrapped then
    tfcoop.stats_wrapped = true
    -- the debrief (and the stats page): read this player's stats now, so the partner gets them even if
    -- nobody opens View Stats
    local orig_objectives = thief.refresh_objectives
    thief.refresh_objectives = function(...)
        local r = orig_objectives(...)
        local st = tfcoop.read_state()
        if st ~= nil and st.role ~= nil and st.role ~= 0 and tfcoop.find_doc("loading_window.post") ~= nil then
            kex.execute("tfcoop_stats")
        end
        return r
    end
    local orig_stats = thief.refresh_stats
    thief.refresh_stats = function(...)
        local r = orig_stats(...)
        local st = tfcoop.read_state()
        if st ~= nil and st.role ~= nil and st.role ~= 0 then
            kex.execute("tfcoop_stats")
            local doc = tfcoop.find_doc("stat_table")
            if doc ~= nil then
                local ok, err = pcall(tfcoop.stats_attach, doc)
                if not ok then
                    kex.execute("tfcoop_log stats page: " .. string.gsub(tostring(err), '"', "'"))
                end
            end
        end
        return r
    end
end

-- v18: Steam invites. The proxy writes tfengine/tfcoop/invite.lua when this copy was started for an invite
-- ("+connect_lobby") or an invite / "Join Game" arrives while it runs; the main menu opens the Co-op page,
-- which joins. A tick on the main menu (kex.animate -> animationend) looks once a second.
function tfcoop.invite_check()
    tfc_invite = nil
    local ok = pcall(dofile, "tfengine/tfcoop/invite.lua")
    if not ok or tfc_invite == nil or tfc_invite.seq == nil then
        return
    end
    if tfc_invite.seq <= (tfcoop.invite_seen or 0) then
        return
    end
    tfcoop.invite_seen = tfc_invite.seq
    tfcoop.invite_pending = tfc_invite.lobby
    kex.execute("tfcoop_log main menu: Steam invite " .. tostring(tfc_invite.lobby) .. ", opening the Co-op page")
    kex.push_menu("coop.rml")
end

-- Test only (coop_run campA=<name>): this copy loads that campaign from the main menu, as the host of a fan mission test
-- (a Workshop one can't load at start-up: Steam hasn't said where it is yet). Tried every second until the game has it.
function tfcoop.test_campaign_tick()
    if tfcoop.test_campaign == nil then
        local cur, test = tfcoop.fm_current()
        if cur == nil then
            return   -- the proxy's commands aren't there yet
        end
        tfcoop.test_campaign = test or ""
        tfcoop.test_tries = 0
    end
    if tfcoop.test_campaign == "" then
        return
    end
    if tfcoop.fm_same(tfcoop.fm_current(), tfcoop.test_campaign) then
        kex.execute("tfcoop_log menu: test - the campaign " .. tfcoop.test_campaign .. " loaded (try " .. tfcoop.test_tries .. ")")
        tfcoop.test_campaign = ""
        kex.execute("tfcoop_menureload")
    elseif tfcoop.test_tries < 30 then
        tfcoop.test_tries = tfcoop.test_tries + 1
        kex.execute("mod_fm_list")
        thief.select_campaign(tfcoop.test_campaign)
        thief.load_campaign()
    end
end

-- 0.23.0: back after a restart for a host's plugins (tfc_plugget.c): the main menu opens the Co-op page and joins that
-- game again, as for a Steam invite (tfengine/tfcoop/rejoin.lua, written once at start-up)
-- This copy's own pending rejoin, asked of its own co-op DLL (tfcoop_rejoinget answers in rejoin.lua with our nonce: two
-- copies of the game sharing a folder each hear only their own). Returns target, seq; nil while there is none, or before
-- co-op's commands exist (they come about two seconds after the menu: a Co-op page pushed earlier never showed, run pl1).
tfcoop.rejoin_nonce = tfcoop.rejoin_nonce or 0
function tfcoop.rejoin_pending()
    tfcoop.rejoin_nonce = tfcoop.rejoin_nonce + 1
    local nonce = tostring(tfcoop.rejoin_nonce) .. "x" .. tostring(math.random(100000, 999999))
    tfc_rejoin = nil
    pcall(kex.execute, "tfcoop_rejoinget " .. nonce)
    pcall(dofile, "tfengine/tfcoop/rejoin.lua")
    local r = tfc_rejoin
    if type(r) ~= "table" or r.nonce ~= nonce or r.target == nil or r.target == "" then
        return nil
    end
    return r.target, r.seq
end
function tfcoop.rejoin_check()
    local target, seq = tfcoop.rejoin_pending()
    if target == nil or (seq or 0) <= (tfcoop.rejoin_seen or 0) then
        return
    end
    tfcoop.rejoin_seen = seq
    tfcoop.invite_pending = target
    kex.execute("tfcoop_rejoined")
    kex.execute("tfcoop_log main menu: back after the restart for the host's plugins, joining " .. tostring(target))
    kex.push_menu("coop.rml")
end

function tfcoop.invite_tick(el)
    pcall(tfcoop.invite_check)
    pcall(tfcoop.rejoin_check)
    if not tfcoop.mods_checked then   -- after a crash or quit while switched: the proxy's commands come a moment after the menu
        pcall(tfcoop.mods_restore_idle)
    end
    pcall(tfcoop.test_campaign_tick)
    tfcoop.invite_flip = not tfcoop.invite_flip
    pcall(kex.animate, el, "opacity", tfcoop.invite_flip and "0.99" or "1", 1.0)
end

if main ~= nil and main.on_load ~= nil and main.tfcoop_wrapped == nil then
    main.tfcoop_wrapped = true
    local orig_on_load = main.on_load

    main.on_load = function(doc)
        orig_on_load(doc)

        -- The Co-op button: Taffer's Engine 1.9.0 puts it in after Load Game (tfcoop's tfengine/menu_entries.json).

        -- v18: look for Steam invites while the main menu is up
        local poll = doc:AppendChild(doc:CreateElement("tfc_poll"))
        poll.id = "tfc_invite_poll"
        poll:SetAttribute("style", "display: block; position: absolute; left: 0dp; top: 0dp; width: 1dp; height: 1dp; opacity: 1;")
        poll:SetAttribute("onanimationend", "tfcoop.invite_tick(element)")
        pcall(kex.animate, poll, "opacity", "0.99", 1.0)

    end

    -- Back from a co-op mission's debrief (client): straight to the Co-op page. on_show, not on_load: during
    -- on_load the main menu isn't on the stack yet and the page would end up underneath it (run c19).
    local orig_on_show = main.on_show
    main.on_show = function(doc)
        if orig_on_show ~= nil then
            orig_on_show(doc)
        end
        if tfcoop.watching_end then   -- back from the campaign ending's credits
            tfcoop.watching_end = nil
            kex.execute("tfcoop_log menu: back from the campaign ending")
            kex.execute("tfcoop_where 0")
        end
        if tfcoop.reopen_page then
            tfcoop.reopen_page = nil
            kex.push_menu("coop.rml")
        else   -- the host's mods were only for co-op: the player's own back (also after a crash: no page key yet)
            pcall(tfcoop.mods_restore_idle)
        end
    end
end

-- v42: a player asks to join the host's running mission (lateJoin "ask" in the Settings). The host answers in the
-- game menu: opening it (objectives or map) shows dialog_coop_join.rml, once per request. Let them in: the proxy
-- pauses the mission, saves it and loads it for both (tfcoop_joinanswer). No answer in a minute counts as no.
function tfcoop.join_check()
    local st = tfcoop.read_state()
    if st == nil or st.role ~= 1 or st.joinask == nil or st.joinask == 0 or tfcoop.join_seen == st.joinask then
        return
    end
    tfcoop.join_seen = st.joinask
    tfcoop.join_name = partner_name(st)
    kex.open_dialog("dialog_coop_join.rml")
end

function tfcoop.fill_join(doc)
    local el = doc:GetElementById("coop_join_text")
    if el ~= nil then
        local who = tostring(tfcoop.join_name or "A player")
        who = string.upper(string.sub(who, 1, 1)) .. string.sub(who, 2)   -- "the other player" starts the sentence
        el.inner_rml = who .. " wants to join your mission. If you accept, "
            .. "your game saves the mission and loads it again for everyone, which takes a few seconds."
    end
end

function tfcoop.join_answer(yes)
    kex.execute("tfcoop_joinanswer " .. (yes == 1 and "1" or "0"))
    kex.close_dialog()
    if gscript ~= nil and gscript.pop_or_continue ~= nil then
        pcall(gscript.pop_or_continue)   -- back to the mission, as Continue does (the menu was opened to answer)
    end
end

if thief ~= nil and thief.refresh_objectives ~= nil and not tfcoop.join_wrapped then
    tfcoop.join_wrapped = true
    local orig_goals = thief.refresh_objectives
    thief.refresh_objectives = function(...)
        local r = orig_goals(...)
        if kex.get_document_path() == "menu/sim_goals.rml" then
            local ok, err = pcall(tfcoop.join_check)
            if not ok then
                kex.execute("tfcoop_log join ask: " .. string.gsub(tostring(err), '"', "'"))
            end
        end
        return r
    end
    if thief.map_refresh ~= nil then
        local orig_map = thief.map_refresh
        thief.map_refresh = function(...)
            local r = orig_map(...)
            if kex.get_document_path() == "menu/sim_map.rml" then
                pcall(tfcoop.join_check)
            end
            return r
        end
    end
end
