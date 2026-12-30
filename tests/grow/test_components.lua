local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local json = require("tam.json")
local build = require("tam_grow.build")
local components = require("tam_grow.components")
local S = T.suite("Grow component list")

local NOTES = {
    ["0.9.4"] = "Tamlinux 0.9.4 version notes\n\n- tam-pane 0.9.30: from a later version.\n",
    ["0.9.3"] = [[
Tamlinux 0.9.3 version notes

Changes since Tamlinux 0.9.2.

- Backdrops show the tree.
- tam-pane 0.9.24 and tam-balm 0.4.5: the tree wallpaper, and an easy way
  out.
- tam 0.121.2: Grow measures what it installs.
- tam-nothing 1.0: is not a component.
- Delivery: `deliveries/tamlinux-0.9.3.json`.

  Not an item.
]],
    ["0.9.2"] = "- tam-pane 0.9.20: tam-pane starts faster.\n",
    ["0.8.9"] = "- tam-pane 0.8.1: too old to list.\n",
}
local VERSIONS = { ["tam-pane"] = "0.9.24", ["tam-balm"] = "0.4.5", ["tam-bud"] = "0.121.2", ["tam-clam"] = "0.5.3" }

local function by_name(document)
    local out = {}
    for _, item in ipairs(document.components) do out[item.name] = item end
    return out
end

S.test("versions and notes, newest first", function()
    local document = components.document("0.9.3", VERSIONS, NOTES)
    local names = {}
    for i, item in ipairs(document.components) do names[i] = item.name end
    T.eq(names, { "Tamlinux", "tam-pane", "tam", "tam-balm", "tam-clam" })
    local items = by_name(document)
    T.ok(items["tam-pane"].about:find("Wayland compositor", 1, true))
    T.eq(#items["tam-pane"].notes, 2)
    T.eq(items["tam-pane"].notes[1],
        { release = "0.9.3", version = "0.9.24", text = "The tree wallpaper, and an easy way out." })
    T.eq(items["tam-pane"].notes[2],
        { release = "0.9.2", version = "0.9.20", text = "tam-pane starts faster." })
    T.eq(items["tam-balm"].notes[1].version, "0.4.5")
    T.eq(items.tam.version, "0.121.2")
    T.eq(items.tam.changed, true)
    T.eq(items["tam-clam"].changed, false)
    T.eq(items["tam-clam"].more, true)
    T.eq(items["tam-clam"].about, "The Tamlinux command shell.")
    T.eq(#items.Tamlinux.notes, 2)
    T.eq(items.Tamlinux.notes[2].text, "tam-nothing 1.0: is not a component.")
end)

S.test("the file is the same for the same input and passes its own check", function()
    local text = components.encode(components.document("0.9.3", VERSIONS, NOTES))
    T.eq(text, components.encode(components.document("0.9.3", VERSIONS, NOTES)))
    T.eq(json.decode(text).components[2].name, "tam-pane")
    T.eq(components.problems(text, "0.9.3"), {})
    T.contains(components.problems(text, "0.9.4")[1], "is for 0.9.3, expected 0.9.4")
    T.contains(components.problems("{", "0.9.3")[1], "not readable")
    T.contains(components.problems('{"version":"0.9.3","components":[]}', "0.9.3")[1], "empty")
end)

S.test("the list matches the pins of the Tamlinux clone", function()
    local function git(repo, ...)
        local result = P.run({ "git", "-C", repo, ... })
        return result.code == 0 and result.stdout or nil
    end
    local lock = git("../tamlinux", "show", "HEAD:components.lock")
    if not lock then T.skip("no Tamlinux clone beside this one") end
    local versions = {}
    for name, commit in lock:gmatch("(%S+)%s+(%x+)\n") do
        local version = #commit == 40 and git("../" .. name, "show", commit .. ":VERSION")
        if #commit == 40 and not version then T.skip("no " .. name .. " at its pin") end
        versions[name] = version and version:match("%S+")
    end
    local release = git("../tamlinux", "show", "HEAD:VERSION"):match("%S+")
    local text = components.encode(components.document(release, versions,
        build.release_notes("../tamlinux", "HEAD", release, "")))
    T.eq(components.problems(text, release), {})
    local items, repos = by_name(json.decode(text)), { ["tam-bud"] = "tam", ["tam-alot"] = "tam knowledge" }
    for name, version in pairs(versions) do
        local key = repos[name] or name
        T.ok(items[key], "not in the list: " .. name)
        T.eq(items[key].version, version, name)
        T.ok(items[key].about and items[key].about ~= "", "missing about: " .. name)
    end
    T.ok(items["tam-pane"].notes and #items["tam-pane"].notes > 0)
end)

return S
