-- dev/version_files.lua: Read and apply corpus and command version file edits.
-- May require: posix, re, dev.util, dev.context, dev.exec, dev.edit.
-- Uses staged `texts` maps from dev.edit so multi-file bumps are atomic.

local posix = require("tam.posix")
local re = require("tam.re")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")
local edit = require("dev.edit")

local trim = util.trim

local M = {}

function M.parse_semver(ver_str, label)
    local a, b, c = trim(ver_str):match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then
        context.dev_error(string.format("invalid %s version %q (expected X.Y.Z)", label, tostring(ver_str)))
    end
    return tonumber(a), tonumber(b), tonumber(c)
end

function M.next_versions(ver_str, label)
    local major, minor, patch = M.parse_semver(ver_str, label)
    return string.format("%d.%d.%d", major, minor, patch + 1),
           string.format("%d.%d.0", major, minor + 1)
end

function M.read_command_version_from_text(text, source_label)
    source_label = source_label or "src/version.h"
    local m = re.search('^#define\\s+TAM_COMMAND_VERSION\\s+"([^"]+)"', text, re.M)
    if not m then
        context.dev_error(source_label .. ": missing TAM_COMMAND_VERSION definition")
    end
    return trim(m:group(1))
end

function M.read_corpus_version(root, from_head)
    if from_head then
        local res = exec.run_git(root, "show", "HEAD:knowledge/version")
        return trim(res.stdout)
    end
    local path = posix.join(tostring(root), "knowledge", "version")
    if not posix.is_file(path) then
        context.dev_error("knowledge/version not found")
    end
    return trim(posix.read_file(path))
end

function M.read_command_version(root, from_head)
    if from_head then
        local res = exec.run_git(root, "show", "HEAD:src/version.h")
        return M.read_command_version_from_text(res.stdout, "HEAD:src/version.h")
    end
    local path = posix.join(tostring(root), "src", "version.h")
    if not posix.is_file(path) then
        context.dev_error("src/version.h not found")
    end
    return M.read_command_version_from_text(posix.read_file(path), "src/version.h")
end

function M.recover_existing_summary(root, ver_str, kind)
    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    if not posix.is_file(roadmap) then
        return nil
    end
    local text = posix.read_file(roadmap) or ""
    local pattern = "^\\|\\s*\\*\\*" .. re.escape(ver_str) .. "\\s+" .. re.escape(kind) .. "\\*\\*\\s*\\|\\s*([^|]+?)\\s*\\|"
    local m = re.search(pattern, text, re.M)
    return m and trim(m:group(1)) or nil
end

function M.prompt_bump_choice(lane_label, current_ver, patch_ver, minor_ver)
    while true do
        local prompt = string.format(
            "%s version (%s -> patch %s or minor %s) [p]atch (default) / [m]inor: ",
            lane_label, current_ver, patch_ver, minor_ver
        )
        local ans = trim(context.read_answer(prompt)):lower()
        if ans == "" or ans == "p" or ans == "patch" then
            return "patch", patch_ver
        end
        if ans == "m" or ans == "minor" then
            return "minor", minor_ver
        end
        print("Please answer 'p' (patch) or 'm' (minor).")
    end
end

function M.apply_corpus_version_edits(root, old_ver, new_ver, summary, today, texts)
    local owned = texts == nil
    texts = owned and {} or texts
    local cmd_ver = M.read_command_version(root, false)
    local version_file = posix.join(tostring(root), "knowledge", "version")
    edit.replace_once(texts, version_file, old_ver, new_ver)

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    edit.replace_once(
        texts,
        roadmap,
        string.format("**Current Corpus Version:** `%s`.", old_ver),
        string.format("**Current Corpus Version:** `%s`.", new_ver)
    )
    edit.replace_once(
        texts,
        roadmap,
        string.format("| `dev` | %s / %s |", cmd_ver, old_ver),
        string.format("| `dev` | %s / %s |", cmd_ver, new_ver)
    )
    edit.insert_history_row(texts, roadmap, new_ver, "corpus", summary, today)
    if owned then
        edit.write_staged(texts)
    end
    return { "knowledge/version", "ROADMAP.md" }
end

function M.command_test_runner(root)
    local lua_runner = posix.join(tostring(root), "tests", "run.lua")
    if posix.is_file(lua_runner) then
        return "tests/run.lua"
    end
    return "tests/run.sh"
end

function M.apply_command_version_edits(root, old_ver, new_ver, bump_kind, summary, today, texts)
    local owned = texts == nil
    texts = owned and {} or texts
    local corpus_ver = trim(edit.staged_text(texts, posix.join(tostring(root), "knowledge", "version")))
    local version_h = posix.join(tostring(root), "src", "version.h")
    edit.replace_once(
        texts,
        version_h,
        '^(#define\\s+TAM_COMMAND_VERSION\\s+")' .. re.escape(old_ver) .. '(")$',
        "\\g<1>" .. new_ver .. "\\g<2>",
        true
    )

    edit.replace_once(
        texts,
        posix.join(tostring(root), "VERSION"),
        "^" .. re.escape(old_ver) .. "$",
        new_ver,
        true
    )

    local run_rel = M.command_test_runner(root)
    local run_file = posix.join(tostring(root), run_rel)
    edit.replace_once(
        texts,
        run_file,
        "^tam command " .. old_ver,
        "^tam command " .. new_ver
    )

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    edit.replace_once(
        texts,
        roadmap,
        string.format("**Current Command Version:** `%s`.", old_ver),
        string.format("**Current Command Version:** `%s`.", new_ver)
    )
    edit.replace_once(
        texts,
        roadmap,
        string.format("| `dev` | %s / %s |", old_ver, corpus_ver),
        string.format("| `dev` | %s / %s |", new_ver, corpus_ver)
    )
    edit.insert_history_row(texts, roadmap, new_ver, "command", summary, today)

    local dev_md = posix.join(tostring(root), "docs", "plans", "development.md")
    local entry = string.format("- **%s:** Command %s (%s): %s\n", today, new_ver, bump_kind, summary)
    edit.replace_once(
        texts,
        dev_md,
        "(^## Decision record\\n+(?:[^-\\n][^\\n]*\\n+)*)(- \\*\\*)",
        function(m)
            return (m:group(1) or "") .. entry .. (m:group(2) or "")
        end,
        true
    )
    if owned then
        edit.write_staged(texts)
    end
    return { "src/version.h", "VERSION", run_rel, "ROADMAP.md", "docs/plans/development.md" }
end

return M
