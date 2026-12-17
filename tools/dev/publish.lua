-- dev/publish.lua: Steps 6-10 — commit, index follow-up, install, push, and finish.
-- May require: posix, proc, dev.util, dev.context, dev.exec, dev.repo, dev.claim, dev.build.
-- Contract: `committed` is a list of { short_sha, subject } pairs appended by
-- step_commit and step_index_followup, read by step_finish and format_commit_status.

local posix = require("tam.posix")
local proc = require("tam.proc")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")
local repo = require("dev.repo")
local claim = require("dev.claim")
local build = require("dev.build")

local trim = util.trim
local rstrip_slash = util.rstrip_slash
local split_lines = util.split_lines
local split_nul = util.split_nul
local expanduser = util.expanduser
local resolve_path = util.resolve_path
local is_list_member = util.is_list_member

local M = {}

function M.build_default_subject(summary, corpus_version, command_version)
    local suffixes = {}
    if corpus_version then
        suffixes[#suffixes + 1] = "corpus " .. corpus_version
    end
    if command_version then
        suffixes[#suffixes + 1] = "command " .. command_version
    end
    if #suffixes > 0 then
        return string.format("%s; %s", summary, table.concat(suffixes, ", "))
    end
    return summary or ""
end

function M.step_commit(root, changes, version_info, committed)
    print("== 6. Commit ==")
    local default_subject = M.build_default_subject(
        version_info.summary,
        version_info.corpus_version,
        version_info.command_version
    )
    local subject
    if default_subject ~= "" then
        local ans = trim(context.read_answer(string.format("Commit subject [%s]: ", default_subject)))
        subject = ans ~= "" and ans or default_subject
    else
        subject = ""
        while subject == "" do
            subject = trim(context.read_answer("Commit subject: "))
        end
    end

    local body = trim(context.read_answer("Commit body (optional): "))

    local untracked_to_add = {}
    for i = 1, #changes.paths do
        local p = changes.paths[i]
        if changes.untracked[p] then
            untracked_to_add[#untracked_to_add + 1] = p
        end
    end
    if #untracked_to_add > 0 then
        local add_args = { "add", "--" }
        for i = 1, #untracked_to_add do add_args[#add_args + 1] = untracked_to_add[i] end
        exec.run_git(root, table.unpack(add_args))
    end

    local commit_cmd = { "commit", "-m", subject }
    if body ~= "" then
        commit_cmd[#commit_cmd + 1] = "-m"
        commit_cmd[#commit_cmd + 1] = body
    end
    commit_cmd[#commit_cmd + 1] = "--"
    for i = 1, #changes.paths do commit_cmd[#commit_cmd + 1] = changes.paths[i] end
    exec.run_git(root, table.unpack(commit_cmd))

    local sha = trim(exec.run_git(root, "rev-parse", "--short", "HEAD").stdout)
    committed[#committed + 1] = { sha, subject }
    print(string.format("Committed %s: %s", sha, subject))
    return sha
end

function M.step_index_followup(root, main_sha, claim_state, committed)
    print("== 7. Index follow-up ==")
    local ls_args = { "ls-files", "--" }
    for i = 1, #repo.INDEX_PATHS do ls_args[#ls_args + 1] = repo.INDEX_PATHS[i] end
    local tracked_res = exec.run_git(root, table.unpack(ls_args))
    if trim(tracked_res.stdout) == "" then
        print("No tracked index files; skipping index follow-up.")
        return
    end

    local res = exec.run_make(root, "corpus")
    if res.code ~= 0 then
        context.dev_error("make corpus failed:\n" .. trim(res.stdout))
    end

    local st_args = { "status", "--porcelain=v1", "-z", "--" }
    for i = 1, #repo.INDEX_PATHS do st_args[#st_args + 1] = repo.INDEX_PATHS[i] end
    local st = exec.run_git(root, table.unpack(st_args))
    local tokens = split_nul(st.stdout)
    local changed_indexes = {}
    local untracked_indexes = {}
    for i = 1, #tokens do
        local entry = tokens[i]
        if #entry >= 4 then
            local xy = entry:sub(1, 2)
            local path = rstrip_slash(entry:sub(4))
            if is_list_member(repo.INDEX_PATHS, path) and not is_list_member(changed_indexes, path) then
                changed_indexes[#changed_indexes + 1] = path
                if xy == "??" then
                    untracked_indexes[#untracked_indexes + 1] = path
                end
            end
        end
    end

    if #changed_indexes > 0 then
        claim.step_claim(root, changed_indexes, claim_state, false)
        if #untracked_indexes > 0 then
            local add_args = { "add", "--" }
            for i = 1, #untracked_indexes do add_args[#add_args + 1] = untracked_indexes[i] end
            exec.run_git(root, table.unpack(add_args))
        end
        local idx_subject = "Refresh corpus index revisions after " .. tostring(main_sha)
        local c_args = { "commit", "-m", idx_subject, "--" }
        for i = 1, #changed_indexes do c_args[#c_args + 1] = changed_indexes[i] end
        exec.run_git(root, table.unpack(c_args))
        local idx_sha = trim(exec.run_git(root, "rev-parse", "--short", "HEAD").stdout)
        committed[#committed + 1] = { idx_sha, idx_subject }
        print(string.format("Committed %s: %s", idx_sha, idx_subject))
    end

    local res2 = exec.run_make(root, "corpus-identity")
    if res2.code ~= 0 then
        context.dev_error("second make corpus failed:\n" .. trim(res2.stdout))
    end
end

function M.step_install(root, changes)
    print("== 8. Install ==")
    local is_corpus_only = changes ~= nil and build.is_corpus_only_change(changes)
    if not is_corpus_only then
        local cmd_res = exec.run_make(root, "command", { stream = true })
        if cmd_res.code ~= 0 then
            context.dev_error("make command failed:\n" .. trim(cmd_res.stdout))
        end
    end

    local default_raw = "~/.local"
    local default_expanded = expanduser(default_raw)
    local ans = trim(context.read_answer(string.format("Install prefix [%s]: ", default_raw)))
    local raw_prefix = ans ~= "" and ans or default_raw
    local expanded_prefix = expanduser(raw_prefix)
    local resolved_prefix = resolve_path(expanded_prefix)

    if resolved_prefix == resolve_path("/usr/local") then
        context.dev_error("refusing to install to /usr/local.")
    end

    if resolved_prefix ~= resolve_path(default_expanded) then
        local confirm = trim(context.read_answer(string.format(
            "Install to non-default prefix '%s'? Type 'yes' to confirm: ", expanded_prefix
        )))
        if confirm ~= "yes" then
            context.dev_error("non-default install prefix was not confirmed with 'yes'.")
        end
    end

    local target = is_corpus_only and "install-corpus" or "install-full"
    local alot_src = posix.join(posix.dirname(tostring(root)), "tam-alot")
    local inst_args = { target, "PREFIX=" .. expanded_prefix }
    if posix.is_dir(posix.join(alot_src, "knowledge")) then
        inst_args[#inst_args + 1] = "TAM_ALOT_SRC=" .. alot_src
    end
    local inst_res = exec.run_make(root, table.unpack(inst_args))
    if inst_res.code ~= 0 then
        context.dev_error(string.format("make %s PREFIX=%s failed:\n%s", target, expanded_prefix, trim(inst_res.stdout)))
    end

    if is_corpus_only then
        local datadir = posix.join(expanded_prefix, "share", "doc", "tamlinux", "knowledge")
        local prefix_bin = posix.join(expanded_prefix, "bin", "tam")
        local tam_bin = (posix.is_file(prefix_bin) and posix.C.access(prefix_bin, 1) == 0)
            and prefix_bin or build.find_installed_tam()
        if not tam_bin then
            print("Corpus installed to " .. datadir .. " (no tam binary on PATH to verify).")
            return raw_prefix
        end
        local ver_res = proc.run(
            { tam_bin, "--version" },
            { capture = true, inherit_env = true, env = { TAM_KNOWLEDGE_DIR = datadir } }
        )
        if ver_res.code ~= 0 then
            context.dev_error(string.format("%s --version failed:\n%s", tam_bin, trim(ver_res.stderr)))
        end
        print((ver_res.stdout:gsub("%s+$", "")))
        local bid = trim(posix.read_file(posix.join(datadir, ".build_id")) or "")
        if bid ~= "" then
            local plain_res = proc.run({ tam_bin, "--version" }, { capture = true })
            if plain_res.code == 0 and not (plain_res.stdout or ""):find(bid, 1, true) then
                print(string.format(
                    "Note: active %s reads a different corpus; to use this dev corpus run:\n  export TAM_KNOWLEDGE_DIR=%q",
                    tam_bin, datadir
                ))
            end
        end
        return raw_prefix
    end

    local type_res = proc.run({ "bash", "-c", "type -a tam" }, { capture = true })
    local type_out = trim(type_res.stdout)
    if type_out ~= "" then
        print(type_out)
    end
    local expected_bin = posix.join(expanded_prefix, "bin", "tam")
    local first_line = split_lines(type_out)[1] or ""
    local first_path = first_line:match(" is (.*)$")
    first_path = first_path and trim(first_path) or ""
    if first_path == "" or resolve_path(first_path) ~= resolve_path(expected_bin) then
        context.dev_error(string.format(
            "expected first entry of 'type -a tam' to be %s, got %s",
            expected_bin, first_line ~= "" and first_line or "(none)"
        ))
    end

    local ver_res = proc.run({ expected_bin, "--version" }, { capture = true })
    if ver_res.code ~= 0 then
        context.dev_error(string.format("%s --version failed:\n%s", expected_bin, trim(ver_res.stderr)))
    end
    print((ver_res.stdout:gsub("%s+$", "")))
    print("Reminder: run 'hash -r' in your interactive shell to refresh command lookup.")

    return raw_prefix
end

function M.step_push(root)
    print("== 9. Push ==")
    exec.run_git(root, "fetch")
    local ahead_res = exec.run_git(root, "log", "--oneline", "HEAD..@{u}")
    local upstream_commits = trim(ahead_res.stdout)
    if upstream_commits ~= "" then
        print("Upstream has commits not in HEAD; not pushing:")
        print(upstream_commits)
        return "not pushed (upstream has new commits)"
    end

    local ans = trim(context.read_answer("Push dev? [y/N]: ")):lower()
    if ans == "y" or ans == "yes" then
        exec.run_git(root, "push", "origin", "dev")
        print("Pushed dev to origin.")
        return "pushed origin/dev"
    end
    print("Skipped push.")
    return "not pushed"
end

function M.step_finish(root, claim_state, committed, version_info, prefix, push_state)
    print("== 10. Finish ==")
    claim.release_claim(root, claim_state, "make dev complete")
    local commit_parts = {}
    for i = 1, #committed do
        commit_parts[#commit_parts + 1] = string.format("%s (%s)", committed[i][1], committed[i][2])
    end
    local commit_str = #commit_parts > 0 and table.concat(commit_parts, ", ") or "none"
    local versions = {}
    if version_info.corpus_version then
        versions[#versions + 1] = "corpus " .. version_info.corpus_version
    end
    if version_info.command_version then
        versions[#versions + 1] = "command " .. version_info.command_version
    end
    local version_str = #versions > 0 and table.concat(versions, ", ") or "unchanged"
    print("Commits: " .. commit_str)
    print("Versions: " .. version_str)
    print("Install prefix: " .. tostring(prefix))
    print("Push state: " .. tostring(push_state))
end

function M.format_commit_status(committed)
    if #committed == 0 then
        return "Nothing was committed."
    end
    local parts = {}
    for i = 1, #committed do
        parts[#parts + 1] = string.format("%s (%s)", committed[i][1], committed[i][2])
    end
    return string.format("Committed before failure: %s. Remaining steps were not committed.", table.concat(parts, ", "))
end

return M
