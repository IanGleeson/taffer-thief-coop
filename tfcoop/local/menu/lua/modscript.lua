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
function tfcoop.host_start(spec, describe)
    local st = tfcoop.state
    if st.players == nil or st.players < 2 then
        tfcoop.notice = "The other player hasn't joined the game session yet. Try again in a moment."
        tfcoop.back_to_page()
        return
    end
    tfcoop.notice = nil
    tfcoop.starting = describe
    kex.execute("tfcoop_start " .. spec)
    tfcoop.back_to_page()
end

if not tfcoop.wrapped and thief ~= nil then
    tfcoop.wrapped = true
    tfcoop.orig_load = thief.load_game
    tfcoop.orig_start = thief.start_game
    tfcoop.orig_save = thief.save_game

    -- During a co-op mission a load would only happen on this copy (the partner's menu isn't
    -- listening then), so it is refused until loading together mid-mission is supported.
    thief.load_game = function(slot)
        if tfcoop.hosting_with_partner() then
            if tfcoop.state.ingame ~= true then
                tfcoop.host_start("save:" .. tostring(slot), "save")
            end
            return
        end
        return tfcoop.orig_load(slot)
    end

    thief.start_game = function(mission, diff, loot)
        if tfcoop.hosting_with_partner() then
            if tfcoop.state.ingame ~= true then
                tfcoop.host_start("mission:" .. tostring(mission) .. ":" .. tostring(diff) .. ":" .. tostring(tonumber(loot) or 0), "mission")
            end
            return
        end
        return tfcoop.orig_start(mission, diff, loot)
    end

    -- In a co-op session only the host saves. The client's copy of the mission came from the host's
    -- save and would drift from it.
    thief.save_game = function(slot, name)
        local st = tfcoop.read_state()
        if st ~= nil and st.role == 2 and st.peer then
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
end
