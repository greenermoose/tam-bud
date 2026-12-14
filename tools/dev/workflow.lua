-- dev/workflow.lua: Step 1 preflight and main 10-step developer loop orchestration.
-- May require: posix, dev.util, dev.context, dev.exec, dev.repo, dev.claim,
-- dev.collect, dev.versions, dev.build, dev.publish.

local posix = require("tam.posix")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")
local repo = require("dev.repo")
local claim = require("dev.claim")
local collect = require("dev.collect")
local versions = require("dev.versions")
local build = require("dev.build")
local publish = require("dev.publish")

local C = posix.C
local trim = util.trim
local resolve_path = util.resolve_path
local which = util.which

local M = {}

function M.step_preflight(root, dry_run)
    print("== 1. Preflight ==")
    if not dry_run and not (C.isatty(0) == 1 and C.isatty(1) == 1) then
        context.dev_error("stdin and stdout must be terminals.")
    end

    local branch_res = exec.run_git(root, "symbolic-ref", "--quiet", "--short", "HEAD", { check = false })
    local branch = branch_res.code == 0 and trim(branch_res.stdout) or ""
    if branch ~= "dev" then
        context.dev_error(string.format(
            "must be on branch 'dev' (current: %s).",
            branch ~= "" and branch or "detached HEAD"
        ))
    end

    local git_dir_res = exec.run_git(root, "rev-parse", "--git-dir")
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
            context.dev_error(string.format("%s in progress (%s exists).", op_name, posix.basename(marker)))
        end
    end

    if not which("tam-work") then
        context.dev_error("tam-work not found on PATH.")
    end
    print("Preflight ok: on branch dev, tam-work ready.")
end

function M.main(root, dry_run, script_dir)
    root = root and resolve_path(root) or resolve_path(posix.dirname(posix.abspath(script_dir)))
    context.reset_timers()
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
        local changes = repo.scan_working_tree(root, claim_state.owner, claim_state.session)
        if not dry_run then
            claim.step_claim(root, changes.paths, claim_state)
        end
        changes = collect.step_collect_changes(root, claim_state, dry_run, changes)
        if changes == nil then
            return 0
        end
        local version_info = versions.step_versions(root, changes, claim_state, dry_run)
        if dry_run then
            return 0
        end
        build.step_build_and_test(root, changes)
        local main_sha = publish.step_commit(root, changes, version_info, committed)
        publish.step_index_followup(root, main_sha, claim_state, committed)
        local prefix = publish.step_install(root, changes)
        local push_state = publish.step_push(root)
        publish.step_finish(root, claim_state, committed, version_info, prefix, push_state)
        return 0
    end)

    local exit_code = 0
    if ok then
        exit_code = res or 0
    elseif context.is_dev_error(res) then
        io.stderr:write(string.format("Error: %s %s\n", res.message, publish.format_commit_status(committed)))
        exit_code = 1
    else
        local elapsed = posix.monotonic() - started
        print(string.format(
            "Developer cycle: %.2fs wall, %.2fs local automated work, %.2fs prompts, %.2fs network.",
            elapsed, math.max(0, elapsed - context.PROMPT_SECONDS - context.NETWORK_SECONDS), context.PROMPT_SECONDS, context.NETWORK_SECONDS
        ))
        claim.release_claim(root, claim_state, "make dev cleanup")
        error(res, 0)
    end

    local elapsed = posix.monotonic() - started
    print(string.format(
        "Developer cycle: %.2fs wall, %.2fs local automated work, %.2fs prompts, %.2fs network.",
        elapsed, math.max(0, elapsed - context.PROMPT_SECONDS - context.NETWORK_SECONDS), context.PROMPT_SECONDS, context.NETWORK_SECONDS
    ))
    claim.release_claim(root, claim_state, "make dev cleanup")
    return exit_code
end

return M
