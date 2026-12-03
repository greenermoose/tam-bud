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

local ffi = require("ffi")
local bit = require("bit")
local posix = require("posix")
local proc = require("proc")
local re = require("re")
local json = require("json")
local cli = require("cli")

local C = posix.C

local M = {}

M.GENERATED_EXACT = {
    ["knowledge/index.tsv"] = true,
    ["knowledge/index.json"] = true,
    ["knowledge/index.parents.tsv"] = true,
    ["knowledge/index.kinds.tsv"] = true,
    ["knowledge/index.skills.tsv"] = true,
    ["knowledge/index.paths.tsv"] = true,
    ["knowledge/index.search.tsv"] = true,
    ["knowledge/index.anchors.tsv"] = true,
    ["knowledge/coverage.json"] = true,
    ["knowledge/component-coverage.json"] = true,
    ["knowledge/.build_id"] = true,
}

M.INDEX_PATHS = {
    "knowledge/index.tsv",
    "knowledge/index.json",
    "knowledge/index.parents.tsv",
    "knowledge/index.kinds.tsv",
    "knowledge/index.skills.tsv",
    "knowledge/index.paths.tsv",
    "knowledge/index.search.tsv",
    "knowledge/index.anchors.tsv",
    "knowledge/coverage.json",
    "knowledge/component-coverage.json",
}

M.CATEGORIES = {
    "you edit",
    "script edits",
    "generated, never edit",
    "history, read-only",
}

M.WORK_SECONDS = 0.0
M.NETWORK_SECONDS = 0.0
M.PROMPT_SECONDS = 0.0

local DevError_mt = {
    __tostring = function(self)
        return self.message
    end,
}
M.DevError = DevError_mt

function M.dev_error(msg)
    error(setmetatable({ is_dev_error = true, message = tostring(msg) }, DevError_mt), 0)
end

function M.is_dev_error(err)
    return type(err) == "table" and err.is_dev_error == true
end

-- Internal utility helpers --------------------------------------------------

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
    -- Walk up until an existing ancestor is found and resolve symlinks on it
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

local function which(name, path_str)
    if not name or name == "" then return nil end
    if name:find("/", 1, true) then
        if posix.is_file(name) and C.access(name, 1) == 0 then
            return name
        end
        return nil
    end
    path_str = path_str or os.getenv("PATH") or "/usr/bin:/bin"
    for dir in path_str:gmatch("[^:]+") do
        local cand = dir .. "/" .. name
        if posix.is_file(cand) and C.access(cand, 1) == 0 then
            return cand
        end
    end
    return nil
end

local function is_list_member(list, val)
    for i = 1, #list do
        if list[i] == val then return true end
    end
    return false
end

local function make_c_strarray(list)
    local n = #list
    local arr = ffi.new("char*[?]", n + 1)
    local keep = {}
    for i = 1, n do
        local s = tostring(list[i])
        local buf = ffi.new("char[?]", #s + 1)
        ffi.copy(buf, s)
        keep[i] = buf
        arr[i - 1] = buf
    end
    arr[n] = nil
    return arr, keep
end

local function make_envp(env_tbl)
    local list = {}
    for k, v in pairs(env_tbl) do
        if v ~= nil then
            list[#list + 1] = tostring(k) .. "=" .. tostring(v)
        end
    end
    return make_c_strarray(list)
end

local function decode_wait_status(st)
    local sig = bit.band(st, 0x7f)
    if sig == 0 then
        return bit.rshift(bit.band(st, 0xff00), 8)
    end
    return -sig
end

local function run_streaming(argv, env, cwd)
    local p = ffi.new("int[2]")
    assert(C.pipe(p) == 0, "pipe failed")
    local pid = C.fork()
    if pid < 0 then
        C.close(p[0]); C.close(p[1])
        error("fork failed: " .. posix.strerror())
    elseif pid == 0 then
        C.close(p[0])
        C.dup2(p[1], 1)
        C.dup2(p[1], 2)
        C.close(p[1])
        if cwd and C.chdir(cwd) ~= 0 then C._exit(127) end
        local cargv = make_c_strarray(argv)
        if env then
            local cenvp = make_envp(env)
            if argv[1]:find("/", 1, true) then
                C.execve(argv[1], cargv, cenvp)
            else
                local path_str = env.PATH or "/usr/bin:/bin"
                for dir in path_str:gmatch("[^:]+") do
                    C.execve(dir .. "/" .. argv[1], cargv, cenvp)
                end
            end
        else
            if argv[1]:find("/", 1, true) then
                C.execv(argv[1], cargv)
            else
                C.execvp(argv[1], cargv)
            end
        end
        C._exit(127)
    end
    C.close(p[1])
    local chunks = {}
    local buf = ffi.new("char[8192]")
    while true do
        local n = tonumber(C.read(p[0], buf, 8192))
        if n > 0 then
            local s = ffi.string(buf, n)
            io.stdout:write(s)
            io.stdout:flush()
            chunks[#chunks + 1] = s
        elseif n == 0 then
            break
        elseif ffi.errno() ~= posix.EINTR then
            break
        end
    end
    C.close(p[0])
    local st = ffi.new("int[1]")
    while C.waitpid(pid, st, 0) < 0 and ffi.errno() == posix.EINTR do end
    local code = decode_wait_status(st[0])
    return {
        code = code,
        returncode = code,
        stdout = table.concat(chunks),
        stderr = nil,
    }
end

-- Core helpers --------------------------------------------------------------

function M.clean_make_env(extra)
    local env = posix.environ()
    env.MAKEFLAGS = nil
    env.MFLAGS = nil
    env.MAKELEVEL = nil
    env.SKIP_COVERAGE_CHECK = nil
    env.SKIP_UNIT_TESTS = nil
    if extra then
        for k, v in pairs(extra) do
            env[k] = v
        end
    end
    return env
end

function M.read_answer(message)
    local start = posix.monotonic()
    io.stdout:write(message or "")
    io.stdout:flush()
    local line = io.stdin:read("*l")
    M.PROMPT_SECONDS = M.PROMPT_SECONDS + (posix.monotonic() - start)
    if line == nil then
        M.dev_error("unexpected EOF while reading prompt.")
    end
    return line
end

local NETWORK_GIT_CMDS = { push = true, fetch = true, ["ls-remote"] = true }

function M.run_git(root, ...)
    local raw_args = { ... }
    local check = true
    if #raw_args > 0 and type(raw_args[#raw_args]) == "table" then
        local opts = table.remove(raw_args)
        if opts.check ~= nil then check = opts.check end
    end
    local argv = { "git", "-C", tostring(root) }
    for i = 1, #raw_args do argv[#argv + 1] = tostring(raw_args[i]) end
    local start = posix.monotonic()
    local res = proc.run(argv, { capture = true })
    local seconds = posix.monotonic() - start
    if NETWORK_GIT_CMDS[raw_args[1]] then
        M.NETWORK_SECONDS = M.NETWORK_SECONDS + seconds
    else
        M.WORK_SECONDS = M.WORK_SECONDS + seconds
    end
    res.returncode = res.code
    if check and res.code ~= 0 then
        local detail = trim((res.stderr ~= "" and res.stderr) or res.stdout)
        M.dev_error("git " .. table.concat(raw_args, " ") .. " failed: " .. detail)
    end
    return res
end

function M.run_make(root, ...)
    local raw_args = { ... }
    local stream = false
    if #raw_args > 0 and type(raw_args[#raw_args]) == "table" then
        local opts = table.remove(raw_args)
        if opts.stream ~= nil then stream = opts.stream end
    end
    local cmd = { "make", "-C", tostring(root), "--no-print-directory" }
    for i = 1, #raw_args do cmd[#cmd + 1] = tostring(raw_args[i]) end
    local env = M.clean_make_env()
    local start = posix.monotonic()
    local res
    if not stream then
        res = proc.run(cmd, { capture = true, merge_stderr = true, env = env })
        res.returncode = res.code
    else
        res = run_streaming(cmd, env)
    end
    M.WORK_SECONDS = M.WORK_SECONDS + (posix.monotonic() - start)
    return res
end

function M.is_generated_path(rel_path)
    if M.GENERATED_EXACT[rel_path] then
        return true
    end
    if rel_path == "build" or rel_path:sub(1, 6) == "build/" then
        return true
    end
    for seg in rel_path:gmatch("[^/]+") do
        if seg == "__pycache__" then return true end
    end
    return false
end

local function path_is_under(rel_path, rel_scope)
    local p = posix.normpath(rel_path)
    local s = posix.normpath(rel_scope)
    if s == "." or s == "" then return true end
    return p == s or p:sub(1, #s + 1) == (s .. "/")
end

function M.scope_covers_path(repo_scope, rel_path)
    if repo_scope == "tam-bud" then
        return true
    end
    local rel_scope
    if repo_scope:sub(1, 8) == "tam-bud/" then
        rel_scope = rstrip_slash(repo_scope:sub(9))
    else
        rel_scope = rstrip_slash(repo_scope)
    end
    if rel_scope == "" then
        return true
    end
    return path_is_under(rel_path, rel_scope)
end

function M.load_repo_map(root)
    local map_file = posix.join(tostring(root), "docs", "repo-map.md")
    if not posix.is_file(map_file) then
        return {}
    end
    local mapping = {}
    local text = posix.read_file(map_file) or ""
    for _, line in ipairs(split_lines(text)) do
        local first_code = line:match("`([^`]+)`")
        if first_code then
            local lower = line:lower()
            local found_cat = nil
            for i = 1, #M.CATEGORIES do
                if lower:find(M.CATEGORIES[i], 1, true) then
                    found_cat = M.CATEGORIES[i]
                    break
                end
            end
            if found_cat then
                mapping[trim(first_code)] = found_cat
            end
        end
    end
    return mapping
end

function M.categorize_path(rel_path, repo_map)
    if not repo_map or next(repo_map) == nil then
        return nil
    end
    local best_match = nil
    local best_len = -1
    for entry, cat in pairs(repo_map) do
        local clean = rstrip_slash(entry)
        if path_is_under(rel_path, clean) then
            if #clean > best_len then
                best_len = #clean
                best_match = cat
            end
        end
    end
    return best_match
end

function M.scan_working_tree(root, owner, session)
    local claims_res = proc.run(
        { "tam-work", "status", "--json", "--repo", "tam-bud" },
        { cwd = tostring(root), capture = true }
    )
    if claims_res.code ~= 0 then
        local detail = trim((claims_res.stderr ~= "" and claims_res.stderr) or claims_res.stdout)
        M.dev_error("tam-work status failed: " .. detail)
    end
    local raw_json = (claims_res.stdout and claims_res.stdout ~= "") and claims_res.stdout or "[]"
    local ok, all_claims = pcall(json.decode, raw_json)
    if not ok then
        M.dev_error("invalid JSON from tam-work status: " .. tostring(all_claims))
    end

    local other_claims = {}
    for i = 1, #all_claims do
        local row = all_claims[i]
        if row.status ~= "released" and not (row.owner == owner and row.session == session) then
            other_claims[#other_claims + 1] = row
        end
    end

    local status_res = M.run_git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all")
    local tokens = split_nul(status_res.stdout)
    local raw_entries = {}
    local idx = 1
    while idx <= #tokens do
        local entry = tokens[idx]
        idx = idx + 1
        if #entry >= 4 then
            local xy = entry:sub(1, 2)
            local path = rstrip_slash(entry:sub(4))
            local orig_path = nil
            local x = xy:sub(1, 1)
            if (x == "R" or x == "C") and idx <= #tokens then
                orig_path = rstrip_slash(tokens[idx])
                idx = idx + 1
            end
            raw_entries[#raw_entries + 1] = { xy, path, orig_path }
        end
    end

    local paths = {}
    local untracked = {}
    local excluded = {}
    local seen = {}

    local function find_claim(p)
        for i = 1, #other_claims do
            local row = other_claims[i]
            local scopes = row.scopes or {}
            for j = 1, #scopes do
                if M.scope_covers_path(scopes[j], p) then
                    return row
                end
            end
        end
        return nil
    end

    for i = 1, #raw_entries do
        local xy, path, orig_path = raw_entries[i][1], raw_entries[i][2], raw_entries[i][3]
        if not M.is_generated_path(path) then
            local matching_claim = find_claim(path)
            if matching_claim ~= nil then
                excluded[#excluded + 1] = { path, matching_claim }
            else
                if not seen[path] then
                    seen[path] = true
                    paths[#paths + 1] = path
                end
                if xy == "??" then
                    untracked[path] = true
                end
                if orig_path and not M.is_generated_path(orig_path) and not seen[orig_path] then
                    if find_claim(orig_path) == nil then
                        seen[orig_path] = true
                        paths[#paths + 1] = orig_path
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

function M.staged_text(texts, path)
    local key = tostring(path)
    if texts[key] == nil then
        local content, err = posix.read_file(key)
        if not content then
            M.dev_error(string.format("%s: cannot read file: %s", posix.basename(key), tostring(err)))
        end
        texts[key] = content
    end
    return texts[key]
end

local function expand_py_replacement(tmpl, m)
    -- Supports Python re.sub backreferences: \g<1>, \1..\9, \\, \n, \r, \t
    local out = {}
    local i = 1
    local len = #tmpl
    while i <= len do
        local b = tmpl:sub(i, i)
        if b == "\\" and i < len then
            local nxt = tmpl:sub(i + 1, i + 1)
            if nxt == "\\" then
                out[#out + 1] = "\\"
                i = i + 2
            elseif nxt == "n" then
                out[#out + 1] = "\n"
                i = i + 2
            elseif nxt == "r" then
                out[#out + 1] = "\r"
                i = i + 2
            elseif nxt == "t" then
                out[#out + 1] = "\t"
                i = i + 2
            elseif nxt == "g" and tmpl:sub(i + 2, i + 2) == "<" then
                local close = tmpl:find(">", i + 3, true)
                if close then
                    local gnum = tonumber(tmpl:sub(i + 3, close - 1))
                    out[#out + 1] = (gnum and m:group(gnum)) or ""
                    i = close + 1
                else
                    out[#out + 1] = b
                    i = i + 1
                end
            elseif nxt >= "0" and nxt <= "9" then
                out[#out + 1] = m:group(tonumber(nxt)) or ""
                i = i + 2
            else
                out[#out + 1] = "\\" .. nxt
                i = i + 2
            end
        else
            out[#out + 1] = b
            i = i + 1
        end
    end
    return table.concat(out)
end

function M.replace_once(texts, path, pattern, replacement, regex)
    local key = tostring(path)
    local text = M.staged_text(texts, key)
    local new_text
    if regex then
        local rx = re.compile(pattern, re.M)
        local count = 0
        for _ in rx:finditer(text) do
            count = count + 1
        end
        if count ~= 1 then
            M.dev_error(string.format(
                "%s: expected pattern %q exactly once, found %d; no version file was changed (run make check-repo)",
                posix.basename(key), pattern, count
            ))
        end
        if type(replacement) == "function" then
            new_text = rx:sub(replacement, text, 1)
        else
            new_text = rx:sub(function(m) return expand_py_replacement(replacement, m) end, text, 1)
        end
    else
        local count = 0
        local first_s, first_e
        local pos = 1
        while true do
            local s, e = text:find(pattern, pos, true)
            if not s then break end
            count = count + 1
            if count == 1 then first_s, first_e = s, e end
            pos = e + 1
        end
        if count ~= 1 then
            M.dev_error(string.format(
                "%s: expected %q exactly once, found %d; no version file was changed (run make check-repo)",
                posix.basename(key), pattern, count
            ))
        end
        new_text = text:sub(1, first_s - 1) .. replacement .. text:sub(first_e + 1)
    end
    texts[key] = new_text
end

function M.write_staged(texts)
    for path, text in pairs(texts) do
        local current = posix.read_file(path)
        if current ~= text then
            local ok, err = posix.write_file(path, text)
            if not ok then
                M.dev_error(string.format("%s: cannot write file: %s", posix.basename(path), tostring(err)))
            end
        end
    end
end

M.HISTORY_HEADING_RE = re.compile("^## (?:[0-9]+\\. Delivered history|Phases and milestones)$", re.M)
M.VERSION_ROW_RE = re.compile("^\\|\\s*\\*\\*\\d+\\.\\d+\\.\\d+[^\\n]*\\|[ \\t]*$", re.M)
local NEXT_HEADING_RE = re.compile("^## ", re.M)
local ANY_TABLE_ROW_RE = re.compile("^\\|[^\\n]*\\|[ \\t]*$", re.M)

function M.history_row_present(text, ver_str, kind)
    local pattern = "^\\|\\s*\\*\\*" .. re.escape(ver_str) .. "\\s+" .. re.escape(kind) .. "\\*\\*\\s*\\|"
    return re.search(pattern, text, re.M) ~= nil
end

function M.insert_history_row(texts, roadmap, ver_str, kind, summary, today)
    local key = tostring(roadmap)
    local text = M.staged_text(texts, key)
    if M.history_row_present(text, ver_str, kind) then
        return false
    end
    local heading = M.HISTORY_HEADING_RE:search(text)
    if not heading then
        M.dev_error(string.format(
            "%s: no Delivered history section ('## Phases and milestones' or '## N. Delivered history') for the %s %s row; no version file was changed (run make check-repo)",
            posix.basename(key), ver_str, kind
        ))
    end
    local section_start = heading:finish() + 1
    local next_heading = NEXT_HEADING_RE:search(text, section_start)
    local section_end = next_heading and (next_heading:start() - 1) or #text
    local section = text:sub(section_start, section_end)

    local last_row = nil
    for m in M.VERSION_ROW_RE:finditer(section) do
        last_row = m
    end
    if not last_row then
        for m in ANY_TABLE_ROW_RE:finditer(section) do
            last_row = m
        end
    end
    if not last_row then
        M.dev_error(string.format(
            "%s: the Delivered history section has no table for the %s %s row; no version file was changed (run make check-repo)",
            posix.basename(key), ver_str, kind
        ))
    end
    local at = (section_start - 1) + last_row:finish()
    local row = string.format("| **%s %s** | %s | Done (%s) | %s |", ver_str, kind, summary, today, summary)
    texts[key] = text:sub(1, at) .. "\n" .. row .. text:sub(at + 1)
    return true
end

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

function M.step_claim(root, paths, claim_state, print_heading)
    if print_heading == nil then print_heading = true end
    if print_heading then
        print("== 2. Claim ==")
    end
    C.setenv("TAM_WORK_OWNER", claim_state.owner, 1)
    C.setenv("TAM_WORK_SESSION", claim_state.session, 1)
    if not paths or #paths == 0 then
        return
    end
    local argv = { "tam-work", "begin", "--allow-dirty" }
    for i = 1, #paths do
        argv[#argv + 1] = "--scope"
        argv[#argv + 1] = paths[i]
    end
    argv[#argv + 1] = "--note"
    argv[#argv + 1] = "make dev"
    local res = proc.run(argv, { cwd = tostring(root), capture = true })
    if res.code ~= 0 then
        local detail = trim((res.stderr ~= "" and res.stderr) or res.stdout)
        M.dev_error("tam-work begin failed: " .. detail)
    end
    claim_state.active = true
    if print_heading then
        local trimmed = trim(res.stdout)
        local lines = split_lines(trimmed)
        print(lines[1] or "Claim active.")
    end
end

function M.release_claim(root, claim_state, note)
    note = note or "make dev finished"
    if not claim_state.active then
        return
    end
    claim_state.active = false
    C.setenv("TAM_WORK_OWNER", claim_state.owner, 1)
    C.setenv("TAM_WORK_SESSION", claim_state.session, 1)
    proc.run({ "tam-work", "finish", "--note", note }, { cwd = tostring(root), capture = true })
end

-- ---------------------------------------------------------------------------
-- 3. Collect changes
-- ---------------------------------------------------------------------------

function M.step_collect_changes(root, claim_state, dry_run, changes)
    print("== 3. Collect changes ==")
    if not changes then
        changes = M.scan_working_tree(root, claim_state.owner, claim_state.session)
    end

    local repo_map = M.load_repo_map(root)
    local warnings = {}

    local function format_entry(p)
        local cat = M.categorize_path(p, repo_map)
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
        local stat_res = M.run_git(root, unpack(args))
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
        local ans = trim(M.read_answer("[c]ontinue, [d]iff, [q]uit [c]: ")):lower()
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
                local d_res = M.run_git(root, unpack(args))
                if d_res.stdout and d_res.stdout ~= "" then
                    diff_chunks[#diff_chunks + 1] = d_res.stdout
                end
            end
            for i = 1, #untracked_sorted do
                local u_res = M.run_git(root, "diff", "--no-index", "--", "/dev/null", untracked_sorted[i], { check = false })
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

-- ---------------------------------------------------------------------------
-- 4. Versions
-- ---------------------------------------------------------------------------

function M.parse_semver(ver_str, label)
    local a, b, c = trim(ver_str):match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then
        M.dev_error(string.format("invalid %s version %q (expected X.Y.Z)", label, tostring(ver_str)))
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
        M.dev_error(source_label .. ": missing TAM_COMMAND_VERSION definition")
    end
    return trim(m:group(1))
end

function M.read_corpus_version(root, from_head)
    if from_head then
        local res = M.run_git(root, "show", "HEAD:knowledge/version")
        return trim(res.stdout)
    end
    local path = posix.join(tostring(root), "knowledge", "version")
    if not posix.is_file(path) then
        M.dev_error("knowledge/version not found")
    end
    return trim(posix.read_file(path))
end

function M.read_command_version(root, from_head)
    if from_head then
        local res = M.run_git(root, "show", "HEAD:src/version.h")
        return M.read_command_version_from_text(res.stdout, "HEAD:src/version.h")
    end
    local path = posix.join(tostring(root), "src", "version.h")
    if not posix.is_file(path) then
        M.dev_error("src/version.h not found")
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
        local ans = trim(M.read_answer(prompt)):lower()
        if ans == "" or ans == "p" or ans == "patch" then
            return "patch", patch_ver
        end
        if ans == "m" or ans == "minor" then
            return "minor", minor_ver
        end
        print("Please answer 'p' (patch) or 'm' (minor).")
    end
end

function M.prompt_coverage_gap_check()
    while true do
        local ans = trim(M.read_answer("Run the component coverage gap check? [y/N]: ")):lower()
        if ans == "" or ans == "n" or ans == "no" then
            return false
        end
        if ans == "y" or ans == "yes" then
            return true
        end
        print("Please answer 'y' (yes) or 'n' (no).")
    end
end

function M.prompt_unit_tests()
    while true do
        local ans = trim(M.read_answer("Run tooling unit tests (test_build_index, etc.)? [y/N]: ")):lower()
        if ans == "" or ans == "n" or ans == "no" then
            return false
        end
        if ans == "y" or ans == "yes" then
            return true
        end
        print("Please answer 'y' (yes) or 'n' (no).")
    end
end

function M.apply_corpus_version_edits(root, old_ver, new_ver, summary, today, texts)
    local owned = texts == nil
    texts = owned and {} or texts
    local cmd_ver = M.read_command_version(root, false)
    local version_file = posix.join(tostring(root), "knowledge", "version")
    M.replace_once(texts, version_file, old_ver, new_ver)

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    M.replace_once(
        texts,
        roadmap,
        string.format("**Current Corpus Version:** `%s`.", old_ver),
        string.format("**Current Corpus Version:** `%s`.", new_ver)
    )
    M.replace_once(
        texts,
        roadmap,
        string.format("| `dev` | %s / %s |", cmd_ver, old_ver),
        string.format("| `dev` | %s / %s |", cmd_ver, new_ver)
    )
    M.insert_history_row(texts, roadmap, new_ver, "corpus", summary, today)
    if owned then
        M.write_staged(texts)
    end
    return { "knowledge/version", "ROADMAP.md" }
end

function M.apply_command_version_edits(root, old_ver, new_ver, bump_kind, summary, today, texts)
    local owned = texts == nil
    texts = owned and {} or texts
    local corpus_ver = trim(M.staged_text(texts, posix.join(tostring(root), "knowledge", "version")))
    local version_h = posix.join(tostring(root), "src", "version.h")
    M.replace_once(
        texts,
        version_h,
        '^(#define\\s+TAM_COMMAND_VERSION\\s+")' .. re.escape(old_ver) .. '(")$',
        "\\g<1>" .. new_ver .. "\\g<2>",
        true
    )

    local run_sh = posix.join(tostring(root), "tests", "run.sh")
    M.replace_once(
        texts,
        run_sh,
        "^tam command " .. old_ver,
        "^tam command " .. new_ver
    )

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    M.replace_once(
        texts,
        roadmap,
        string.format("**Current Command Version:** `%s`.", old_ver),
        string.format("**Current Command Version:** `%s`.", new_ver)
    )
    M.replace_once(
        texts,
        roadmap,
        string.format("| `dev` | %s / %s |", old_ver, corpus_ver),
        string.format("| `dev` | %s / %s |", new_ver, corpus_ver)
    )
    M.insert_history_row(texts, roadmap, new_ver, "command", summary, today)

    local dev_md = posix.join(tostring(root), "docs", "plans", "development.md")
    local entry = string.format("- **%s:** Command %s (%s): %s\n", today, new_ver, bump_kind, summary)
    M.replace_once(
        texts,
        dev_md,
        "(^## Decision record\\n+(?:[^-\\n][^\\n]*\\n+)*)(- \\*\\*)",
        function(m)
            return (m:group(1) or "") .. entry .. (m:group(2) or "")
        end,
        true
    )
    if owned then
        M.write_staged(texts)
    end
    return { "src/version.h", "tests/run.sh", "ROADMAP.md", "docs/plans/development.md" }
end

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
                result.summary = trim(M.read_answer("One-line summary: "))
            end
        end
        return result
    end

    local already_bumped = {}
    local need_corpus_bump = false
    local corpus_old, corpus_patch, corpus_minor
    if has_corpus then
        local wt_corpus = M.read_corpus_version(root, false)
        local head_corpus = M.read_corpus_version(root, true)
        if wt_corpus ~= head_corpus then
            print("Corpus: already bumped to " .. wt_corpus)
            already_bumped[#already_bumped + 1] = { wt_corpus, "corpus" }
            result.corpus_version = wt_corpus
            result.summary = M.recover_existing_summary(root, wt_corpus, "corpus")
        else
            need_corpus_bump = true
            corpus_old = head_corpus
            corpus_patch, corpus_minor = M.next_versions(head_corpus, "corpus")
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
        local wt_cmd = M.read_command_version(root, false)
        local head_cmd = M.read_command_version(root, true)
        if wt_cmd ~= head_cmd then
            print("Command: already bumped to " .. wt_cmd)
            already_bumped[#already_bumped + 1] = { wt_cmd, "command" }
            result.command_version = wt_cmd
            if not result.summary then
                result.summary = M.recover_existing_summary(root, wt_cmd, "command")
            end
        else
            need_cmd_bump = true
            cmd_old = head_cmd
            cmd_patch, cmd_minor = M.next_versions(head_cmd, "command")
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
        corpus_choice_kind, corpus_choice_ver = M.prompt_bump_choice("Corpus", corpus_old, corpus_patch, corpus_minor)
        result.corpus_version = corpus_choice_ver
    end

    local cmd_choice_kind, cmd_choice_ver
    if need_cmd_bump then
        cmd_choice_kind, cmd_choice_ver = M.prompt_bump_choice("Command", cmd_old, cmd_patch, cmd_minor)
        result.command_version = cmd_choice_ver
    end

    if need_corpus_bump or need_cmd_bump or not result.summary then
        while not result.summary or result.summary == "" do
            result.summary = trim(M.read_answer("One-line summary: "))
        end
    end

    local edited_files = {}
    local texts = {}
    if need_corpus_bump then
        local targets = { "knowledge/version", "ROADMAP.md" }
        M.step_claim(root, targets, claim_state, false)
        local touched = M.apply_corpus_version_edits(root, corpus_old, corpus_choice_ver, result.summary, today, texts)
        for i = 1, #touched do edited_files[#edited_files + 1] = touched[i] end
    end

    if need_cmd_bump then
        local targets = { "src/version.h", "tests/run.sh", "ROADMAP.md", "docs/plans/development.md" }
        M.step_claim(root, targets, claim_state, false)
        local touched = M.apply_command_version_edits(root, cmd_old, cmd_choice_ver, cmd_choice_kind, result.summary, today, texts)
        for i = 1, #touched do edited_files[#edited_files + 1] = touched[i] end
    end

    local roadmap = posix.join(tostring(root), "ROADMAP.md")
    local missing = {}
    for i = 1, #already_bumped do
        local ver, kind = already_bumped[i][1], already_bumped[i][2]
        if not M.history_row_present(M.staged_text(texts, roadmap), ver, kind) then
            missing[#missing + 1] = { ver, kind }
        end
    end
    if #missing > 0 then
        M.step_claim(root, { "ROADMAP.md" }, claim_state, false)
        for i = 1, #missing do
            local ver, kind = missing[i][1], missing[i][2]
            M.insert_history_row(texts, roadmap, ver, kind, result.summary, today)
            print(string.format("Added the missing ROADMAP history row for %s %s.", kind, ver))
        end
        edited_files[#edited_files + 1] = "ROADMAP.md"
    end
    M.write_staged(texts)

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

-- ---------------------------------------------------------------------------
-- 5. Build and test first
-- ---------------------------------------------------------------------------

M.PAGE_CHECKS = {
    "tools/corpus_pipeline.lua check",
    "tools/corpus_pipeline.py check",
    "tools/build-index.lua",
    "tools/build-index.py",
    "tools/lint-corpus.lua",
    "tools/lint-corpus.py",
    "tests/test_lint_corpus.lua",
    "tests/test_lint_corpus.py",
    "tests/test_build_index.lua",
    "tests/test_build_index.py",
    "tests/guide.sh",
}
M.RECIPE_RE = re.compile("^(tests/\\S+|luajit |python3 |TAM_TEST_SKIP_OLLAMA=)")
M.TIMED_RECIPE_RE = re.compile("^==> \\[start\\] [^:]+: (.+)$")
M.PAGE_ONLY_OTHER = { ["ROADMAP.md"] = true }

function M.failing_check(output)
    local last = nil
    for _, line in ipairs(split_lines(output)) do
        local timed_recipe = M.TIMED_RECIPE_RE:match(line)
        if timed_recipe then
            line = timed_recipe:group(1)
        end
        if M.RECIPE_RE:match(line) then
            last = trim(line)
        end
    end
    return last
end

function M.is_corpus_only_change(changes)
    if #changes.corpus == 0 or #changes.command > 0 then
        return false
    end
    for i = 1, #changes.other do
        if not M.PAGE_ONLY_OTHER[changes.other[i]] then
            return false
        end
    end
    return true
end

function M.explain_test_failure(output, changes)
    local lines = {}
    for _, line in ipairs(split_lines(output)) do
        if line:sub(1, 4) == "FAIL" then
            lines[#lines + 1] = line
        end
    end
    local check = M.failing_check(output)
    local page_check = false
    if check then
        for i = 1, #M.PAGE_CHECKS do
            if check:find(M.PAGE_CHECKS[i], 1, true) then
                page_check = true
                break
            end
        end
    end
    local page_only = M.is_corpus_only_change(changes)
    if check == nil then
        lines[#lines + 1] = "The build failed before the tests ran."
    else
        lines[#lines + 1] = "Failing check: " .. check
    end
    if page_only and not page_check then
        lines[#lines + 1] = "You changed only pages, and this is not a page check: it is a build, " ..
            "command or repository test. Your pages are probably fine. Ask an agent " ..
            "to fix the named test, then run make dev again; it keeps your version bump."
    elseif page_check then
        lines[#lines + 1] = "This check reads the pages. Fix the page it names, then run make dev again."
    end
    return lines
end

function M.step_build_and_test(root, changes)
    print("== 5. Build and test ==")
    local is_corpus_only = M.is_corpus_only_change(changes)
    local target = is_corpus_only and "corpus-check" or "test"

    local extra_args = {}
    if not M.prompt_coverage_gap_check() then
        print("Skipping the component coverage gap check for this run.")
        extra_args[#extra_args + 1] = "SKIP_COVERAGE_CHECK=1"
    end

    local run_tool_tests = false
    if is_corpus_only then
        if M.prompt_unit_tests() then
            run_tool_tests = true
        else
            print("Skipping tooling unit tests for this corpus-only run.")
            extra_args[#extra_args + 1] = "SKIP_UNIT_TESTS=1"
        end
    end

    local make_args = { target }
    for i = 1, #extra_args do make_args[#make_args + 1] = extra_args[i] end
    make_args[#make_args + 1] = { stream = true }
    local res = M.run_make(root, unpack(make_args))
    if res.code ~= 0 then
        print()
        print(table.concat(M.explain_test_failure(res.stdout, changes), "\n"))
        M.dev_error(string.format("make %s failed; version edits remain in the working tree.", target))
    end
    if is_corpus_only then
        if run_tool_tests then
            local tools_res = M.run_make(root, "corpus-tool-tests", { stream = true })
            if tools_res.code ~= 0 then
                M.dev_error("corpus tooling tests failed")
            end
        end
        local repo_res = M.run_make(root, "check-repo", { stream = true })
        if repo_res.code ~= 0 then
            M.dev_error("repository consistency check failed")
        end
    end
    print(string.format("make %s passed.", target))
end

-- ---------------------------------------------------------------------------
-- 6. Commit
-- ---------------------------------------------------------------------------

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
        local ans = trim(M.read_answer(string.format("Commit subject [%s]: ", default_subject)))
        subject = ans ~= "" and ans or default_subject
    else
        subject = ""
        while subject == "" do
            subject = trim(M.read_answer("Commit subject: "))
        end
    end

    local body = trim(M.read_answer("Commit body (optional): "))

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
        M.run_git(root, unpack(add_args))
    end

    local commit_cmd = { "commit", "-m", subject }
    if body ~= "" then
        commit_cmd[#commit_cmd + 1] = "-m"
        commit_cmd[#commit_cmd + 1] = body
    end
    commit_cmd[#commit_cmd + 1] = "--"
    for i = 1, #changes.paths do commit_cmd[#commit_cmd + 1] = changes.paths[i] end
    M.run_git(root, unpack(commit_cmd))

    local sha = trim(M.run_git(root, "rev-parse", "--short", "HEAD").stdout)
    committed[#committed + 1] = { sha, subject }
    print(string.format("Committed %s: %s", sha, subject))
    return sha
end

-- ---------------------------------------------------------------------------
-- 7. Index follow-up
-- ---------------------------------------------------------------------------

function M.step_index_followup(root, main_sha, claim_state, committed)
    print("== 7. Index follow-up ==")
    local res = M.run_make(root, "corpus")
    if res.code ~= 0 then
        M.dev_error("make corpus failed:\n" .. trim(res.stdout))
    end

    local st_args = { "status", "--porcelain=v1", "-z", "--" }
    for i = 1, #M.INDEX_PATHS do st_args[#st_args + 1] = M.INDEX_PATHS[i] end
    local st = M.run_git(root, unpack(st_args))
    local tokens = split_nul(st.stdout)
    local changed_indexes = {}
    local untracked_indexes = {}
    for i = 1, #tokens do
        local entry = tokens[i]
        if #entry >= 4 then
            local xy = entry:sub(1, 2)
            local path = rstrip_slash(entry:sub(4))
            if is_list_member(M.INDEX_PATHS, path) and not is_list_member(changed_indexes, path) then
                changed_indexes[#changed_indexes + 1] = path
                if xy == "??" then
                    untracked_indexes[#untracked_indexes + 1] = path
                end
            end
        end
    end

    if #changed_indexes > 0 then
        M.step_claim(root, changed_indexes, claim_state, false)
        if #untracked_indexes > 0 then
            local add_args = { "add", "--" }
            for i = 1, #untracked_indexes do add_args[#add_args + 1] = untracked_indexes[i] end
            M.run_git(root, unpack(add_args))
        end
        local idx_subject = "Refresh corpus index revisions after " .. tostring(main_sha)
        local c_args = { "commit", "-m", idx_subject, "--" }
        for i = 1, #changed_indexes do c_args[#c_args + 1] = changed_indexes[i] end
        M.run_git(root, unpack(c_args))
        local idx_sha = trim(M.run_git(root, "rev-parse", "--short", "HEAD").stdout)
        committed[#committed + 1] = { idx_sha, idx_subject }
        print(string.format("Committed %s: %s", idx_sha, idx_subject))
    end

    local res2 = M.run_make(root, "corpus-identity")
    if res2.code ~= 0 then
        M.dev_error("second make corpus failed:\n" .. trim(res2.stdout))
    end
end

-- ---------------------------------------------------------------------------
-- 8. Install
-- ---------------------------------------------------------------------------

function M.step_install(root, changes)
    print("== 8. Install ==")
    local is_corpus_only = changes ~= nil and M.is_corpus_only_change(changes)
    if not is_corpus_only then
        local cmd_res = M.run_make(root, "command", { stream = true })
        if cmd_res.code ~= 0 then
            M.dev_error("make command failed:\n" .. trim(cmd_res.stdout))
        end
    end

    local default_raw = "~/.local"
    local default_expanded = expanduser(default_raw)
    local ans = trim(M.read_answer(string.format("Install prefix [%s]: ", default_raw)))
    local raw_prefix = ans ~= "" and ans or default_raw
    local expanded_prefix = expanduser(raw_prefix)
    local resolved_prefix = resolve_path(expanded_prefix)

    if resolved_prefix == resolve_path("/usr/local") then
        M.dev_error("refusing to install to /usr/local.")
    end

    if resolved_prefix ~= resolve_path(default_expanded) then
        local confirm = trim(M.read_answer(string.format(
            "Install to non-default prefix '%s'? Type 'yes' to confirm: ", expanded_prefix
        )))
        if confirm ~= "yes" then
            M.dev_error("non-default install prefix was not confirmed with 'yes'.")
        end
    end

    if is_corpus_only and not posix.is_file(posix.join(expanded_prefix, "bin", "tam")) then
        M.dev_error("corpus-only install needs an existing command at the selected prefix; build/install the command separately")
    end
    local target = is_corpus_only and "install-corpus" or "install-full"
    local alot_src = posix.join(posix.dirname(tostring(root)), "tam-alot")
    local inst_res = M.run_make(root, target, "PREFIX=" .. expanded_prefix, "TAM_ALOT_SRC=" .. alot_src)
    if inst_res.code ~= 0 then
        M.dev_error(string.format("make %s PREFIX=%s failed:\n%s", target, expanded_prefix, trim(inst_res.stdout)))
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
        M.dev_error(string.format(
            "expected first entry of 'type -a tam' to be %s, got %s",
            expected_bin, first_line ~= "" and first_line or "(none)"
        ))
    end

    local ver_res = proc.run({ expected_bin, "--version" }, { capture = true })
    if ver_res.code ~= 0 then
        M.dev_error(string.format("%s --version failed:\n%s", expected_bin, trim(ver_res.stderr)))
    end
    print((ver_res.stdout:gsub("%s+$", "")))
    print("Reminder: run 'hash -r' in your interactive shell to refresh command lookup.")

    return raw_prefix
end

-- ---------------------------------------------------------------------------
-- 9. Push
-- ---------------------------------------------------------------------------

function M.step_push(root)
    print("== 9. Push ==")
    M.run_git(root, "fetch")
    local ahead_res = M.run_git(root, "log", "--oneline", "HEAD..@{u}")
    local upstream_commits = trim(ahead_res.stdout)
    if upstream_commits ~= "" then
        print("Upstream has commits not in HEAD; not pushing:")
        print(upstream_commits)
        return "not pushed (upstream has new commits)"
    end

    local ans = trim(M.read_answer("Push dev? [y/N]: ")):lower()
    if ans == "y" or ans == "yes" then
        M.run_git(root, "push", "origin", "dev")
        print("Pushed dev to origin.")
        return "pushed origin/dev"
    end
    print("Skipped push.")
    return "not pushed"
end

-- ---------------------------------------------------------------------------
-- 10. Finish
-- ---------------------------------------------------------------------------

function M.step_finish(root, claim_state, committed, version_info, prefix, push_state)
    print("== 10. Finish ==")
    M.release_claim(root, claim_state, "make dev complete")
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
            M.step_claim(root, changes.paths, claim_state)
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
