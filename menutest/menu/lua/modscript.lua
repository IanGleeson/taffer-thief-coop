-- Co-op step 0 test: does res\menu\lua\modscript.lua replace base.kpf's empty copy?
-- main.rml loads lua/main.lua first, then this file, so main.on_load can be wrapped here.
-- main_extras.rml and tpl_dialog.rml load this file too: they have no `main` table.

if main ~= nil and main.on_load ~= nil and main.tfc_wrapped == nil then
    main.tfc_wrapped = true
    local orig_on_load = main.on_load

    main.on_load = function(doc)
        orig_on_load(doc)

        local items = doc:QuerySelector("main_items")
        if items == nil then
            return
        end

        -- CreateElement returns an owning pointer; the usable element is what
        -- InsertBefore/AppendChild return.
        local ptr = doc:CreateElement("main_link")
        local links = doc:QuerySelectorAll("main_link")
        local link
        if #links > 0 then
            link = items:InsertBefore(ptr, links[#links])   -- just above Quit
        else
            link = items:AppendChild(ptr)
        end
        link.inner_rml = "<span>CO-OP TEST</span>"
        link:SetAttribute("onclick", "kex.push_menu('tfc_test.rml')")
    end
end
