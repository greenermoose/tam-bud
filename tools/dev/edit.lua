-- dev/edit.lua: Staged text edits and ROADMAP history-row insertion for tools/dev.lua.
-- May require: posix, re, dev.context.
-- Contract: `texts` maps absolute file paths to pending content; nothing reaches
-- disk until write_staged(texts) is called.

local posix = require("tam.posix")
local re = require("tam.re")
local context = require("dev.context")

local M = {}

function M.staged_text(texts, path)
    local key = tostring(path)
    if texts[key] == nil then
        local content, err = posix.read_file(key)
        if not content then
            context.dev_error(string.format("%s: cannot read file: %s", posix.basename(key), tostring(err)))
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
            context.dev_error(string.format(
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
            context.dev_error(string.format(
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
                context.dev_error(string.format("%s: cannot write file: %s", posix.basename(path), tostring(err)))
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
        context.dev_error(string.format(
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
        context.dev_error(string.format(
            "%s: the Delivered history section has no table for the %s %s row; no version file was changed (run make check-repo)",
            posix.basename(key), ver_str, kind
        ))
    end
    local at = (section_start - 1) + last_row:finish()
    local row = string.format("| **%s %s** | %s | Done (%s) | %s |", ver_str, kind, summary, today, summary)
    texts[key] = text:sub(1, at) .. "\n" .. row .. text:sub(at + 1)
    return true
end

return M
