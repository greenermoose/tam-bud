-- components.json: each component's version in one Tamlinux version, and what
-- the version notes said about it, newest first. The dock's version panel reads
-- it from share/tamlinux.
local json = require("tam.json")
local M = {}

-- Notes for earlier versions read as records of the work.
local OLDEST = { 0, 8, 10 }

-- The panel lists the first ones in this order. The rest are under More
-- programs. repo is the pinned clone, where its name is not the component's.
local LISTED = {
    { name = "tam-pane", about = "A tiling Wayland compositor that manages windows, workspaces, displays and keyboard shortcuts." },
    { name = "tam-twig", about = "The dock, its panels and menus, and the session." },
    { name = "tam-lets", about = "The dock's applets, such as weather, tides and agents." },
    { name = "tam-atom", about = "The graphical widget toolkit that Tamlinux apps and the dock are built with." },
    { name = "tam-stem", about = "Settings, themes and the commands beneath the desktop." },
    { name = "tam", repo = "tam-bud", about = "The tam command: help, and Grow, which installs Tamlinux." },
    { name = "tam knowledge", repo = "tam-alot", about = "The Guide and the reference pages that tam shows." },
    { name = "libtam", about = "The library that every Tamlinux program shares." },
    { name = "tam-balm", about = "The desktop for a text console." },
    { name = "tam-last", about = "The terminal." },
}
local MORE = {
    { name = "tam-clam", about = "The Tamlinux command shell." },
    { name = "tam-clif", about = "Terminal e-mail client." },
    { name = "tam-dump", about = "Binary, ELF, and core dump inspector." },
    { name = "tam-edit", about = "Terminal text editor." },
    { name = "tam-file", about = "Terminal file manager." },
    { name = "tam-glot", about = "Converts DOCX, PDF, PPT, and PPTX documents." },
    { name = "tam-grid", about = "Terminal spreadsheet and tabular data tool." },
    { name = "tam-hide", about = "Screen locker and workstation privacy." },
    { name = "tam-keys", about = "Graphical keybinding explorer and macro manager." },
    { name = "tam-knox", about = "Terminal multi-repository Git workbench and file viewer." },
    { name = "tam-math", about = "Calculator with simple, scientific, and programmer modes." },
    { name = "tam-moon", about = "JIT compiler and runtime for Lua 5.5." },
    { name = "tam-ring", about = "Authorization and credential hub." },
    { name = "tam-taos", about = "Graphical PDF viewer and editor." },
    { name = "tam-view", about = "Terminal text and document viewer." },
}

local function parts(version)
    local a, b, c = version:match("^(%d+)%.(%d+)%.(%d+)$")
    return a and { tonumber(a), tonumber(b), tonumber(c) }
end

local function older(x, y)
    for i = 1, 3 do
        if x[i] ~= y[i] then return x[i] < y[i] end
    end
    return false
end

-- The versions in notes from OLDEST through version, newest first.
local function releases(notes, version)
    local last, out = assert(parts(version), "unexpected Tamlinux version: " .. version), {}
    for name, text in pairs(notes) do
        local number = parts(name)
        if number and not older(last, number) and not older(number, OLDEST) then
            out[#out + 1] = { version = name, number = number, text = text }
        end
    end
    table.sort(out, function(x, y) return older(y.number, x.number) end)
    return out
end

-- Each "- " item of a notes file on one line.
local function items_of(text)
    local items, open = {}, false
    for line in (text .. "\n"):gmatch("(.-)\n") do
        local first, more = line:match("^%- (.+)$"), line:match("^%s+(%S.*)$")
        if first then
            items[#items + 1] = first
        elseif open and more then
            items[#items] = items[#items] .. " " .. more
        end
        open = first ~= nil or open and more ~= nil
    end
    for i, item in ipairs(items) do items[i] = item:gsub("%s+", " "):gsub(" $", "") end
    return items
end

-- "tam-edit 1.5.2 and tam-clam 0.5.3" is about two; other words are about none.
local function subjects(head, known)
    local found = {}
    for part in (head:gsub("%b()", ""):gsub(" and ", ", ") .. ","):gmatch("%s*([^,]-)%s*,") do
        local name, number = part:match("^(.-)%s+([%d.]+%d)$")
        name = name or part
        if name ~= "" then
            if not known[name] then return {} end
            found[#found + 1] = { item = known[name], version = number or "" }
        end
    end
    return found
end

-- versions maps a repository to its version. One that is not there is left out.
-- notes maps a Tamlinux version to the text of its notes/tamlinux-VERSION.txt.
function M.document(version, versions, notes)
    local all = { name = "Tamlinux", version = version, about = "", more = false, changed = false, notes = {} }
    local list, known = { all }, {}
    local function add(name, repo, about, more)
        if not versions[repo] then return end
        known[name] = { name = name, version = versions[repo], about = about, more = more, changed = false, notes = {} }
        list[#list + 1] = known[name]
    end
    for _, item in ipairs(LISTED) do add(item.name, item.repo or item.name, item.about, false) end
    for _, item in ipairs(MORE) do add(item.name, item.repo or item.name, item.about, true) end
    for _, release in ipairs(releases(notes, version)) do
        for _, text in ipairs(items_of(release.text)) do
            local head, rest = text:match("^([^:]+): (.+)$")
            if head ~= "Delivery" then
                local about = head and subjects(head, known) or {}
                if #about == 0 then
                    about, rest = { { item = all, version = "" } }, text
                elseif not rest:find("^tam%-") then
                    rest = rest:gsub("^%l", string.upper)
                end
                for _, subject in ipairs(about) do
                    local list_of = subject.item.notes
                    list_of[#list_of + 1] = { release = release.version, version = subject.version, text = rest }
                    if release.version == version then subject.item.changed = true end
                end
            end
        end
    end
    for _, item in ipairs(list) do json.array(item.notes) end
    return { version = version, components = json.array(list) }
end

-- One component on a line, the same bytes for the same input.
function M.encode(document)
    local lines = {}
    for i, item in ipairs(document.components) do lines[i] = json.encode(item, { sort_keys = true }) end
    return ('{ "version": %s, "components": [\n%s\n] }\n'):format(json.encode(document.version), table.concat(lines, ",\n"))
end

-- What is wrong with an installed file, as a list.
function M.problems(text, version)
    local ok, data = pcall(json.decode, text)
    if not ok or type(data) ~= "table" or type(data.components) ~= "table" then
        return { "component list is not readable" }
    end
    if data.version ~= version then
        return { ("component list is for %s, expected %s"):format(tostring(data.version), version) }
    end
    if #data.components < 2 then return { "component list is empty" } end
    for _, item in ipairs(data.components) do
        if type(item) ~= "table" or type(item.name) ~= "string" or type(item.version) ~= "string"
            or item.version == "" then
            return { "component list has an entry without a name or version" }
        end
    end
    return {}
end

return M
