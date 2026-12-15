-- dev/versions.lua: Step 4 — decide and apply corpus and command version bumps.
-- May require: posix, dev.util, dev.context, dev.claim, dev.edit, dev.version_files.
-- Contract: returns `version_info` = { corpus_version, command_version, summary }
-- (fields nil when unchanged) and appends edited version files to `changes`.

local posix = require("tam.posix")
local util = require("dev.util")
local context = require("dev.context")
local claim = require("dev.claim")
local edit = require("dev.edit")
local version_files = require("dev.version_files")

local trim = util.trim
local is_list_member = util.is_list_member

local M = {}

function M.step_versions(root, changes, claim_state, dry_run, today)
    print("== 4. Versions ==")
    today = today or os.date("%Y-%m-%d")
    local has_corpus = #changes.corpus > 0
    local has_command = #changes.command > 0

    local result = {
        corpus_version = nil,
        command_version = nil,
        summary = nil,
    }

    if not has_corpus and not has_command then
        print("No corpus or command changes; version files unchanged.")
        if not dry_run then
            while not result.summary or result.summary == "" do
                result.summary = trim(context.read_answer("One-line summary: "))
            end
        end
        return result
    end

    local already_bumped = {}
    local need_corpus_bump = false
    local corpus_old, corpus_patch, corpus_minor
    if has_corpus then
        local wt_corpus = version_files.read_corpus_version(root, false)
        local head_corpus = version_files.read_corpus_version(root, true)
        if wt_corpus ~= head_corpus then
            print("Corpus: already bumped to " .. wt_corpus)
            already_bumped[#already_bumped + 1] = { wt_corpus, "corpus" }
            result.corpus_version = wt_corpus
            result.summary = version_files.recover_existing_summary(root, wt_corpus, "corpus")
        else
            need_corpus_bump = true
            corpus_old = head_corpus
            local bump_base = head_corpus
            local alot_ver_file = posix.join(posix.dirname(tostring(root)), "tam-alot", "knowledge", "version")
            if posix.is_file(alot_ver_file) then
                local alot_ver = trim(posix.read_file(alot_ver_file) or "")
                local ok_a, a1, a2, a3 = pcall(version_files.parse_semver, alot_ver, "tam-alot corpus")
                local ok_b, b1, b2, b3 = pcall(version_files.parse_semver, head_corpus, "corpus")
                if ok_a and ok_b and (a1 > b1 or (a1 == b1 and (a2 > b2 or (a2 == b2 and a3 > b3)))) then
                    bump_base = alot_ver
                end
            end
            corpus_patch, corpus_minor = version_files.next_versions(bump_base, "corpus")
            if dry_run then
                print(string.format(
                    "Corpus version: %s -> %s (patch, default) or %s (minor)",
                    head_corpus, corpus_patch, corpus_minor
                ))
            end
        end
    end

    local need_cmd_bump = false
    local cmd_old, cmd_patch, cmd_minor
    if has_command then
        local wt_cmd = version_files.read_command_version(root, false)
        local head_cmd = version_files.read_command_version(root, true)
        if wt_cmd ~= head_cmd then
            print("Command: already bumped to " .. wt_cmd)
            already_bumped[#already_bumped + 1] = { wt_cmd, "command" }
            result.command_version = wt_cmd
            if not result.summary then
                result.summary = version_files.recover_existing_summary(root, wt_cmd, "command")
            end
        else
            need_cmd_bump = true
            cmd_old = head_cmd
            cmd_patch, cmd_minor = version_files.next_versions(head_cmd, "command")
            if dry_run then
                print(string.format(
                    "Command version: %s -> %s (patch, default) or %s (minor)",
                    head_cmd, cmd_patch, cmd_minor
                ))
            end
        end
    end

    if dry_run then
        return result
    end

    local corpus_choice_kind, corpus_choice_ver
    if need_corpus_bump then
        corpus_choice_kind, corpus_choice_ver = version_files.prompt_bump_choice("Corpus", corpus_old, corpus_patch, corpus_minor)
        result.corpus_version = corpus_choice_ver
    end

    local cmd_choice_kind, cmd_choice_ver
    if need_cmd_bump then
        cmd_choice_kind, cmd_choice_ver = version_files.prompt_bump_choice("Command", cmd_old, cmd_patch, cmd_minor)
        result.command_version = cmd_choice_ver
    end

    if need_corpus_bump or need_cmd_bump or not result.summary then
        while not result.summary or result.summary == "" do
            result.summary = trim(context.read_answer("One-line summary: "))
        end
    end

    local edited_files = {}
    local texts = {}
    if need_corpus_bump then
        local targets = { "knowledge/version", "ROADMAP.md" }
        claim.step_claim(root, targets, claim_state, false)
        local touched = version_files.apply_corpus_version_edits(root, corpus_old, corpus_choice_ver, result.summary, today, texts)
        for i = 1, #touched do edited_files[#edited_files + 1] = touched[i] end
    end

    if need_cmd_bump then
        local targets = { "src/version.h", "VERSION", version_files.command_test_runner(root), "ROADMAP.md", "docs/plans/development.md" }
        claim.step_claim(root, targets, claim_state, false)
        local touched = version_files.apply_command_version_edits(root, cmd_old, cmd_choice_ver, cmd_choice_kind, result.summary, today, texts)
        for i = 1, #touched do edited_files[#edited_files + 1] = touched[i] end
    end

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    local missing = {}
    for i = 1, #already_bumped do
        local ver, kind = already_bumped[i][1], already_bumped[i][2]
        if not edit.history_row_present(edit.staged_text(texts, roadmap), ver, kind) then
            missing[#missing + 1] = { ver, kind }
        end
    end
    if #missing > 0 then
        claim.step_claim(root, { "ROADMAP.md" }, claim_state, false)
        for i = 1, #missing do
            local ver, kind = missing[i][1], missing[i][2]
            edit.insert_history_row(texts, roadmap, ver, kind, result.summary, today)
            print(string.format("Added the missing ROADMAP history row for %s %s.", kind, ver))
        end
        edited_files[#edited_files + 1] = "ROADMAP.md"
    end
    edit.write_staged(texts)

    for i = 1, #edited_files do
        local rel = edited_files[i]
        if not is_list_member(changes.paths, rel) then
            changes.paths[#changes.paths + 1] = rel
            if rel:sub(1, 10) == "knowledge/" then
                changes.corpus[#changes.corpus + 1] = rel
            elseif rel:sub(1, 4) == "src/" then
                changes.command[#changes.command + 1] = rel
            else
                changes.other[#changes.other + 1] = rel
            end
        end
    end

    return result
end

return M
