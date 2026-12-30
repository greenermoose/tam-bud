#!/usr/bin/env lua5.5
-- Focused compatibility and hierarchy checks for tools/build-index.lua.

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local ffi = require("ffi")
local posix = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local T = require("test")

local build_index_mod = dofile(posix.join(REPO, "tools/build-index.lua"))
local search_tokens_mod = require("search_tokens")

local S = T.suite("test_build_index")

local MAKEFILE = posix.join(REPO, "Makefile")
local INDEXES = {
    "index.tsv", "index.json", "index.parents.tsv", "index.kinds.tsv",
    "index.skills.tsv", "index.paths.tsv", "index.search.tsv",
    "index.anchors.tsv", "coverage.json", "metrics.json",
}

local function rep_lit(s, old, new, count)
    local out = {}
    local idx = 1
    local n = 0
    while true do
        local a, b = s:find(old, idx, true)
        if not a or (count and n >= count) then
            out[#out + 1] = s:sub(idx)
            break
        end
        out[#out + 1] = s:sub(idx, a - 1)
        out[#out + 1] = new
        idx = b + 1
        n = n + 1
    end
    return table.concat(out)
end

local function split_lines(s)
    local out = {}
    local i = 1
    local len = #s
    while i <= len do
        local nl = s:find("\n", i, true)
        if nl then
            out[#out + 1] = s:sub(i, nl - 1)
            i = nl + 1
        else
            out[#out + 1] = s:sub(i)
            break
        end
    end
    return out
end

local function split_tab(s)
    local out = {}
    local i = 1
    while true do
        local t = s:find("\t", i, true)
        if t then
            out[#out + 1] = s:sub(i, t - 1)
            i = t + 1
        else
            out[#out + 1] = s:sub(i)
            break
        end
    end
    return out
end

local function count_substr(s, sub)
    local c = 0
    local i = 1
    while true do
        local a, b = s:find(sub, i, true)
        if not a then break end
        c = c + 1
        i = b + 1
    end
    return c
end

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

local PATH_OPENING = [[

<p><strong>Outcome:</strong> Read three pages in order.</p>
<p><strong>Prerequisites:</strong> none beyond reading.</p>
<p><strong>Time:</strong> About 30 minutes, including checkpoints and the capstone.</p>
<aside class="note"><p><strong>If you're stuck:</strong> read the
<a href="help/manuals.html">program manuals</a> with <code>tam man &lt;command&gt;</code>,
list built-in help with <code>tam help</code>, or search this guide with
<code>tam search -- &lt;term&gt;</code>.</p></aside>
]]

local PATH_BODY = [[

<h2>Stage 1: First</h2>
<ol><li><a href="use/first.html?level=1">First</a></li></ol>
<section class="quiz"><h3>Checkpoint</h3>
<details class="q"><summary>Which page?</summary><p>The first page.</p><p><strong>Expected sandbox state:</strong> No sandbox in this stage; no simulated files or output are expected.</p></details></section>
<h2>Stage 2: Second</h2>
<ol><li><a href="use/second.html?level=1">Second</a></li></ol>
<section class="quiz"><h3>Checkpoint</h3>
<details class="q"><summary>Which page now?</summary><p>The second page.</p><p><strong>Expected sandbox state:</strong> No sandbox in this stage; no simulated files or output are expected.</p></details></section>
<h2>Stage 3: Third</h2>
<ol><li><a href="use/third.html?level=1">Third</a></li></ol>
<section class="quiz"><h3>Checkpoint</h3>
<details class="q"><summary>Last page?</summary><p>The third page.</p><p><strong>Expected sandbox state:</strong> No sandbox in this stage; no simulated files or output are expected.</p></details></section>
<h2>Capstone: Put it together</h2>
<p>Do the whole task in a scratch folder.</p>
<details class="solution"><p>Worked answer.</p></details>
<h2>Next paths</h2>
<ul><li><a href="use/first.html?level=1">First again</a></li></ul>
]]

local STAGE_ONE_QUIZ = '<details class="q"><summary>Which page?</summary>' ..
    '<p>The first page.</p><p><strong>Expected sandbox state:</strong> ' ..
    'No sandbox in this stage; no simulated files or output are ' ..
    'expected.</p></details>'

local STAGE_TWO_QUIZ = [[

<section class="quiz"><h3>Checkpoint</h3>
<details class="q"><summary>Which page now?</summary><p>The second page.</p><p><strong>Expected sandbox state:</strong> No sandbox in this stage; no simulated files or output are expected.</p></details></section>]]

local CAPSTONE_SOLUTION = '<details class="solution"><p>Worked answer.</p></details>'

local function path_documents(body, opening)
    body = body == nil and PATH_BODY or body
    opening = opening == nil and PATH_OPENING or opening
    return {
        ["index.html"] = page("Guide"),
        ["help/manuals.html"] = page("Manuals", "help", "index.html"),
        ["use/first.html"] = page("First", "use", "index.html"),
        ["use/second.html"] = page("Second", "use", "index.html"),
        ["use/third.html"] = page("Third", "use", "index.html"),
        ["learn/paths/goal.html"] = rep_lit(
            rep_lit(page("Goal", "learn", "index.html"), "</head>", '<meta name="kind" content="path"></head>'),
            "</body>", opening .. body .. "</body>"
        ),
    }
end

local function with_fixture(version, documents, fn)
    T.with_tempdir(function(root)
        local knowledge = posix.join(root, "knowledge")
        posix.makedirs(knowledge)
        posix.write_file(posix.join(knowledge, "version"), version .. "\n")
        for rel, text in pairs(documents) do
            local p = posix.join(knowledge, rel)
            posix.makedirs(posix.dirname(p))
            posix.write_file(p, text)
        end
        fn(root)
    end)
end

local function register_skills(root, cells)
    local p = posix.join(root, "knowledge/learn/skills/skills.json")
    posix.makedirs(posix.dirname(p))
    cells = cells ~= nil and cells or {
        { id = "shell.novice", domain = "shell", level = "novice", can_do = "Connect commands" },
        { id = "shell.expert", domain = "shell", level = "expert", can_do = "Explain descriptors" },
    }
    posix.write_file(p, json.encode({ version = 1, cells = cells }))
    return p
end

local function build(root)
    local buf_out, buf_err = {}, {}
    local fake_out = {
        write = function(_, ...)
            for i = 1, select("#", ...) do buf_out[#buf_out + 1] = tostring(select(i, ...)) end
        end,
        flush = function() end,
    }
    local fake_err = {
        write = function(_, ...)
            for i = 1, select("#", ...) do buf_err[#buf_err + 1] = tostring(select(i, ...)) end
        end,
        flush = function() end,
    }
    local rc = 0
    T.with_patch(io, "stdout", fake_out, function()
        T.with_patch(io, "stderr", fake_err, function()
            local ok, res = pcall(build_index_mod.main, root)
            if ok then
                rc = res or 0
            else
                buf_err[#buf_err + 1] = tostring(res) .. "\n"
                rc = 1
            end
        end)
    end)
    return { returncode = rc, stdout = table.concat(buf_out), stderr = table.concat(buf_err) }
end

local function index_map(root)
    local data = json.decode(posix.read_file(posix.join(root, "knowledge/index.json")))
    local out = {}
    for i = 1, #data do out[data[i].path] = data[i] end
    return out
end

local function outputs_snap(root, names)
    names = names or INDEXES
    local out = {}
    for i = 1, #names do
        local name = names[i]
        local p = posix.join(root, "knowledge", name)
        local st = posix.stat(p)
        out[name] = { posix.read_file(p), st.mtime_sec, st.mtime_nsec }
    end
    return out
end

local function set_utime(path, atime_sec, atime_nsec, mtime_sec, mtime_nsec)
    local ts = ffi.new("struct timespec[2]")
    ts[0].tv_sec = atime_sec
    ts[0].tv_nsec = atime_nsec
    ts[1].tv_sec = mtime_sec
    ts[1].tv_nsec = mtime_nsec
    T.eq(ffi.C.utimensat(posix.AT_FDCWD, path, ts, 0), 0)
end

local function with_make_fixture(fn)
    with_fixture("0.31.0", {
        ["index.html"] = page("Guide"),
        ["use/index.html"] = page("Using", "use", "index.html"),
    }, function(root)
        posix.makedirs(posix.join(root, "tools"))
        posix.copytree(posix.join(REPO, "tools/lib"), posix.join(root, "tools/lib"))
        local libtam_tam = posix.join(posix.dirname(posix.abspath(REPO)), "libtam/lua/tam")
        if posix.is_dir(libtam_tam) then
            posix.copytree(libtam_tam, posix.join(root, "tools/lib/tam"))
        end
        posix.copytree(posix.join(REPO, "tests/vendor/tam_test"), posix.join(root, "tests/vendor/tam_test"))
        for _, name in ipairs({
            "build-index.lua", "search_tokens.lua", "corpus_pipeline.lua",
            "glossary_index.lua", "report-component-coverage.lua",
            "report-corpus-metrics.lua", "check-volume-manifests.lua",
        }) do
            posix.copy_file(posix.join(REPO, "tools", name), posix.join(root, "tools", name))
        end
        local alot_tldr = posix.join(posix.dirname(posix.abspath(REPO)), "tam-alot/tools/build-tldr-index.lua")
        posix.copy_file(alot_tldr, posix.join(root, "tools/build-tldr-index.lua"))

        -- Exercise the incremental pipeline directly in its synthetic checkout.
        local fixture_make = posix.read_file(MAKEFILE)
        fixture_make = rep_lit(fixture_make, '$(ASSEMBLE) --output "$(BUILD)/guide"', '$(LUA) tools/corpus_pipeline.lua build')
        fixture_make = rep_lit(fixture_make, 'corpus-check: $(if $(TAM_READER),,command)', 'corpus-check:')
        fixture_make = rep_lit(fixture_make, '$(ASSEMBLE) --check --reader "$(or $(TAM_READER),$(abspath $(TAM)))"', '$(LUA) tools/corpus_pipeline.lua check')
        posix.write_file(posix.join(root, "Makefile"), fixture_make)
        posix.write_file(posix.join(root, ".gitignore"), "knowledge/.build_id\nbuild/\n__pycache__/\n")
        fn(root)
    end)
end

local function run_make(root, ...)
    local argv = { "make", "--no-print-directory", "-s", ... }
    return proc.run(argv, {
        cwd = root,
        capture = true,
        timeout = 30,
        env = { LC_ALL = "C", MAKEFLAGS = "", MFLAGS = "", TAM_ALOT_SRC = "" },
        inherit_env = true,
    })
end

local function make_ok(root, ...)
    local res = run_make(root, ...)
    T.eq(res.code, 0, (res.stdout or "") .. (res.stderr or ""))
    return res
end

local function run_git(root, date, ...)
    date = date or "2026-10-18T12:00:00+00:00"
    local argv = {
        "git", "-c", "user.name=Corpus Test", "-c", "user.email=test@example.invalid",
        "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", ...,
    }
    local res = proc.run(argv, {
        cwd = root,
        capture = true,
        timeout = 30,
        env = {
            GIT_CONFIG_NOSYSTEM = "1",
            GIT_CONFIG_GLOBAL = "/dev/null",
            GIT_AUTHOR_DATE = date,
            GIT_COMMITTER_DATE = date,
        },
        inherit_env = true,
    })
    T.eq(res.code, 0, (res.stdout or "") .. (res.stderr or ""))
    return (res.stdout or ""):match("^%s*(.-)%s*$")
end

-- Tests ---------------------------------------------------------------------

S.test("section_phrases keeps every phrase the anatomy check asks for", function()
    local full = "Goal: learn. Worked example here. Try it now. If it goes wrong, stop."
    T.eq(build_index_mod.section_phrases(full), "goal:\nworked example\ntry it\nif it goes wrong")
    local source = posix.read_file(posix.join(REPO, "tools/build-index.lua"))
    local body = source:match("function M%.learning_metadata.-\nend")
    for phrase in body:gmatch('req%[#req %+ 1%] = "([^"]+)"') do
        T.contains(build_index_mod.section_phrases(full), phrase)
    end
end)

S.test("subject hierarchy and escaped search terms", function()
    local docs = {
        ["index.html"] = page("Guide"),
        ["security/index.html"] = page("Security", "security", "index.html"),
        ["security/topic.html"] = rep_lit(
            page("Topic", "security", "security/index.html", { { "security/index.html", "Security" } }),
            "</head>", '<meta name="keywords" content="&gt;, A &amp; B"></head>'
        ),
    }
    with_fixture("0.90.0", docs, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local data = json.decode(posix.read_file(posix.join(root, "knowledge/index.json")))
        local topic
        for i = 1, #data do if data[i].topic == "topic" then topic = data[i]; break end end
        T.ok(topic ~= nil)
        T.eq(topic.parent, "security/index.html")
        T.contains(topic.keywords, ">")
        T.contains(topic.keywords, "A & B")
    end)
end)

S.test("prerequisite cycles are rejected", function()
    local docs = {
        ["index.html"] = page("Guide"),
        ["a.html"] = page("A", "help", "index.html", nil, "b"),
        ["b.html"] = page("B", "help", "index.html", nil, "a"),
    }
    with_fixture("0.90.0", docs, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "prerequisite cycle")
    end)
end)

S.test("topic and summary are canonical", function()
    local base = page("Guide")
    local cases = {
        { rep_lit(base, '<meta name="topic" content="guide">', ""),
          "topic meta is missing; every page needs a stable ID" },
        { rep_lit(base, '<meta name="summary" content="Guide summary">', ""),
          "summary meta is missing; every page needs a one-line description" },
        { rep_lit(base, 'content="guide"', 'content=""'),
          "topic meta is empty; every page needs a stable ID" },
        { rep_lit(base, 'content="Guide summary"', 'content="  "'),
          "summary meta is empty; every page needs a one-line description" },
        { rep_lit(base, 'content="Guide summary"', 'content="first line&#10;second line"'),
          "summary must be one line" },
        { rep_lit(base, 'content="Guide summary"', 'content="' .. string.rep("x", 161) .. '"'),
          "summary is 161 characters; maximum is 160" },
    }
    for i = 1, #cases do
        local text, message = cases[i][1], cases[i][2]
        with_fixture("0.90.0", { ["index.html"] = base }, function(root)
            local valid = build(root)
            T.eq(valid.returncode, 0, valid.stderr)
            posix.write_file(posix.join(root, "knowledge/index.html"), text)
            local before = outputs_snap(root)
            local result = build(root)
            T.eq(result.returncode, 1, result.stderr)
            T.contains(result.stderr, message)
            T.eq(before, outputs_snap(root))
        end)
    end
end)

S.test("duplicate topic ids are rejected", function()
    local a = rep_lit(page("A", "help", "index.html", { { "index.html", "Guide" } }),
        'content="a"', 'content="guide"')
    with_fixture("0.90.0", { ["index.html"] = page("Guide"), ["a.html"] = a }, function(root)
        local result = build(root)
        T.eq(result.returncode, 1, result.stderr)
        T.contains(result.stderr, "duplicate topic 'guide'")
    end)
end)

S.test("learning sidecars and truthful page/path gaps", function()
    local text = rep_lit(page("Guide"), "</head>",
        '<meta name="kind" content="tutorial"><meta name="skills" content="shell.novice"></head>')
    with_fixture("0.39.0", { ["index.html"] = text }, function(root)
        register_skills(root)
        T.eq(build(root).returncode, 0)
        local entry = index_map(root)["index.html"]
        T.eq(entry.kind, "tutorial")
        T.eq(entry.skills, { "shell.novice" })
        local tsv_lines = split_lines(posix.read_file(posix.join(root, "knowledge/index.tsv")))
        T.eq(#split_tab(tsv_lines[1]), 9)
        local report = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        T.eq(report.cells[1].pages, { "index.html" })
        T.eq(report.cells[1].path_gap, true)
        T.eq(report.cells[2].page_gap, true)
        T.eq(posix.read_file(posix.join(root, "knowledge/index.kinds.tsv")), "path\tkind\nindex.html\ttutorial\n")

        posix.write_file(posix.join(root, "knowledge/index.html"), rep_lit(text, 'content="tutorial"', 'content="path"'))
        T.eq(build(root).returncode, 0)
        local report2 = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        T.eq(report2.cells[1].paths, { "index.html" })
        T.eq(report2.cells[1].page_gap, true)
        T.eq(report2.cells[1].path_gap, false)
    end)
end)

S.test("unknown and wrong-level skills do not replace good outputs", function()
    with_fixture("0.39.0", { ["index.html"] = page("Guide") }, function(root)
        register_skills(root)
        T.eq(build(root).returncode, 0)
        local before = outputs_snap(root)
        local cases = {
            { "kind", "article", "unknown kind", "error" },
            { "skills", "missing.novice", "unknown skill ID", "warn" },
            { "skills", "shell.novice, shell.novice", "duplicate skill IDs", "error" },
        }
        for i = 1, #cases do
            local name, value, message, severity = cases[i][1], cases[i][2], cases[i][3], cases[i][4]
            local label = name .. "=" .. value
            posix.write_file(posix.join(root, "knowledge/index.html"),
                rep_lit(page("Guide"), "</head>", '<meta name="' .. name .. '" content="' .. value .. '"></head>'))
            local result = build(root)
            if severity == "error" then
                T.eq(result.returncode, 1, label .. ": " .. result.stdout)
                T.contains(result.stderr, message)
                T.eq(before, outputs_snap(root))
            else
                T.eq(result.returncode, 0, label .. ": " .. result.stdout)
                -- Warnings go to stdout and allow outputs to update
                T.contains(result.stdout, message)
                before = outputs_snap(root)
            end
            T.not_contains(result.stdout .. result.stderr, "Traceback", label)
        end
    end)
end)

S.test("registry errors are plain and bounded", function()
    with_fixture("0.39.0", { ["index.html"] = page("Guide") }, function(root)
        local path = register_skills(root)
        for _, content in ipairs({ "[]", "{", '{"version": 2, "cells": []}', '{"version":1,"cells":[null]}' }) do
            posix.write_file(path, content)
            local result = build(root)
            T.eq(result.returncode, 1)
            T.contains(result.stderr, "skills.json:")
            T.not_contains(result.stderr, "Traceback")
        end
    end)
end)

S.test("glossary and bibliography links resolve structurally", function()
    local docs = {
        ["index.html"] = rep_lit(page("Guide"), "</body>",
            '<dfn><a href="learn/glossary/index.html">stream</a></dfn>' ..
            '<cite data-ref="bash"><a href="learn/bibliography/index.html">Bash</a></cite></body>'),
        ["learn/index.html"] = page("Learning", "learn", "index.html"),
        ["learn/glossary/index.html"] = rep_lit(
            page("Glossary", "learn", "learn/index.html", { { "learn/index.html", "Learning" } }),
            "</body>", '<p id="stream">Bytes</p></body>'
        ),
        ["learn/bibliography/index.html"] = rep_lit(
            page("Bibliography", "learn", "learn/index.html", { { "learn/index.html", "Learning" } }),
            "</body>", '<section class="reference" id="bash">Bash</section></body>'
        ),
    }
    with_fixture("0.39.0", docs, function(root)
        T.eq(build(root).returncode, 0)
        local bad = {
            { "<dfn>stream</dfn>", "dfn requires a glossary link", "warn" },
            { '<dfn><a href="learn/glossary/absent.html">term</a></dfn>', "missing glossary target", "error" },
            { '<dfn><a href="learn/glossary/index.html#stream">term</a></dfn>', "cross-page glossary fragments", "error" },
            { '<cite data-ref="absent">Manual</cite>', "unknown bibliography ID", "error" },
            { '<cite data-ref="bash">Bash</cite>', "requires its bibliography link", "error" },
        }
        for i = 1, #bad do
            posix.write_file(posix.join(root, "knowledge/index.html"),
                rep_lit(page("Guide"), "</body>", bad[i][1] .. "</body>"))
            local result = build(root)
            if bad[i][3] == "warn" then
                T.eq(result.returncode, 0)
                T.contains(result.stdout, bad[i][2])
            else
                T.eq(result.returncode, 1)
                T.contains(result.stderr, bad[i][2])
            end
        end
    end)
end)

S.test("a glossary page defines its term without a self link", function()
    local entry = rep_lit(
        rep_lit(page("Stream", "learn", "learn/glossary/index.html",
            { { "learn/index.html", "Learning" }, { "learn/glossary/index.html", "Glossary" } }),
            "</head>", '<meta name="kind" content="glossary"></head>'),
        "</body>", "<p><dfn>stream</dfn> is a sequence of bytes.</p></body>")
    local docs = {
        ["index.html"] = page("Guide"),
        ["learn/index.html"] = page("Learning", "learn", "index.html"),
        ["learn/glossary/index.html"] = page("Glossary", "learn", "learn/index.html",
            { { "learn/index.html", "Learning" } }),
        ["learn/glossary/stream.html"] = entry,
    }
    with_fixture("0.39.0", docs, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        T.not_contains(result.stdout, "dfn requires a glossary link")
    end)
end)

S.test("anatomy gaps warn without breaking legacy build", function()
    local text = rep_lit(
        rep_lit(page("Guide"), 'content="novice"', 'content="learner"'),
        "</body>", '<section data-level="learner"><h2>Exercise</h2><p>Try something</p></section></body>'
    )
    with_fixture("0.39.0", { ["index.html"] = text }, function(root)
        local result = build(root)
        T.eq(result.returncode, 0)
        local report = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        T.contains(report.warnings[1].missing, "quiz")
        T.contains(report.unclassified_pages, "index.html")
        T.contains(report.unmapped_pages, "index.html")
        T.contains(result.stdout, "Learning warnings: 1")
        T.eq(posix.read_file(posix.join(root, "knowledge/index.kinds.tsv")), "path\tkind\n")
        T.eq(posix.read_file(posix.join(root, "knowledge/index.skills.tsv")), "path\tskills\n")
    end)
end)

S.test("completed part promotes only its anatomy warnings to errors", function()
    local text = rep_lit(
        rep_lit(page("Pipelines", "use", "index.html"), 'content="novice"', 'content="learner"'),
        "</body>", '<section data-level="learner"><h2>Task</h2><p>Partial lesson</p></section></body>'
    )
    with_fixture("0.40.0", { ["index.html"] = page("Guide"), ["shell/pipelines.html"] = text }, function(root)
        local result = build(root)
        T.eq(result.returncode, 1)
        T.contains(result.stderr, "shell/pipelines.html: learner anatomy:")
        T.contains(result.stderr, "quiz")
    end)
end)

S.test("scripted sandbox output counts as a worked example", function()
    local lesson_tpl =
        '<section data-level="learner"><h2>Commands</h2>' ..
        '<p>Goal: print a greeting.</p><h3>Hello, world!</h3>' ..
        '<tam-sandbox><tam-cmd match="echo hello">%s</tam-cmd></tam-sandbox>' ..
        '<h3>Try it</h3><h3>If it goes wrong</h3>' ..
        '<details class="q"><summary>What prints?</summary><p>hello</p></details>' ..
        '</section>'
    local path = "shell/pipelines.html"
    local base = rep_lit(page("Pipelines", "use", "index.html"), 'content="novice"', 'content="learner"')
    with_fixture("0.40.0", { ["index.html"] = page("Guide"), [path] = base }, function(root)
        for _, output in ipairs({ "<out>hello</out>", "<out> </out>" }) do
            posix.write_file(posix.join(root, "knowledge", path),
                rep_lit(base, "</body>", string.format(lesson_tpl, output) .. "</body>"))
            local result = build(root)
            if output == "<out>hello</out>" then
                T.eq(result.returncode, 0, result.stderr)
            else
                T.eq(result.returncode, 1)
                T.contains(result.stderr, "learner anatomy: missing worked example")
            end
        end
    end)
end)

S.test("explanation pages do not need a sandbox", function()
    local concept = '<section data-level="learner"><h2>Understand the idea</h2>' ..
        '<p><strong>Goal:</strong> explain why the idea matters.</p>' ..
        '<h3>Try it</h3><p>Predict the outcome in your head.</p>' ..
        '<h3>If it goes wrong</h3><p>Re-read the explanation.</p>' ..
        '<details class="q"><summary><i>Why?</i></summary><p>Because.</p></details>' ..
        '</section>'
    local text = rep_lit(
        rep_lit(page("Concept", "use", "index.html"), "</head>",
            '<meta name="kind" content="explanation"></head>'),
        "</body>", concept .. "</body>"
    )
    with_fixture("0.40.0", {
        ["index.html"] = page("Guide"),
        ["use/concept.html"] = text,
    }, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local report = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        for i = 1, #report.warnings do
            local missing = report.warnings[i].missing or {}
            for j = 1, #missing do
                T.ok(missing[j] ~= "worked example", "explanation page asked for a sandbox")
            end
        end
    end)
end)

S.test("d221 novice/learner anatomy errors only on pilot pages", function()
    local partial = '<section data-level="novice"><h2>Intro</h2><p><strong>Goal:</strong> do a thing.</p></section>'
    local function leveled(title)
        return rep_lit(page(title, "use", "index.html"), "</body>", partial .. "</body>")
    end
    with_fixture("0.70.0", {
        ["index.html"] = page("Guide"),
        ["ecosystem/terminology.html"] = leveled("Terminology"),
    }, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        T.contains(result.stdout, "Learning warnings:")
        local report = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        local has_term = false
        for i = 1, #report.warnings do
            if report.warnings[i].path == "ecosystem/terminology.html" then has_term = true; break end
        end
        T.ok(has_term)

        local p = posix.join(root, "knowledge/shell/pipelines.html")
        posix.makedirs(posix.dirname(p))
        posix.write_file(p, leveled("Pipelines"))
        local result2 = build(root)
        T.eq(result2.returncode, 1, result2.stderr)
        T.contains(result2.stderr, "shell/pipelines.html: novice anatomy: forbidden goal:")
        T.not_contains(result2.stderr, "ecosystem/terminology.html: novice anatomy:")
    end)
end)

S.test("path skills span visited levels and page skills work", function()
    local text = rep_lit(page("Guide"), "</head>",
        '<meta name="kind" content="path"><meta name="skills" content="shell.expert"></head>')
    with_fixture("0.40.0", { ["index.html"] = text }, function(root)
        register_skills(root)
        T.eq(build(root).returncode, 0)
        local report = json.decode(posix.read_file(posix.join(root, "knowledge/coverage.json")))
        T.eq(report.cells[2].paths, { "index.html" })
        posix.write_file(posix.join(root, "knowledge/index.html"), rep_lit(text, 'content="path"', 'content="tutorial"'))
        T.eq(build(root).returncode, 0)
    end)
end)

S.test("invalid enforcement policies fail plainly", function()
    with_fixture("0.40.0", { ["index.html"] = page("Guide") }, function(root)
        local registry = register_skills(root)
        local data = json.decode(posix.read_file(registry))
        for _, value in ipairs({ "use", { "unknown" }, { "use", "use" }, { 1 } }) do
            data.enforce_tracks = value
            posix.write_file(registry, json.encode(data))
            local result = build(root)
            T.eq(result.returncode, 1)
            T.contains(result.stderr, "enforce_tracks")
            T.not_contains(result.stderr, "Traceback")
        end
    end)
end)

S.test("cli-aware tokenisation mirrors the reader", function()
    local function shape(text)
        local toks = search_tokens_mod.tokenize(text)
        local out = {}
        for i = 1, #toks do
            out[i] = { toks[i].raw, toks[i].stem, toks[i].kind }
        end
        return out
    end

    T.eq(shape("pipelines and redirection"), {
        { "pipelines", "pipelin", "word" },
        { "redirection", "redirection", "word" },
    })
    T.eq(shape("--pipe -h"), {
        { "--pipe", "--pipe", "flag" },
        { "-h", "-h", "flag" },
    })
    T.eq(shape("shell.novice 0.71.0"), {
        { "shell.novice", "shell.novice", "id" },
        { "0.71.0", "0.71.0", "version" },
    })
    T.eq(shape("terminal/shell/pipelines.html"), {
        { "terminal/shell/pipelines.html", "terminal/shell/pipelines.html", "path" },
    })
    T.eq(shape("limine-snapper-sync"), {
        { "limine-snapper-sync", "limine-snapper-sync", "word" },
    })
    T.eq(shape("C++"), { { "C++", "c++", "word" } })
    T.eq(shape("how do I pipe"), { { "pipe", "pipe", "word" } })
    T.eq(shape("bullets - pipe."), {
        { "bullets", "bullet", "word" },
        { "pipe", "pipe", "word" },
    })
    T.eq(search_tokens_mod.single_token("two words"), nil)
    T.eq(search_tokens_mod.single_token("the"), nil)
    T.eq(search_tokens_mod.single_token("--pipe").kind, "flag")
end)

S.test("search projection comes from sections and metadata", function()
    local text = rep_lit(
        rep_lit(page("Tokens", "use", "index.html"), "</head>",
            '<meta name="keywords" content="kumquat">' ..
            '<meta name="search-boost" content="quarkboost">' ..
            '<meta name="search-exclude" content="quarkhide"></head>'),
        "</body>", '<h2 id="details">Details</h2><p>kumquat quarkboost quarkhide</p></body>'
    )
    with_fixture("0.90.0", { ["index.html"] = page("Guide"), ["tokens.html"] = text }, function(root)
        T.eq(build(root).returncode, 0)
        local entry = index_map(root)["tokens.html"]
        T.eq(entry.search.boost, { "quarkboost" })
        T.eq(entry.search.exclude, { "quarkhide" })
        local stems = {}
        for i = 1, #entry.search.terms do stems[i] = entry.search.terms[i].stem end
        T.contains(stems, "kumquat")
        T.contains(stems, "quarkboost")
        T.not_contains(stems, "quarkhide")
        local anchor_set = {}
        for i = 1, #entry.search.anchors do
            local a = entry.search.anchors[i]
            anchor_set[a.name .. "\0" .. a.source] = true
        end
        T.eq(anchor_set, {
            ["details\0id"] = true,
            ["Details\0heading"] = true,
            ["Tokens\0heading"] = true,
        })

        local s_lines = split_lines(posix.read_file(posix.join(root, "knowledge/index.search.tsv")))
        local boost, excluded
        for i = 2, #s_lines do
            local row = split_tab(s_lines[i])
            if row[3] == "quarkboost" then boost = row end
            if row[3] == "quarkhide" then excluded = row end
        end
        T.ok(boost ~= nil and excluded ~= nil)
        T.eq(boost[5], "boost")
        T.ok(tonumber(boost[4]) > search_tokens_mod.MAX_QUERY_TOKENS)
        T.eq({ excluded[4], excluded[5] }, { "0", "exclude" })

        local anchors = posix.read_file(posix.join(root, "knowledge/index.anchors.tsv"))
        T.contains(anchors, "tokens.html\tdetails\tid\n")
        T.contains(anchors, "tokens.html\tTokens\theading\n")
    end)
end)

S.test("text terms do not demote authored fields", function()
    local text = rep_lit(page("Kumquat", "use", "index.html"),
        "</body>", "<p>kumquat kumquat kumquat</p></body>")
    with_fixture("0.90.0", { ["index.html"] = page("Guide"), ["kumquat.html"] = text }, function(root)
        T.eq(build(root).returncode, 0)
        local entry = index_map(root)["kumquat.html"]
        local term
        for i = 1, #entry.search.terms do
            if entry.search.terms[i].stem == "kumquat" then term = entry.search.terms[i]; break end
        end
        T.ok(term ~= nil)
        T.eq({ term.source, term.weight }, { "topic", 7 })
    end)
end)

S.test("invalid search metadata is rejected", function()
    local base = rep_lit(page("Tokens", "use", "index.html"),
        "</body>", "<p>quarkboost quarkhide quarkboth</p></body>")
    local cases = {
        { '<meta name="search-boost" content="two words">', "not a single search term" },
        { '<meta name="search-boost" content="absentterm">', "does not appear on the page" },
        { '<meta name="search-boost" content="the">', "not a single search term" },
        { '<meta name="search-boost" content="quarkboth"><meta name="search-exclude" content="quarkboth">',
          "both boosted and excluded" },
    }
    for i = 1, #cases do
        local meta, message = cases[i][1], cases[i][2]
        with_fixture("0.90.0", { ["index.html"] = page("Guide"), ["tokens.html"] = base }, function(root)
            T.eq(build(root).returncode, 0)
            local before = outputs_snap(root)
            posix.write_file(posix.join(root, "knowledge/tokens.html"), rep_lit(base, "</head>", meta .. "</head>"))
            local result = build(root)
            T.eq(result.returncode, 1, result.stderr)
            T.contains(result.stderr, message)
            T.eq(before, outputs_snap(root))
        end)
    end
end)

S.test("block levels validate without adding ladder sections", function()
    for _, tag in ipairs({ "aside", "p", "li", "pre", "details", "div", "table" }) do
        local text = rep_lit(page("Guide"), "</body>",
            string.format('<%s data-level="novice">Shared</%s></body>', tag, tag))
        with_fixture("0.37.1", { ["index.html"] = text }, function(root)
            T.eq(build(root).returncode, 0)
            posix.write_file(posix.join(root, "knowledge/index.html"),
                rep_lit(text, 'data-level="novice"', 'data-level="bogus"'))
            local result = build(root)
            T.neq(result.returncode, 0)
            T.contains(result.stdout .. result.stderr, "unknown data-level")
            posix.write_file(posix.join(root, "knowledge/index.html"),
                rep_lit(text, 'data-level="novice"', 'data-level="expert"'))
            T.eq(build(root).returncode, 0)
        end)
    end
end)

S.test("layered pages and ladders", function()
    local shared = rep_lit(page("Guide"), 'content="novice"', 'content="novice, learner, expert"')
    local body = '<aside data-level="novice">Hint</aside>' ..
        '<p data-level="learner">Model</p>' ..
        '<table data-level="expert"><tr><td>Reference</td></tr></table>' ..
        '<section class="quiz" data-level="novice"><h3>Quiz</h3></section>'
    with_fixture("0.37.1", { ["index.html"] = rep_lit(shared, "</body>", body .. "</body>") }, function(root)
        T.eq(build(root).returncode, 0)
        local ladder = ""
        for _, level in ipairs({ "novice", "learner", "expert" }) do
            ladder = ladder .. string.format('<section data-level="%s"><h2>%s</h2></section>', level, level)
        end
        posix.write_file(posix.join(root, "knowledge/index.html"), rep_lit(shared, "</body>", ladder .. body .. "</body>"))
        T.eq(build(root).returncode, 0)
    end)
end)

S.test("make rechecks edits and page inventory at any depth", function()
    with_make_fixture(function(root)
        make_ok(root, "corpus")
        local p = posix.join(root, "knowledge/use/index.html")
        local st = posix.stat(p)
        posix.write_file(p, rep_lit(posix.read_file(p), "Using summary", "Edited summary"))
        set_utime(p, st.atime_sec, st.atime_nsec, st.mtime_sec, st.mtime_nsec)
        make_ok(root, "corpus")
        T.eq(index_map(root)["use/index.html"].summary, "Edited summary")

        local deep = posix.join(root, "knowledge/use/deep/nested/task.html")
        posix.makedirs(posix.dirname(deep))
        posix.write_file(deep, page("Task", "use", "use/index.html", { { "use/index.html", "Using" } }))
        make_ok(root, "corpus")
        T.ok(index_map(root)["use/deep/nested/task.html"] ~= nil)

        local renamed = posix.join(posix.dirname(deep), "renamed.html")
        assert(posix.rename(deep, renamed))
        make_ok(root, "corpus")
        T.eq(index_map(root)["use/deep/nested/task.html"], nil)
        T.ok(index_map(root)["use/deep/nested/renamed.html"] ~= nil)

        assert(posix.unlink(renamed))
        make_ok(root, "corpus")
        T.eq(index_map(root)["use/deep/nested/renamed.html"], nil)
    end)
end)

S.test("make refreshes git metadata and dirty marker after commits", function()
    with_make_fixture(function(root)
        run_git(root, nil, "init", "-q")
        run_git(root, nil, "add", ".")
        run_git(root, nil, "commit", "-qm", "Initial pages")
        make_ok(root, "corpus")
        run_git(root, nil, "add", "knowledge")
        run_git(root, nil, "commit", "-qm", "Record indexes")
        make_ok(root, "corpus")
        local marker = posix.join(root, "knowledge/.build_id")
        local function read_marker() return (posix.read_file(marker) or ""):match("^%s*(.-)%s*$") end
        T.eq(read_marker(), run_git(root, nil, "rev-parse", "--short", "HEAD"))

        local p = posix.join(root, "knowledge/use/index.html")
        posix.write_file(p, rep_lit(posix.read_file(p), "Using summary", "New summary"))
        make_ok(root, "corpus")
        T.ok(read_marker():sub(-6) == "-dirty")
        local before = posix.stat(p)
        run_git(root, nil, "add", "knowledge/use/index.html")
        run_git(root, "2026-10-19T13:45:00+00:00", "commit", "-qm", "Edit a page")
        local after = posix.stat(p)
        T.eq({ after.mtime_sec, after.mtime_nsec }, { before.mtime_sec, before.mtime_nsec })
        make_ok(root, "corpus")
        local entry = index_map(root)["use/index.html"]
        T.eq(entry.rev, 2)
        T.eq(entry.updated, "2026-10-19 13:45")
        -- Rewritten indexes themselves keep the build dirty until committed.
        T.ok(read_marker():sub(-6) == "-dirty")
        run_git(root, nil, "add", "knowledge")
        run_git(root, nil, "commit", "-qm", "Refresh indexes")
        make_ok(root, "corpus")
        T.is_false(read_marker():sub(-6) == "-dirty")
        T.eq(run_git(root, nil, "status", "--porcelain"), "")

        local names = {}
        for i = 1, #INDEXES do names[i] = INDEXES[i] end
        names[#names + 1] = ".build_id"
        local stable = outputs_snap(root, names)
        make_ok(root, "corpus")
        T.eq(outputs_snap(root, names), stable)
        for i = 1, #names do
            local name = names[i]
            assert(posix.unlink(posix.join(root, "knowledge", name)))
            make_ok(root, "corpus")
            T.eq(posix.read_file(posix.join(root, "knowledge", name)), stable[name][1])
        end
    end)
end)

S.test("unchanged archive build preserves outputs without git", function()
    with_make_fixture(function(root)
        make_ok(root, "corpus")
        for i = 1, #INDEXES do
            set_utime(posix.join(root, "knowledge", INDEXES[i]), 1, 0, 1, 0)
        end
        local before = outputs_snap(root)
        make_ok(root, "corpus")
        T.eq(outputs_snap(root), before)
        T.is_false(posix.exists(posix.join(root, "knowledge/.build_id")))
    end)
end)

S.test("parallel and direct index targets share one generation", function()
    with_make_fixture(function(root)
        local targets = {}
        for i = 1, #INDEXES do targets[i] = "knowledge/" .. INDEXES[i] end
        local result = make_ok(root, "-j8", "corpus", table.unpack(targets))
        T.eq(count_substr(result.stdout, "indexes current."), 1)
        for i = 1, #targets do
            local target = targets[i]
            assert(posix.unlink(posix.join(root, target)))
            local r = make_ok(root, target)
            T.ok(posix.is_file(posix.join(root, target)))
            T.eq(count_substr(r.stdout, "indexes current."), 1)
        end
    end)
end)

S.test("invalid metadata fails make without changing outputs", function()
    with_make_fixture(function(root)
        make_ok(root, "corpus")
        local before = outputs_snap(root)
        local p = posix.join(root, "knowledge/use/index.html")
        posix.write_file(p, rep_lit(posix.read_file(p), 'content="index.html"', 'content="missing.html"'))
        local result = run_make(root, "corpus")
        T.neq(result.code, 0)
        T.contains(result.stderr, "does not name an existing page")
        T.eq(outputs_snap(root), before)
    end)
end)

S.test("corpus-and-test regenerates before checks", function()
    with_make_fixture(function(root)
        posix.makedirs(posix.join(root, "tests"))
        posix.write_file(posix.join(root, "tests/__init__.py"), "")
        for _, base in ipairs({
            "test_lint_corpus",
            "test_build_index",
            "test_component_coverage",
            "test_corpus_pipeline",
            "test_glossary_index",
            "test_corpus_metrics",
            "test_volume_manifests",
            "test_keybinding_reference",
        }) do
            posix.write_file(posix.join(root, "tests", base .. ".py"),
                "from pathlib import Path\nimport unittest\n" ..
                "class Check(unittest.TestCase):\n" ..
                "    def test_generated_index_exists(self):\n" ..
                "        self.assertTrue(Path('knowledge/index.json').is_file())\n")
            posix.write_file(posix.join(root, "tests", base .. ".lua"),
                "package.path = 'tools/lib/?.lua;' .. package.path\n" ..
                "local T = require('test')\nlocal posix = require('tam.posix')\n" ..
                "local S = T.suite('" .. base .. "')\n" ..
                "S.test('generated index exists', function() T.ok(posix.is_file('knowledge/index.json')) end)\n" ..
                "return S\n")
        end
        posix.copy_file(posix.join(REPO, "tools/lint-corpus.lua"), posix.join(root, "tools/lint-corpus.lua"))
        posix.makedirs(posix.join(root, "src"))
        posix.write_file(posix.join(root, "src/html_entities.inc"),
            [[static const html_entity_t html_entities[] = {{"amp", 38, 0}};]])
        for _, name in ipairs({ "render.c", "tam.c", "install.c" }) do
            posix.copy_file(posix.join(REPO, "src", name), posix.join(root, "src", name))
        end
        local reader = posix.join(root, "reader")
        posix.write_file(reader, '#!/bin/sh\nprintf "Page\\nRev 1 Last updated 2026-11-11 12:00\\n"\n')
        posix.chmod(reader, tonumber("755", 8))
        local guide = posix.join(root, "tests/guide.sh")
        posix.write_file(guide, "#!/bin/sh\nset -eu\ntest -f knowledge/index.tsv\necho 'guide checked'\n")
        posix.chmod(guide, tonumber("755", 8))
        posix.write_file(posix.join(root, "tools/check-repo.lua"), "print('repo checked')\n")

        local result = make_ok(root, "-j8", "corpus-and-test", "TAM_READER=" .. reader, "SKIP_COVERAGE_CHECK=1")
        T.contains(result.stdout, "checks passed")
        T.contains(result.stdout, "repo checked")
        T.ok(result.stdout:find("checks passed", 1, true) < result.stdout:find("repo checked", 1, true))

        local r2 = run_make(root, "test-corpus")
        T.neq(r2.code, 0)
        T.contains(r2.stderr, "No rule to make target")

        local p = posix.join(root, "knowledge/use/index.html")
        posix.write_file(p, rep_lit(posix.read_file(p), 'content="index.html"', 'content="missing.html"'))
        local r3 = run_make(root, "corpus-and-test", "TAM_READER=" .. reader, "SKIP_COVERAGE_CHECK=1")
        T.neq(r3.code, 0)
        T.not_contains(r3.stdout, "lint ran after generation")
    end)
end)

S.test("five tracks and hierarchy are additive without changing tsv", function()
    local tracks = { "install", "learn", "use", "maintain", "improve" }
    local track_set = {}
    local docs = { ["index.html"] = page("Guide") }
    for i = 1, #tracks do
        local track = tracks[i]
        track_set[track] = true
        local title = track:sub(1, 1):upper() .. track:sub(2)
        docs[track .. "/index.html"] = page(title, track, "index.html")
    end
    with_fixture("0.31.0", docs, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local knowledge = posix.join(root, "knowledge")
        local rows = split_lines(posix.read_file(posix.join(knowledge, "index.tsv")))
        T.eq(#split_tab(rows[1]), 9)
        T.eq(#split_tab(rows[2]), 9)
        local data = index_map(root)
        for i = 1, #tracks do
            T.ok(track_set[data[tracks[i] .. "/index.html"].track])
        end
        T.eq(data["maintain/index.html"].parent, "index.html")
        T.ok(data["index.html"].parent == nil or data["index.html"].parent == json.null)
        local parents = split_lines(posix.read_file(posix.join(knowledge, "index.parents.tsv")))
        T.eq(parents[1], "path\tparent")
        T.contains(parents, "maintain/index.html\tindex.html")
    end)
end)

S.test("old three-track corpus uses directory fallback", function()
    local docs = {
        ["index.html"] = page("Guide"),
        ["use/index.html"] = page("Using", "use"),
        ["use/task.html"] = page("Task", "use", nil, { { "use/index.html", "Using" } }, "using"),
        ["maintain/index.html"] = page("Maintaining", "maintain"),
        ["improve/index.html"] = page("Improving", "improve"),
    }
    with_fixture("0.30.0", docs, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local rows = split_lines(posix.read_file(posix.join(root, "knowledge/index.tsv")))
        local cols = split_tab(rows[1])
        T.eq({ cols[1], cols[2], cols[3], cols[4], cols[5], cols[6], cols[7], cols[8], cols[9] }, {
            "topic", "path", "title", "summary", "keywords", "track", "prereqs", "rev", "updated",
        })
        local data = index_map(root)
        T.eq(data["use/task.html"].parent, "use/index.html")
        T.eq(data["use/task.html"].topic, "task")
        T.eq(data["use/task.html"].levels, { "novice" })
        T.eq(data["use/task.html"].prereqs, { "using" })
    end)
end)

S.test("topic that is not a slug is rejected", function()
    with_fixture("0.31.0", {
        ["index.html"] = page("Guide"),
        ["use/index.html"] = rep_lit(page("Using", "use", "index.html"), 'content="using"', 'content="using tam"'),
    }, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "topic 'using tam' is not a slug")
    end)
end)

S.test("missing and cyclic parents are rejected", function()
    with_fixture("0.31.0", {
        ["index.html"] = page("Guide"),
        ["use/index.html"] = page("Using", "use", "absent.html"),
    }, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "does not name an existing page")
    end)

    with_fixture("0.31.0", {
        ["index.html"] = page("Guide"),
        ["use/index.html"] = page("Using", "use", "use/task.html"),
        ["use/task.html"] = page("Task", "use", "use/index.html"),
    }, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "contains a cycle")
    end)
end)

S.test("parent part track mismatch is rejected", function()
    with_fixture("0.31.0", {
        ["index.html"] = page("Guide"),
        ["maintain/index.html"] = page("Maintaining", "maintain", "index.html"),
        ["use/task.html"] = page("Task", "improve", "maintain/index.html", { { "maintain/index.html", "Maintaining" } }),
    }, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "does not match parent part")
    end)
end)

S.test("duplicate topic is rejected", function()
    with_fixture("0.81.0", {
        ["index.html"] = page("Guide"),
        ["use/first.html"] = rep_lit(page("First", "use", "index.html"), 'content="first"', 'content="displays"'),
        ["maintain/second.html"] = rep_lit(page("Second", "maintain", "index.html"), 'content="second"', 'content="displays"'),
    }, function(root)
        local result = build(root)
        T.neq(result.returncode, 0)
        T.contains(result.stderr, "duplicate topic 'displays'")
    end)
end)

S.test("meta paths build sidecar and validate steps", function()
    local path_a = rep_lit(page("Shell Basics", "learn", "index.html"), "</head>", '<meta name="kind" content="path"></head>')
    local path_b = rep_lit(page("Rescue Flow", "learn", "index.html"), "</head>", '<meta name="kind" content="path"></head>')
    local shared = rep_lit(page("Pipelines", "use", "index.html"), "</head>", '<meta name="paths" content="shell-basics:2, rescue-flow:1"></head>')
    local first = rep_lit(page("Prompt", "use", "index.html"), "</head>", '<meta name="paths" content="shell-basics:1"></head>')
    with_fixture("0.81.0", {
        ["index.html"] = page("Guide"),
        ["learn/paths/shell-basics.html"] = path_a,
        ["learn/paths/rescue-flow.html"] = path_b,
        ["use/pipelines.html"] = shared,
        ["use/prompt.html"] = first,
    }, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local tsv = posix.read_file(posix.join(root, "knowledge/index.paths.tsv"))
        local lines = split_lines(tsv)
        T.eq(#split_tab(lines[1]), 11)
        T.eq(lines[1], "record\tpath_id\targ1\targ2\targ3\targ4\tcategory\torder\toutcome\tprerequisites\ttime")
        T.contains(tsv, "P\tshell-basics\tShell Basics\tlearn/paths/shell-basics.html")
        local old_row
        for i = 1, #lines do
            if lines[i]:sub(1, 15) == "P\tshell-basics\t" then old_row = split_tab(lines[i]); break end
        end
        T.ok(old_row ~= nil)
        T.eq({ old_row[7], old_row[8], old_row[9], old_row[10], old_row[11] }, { "", "", "", "", "" })
        T.contains(tsv, "S\tshell-basics\t1\tuse/prompt.html\tPrompt")
        T.contains(tsv, "S\tshell-basics\t2\tuse/pipelines.html\tPipelines")
        T.contains(tsv, "S\trescue-flow\t1\tuse/pipelines.html\tPipelines")

        local bad_cases = {
            { "missing-path:1", "unknown learning path 'missing-path'" },
            { "shell-basics", "must be '<path-id>:<step>'" },
            { "shell-basics:0", "must be a positive integer" },
            { "shell-basics:1, shell-basics:2", "duplicate path ID 'shell-basics'" },
            { "shell-basics:1", "duplicate step 1 on path 'shell-basics'" },
        }
        for i = 1, #bad_cases do
            posix.write_file(posix.join(root, "knowledge/use/pipelines.html"),
                rep_lit(shared, "shell-basics:2, rescue-flow:1", bad_cases[i][1]))
            local bad = build(root)
            T.eq(bad.returncode, 1)
            T.contains(bad.stderr, bad_cases[i][2])
        end
    end)
end)

S.test("path presentation projects fields and sorts paths", function()
    local function path_page(title, category, order, opening)
        return rep_lit(
            rep_lit(page(title, "learn", "index.html"), "</head>",
                '<meta name="kind" content="path">' ..
                '<meta name="path-category" content="' .. category .. '">' ..
                '<meta name="path-order" content="' .. tostring(order) .. '"></head>'),
            "</body>", opening .. PATH_BODY .. "</body>"
        )
    end
    local goal_opening = rep_lit(PATH_OPENING, "none beyond reading.", '<a href="learn/paths/other.html">Other</a>.')
    local documents = {
        ["index.html"] = page("Guide"),
        ["help/manuals.html"] = page("Manuals", "help", "index.html"),
        ["use/first.html"] = page("First", "use", "index.html"),
        ["use/second.html"] = page("Second", "use", "index.html"),
        ["use/third.html"] = page("Third", "use", "index.html"),
        ["learn/paths/goal.html"] = path_page("Goal", "connect", 2, goal_opening),
        ["learn/paths/other.html"] = path_page("Other", "start-here", 1, PATH_OPENING),
    }
    with_fixture("0.139.0", documents, function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
        local lines = split_lines(posix.read_file(posix.join(root, "knowledge/index.paths.tsv")))
        local rows, ids = {}, {}
        local goal
        for i = 1, #lines do
            if lines[i]:sub(1, 2) == "P\t" then
                local row = split_tab(lines[i])
                rows[#rows + 1] = row
                ids[#ids + 1] = row[2]
                if row[2] == "goal" then goal = row end
            end
        end
        T.eq(ids, { "other", "goal" })
        T.ok(goal ~= nil)
        T.eq(goal[7], "connect")
        T.eq(goal[8], "2")
        T.eq(goal[9], "Read three pages in order.")
        T.eq(goal[10], '<a href="tam:path?id=other">Other</a>.')
        T.eq(goal[11], "About 30 minutes, including checkpoints and the capstone.")
        local entry = index_map(root)["learn/paths/goal.html"]
        T.eq(entry.path_category, "connect")
        T.eq(entry.path_order, "2")
    end)
end)

S.test("path presentation rejects bad category or order", function()
    local base = path_documents()["learn/paths/goal.html"]
    local cases = {
        { '<meta name="path-category" content="bad"><meta name="path-order" content="1">',
          "unknown path category 'bad'" },
        { '<meta name="path-category" content="start-here"><meta name="path-order" content="0">',
          "path order must be a positive integer" },
        { '<meta name="path-category" content="start-here"><meta name="path-order" content="two">',
          "path order must be a positive integer" },
    }
    for i = 1, #cases do
        local docs = path_documents()
        docs["learn/paths/goal.html"] = rep_lit(base, "</head>", cases[i][1] .. "</head>")
        with_fixture("0.139.0", docs, function(root)
            local result = build(root)
            T.eq(result.returncode, 1)
            T.contains(result.stderr, cases[i][2])
        end)
    end
end)

S.test("path contract accepts a conforming page", function()
    with_fixture("0.82.0", path_documents(), function(root)
        local result = build(root)
        T.eq(result.returncode, 0, result.stderr)
    end)
end)

S.test("path contract is not retroactive before 0.82", function()
    local body = rep_lit(rep_lit(PATH_BODY, "<h2>Stage 2: Second</h2>", ""), "<h2>Stage 3: Third</h2>", "")
    with_fixture("0.81.0", path_documents(body), function(root)
        T.eq(build(root).returncode, 0)
    end)
end)

S.test("path contract rejects each broken shape", function()
    local cases = {
        { "two stages",
          function(body) return rep_lit(body, "<h2>Stage 3: Third</h2>", "") end,
          "path needs three to six stages" },
        { "link without a lens",
          function(body) return rep_lit(body, 'href="use/first.html?level=1"', 'href="use/first.html"', 1) end,
          "needs a ?level=0-3 lens" },
        { "link with a bad lens",
          function(body) return rep_lit(body, 'use/first.html?level=1', 'use/first.html?level=7', 1) end,
          "needs a ?level=0-3 lens" },
        { "five steps in one stage",
          function(body)
              return rep_lit(body,
                  '<li><a href="use/first.html?level=1">First</a></li>',
                  '<li><a href="use/first.html?level=1">First</a></li>' ..
                  string.rep('<li><a href="use/second.html?level=1">More</a></li>', 4), 1)
          end,
          "needs one to four page steps" },
        { "missing step page",
          function(body) return rep_lit(body, 'use/first.html?level=1', 'use/absent.html?level=1', 1) end,
          "does not name an existing page" },
        { "stage without a quiz",
          function(body) return rep_lit(body, STAGE_TWO_QUIZ, "") end,
          "stage 2 needs a checkpoint quiz", "warn" },
        { "quiz without a question",
          function(body) return rep_lit(body, "<summary>Which page?</summary>", "<summary></summary>") end,
          "quiz needs a question summary", "warn" },
        { "quiz without an answer",
          function(body)
              return rep_lit(body, STAGE_ONE_QUIZ, '<details class="q"><summary>Which page?</summary></details>')
          end,
          "quiz needs an answer", "warn" },
        { "capstone without a solution",
          function(body) return rep_lit(body, CAPSTONE_SOLUTION, "") end,
          "capstone needs exactly one folded solution" },
        { "capstone with two solutions",
          function(body) return rep_lit(body, CAPSTONE_SOLUTION, CAPSTONE_SOLUTION .. CAPSTONE_SOLUTION) end,
          "capstone needs exactly one folded solution" },
        { "missing capstone heading",
          function(body) return rep_lit(body, "<h2>Capstone: Put it together</h2>", "<h2>Practice</h2>") end,
          "path needs exactly one capstone heading" },
        { "next paths without a link",
          function(body)
              return rep_lit(body, '<li><a href="use/first.html?level=1">First again</a></li>', "<li>More later.</li>")
          end,
          "Next paths needs at least one internal link", "warn" },
        { "missing next paths heading",
          function(body) return rep_lit(body, "<h2>Next paths</h2>", "<h2>Afterwards</h2>") end,
          "path needs one Next paths heading" },
    }
    for i = 1, #cases do
        local label, mutate, message, severity = cases[i][1], cases[i][2], cases[i][3], cases[i][4] or "error"
        with_fixture("0.82.0", path_documents(mutate(PATH_BODY)), function(root)
            local result = build(root)
            if severity == "warn" then
                T.eq(result.returncode, 0, label .. ": " .. result.stdout .. result.stderr)
                T.contains(result.stdout, message, label)
            else
                T.eq(result.returncode, 1, label .. ": " .. result.stdout)
                T.contains(result.stderr, message, label)
            end
            T.not_contains(result.stdout .. result.stderr, "Traceback", label)
        end)
    end
end)

S.test("path rejects each broken opening field", function()
    local cases = {
        { "missing outcome",
          function(opening) return rep_lit(opening, "<p><strong>Outcome:</strong> Read three pages in order.</p>", "") end,
          "path opening needs a outcome line" },
        { "empty outcome",
          function(opening) return rep_lit(opening, "Read three pages in order.", "") end,
          "path opening needs a outcome line" },
        { "missing prerequisites",
          function(opening) return rep_lit(opening, "<p><strong>Prerequisites:</strong> none beyond reading.</p>", "") end,
          "path opening needs a prerequisites line" },
        { "bad prerequisite link",
          function(opening) return rep_lit(opening, "none beyond reading.", '<a href="use/absent.html">Absent</a>') end,
          "prerequisite link", "error" },
        { "missing time",
          function(opening)
              return rep_lit(opening, "<p><strong>Time:</strong> About 30 minutes, including checkpoints and the capstone.</p>", "")
          end,
          "path opening needs a time line" },
        { "wrong time",
          function(opening) return rep_lit(opening, "About 30 minutes", "About 45 minutes") end,
          "time should be about 30 minutes for 3 stages", "error" },
        { "missing stuck note",
          function(opening)
              local p = opening:find("<aside", 1, true)
              return p and opening:sub(1, p - 1) or opening
          end,
          "path opening needs an If you're stuck note" },
        { "stuck note without note class",
          function(opening) return rep_lit(opening, 'class="note"', 'class="tip"') end,
          "path opening needs an If you're stuck note" },
        { "stuck note without its label",
          function(opening) return rep_lit(opening, "<strong>If you're stuck:</strong>", "<strong>Help:</strong>") end,
          "path opening needs an If you're stuck note" },
        { "stuck note without manuals command",
          function(opening) return rep_lit(opening, " with <code>tam man &lt;command&gt;</code>,", "") end,
          "failure branch needs manuals" },
        { "stuck note without manuals page",
          function(opening) return rep_lit(opening, '<a href="help/manuals.html">program manuals</a>', "the manuals") end,
          "failure branch needs manuals page" },
        { "stuck note without built-in help",
          function(opening) return rep_lit(opening, "<code>tam help</code>, or", "or") end,
          "failure branch needs built-in help" },
        { "stuck note without search",
          function(opening) return rep_lit(opening, "\n<code>tam search -- &lt;term&gt;</code>", "") end,
          "failure branch needs search" },
    }
    for i = 1, #cases do
        local label, mutate, message, severity = cases[i][1], cases[i][2], cases[i][3], cases[i][4] or "warn"
        with_fixture("0.82.0", path_documents(nil, mutate(PATH_OPENING)), function(root)
            local result = build(root)
            if severity == "error" then
                T.eq(result.returncode, 1, label .. ": " .. result.stdout)
                T.contains(result.stderr, message, label)
            else
                T.eq(result.returncode, 0, label .. ": " .. result.stdout .. result.stderr)
                T.contains(result.stdout, message, label)
            end
            T.not_contains(result.stdout .. result.stderr, "Traceback", label)
        end)
    end
end)

S.test("path rejects a checkpoint without expected state", function()
    local body = rep_lit(PATH_BODY,
        "<p><strong>Expected sandbox state:</strong> No sandbox in this stage; " ..
        "no simulated files or output are expected.</p>", "")
    with_fixture("0.82.0", path_documents(body), function(root)
        local result = build(root)
        -- Relaxed validations now produce warnings (exit code 0) instead of errors
        T.eq(result.returncode, 0, result.stdout)
        local output = result.stdout .. result.stderr
        T.contains(output, "checkpoint 1 needs an expected sandbox state")
        T.not_contains(output, "Traceback")
    end)
end)

S.test("path steps must be contiguous from one", function()
    local documents = path_documents()
    for _, pair in ipairs({ { "use/second.html", 2 }, { "use/third.html", 4 } }) do
        local rel, step = pair[1], pair[2]
        documents[rel] = rep_lit(documents[rel], "</head>",
            string.format('<meta name="paths" content="goal:%d"></head>', step))
    end
    with_fixture("0.82.0", documents, function(root)
        local result = build(root)
        -- Structural error: should still be an error
        T.eq(result.returncode, 1, result.stdout)
        T.contains(result.stderr, "steps [2, 4] are not contiguous from 1")
    end)
end)

if arg and arg[0] and arg[0]:match("test_build_index%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
