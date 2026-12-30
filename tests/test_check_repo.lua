-- Behavioral and fixture tests for tools/check-repo.lua (TCK12).
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../tools/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local T = require("test")

local REPO = assert(posix.realpath(script_dir .. "/.."))
local CHECK_SCRIPT = REPO .. "/tools/check-repo.lua"
local DEV_SCRIPT = REPO .. "/tools/dev.lua"

local check_mod = assert(loadfile(CHECK_SCRIPT))()

local ROADMAP_FIXTURE = [[
# tam Roadmap

**Reviewed:** 2026-10-20. **Owner:** Fred (developer).
**Current Command Version:** `0.32.0`. **Current Corpus Version:** `0.34.0`.

Read the [plan index](docs/plans/README) and [development contract](docs/plans/development.md).

## 2. Delivered history

| Version | Milestone / Focus | Status | Key Delivered Capabilities |
| :--- | :--- | :--- | :--- |
| **0.32.0 command / 0.33.5 corpus** | Home-row pager keys | Done (2026-10-20) | Home-row navigation. |
| **0.34.0 corpus** | POSIX manual page | Done (2026-10-20) | POSIX Programmer's Manual guide. |

## 3. Current state and follow-up

| Branch | Command / corpus | Meaning |
| --- | --- | --- |
| `dev` | 0.32.0 / 0.34.0 | Newest source. |
]]

local DEVELOPMENT_FIXTURE = [[
# tam development plan

**Plan status:** Active
**Reviewed:** 2026-10-20
**Scope:** Living integration contract.
**Authority:** [roadmap](../../ROADMAP.md) and [plan index](README).
**Next action:** Maintain contract.

## Decision record

- **2026-10-20:** Command 0.32.0 (minor): Home-row pager keys.
]]

local DEV_LOOP_FIXTURE = [[
# Developer loop

**Plan status:** In progress
**Reviewed:** 2026-10-20
**Scope:** Tooling.
**Authority:** [development contract](development.md#decision-record).
**Next action:** Developer acceptance.
]]

local PLANS_README_FIXTURE = [[
TAM PLAN INDEX

Plan: Developer loop <dev-loop.md>
  Status: In progress
  Disposition: TCK11 and TCK12 implemented.

Plan: Development contract <development.md>
  Status: Active
  Disposition: Living contract.
]]

local AGENTS_FIXTURE = [[
# Working on tam with an AI agent

See [ROADMAP.md](ROADMAP.md).

## Lanes

| Lane | Paths | Build | Tests |
| --- | --- | --- | --- |
| Command | `src/`, `tests/run.sh` | `make command` | `make test-command` |
| Corpus | `knowledge/`, `tools/` | `make corpus` | `make corpus-and-test` |
| Shared | `Makefile`, `ROADMAP.md`, `README`, `docs/plans/` | | `make test` |
]]

local MAKEFILE_FIXTURE = [[
BUILD := build
SRC   := src/tam.c src/render.c
DEPS  := src/version.h src/render.h
]]

local REPO_MAP_FIXTURE = [[
# Repository map

Categories:

- *you edit* — authored source and docs
- *script edits* — version places updated by the developer loop
- *generated, never edit* — build outputs
- *history, read-only* — historical records

## Entries

- `AGENTS.md` — *you edit*. Agent rules and lane table.
- `Makefile` — *you edit*. Build and test targets.
- `README` — *you edit*. Overview and command reference.
- `ROADMAP.md` — *script edits*. Component versions and delivered history.
- `VERSION` — *script edits*. The command version.
- `build/` — *generated, never edit*. Compiled binary output.
- `docs/` — *you edit*. Project documentation.
- `work/` — *you edit*. Current work records and WHATNOW.
- `work/history/` — *history, read-only*. Per-session provenance records.
- `docs/plans/` — *you edit*. Feature plans and plan index.
- `knowledge/` — *you edit*. HTML corpus pages and version file.
- `src/` — *you edit*. C source and headers.
- `tests/` — *you edit*. Automated test suites.
- `tools/` — *you edit*. Build and verification scripts.
]]

local S = T.suite("test_check_repo")

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function plain_replace(s, old, new)
    local out = {}
    local pos = 1
    local olen = #old
    while true do
        local i = s:find(old, pos, true)
        if not i then
            out[#out + 1] = s:sub(pos)
            break
        end
        out[#out + 1] = s:sub(pos, i - 1)
        out[#out + 1] = new
        pos = i + olen
    end
    return table.concat(out)
end

local function count_lines(s)
    local n = 0
    local pos = 1
    local len = #s
    while pos <= len do
        local nl = s:find("\n", pos, true)
        n = n + 1
        if not nl then break end
        pos = nl + 1
    end
    return n
end

local function with_clean_fixture(fn)
    T.with_tempdir(function(root)
        assert(posix.makedirs(root .. "/src"))
        assert(posix.makedirs(root .. "/knowledge"))
        assert(posix.makedirs(root .. "/tests"))
        assert(posix.makedirs(root .. "/tools"))
        assert(posix.makedirs(root .. "/docs/plans"))
        assert(posix.makedirs(root .. "/work/history"))

        assert(posix.write_file(root .. "/.gitignore", "build/\n__pycache__/\n"))
        assert(posix.write_file(root .. "/Makefile", MAKEFILE_FIXTURE))
        assert(posix.write_file(root .. "/README",
            "TAM\n\nSee ROADMAP <ROADMAP.md>, section 1 VISION.\n" ..
            "    [example](also-missing.md)\n"))
        assert(posix.write_file(root .. "/ROADMAP.md", ROADMAP_FIXTURE))
        assert(posix.write_file(root .. "/AGENTS.md", AGENTS_FIXTURE))
        assert(posix.write_file(root .. "/src/version.h",
            '#ifndef TAM_VERSION_H\n#define TAM_COMMAND_VERSION "0.32.0"\n#endif\n'))
        assert(posix.write_file(root .. "/VERSION", "0.32.0\n"))
        assert(posix.write_file(root .. "/src/render.h", "#ifndef TAM_RENDER_H\n#endif\n"))
        assert(posix.write_file(root .. "/src/tam.c", "int main(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/src/render.c", "int render(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/knowledge/version", "0.34.0\n"))
        assert(posix.write_file(root .. "/tests/run.sh",
            '#!/bin/sh\n"$TAM" --version | grep -q \'^tam command 0.32.0\' || exit 1\n'))
        assert(posix.write_file(root .. "/tools/check-repo.lua", "#!/usr/bin/env lua5.5\n"))
        assert(posix.write_file(root .. "/docs/repo-map.md", REPO_MAP_FIXTURE))
        assert(posix.write_file(root .. "/docs/plans/README", PLANS_README_FIXTURE))
        assert(posix.write_file(root .. "/docs/plans/development.md", DEVELOPMENT_FIXTURE))
        assert(posix.write_file(root .. "/docs/plans/dev-loop.md", DEV_LOOP_FIXTURE))
        assert(posix.write_file(root .. "/work/history/README",
            "AI RECORDS\n\nSee plans <../../docs/plans/README>.\n"))

        proc.run({ "git", "init", "-q", "-b", "dev" }, { cwd = root, capture = true, check = true })
        proc.run({ "git", "add", "." }, { cwd = root, capture = true, check = true })
        fn(root)
    end)
end

local function assert_finding_details(finding, expected_file, expected_line, expected_check)
    local prefix = string.format("%s:%d: %s:", expected_file, expected_line, expected_check)
    T.ok(finding:sub(1, #prefix) == prefix, "Unexpected finding prefix: " .. tostring(finding))
    T.contains(finding, "expected ")
    T.contains(finding, "; fix: ")
end

local function any_contains(list, needle)
    for i = 1, #list do
        if list[i]:find(needle, 1, true) then return true end
    end
    return false
end

S.test("test_clean_fixture_passes", function()
    with_clean_fixture(function(root)
        local findings = check_mod.check_repo(root)
        T.eq(findings, {})
        local res = proc.run({ (arg and arg[-1]) or "lua5.5", CHECK_SCRIPT, "--root", root }, { capture = true })
        T.eq(res.code, 0, res.stdout .. res.stderr)
        T.eq(trim(res.stdout), "")
    end)
end)

S.test("test_command_version_drift_fails", function()
    -- 1a. tests/run.sh assertion drift
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/tests/run.sh",
            '#!/bin/sh\n"$TAM" --version | grep -q \'^tam command 0.31.9\' || exit 1\n'))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "tests/run.sh", 2, "Command version")
    end)

    -- 1b. ROADMAP.md header, dev row, and delivered-history row drift
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/src/version.h", '#define TAM_COMMAND_VERSION "0.33.0"\n'))
        assert(posix.write_file(root .. "/tests/run.sh",
            '#!/bin/sh\n"$TAM" --version | grep -q \'^tam command 0.33.0\' || exit 1\n'))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 5, table.concat(findings, "\n"))
        T.ok(any_contains(findings, "VERSION:1: Command version:"))
        T.ok(any_contains(findings, "ROADMAP.md:4: Command version:"))
        T.ok(any_contains(findings, "ROADMAP.md:19: Command version:"))
        T.ok(any_contains(findings, "ROADMAP.md:13: Command version:"))
        T.ok(any_contains(findings, "docs/plans/development.md:9: Command version:"))
        for i = 1, #findings do
            T.contains(findings[i], "expected ")
            T.contains(findings[i], "; fix: ")
        end
    end)
end)

S.test("test_corpus_version_drift_fails", function()
    with_clean_fixture(function(root)
        -- Plant drift in ROADMAP.md dev row only
        assert(posix.write_file(root .. "/ROADMAP.md",
            plain_replace(ROADMAP_FIXTURE, "| `dev` | 0.32.0 / 0.34.0 |", "| `dev` | 0.32.0 / 0.33.6 |")))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "ROADMAP.md", 19, "Corpus version")
    end)

    -- Plant drift in delivered-history table
    with_clean_fixture(function(root2)
        assert(posix.write_file(root2 .. "/ROADMAP.md",
            plain_replace(ROADMAP_FIXTURE,
                "| **0.34.0 corpus** | POSIX manual page | Done (2026-10-20) | POSIX Programmer's Manual guide. |\n",
                "")))
        local findings2 = check_mod.check_repo(root2)
        T.eq(#findings2, 1, table.concat(findings2, "\n"))
        assert_finding_details(findings2[1], "ROADMAP.md", 12, "Corpus version")
    end)
end)

S.test("test_build_inputs_drift_fails", function()
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/src/extra.c", "int extra(void) { return 0; }\n"))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "Makefile", 2, "Build inputs")
        T.contains(findings[1], "src/extra.c")
    end)

    with_clean_fixture(function(root2)
        assert(posix.unlink(root2 .. "/src/render.h"))
        local findings2 = check_mod.check_repo(root2)
        T.eq(#findings2, 1, table.concat(findings2, "\n"))
        assert_finding_details(findings2[1], "Makefile", 3, "Build inputs")
        T.contains(findings2[1], "src/render.h")
    end)
end)

S.test("test_compiler_generated_headers_replace_the_blanket_list", function()
    with_clean_fixture(function(root)
        local make = root .. "/Makefile"
        local text = assert(posix.read_file(make))
        local updated = plain_replace(text, "DEPS  := src/version.h src/render.h", "") ..
            "\ncompile:\n\t$(CC) -MMD -MP -c $< -o $@\n-include $(OBJS:.o=.d)\n"
        assert(posix.write_file(make, updated))
        T.eq(check_mod.check_build_inputs(root), {})
        assert(posix.write_file(make, plain_replace(updated, "-include $(OBJS:.o=.d)", "")))
        T.ok(#check_mod.check_build_inputs(root) > 0)
    end)
end)

S.test("test_plan_index_drift_fails", function()
    local readme_lines = count_lines(PLANS_README_FIXTURE)

    -- Unindexed plan file on disk
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/docs/plans/orphan.md", "# Orphan\n"))
        proc.run({ "git", "add", "docs/plans/orphan.md" }, { cwd = root, capture = true, check = true })
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "docs/plans/README", readme_lines, "Plan index")
        T.contains(findings[1], "orphan.md")
    end)

    -- Duplicate row in README for an existing plan file
    with_clean_fixture(function(root2)
        assert(posix.write_file(root2 .. "/docs/plans/README",
            PLANS_README_FIXTURE .. "Plan: Developer loop <dev-loop.md>\n  Status: In progress\n  Disposition: Duplicate.\n"))
        local findings2 = check_mod.check_repo(root2)
        T.eq(#findings2, 1, table.concat(findings2, "\n"))
        assert_finding_details(findings2[1], "docs/plans/README", readme_lines + 1, "Plan index")
        T.contains(findings2[1], "dev-loop.md")
    end)

    -- Row in README for missing plan file
    with_clean_fixture(function(root3)
        assert(posix.write_file(root3 .. "/docs/plans/README",
            PLANS_README_FIXTURE .. "Plan: Ghost plan <ghost.md>\n  Status: Ready\n  Disposition: Missing file.\n"))
        local findings3 = check_mod.check_plan_index(root3)
        T.eq(#findings3, 1, table.concat(findings3, "\n"))
        assert_finding_details(findings3[1], "docs/plans/README", readme_lines + 1, "Plan index")
        T.contains(findings3[1], "ghost.md")
    end)
end)

S.test("test_plain_plan_records_support_nested_paths_and_wrapped_dispositions", function()
    with_clean_fixture(function(root)
        local plan = root .. "/docs/plans/corpus/example.md"
        assert(posix.makedirs(posix.dirname(plan)))
        assert(posix.write_file(plan, "# Example\n"))
        local index = root .. "/docs/plans/README"
        local existing = assert(posix.read_file(index))
        assert(posix.write_file(index,
            existing ..
            "Plan: " .. string.rep("A long descriptive title ", 5) .. "<corpus/example.md>\n" ..
            "  Status: Completed\n" ..
            "  Disposition: First line, with further detail\n" ..
            "  preserved on another line.\n"))
        T.eq(check_mod.check_plan_index(root), {})
        assert(posix.unlink(index))
        local findings = check_mod.check_plan_index(root)
        T.eq(#findings, 1)
        T.contains(findings[1], "missing docs/plans/README")
    end)
end)

S.test("test_repository_map_drift_fails", function()
    -- Missing entry in docs/repo-map.md for a new top-level directory
    with_clean_fixture(function(root)
        assert(posix.makedirs(root .. "/completions"))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "docs/repo-map.md", 25, "Repository map")
        T.contains(findings[1], "completions/")
    end)

    -- Extra line in docs/repo-map.md for a missing entry
    with_clean_fixture(function(root2)
        assert(posix.write_file(root2 .. "/docs/repo-map.md",
            REPO_MAP_FIXTURE .. "- `obsolete/` — *you edit*. Removed folder.\n"))
        local findings2 = check_mod.check_repo(root2)
        T.eq(#findings2, 1, table.concat(findings2, "\n"))
        assert_finding_details(findings2[1], "docs/repo-map.md", 26, "Repository map")
        T.contains(findings2[1], "obsolete/")
    end)
end)

S.test("test_dev_script_reads_repo_map_categories_and_warns_on_history", function()
    local dev_mod = assert(loadfile(DEV_SCRIPT))()
    with_clean_fixture(function(root)
        local repo_map = dev_mod.load_repo_map(root)
        T.eq(dev_mod.categorize_path("knowledge/welcome.html", repo_map), "you edit")
        T.eq(dev_mod.categorize_path("ROADMAP.md", repo_map), "script edits")
        T.eq(dev_mod.categorize_path("build/tam", repo_map), "generated, never edit")
        T.eq(dev_mod.categorize_path("work/history/2026-10-20-rec.md", repo_map), "history, read-only")
        T.eq(dev_mod.categorize_path("docs/plans/dev-loop.md", repo_map), "you edit")
    end)
end)

S.test("test_relative_links_drift_fails", function()
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/README",
            "TAM\n\nBroken link to nonexistent guide <docs/no-such-file.md>.\n"))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "README", 3, "Relative links")
        T.contains(findings[1], "docs/no-such-file.md")
    end)
end)

S.test("test_lane_table_drift_fails", function()
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/AGENTS.md",
            plain_replace(AGENTS_FIXTURE, "`tests/run.sh`", "`tests/missing.sh`")))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "AGENTS.md", 9, "Lane table")
        T.contains(findings[1], "tests/missing.sh")
    end)
end)

S.test("test_pager_test_on_live_corpus_fails", function()
    with_clean_fixture(function(root)
        local run_sh = assert(posix.read_file(root .. "/tests/run.sh"))
        local pty = "lua \"$here/pager_screen.lua\" \"$TAM\" \"$root/knowledge\" || fail \"pager\"\n"
        assert(posix.write_file(root .. "/tests/run.sh", run_sh .. pty))
        local findings = check_mod.check_repo(root)
        T.eq(#findings, 1, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "tests/run.sh", 3, "Pager fixtures")

        -- A fixture root, or a marked exception, passes.
        assert(posix.write_file(root .. "/tests/run.sh",
            run_sh .. plain_replace(pty, '"$root/knowledge"', '"$root/tests/fixtures/guide"')))
        T.eq(check_mod.check_repo(root), {})

        assert(posix.write_file(root .. "/tests/run.sh",
            run_sh .. "# live-corpus: checks the installed index\n" .. pty))
        T.eq(check_mod.check_repo(root), {})
    end)
end)

S.test("test_no_python_rejects_py_files_and_python_shebangs", function()
    with_clean_fixture(function(root)
        assert(posix.write_file(root .. "/tools/stray.py", "print(1)\n"))
        assert(posix.write_file(root .. "/tools/stray-script", "#!/usr/bin/env python3\nprint(1)\n"))
        assert(posix.makedirs(root .. "/docs/notes"))
        assert(posix.write_file(root .. "/docs/notes/example.py", "# prose example\n"))
        local findings = check_mod.check_no_python(root)
        T.eq(#findings, 2, table.concat(findings, "\n"))
        assert_finding_details(findings[1], "tools/stray-script", 1, "No Python")
        assert_finding_details(findings[2], "tools/stray.py", 1, "No Python")
    end)
end)

S.test("test_pre_push_hook_enforces_check_repo", function()
    local hook = REPO .. "/.githooks/pre-push"
    T.ok(posix.is_file(hook), "missing .githooks/pre-push")
    local text = assert(posix.read_file(hook))
    T.ok(
        text:find("tools/check-repo.lua", 1, true) ~= nil or text:find("tools/check-repo.py", 1, true) ~= nil,
        "expected .githooks/pre-push to invoke tools/check-repo"
    )
end)

if arg and arg[0] and arg[0]:match("test_check_repo%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
