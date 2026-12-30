#!/usr/bin/env lua5.5
-- dev.lua: Interactive developer loop facade (TCK11, docs/plans/dev-loop.md).
-- Modules under tools/dev/:
--   util.lua          text, path, and list helpers
--   context.lua       DevError, timers, prompt reading
--   exec.lua          FFI streaming runner, git and make wrappers
--   repo.lua          generated/index paths, repo map, working-tree scan
--   claim.lua         step 2: tam-work claim acquire/release
--   edit.lua          staged text edits, ROADMAP history rows
--   collect.lua       step 3: present changes, diff/quit prompt
--   version_files.lua read/apply corpus and command version file edits
--   versions.lua      step 4: decide and apply version bumps
--   build.lua         step 5: build/test choice and failure explanation
--   publish.lua       steps 6-10: commit, index, install, push, finish
--   workflow.lua      step 1 preflight and main 10-step orchestration

local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
local home = os.getenv("HOME")
package.path = script_dir .. "/lib/?.lua;" .. script_dir .. "/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (home and (home .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
if home and home ~= "" then
    local user_cpath = home .. "/.local/lib/lua/5.5/?.so"
    if not package.cpath:find(user_cpath, 1, true) then
        package.cpath = user_cpath .. ";" .. package.cpath
    end
end

local cli = require("tam.cli")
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
local workflow = require("dev.workflow")

local TIMER_KEYS = { WORK_SECONDS = true, NETWORK_SECONDS = true, PROMPT_SECONDS = true }
local M = setmetatable({}, {
    __index = function(_, k) if TIMER_KEYS[k] then return context[k] end end,
    __newindex = function(t, k, v) if TIMER_KEYS[k] then context[k] = v else rawset(t, k, v) end end,
})

-- context (plus proxied WORK_SECONDS, NETWORK_SECONDS, PROMPT_SECONDS)
M.DevError = context.DevError
M.dev_error = context.dev_error
M.is_dev_error = context.is_dev_error
M.read_answer = context.read_answer
-- exec
M.clean_make_env = exec.clean_make_env
M.run_git = exec.run_git
M.run_make = exec.run_make
-- repo
M.GENERATED_EXACT = repo.GENERATED_EXACT
M.INDEX_PATHS = repo.INDEX_PATHS
M.CATEGORIES = repo.CATEGORIES
M.is_generated_path = repo.is_generated_path
M.scope_covers_path = repo.scope_covers_path
M.load_repo_map = repo.load_repo_map
M.categorize_path = repo.categorize_path
M.scan_working_tree = repo.scan_working_tree
-- claim
M.step_claim = claim.step_claim
M.release_claim = claim.release_claim
-- edit
M.staged_text = edit.staged_text
M.replace_once = edit.replace_once
M.write_staged = edit.write_staged
M.HISTORY_HEADING_RE = edit.HISTORY_HEADING_RE
M.VERSION_ROW_RE = edit.VERSION_ROW_RE
M.history_row_present = edit.history_row_present
M.insert_history_row = edit.insert_history_row
-- collect
M.step_collect_changes = collect.step_collect_changes
-- version_files
M.parse_semver = version_files.parse_semver
M.next_versions = version_files.next_versions
M.read_command_version_from_text = version_files.read_command_version_from_text
M.read_corpus_version = version_files.read_corpus_version
M.read_command_version = version_files.read_command_version
M.recover_existing_summary = version_files.recover_existing_summary
M.prompt_bump_choice = version_files.prompt_bump_choice
M.apply_corpus_version_edits = version_files.apply_corpus_version_edits
M.apply_command_version_edits = version_files.apply_command_version_edits
-- versions
M.step_versions = versions.step_versions
-- build
M.PAGE_CHECKS = build.PAGE_CHECKS
M.RECIPE_RE = build.RECIPE_RE
M.TIMED_RECIPE_RE = build.TIMED_RECIPE_RE
M.PAGE_ONLY_OTHER = build.PAGE_ONLY_OTHER
M.failing_check = build.failing_check
M.is_corpus_only_change = build.is_corpus_only_change
M.explain_test_failure = build.explain_test_failure
M.prompt_coverage_gap_check = build.prompt_coverage_gap_check
M.prompt_unit_tests = build.prompt_unit_tests
M.step_build_and_test = build.step_build_and_test
-- publish
M.build_default_subject = publish.build_default_subject
M.step_commit = publish.step_commit
M.step_index_followup = publish.step_index_followup
M.step_install = publish.step_install
M.step_push = publish.step_push
M.step_finish = publish.step_finish
M.format_commit_status = publish.format_commit_status
-- workflow
M.step_preflight = workflow.step_preflight
function M.main(root, dry_run) return workflow.main(root, dry_run, script_dir) end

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
        print(table.concat({
            "usage: dev.lua [-h] [--root ROOT] [--dry-run]", "",
            "Interactive developer loop for committing, testing, and installing tam edits.", "",
            "options:",
            "  -h, --help   show this help message and exit",
            "  --root ROOT  Tam command checkout (used for isolated fixtures)",
            "  --dry-run    Run steps 1, 3 and 4 as a preview without writing, building or committing",
        }, "\n"))
        os.exit(0)
    end
    os.exit(M.main(opts.root, opts["dry-run"] == true))
end

return M
