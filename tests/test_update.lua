-- Focused tests for tools/update.lua (non-interactive make update).
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../tools/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local T = require("test")
local dev_mod = require("dev")
local update_mod = require("update")

local ALOT_ROADMAP = [[# tam-alot roadmap

Tam-alot owns Volume 1 of the offline Tamlinux Guide.

- **Current version:** `0.147.1` (branch `dev`)
- **Progress:** The initial split is in development.
- **Versioning:** VERSION continues the corpus version series.

## Phase summary

| Phase | Versions | Goal | Plan | Status |
| --- | --- | --- | --- | --- |
| PH01 | 0.147.1 | Establish Volume 1 | [P01-volume-one.md](plans/P01-volume-one.md) | In progress |

## Phases and milestones

### Phase PH01: Establish Volume 1 (0.147.1) — [P01-volume-one.md](plans/P01-volume-one.md)

| Version | Milestone | Status |
| --- | --- | --- |
| 0.147.1 | Move extended Guide and reference data into tam-alot | In progress |
]]

local function bud_changes(opts)
    opts = opts or {}
    local corpus = opts.corpus or {}
    local command = opts.command or {}
    local other = opts.other or {}
    local paths = {}
    local untracked = {}
    for _, list in ipairs({ corpus, command, other }) do
        for i = 1, #list do
            paths[#paths + 1] = list[i]
            untracked[list[i]] = true
        end
    end
    return {
        paths = paths,
        untracked = untracked,
        corpus = corpus,
        command = command,
        other = other,
        excluded = {},
    }
end

local S = T.suite("test_update")

-- DefaultSummaryTest --------------------------------------------------------

S.test("test_single_page", function()
    local bud = bud_changes({ corpus = { "knowledge/glossary/d/d-bus.html" } })
    local alot = bud_changes()
    T.eq(update_mod.default_summary(bud, alot), "Update knowledge/glossary/d/d-bus.html")
end)

S.test("test_single_alot_page_names_repo", function()
    local bud = bud_changes()
    local alot = bud_changes({ corpus = { "knowledge/glossary/d/d-bus.html" } })
    T.eq(update_mod.default_summary(bud, alot), "Update tam-alot/knowledge/glossary/d/d-bus.html")
end)

S.test("test_multiple_pages_count", function()
    local bud = bud_changes({ corpus = { "knowledge/a.html", "knowledge/b.html" } })
    T.eq(update_mod.default_summary(bud, bud_changes()), "Update 2 Guide pages")
end)

S.test("test_forced_summary_wins", function()
    local bud = bud_changes({ corpus = { "knowledge/a.html" } })
    T.eq(update_mod.default_summary(bud, bud_changes(), "Fix D-Bus page"), "Fix D-Bus page")
end)

S.test("test_mixed_changes_generic", function()
    local bud = bud_changes({ corpus = { "knowledge/a.html" }, command = { "src/tam.c" } })
    T.eq(update_mod.default_summary(bud, bud_changes()), "Update Guide and tooling")
end)

-- ScopeCoversTest -----------------------------------------------------------

S.test("test_exact_and_child", function()
    T.ok(update_mod.scope_covers("tam-alot", "tam-alot/Makefile", "Makefile"))
    T.ok(update_mod.scope_covers("tam-bud", "tam-bud/knowledge", "knowledge/a.html"))
end)

S.test("test_bare_repo_covers_all", function()
    T.ok(update_mod.scope_covers("tam-alot", "tam-alot", "knowledge/a.html"))
end)

S.test("test_sibling_path_does_not_cover", function()
    T.is_false(update_mod.scope_covers("tam-alot", "tam-alot/Makefile", "knowledge/a.html"))
    T.is_false(update_mod.scope_covers("tam-bud", "tam-bud/src", "knowledge/a.html"))
end)

-- AlotBumpTest --------------------------------------------------------------

S.test("test_bump_updates_version_and_stale_roadmap", function()
    T.with_tempdir(function(root)
        assert(posix.write_file(root .. "/VERSION", "0.147.2\n"))
        assert(posix.write_file(root .. "/ROADMAP.md", ALOT_ROADMAP))

        local touched = update_mod.bump_alot_version(root, "0.147.2", "0.147.3")
        table.sort(touched)
        T.eq(touched, { "ROADMAP.md", "VERSION" })
        T.eq(posix.read_file(root .. "/VERSION"), "0.147.3\n")
        local roadmap = posix.read_file(root .. "/ROADMAP.md")
        T.contains(roadmap, "**Current version:** `0.147.3`")
        T.contains(roadmap, "| PH01 | 0.147.3 |")
        T.contains(roadmap, "Establish Volume 1 (0.147.3)")
        T.contains(roadmap, "| 0.147.3 | Move extended Guide")
        T.not_contains(roadmap, "0.147.1")
        T.not_contains(roadmap, "0.147.2")
    end)
end)

S.test("test_missing_roadmap_row_fails_without_writing", function()
    T.with_tempdir(function(root)
        assert(posix.write_file(root .. "/VERSION", "0.147.2\n"))
        assert(posix.write_file(root .. "/ROADMAP.md", "# tam-alot roadmap\n\nNo version rows here.\n"))

        T.raises(function()
            update_mod.bump_alot_version(root, "0.147.2", "0.147.3")
        end)
        T.eq(posix.read_file(root .. "/VERSION"), "0.147.2\n")
    end)
end)

-- ParseArgsTest -------------------------------------------------------------

S.test("test_defaults", function()
    local parsed = update_mod.parse_args({})
    T.eq(parsed.prefix, "~/.local")
    T.is_false(parsed.minor)
    T.is_false(parsed.no_push)
    T.is_false(parsed.dry_run)
    T.eq(parsed.summary, nil)
end)

-- CommitRepoGuardTest -------------------------------------------------------

S.test("test_empty_paths_refuses_instead_of_empty_git_commit", function()
    local err = T.raises(function()
        update_mod.commit_repo("/nonexistent", {}, {}, "Update nothing")
    end)
    T.ok(dev_mod.is_dev_error(err), "expected DevError, got " .. tostring(err))
end)

if arg and arg[0] and arg[0]:match("test_update%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
