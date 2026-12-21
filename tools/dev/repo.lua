-- dev/repo.lua: Generated/index paths, repo-map categorization, and working-tree scan.
-- May require: posix, proc, json, dev.util, dev.context, dev.exec.
-- Contract: scan_working_tree returns `changes`:
--   { paths, untracked = { [path] = true }, corpus, command, other,
--     excluded = { { path, claim_row }, ... } }.

local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")

local trim = util.trim
local rstrip_slash = util.rstrip_slash
local split_lines = util.split_lines
local split_nul = util.split_nul
local path_is_under = util.path_is_under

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
    ["knowledge/metrics.json"] = true,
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
    "knowledge/metrics.json",
    "knowledge/component-coverage.json",
}

M.CATEGORIES = {
    "you edit",
    "script edits",
    "generated, never edit",
    "history, read-only",
}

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
        context.dev_error("tam-work status failed: " .. detail)
    end
    local raw_json = (claims_res.stdout and claims_res.stdout ~= "") and claims_res.stdout or "[]"
    local ok, all_claims = pcall(json.decode, raw_json)
    if not ok then
        context.dev_error("invalid JSON from tam-work status: " .. tostring(all_claims))
    end

    local other_claims = {}
    for i = 1, #all_claims do
        local row = all_claims[i]
        if row.status ~= "released" and not (row.owner == owner and row.session == session) then
            other_claims[#other_claims + 1] = row
        end
    end

    local status_res = exec.run_git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all")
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

return M
