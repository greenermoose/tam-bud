#!/usr/bin/env luajit
-- dev.lua: Interactive developer loop for committing, testing, and installing tam edits.
--
-- Runs the ten-step workflow defined in docs/plans/dev-loop.md (TCK11):
--   1. Preflight
--   2. Claim
--   3. Collect changes
--   4. Versions
--   5. Build and test
--   6. Commit
--   7. Index follow-up
--   8. Install
--   9. Push
--  10. Finish

local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/lib/?.lua;" .. script_dir .. "/?.lua;" .. package.path

local posix = require("posix")
local cli = require("cli")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")
local repo = require("dev.repo")
local claim = require("dev.claim")
local edit = require("dev.edit")
local collect = require("dev.collect")
local version_files = require("dev.version_files")
local versions = require("dev.versions")
local build = require("dev.build")
local publish = require("dev.publish")

local C = posix.C

local M = {}

M.GENERATED_EXACT = repo.GENERATED_EXACT
M.INDEX_PATHS = repo.INDEX_PATHS
M.CATEGORIES = repo.CATEGORIES

local TIMER_KEYS = {
    WORK_SECONDS = true,
    NETWORK_SECONDS = true,
    PROMPT_SECONDS = true,
}

setmetatable(M, {
    __index = function(_, k)
        if TIMER_KEYS[k] then return context[k] end
    end,
    __newindex = function(t, k, v)
        if TIMER_KEYS[k] then
            context[k] = v
        else
            rawset(t, k, v)
        end
    end,
})

M.DevError = context.DevError
M.dev_error = context.dev_error
M.is_dev_error = context.is_dev_error
M.read_answer = context.read_answer

-- Internal utility helpers (delegated to dev.util) --------------------------

local trim = util.trim
local rstrip_slash = util.rstrip_slash
local split_lines = util.split_lines
local split_nul = util.split_nul
local expanduser = util.expanduser
local resolve_path = util.resolve_path
local which = util.which
local is_list_member = util.is_list_member
local path_is_under = util.path_is_under

M.clean_make_env = exec.clean_make_env
M.run_git = exec.run_git
M.run_make = exec.run_make

M.is_generated_path = repo.is_generated_path
M.scope_covers_path = repo.scope_covers_path
M.load_repo_map = repo.load_repo_map
M.categorize_path = repo.categorize_path
M.scan_working_tree = repo.scan_working_tree

M.staged_text = edit.staged_text
M.replace_once = edit.replace_once
M.write_staged = edit.write_staged
M.HISTORY_HEADING_RE = edit.HISTORY_HEADING_RE
M.VERSION_ROW_RE = edit.VERSION_ROW_RE
M.history_row_present = edit.history_row_present
M.insert_history_row = edit.insert_history_row

-- ---------------------------------------------------------------------------
-- 1. Preflight
-- ---------------------------------------------------------------------------

function M.step_preflight(root, dry_run)
    print("== 1. Preflight ==")
    if not dry_run and not (C.isatty(0) == 1 and C.isatty(1) == 1) then
        M.dev_error("stdin and stdout must be terminals.")
    end

    local branch_res = M.run_git(root, "symbolic-ref", "--quiet", "--short", "HEAD", { check = false })
    local branch = branch_res.code == 0 and trim(branch_res.stdout) or ""
    if branch ~= "dev" then
        M.dev_error(string.format(
            "must be on branch 'dev' (current: %s).",
            branch ~= "" and branch or "detached HEAD"
        ))
    end

    local git_dir_res = M.run_git(root, "rev-parse", "--git-dir")
    local git_dir = trim(git_dir_res.stdout)
    if git_dir:sub(1, 1) ~= "/" then
        git_dir = resolve_path(posix.join(tostring(root), git_dir))
    end

    local in_progress = {
        { "merge", posix.join(git_dir, "MERGE_HEAD") },
        { "rebase", posix.join(git_dir, "rebase-merge") },
        { "rebase", posix.join(git_dir, "rebase-apply") },
        { "cherry-pick", posix.join(git_dir, "CHERRY_PICK_HEAD") },
    }
    for i = 1, #in_progress do
        local op_name, marker = in_progress[i][1], in_progress[i][2]
        if posix.exists(marker) then
            M.dev_error(string.format("%s in progress (%s exists).", op_name, posix.basename(marker)))
        end
    end

    if not which("tam-work") then
        M.dev_error("tam-work not found on PATH.")
    end
    print("Preflight ok: on branch dev, tam-work ready.")
end

-- ---------------------------------------------------------------------------
-- 2. Claim
-- ---------------------------------------------------------------------------

M.step_claim = claim.step_claim
M.release_claim = claim.release_claim

-- ---------------------------------------------------------------------------
-- 3. Collect changes
-- ---------------------------------------------------------------------------

M.step_collect_changes = collect.step_collect_changes

-- ---------------------------------------------------------------------------
-- 4. Versions
-- ---------------------------------------------------------------------------

M.parse_semver = version_files.parse_semver
M.next_versions = version_files.next_versions
M.read_command_version_from_text = version_files.read_command_version_from_text
M.read_corpus_version = version_files.read_corpus_version
M.read_command_version = version_files.read_command_version
M.recover_existing_summary = version_files.recover_existing_summary
M.prompt_bump_choice = version_files.prompt_bump_choice

M.prompt_coverage_gap_check = build.prompt_coverage_gap_check
M.prompt_unit_tests = build.prompt_unit_tests

M.apply_corpus_version_edits = version_files.apply_corpus_version_edits
M.apply_command_version_edits = version_files.apply_command_version_edits

M.step_versions = versions.step_versions

-- ---------------------------------------------------------------------------
-- 5. Build and test first
-- ---------------------------------------------------------------------------

M.PAGE_CHECKS = build.PAGE_CHECKS
M.RECIPE_RE = build.RECIPE_RE
M.TIMED_RECIPE_RE = build.TIMED_RECIPE_RE
M.PAGE_ONLY_OTHER = build.PAGE_ONLY_OTHER
M.failing_check = build.failing_check
M.is_corpus_only_change = build.is_corpus_only_change
M.explain_test_failure = build.explain_test_failure
M.step_build_and_test = build.step_build_and_test

-- ---------------------------------------------------------------------------
-- 6. Commit
-- ---------------------------------------------------------------------------

M.build_default_subject = publish.build_default_subject
M.step_commit = publish.step_commit
M.step_index_followup = publish.step_index_followup
M.step_install = publish.step_install
M.step_push = publish.step_push
M.step_finish = publish.step_finish
M.format_commit_status = publish.format_commit_status

function M.main(root, dry_run)
    root = root and resolve_path(root) or resolve_path(posix.dirname(posix.abspath(script_dir)))
    M.WORK_SECONDS = 0.0
    M.NETWORK_SECONDS = 0.0
    M.PROMPT_SECONDS = 0.0
    local started = posix.monotonic()
    local ts = os.date("!%Y%m%dT%H%M%SZ")
    local claim_state = {
        owner = "fred",
        session = "make-dev-" .. ts,
        active = false,
    }
    local committed = {}

    local ok, res = pcall(function()
        M.step_preflight(root, dry_run)
        local changes = M.scan_working_tree(root, claim_state.owner, claim_state.session)
        if not dry_run then
            claim.step_claim(root, changes.paths, claim_state)
        end
        changes = M.step_collect_changes(root, claim_state, dry_run, changes)
        if changes == nil then
            return 0
        end
        local version_info = M.step_versions(root, changes, claim_state, dry_run)
        if dry_run then
            return 0
        end
        M.step_build_and_test(root, changes)
        local main_sha = M.step_commit(root, changes, version_info, committed)
        M.step_index_followup(root, main_sha, claim_state, committed)
        local prefix = M.step_install(root, changes)
        local push_state = M.step_push(root)
        M.step_finish(root, claim_state, committed, version_info, prefix, push_state)
        return 0
    end)

    local exit_code = 0
    if ok then
        exit_code = res or 0
    elseif M.is_dev_error(res) then
        io.stderr:write(string.format("Error: %s %s\n", res.message, M.format_commit_status(committed)))
        exit_code = 1
    else
        local elapsed = posix.monotonic() - started
        print(string.format(
            "Developer cycle: %.2fs wall, %.2fs local automated work, %.2fs prompts, %.2fs network.",
            elapsed, math.max(0, elapsed - M.PROMPT_SECONDS - M.NETWORK_SECONDS), M.PROMPT_SECONDS, M.NETWORK_SECONDS
        ))
        M.release_claim(root, claim_state, "make dev cleanup")
        error(res, 0)
    end

    local elapsed = posix.monotonic() - started
    print(string.format(
        "Developer cycle: %.2fs wall, %.2fs local automated work, %.2fs prompts, %.2fs network.",
        elapsed, math.max(0, elapsed - M.PROMPT_SECONDS - M.NETWORK_SECONDS), M.PROMPT_SECONDS, M.NETWORK_SECONDS
    ))
    M.release_claim(root, claim_state, "make dev cleanup")
    return exit_code
end

if debug.getinfo(3) == nil then
    local ok, opts = pcall(cli.parse, arg, {
        flags = { ["dry-run"] = true, help = true },
        options = { root = true },
        shorts = { h = "help" },
    })
    if not ok then
        io.stderr:write("dev.lua: " .. tostring(opts) .. "\n")
        os.exit(2)
    end
    if opts.help then
        print("usage: dev.lua [-h] [--root ROOT] [--dry-run]")
        print("")
        print("Interactive developer loop for committing, testing, and installing tam edits.")
        print("")
        print("options:")
        print("  -h, --help   show this help message and exit")
        print("  --root ROOT  Tam command checkout (used for isolated fixtures)")
        print("  --dry-run    Run steps 1, 3 and 4 as a preview without writing, building or committing")
        os.exit(0)
    end
    os.exit(M.main(opts.root, opts["dry-run"] == true))
end

return M
