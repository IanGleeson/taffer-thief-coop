-- Taffer's Co-op: menu hook.
-- base.kpf's menu/lua/modscript.lua is empty ("Mods can override this file"); the co-op proxy (dxgi.dll)
-- mounts <game>\local so this copy replaces it. main.rml, main_extras.rml and tpl_dialog.rml load it,
-- so everything here must cope with running many times.

-- Shared state, kept across documents (Lua globals persist between pages).
tfcoop = tfcoop or { state = nil, seen_cmd = nil, wrapped = false }

-- Read the proxy's state file for this menu session. Returns the table or nil.
function tfcoop.read_state()
    if tfcoop.key == nil then
        return nil
    end
    tfc_state = nil
    local ok = pcall(dofile, "local/tfcoop/state_" .. tfcoop.key .. ".lua")
    if ok and tfc_state ~= nil then
        tfcoop.state = tfc_state
    end
    return tfcoop.state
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

-- The host picks a save or a mission with the game's own screens. While hosting with a partner,
-- loading or starting goes to the partner first; both copies load once the partner is ready
-- (coop.lua runs the command when the proxy reports it).
function tfcoop.host_start(spec, describe, slot)
    local st = tfcoop.state
    if st.players == nil or st.players < 2 then
        tfcoop.refuse("The other player hasn't joined the game session yet. Try again in a moment.")
        return
    end
    tfcoop.notice = nil
    tfcoop.starting = describe
    -- name the save for both pages (the Co-op page reads the game's save list)
    tfcoop.chosen_slot = slot
    if slot ~= nil and coop ~= nil and coop.slot_info ~= nil then
        local info = coop.slot_info(slot)
        if info ~= nil then
            kex.execute("tfcoop_info " .. info)
        end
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

-- The waiting dialog (dialog_coop_wait.rml) on the client's own shop screen.
function tfcoop.fill_wait(doc)
    local st = tfcoop.read_state()
    local host = (st ~= nil and st.peername ~= nil and st.peername ~= "") and st.peername or "The host"
    local el = doc:GetElementById("coop_wait_text")
    if el ~= nil then
        el.inner_rml = host .. " is still getting ready. Your mission starts as soon as theirs does."
    end
end

function tfcoop.wait_tick(ele)
    if ele:IsClassSet("a") then
        ele:SetClass("a", false)
        ele:SetClass("b", true)
    else
        ele:SetClass("b", false)
        ele:SetClass("a", true)
    end
    local on, st = tfcoop.in_session()
    if not on then   -- the host left: stay on the shop screen (Play now starts a mission alone)
        kex.close_dialog()
        tfcoop.refuse("The host left the co-op session.")
    elseif st.kitready or st.savewaiting then
        kex.close_dialog()
        thief.loadout_play()
    end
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

    -- Host at the menu: loading goes to the partner first (host_start). During a co-op mission nobody
    -- loads: the partner's copy wouldn't follow. The client plays what the host chooses (the Co-op page
    -- loads it with tfcoop.orig_load, bypassing this).
    thief.load_game = function(slot)
        local on, st = tfcoop.in_session()
        if on then
            if st.role == 1 and st.ingame ~= true then
                tfcoop.host_start("save:" .. tostring(slot), "save", slot)
            elseif st.ingame == true then
                tfcoop.refuse("Loading isn't possible during a co-op mission.")
            else
                tfcoop.refuse("In a co-op session the host chooses what to play. Leave the session on the Co-op page to load your own saves.")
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
            if st.role == 1 and st.ingame ~= true then
                if st.players == nil or st.players < 2 then
                    tfcoop.refuse("The other player hasn't joined the game session yet. Try again in a moment.")
                    return
                end
                -- the mission script names it when it begins; the picture is the relay save (slot 21)
                tfcoop.chosen_slot = 21
                kex.execute("tfcoop_info A new mission")
                kex.execute("tfcoop_start fresh")
                return tfcoop.orig_start(mission, diff, loot)
            end
            tfcoop.refuse("In a co-op session the host chooses what to play.")
            return
        end
        return tfcoop.orig_start(mission, diff, loot)
    end

    -- Client, on the debrief. After a completed mission Continue goes on as usual, to the client's own
    -- briefing and shop (its own gold and gear); Play there loads the host's mission (loadout_play below).
    -- After a failed mission the host decides what comes next: the game ignores loads from a debrief (run
    -- c18), so Continue ends the campaign like End Game does and the Co-op page loads the host's choice.
    -- End Game on the client's own shop screen also lands on the Co-op page (reopen_page).
    tfcoop.orig_continue = thief.continue
    thief.continue = function(...)
        local on, st = tfcoop.in_session()
        if on and st.role == 2 and st.ingame ~= true then
            tfcoop.reopen_page = true
            if st.hostend == 2 then
                kex.execute("tfcoop_log menu: the client goes on to its own briefing and shop")
                return tfcoop.orig_continue(...)
            end
            thief.end_game()
            return
        end
        return tfcoop.orig_continue(...)
    end

    -- Client, Play on its own shop screen: this mission start is only for the shop (the "shop run"). The
    -- proxy takes the gear the client ended up with and loads the host's mission instead. Until the host's
    -- mission has arrived, a small dialog waits and then starts by itself.
    tfcoop.orig_play = thief.loadout_play
    thief.loadout_play = function(...)
        local on, st = tfcoop.in_session()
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
        return tfcoop.orig_save(slot, name)
    end
end

-- Main menu: add "Co-op" below Load Game.
if main ~= nil and main.on_load ~= nil and main.tfcoop_wrapped == nil then
    main.tfcoop_wrapped = true
    local orig_on_load = main.on_load

    main.on_load = function(doc)
        orig_on_load(doc)

        local items = doc:QuerySelector("main_items")
        if items == nil then
            return
        end

        -- Insert before the Options link (the one after Load Game).
        local before = nil
        local links = doc:QuerySelectorAll("main_link")
        for i = 1, #links do
            local click = links[i].attributes.onclick
            if click ~= nil and string.find(click, "push_options_menu", 1, true) then
                before = links[i]
                break
            end
        end

        -- CreateElement returns an owning pointer; the element itself is what InsertBefore returns.
        local ptr = doc:CreateElement("main_link")
        local link
        if before ~= nil then
            link = items:InsertBefore(ptr, before)
        else
            link = items:AppendChild(ptr)
        end
        link.inner_rml = "<span>Co-op</span>"
        link:SetAttribute("onclick", "kex.push_menu('coop.rml')")

    end

    -- Back from a co-op mission's debrief (client): straight to the Co-op page. on_show, not on_load: during
    -- on_load the main menu isn't on the stack yet and the page would end up underneath it (run c19).
    local orig_on_show = main.on_show
    main.on_show = function(doc)
        if orig_on_show ~= nil then
            orig_on_show(doc)
        end
        if tfcoop.reopen_page then
            tfcoop.reopen_page = nil
            kex.push_menu("coop.rml")
        end
    end
end
