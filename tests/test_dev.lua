-- Behavioral and fixture tests for tools/dev.lua (TCK11).
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../tools/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local ffi = require("ffi")
local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")
local T = require("test")
local dev_mod = require("dev")
local dev_context = require("dev.context")
local dev_exec = require("dev.exec")
local dev_claim = require("dev.claim")

local C = posix.C
local REPO = assert(posix.realpath(script_dir .. "/.."))
local DEV_SCRIPT = REPO .. "/tools/dev.lua"
local BUILDER = REPO .. "/tools/build-index.lua"

local ROADMAP_TEMPLATE = [[# tam Roadmap

**Reviewed:** 2026-10-20. **Owner:** Fred (developer).
**Current Command Version:** `0.32.0`. **Current Corpus Version:** `0.33.6`.

## 2. Current state and follow-up

| Branch | Command / corpus | Meaning |
| --- | --- | --- |
| `dev` | 0.32.0 / 0.33.6 | Newest source; installed only in the developer's `~/.local` prefix. |

## 3. Delivered history

| Version | Milestone / Focus | Status | Key Delivered Capabilities |
| :--- | :--- | :--- | :--- |
| **0.32.0 command / 0.33.5 corpus** | Home-row pager keys | Done (2026-10-20) | Home-row navigation. |
| **0.33.6 corpus** | Guide root index wording | Done (2026-10-20) | Retitled Guide root index. |

## 4. Deferred direction, without reserved versions

| Idea | Note |
| --- | --- |
| Something later | Not scheduled. |
]]

local DEVELOPMENT_TEMPLATE = [[# tam development plan

## Decision record

Entries are dated historical decisions; the current sections and roadmap above
resolve superseded schedules. Do not execute a former plan from this history.

- **2026-10-20:** Existing decision entry.
]]

local VERSION_H_TEMPLATE = [[#ifndef TAM_VERSION_H
#define TAM_VERSION_H

#define TAM_COMMAND_NAME            "tam"
#define TAM_COMMAND_VERSION         "0.32.0"

#endif
]]

local RUN_SH_TEMPLATE = [[#!/bin/sh
set -eu
"$TAM" --version | grep -q '^tam command 0.32.0' || exit 1
]]

local function make_fixture_makefile()
    return ([[PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin

.PHONY: all command corpus test corpus-and-test libtam-check install

all: command corpus

libtam-check:
	@true

command:
	@mkdir -p build
	@printf '#!/bin/sh\necho "tam command 0.32.0"\n' > build/tam
	@chmod 755 build/tam

corpus:
	@lua ]] .. BUILDER .. [[ --root .

test:
	@if [ -f fail_test ]; then seq 1 50; exit 1; fi
	@mkdir -p build
	@if [ -n "$(SKIP_COVERAGE_CHECK)" ]; then echo skip > build/coverage_choice; else echo run > build/coverage_choice; fi
	@echo "fixture tests ok"

corpus-check:
	@if [ -f fail_test ]; then seq 1 50; exit 1; fi
	@mkdir -p build
	@if [ -n "$(SKIP_COVERAGE_CHECK)" ]; then echo skip > build/coverage_choice; else echo run > build/coverage_choice; fi
	@if [ -n "$(SKIP_UNIT_TESTS)" ]; then echo skip > build/unit_tests_choice; else echo run > build/unit_tests_choice; fi
	@echo "fixture tests ok"

corpus-identity:
	@lua ]] .. BUILDER .. [[ --root .

check-repo corpus-tool-tests:
	@true

install-corpus:
	@true

install: command corpus
	@mkdir -p $(BINDIR)
	@cp build/tam $(BINDIR)/tam
	@chmod 755 $(BINDIR)/tam
]])
end

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function sample_page(title, track, parent, crumbs)
    track = track or ""
    crumbs = crumbs or {}
    local meta = { '<meta name="track" content="' .. track .. '">' }
    if parent ~= nil then
        meta[#meta + 1] = '<meta name="parent" content="' .. parent .. '">'
    end
    local links = { '<a href="index.html">Guide</a>' }
    for i = 1, #crumbs do
        links[#links + 1] = string.format('<a href="%s">%s</a>', crumbs[i][1], crumbs[i][2])
    end
    local nav = (title == "Guide") and "" or
        ('<nav aria-label="Breadcrumb">' .. table.concat(links, " / ") .. " / " .. title .. "</nav>")
    return string.format(
        '<!doctype html><html><head><title>%s</title>' ..
        '<meta name="topic" content="%s">' ..
        '<meta name="summary" content="%s summary">' ..
        '<meta name="level" content="beginner">%s</head><body>%s<h1>%s</h1></body></html>',
        title, title:lower(), title, table.concat(meta), nav, title
    )
end

local function run_git(root, ...)
    local argv = {
        "git",
        "-c", "user.name=Fred Horch",
        "-c", "user.email=fred@example.invalid",
        "-c", "commit.gpgsign=false",
    }
    local extra = { ... }
    for i = 1, #extra do argv[#argv + 1] = extra[i] end
    local res = proc.run(argv, { cwd = root, capture = true, check = true })
    return trim(res.stdout)
end

local function with_fixture(fn)
    return T.with_tempdir(function(workspace)
        local origin = workspace .. "/origin.git"
        local root = workspace .. "/tam-bud"
        local registry = workspace .. "/coordination"
        local home = workspace .. "/home"
        local dev_prefix = home .. "/.local"
        assert(posix.makedirs(dev_prefix .. "/bin"))
        local installed = dev_prefix .. "/bin/tam"
        assert(posix.write_file(installed, '#!/bin/sh\necho "tam command 0.32.0"\n'))
        assert(posix.chmod(installed, tonumber("755", 8)))

        proc.run({ "git", "init", "--bare", "-q", origin }, { capture = true, check = true })
        assert(posix.makedirs(root .. "/knowledge/use"))
        assert(posix.makedirs(root .. "/src"))
        assert(posix.makedirs(root .. "/tests"))
        assert(posix.makedirs(root .. "/tools"))
        assert(posix.makedirs(root .. "/docs/plans"))

        assert(posix.write_file(root .. "/Makefile", make_fixture_makefile()))
        assert(posix.write_file(root .. "/ROADMAP.md", ROADMAP_TEMPLATE))
        assert(posix.write_file(root .. "/README", "# tam\n"))
        assert(posix.write_file(root .. "/docs/plans/development.md", DEVELOPMENT_TEMPLATE))
        assert(posix.write_file(root .. "/src/version.h", VERSION_H_TEMPLATE))
        assert(posix.write_file(root .. "/VERSION", "0.32.0\n"))
        assert(posix.write_file(root .. "/src/tam.c", "int main(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/tests/run.sh", RUN_SH_TEMPLATE))
        assert(posix.write_file(root .. "/knowledge/version", "0.33.6\n"))
        assert(posix.write_file(root .. "/knowledge/index.html", sample_page("Guide")))
        assert(posix.write_file(root .. "/knowledge/use/index.html", sample_page("Using", "use", "index.html")))
        assert(posix.write_file(root .. "/.gitignore", "build/\nknowledge/.build_id\n__pycache__/\n"))

        run_git(root, "init", "-q", "-b", "dev")
        run_git(root, "remote", "add", "origin", origin)
        run_git(root, "add", ".")
        run_git(root, "commit", "-qm", "Initial commit")
        proc.run({ (arg and arg[-1]) or "lua5.5", BUILDER, "--root", root }, { capture = true, check = true })
        run_git(root, "add", "knowledge")
        run_git(root, "commit", "-qm", "Initial indexes")
        run_git(root, "push", "-q", "-u", "origin", "dev")

        local env = posix.environ()
        env.HOME = home
        env.PATH = (dev_prefix .. "/bin:") .. (env.PATH or "")
        env.TAM_WORK_WORKSPACE = workspace
        env.TAM_WORK_REGISTRY = registry
        env.GIT_CONFIG_NOSYSTEM = "1"
        env.GIT_CONFIG_GLOBAL = "/dev/null"
        env.GIT_AUTHOR_NAME = "Fred Horch"
        env.GIT_AUTHOR_EMAIL = "fred@example.invalid"
        env.GIT_COMMITTER_NAME = "Fred Horch"
        env.GIT_COMMITTER_EMAIL = "fred@example.invalid"

        return fn(root, env, workspace)
    end)
end

local PTY_PROMPTS = {
    "[c]ontinue, [d]iff, [q]uit",
    "[p]atch (default) / [m]inor:",
    "One-line summary:",
    "Run the component coverage gap check? [y/N]:",
    "Run tooling unit tests (test_build_index, etc.)? [y/N]:",
    "Commit subject",
    "Commit body (optional):",
    "Install prefix",
    "Type 'yes' to confirm:",
    "Push dev? [y/N]:",
}

local function run_dev_pty(root, env, inputs, extra_args)
    local argv = { (arg and arg[-1]) or "lua5.5", DEV_SCRIPT, "--root", root }
    if extra_args then
        for i = 1, #extra_args do argv[#argv + 1] = extra_args[i] end
    end
    local pty = proc.pty_spawn(argv, { cwd = root, env = env })
    local feed_idx = 1
    local output = ""
    local sent_for_pos = 0
    local buf = ffi.new("char[4096]")
    local pfd = ffi.new("struct pollfd[1]")
    pfd[0].fd = pty.fd
    pfd[0].events = posix.POLLIN

    while true do
        local rc = C.poll(pfd, 1, 10000)
        if rc <= 0 then
            if rc < 0 and ffi.errno() == posix.EINTR then
                -- retry
            else
                break
            end
        else
            local n = tonumber(C.read(pty.fd, buf, 4096))
            if n > 0 then
                output = output .. ffi.string(buf, n)
                if feed_idx <= #inputs then
                    local tail = output:sub(sent_for_pos + 1)
                    local matched = false
                    for i = 1, #PTY_PROMPTS do
                        if tail:find(PTY_PROMPTS[i], 1, true) then
                            matched = true
                            break
                        end
                    end
                    if matched then
                        local line = inputs[feed_idx] .. "\n"
                        feed_idx = feed_idx + 1
                        pty:write(line)
                        sent_for_pos = #output
                    end
                end
            elseif n == 0 then
                break
            else
                local e = ffi.errno()
                if e ~= posix.EAGAIN and e ~= posix.EINTR then
                    break
                end
            end
        end
    end

    local code = pty:close(15)
    return code, output
end

local function capture_print(fn)
    local buf = {}
    local old_print = _G.print
    _G.print = function(...)
        local parts = {}
        local n = select("#", ...)
        for i = 1, n do parts[i] = tostring(select(i, ...)) end
        buf[#buf + 1] = table.concat(parts, "\t") .. "\n"
    end
    local ok, res = pcall(fn)
    _G.print = old_print
    if not ok then error(res, 0) end
    return table.concat(buf), res
end

local function count_plain(haystack, needle)
    local count = 0
    local pos = 1
    while true do
        local s, e = haystack:find(needle, pos, true)
        if not s then break end
        count = count + 1
        pos = e + 1
    end
    return count
end

local function split_once(s, sep)
    local i, j = s:find(sep, 1, true)
    if not i then return s, nil end
    return s:sub(1, i - 1), s:sub(j + 1)
end

local function copy_env(env, extra)
    local out = {}
    for k, v in pairs(env) do out[k] = v end
    if extra then
        for k, v in pairs(extra) do out[k] = v end
    end
    return out
end

local S = T.suite("test_dev")

-- DevLoopTest ---------------------------------------------------------------

S.test("test_refuses_without_terminal_off_dev_or_during_rebase", function()
    with_fixture(function(root, env)
        local res = proc.run({ (arg and arg[-1]) or "lua5.5", DEV_SCRIPT, "--root", root }, {
            cwd = root,
            env = env,
            capture = true,
        })
        T.neq(res.code, 0)
        T.contains(res.stderr, "stdin and stdout must be terminals")
        T.contains(res.stderr, "Nothing was committed.")

        run_git(root, "checkout", "-qb", "feature")
        local rc, out = run_dev_pty(root, env, {})
        T.neq(rc, 0)
        T.contains(out, "must be on branch 'dev'")

        run_git(root, "checkout", "-q", "dev")
        local rebase_dir = root .. "/.git/rebase-merge"
        assert(posix.mkdir(rebase_dir))
        local rc2, out2 = run_dev_pty(root, env, {})
        T.neq(rc2, 0)
        T.contains(out2, "rebase in progress")
        assert(posix.C.rmdir(rebase_dir) == 0)
    end)
end)

S.test("test_collect_groups_lanes_filters_generated_and_excludes_claimed_paths", function()
    with_fixture(function(root, env)
        local claim_env = copy_env(env, {
            TAM_WORK_OWNER = "claude",
            TAM_WORK_SESSION = "other-session-1",
        })
        proc.run(
            { "tam-work", "begin", "--scope", "src/tam.c", "--note", "agent work" },
            { cwd = root, env = claim_env, capture = true, check = true }
        )

        local using_html = sample_page("Using", "use", "index.html"):gsub("Using summary", "Updated using")
        assert(posix.write_file(root .. "/knowledge/use/index.html", using_html))
        assert(posix.write_file(root .. "/src/tam.c", "int main(void) { return 1; }\n"))
        assert(posix.write_file(root .. "/src/helper.c", "int helper(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/README", "# tam updated\n"))
        assert(posix.write_file(root .. "/knowledge/index.tsv", "dirty generated\n"))
        assert(posix.write_file(root .. "/knowledge/coverage.json", "{}\n"))
        assert(posix.write_file(root .. "/knowledge/component-coverage.json", "{}\n"))
        assert(posix.write_file(root .. "/knowledge/index.skills.tsv", "path\tskills\n"))
        assert(posix.write_file(root .. "/knowledge/.build_id", "dirty-id\n"))
        assert(posix.makedirs(root .. "/build"))
        assert(posix.write_file(root .. "/build/tam", "binary"))
        assert(posix.makedirs(root .. "/tools/__pycache__"))
        assert(posix.write_file(root .. "/tools/__pycache__/x.pyc", "123"))

        local res = proc.run(
            { (arg and arg[-1]) or "lua5.5", DEV_SCRIPT, "--root", root, "--dry-run" },
            { cwd = root, env = env, capture = true }
        )
        T.eq(res.code, 0, res.stdout .. res.stderr)
        T.contains(res.stdout, "Corpus (knowledge/):\n  knowledge/use/index.html")
        T.contains(res.stdout, "Command (src/):\n  src/helper.c (untracked)")
        T.contains(res.stdout, "Other:\n  README")
        T.contains(res.stdout, "Excluded paths (claimed by another session):")
        T.contains(res.stdout, "src/tam.c")
        T.contains(res.stdout, "owner claude")
        T.not_contains(res.stdout, "knowledge/index.tsv")
        T.not_contains(res.stdout, "knowledge/coverage.json")
        T.not_contains(res.stdout, "knowledge/component-coverage.json")
        T.not_contains(res.stdout, "knowledge/index.skills.tsv")
        T.not_contains(res.stdout, "knowledge/.build_id")
        T.not_contains(res.stdout, "build/tam")
        T.not_contains(res.stdout, "__pycache__")
        T.contains(res.stdout, "Corpus version: 0.33.6 -> 0.33.7 (patch, default) or 0.34.0 (minor)")
        T.contains(res.stdout, "Command version: 0.32.0 -> 0.32.1 (patch, default) or 0.33.0 (minor)")
    end)
end)

S.test("test_version_replacements_apply_exactly_once_and_fail_loudly_on_mismatch", function()
    with_fixture(function(root)
        dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20")
        T.eq(trim(posix.read_file(root .. "/knowledge/version")), "0.33.7")
        local roadmap = posix.read_file(root .. "/ROADMAP.md")
        T.contains(roadmap, "**Current Corpus Version:** `0.33.7`.")
        T.contains(roadmap, "| `dev` | 0.32.0 / 0.33.7 |")
        T.contains(roadmap, "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |")

        dev_mod.apply_command_version_edits(root, "0.32.0", "0.33.0", "minor", "Add helper command", "2026-10-20")
        T.eq(posix.read_file(root .. "/VERSION"), "0.33.0\n")
        T.contains(posix.read_file(root .. "/src/version.h"), '"0.33.0"')
        T.contains(posix.read_file(root .. "/tests/run.sh"), "^tam command 0.33.0")
        roadmap = posix.read_file(root .. "/ROADMAP.md")
        T.contains(roadmap, "**Current Command Version:** `0.33.0`.")
        T.contains(roadmap, "| `dev` | 0.33.0 / 0.33.7 |")
        T.contains(roadmap, "| **0.33.0 command** | Add helper command | Done (2026-10-20) | Add helper command |")
        local dev_md = posix.read_file(root .. "/docs/plans/development.md")
        T.contains(dev_md, "- **2026-10-20:** Command 0.33.0 (minor): Add helper command")

        local err1 = T.raises(function()
            dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.8", "Duplicate bump", "2026-10-20")
        end)
        T.ok(dev_mod.is_dev_error(err1))
        local err2 = T.raises(function()
            dev_mod.apply_command_version_edits(root, "0.32.0", "0.33.1", "patch", "Duplicate bump", "2026-10-20")
        end)
        T.ok(dev_mod.is_dev_error(err2))
    end)
end)

S.test("test_history_rows_append_to_the_delivered_history_table", function()
    with_fixture(function(root)
        dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20")
        dev_mod.apply_command_version_edits(root, "0.32.0", "0.32.1", "patch", "Fix helper", "2026-10-20")
        local roadmap = posix.read_file(root .. "/ROADMAP.md")
        local before_h3, after_h3 = split_once(roadmap, "## 3. Delivered history")
        local history, after_h4 = split_once(after_h3, "## 4.")
        local rows = {}
        for line in (history .. "\n"):gmatch("([^\n]*)\n") do
            if line:sub(1, 4) == "| **" then
                rows[#rows + 1] = line
            end
        end
        T.eq({ rows[#rows - 1], rows[#rows] }, {
            "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |",
            "| **0.32.1 command** | Fix helper | Done (2026-10-20) | Fix helper |",
        })
        T.not_contains(before_h3, "0.33.7 corpus")
        T.not_contains(after_h4, "0.33.7 corpus")
        T.contains(roadmap, "\n| **0.32.1 command** | Fix helper | Done (2026-10-20) | Fix helper |\n\n## 4.")
    end)
end)

S.test("test_history_rows_append_after_last_version_row_in_phases_roadmap", function()
    with_fixture(function(root)
        local roadmap_path = root .. "/ROADMAP.md"
        assert(posix.write_file(roadmap_path, [[# tam roadmap

- **Current version:** command `0.32.0` / corpus `0.33.6` (branch `dev`)
- **Current Command Version:** `0.32.0`.
- **Current Corpus Version:** `0.33.6`.

| Branch | Command / corpus | Meaning |
| --- | --- | --- |
| `dev` | 0.32.0 / 0.33.6 | Newest source; installed only in the developer's `~/.local` prefix. |

## Phases and milestones

### Phase P3: Subject library (0.57-0.72 / 0.90-0.140)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.33.6 corpus** | Guide root index wording | Done (2026-10-20) |

### Phase P4: Future horizons (0.73+ / 0.142+)

| Version | Milestone | Status |
| --- | --- | --- |
| **TBD** | Follow-up plans | Deferred |
| **TBD** | Installer execution | Deferred |

## How a milestone is done

Milestones pass checks.
]]))
        dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20")
        local roadmap = posix.read_file(roadmap_path)
        T.contains(roadmap, "| **0.33.7 corpus** | Clarify using index | Done (2026-10-20) | Clarify using index |")
        local _, after_p3 = split_once(roadmap, "### Phase P3")
        local p3_table, after_p4 = split_once(after_p3, "### Phase P4")
        local p4_table = split_once(after_p4, "## How a milestone is done")
        T.contains(p3_table, "| **0.33.7 corpus** |")
        T.not_contains(p4_table, "0.33.7 corpus")
    end)
end)

S.test("test_index_paths_cover_all_makefile_index_outputs", function()
    local makefile = assert(posix.read_file(REPO .. "/Makefile"))
    local chunks = {}
    for line in (makefile .. "\n"):gmatch("([^\n]*)\n") do
        if #chunks == 0 then
            local rhs = line:match("^INDEX%s*:?=%s*(.*)$")
            if rhs then
                chunks[#chunks + 1] = rhs
            end
        elseif chunks[#chunks]:gsub("%s+$", ""):sub(-1) == "\\" then
            local trimmed = chunks[#chunks]:gsub("%s+$", "")
            chunks[#chunks] = trimmed:sub(1, -2) .. line
        else
            break
        end
    end
    T.ok(#chunks > 0, "Makefile INDEX definition not found")
    local make_outputs = {}
    for tok in table.concat(chunks, " "):gmatch("%S+") do
        make_outputs[tok] = true
    end
    local dev_outputs = {}
    for i = 1, #dev_mod.INDEX_PATHS do
        dev_outputs[dev_mod.INDEX_PATHS[i]] = true
    end
    T.eq(dev_outputs, make_outputs, "dev.lua INDEX_PATHS drifted from the Makefile INDEX outputs")
    for p in pairs(dev_outputs) do
        T.ok(dev_mod.GENERATED_EXACT[p], "every step-7 index path must also classify as generated, never edit: " .. p)
    end
end)

S.test("test_version_bump_fails_loudly_without_a_delivered_history_table", function()
    with_fixture(function(root)
        local roadmap_path = root .. "/ROADMAP.md"
        local text = posix.read_file(roadmap_path):gsub("## 3%. Delivered history", "## 3. Shipped", 1)
        assert(posix.write_file(roadmap_path, text))
        local before = {
            ["knowledge/version"] = posix.read_file(root .. "/knowledge/version"),
            ["ROADMAP.md"] = posix.read_file(roadmap_path),
        }
        local err = T.raises(function()
            dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20")
        end, "Delivered history")
        T.ok(dev_mod.is_dev_error(err))
        for rel, content in pairs(before) do
            T.eq(posix.read_file(root .. "/" .. rel), content, rel)
        end
    end)
end)

S.test("test_already_bumped_rerun_adds_a_missing_history_row", function()
    with_fixture(function(root)
        assert(posix.write_file(root .. "/knowledge/version", "0.33.7\n"))
        local roadmap_path = root .. "/ROADMAP.md"
        local rtext = posix.read_file(roadmap_path)
            :gsub("%*%*Current Corpus Version:%*%* `0%.33%.6`%.", "**Current Corpus Version:** `0.33.7`.")
            :gsub("| `dev` | 0%.32%.0 / 0%.33%.6 |", "| `dev` | 0.32.0 / 0.33.7 |")
        assert(posix.write_file(roadmap_path, rtext))

        local changes = {
            paths = { "knowledge/use/index.html", "knowledge/version", "ROADMAP.md" },
            corpus = { "knowledge/use/index.html", "knowledge/version" },
            command = {},
            other = { "ROADMAP.md" },
            untracked = {},
        }
        local out, result
        T.with_patch(dev_context, "read_answer", function() return "Refine using guide" end, function()
            T.with_patch(dev_claim, "step_claim", function() end, function()
                out, result = capture_print(function()
                    return dev_mod.step_versions(root, changes, {}, false, "2026-10-21")
                end)
            end)
        end)
        T.eq(result.corpus_version, "0.33.7")
        T.contains(out, "Added the missing ROADMAP history row for corpus 0.33.7.")
        local roadmap = posix.read_file(roadmap_path)
        T.eq(count_plain(roadmap, "| **0.33.7 corpus** | Refine using guide | Done (2026-10-21) |"), 1)

        T.with_patch(dev_context, "read_answer", function() return "Unused" end, function()
            T.with_patch(dev_claim, "step_claim", function() end, function()
                capture_print(function()
                    dev_mod.step_versions(root, changes, {}, false, "2026-10-22")
                end)
            end)
        end)
        T.eq(posix.read_file(roadmap_path), roadmap)
    end)
end)

S.test("test_version_bump_writes_nothing_when_a_later_copy_has_drifted", function()
    with_fixture(function(root)
        local roadmap_path = root .. "/ROADMAP.md"
        local text = posix.read_file(roadmap_path):gsub("| `dev` | 0%.32%.0 / 0%.33%.6 |", "| `dev` | 0.32.0 / 0.33.5 |")
        assert(posix.write_file(roadmap_path, text))
        local files = { "knowledge/version", "ROADMAP.md", "src/version.h", "tests/run.sh" }
        local before = {}
        for i = 1, #files do before[files[i]] = posix.read_file(root .. "/" .. files[i]) end

        local err = T.raises(function()
            dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20")
        end, "no version file was changed")
        T.ok(dev_mod.is_dev_error(err))
        for rel, content in pairs(before) do
            T.eq(posix.read_file(root .. "/" .. rel), content, rel)
        end
    end)
end)

S.test("test_combined_bump_writes_nothing_when_the_command_copy_has_drifted", function()
    with_fixture(function(root)
        local run_sh = root .. "/tests/run.sh"
        local text = posix.read_file(run_sh):gsub("%^tam command 0%.32%.0", "^tam command 0.31.9")
        assert(posix.write_file(run_sh, text))
        local files = { "knowledge/version", "ROADMAP.md", "src/version.h", "tests/run.sh" }
        local before = {}
        for i = 1, #files do before[files[i]] = posix.read_file(root .. "/" .. files[i]) end

        local texts = {}
        dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20", texts)
        local err = T.raises(function()
            dev_mod.apply_command_version_edits(root, "0.32.0", "0.32.1", "patch", "Fix helper", "2026-10-20", texts)
        end)
        T.ok(dev_mod.is_dev_error(err))
        for rel, content in pairs(before) do
            T.eq(posix.read_file(root .. "/" .. rel), content, rel)
        end
    end)
end)

S.test("test_combined_bump_stages_both_lanes_before_writing", function()
    with_fixture(function(root)
        local texts = {}
        dev_mod.apply_corpus_version_edits(root, "0.33.6", "0.33.7", "Clarify using index", "2026-10-20", texts)
        dev_mod.apply_command_version_edits(root, "0.32.0", "0.33.0", "minor", "Add helper command", "2026-10-20", texts)
        T.eq(trim(posix.read_file(root .. "/knowledge/version")), "0.33.6")
        dev_mod.write_staged(texts)
        T.eq(trim(posix.read_file(root .. "/knowledge/version")), "0.33.7")
        local roadmap = posix.read_file(root .. "/ROADMAP.md")
        T.contains(roadmap, "| `dev` | 0.33.0 / 0.33.7 |")
        T.contains(posix.read_file(root .. "/src/version.h"), '"0.33.0"')
    end)
end)

S.test("test_failed_test_keeps_version_bump_and_rerun_detects_already_bumped", function()
    with_fixture(function(root, env)
        local page_path = root .. "/knowledge/use/index.html"
        assert(posix.write_file(page_path, posix.read_file(page_path):gsub("Using summary", "Updated summary")))
        assert(posix.write_file(root .. "/fail_test", "fail\n"))

        local rc, out = run_dev_pty(root, env, { "c", "p", "Refine using guide", "", "" })
        T.neq(rc, 0)
        T.contains(out, "failed")
        T.contains(out, "Nothing was committed.")
        T.eq(trim(posix.read_file(root .. "/knowledge/version")), "0.33.7")

        local claims_res = proc.run(
            { "tam-work", "status", "--json", "--repo", "tam-bud" },
            { cwd = root, env = env, capture = true, check = true }
        )
        T.eq(json.decode(claims_res.stdout), {})

        assert(posix.C.unlink(root .. "/fail_test") == 0)
        local rc2, out2 = run_dev_pty(root, env, { "c", "", "", "", "", "", "y" })
        T.eq(rc2, 0, out2)
        T.contains(out2, "Corpus: already bumped to 0.33.7")
        T.contains(out2, "Skipping the component coverage gap check for this run.")
        T.contains(out2, "Skipping tooling unit tests for this corpus-only run.")
        T.eq(trim(posix.read_file(root .. "/build/coverage_choice")), "skip")
        T.eq(trim(posix.read_file(root .. "/build/unit_tests_choice")), "skip")
        T.contains(out2, "fixture tests ok")
        T.contains(out2, "Refresh corpus index revisions after")
        T.contains(out2, "Pushed dev to origin.")

        local log_out = run_git(root, "log", "-n", "2", "--format=%s")
        local log_subjects = {}
        for line in (log_out .. "\n"):gmatch("([^\n]*)\n") do
            if line ~= "" then log_subjects[#log_subjects + 1] = line end
        end
        T.ok(log_subjects[1]:sub(1, #"Refresh corpus index revisions after ") == "Refresh corpus index revisions after ")
        T.eq(log_subjects[2], "Refine using guide; corpus 0.33.7")
    end)
end)

S.test("test_install_prefix_guards_and_upstream_ahead_push_skip", function()
    with_fixture(function(root, env, workspace)
        local page_path = root .. "/knowledge/use/index.html"
        assert(posix.write_file(page_path, posix.read_file(page_path):gsub("Using summary", "Another update")))

        local other_clone = workspace .. "/other-clone"
        proc.run(
            { "git", "clone", "-q", "-b", "dev", workspace .. "/origin.git", other_clone },
            { capture = true, check = true }
        )
        assert(posix.write_file(other_clone .. "/README", "# upstream change\n"))
        run_git(other_clone, "add", "README")
        run_git(other_clone, "commit", "-qm", "Upstream commit")
        run_git(other_clone, "push", "-q", "origin", "dev")

        local rc, out = run_dev_pty(root, env, { "c", "p", "Test prefix guard", "", "", "", "", "/usr/local" })
        T.neq(rc, 0)
        T.contains(out, "refusing to install to /usr/local")
        T.contains(out, "Committed before failure:")

        assert(posix.write_file(page_path, posix.read_file(page_path):gsub("Another update", "Third update")))
        local custom_prefix = workspace .. "/custom-prefix"
        assert(posix.makedirs(custom_prefix .. "/bin"))
        assert(posix.copy_file(env.HOME .. "/.local/bin/tam", custom_prefix .. "/bin/tam", true))
        local custom_env = copy_env(env, {
            PATH = (custom_prefix .. "/bin:") .. env.PATH,
        })
        local rc2, out2 = run_dev_pty(
            root,
            custom_env,
            { "c", "p", "Custom prefix install", "y", "", "", "", custom_prefix, "yes" }
        )
        T.eq(rc2, 0, out2)
        T.eq(trim(posix.read_file(root .. "/build/coverage_choice")), "run")
        T.contains(out2, "Upstream has commits not in HEAD; not pushing:")
        T.contains(out2, "Push state: not pushed (upstream has new commits)")
    end)
end)

S.test("test_run_make_stream", function()
    T.with_tempdir(function(root)
        assert(posix.write_file(root .. "/Makefile", "hello:\n\t@echo line 1\n\t@echo line 2\n"))

        local captured = {}
        local fake_stdout = {
            write = function(_, s) captured[#captured + 1] = s end,
            flush = function() end,
        }
        local res
        T.with_patch(io, "stdout", fake_stdout, function()
            res = dev_mod.run_make(root, "hello", { stream = false })
        end)
        T.eq(res.returncode, 0)
        T.eq(res.stdout, "line 1\nline 2\n")
        T.eq(table.concat(captured), "")

        captured = {}
        T.with_patch(io, "stdout", fake_stdout, function()
            res = dev_mod.run_make(root, "hello", { stream = true })
        end)
        T.eq(res.returncode, 0)
        T.eq(res.stdout, "line 1\nline 2\n")
        T.eq(table.concat(captured), "line 1\nline 2\n")
    end)
end)

S.test("test_step_install_lane_targeting", function()
    T.with_tempdir(function(root)
        local fake_bin = root .. "/bin"
        assert(posix.makedirs(fake_bin))
        local fake_tam = fake_bin .. "/tam"
        assert(posix.write_file(fake_tam, "#!/bin/sh\necho 'tam command 0.52.1'\n"))
        assert(posix.chmod(fake_tam, tonumber("755", 8)))

        local calls = {}
        local function fake_run_make(_root, ...)
            local args = { ... }
            calls[#calls + 1] = args
            return { code = 0, returncode = 0, stdout = "", stderr = nil }
        end

        local answers = { root, "yes", root, "yes" }
        local ans_idx = 0
        local function fake_read_answer()
            ans_idx = ans_idx + 1
            return answers[ans_idx]
        end

        local function fake_proc_run()
            return { code = 0, stdout = "tam is " .. fake_tam .. "\ntam command 0.52.1\n", stderr = "" }
        end

        local function has_target(target)
            for i = 1, #calls do
                for j = 1, #calls[i] do
                    if calls[i][j] == target then return true end
                end
            end
            return false
        end

        local corpus_changes = {
            paths = { "knowledge/welcome.html" },
            corpus = { "knowledge/welcome.html" },
            command = {},
            other = { "ROADMAP.md" },
        }
        local command_changes = {
            paths = { "src/pager.c" },
            corpus = {},
            command = { "src/pager.c" },
            other = {},
        }

        T.with_patch(dev_exec, "run_make", fake_run_make, function()
            T.with_patch(dev_context, "read_answer", fake_read_answer, function()
                T.with_patch(proc, "run", fake_proc_run, function()
                    capture_print(function()
                        dev_mod.step_install(root, corpus_changes)
                    end)
                    T.is_false(has_target("command"))
                    T.ok(has_target("install-corpus"))

                    calls = {}
                    capture_print(function()
                        dev_mod.step_install(root, command_changes)
                    end)
                    T.ok(has_target("command"))
                    T.ok(has_target("install-full"))
                    T.is_false(has_target("install-corpus"))
                end)
            end)
        end)
    end)
end)

S.test("test_step_install_corpus_only_without_prefix_bin", function()
    T.with_tempdir(function(root)
        local calls = {}
        local proc_calls = {}
        local function fake_run_make(_root, ...)
            calls[#calls + 1] = { ... }
            return { code = 0, returncode = 0, stdout = "", stderr = nil }
        end
        local answers = { root, "yes" }
        local ans_idx = 0
        local function fake_read_answer()
            ans_idx = ans_idx + 1
            return answers[ans_idx]
        end
        local function fake_proc_run(argv, opts)
            proc_calls[#proc_calls + 1] = { argv = argv, opts = opts }
            return { code = 0, stdout = "tam command 0.79.7\nknowledge corpus 0.152.1 (dev deadbeef0000)\n", stderr = "" }
        end
        local corpus_changes = {
            paths = { "knowledge/welcome.html" },
            corpus = { "knowledge/welcome.html" },
            command = {},
            other = {},
        }
        local dev_build = require("dev.build")
        T.with_patch(dev_exec, "run_make", fake_run_make, function()
            T.with_patch(dev_context, "read_answer", fake_read_answer, function()
                T.with_patch(dev_build, "find_installed_tam", function() return "/usr/bin/tam" end, function()
                    T.with_patch(proc, "run", fake_proc_run, function()
                        capture_print(function()
                            dev_mod.step_install(root, corpus_changes)
                        end)
                        T.eq(calls[1][1], "install-corpus")
                        T.eq(proc_calls[1].argv[1], "/usr/bin/tam")
                        T.eq(proc_calls[1].opts.env.TAM_KNOWLEDGE_DIR, root .. "/share/doc/tamlinux/knowledge")
                    end)
                end)
            end)
        end)
    end)
end)

S.test("test_coverage_gap_check_prompt", function()
    T.with_patch(dev_context, "read_answer", function() return "" end, function()
        T.is_false(dev_mod.prompt_coverage_gap_check())
    end)
    T.with_patch(dev_context, "read_answer", function() return "N" end, function()
        T.is_false(dev_mod.prompt_coverage_gap_check())
    end)
    local seq = { "what", "y" }
    local idx = 0
    T.with_patch(dev_context, "read_answer", function() idx = idx + 1; return seq[idx] end, function()
        capture_print(function()
            T.ok(dev_mod.prompt_coverage_gap_check())
        end)
    end)
end)

S.test("test_unit_tests_prompt", function()
    T.with_patch(dev_context, "read_answer", function() return "" end, function()
        T.is_false(dev_mod.prompt_unit_tests())
    end)
    T.with_patch(dev_context, "read_answer", function() return "n" end, function()
        T.is_false(dev_mod.prompt_unit_tests())
    end)
    local seq = { "invalid", "y" }
    local idx = 0
    T.with_patch(dev_context, "read_answer", function() idx = idx + 1; return seq[idx] end, function()
        capture_print(function()
            T.ok(dev_mod.prompt_unit_tests())
        end)
    end)
end)

S.test("test_step_build_and_test_passes_the_coverage_choice_to_make", function()
    with_fixture(function(root)
        local changes = { corpus = {}, command = {}, other = {} }
        local calls = {}
        local function fake_run_make(...)
            calls[#calls + 1] = { ... }
            return { code = 0, returncode = 0, stdout = "", stderr = nil }
        end

        T.with_patch(dev_context, "read_answer", function() return "n" end, function()
            T.with_patch(dev_exec, "run_make", fake_run_make, function()
                capture_print(function()
                    dev_mod.step_build_and_test(root, changes)
                end)
            end)
        end)
        T.eq(calls, { { root, "test", "SKIP_COVERAGE_CHECK=1", { stream = true } } })

        calls = {}
        T.with_patch(dev_context, "read_answer", function() return "y" end, function()
            T.with_patch(dev_exec, "run_make", fake_run_make, function()
                capture_print(function()
                    dev_mod.step_build_and_test(root, changes)
                end)
            end)
        end)
        T.eq(calls, { { root, "test", { stream = true } } })
    end)
end)

S.test("test_step_build_and_test_corpus_only_lane_targeting", function()
    with_fixture(function(root)
        local changes = {
            corpus = { "knowledge/shell/pipelines.html", "knowledge/version" },
            command = {},
            other = { "ROADMAP.md" },
        }
        local calls = {}
        local function fake_run_make(...)
            calls[#calls + 1] = { ... }
            return { code = 0, returncode = 0, stdout = "", stderr = nil }
        end

        local dev_build = require("dev.build")
        local seq1 = { "n", "n" }
        local idx1 = 0
        T.with_patch(dev_build, "find_installed_tam", function() return "/usr/bin/tam" end, function()
            T.with_patch(dev_context, "read_answer", function() idx1 = idx1 + 1; return seq1[idx1] end, function()
                T.with_patch(dev_exec, "run_make", fake_run_make, function()
                    capture_print(function()
                        dev_mod.step_build_and_test(root, changes)
                    end)
                end)
            end)
        end)
        T.eq(calls, {
            { root, "corpus-check", "TAM_READER=/usr/bin/tam", "SKIP_COVERAGE_CHECK=1", "SKIP_UNIT_TESTS=1", { stream = true } },
            { root, "check-repo", { stream = true } },
        })

        calls = {}
        local seq2 = { "n", "y" }
        local idx2 = 0
        T.with_patch(dev_build, "find_installed_tam", function() return "/usr/bin/tam" end, function()
            T.with_patch(dev_context, "read_answer", function() idx2 = idx2 + 1; return seq2[idx2] end, function()
                T.with_patch(dev_exec, "run_make", fake_run_make, function()
                    capture_print(function()
                        dev_mod.step_build_and_test(root, changes)
                    end)
                end)
            end)
        end)
        T.eq(calls, {
            { root, "corpus-check", "TAM_READER=/usr/bin/tam", "SKIP_COVERAGE_CHECK=1", { stream = true } },
            { root, "corpus-tool-tests", { stream = true } },
            { root, "check-repo", { stream = true } },
        })
    end)
end)

S.test("test_component_coverage_is_index_companion_output", function()
    T.ok(dev_mod.GENERATED_EXACT["knowledge/component-coverage.json"])
    T.contains(dev_mod.INDEX_PATHS, "knowledge/component-coverage.json")
    T.ok(dev_mod.is_generated_path("knowledge/component-coverage.json"))
end)

-- FailureExplanationTest ----------------------------------------------------

local PAGE_CHANGES = {
    corpus = { "knowledge/index.html", "knowledge/version" },
    command = {},
    other = { "ROADMAP.md" },
}

local COMMAND_TEST_OUTPUT =
    "cc -o build/tam src/tam.c\n" ..
    "lua tools/build-index.lua\n" ..
    "tests/run.sh /work/tam/build/tam\n" ..
    "ok - show subcommand\n" ..
    "AssertionError: expected info:dir, got learn/documentation.html\n" ..
    "FAIL: interactive pager link navigation failed\n" ..
    "make: *** [Makefile:115: test] Error 1\n"

local PAGE_CHECK_OUTPUT =
    "tests/run.sh /work/tam/build/tam\n" ..
    "All tam command tests passed.\n" ..
    "lua tools/lint-corpus.lua\n" ..
    "knowledge/use/index.html:12: unclosed <li>\n" ..
    "make: *** [Makefile:118: test] Error 1\n"

S.test("test_page_only_change_failing_a_command_test_points_to_an_agent", function()
    local lines = dev_mod.explain_test_failure(COMMAND_TEST_OUTPUT, PAGE_CHANGES)
    local text = table.concat(lines, "\n")
    T.eq(lines[1], "FAIL: interactive pager link navigation failed")
    T.contains(text, "Failing check: tests/run.sh /work/tam/build/tam")
    T.contains(text, "Your pages are probably fine. Ask an agent")
end)

S.test("test_page_check_failure_asks_for_a_page_fix", function()
    local lines = dev_mod.explain_test_failure(PAGE_CHECK_OUTPUT, PAGE_CHANGES)
    local text = table.concat(lines, "\n")
    T.contains(text, "Failing check: lua tools/lint-corpus.lua")
    T.contains(text, "Fix the page it names")
    T.not_contains(text, "Ask an agent")
end)

S.test("test_timed_corpus_pipeline_failure_is_a_page_check", function()
    local output =
        "==> [start] Corpus checks: lua tools/corpus_pipeline.lua check\n" ..
        "corpus: Error: terminal/shell/index.html: learner anatomy: missing worked example\n" ..
        "==> [failed (1)]  Corpus checks (0.32s)\n" ..
        "make: *** [Makefile:150: corpus-check] Error 1\n"
    local lines = dev_mod.explain_test_failure(output, PAGE_CHANGES)
    T.eq(lines, {
        "Failing check: lua tools/corpus_pipeline.lua check",
        "This check reads the pages. Fix the page it names, then run make dev again.",
    })
end)

S.test("test_command_change_only_names_the_check", function()
    local changes = { corpus = {}, command = { "src/pager.c" }, other = {} }
    local lines = dev_mod.explain_test_failure(COMMAND_TEST_OUTPUT, changes)
    local text = table.concat(lines, "\n")
    T.contains(text, "Failing check: tests/run.sh")
    T.not_contains(text, "Ask an agent")
    T.not_contains(text, "Fix the page")
end)

S.test("test_build_failure_before_tests", function()
    local output = "cc -o build/tam src/tam.c\nsrc/tam.c:1: error\nmake: *** [Makefile:90: build/tam] Error 1\n"
    local lines = dev_mod.explain_test_failure(output, PAGE_CHANGES)
    T.contains(lines, "The build failed before the tests ran.")
    T.contains(table.concat(lines, "\n"), "Ask an agent")
end)

-- ModuleCharacterisationTest ------------------------------------------------

S.test("test_util_helpers", function()
    local util = require("dev.util")
    T.eq(util.trim("  hi \t\n "), "hi")
    T.eq(util.trim(nil), "")
    T.eq(util.split_lines("a\r\nb\nc"), { "a", "b", "c" })
    T.eq(util.split_lines(""), {})
    T.eq(util.split_nul("a\0b\0"), { "a", "b" })
    T.with_tempdir(function(dir)
        local resolved = util.resolve_path(dir .. "/no/such/file.txt")
        T.eq(resolved, assert(posix.realpath(dir)) .. "/no/such/file.txt")
        local bin = dir .. "/tool"
        assert(posix.write_file(bin, "#!/bin/sh\n"))
        assert(posix.chmod(bin, tonumber("755", 8)))
        T.eq(util.which(bin), bin)
        T.eq(util.which("tool", dir), bin)
        T.eq(util.which("missing-tool-xyz", dir), nil)
    end)
end)

S.test("test_repo_scope_and_categorize", function()
    local repo = require("dev.repo")
    T.ok(repo.scope_covers_path("tam-bud", "src/tam.c"))
    T.ok(repo.scope_covers_path("tam-bud/src/", "src/tam.c"))
    T.ok(repo.scope_covers_path("src", "src/tam.c"))
    T.is_false(repo.scope_covers_path("tam-bud/src", "src2/tam.c"))
    local map = {
        ["knowledge/"] = "you edit",
        ["knowledge/index.tsv"] = "generated, never edit",
    }
    T.eq(repo.categorize_path("knowledge/welcome.html", map), "you edit")
    T.eq(repo.categorize_path("knowledge/index.tsv", map), "generated, never edit")
end)

S.test("test_edit_replace_once_and_backreferences", function()
    local edit = require("dev.edit")
    T.with_tempdir(function(dir)
        local p = dir .. "/sample.txt"
        assert(posix.write_file(p, "alpha=1\nbeta=2\n"))
        local texts = {}
        edit.replace_once(texts, p, "^(alpha=)(\\d+)$", "\\g<1>99", true)
        T.eq(texts[p], "alpha=99\nbeta=2\n")
        T.raises(function() edit.replace_once(texts, p, "missing", "x") end)
        assert(posix.write_file(p, "dup\ndup\n"))
        local texts2 = {}
        T.raises(function() edit.replace_once(texts2, p, "dup", "one") end)
    end)
end)

S.test("test_version_files_and_publish_helpers", function()
    local vf = require("dev.version_files")
    local pub = require("dev.publish")
    local a, b, c = vf.parse_semver("1.2.3", "test")
    T.eq({ a, b, c }, { 1, 2, 3 })
    local patch, minor = vf.next_versions("1.2.3", "test")
    T.eq({ patch, minor }, { "1.2.4", "1.3.0" })
    T.raises(function() vf.parse_semver("bad", "test") end)
    T.eq(vf.read_command_version_from_text('#define TAM_COMMAND_VERSION "0.9.1"\n'), "0.9.1")
    T.eq(pub.build_default_subject("Fix bug", nil, nil), "Fix bug")
    T.eq(pub.build_default_subject("Fix bug", "0.2.0", nil), "Fix bug; corpus 0.2.0")
    T.eq(pub.build_default_subject("Fix bug", nil, "0.3.0"), "Fix bug; command 0.3.0")
    T.eq(pub.build_default_subject("Fix bug", "0.2.0", "0.3.0"), "Fix bug; corpus 0.2.0, command 0.3.0")
    T.eq(pub.format_commit_status({}), "Nothing was committed.")
    T.contains(pub.format_commit_status({ { "abc1234", "Fix bug" } }), "abc1234 (Fix bug)")
end)

S.test("test_facade_timer_proxy_synchronizes_with_context", function()
    local old_w, old_n, old_p = dev_context.WORK_SECONDS, dev_context.NETWORK_SECONDS, dev_context.PROMPT_SECONDS
    dev_mod.WORK_SECONDS = 1.5
    dev_mod.NETWORK_SECONDS = 2.5
    dev_mod.PROMPT_SECONDS = 3.5
    T.eq(dev_context.WORK_SECONDS, 1.5)
    T.eq(dev_context.NETWORK_SECONDS, 2.5)
    T.eq(dev_context.PROMPT_SECONDS, 3.5)
    dev_context.reset_timers()
    T.eq(dev_mod.WORK_SECONDS, 0.0)
    T.eq(dev_mod.NETWORK_SECONDS, 0.0)
    T.eq(dev_mod.PROMPT_SECONDS, 0.0)
    dev_context.WORK_SECONDS, dev_context.NETWORK_SECONDS, dev_context.PROMPT_SECONDS = old_w, old_n, old_p
end)

if arg and arg[0] and arg[0]:match("test_dev%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
