-- dev/collect.lua: Step 3 — present working-tree changes, diff stat, and pager prompt.
-- May require: proc, dev.util, dev.context, dev.exec, dev.repo.
-- Consumes `changes` from dev.repo.scan_working_tree and `claim_state` from dev.claim.

local proc = require("tam.proc")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")
local repo = require("dev.repo")

local trim = util.trim

local M = {}

function M.step_collect_changes(root, claim_state, dry_run, changes)
    print("== 3. Collect changes ==")
    if not changes then
        changes = repo.scan_working_tree(root, claim_state.owner, claim_state.session)
    end

    local repo_map = repo.load_repo_map(root)
    local warnings = {}

    local function format_entry(p)
        local cat = repo.categorize_path(p, repo_map)
        if cat == "generated, never edit" or cat == "history, read-only" then
            warnings[#warnings + 1] = string.format("Warning: %s is marked '%s' in docs/repo-map.md", p, cat)
        end
        local tag = changes.untracked[p] and " (untracked)" or ""
        local cat_label = cat and (" [" .. cat .. "]") or ""
        return string.format("  %s%s%s", p, tag, cat_label)
    end

    local groups = {
        { "Corpus (knowledge/)", "corpus" },
        { "Command (src/)", "command" },
        { "Other", "other" },
    }
    for i = 1, #groups do
        local group_title, key = groups[i][1], groups[i][2]
        local items = changes[key]
        if items and #items > 0 then
            print(group_title .. ":")
            for j = 1, #items do
                print(format_entry(items[j]))
            end
        end
    end

    if #changes.excluded > 0 then
        print("Excluded paths (claimed by another session):")
        for i = 1, #changes.excluded do
            local path, row = changes.excluded[i][1], changes.excluded[i][2]
            local cid = row.id or "unknown"
            local owner = row.owner or "unknown"
            local scopes = table.concat(row.scopes or {}, ", ")
            print(string.format("  %s (excluded by %s, owner %s, scope %s)", path, cid, owner, scopes))
        end
    end

    for i = 1, #warnings do
        print(warnings[i])
    end

    if #changes.paths == 0 then
        print("Nothing to commit.")
        return nil
    end

    local tracked = {}
    for i = 1, #changes.paths do
        local p = changes.paths[i]
        if not changes.untracked[p] then
            tracked[#tracked + 1] = p
        end
    end
    if #tracked > 0 then
        local args = { "diff", "--stat", "HEAD", "--" }
        for i = 1, #tracked do args[#args + 1] = tracked[i] end
        args[#args + 1] = { check = false }
        local stat_res = exec.run_git(root, table.unpack(args))
        if trim(stat_res.stdout) ~= "" then
            print((stat_res.stdout:gsub("%s+$", "")))
        end
    end

    local untracked_sorted = {}
    for p in pairs(changes.untracked) do untracked_sorted[#untracked_sorted + 1] = p end
    table.sort(untracked_sorted)
    for i = 1, #untracked_sorted do
        print(string.format(" %s | (new untracked file)", untracked_sorted[i]))
    end

    if dry_run then
        return changes
    end

    while true do
        local ans = trim(context.read_answer("[c]ontinue, [d]iff, [q]uit [c]: ")):lower()
        if ans == "" or ans == "c" or ans == "continue" then
            return changes
        end
        if ans == "q" or ans == "quit" then
            print("Quit. Nothing was committed.")
            return nil
        end
        if ans == "d" or ans == "diff" then
            local diff_chunks = {}
            if #tracked > 0 then
                local args = { "diff", "HEAD", "--" }
                for i = 1, #tracked do args[#args + 1] = tracked[i] end
                args[#args + 1] = { check = false }
                local d_res = exec.run_git(root, table.unpack(args))
                if d_res.stdout and d_res.stdout ~= "" then
                    diff_chunks[#diff_chunks + 1] = d_res.stdout
                end
            end
            for i = 1, #untracked_sorted do
                local u_res = exec.run_git(root, "diff", "--no-index", "--", "/dev/null", untracked_sorted[i], { check = false })
                if u_res.stdout and u_res.stdout ~= "" then
                    diff_chunks[#diff_chunks + 1] = u_res.stdout
                end
            end
            local pager = os.getenv("PAGER")
            if not pager or pager == "" then pager = "less" end
            proc.run({ "sh", "-c", pager }, { stdin = table.concat(diff_chunks) })
        end
    end
end

return M
