#!/usr/bin/env luajit
-- update.lua: Non-interactive single-command corpus update.
--
-- Edit any file under knowledge/ in tam-bud and/or the sibling tam-alot,
-- then run one command from either checkout:
--
--   make update             # in tam-bud
--   make update             # in tam-alot (delegates to tam-bud)
--
-- The script takes it from there: preflight, auto version bump (patch by
-- default, MINOR=1 for a minor bump), full-Guide rebuild and checks,
-- per-repo commits, development install to PREFIX (default ~/.local),
-- and push of dev when upstream is clean (NO_PUSH=1 skips the push).
--
-- This is the non-interactive counterpart to the interactive
-- tools/dev.lua loop behind `make dev`.

local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/lib/?.lua;" .. script_dir .. "/?.lua;" .. package.path

local posix = require("posix")
local proc = require("proc")
local json = require("json")
local cli = require("cli")
local dev = require("dev")

local C = posix.C

local M = {}

M.ALOT_REPO = "tam-alot"
M.BUD_REPO = "tam-bud"

local function trim(s)
    if not s then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function rstrip_slash(s)
    return (s:gsub("/+$", ""))
end

local function split_lines(s)
    local out = {}
    if not s or s == "" then return out end
    local pos = 1
    local len = #s
    while pos <= len do
        local nl = s:find("\n", pos, true)
        if not nl then
            local line = s:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            out[#out + 1] = line
            break
        end
        local line = s:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        out[#out + 1] = line
        pos = nl + 1
    end
    return out
end

local function split_nul(s)
    local out = {}
    if not s or s == "" then return out end
    local pos = 1
    local len = #s
    while pos <= len do
        local nul = s:find("\0", pos, true)
        if not nul then
            out[#out + 1] = s:sub(pos)
            break
        end
        out[#out + 1] = s:sub(pos, nul - 1)
        pos = nul + 1
    end
    return out
end

local function expanduser(p)
    if not p then return p end
    local home = os.getenv("HOME") or ""
    if p == "~" then return home ~= "" and home or "~" end
    if p:sub(1, 2) == "~/" then return home .. p:sub(2) end
    return p
end

local function resolve_path(p)
    local r = posix.realpath(p)
    if r then return r end
    local abs = posix.abspath(p)
    local tail = {}
    local cur = abs
    while cur ~= "/" and cur ~= "." and cur ~= "" do
        local rr = posix.realpath(cur)
        if rr then
            for i = #tail, 1, -1 do
                rr = posix.join(rr, tail[i])
            end
            return posix.normpath(rr)
        end
        tail[#tail + 1] = posix.basename(cur)
        local parent = posix.dirname(cur)
        if parent == cur then break end
        cur = parent
    end
    return abs
end

local function which(name)
    if not name or name == "" then return nil end
    if name:find("/", 1, true) then
        if posix.is_file(name) and C.access(name, 1) == 0 then return name end
        return nil
    end
    local path_str = os.getenv("PATH") or "/usr/bin:/bin"
    for dir in path_str:gmatch("[^:]+") do
        local cand = dir .. "/" .. name
        if posix.is_file(cand) and C.access(cand, 1) == 0 then return cand end
    end
    return nil
end

local function is_list_member(list, val)
    for i = 1, #list do
        if list[i] == val then return true end
    end
    return false
end

function M.alot_default(bud_root)
    local cand = posix.join(posix.dirname(tostring(bud_root)), M.ALOT_REPO)
    return posix.is_dir(cand) and cand or nil
end

function M.parse_args(argv)
    argv = argv or {}
    local opts = cli.parse(argv, {
        flags = {
            minor = true,
            ["no-push"] = true,
            ["dry-run"] = true,
            help = true,
        },
        options = {
            root = true,
            alot = true,
            summary = true,
            prefix = true,
        },
        shorts = { h = "help" },
    })
    return {
        root = opts.root,
        alot = opts.alot,
        minor = opts.minor == true,
        summary = opts.summary,
        prefix = opts.prefix or "~/.local",
        no_push = opts["no-push"] == true,
        dry_run = opts["dry-run"] == true,
        help = opts.help == true,
    }
end

function M.preflight_repo(root, label)
    local branch_res = dev.run_git(root, "symbolic-ref", "--quiet", "--short", "HEAD", { check = false })
    local branch = branch_res.code == 0 and trim(branch_res.stdout) or ""
    if branch ~= "dev" then
        dev.dev_error(string.format(
            "%s: must be on branch 'dev' (current: %s).",
            label, branch ~= "" and branch or "detached HEAD"
        ))
    end
    local git_dir_res = dev.run_git(root, "rev-parse", "--git-dir")
    local git_dir = trim(git_dir_res.stdout)
    if git_dir:sub(1, 1) ~= "/" then
        git_dir = resolve_path(posix.join(tostring(root), git_dir))
    end
    local markers = {
        { "merge", posix.join(git_dir, "MERGE_HEAD") },
        { "rebase", posix.join(git_dir, "rebase-merge") },
        { "rebase", posix.join(git_dir, "rebase-apply") },
        { "cherry-pick", posix.join(git_dir, "CHERRY_PICK_HEAD") },
    }
    for i = 1, #markers do
        local op_name, marker = markers[i][1], markers[i][2]
        if posix.exists(marker) then
            dev.dev_error(string.format("%s: %s in progress (%s exists).", label, op_name, posix.basename(marker)))
        end
    end
end

function M.scope_covers(repo, repo_scope, rel_path)
    local prefix = repo .. "/"
    if repo_scope == repo or not repo_scope or repo_scope == "" then
        return true
    end
    local rel_scope
    if repo_scope:sub(1, #prefix) == prefix then
        rel_scope = rstrip_slash(repo_scope:sub(#prefix + 1))
    else
        rel_scope = rstrip_slash(repo_scope)
    end
    if rel_scope == "" then
        return true
    end
    local p = posix.normpath(rel_path)
    local s = posix.normpath(rel_scope)
    if s == "." or s == "" then return true end
    return p == s or p:sub(1, #s + 1) == (s .. "/")
end

function M.scan_repo(root, repo, owner, session)
    local claims_res = proc.run(
        { "tam-work", "status", "--json", "--repo", repo },
        { cwd = tostring(root), capture = true }
    )
    if claims_res.code ~= 0 then
        local detail = trim((claims_res.stderr ~= "" and claims_res.stderr) or claims_res.stdout)
        dev.dev_error(string.format("tam-work status failed for %s: %s", repo, detail))
    end
    local raw_json = (claims_res.stdout and claims_res.stdout ~= "") and claims_res.stdout or "[]"
    local ok, all_claims = pcall(json.decode, raw_json)
    if not ok then
        dev.dev_error("invalid JSON from tam-work status: " .. tostring(all_claims))
    end
    local other_claims = {}
    for i = 1, #all_claims do
        local row = all_claims[i]
        if row.status ~= "released" and not (row.owner == owner and row.session == session) then
            other_claims[#other_claims + 1] = row
        end
    end

    local status_res = dev.run_git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all")
    local tokens = split_nul(status_res.stdout)
    local paths, untracked, excluded, seen = {}, {}, {}, {}
    local idx = 1
    while idx <= #tokens do
        local entry = tokens[idx]
        idx = idx + 1
        if #entry >= 4 then
            local xy = entry:sub(1, 2)
            local path = rstrip_slash(entry:sub(4))
            if not dev.is_generated_path(path) then
                local match = nil
                for i = 1, #other_claims do
                    local row = other_claims[i]
                    local scopes = row.scopes or {}
                    for j = 1, #scopes do
                        if M.scope_covers(repo, scopes[j], path) then
                            match = row
                            break
                        end
                    end
                    if match then break end
                end
                if match ~= nil then
                    excluded[#excluded + 1] = { path, match }
                else
                    if not seen[path] then
                        seen[path] = true
                        paths[#paths + 1] = path
                    end
                    if xy == "??" then
                        untracked[path] = true
                    end
                end
            end
        end
    end

    local corpus, command, other = {}, {}, {}
    for i = 1, #paths do
        local p = paths[i]
        if p:sub(1, 10) == "knowledge/" then
            corpus[#corpus + 1] = p
        elseif p:sub(1, 4) == "src/" then
            command[#command + 1] = p
        else
            other[#other + 1] = p
        end
    end
    return {
        paths = paths,
        untracked = untracked,
        corpus = corpus,
        command = command,
        other = other,
        excluded = excluded,
    }
end

function M.print_changes(label, changes)
    print(string.format("-- %s --", label))
    local groups = {
        { "corpus", "Corpus (knowledge/)" },
        { "command", "Command (src/)" },
        { "other", "Other" },
    }
    for i = 1, #groups do
        local key, title = groups[i][1], groups[i][2]
        local items = changes[key]
        if items and #items > 0 then
            print(title .. ":")
            for j = 1, #items do
                local p = items[j]
                local tag = changes.untracked[p] and " (untracked)" or ""
                print(string.format("  %s%s", p, tag))
            end
        end
    end
    for i = 1, #changes.excluded do
        local path, row = changes.excluded[i][1], changes.excluded[i][2]
        print(string.format("  %s (excluded: claimed by %s, %s)", path, tostring(row.owner), tostring(row.id)))
    end
    if #changes.paths == 0 then
        print("  (clean)")
    end
end

function M.read_alot_version(alot_root, from_head)
    if from_head then
        local res = dev.run_git(alot_root, "show", "HEAD:VERSION")
        return trim(res.stdout)
    end
    local path = posix.join(tostring(alot_root), "VERSION")
    if not posix.is_file(path) then
        dev.dev_error("tam-alot VERSION not found")
    end
    return trim(posix.read_file(path))
end

function M.bump_alot_version(alot_root, old_ver, new_ver)
    local version_file = posix.join(tostring(alot_root), "VERSION")
    local current = trim(posix.read_file(version_file) or "")
    if current ~= old_ver then
        dev.dev_error(string.format("tam-alot VERSION no longer reads %q", old_ver))
    end
    local texts = {}
    dev.replace_once(texts, version_file, old_ver, new_ver)
    local roadmap = posix.join(tostring(alot_root), "ROADMAP.md")
    local alot_patterns = {
        { "^(- \\*\\*Current version:\\*\\* `)\\d+\\.\\d+\\.\\d+(`.*)$", "\\g<1>" .. new_ver .. "\\g<2>" },
        { "(^\\| PH01 \\| )\\d+\\.\\d+\\.\\d+( \\|)", "\\g<1>" .. new_ver .. "\\g<2>" },
        { "(^### Phase PH01: Establish Volume 1 \\()\\d+\\.\\d+\\.\\d+(\\))", "\\g<1>" .. new_ver .. "\\g<2>" },
        { "(^\\| )\\d+\\.\\d+\\.\\d+( \\| Move extended Guide)", "\\g<1>" .. new_ver .. "\\g<2>" },
    }
    for i = 1, #alot_patterns do
        dev.replace_once(texts, roadmap, alot_patterns[i][1], alot_patterns[i][2], true)
    end
    dev.write_staged(texts)
    return { "VERSION", "ROADMAP.md" }
end

-- One corpus version names both volumes: the assembled corpus reports
-- tam-bud/knowledge/version, while tam-alot/VERSION continues the same
-- series. A Volume 1 page edit must therefore bump both, or the command
-- cannot tell that the corpus changed.
function M.corpus_target(bud_head, bud_work, alot_head, alot_work, minor)
    local function newer(a, b)
        local x = { dev.parse_semver(a, "corpus") }
        local y = { dev.parse_semver(b, "corpus") }
        for i = 1, 3 do
            if x[i] ~= y[i] then
                return x[i] > y[i]
            end
        end
        return false
    end
    local base = bud_head
    if alot_head ~= nil and newer(alot_head, base) then
        base = alot_head
    end
    local raised = {}
    if bud_work ~= nil and bud_work ~= bud_head then
        raised[#raised + 1] = bud_work
    end
    if alot_head ~= nil and alot_work ~= nil and alot_work ~= alot_head then
        raised[#raised + 1] = alot_work
    end
    if #raised > 0 then
        local target = raised[1]
        for i = 2, #raised do
            if newer(raised[i], target) then
                target = raised[i]
            end
        end
        return target
    end
    local patch, minor_v = dev.next_versions(base, "corpus")
    return minor and minor_v or patch
end

function M.default_summary(bud_changes, alot_changes, forced)
    if forced and forced ~= "" then
        return forced
    end
    local pages = {}
    for i = 1, #bud_changes.corpus do pages[#pages + 1] = bud_changes.corpus[i] end
    for i = 1, #alot_changes.corpus do pages[#pages + 1] = "tam-alot/" .. alot_changes.corpus[i] end
    local rest_count = #bud_changes.command + #bud_changes.other + #alot_changes.other
    if #pages > 0 and rest_count == 0 then
        if #pages == 1 then
            return "Update " .. pages[1]
        end
        return string.format("Update %d Guide pages", #pages)
    end
    if #bud_changes.paths + #alot_changes.paths == 1 then
        local only = bud_changes.paths[1] or ("tam-alot/" .. alot_changes.paths[1])
        return "Update " .. only
    end
    return "Update Guide and tooling"
end

function M.step_build_and_test(bud_root, alot_root, has_command, bud_changes)
    print("== 4. Build and test ==")
    local extra = { "SKIP_COVERAGE_CHECK=1" }
    if alot_root ~= nil then
        extra[#extra + 1] = "TAM_ALOT_SRC=" .. tostring(alot_root)
    end
    if not has_command then
        extra[#extra + 1] = "SKIP_UNIT_TESTS=1"
    end
    local target = has_command and "test" or "corpus-check"
    local make_args = { target }
    for i = 1, #extra do make_args[#make_args + 1] = extra[i] end
    make_args[#make_args + 1] = { stream = true }
    local res = dev.run_make(bud_root, unpack(make_args))
    if res.code ~= 0 then
        print()
        print(table.concat(dev.explain_test_failure(res.stdout, bud_changes), "\n"))
        dev.dev_error(string.format("make %s failed; nothing was committed.", target))
    end
    if not has_command then
        local repo_res = dev.run_make(bud_root, "check-repo", { stream = true })
        if repo_res.code ~= 0 then
            dev.dev_error("repository consistency check failed; nothing was committed.")
        end
    end
    print(string.format("make %s passed.", target))
end

function M.commit_repo(root, rel_paths, untracked, subject)
    if not rel_paths or #rel_paths == 0 then
        dev.dev_error("nothing to commit: no paths supplied; caller must skip repos without changes.")
    end
    local to_add = {}
    for i = 1, #rel_paths do
        local p = rel_paths[i]
        if untracked and untracked[p] then
            to_add[#to_add + 1] = p
        end
    end
    if #to_add > 0 then
        local add_args = { "add", "--" }
        for i = 1, #to_add do add_args[#add_args + 1] = to_add[i] end
        dev.run_git(root, unpack(add_args))
    end
    local c_args = { "commit", "-m", subject, "--" }
    for i = 1, #rel_paths do c_args[#c_args + 1] = rel_paths[i] end
    dev.run_git(root, unpack(c_args))
    local sha = trim(dev.run_git(root, "rev-parse", "--short", "HEAD").stdout)
    print(string.format("Committed %s: %s", sha, subject))
    return sha
end

function M.push_repo(root, label)
    local up_res = dev.run_git(root, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}", { check = false })
    if up_res.code ~= 0 then
        return label .. ": not pushed (no upstream)"
    end
    dev.run_git(root, "fetch")
    local ahead = trim(dev.run_git(root, "log", "--oneline", "HEAD..@{u}").stdout)
    if ahead ~= "" then
        print(label .. ": upstream has new commits; not pushing.")
        return label .. ": not pushed (upstream has new commits)"
    end
    dev.run_git(root, "push", "origin", "dev")
    print(label .. ": pushed dev to origin.")
    return label .. ": pushed origin/dev"
end

function M.step_install(bud_root, alot_root, raw_prefix, has_command, corpus_only)
    print("== 6. Install ==")
    local expanded = expanduser(raw_prefix)
    if resolve_path(expanded) == resolve_path("/usr/local") then
        dev.dev_error("refusing to install to /usr/local.")
    end
    if has_command then
        local cmd_res = dev.run_make(bud_root, "command", { stream = true })
        if cmd_res.code ~= 0 then
            dev.dev_error("make command failed:\n" .. trim(cmd_res.stdout))
        end
    end
    local target
    if alot_root ~= nil then
        target = "install-full"
    elseif corpus_only then
        target = "install-corpus"
    else
        target = "install"
    end
    local inst_args = { target, "PREFIX=" .. expanded }
    if alot_root ~= nil then
        inst_args[#inst_args + 1] = "TAM_ALOT_SRC=" .. tostring(alot_root)
    end
    local inst_res = dev.run_make(bud_root, unpack(inst_args))
    if inst_res.code ~= 0 then
        dev.dev_error(string.format("make %s PREFIX=%s failed:\n%s", target, expanded, trim(inst_res.stdout)))
    end
    local type_res = proc.run({ "bash", "-c", "type -a tam" }, { capture = true })
    local type_out = trim(type_res.stdout)
    if type_out ~= "" then
        print(type_out)
    end
    local expected_bin = posix.join(expanded, "bin", "tam")
    local first_line = split_lines(type_res.stdout)[1] or ""
    local first_path = first_line:match(" is (.*)$")
    first_path = first_path and trim(first_path) or ""
    if first_path == "" or resolve_path(first_path) ~= resolve_path(expected_bin) then
        dev.dev_error(string.format(
            "expected first 'type -a tam' entry to be %s, got %s",
            expected_bin, first_line ~= "" and first_line or "(none)"
        ))
    end
    local ver_res = proc.run({ expected_bin, "--version" }, { capture = true })
    if ver_res.code ~= 0 then
        dev.dev_error(string.format("%s --version failed:\n%s", expected_bin, trim(ver_res.stderr)))
    end
    print((ver_res.stdout:gsub("%s+$", "")))
    print("Reminder: run 'hash -r' in your interactive shell to refresh command lookup.")
    return expanded
end

function M._proposed_bumps(bud_root, alot_root, bud, alot_changes, minor)
    local out = {}
    local kind = minor and "minor" or "patch"
    if #bud.corpus > 0 then
        local head = dev.read_corpus_version(bud_root, true)
        local patch, minor_v = dev.next_versions(head, "corpus")
        out[#out + 1] = { "Corpus", head, string.format("%s (%s)", minor and minor_v or patch, kind) }
    end
    if #bud.command > 0 then
        local head = dev.read_command_version(bud_root, true)
        local patch, minor_v = dev.next_versions(head, "command")
        out[#out + 1] = { "Command", head, string.format("%s (%s)", minor and minor_v or patch, kind) }
    end
    if alot_root ~= nil and #alot_changes.corpus > 0 then
        local head = M.read_alot_version(alot_root, true)
        local patch, minor_v = dev.next_versions(head, "tam-alot corpus")
        out[#out + 1] = { "Volume 1", head, string.format("%s (%s)", minor and minor_v or patch, kind) }
    end
    return out
end

function M.main(argv, root, alot)
    local ok_parse, parsed = pcall(M.parse_args, argv)
    if not ok_parse then
        io.stderr:write("update.lua: " .. tostring(parsed) .. "\n")
        return 2
    end
    if parsed.help then
        print("usage: update.lua [-h] [--root ROOT] [--alot ALOT] [--minor] [--summary SUMMARY] [--prefix PREFIX] [--no-push] [--dry-run]")
        print("")
        print("Non-interactive single-command corpus update.")
        print("")
        print("options:")
        print("  -h, --help         show this help message and exit")
        print("  --root ROOT        tam-bud checkout (used for fixtures)")
        print("  --alot ALOT        tam-alot checkout (default: sibling ../tam-alot)")
        print("  --minor            take the minor bump instead of the patch bump")
        print("  --summary SUMMARY  one-line change summary (default: derived)")
        print("  --prefix PREFIX    install prefix (default: ~/.local)")
        print("  --no-push          commit and install but do not push dev")
        print("  --dry-run          preview collected changes and proposed versions; change nothing")
        return 0
    end

    local bud_root = (root or parsed.root) and resolve_path(root or parsed.root)
        or resolve_path(posix.dirname(posix.abspath(script_dir)))
    local alot_root = (alot or parsed.alot) and resolve_path(alot or parsed.alot)
        or M.alot_default(bud_root)
    if alot_root ~= nil and not posix.is_dir(alot_root) then
        io.stderr:write(string.format("Error: tam-alot checkout not found: %s\n", tostring(alot_root)))
        return 1
    end

    local ts = os.date("!%Y%m%dT%H%M%SZ")
    local claim_state = { owner = "fred", session = "make-update-" .. ts, active = false }
    local committed = {}

    local function release_all(note)
        dev.release_claim(bud_root, claim_state, note)
        if alot_root ~= nil then
            claim_state.active = true
            dev.release_claim(alot_root, claim_state, note)
        end
    end

    local ok, res = pcall(function()
        print("== 1. Preflight ==")
        if not which("tam-work") then
            dev.dev_error("tam-work not found on PATH.")
        end
        M.preflight_repo(bud_root, M.BUD_REPO)
        if alot_root ~= nil then
            M.preflight_repo(alot_root, M.ALOT_REPO)
        end
        print("Preflight ok: on dev, tam-work ready.")

        print("== 2. Collect changes ==")
        local bud = M.scan_repo(bud_root, M.BUD_REPO, claim_state.owner, claim_state.session)
        local alot_changes
        if alot_root ~= nil then
            alot_changes = M.scan_repo(alot_root, M.ALOT_REPO, claim_state.owner, claim_state.session)
        else
            alot_changes = { paths = {}, untracked = {}, corpus = {}, command = {}, other = {}, excluded = {} }
        end
        M.print_changes(M.BUD_REPO, bud)
        if alot_root ~= nil then
            M.print_changes(M.ALOT_REPO, alot_changes)
        end
        if #bud.paths == 0 and #alot_changes.paths == 0 then
            print("Nothing to update.")
            return 0
        end
        if parsed.dry_run then
            local bumps = M._proposed_bumps(bud_root, alot_root, bud, alot_changes, parsed.minor)
            for i = 1, #bumps do
                print(string.format("%s: %s -> %s", bumps[i][1], bumps[i][2], bumps[i][3]))
            end
            print("Dry run: nothing was written, built or committed.")
            return 0
        end

        print("== 3. Versions ==")
        local today = os.date("%Y-%m-%d")
        local bump_kind = parsed.minor and "minor" or "patch"
        local summary = M.default_summary(bud, alot_changes, parsed.summary)
        local bud_corpus_ver, bud_cmd_ver, alot_ver
        local corpus_changed = #bud.corpus > 0
            or (alot_root ~= nil and #alot_changes.corpus > 0)
        if corpus_changed then
            local wt = dev.read_corpus_version(bud_root, false)
            local head = dev.read_corpus_version(bud_root, true)
            local alot_head, alot_wt
            if alot_root ~= nil then
                alot_head = M.read_alot_version(alot_root, true)
                alot_wt = M.read_alot_version(alot_root, false)
            end
            bud_corpus_ver = M.corpus_target(head, wt, alot_head, alot_wt, parsed.minor)
            if wt ~= bud_corpus_ver then
                dev.step_claim(bud_root, { "knowledge/version", "ROADMAP.md" }, claim_state, false)
                dev.apply_corpus_version_edits(bud_root, wt, bud_corpus_ver, summary, today)
                for _, rel in ipairs({ "knowledge/version", "ROADMAP.md" }) do
                    if not is_list_member(bud.paths, rel) then
                        bud.paths[#bud.paths + 1] = rel
                    end
                end
                bud.corpus[#bud.corpus + 1] = "knowledge/version"
                print(string.format("Corpus: %s -> %s (%s)", wt, bud_corpus_ver, bump_kind))
            else
                print("Corpus: already bumped to " .. wt)
            end
            if alot_root ~= nil and #alot_changes.corpus > 0 then
                alot_ver = bud_corpus_ver
                if alot_wt ~= alot_ver then
                    dev.step_claim(alot_root, { "VERSION", "ROADMAP.md" }, claim_state, false)
                    local alot_bumped = M.bump_alot_version(alot_root, alot_wt, alot_ver)
                    for i = 1, #alot_bumped do
                        local rel = alot_bumped[i]
                        if not is_list_member(alot_changes.paths, rel) then
                            alot_changes.paths[#alot_changes.paths + 1] = rel
                        end
                    end
                    print(string.format("Volume 1: %s -> %s (%s)", alot_wt, alot_ver, bump_kind))
                else
                    print("Volume 1: already bumped to " .. alot_wt)
                end
            end
        end
        if #bud.command > 0 then
            local wt = dev.read_command_version(bud_root, false)
            local head = dev.read_command_version(bud_root, true)
            if wt ~= head then
                bud_cmd_ver = wt
                print("Command: already bumped to " .. wt)
            else
                local patch, minor = dev.next_versions(head, "command")
                bud_cmd_ver = parsed.minor and minor or patch
                dev.step_claim(bud_root, { "src/version.h", "tests/run.sh", "ROADMAP.md", "docs/plans/development.md" }, claim_state, false)
                dev.apply_command_version_edits(bud_root, head, bud_cmd_ver, bump_kind, summary, today)
                for _, rel in ipairs({ "src/version.h", "tests/run.sh", "ROADMAP.md", "docs/plans/development.md" }) do
                    if not is_list_member(bud.paths, rel) then
                        bud.paths[#bud.paths + 1] = rel
                    end
                end
                print(string.format("Command: %s -> %s (%s)", head, bud_cmd_ver, bump_kind))
            end
        end
        if alot_root ~= nil and #alot_changes.corpus > 0 then
            local wt = M.read_alot_version(alot_root, false)
            local head = M.read_alot_version(alot_root, true)
            if wt ~= head then
                alot_ver = wt
                print("Volume 1: already bumped to " .. wt)
            else
                local patch, minor = dev.next_versions(head, "tam-alot corpus")
                alot_ver = parsed.minor and minor or patch
                dev.step_claim(alot_root, { "VERSION", "ROADMAP.md" }, claim_state, false)
                local alot_bumped = M.bump_alot_version(alot_root, head, alot_ver)
                for i = 1, #alot_bumped do
                    local rel = alot_bumped[i]
                    if not is_list_member(alot_changes.paths, rel) then
                        alot_changes.paths[#alot_changes.paths + 1] = rel
                    end
                end
                print(string.format("Volume 1: %s -> %s (%s)", head, alot_ver, bump_kind))
            end
        end

        local has_command = #bud.command > 0
        M.step_build_and_test(bud_root, alot_root, has_command, bud)

        print("== 5. Commit ==")
        local bud_sha, alot_sha
        if #bud.paths > 0 then
            dev.step_claim(bud_root, bud.paths, claim_state, false)
            local bud_subject = dev.build_default_subject(summary, bud_corpus_ver, bud_cmd_ver)
            bud_sha = M.commit_repo(bud_root, bud.paths, bud.untracked, bud_subject)
            committed[#committed + 1] = { M.BUD_REPO .. "@" .. bud_sha, bud_subject }
        end
        if alot_root ~= nil and #alot_changes.paths > 0 then
            dev.step_claim(alot_root, alot_changes.paths, claim_state, false)
            local alot_subject = alot_ver and string.format("%s; corpus %s", summary, alot_ver) or summary
            alot_sha = M.commit_repo(alot_root, alot_changes.paths, alot_changes.untracked, alot_subject)
            committed[#committed + 1] = { M.ALOT_REPO .. "@" .. alot_sha, alot_subject }
        end

        dev.step_index_followup(bud_root, bud_sha or alot_sha, claim_state, committed)

        local prefix = M.step_install(bud_root, alot_root, parsed.prefix, has_command, not has_command)

        print("== 7. Push ==")
        local push_states = {}
        if parsed.no_push then
            push_states[#push_states + 1] = "not pushed (--no-push)"
        else
            push_states[#push_states + 1] = M.push_repo(bud_root, M.BUD_REPO)
            local alot_committed = false
            for i = 1, #committed do
                if committed[i][1]:sub(1, #M.ALOT_REPO + 1) == (M.ALOT_REPO .. "@") then
                    alot_committed = true
                    break
                end
            end
            if alot_root ~= nil and alot_committed then
                push_states[#push_states + 1] = M.push_repo(alot_root, M.ALOT_REPO)
            end
        end

        print("== 8. Done ==")
        local c_parts = {}
        for i = 1, #committed do
            c_parts[#c_parts + 1] = string.format("%s (%s)", committed[i][1], committed[i][2])
        end
        print("Commits: " .. table.concat(c_parts, ", "))
        local versions = {}
        if bud_corpus_ver then versions[#versions + 1] = "corpus " .. bud_corpus_ver end
        if bud_cmd_ver then versions[#versions + 1] = "command " .. bud_cmd_ver end
        if alot_ver then versions[#versions + 1] = "volume 1 " .. alot_ver end
        print("Versions: " .. (#versions > 0 and table.concat(versions, ", ") or "unchanged"))
        print("Install prefix: " .. tostring(prefix))
        print("Push state: " .. table.concat(push_states, "; "))
        return 0
    end)

    release_all("make update cleanup")
    if ok then
        return res or 0
    elseif dev.is_dev_error(res) then
        io.stderr:write("Error: " .. res.message .. "\n")
        return 1
    else
        error(res, 0)
    end
end

if debug.getinfo(3) == nil then
    os.exit(M.main(arg))
end

return M
