#!/usr/bin/env luajit
-- Check that every expandable quiz answer shows an italicized question.
--
-- Usage: check-quiz-italics.lua [--root DIR] [PAGE ...]
--
-- Reads the same `details.q` markup as tools/lint-corpus.lua and prints one
-- finding per line, "knowledge/<page>:<line>: QUIZ-STYLE: <message>". Exit 0
-- when clean, 1 with findings, 2 when knowledge/ is missing.
--
-- With no PAGE, scans DIR/knowledge/**/*.html. This is the standalone form of
-- the QUIZ-STYLE rule; `make lint` runs the same check over the whole corpus.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local cli = require("tam.cli")

local lint = dofile(script_dir .. "/lint-corpus.lua")

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function line_of(text, offset)
    local _, n = text:sub(1, offset - 1):gsub("\n", "\n")
    return n + 1
end

local function blank_comments(text)
    return (text:gsub("<!%-%-[^\n]-%-%->", function(m)
        return (m:gsub("[^\n]", " "))
    end))
end

local function print_usage(stream)
    stream:write("usage: check-quiz-italics.lua [-h] [--root DIR] [pages ...]\n\n")
    stream:write("Check that details.q summaries are italicized.\n")
end

local function is_subpath(path, parent)
    local ap = posix.abspath(path)
    local ab = posix.abspath(parent)
    if ab:sub(-1) ~= "/" then ab = ab .. "/" end
    return ap:sub(1, #ab) == ab
end

local function main(argv)
    local ok_cli, opts = pcall(cli.parse, argv or {}, {
        flags = { help = true },
        options = { root = true },
        shorts = { h = "help" },
    })
    if not ok_cli then
        io.stderr:write("check-quiz-italics: " .. tostring(opts) .. "\n")
        return 2
    end
    if opts.help then
        print_usage(io.stdout)
        return 0
    end

    local root = opts.root and posix.abspath(opts.root)
        or posix.dirname(posix.abspath(script_dir))
    local knowledge = posix.join(root, "knowledge")
    if not posix.is_dir(knowledge) then
        io.stderr:write("check-quiz-italics: knowledge/: no corpus directory\n")
        return 2
    end

    local targets = {}
    if #opts.positional > 0 then
        for i = 1, #opts.positional do
            local p = opts.positional[i]
            local resolved = p:sub(1, 1) == "/" and p or posix.join(root, p)
            if not posix.is_file(resolved) then
                io.stderr:write(string.format("check-quiz-italics: %s: file not found\n", p))
                return 2
            end
            targets[#targets + 1] = resolved
        end
    else
        local walked = posix.walk_files(knowledge)
        for i = 1, #walked do
            if walked[i].path:sub(-5) == ".html" then
                targets[#targets + 1] = walked[i].path
            end
        end
        table.sort(targets)
    end

    local findings = {}
    for i = 1, #targets do
        local path = targets[i]
        local rel
        if is_subpath(path, knowledge) then
            rel = "knowledge/" .. posix.relpath(path, knowledge)
        else
            rel = path
        end
        local text = blank_comments(posix.read_file(path) or "")
        local found = lint.quiz_style_findings(text)
        for j = 1, #found do
            findings[#findings + 1] = {
                rel, line_of(text, found[j][1]), found[j][2],
            }
        end
    end

    table.sort(findings, function(a, b)
        if a[1] ~= b[1] then return a[1] < b[1] end
        if a[2] ~= b[2] then return a[2] < b[2] end
        return a[3] < b[3]
    end)
    for i = 1, #findings do
        local f = findings[i]
        io.stdout:write(string.format("%s:%d: QUIZ-STYLE: %s\n", f[1], f[2], trim(f[3])))
    end
    return #findings > 0 and 1 or 0
end

if arg and arg[0] and arg[0]:match("check%-quiz%-italics%.lua$") then
    local argv = {}
    for i = 1, #arg do argv[i] = arg[i] end
    os.exit(main(argv))
end

return { main = main }
