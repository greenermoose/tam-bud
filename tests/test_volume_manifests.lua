#!/usr/bin/env lua5.5
-- Unit tests for tools/check-volume-manifests.lua (P08 item 2).

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local T = require("test")
local checker = require("check-volume-manifests")

local S = T.suite("test_volume_manifests")

local function page(hrefs)
    local links = {}
    for _, h in ipairs(hrefs or {}) do
        links[#links + 1] = '<a href="' .. h .. '">x</a>'
    end
    return "<html><body>" .. table.concat(links, " ") .. "</body></html>"
end

local function write(root, rel, text)
    local path = posix.join(root, "knowledge", rel)
    assert(posix.makedirs(posix.dirname(path)))
    assert(posix.write_file(path, text))
end

-- Base fixture: one declared pair each way, projection-exempt breadcrumb
-- targets (index.html, generated glossary indexes), one remove-link.
local function fixture(mutate)
    local work = assert(posix.mkdtemp("tam-volman-"))
    local bud, alot = posix.join(work, "bud"), posix.join(work, "alot")
    local f = {
        bud_pages = {
            ["index.html"] = page({ "desktop/index.html" }),
            ["desktop/index.html"] = page({}),
            ["glossary/index.html"] = page({}),
            ["glossary/c/index.html"] = page({}),
            ["welcome.html"] = page({ "glossary/c/c2pa.html" }),
        },
        alot_pages = {
            ["glossary/c/c2pa.html"] = page({}),
            ["glossary/h/hyprland.html"] = page({}),
            ["desktop/graphics/png.html"] = page({
                "index.html", "desktop/index.html", "glossary/index.html",
                "glossary/c/index.html", "glossary/c/c2pa.html",
            }),
        },
        m1 = "volume1_path\tvolume0_source_page\tclassification\tnotes\n" ..
            "glossary/c/c2pa.html\twelcome.html\tneutral-keep\t\n" ..
            "glossary/h/hyprland.html\twelcome.html\tremove-link\tnames a retired compositor\n",
        m0 = "volume0_path\tvolume1_source_page\tclassification\tnotes\n" ..
            "desktop/index.html\tdesktop/graphics/png.html\tneutral-keep\t\n",
    }
    if mutate then mutate(f) end
    for rel, text in pairs(f.bud_pages) do write(bud, rel, text) end
    for rel, text in pairs(f.alot_pages) do write(alot, rel, text) end
    write(bud, "volume1-pages.tsv", f.m1)
    write(alot, "volume0-pages.tsv", f.m0)
    local errors = checker.check(bud, alot)
    posix.rmtree(work)
    return table.concat(errors, "\n"), #errors
end

S.test("clean fixture passes, projection targets need no row", function()
    local text, n = fixture()
    T.eq(n, 0, text)
end)

S.test("undeclared cross-volume link is reported", function()
    local text, n = fixture(function(f)
        f.m0 = "volume0_path\tvolume1_source_page\tclassification\tnotes\n"
    end)
    T.eq(n, 1, text)
    T.contains(text, "undeclared cross-volume link desktop/index.html in desktop/graphics/png.html")
end)

S.test("stale neutral-keep row is reported", function()
    local text = fixture(function(f)
        f.m1 = f.m1 .. "glossary/c/c2pa.html\tindex.html\tneutral-keep\t\n"
    end)
    T.contains(text, "stale manifest row glossary/c/c2pa.html <- index.html")
end)

S.test("link to a remove-link target is reported", function()
    local text = fixture(function(f)
        f.bud_pages["welcome.html"] = page({ "glossary/c/c2pa.html", "glossary/h/hyprland.html" })
    end)
    T.contains(text, "link glossary/h/hyprland.html in welcome.html targets a remove-link")
end)

S.test("wrong-volume row is reported", function()
    local text = fixture(function(f)
        f.m0 = f.m0 .. "glossary/c/c2pa.html\tdesktop/graphics/png.html\tneutral-keep\t\n"
    end)
    T.contains(text, "target is in the source volume")
end)

S.test("duplicate and unsupported rows are reported", function()
    local text = fixture(function(f)
        f.m0 = f.m0 ..
            "desktop/index.html\tdesktop/graphics/png.html\tneutral-keep\t\n" ..
            "index.html\tdesktop/graphics/png.html\tbogus\t\n"
    end)
    T.contains(text, "duplicate manifest row desktop/index.html <- desktop/graphics/png.html")
    T.contains(text, "unsupported classification 'bogus'")
end)

S.test("row naming a missing target page is reported", function()
    local text = fixture(function(f)
        f.m0 = f.m0 .. "no/such.html\tdesktop/graphics/png.html\tneutral-keep\t\n"
    end)
    T.contains(text, "target page not found in Volume 0")
end)

S.test("main fails on a tree with no pages", function()
    T.eq(checker.main({ "--bud", "/nonexistent-bud", "--alot", "/nonexistent-alot" }), 1)
end)

return S
