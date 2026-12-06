-- dev/util.lua: Pure text, path, and list helpers for tools/dev.lua.
-- May require: posix.
-- No workflow state; all functions are stateless helpers.

local posix = require("posix")

local C = posix.C

local M = {}

function M.trim(s)
    if not s then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.rstrip_slash(s)
    return (s:gsub("/+$", ""))
end

function M.split_lines(s)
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

function M.split_nul(s)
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

function M.expanduser(p)
    if not p then return p end
    local home = os.getenv("HOME") or ""
    if p == "~" then return home ~= "" and home or "~" end
    if p:sub(1, 2) == "~/" then return home .. p:sub(2) end
    return p
end

function M.resolve_path(p)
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

function M.which(name, path_str)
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

function M.is_list_member(list, val)
    for i = 1, #list do
        if list[i] == val then return true end
    end
    return false
end

function M.path_is_under(rel_path, rel_scope)
    local p = posix.normpath(rel_path)
    local s = posix.normpath(rel_scope)
    if s == "." or s == "" then return true end
    return p == s or p:sub(1, #s + 1) == (s .. "/")
end

return M
