#!/usr/bin/env luajit
-- Tests for glossary index generation and misplaced-page detection.

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local T = require("test")
local glossary_index = require("glossary_index")
local pipeline = require("corpus_pipeline")

local S = T.suite("test_glossary_index")

local function page(title, track, parent, crumbs, prereqs)
    track = track or ""
    local metadata = { '<meta name="track" content="' .. track .. '">' }
    if parent ~= nil then
        metadata[#metadata + 1] = '<meta name="parent" content="' .. parent .. '">'
    end
    if prereqs ~= nil then
        metadata[#metadata + 1] = '<meta name="prereqs" content="' .. prereqs .. '">'
    end
    local links = { '<a href="index.html">Guide</a>' }
    if crumbs then
        for i = 1, #crumbs do
            links[#links + 1] = '<a href="' .. crumbs[i][1] .. '">' .. crumbs[i][2] .. '</a>'
        end
    end
    local nav = title == "Guide" and "" or
        ('<nav aria-label="Breadcrumb">' .. table.concat(links, " / ") .. " / " .. title .. "</nav>")
    return "<!doctype html><html><head><title>" .. title .. "</title>" ..
        '<meta name="topic" content="' .. title:lower():gsub(" ", "-") .. '">' ..
        '<meta name="summary" content="' .. title .. ' summary">' ..
        '<meta name="level" content="novice">' .. table.concat(metadata) ..
        "</head><body>" .. nav .. "<h1>" .. title .. "</h1></body></html>"
end

local function term_page(title, summary, letter, parent, label)
    local parent_path = parent or ("glossary/" .. letter .. "/index.html")
    local crumb_label = label or ("Terms beginning with " .. letter:upper())
    local slug = title:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
    return "<!DOCTYPE html>\n<html><head>\n" ..
        "<title>" .. title .. "</title>\n" ..
        '<meta name="topic" content="glossary-' .. slug .. '">\n' ..
        '<meta name="summary" content="' .. summary .. '">\n' ..
        '<meta name="keywords" content="glossary">\n' ..
        '<meta name="level" content="novice">\n' ..
        '<meta name="track" content="glossary">\n' ..
        '<meta name="parent" content="' .. parent_path .. '">\n' ..
        '<meta name="kind" content="glossary">\n' ..
        "</head><body>\n" ..
        '<nav aria-label="Breadcrumb"><p><a href="index.html">Guide</a> / ' ..
        '<a href="glossary/index.html">Glossary A\xe2\x80\x93Z</a> / ' ..
        '<a href="' .. parent_path .. '">' .. crumb_label .. '</a> / ' .. title .. "</p></nav>\n" ..
        "<h1>" .. title .. "</h1>\n<p>" .. summary .. "</p>\n</body></html>\n"
end

local function with_glossary_fixture(fn)
    T.with_tempdir(function(tmp)
        local root = posix.join(tmp, "tam")
        local knowledge = posix.join(root, "knowledge")
        for _, sec in ipairs({ "a", "b", "y", "z", "s", "numeric" }) do
            posix.makedirs(posix.join(knowledge, "glossary", sec))
        end

        posix.write_file(posix.join(knowledge, "glossary/a/awg.html"),
            term_page("AWG (American Wire Gauge)", "AWG: Wire gauge.", "a"))
        posix.write_file(posix.join(knowledge, "glossary/a/aad.html"),
            term_page("AAD (Additional Authenticated Data)", "AAD: Auth data.", "a"))
        posix.write_file(posix.join(knowledge, "glossary/a/ags.html"),
            term_page("AGS (Aylur's GTK Shell)", "AGS: GTK shell.", "a"))
        posix.write_file(posix.join(knowledge, "glossary/y/yuv.html"),
            term_page("YUV (Color Encoding)", "YUV: Color model.", "y"))
        posix.write_file(posix.join(knowledge, "glossary/s/srcinfo.html"),
            term_page(".SRCINFO", ".SRCINFO: AUR metadata.", "s"))

        for _, pair in ipairs({
            { "64-bit", "64-bit.html" },
            { "8-bit", "8-bit.html" },
            { "32-bit", "32-bit.html" },
        }) do
            local title, filename = pair[1], pair[2]
            posix.write_file(posix.join(knowledge, "glossary/numeric", filename),
                term_page(title, title .. ": Width in bits.", "numeric", nil, "Terms beginning with a number"))
        end

        fn(tmp, root, knowledge)
    end)
end

local function quiet_io(fn)
    local buf_out, buf_err = {}, {}
    local fake_out = { write = function(_, ...) for i = 1, select("#", ...) do buf_out[#buf_out + 1] = tostring(select(i, ...)) end end, flush = function() end }
    local fake_err = { write = function(_, ...) for i = 1, select("#", ...) do buf_err[#buf_err + 1] = tostring(select(i, ...)) end end, flush = function() end }
    local res
    T.with_patch(io, "stdout", fake_out, function()
        T.with_patch(io, "stderr", fake_err, function()
            res = fn()
        end)
    end)
    return res, table.concat(buf_out), table.concat(buf_err)
end

S.test("expected_section prefers numeric titles", function()
    T.eq(glossary_index.expected_section("8-bit"), "numeric")
    T.eq(glossary_index.expected_section("32-bit"), "numeric")
    T.eq(glossary_index.expected_section(".SRCINFO"), "s")
end)

S.test("generate indexes format and idempotency", function()
    with_glossary_fixture(function(_, _, knowledge)
        glossary_index.generate_glossary_indexes(knowledge)
        local top = posix.read_file(posix.join(knowledge, "glossary/index.html"))
        T.contains(top, '<li><a href="glossary/a/index.html">A : AAD (Additional Authenticated Data) - AWG (American Wire Gauge)</a></li>')
        T.contains(top, '<li><a href="glossary/y/index.html">Y : YUV (Color Encoding)</a></li>')
        T.contains(top, '<li><a href="glossary/s/index.html">S : .SRCINFO</a></li>')
        T.contains(top, '<li><a href="glossary/numeric/index.html">0\xe2\x80\x939 : 8-bit - 64-bit</a></li>')
        -- Empty folders b and z are omitted.
        T.not_contains(top, "glossary/b/index.html")
        T.not_contains(top, "glossary/z/index.html")

        local a_idx = posix.read_file(posix.join(knowledge, "glossary/a/index.html"))
        T.contains(a_idx, "Aylur&#x27;s GTK Shell")
        local p_aad = a_idx:find("AAD", 1, true)
        local p_ags = a_idx:find("AGS", 1, true)
        local p_awg = a_idx:find("AWG", 1, true)
        T.ok(p_aad and p_ags and p_awg and p_aad < p_ags and p_ags < p_awg)

        local numeric_idx = posix.read_file(posix.join(knowledge, "glossary/numeric/index.html"))
        T.contains(numeric_idx, "<title>Terms beginning with a number</title>")
        local p_8 = numeric_idx:find(">8-bit<", 1, true)
        local p_32 = numeric_idx:find(">32-bit<", 1, true)
        local p_64 = numeric_idx:find(">64-bit<", 1, true)
        T.ok(p_8 and p_32 and p_64 and p_8 < p_32 and p_32 < p_64)

        local st_before = posix.stat(posix.join(knowledge, "glossary/index.html"))
        glossary_index.generate_glossary_indexes(knowledge)
        local st_after = posix.stat(posix.join(knowledge, "glossary/index.html"))
        T.eq(st_before.mtime_sec, st_after.mtime_sec)
        T.eq(st_before.mtime_nsec, st_after.mtime_nsec)
    end)
end)

S.test("noop without glossary dir", function()
    T.with_tempdir(function(tmp)
        local empty = posix.join(tmp, "empty_knowledge")
        posix.makedirs(empty)
        T.eq(glossary_index.find_misplaced_glossary_pages(empty), {})
        glossary_index.generate_glossary_indexes(empty)
        T.is_false(posix.exists(posix.join(empty, "glossary")))
    end)
end)

S.test("misplaced page detected and fixed", function()
    with_glossary_fixture(function(_, _, knowledge)
        -- Put a Z term inside glossary/a/ and link to it from another page.
        posix.write_file(posix.join(knowledge, "glossary/a/zebra.html"),
            term_page("Zebra", "Zebra: Striped animal.", "a"))
        posix.write_file(posix.join(knowledge, "guide.html"),
            '<p>See <a href="glossary/a/zebra.html#top">Zebra</a>.</p>\n')

        quiet_io(function()
            T.raises(function()
                glossary_index.check_glossary_placement(knowledge, { fix = false, interactive = false })
            end, "--fix-glossary")

            -- Declining interactive prompt also fails without moving.
            T.raises(function()
                glossary_index.check_glossary_placement(knowledge, {
                    fix = false,
                    interactive = true,
                    input_fn = function() return "n" end,
                })
            end, "GlossaryPlacementError")
        end)
        T.ok(posix.exists(posix.join(knowledge, "glossary/a/zebra.html")))

        -- Accepting interactive prompt moves file, updates metadata/links, and enables index regen.
        local moves = quiet_io(function()
            return glossary_index.check_glossary_placement(knowledge, {
                fix = false,
                interactive = true,
                input_fn = function() return "y" end,
            })
        end)
        T.eq(moves, { { "glossary/a/zebra.html", "glossary/z/zebra.html" } })
        T.is_false(posix.exists(posix.join(knowledge, "glossary/a/zebra.html")))
        local moved = posix.read_file(posix.join(knowledge, "glossary/z/zebra.html"))
        T.contains(moved, '<meta name="parent" content="glossary/z/index.html">')
        T.contains(moved, '<a href="glossary/z/index.html">Terms beginning with Z</a>')
        T.contains(posix.read_file(posix.join(knowledge, "guide.html")), 'href="glossary/z/zebra.html#top"')

        glossary_index.generate_glossary_indexes(knowledge)
        local top = posix.read_file(posix.join(knowledge, "glossary/index.html"))
        T.contains(top, '<li><a href="glossary/z/index.html">Z : Zebra</a></li>')
    end)
end)

S.test("numeric page moved to numeric section", function()
    with_glossary_fixture(function(_, _, knowledge)
        posix.write_file(posix.join(knowledge, "glossary/b/128-bit.html"),
            term_page("128-bit", "128-bit: A wide value.", "b"))
        local moves = quiet_io(function()
            return glossary_index.check_glossary_placement(knowledge, { fix = true })
        end)
        T.eq(moves, { { "glossary/b/128-bit.html", "glossary/numeric/128-bit.html" } })
        local moved = posix.read_file(posix.join(knowledge, "glossary/numeric/128-bit.html"))
        T.contains(moved, '<meta name="parent" content="glossary/numeric/index.html">')
        T.contains(moved, '<a href="glossary/numeric/index.html">Terms beginning with a number</a>')
    end)
end)

S.test("collision prevents overwrite", function()
    with_glossary_fixture(function(_, _, knowledge)
        posix.write_file(posix.join(knowledge, "glossary/a/yuv.html"),
            term_page("YUV duplicate", "Duplicate.", "a"))
        quiet_io(function()
            T.raises(function()
                glossary_index.check_glossary_placement(knowledge, { fix = true })
            end, "destination already exists")
        end)
    end)
end)

S.test("pipeline check and fix glossary", function()
    with_glossary_fixture(function(_, root, knowledge)
        posix.copytree(posix.join(REPO, "tools"), posix.join(root, "tools"), function(name)
            return name == "__pycache__"
        end)
        posix.makedirs(posix.join(root, "src"))
        posix.write_file(posix.join(root, "src/html_entities.inc"),
            [[static const html_entity_t html_entities[] = {{"amp", 38, 0}};]])
        for _, name in ipairs({ "render.c", "tam.c", "install.c" }) do
            posix.copy_file(posix.join(REPO, "src", name), posix.join(root, "src", name))
        end
        posix.write_file(posix.join(knowledge, "index.html"), page("Guide"))
        posix.write_file(posix.join(knowledge, "version"), "0.39.0\n")
        posix.makedirs(posix.join(root, "tests"))
        posix.write_file(posix.join(root, "tests/guide.sh"), "#!/bin/sh\nexit 0\n")
        local reader = posix.join(root, "reader")
        posix.write_file(reader, '#!/bin/sh\nprintf "Page\\nRev 1 Last updated 2026-11-11 12:00\\n"\n')
        posix.chmod(reader, tonumber("755", 8))
        posix.write_file(posix.join(knowledge, "glossary/a/zebra.html"),
            term_page("Zebra", "Zebra: Striped animal.", "a"))

        local rc_fail = T.with_patch(io, "stdin", { read = function() return "" end }, function()
            return quiet_io(function()
                return pipeline.run(root, "check", reader, false)
            end)
        end)
        T.eq(rc_fail, 1)

        local rc_fix, out, err = quiet_io(function()
            return pipeline.run(root, "check", reader, true)
        end)
        T.eq(rc_fix, 0, out .. err)
        T.ok(posix.exists(posix.join(knowledge, "glossary/z/zebra.html")))
        T.contains(posix.read_file(posix.join(knowledge, "glossary/index.html")),
            '<li><a href="glossary/z/index.html">Z : Zebra</a></li>')
    end)
end)

if arg and arg[0] and arg[0]:match("test_glossary_index%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
