-- Taffer's Engine: the settings page (tfe_settings.rml). dxgi.dll writes the values and which of its features are in
-- to <game>\tfengine\state.lua (dofile reads from the game folder); a change goes back as "tfe_set key=value" on the Kex
-- console, which writes tfengine.txt and applies it at once. The page keeps its own copy and redraws from it.
tfe = tfe or {}
tfe.tab = tfe.tab or "shop"
tfe.focus_key = nil
tfe.shown = {}

local TABS = { "shop", "engine" }

local TYPES = {
    arrows = "Arrows", throwables = "Bombs and Thrown Tools", potions = "Potions", tools = "Tools",
    maps = "Maps and Notes", other = "Everything Else",
}
local PLACE = { "1st", "2nd", "3rd", "4th", "5th", "6th" }

local HELP = {
    shopBoxes = "Shows saved gold and the fence's cuts (Taffer's Economy) in boxes beside Cash, instead of as lines in your starting gear.",
    shopRibbon = "Puts a purple ribbon on Black Market offers, in the wares and in what you have bought.",
    shopSort = "Sorts the shop's lists by type, then by when the campaign first offers each item. Off keeps the game's own order.",
    order = "Where this type comes in the shop's lists. Left moves it up, right moves it down.",
    order_off = "Where this type comes in the shop's lists. Turn on Sort the lists to change it.",
    pictures = "Extras > Mods shows the picture of each mod in the mods folder. Off: this game version moved the code it needs.",
    overlay = "Removing one script overlay item (a mod's HUD icon) no longer blanks or swaps another's picture. Off: this game version moved the code it needs.",
    icons = "Shop rows scrolled into view with the mouse wheel get their item pictures. Off: this game version moved the code it needs.",
    lists = "Lets the shop's lists be sorted and lets this mod's shop page mark rows. Off: this game version moved the code it needs.",
    menu = "Loads this mod's menu pages (this page, the shop page) while it is on in Extras > Mods.",
    cmds = "Lets this page change the settings. Off: the game's console wasn't found.",
}

local function esc(s)
    s = tostring(s or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    s = string.gsub(s, "\"", "&quot;")
    return s
end

local function read_state()
    tfengine = nil
    local ok = pcall(dofile, "tfengine/state.lua")
    if ok and type(tfengine) == "table" then
        return tfengine
    end
    return nil
end

local function order_list(st)
    local list = {}
    for name in string.gmatch(tostring(st.shopOrder or ""), "[^,%s]+") do
        if TYPES[name] ~= nil then list[#list + 1] = name end
    end
    for _, name in ipairs({ "arrows", "throwables", "potions", "tools", "maps", "other" }) do
        local seen = false
        for _, n in ipairs(list) do if n == name then seen = true end end
        if not seen then list[#list + 1] = name end
    end
    return list
end

local function set_html(doc, id, html)
    if tfe.shown[id] == html then return false end
    local el = doc:GetElementById(id)
    if el == nil then return false end
    el.inner_rml = html
    tfe.shown[id] = html
    return true
end

-- one row: label, then the value between arrows (changeable) or alone (read-only, "off")
local function row(key, label, value, changeable)
    -- (RmlUi drops bare text in a flex box: every piece of text has its own element)
    local inner = '<tfe_slabel>' .. esc(label) .. '</tfe_slabel><tfe_sval>'
    if changeable then
        inner = inner .. '<tfe_arr>‹</tfe_arr><tfe_svtext>' .. esc(value) .. '</tfe_svtext><tfe_arr>›</tfe_arr>'
    else
        inner = inner .. '<tfe_arr></tfe_arr><tfe_svtext>' .. esc(value) .. '</tfe_svtext><tfe_arr></tfe_arr>'
    end
    inner = inner .. '</tfe_sval>'
    local cls = changeable and "" or ' class="off"'
    local click = changeable and (' onclick="tfe.cycle(\'' .. key .. '\', 1)"') or ""
    return '<tfe_srow id="tfe_row_' .. key .. '"' .. cls .. ' onfocus="tfe.set_focus(\'' .. key .. '\')"' .. click .. '>' .. inner .. '</tfe_srow>'
end

local function onoff(v) return (v == 1 or v == true) and "On" or "Off" end

function tfe.render()
    local doc = tfe.doc
    if doc == nil then return end
    for _, t in ipairs(TABS) do
        local el = doc:GetElementById("tfe_tab_" .. t)
        if el ~= nil then el:SetClass("on", t == tfe.tab) end
    end
    local st = tfe.st
    local rows, help
    if st == nil then
        rows = '<tfe_sethead>Taffer\'s Engine</tfe_sethead>'
            .. '<tfe_note>The engine part of Taffer\'s Engine (dxgi.dll in the game folder, version 52 or later) isn\'t running, so these settings can\'t be shown or changed.</tfe_note>'
        help = ""
    elseif tfe.tab == "shop" then
        local can = st.feat ~= nil and st.feat.cmds and st.feat.lists
        rows = '<tfe_sethead>The shop page</tfe_sethead>'
            .. row("shopBoxes", "Info boxes beside Cash", onoff(st.shopBoxes), can)
            .. row("shopRibbon", "Black Market ribbon", onoff(st.shopRibbon), can)
            .. '<tfe_sethead>Sorting</tfe_sethead>'
            .. row("shopSort", "Sort the lists", onoff(st.shopSort), can)
        for i, name in ipairs(order_list(st)) do
            rows = rows .. row("ord_" .. name, TYPES[name], PLACE[i], can and st.shopSort == 1)
        end
        local key = tfe.focus_key
        if key ~= nil and string.sub(key, 1, 4) == "ord_" then key = (st.shopSort == 1) and "order" or "order_off" end
        help = HELP[key] or "Select a setting to change it. The shop shows a change the next time it opens."
        if st.feat == nil or not st.feat.lists then
            help = "This game version moved code the shop settings rely on, so they can't be changed until Taffer's Engine is updated."
        elseif not st.feat.cmds then
            help = "The game's console wasn't found, so this page can't change the settings."
        elseif st.unsaved then
            help = "The last change counts until you quit, but it couldn't be saved to the settings file."
        end
    else
        local f = st.feat or {}
        local function on(v) return v and "On" or "Off" end
        rows = '<tfe_sethead>What dxgi.dll version ' .. esc(st.version) .. ' does in this game</tfe_sethead>'
            .. row("pictures", "Mods page pictures", on(f.pictures), false)
            .. row("overlay", "Overlay picture fix", on(f.overlay), false)
            .. row("icons", "Shop icons after a scroll", on(f.icons), false)
            .. row("lists", "Shop lists", on(f.lists), false)
            .. row("menu", "Menu pages", on(f.menu), false)
            .. row("cmds", "Settings page", on(f.cmds), false)
            .. row("file", "Settings file", "tfengine.txt", false)
        if tfe.focus_key == "file" then
            help = esc(st.file)
        else
            help = esc(HELP[tfe.focus_key] or "")
        end
        set_html(doc, "tfe_setrows", rows)
        set_html(doc, "tfe_sethelp", help)
        return
    end
    if set_html(doc, "tfe_setrows", rows) and tfe.focus_key ~= nil then
        local el = doc:GetElementById("tfe_row_" .. tfe.focus_key)
        if el ~= nil then el:Focus() end
    end
    set_html(doc, "tfe_sethelp", esc(help))
end

local function focus_first()
    local doc = tfe.doc
    local rows = doc and doc:GetElementById("tfe_setrows")
    if rows == nil then return end
    local el = rows.first_child
    while el ~= nil and el.tag_name ~= "tfe_srow" do el = el.next_sibling end
    if el ~= nil then el:Focus() end
end

function tfe.on_load(doc)
    tfe.doc = doc
end

function tfe.on_show(doc)
    tfe.doc = doc
    tfe.shown = {}
    tfe.st = read_state()
    tfe.focus_key = nil
    tfe.render()
    focus_first()
end

function tfe.set_focus(key)
    if tfe.focus_key ~= key then
        tfe.focus_key = key
        tfe.render()
    end
end

function tfe.set_tab(tab)
    tfe.tab = tab
    tfe.focus_key = nil
    tfe.render()
    focus_first()
end

function tfe.cycle(key, dir)
    local st = tfe.st
    if st == nil or st.feat == nil or not st.feat.cmds or not st.feat.lists then return end
    if key == "shopBoxes" or key == "shopRibbon" or key == "shopSort" then
        local v = (st[key] == 1) and 0 or 1
        st[key] = v
        kex.execute("tfe_set " .. key .. "=" .. tostring(v))
    elseif string.sub(key, 1, 4) == "ord_" then
        if st.shopSort ~= 1 then return end
        local name = string.sub(key, 5)
        local list = order_list(st)
        local at = 0
        for i, n in ipairs(list) do if n == name then at = i end end
        local to = at + (dir or 1)
        if at == 0 or to < 1 or to > #list then return end
        list[at], list[to] = list[to], list[at]
        st.shopOrder = table.concat(list, ",")
        kex.execute("tfe_set shopOrder=" .. st.shopOrder)
    else
        return
    end
    thief.sfx_play("tick2")
    tfe.render()
end

function tfe.on_keydown(ev)
    local key = ev.parameters["key_identifier"]
    local K = rmlui.key_identifier
    if key == K["PRIOR"] or key == K["JOY_LEFTSHOULDER"] or key == K["NEXT"] or key == K["JOY_RIGHTSHOULDER"] then
        local d = (key == K["PRIOR"] or key == K["JOY_LEFTSHOULDER"]) and -1 or 1
        local at = 1
        for i, t in ipairs(TABS) do if t == tfe.tab then at = i end end
        tfe.set_tab(TABS[((at - 1 + d) % #TABS) + 1])
    elseif (key == K["LEFT"] or key == K["RIGHT"]) and tfe.focus_key ~= nil then
        tfe.cycle(tfe.focus_key, key == K["LEFT"] and -1 or 1)
    end
end
