-- glossary_index.lua: Generate glossary index pages and check/fix misplaced glossary term pages.
local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")
local html = require("html")
local proc = require("tam.proc")

local M = {}

M.NUMERIC_SECTION = "numeric"
M.NUMERIC_TOP_LABEL = "0\xe2\x80\x939"
M.NUMERIC_SECTION_LABEL = "Terms beginning with a number"

local TITLE_RE = re.compile([[<title>(.*?)</title>]], bit.bor(re.I, re.S))
local META_RE = re.compile([[<meta\b([^>]*)>]], re.I)
local ATTR_RE = re.compile([=[([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)')]=])
local HREF_RE = re.compile([=[(href\s*=\s*)(["'])([^"']+)(\2)]=])
local BREADCRUMB_RE = re.compile([=[(<nav\b[^>]*aria-label=["']Breadcrumb["'][^>]*>.*?</nav>)]=], bit.bor(re.I, re.S))
local SECTION_CRUMB_RE = re.compile([=[<a\s+href=(["'])glossary/[A-Za-z0-9-]+/index\.html\1>[^<]*</a>]=], re.I)
local PARENT_META_RE = re.compile([=[(<meta\s+name=(["'])parent\2\s+content=(["']))[^"']*(\3\s*/?>)]=], re.I)
local GLOSSARY_CRUMB_RE = re.compile([=[(<a\s+href=(["'])glossary/index\.html\2>[^<]*</a>\s*/\s*)]=], re.I)

function M.atomic_write(path, content)
    assert(posix.atomic_write(path, content, nil, { skip_identical = true }))
end

local function meta_map(text)
    local out = {}
    for m in META_RE:finditer(text) do
        local attrs = {}
        for am in ATTR_RE:finditer(m:group(1)) do
            local k = am:group(1):lower()
            local v1, v2 = am:group(2), am:group(3)
            attrs[k] = (v1 and v1 ~= "") and v1 or (v2 or "")
        end
        local name = (attrs.name or ""):match("^%s*(.-)%s*$"):lower()
        if name ~= "" and attrs.content ~= nil then
            out[name] = html.unescape(attrs.content:match("^%s*(.-)%s*$"))
        end
    end
    return out
end

function M.extract_title(text)
    local m = TITLE_RE:search(text)
    if not m then return "" end
    local s = m:group(1):gsub("%s+", " "):match("^%s*(.-)%s*$")
    return html.unescape(s)
end

function M.expected_letter(title)
    local ch = title:match("[A-Za-z]")
    return ch and ch:lower() or nil
end

function M.expected_section(title)
    if title:match("^%s*%d") then return M.NUMERIC_SECTION end
    return M.expected_letter(title)
end

local function section_top_label(section)
    return section == M.NUMERIC_SECTION and M.NUMERIC_TOP_LABEL or section:upper()
end

local function section_label(section)
    if section == M.NUMERIC_SECTION then return M.NUMERIC_SECTION_LABEL end
    return "Terms beginning with " .. section:upper()
end

local function section_summary(section)
    if section == M.NUMERIC_SECTION then
        return "Glossary definitions for technical terms and acronyms beginning with a number."
    end
    return "Glossary definitions for technical terms and acronyms beginning with " .. section:upper() .. "."
end

local function section_keywords(section)
    if section == M.NUMERIC_SECTION then return "terms beginning with a number" end
    return "terms beginning with " .. section
end

local function item_sort_lt(a, b)
    local na = tonumber(a[1]:match("^%s*(%d+)")) or 0
    local nb = tonumber(b[1]:match("^%s*(%d+)")) or 0
    if na ~= nb then return na < nb end
    local la, lb = a[1]:lower(), b[1]:lower()
    if la ~= lb then return la < lb end
    return a[2] < b[2]
end

local function is_section_index(rel)
    local a, b, c = rel:match("^([^/]+)/([^/]+)/([^/]+)$")
    if not a or a ~= "glossary" or c ~= "index.html" then return false end
    return b == M.NUMERIC_SECTION or (#b == 1 and b:match("^[a-z]$") ~= nil)
end

function M.find_misplaced_glossary_pages(knowledge_dir, only_set)
    local glossary_dir = posix.join(knowledge_dir, "glossary")
    if not posix.is_dir(glossary_dir) then return {} end
    local misplaced = {}
    local files
    if only_set then
        files = {}
        for rel in pairs(only_set) do
            local full = posix.join(knowledge_dir, rel)
            if posix.is_file(full) then
                files[#files + 1] = { rel = rel, path = full }
            end
        end
        table.sort(files, function(a, b) return a.rel < b.rel end)
    else
        files = posix.walk_files(knowledge_dir)
    end
    for i = 1, #files do
        local f = files[i]
        local rel = f.rel
        if rel:sub(-5) == ".html" and rel ~= "glossary/index.html" and not is_section_index(rel) then
            local text = posix.read_file(f.path) or ""
            local meta = meta_map(text)
            local is_glossary = rel:sub(1, 9) == "glossary/" or (meta.kind or ""):lower() == "glossary"
            if is_glossary then
                local title = M.extract_title(text)
                local section = M.expected_section(title)
                if not section then
                    error(string.format("GlossaryPlacementError: %s: glossary page title %q has no section", rel, title), 0)
                end
                local target = string.format("glossary/%s/%s", section, posix.basename(f.path))
                if rel ~= target then
                    misplaced[#misplaced + 1] = { rel, target, section, title }
                end
            end
        end
    end
    return misplaced
end

local function update_moved_page_metadata(path, section)
    local text = posix.read_file(path) or ""
    local label = section_label(section)
    local parent_target = "glossary/" .. section .. "/index.html"
    local updated = PARENT_META_RE:sub(function(m)
        return m:group(1) .. parent_target .. m:group(4)
    end, text, 1)

    updated = BREADCRUMB_RE:sub(function(m)
        local nav = m:group(1)
        local new_link = string.format('<a href="%s">%s</a>', parent_target, label)
        if SECTION_CRUMB_RE:search(nav) then
            return SECTION_CRUMB_RE:sub(new_link, nav, 1)
        end
        return GLOSSARY_CRUMB_RE:sub(function(gm)
            return gm:group(1) .. new_link .. " / "
        end, nav, 1)
    end, updated, 1)

    if updated ~= text then
        M.atomic_write(path, updated)
    end
end

local function rewrite_inbound_links(knowledge_dir, moves)
    local mapping = {}
    for i = 1, #moves do mapping[moves[i][1]] = moves[i][2] end
    local files = posix.walk_files(knowledge_dir)
    for i = 1, #files do
        local f = files[i]
        if f.rel:sub(-5) == ".html" then
            local text = posix.read_file(f.path) or ""
            local updated = HREF_RE:sub(function(m)
                local prefix, quote, href = m:group(1), m:group(2), m:group(3)
                local hash_pos = href:find("#", 1, true)
                local base = hash_pos and href:sub(1, hash_pos - 1) or href
                local suffix = hash_pos and href:sub(hash_pos) or ""
                local q_pos = base:find("?", 1, true)
                local base_path = q_pos and base:sub(1, q_pos - 1) or base
                local qpart = q_pos and base:sub(q_pos) or ""
                if mapping[base_path] then
                    return prefix .. quote .. mapping[base_path] .. qpart .. suffix .. quote
                end
                return m:group(0)
            end, text)
            if updated ~= text then
                M.atomic_write(f.path, updated)
            end
        end
    end
end

local function move_file(root, src, dst)
    posix.makedirs(posix.dirname(dst))
    if posix.exists(posix.join(root, ".git")) then
        local rsrc = posix.relpath(src, root)
        local rdst = posix.relpath(dst, root)
        local tracked = proc.run({ "git", "-C", root, "ls-files", "--error-unmatch", rsrc }, { capture = true })
        if tracked.code == 0 then
            local mv = proc.run({ "git", "-C", root, "mv", rsrc, rdst }, { capture = true })
            if mv.code == 0 then return end
        end
    end
    assert(posix.rename(src, dst))
end

function M.check_glossary_placement(knowledge_dir, opts)
    opts = opts or {}
    local fix = opts.fix or false
    local interactive = opts.interactive or false
    local input_fn = opts.input_fn or function(prompt)
        io.stdout:write(prompt)
        io.stdout:flush()
        return io.stdin:read("*l") or ""
    end

    local misplaced = M.find_misplaced_glossary_pages(knowledge_dir, opts.only)
    if #misplaced == 0 then return {} end

    for i = 1, #misplaced do
        local old_rel, new_rel, _, title = misplaced[i][1], misplaced[i][2], misplaced[i][3], misplaced[i][4]
        io.stdout:write(string.format("glossary: %s (title '%s') belongs in %s\n", old_rel, title, new_rel))
    end

    local should_fix = fix
    if not should_fix and interactive then
        local ok, ans = pcall(input_fn, string.format("Move %d misplaced glossary page(s) to the right folder? [y/N] ", #misplaced))
        local low = ok and (ans or ""):match("^%s*(.-)%s*$"):lower() or ""
        should_fix = (low == "y" or low == "yes")
    end

    if not should_fix then
        local parts = {}
        for i = 1, #misplaced do
            parts[i] = misplaced[i][1] .. " -> " .. misplaced[i][2]
        end
        error("GlossaryPlacementError: misplaced glossary page(s): " .. table.concat(parts, "; ") ..
            ". Run 'luajit tools/corpus_pipeline.lua check --fix-glossary' to file them in the right folder.", 0)
    end

    local seen_targets = {}
    for i = 1, #misplaced do
        local new_rel = misplaced[i][2]
        if seen_targets[new_rel] or posix.exists(posix.join(knowledge_dir, new_rel)) then
            error("GlossaryPlacementError: cannot move to " .. new_rel .. ": destination already exists", 0)
        end
        seen_targets[new_rel] = true
    end

    local root = posix.dirname(knowledge_dir)
    local moves = {}
    for i = 1, #misplaced do
        local old_rel, new_rel, section = misplaced[i][1], misplaced[i][2], misplaced[i][3]
        local src = posix.join(knowledge_dir, old_rel)
        local dst = posix.join(knowledge_dir, new_rel)
        move_file(root, src, dst)
        update_moved_page_metadata(dst, section)
        moves[#moves + 1] = { old_rel, new_rel }
    end

    rewrite_inbound_links(knowledge_dir, moves)
    return moves
end

local function render_section_index(section, items)
    local label = section_label(section)
    local summary = section_summary(section)
    local rows = {}
    for i = 1, #items do
        local title, filename, isum = items[i][1], items[i][2], items[i][3]
        rows[i] = string.format('<tr><td><a href="glossary/%s/%s">%s</a></td><td>%s</td></tr>',
            section, filename, html.escape(title, true), html.escape(isum, true))
    end
    local lines = {
        "<!DOCTYPE html>",
        "<html><head>",
        "<title>" .. label .. "</title>",
        '<meta name="topic" content="hub-glossary-' .. section .. '">',
        '<meta name="summary" content="' .. summary .. '">',
        '<meta name="keywords" content="' .. section_keywords(section) .. '">',
        '<meta name="level" content="novice">',
        '<meta name="kind" content="hub">',
        '<meta name="track" content="glossary">',
        '<meta name="parent" content="glossary/index.html">',
        "</head><body>",
        '<nav aria-label="Breadcrumb"><p><a href="index.html">Guide</a> / <a href="glossary/index.html">Glossary A\xe2\x80\x93Z</a> / ' .. label .. '</p></nav>',
        "<p>" .. summary .. "</p>",
        "<h2>Explore</h2><table>\n" .. table.concat(rows, "\n"),
        "</table>",
        "</body></html>",
    }
    return table.concat(lines, "\n") .. "\n"
end

local function render_top_index(ranges)
    local list_items = {}
    for i = 1, #ranges do
        local upper, href, fl, count = ranges[i][1], ranges[i][2], ranges[i][3], ranges[i][4]
        local first, last = fl[1], fl[2]
        local label
        if count == 1 then
            label = upper .. " : " .. html.escape(first, true)
        else
            label = upper .. " : " .. html.escape(first, true) .. " - " .. html.escape(last, true)
        end
        list_items[i] = string.format('<li><a href="%s">%s</a></li>', href, label)
    end
    local lines = {
        "<!DOCTYPE html>",
        "<html><head>",
        "<title>Glossary A\xe2\x80\x93Z</title>",
        '<meta name="topic" content="glossary">',
        '<meta name="summary" content="Look up a word or acronym, then follow its links to learn more.">',
        '<meta name="keywords" content="glossary a\xe2\x80\x93z, glossary, learning">',
        '<meta name="level" content="novice">',
        '<meta name="kind" content="hub">',
        '<meta name="track" content="glossary">',
        '<meta name="parent" content="index.html">',
        "</head><body>",
        '<nav aria-label="Breadcrumb"><p><a href="index.html">Guide</a> / Glossary A\xe2\x80\x93Z</p></nav>',
        "<p>Look up a word or acronym, then follow its links to learn more.</p>",
        "<h2>Explore</h2><ul>" .. table.concat(list_items, "\n"),
        "</ul>",
        "</body></html>",
    }
    return table.concat(lines, "\n") .. "\n"
end

function M.generate_glossary_indexes(knowledge_dir, write_fn)
    write_fn = write_fn or M.atomic_write
    local glossary_dir = posix.join(knowledge_dir, "glossary")
    if not posix.is_dir(glossary_dir) then return end

    local sections = { M.NUMERIC_SECTION }
    for b = string.byte("a"), string.byte("z") do
        sections[#sections + 1] = string.char(b)
    end

    local ranges = {}
    for i = 1, #sections do
        local section = sections[i]
        local section_dir = posix.join(glossary_dir, section)
        if posix.is_dir(section_dir) then
            local entries = posix.listdir(section_dir) or {}
            local items = {}
            for j = 1, #entries do
                local name = entries[j]
                if name:sub(-5) == ".html" and name ~= "index.html" then
                    local p = posix.join(section_dir, name)
                    local text = posix.read_file(p) or ""
                    local stem = name:sub(1, -6)
                    local title = M.extract_title(text)
                    if title == "" then title = stem end
                    local summary = meta_map(text).summary or ""
                    items[#items + 1] = { title, name, summary }
                end
            end
            table.sort(items, item_sort_lt)
            if #items > 0 then
                write_fn(posix.join(section_dir, "index.html"), render_section_index(section, items))
                ranges[#ranges + 1] = {
                    section_top_label(section),
                    "glossary/" .. section .. "/index.html",
                    { items[1][1], items[#items][1] },
                    #items,
                }
            end
        end
    end

    write_fn(posix.join(glossary_dir, "index.html"), render_top_index(ranges))
end

return M
