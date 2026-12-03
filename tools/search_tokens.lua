-- search_tokens.lua: Shared CLI-aware token rules for corpus search.
-- Mirrors src/index.c; do not change one without the other.

local ffi = require("ffi")
local bit = require("bit")
pcall(ffi.cdef, "int iswalnum(unsigned int wc);")
local C = ffi.C

local M = {}

M.STOP_WORDS = {
    a = true, an = true, the = true, ["and"] = true, ["or"] = true, of = true,
    to = true, ["in"] = true, on = true, ["for"] = true, how = true,
    ["do"] = true, does = true, you = true, what = true, why = true,
    i = true, me = true, my = true, is = true, are = true, it = true,
    its = true, that = true, this = true, with = true, at = true, by = true,
    from = true, be = true, can = true, get = true, run = true,
    using = true, use = true,
}

M.MAX_QUERY_TOKENS = 16
M.KINDS = { word = true, flag = true, version = true, id = true, path = true }

local function utf8_next(s, idx)
    local b = s:byte(idx)
    if b < 0x80 then return b, 1 end
    if b < 0xe0 then
        local cp = bit.bor(bit.lshift(bit.band(b, 0x1f), 6), bit.band(s:byte(idx + 1) or 0, 0x3f))
        return cp, 2
    elseif b < 0xf0 then
        local cp = bit.bor(bit.lshift(bit.band(b, 0x0f), 12),
            bit.lshift(bit.band(s:byte(idx + 1) or 0, 0x3f), 6),
            bit.band(s:byte(idx + 2) or 0, 0x3f))
        return cp, 3
    else
        local cp = bit.bor(bit.lshift(bit.band(b, 0x07), 18),
            bit.lshift(bit.band(s:byte(idx + 1) or 0, 0x3f), 12),
            bit.lshift(bit.band(s:byte(idx + 2) or 0, 0x3f), 6),
            bit.band(s:byte(idx + 3) or 0, 0x3f))
        return cp, 4
    end
end

local function is_alnum_cp(cp)
    if cp < 128 then
        return (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122)
    end
    return C.iswalnum(cp) ~= 0
end

local function is_start_at(s, idx)
    local cp, step = utf8_next(s, idx)
    return is_alnum_cp(cp) or cp == 45 or cp == 95 or cp == 47, step
end

local function is_continue_at(s, idx)
    local cp, step = utf8_next(s, idx)
    return is_alnum_cp(cp) or cp == 45 or cp == 46 or cp == 95 or cp == 47 or cp == 43, step
end

local function is_alnum(b)
    return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
end

local function is_version(raw)
    return raw:match("^%d+%.%d+[%.%d]*$") ~= nil
        or raw:match("^%d+%.%d+[%.%d]*[-+][A-Za-z0-9._-]+$") ~= nil
end

local function token_kind(raw)
    if raw:sub(1, 2) == "--" or (raw:sub(1, 1) == "-" and #raw > 1 and is_alnum(raw:byte(2))) then
        return "flag"
    end
    if is_version(raw) then
        return "version"
    end
    if raw:find("/", 1, true) then
        return "path"
    end
    if raw:find(".", 1, true) or raw:find("_", 1, true) then
        return "id"
    end
    return "word"
end

function M.stem_word(raw, kind)
    local word = raw:lower()
    kind = kind or token_kind(raw)
    if kind ~= "word" then return word end
    local len = #word
    if len > 4 and word:sub(-3) == "ies" then return word:sub(1, -4) end
    if len > 4 and word:sub(-3) == "ing" then return word:sub(1, -4) end
    if len > 3 and word:sub(-2) == "ed" then return word:sub(1, -3) end
    if len > 3 and word:sub(-2) == "es" then return word:sub(1, -3) end
    if len > 3 and word:sub(-1) == "s" then return word:sub(1, -2) end
    return word
end

local function clean(raw)
    local flag_prefix = raw:sub(1, 2) == "--" and #raw > 2 and is_alnum(raw:byte(3))
    while not flag_prefix and #raw > 1 and raw:sub(1, 1) == "-" and not is_alnum(raw:byte(2)) do
        raw = raw:sub(2)
    end
    while #raw > 0 do
        local last = raw:sub(-1)
        if last == "." or last == "-" or last == "/" then
            raw = raw:sub(1, -2)
        else
            break
        end
    end
    if #raw == 0 or raw:match("^[-._/+]+$") then
        return ""
    end
    return raw
end

function M.tokenize(text, max_tokens)
    max_tokens = max_tokens or M.MAX_QUERY_TOKENS
    local tokens = {}
    local seen = {}
    local idx = 1
    local len = #text
    while idx <= len and #tokens < max_tokens do
        while idx <= len do
            local ok, step = is_start_at(text, idx)
            if ok then break end
            idx = idx + step
        end
        local start = idx
        while idx <= len do
            local ok, step = is_continue_at(text, idx)
            if not ok then break end
            idx = idx + step
        end
        if idx > start then
            local raw = clean(text:sub(start, idx - 1))
            if #raw > 0 then
                local lowered = raw:lower()
                if not seen[lowered] then
                    seen[lowered] = true
                    local kind = token_kind(raw)
                    tokens[#tokens + 1] = {
                        raw = raw,
                        stem = M.stem_word(raw, kind),
                        kind = kind,
                    }
                end
            end
        end
    end
    local meaningful = {}
    for i = 1, #tokens do
        if not M.STOP_WORDS[tokens[i].raw:lower()] then
            meaningful[#meaningful + 1] = tokens[i]
        end
    end
    return #meaningful > 0 and meaningful or tokens
end

function M.single_token(value)
    local trimmed = value:match("^%s*(.-)%s*$")
    local tokens = M.tokenize(trimmed, 2)
    if #tokens ~= 1 or tokens[1].raw:lower() ~= trimmed:lower() then
        return nil
    end
    if M.STOP_WORDS[tokens[1].raw:lower()] then
        return nil
    end
    return tokens[1]
end

return M
