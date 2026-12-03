-- html.lua: Pure LuaJIT streaming HTML parser (matching Python html.parser.HTMLParser),
-- HTML5 entity escape/unescape, and URL percent-unquote.

local bit = require("bit")
local M = {}

local function utf8_from_cp(cp)
    if cp < 0 or cp > 0x10ffff then return "\xef\xbf\xbd" end
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xc0 + bit.rshift(cp, 6), 0x80 + bit.band(cp, 0x3f))
    end
    if cp < 0x10000 then
        return string.char(
            0xe0 + bit.rshift(cp, 12),
            0x80 + bit.band(bit.rshift(cp, 6), 0x3f),
            0x80 + bit.band(cp, 0x3f))
    end
    return string.char(
        0xf0 + bit.rshift(cp, 18),
        0x80 + bit.band(bit.rshift(cp, 12), 0x3f),
        0x80 + bit.band(bit.rshift(cp, 6), 0x3f),
        0x80 + bit.band(cp, 0x3f))
end

-- Common HTML5 named character references used across Tamlinux docs & ArchWiki
local ENTITIES = {
    amp = "&", lt = "<", gt = ">", quot = '"', apos = "'",
    nbsp = "\xc2\xa0", shy = "\xc2\xad", copy = "\xc2\xa9", reg = "\xc2\xae",
    deg = "\xc2\xb0", plusmn = "\xc2\xb1", sup2 = "\xc2\xb2", sup3 = "\xc2\xb3",
    middot = "\xc2\xb7", laquo = "\xc2\xab", raquo = "\xc2\xbb",
    times = "\xc3\x97", divide = "\xc3\xb7",
    ndash = "\xe2\x80\x93", mdash = "\xe2\x80\x94",
    lsquo = "\xe2\x80\x98", rsquo = "\xe2\x80\x99",
    ldquo = "\xe2\x80\x9c", rdquo = "\xe2\x80\x9d",
    bull = "\xe2\x80\xa2", hellip = "\xe2\x80\xa6",
    prime = "\xe2\x80\xb2", Prime = "\xe2\x80\xb3",
    lsaquo = "\xe2\x80\xb9", rsaquo = "\xe2\x80\xba",
    larr = "\xe2\x86\x90", uarr = "\xe2\x86\x91", rarr = "\xe2\x86\x92",
    darr = "\xe2\x86\x93", harr = "\xe2\x86\x94",
    lArr = "\xe2\x87\x90", rArr = "\xe2\x87\x92", hArr = "\xe2\x87\x94",
    minus = "\xe2\x88\x92", infin = "\xe2\x88\x9e",
    ne = "\xe2\x89\xa0", le = "\xe2\x89\xa4", ge = "\xe2\x89\xa5",
    approx = "\xe2\x89\x88",
    check = "\xe2\x9c\x93", cross = "\xe2\x9c\x97",
    trade = "\xe2\x84\xa2", euro = "\xe2\x82\xac",
    sect = "\xc2\xa7", para = "\xc2\xb6",
    ensp = "\xe2\x80\x82", emsp = "\xe2\x80\x83", thinsp = "\xe2\x80\x89",
    zwj = "\xe2\x80\x8d", zwnj = "\xe2\x80\x8c",
    micro = "\xc2\xb5", frac12 = "\xc2\xbd", frac14 = "\xc2\xbc", frac34 = "\xc2\xbe",
    auml = "\xc3\xa4", ouml = "\xc3\xb6", uuml = "\xc3\xbc", szlig = "\xc3\x9f",
    eacute = "\xc3\xa9", egrave = "\xc3\xa8", ecirc = "\xc3\xaa",
    aacute = "\xc3\xa1", agrave = "\xc3\xa0", acirc = "\xc3\xa2",
    iacute = "\xc3\xad", oacute = "\xc3\xb3", uacute = "\xc3\xba", ntilde = "\xc3\xb1",
    ccedil = "\xc3\xa7",
}

function M.unescape(s)
    if not s or not s:find("&", 1, true) then return s end
    return (s:gsub("&(#?[A-Za-z0-9]+);", function(ent)
        if ent:sub(1, 1) == "#" then
            local body = ent:sub(2)
            local cp
            if body:sub(1, 1) == "x" or body:sub(1, 1) == "X" then
                cp = tonumber(body:sub(2), 16)
            else
                cp = tonumber(body, 10)
            end
            if cp then return utf8_from_cp(cp) end
        elseif ENTITIES[ent] then
            return ENTITIES[ent]
        end
        return "&" .. ent .. ";"
    end))
end

function M.escape(s, quote)
    if quote == nil then quote = true end
    s = s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    if quote then
        s = s:gsub('"', "&quot;"):gsub("'", "&#x27;")
    end
    return s
end

function M.unquote(s)
    if not s then return "" end
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

local function parse_attrs(raw)
    local attrs = {}
    local i, len = 1, #raw
    while i <= len do
        while i <= len and raw:byte(i) <= 32 do i = i + 1 end
        if i > len then break end
        local ns, ne = raw:find("^[^%s=/>\"']+", i)
        if not ns then
            i = i + 1
        else
            local name = raw:sub(ns, ne):lower()
            i = ne + 1
            while i <= len and raw:byte(i) <= 32 do i = i + 1 end
            local val = nil
            if raw:sub(i, i) == "=" then
                i = i + 1
                while i <= len and raw:byte(i) <= 32 do i = i + 1 end
                local q = raw:sub(i, i)
                if q == '"' or q == "'" then
                    local close = raw:find(q, i + 1, true)
                    if close then
                        val = M.unescape(raw:sub(i + 1, close - 1))
                        i = close + 1
                    else
                        val = M.unescape(raw:sub(i + 1))
                        i = len + 1
                    end
                else
                    local vs, ve = raw:find("^[^%s>]+", i)
                    if vs then
                        val = M.unescape(raw:sub(vs, ve))
                        i = ve + 1
                    else
                        val = ""
                    end
                end
            end
            attrs[#attrs + 1] = { name, val }
        end
    end
    return attrs
end

function M.attrs_dict(attrs)
    local d = {}
    for i = 1, #attrs do
        local k, v = attrs[i][1], attrs[i][2]
        if d[k] == nil then d[k] = v end
    end
    return d
end

local RAWTEXT_TAGS = { script = true, style = true }

-- Streaming HTML parser with getpos() (line, 0-based col) matching Python HTMLParser.
function M.parse(text, handler)
    local len = #text
    local pos = 1
    local line = 1
    local line_start = 1

    local function advance_to(new_pos)
        local i = pos
        while true do
            local nl = text:find("\n", i, true)
            if not nl or nl >= new_pos then break end
            line = line + 1
            line_start = nl + 1
            i = nl + 1
        end
        pos = new_pos
    end

    handler.getpos = function()
        return line, pos - line_start
    end

    while pos <= len do
        local lt = text:find("<", pos, true)
        if not lt then
            local data = text:sub(pos)
            if #data > 0 and handler.handle_data then
                handler:handle_data(M.unescape(data))
            end
            break
        end
        if lt > pos then
            local data = text:sub(pos, lt - 1)
            if handler.handle_data then
                handler:handle_data(M.unescape(data))
            end
            advance_to(lt)
        end

        -- Comment: <!-- ... -->
        if text:sub(pos, pos + 3) == "<!--" then
            local ce = text:find("-->", pos + 4, true)
            if ce then
                if handler.handle_comment then
                    handler:handle_comment(text:sub(pos + 4, ce - 1))
                end
                advance_to(ce + 3)
            else
                if handler.handle_comment then
                    handler:handle_comment(text:sub(pos + 4))
                end
                break
            end
        -- Declaration / DOCTYPE / CDATA: <! ... >
        elseif text:sub(pos, pos + 1) == "<!" then
            local gt = text:find(">", pos + 2, true)
            if gt then
                if handler.handle_decl then
                    handler:handle_decl(text:sub(pos + 2, gt - 1))
                end
                advance_to(gt + 1)
            else
                break
            end
        -- Processing instruction: <? ... >
        elseif text:sub(pos, pos + 1) == "<?" then
            local gt = text:find(">", pos + 2, true)
            if gt then advance_to(gt + 1) else break end
        -- End tag: </tag>
        elseif text:sub(pos, pos + 1) == "</" then
            local s, e, tag = text:find("^</([A-Za-z][A-Za-z0-9:_-]*)[^>]*>", pos)
            if s then
                if handler.handle_endtag then
                    handler:handle_endtag(tag:lower())
                end
                advance_to(e + 1)
            else
                if handler.handle_data then handler:handle_data("<") end
                advance_to(pos + 1)
            end
        -- Start tag: <tag ...>
        else
            local ts, te, tag = text:find("^<([A-Za-z][A-Za-z0-9:_-]*)", pos)
            if not ts then
                if handler.handle_data then handler:handle_data("<") end
                advance_to(pos + 1)
            else
                -- Scan to closing '>' respecting quoted attribute values
                local i = te + 1
                local quote = nil
                while i <= len do
                    local c = text:sub(i, i)
                    if quote then
                        if c == quote then quote = nil end
                    else
                        if c == '"' or c == "'" then
                            quote = c
                        elseif c == ">" then
                            break
                        end
                    end
                    i = i + 1
                end
                if i > len then
                    if handler.handle_data then handler:handle_data(text:sub(pos)) end
                    break
                end
                local raw_attrs = text:sub(te + 1, i - 1)
                local self_closing = raw_attrs:match("/%s*$") ~= nil
                if self_closing then
                    raw_attrs = raw_attrs:gsub("/%s*$", "")
                end
                local ltag = tag:lower()
                local attrs = parse_attrs(raw_attrs)
                if self_closing and handler.handle_startendtag then
                    handler:handle_startendtag(ltag, attrs)
                else
                    if handler.handle_starttag then
                        handler:handle_starttag(ltag, attrs)
                    end
                    if self_closing and handler.handle_endtag then
                        handler:handle_endtag(ltag)
                    end
                end
                advance_to(i + 1)

                -- Raw text elements (<script>, <style>): scan until </tag>
                if not self_closing and RAWTEXT_TAGS[ltag] then
                    local close_pat = "</" .. ltag
                    local lower_rest = text:sub(pos):lower()
                    local rel_end = lower_rest:find(close_pat, 1, true)
                    if rel_end then
                        local raw_body = text:sub(pos, pos + rel_end - 2)
                        if #raw_body > 0 and handler.handle_data then
                            handler:handle_data(raw_body)
                        end
                        advance_to(pos + rel_end - 1)
                    end
                end
            end
        end
    end
end

return M
