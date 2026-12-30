#!/usr/bin/env lua5.5
-- Check the knowledge corpus for defects a script can catch.
--
-- Usage: lint-corpus.lua [--root DIR] [PAGE ...]
--
-- Reads DIR/knowledge/**/*.html and the command sources that define what the
-- renderer and the command accept (the pinned libtam entity table,
-- src/tam.c, src/install.c).
-- Prints one finding per line, "knowledge/<page>:<line>: <RULE>: <message>",
-- sorted by page, line and rule. Exit 0 when clean, 1 with findings, 2 when a
-- source file is missing or yields nothing. The rules are described in
-- docs/corpus-authoring.md.

local bit = require("bit")

local function script_dir()
    local src = debug.getinfo(1, "S").source
    local p = src and src:match("^@(.*)$")
    if p then
        return p:match("^(.*)/[^/]+$") or "."
    end
    if arg and arg[0] then
        return arg[0]:match("^(.*)/[^/]+$") or "."
    end
    return "."
end

local DIR = script_dir()
local LIB_PATH = DIR .. "/lib/?.lua"
local TAM_PATHS = DIR .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua"
if not package.path:find(LIB_PATH, 1, true) then
    package.path = LIB_PATH .. ";" .. TAM_PATHS .. ";" .. package.path
end

local posix = require("tam.posix")
local re = require("tam.re")
local html = require("html")
local cli = require("tam.cli")
local json = require("tam.json")
local proc = require("tam.proc")

local M = {}

local EXTRA_SUBCOMMANDS = {
    help = true, ["--help"] = true, ["-h"] = true, ["--version"] = true, ["-V"] = true,
}
local LATEX_WORDS = [[\\(?:rightarrow|leftarrow|times|approx|text|frac|cdot)\b]]
local WORKTREE_PAGE = "knowledge/programming/c/toolchains.html"
-- Historical Super/SUPER explanation only (D217). Living chords use Meta/META.
local SUPER_MOD_PAGES = {
    ["knowledge/desktop/navigation/meta-key.html"] = true,
    ["knowledge/glossary/m/meta.html"] = true,
}
local SUPER_MOD = re.compile(
    [[(?:\bSUPER\s*\+|\bSUPER\+|\bSuper\s*\+|\bSuper\+|]] ..
    [[\bthe SUPER key\b|\bSUPER key\b|\bthe Super key\b|\bSuper key\b)]]
)
local BLOCKS = { p = true, li = true, dd = true, dt = true, td = true, pre = true }
local META_TAG = re.compile([[<meta\b(?:[^>"'/]|"[^"]*"|'[^']*')*>]], re.I)
local META_NAME = re.compile([=[(?<![\w-])name\s*=\s*["']([^"']*)["']]=], re.I)
local META_CONTENT = re.compile([=[(?<![\w-])content\s*=\s*["']([^"']*)["']]=], re.I)
local TOPIC_SLUG = re.compile([[^[a-z0-9][a-z0-9-]*$]])
local SUMMARY_MAX = 160
local SKILLS_ROW = re.compile([[<tr\b([^>]*)>(.*?)</tr>]], bit.bor(re.I, re.S))
local RETIRED_SOURCE = re.compile([[desktop/session/hypr/tamlinux/bindings/|tam-hyprland-focus-app|scheduled to be renamed\b]], re.I)
local CAPTURED_SAMPLE = re.compile([[samples of a real [^<.]{0,80}log|Captured on [A-Z][^<.]{0,60}, 20\d\d]], re.I)


local TAG = re.compile([[<(/?)([A-Za-z][A-Za-z0-9]*)(?:[^>"']|"[^"]*"|'[^']*')*>|<![^>]*>]])
local TITLE = re.compile([[<title>(.*?)</title>]], bit.bor(re.I, re.S))
-- A whole glossary title that is only an acronym, such as "SHA-256" or "X11".
local BARE_ACRONYM_TITLE = re.compile([[^[A-Z][A-Z0-9]{1,9}(?:[./-][A-Z0-9]+)*$]])
local ANCHOR = re.compile([[<a\b([^>]*)>(.*?)</a>]], bit.bor(re.I, re.S))
local HREF = re.compile([=[(?<![\w-])href\s*=\s*["']([^"']*)["']]=], re.I)
local CLASS_ATTR = re.compile([=[(?<![\w-])class\s*=\s*["']([^"']*)["']]=], re.I)
local DETAILS_START = re.compile([[<details\b([^>]*)>]], re.I)
local SUMMARY = re.compile([[<summary\b[^>]*>(.*?)</summary>]], bit.bor(re.I, re.S))
-- A quiz summary counts as italicized when its whole text is one i or em element.
local QUIZ_ITALIC = re.compile([[^\s*<(i|em)\b[^>]*>.*</\1>\s*$]], bit.bor(re.I, re.S))
local OPAQUE = re.compile([[<(nav|pre|code|script|style)\b[^>]*>.*?</\1\s*>]], bit.bor(re.I, re.S))
-- Regions audit-glossary.sh excludes from prose: navigation, code, sample
-- output, file trees, form fields and the head block.
local FIRST_MENTION_SKIP = re.compile(
    [[<(script|style|code|pre|kbd|samp|textarea|nav|title|head|out|file|]] ..
    [[tam-sandbox|tam-fs|tam-init|tam-fallback|dir)\b[^>]*>.*?</\1\s*>]],
    bit.bor(re.I, re.S)
)
local COMMENT = re.compile([[<!--.*?-->]], re.S)
local ENTITY = re.compile([[&([A-Za-z][A-Za-z0-9]*);]])
local HOME = re.compile([[/home/([A-Za-z0-9_.-]+)]])
local PRIVATE_NAMES = re.compile([[tamlinux-private|improvements-fred-tamlinux|config-fred-tamlinux]])
local UUID = re.compile([[\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b]])
local DOLLAR = re.compile([[\$[^$\n]*\\[A-Za-z]+[^$\n]*\$]])
local BARE_LATEX = re.compile(LATEX_WORDS)
local INTERNAL_ID = re.compile([[\b(?:D[0-9]{2,3}|V[0-9]{2})\b]])
-- "tam" as a command word: not part of a path or name, and followed by a
-- word that starts with a letter or a dash (not a version number).
local TAM_WORD = re.compile([[(?<![\w./~-])tam[ \t]+([A-Za-z][\w-]*|--?[\w-]+)]])
local INSTALL_WORD = re.compile([[(?<![\w./~-])tam[ \t]+install[ \t]+([^\s<]+)]])
local STUB_HINT = re.compile([[planned|not implemented]], re.I)
local WORKTREE_RE = re.compile([[worktree]], re.I)

local LEVEL_PREFIX_RE = re.compile([[\s*(Novice|Learner|Beginner|Intermediate|Expert)\s*:]], re.I)
local PRIVILEGED_RE = re.compile([[(?<![\w./-])(?:sudo|pkexec|limine(?:-[\w-]+)?|mkinitcpio|efibootmgr)\b]])
local PACMAN_LINE_RE = re.compile([[\bpacman\s+([^\n]*)]])
local PACMAN_PKG_RE = re.compile([[(?:^|\s)-(?:[a-zA-Z]*[SRU]|-(?:sync|remove|upgrade)\b)]])

local ENTITIES_TABLE_RE = re.compile([[\b(?:html_)?entities\[\]\s*=\s*\{(.*?)\};]], re.S)
local ENTITY_ENTRY_RE = re.compile([[\{"([A-Za-z0-9]+)"]])
local SUBCMD_RE = re.compile([[strcmp\(arg, "([^"]+)"\)]])
local INSTALL_VERB_RE = re.compile([[strcmp\(sub, "([^"]+)"\)]])

local DOC_SOURCE_VALUES = { info = true, tldr = true, archwiki = true }
local VALID_LESSONS = {
    plain = true, flags = true, options = true, switches = true, paths = true,
    files = true, pipes = true, pipelines = true, variables = true,
    quoting = true, all = true,
}

M.EXTRA_SUBCOMMANDS = EXTRA_SUBCOMMANDS
M.WORKTREE_PAGE = WORKTREE_PAGE
M.SUPER_MOD_PAGES = SUPER_MOD_PAGES
M.SUMMARY_MAX = SUMMARY_MAX
M.OPAQUE = OPAQUE

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function ltrim(s)
    return (s:gsub("^%s+", ""))
end

local function split_lines(text)
    local out = {}
    local pos = 1
    local len = #text
    while pos <= len do
        local nl = text:find("\n", pos, true)
        if not nl then
            local line = text:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            out[#out + 1] = line
            break
        end
        local line = text:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        out[#out + 1] = line
        pos = nl + 1
    end
    return out
end

local function utf8_len(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xc0 then n = n + 1 end
    end
    return n
end

local function blank_keep_newlines(m)
    return (m:group(0):gsub("[^\n]", " "))
end

local SOURCE_ERROR_MT = { __tostring = function(self) return self.message end }

local function source_error(msg)
    error(setmetatable({ _source_error = true, message = msg }, SOURCE_ERROR_MT), 0)
end

local function py_repr(v)
    if v == nil then return "None" end
    local s = tostring(v)
    if s:find("'", 1, true) and not s:find('"', 1, true) then
        return '"' .. s:gsub("\\", "\\\\") .. '"'
    end
    return "'" .. s:gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
end

function M.read_source(root, rel)
    local path = posix.join(root, rel)
    local data = posix.read_file(path)
    if not data then
        source_error(rel .. ": cannot read source file")
    end
    return data
end

function M.read_tsv(root, rel)
    local path = posix.join(root, rel)
    if not posix.is_file(path) then
        return {}
    end
    local data = posix.read_file(path)
    if not data then return {} end
    local rows = {}
    local lines = split_lines(data)
    for i = 1, #lines do
        local line = lines[i]
        local stripped = trim(line)
        if stripped ~= "" and ltrim(line):sub(1, 1) ~= "#" then
            local cols = {}
            local pos = 1
            while true do
                local tab = line:find("\t", pos, true)
                if not tab then
                    cols[#cols + 1] = line:sub(pos)
                    break
                end
                cols[#cols + 1] = line:sub(pos, tab - 1)
                pos = tab + 1
            end
            if #cols >= 2 then
                local k = trim(cols[1])
                local v = trim(cols[2])
                if k ~= "" and v ~= "" then
                    rows[k] = v
                end
            end
        end
    end
    return rows
end

function M.entity_source(root)
    -- The assembled corpus links src/ to the original checkout.
    local src = posix.realpath(posix.join(root, "src"))
    local checkout = src and posix.dirname(src)
    local manifest = checkout and posix.read_file(posix.join(checkout, "source-build.json"))
    if manifest then
        local revision = json.decode(manifest).libtam_revision
        if type(revision) ~= "string" or #revision ~= 40 or not revision:match("^[0-9a-f]+$") then
            source_error("source-build.json: invalid libtam_revision")
        end
        local repos = os.getenv("TAM_BUILD_REPOS") or posix.dirname(checkout)
        local libtam = posix.join(repos, "libtam")
        local result = proc.run({
            "git", "-C", libtam, "show", revision .. ":src/render/html_entities.inc",
        }, { capture = true })
        if result.code ~= 0 then
            source_error("cannot read the HTML entity table: fetch pinned libtam " .. revision .. " into " .. libtam)
        end
        return result.stdout
    end

    -- Fixtures and older source trees may still carry their own table.
    local render = M.read_source(root, "src/render.c")
    return render .. "\n" .. (posix.read_file(posix.join(root, "src/html_entities.inc")) or "")
end

function M.load_rules(root, entity_source)
    local m = ENTITIES_TABLE_RE:search(entity_source or M.entity_source(root))
    local entities = {}
    local ent_count = 0
    if m then
        local found = ENTITY_ENTRY_RE:findall(m:group(1))
        for i = 1, #found do
            entities[found[i]] = true
            ent_count = ent_count + 1
        end
    end
    if ent_count == 0 then
        source_error("HTML entity table has no entries")
    end

    local tam = M.read_source(root, "src/tam.c")
    local subcommands = {}
    local sub_count = 0
    local found_subs = SUBCMD_RE:findall(tam)
    for i = 1, #found_subs do
        subcommands[found_subs[i]] = true
        sub_count = sub_count + 1
    end
    if sub_count == 0 then
        source_error("src/tam.c: no subcommands found")
    end
    for k in pairs(EXTRA_SUBCOMMANDS) do
        subcommands[k] = true
    end

    local install_lines = split_lines(M.read_source(root, "src/install.c"))
    local verbs = {}
    local stubs = {}
    local verb_count = 0
    for i = 1, #install_lines do
        local found_verbs = INSTALL_VERB_RE:findall(install_lines[i])
        for j = 1, #found_verbs do
            local verb = found_verbs[j]
            verbs[verb] = true
            verb_count = verb_count + 1
            local is_stub = false
            local last_k = math.min(#install_lines, i + 5)
            for k = i + 1, last_k do
                if install_lines[k]:find("not implemented yet", 1, true) then
                    is_stub = true
                    break
                end
            end
            if is_stub then
                stubs[verb] = true
            end
        end
    end
    if verb_count == 0 then
        source_error("src/install.c: no install verbs found")
    end

    local allowlist_rows = M.read_tsv(root, "tools/glossary-title-allowlist.tsv")
    local title_allowlist = {}
    for k in pairs(allowlist_rows) do
        title_allowlist[k] = true
    end
    local first_mentions = M.read_tsv(root, "tools/first-mention-terms.tsv")
    -- Review-only terms: checked only when the caller asks for review mode
    -- (--review). Missing file means no review terms.
    local first_mentions_extended = M.read_tsv(root, "tools/first-mention-terms-extended.tsv")
    local first_mention_file = {}
    for term in pairs(first_mentions) do
        first_mention_file[term] = "tools/first-mention-terms.tsv"
    end
    for term in pairs(first_mentions_extended) do
        if first_mention_file[term] == nil then
            first_mention_file[term] = "tools/first-mention-terms-extended.tsv"
        end
    end
    -- Pages declared in either cross-volume manifest. In a single-volume
    -- build their link targets are absent and projected to plain text, so
    -- the first-mention rule cannot require a link to them.
    local cross_volume = {}
    for _, rel in ipairs({ "knowledge/volume1-pages.tsv", "knowledge/volume0-pages.tsv" }) do
        for path in pairs(M.read_tsv(root, rel)) do
            if path ~= "volume1_path" and path ~= "volume0_path" then
                cross_volume[path] = true
            end
        end
    end
    return {
        entities = entities,
        subcommands = subcommands,
        verbs = verbs,
        stubs = stubs,
        title_allowlist = title_allowlist,
        first_mentions = first_mentions,
        first_mentions_extended = first_mentions_extended,
        first_mention_file = first_mention_file,
        cross_volume = cross_volume,
    }
end

function M.first_mention_pos(prose, term)
    -- First case-sensitive whole-word occurrence, like audit-glossary.sh:
    -- letters and digits on either side belong to a longer token.
    local pattern = re.compile("(?<![A-Za-z0-9])" .. re.escape(term) .. "(?![A-Za-z0-9])")
    local match = pattern:search(prose)
    return match and match:start() or -1
end

function M.normalize_href(href)
    -- Corpus links resolve root-relative: "glossary/c/csp.html" from any
    -- page. Strip fragments, queries and climbing prefixes before compare.
    local target = trim(href)
    local hash = target:find("#", 1, true)
    if hash then target = target:sub(1, hash - 1) end
    local q = target:find("?", 1, true)
    if q then target = target:sub(1, q - 1) end
    target = target:gsub("^/+", "")
    while target:sub(1, 3) == "../" do
        target = target:sub(4)
    end
    return target
end

-- PedagogyParser ------------------------------------------------------------

local VOID_TAGS = {
    area = true, base = true, br = true, col = true, embed = true, hr = true,
    img = true, input = true, link = true, meta = true, param = true,
    source = true, track = true, wbr = true,
}

local PedagogyParser = {}
PedagogyParser.__index = PedagogyParser

function PedagogyParser.new(page)
    return setmetatable({ page = page, stack = {} }, PedagogyParser)
end

function PedagogyParser:handle_starttag(tag, attrs_list)
    if VOID_TAGS[tag] then return end
    local attrs = {}
    local attrs_present = {}
    for i = 1, #attrs_list do
        local k, v = attrs_list[i][1], attrs_list[i][2]
        attrs[k] = v
        attrs_present[k] = true
    end
    local line = self.getpos()
    local node = {
        tag = tag,
        attrs = attrs,
        attrs_present = attrs_present,
        line = line,
        text = {},
        body = {},
        summary = false,
    }
    local doc_checks = {
        { "data-doc-source", "a" },
        { "data-doc-missing", "span" },
    }
    for i = 1, #doc_checks do
        local attr_name = doc_checks[i][1]
        local expected_tag = doc_checks[i][2]
        if attrs_present[attr_name] and (tag ~= expected_tag or not DOC_SOURCE_VALUES[attrs[attr_name]]) then
            self.page:add(self.page.starts[node.line], "DOC-SOURCE", "invalid documentation availability attribute")
        end
    end
    if tag == "summary" and #self.stack > 0 and self.stack[#self.stack].tag == "details" then
        self.stack[#self.stack].summary = true
    end
    self.stack[#self.stack + 1] = node
end

function PedagogyParser:handle_startendtag(tag, attrs_list)
    self:handle_starttag(tag, attrs_list)
    if not VOID_TAGS[tag] then
        self:handle_endtag(tag)
    end
end

function PedagogyParser:handle_data(data)
    local stack = self.stack
    local n = #stack
    for i = 1, n do
        local node = stack[i]
        node.text[#node.text + 1] = data
        local in_summary = false
        for j = i + 1, n do
            if stack[j].tag == "summary" then
                in_summary = true
                break
            end
        end
        if not in_summary then
            node.body[#node.body + 1] = data
        end
    end
end

function PedagogyParser:handle_endtag(tag)
    local stack = self.stack
    for i = #stack, 1, -1 do
        if stack[i].tag == tag then
            for j = i, #stack do
                self:check_node(stack[j])
            end
            for j = #stack, i, -1 do
                stack[j] = nil
            end
            return
        end
    end
end

function PedagogyParser:check_node(node)
    local tag = node.tag
    local attrs = node.attrs
    local attrs_present = node.attrs_present
    local text = table.concat(node.text)
    local offset = self.page.starts[node.line]
    if tag:match("^h[1-6]$") and LEVEL_PREFIX_RE:match(text) then
        self.page:add(offset, "LEVEL-PREFIX", "level heading prefixes are generated; remove the hand-typed prefix")
    end
    if tag == "details" then
        local has_q = false
        for cls in (attrs.class or ""):gmatch("%S+") do
            if cls == "q" then has_q = true; break end
        end
        if has_q then
            if not node.summary then
                self.page:add(offset, "QUIZ", "details.q requires a summary")
            end
            if trim(table.concat(node.body)) == "" then
                self.page:add(offset, "QUIZ", "details.q requires a nonempty answer body")
            end
        end
    end
    if tag == "tam-sandbox" and attrs_present.lesson then
        if not VALID_LESSONS[attrs.lesson] then
            self.page:add(offset, "SANDBOX", "invalid tam-sandbox lesson=" .. py_repr(attrs.lesson))
        end
    end
    if tag == "tam-cmd" and trim(attrs.match or "") == "" then
        self.page:add(offset, "SANDBOX", "tam-cmd requires a nonempty match attribute")
    end
    if tag == "pre" then
        local privileged = PRIVILEGED_RE:search(text) ~= nil
        local packages = false
        if not privileged then
            for m in PACMAN_LINE_RE:finditer(text) do
                if PACMAN_PKG_RE:search(m:group(1)) then
                    packages = true
                    break
                end
            end
        end
        if (privileged or packages) and attrs["data-risk"] ~= "system" and attrs["data-risk"] ~= "boot" then
            self.page:add(offset, "RISK", 'privileged, package or boot commands require data-risk="system" or "boot"')
        end
    end
end

function PedagogyParser:finish()
    for i = 1, #self.stack do
        self:check_node(self.stack[i])
    end
end

M.PedagogyParser = PedagogyParser

-- Page ----------------------------------------------------------------------

local Page = {}
Page.__index = Page

function Page.new(rel, text, rules, available)
    -- Blank comments but keep their newlines, so offsets keep their lines.
    local clean = COMMENT:sub(blank_keep_newlines, text)
    local starts = { 1 }
    local pos = 1
    while true do
        local nl = clean:find("\n", pos, true)
        if not nl then break end
        starts[#starts + 1] = nl + 1
        pos = nl + 1
    end
    return setmetatable({
        rel = rel,
        entities = rules.entities,
        subcommands = rules.subcommands,
        verbs = rules.verbs,
        stubs = rules.stubs,
        title_allowlist = rules.title_allowlist,
        first_mentions = rules.first_mentions,
        first_mention_file = rules.first_mention_file,
        cross_volume = rules.cross_volume,
        available = available,
        text = clean,
        starts = starts,
        findings = {},
    }, Page)
end

function Page:line(offset)
    local starts = self.starts
    local lo, hi = 1, #starts
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if starts[mid] <= offset then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo
end

function Page:add(offset, rule, message)
    self.findings[#self.findings + 1] = { self.rel, self:line(offset), rule, message }
end

function Page:check()
    self:check_raw()
    self:check_text()
    self:check_banned_terms()
    self:check_explore_blocks()
    self:check_self_links()
    self:check_quiz_italics()
    self:check_glossary_title()
    self:check_first_mentions()
    self:check_skills_map()
    local parser = PedagogyParser.new(self)
    html.parse(self.text, parser)
    parser:finish()
    return self.findings
end

local VALID_LEVELS = { novice = true, learner = true, expert = true }

function Page:check_raw()
    -- Escaped quotes in attributes (id=\"...") are a literal backslash in HTML.
    local needle = "=" .. string.char(92) .. '"'
    local pos = 1
    while true do
        local i = self.text:find(needle, pos, true)
        if not i then break end
        -- only flag when preceded by an attribute name
        local before = self.text:sub(math.max(1, i-20), i-1)
        if before:match("[A-Za-z_%-]+$") then
            self:add(i-1, "ATTR", "escaped quote in HTML attribute; use normal quotes")
        end
        pos = i + 1
    end
    for m in RETIRED_SOURCE:finditer(self.text) do
        self:add(m:start(), "SOURCE-PATH", "retired source path, helper, or stale rename note; cite the current owning source")
    end
    for m in CAPTURED_SAMPLE:finditer(self.text) do
        self:add(m:start(), "SAMPLE-LABEL", "sample output must not be described as a real log or machine capture")
    end
    -- Only supplied tags are checked: older fixtures may omit the canonical
    -- meta block, and the corpus build enforces that every real page has it.
    for m in META_TAG:finditer(self.text) do
        local tag = m:group(0)
        local name_m = META_NAME:search(tag)
        local content_m = META_CONTENT:search(tag)
        if name_m and not content_m then
            local name = name_m:group(1):lower()
            if name == "level" then
                self:add(m:start(), "META", "level meta must use a content attribute")
            end
        elseif name_m and content_m then
            local name = name_m:group(1):lower()
            local raw = html.unescape(content_m:group(1))
            local value = trim(raw)
            if name == "topic" then
                if not TOPIC_SLUG:match(value) then
                    self:add(m:start(), "META", "topic meta is not a stable ID slug")
                end
            elseif name == "level" then
                if value ~= "" then
                    for tok in value:gmatch("[^,]+") do
                        local lvl = trim(tok):lower()
                        if lvl ~= "" and not VALID_LEVELS[lvl] then
                            self:add(m:start(), "META",
                                string.format("unknown level %q (expected novice, learner, or expert)", lvl))
                        end
                    end
                end
            elseif name == "summary" then
                if value == "" then
                    self:add(m:start(), "META", "summary meta is empty")
                elseif raw:find("\n", 1, true) or raw:find("\r", 1, true) then
                    self:add(m:start(), "META", "summary meta must be one line")
                else
                    local nchars = utf8_len(value)
                    if nchars > SUMMARY_MAX then
                        self:add(m:start(), "META",
                            string.format("summary meta is %d characters; maximum is %d", nchars, SUMMARY_MAX))
                    end
                end
            end
        end
    end
    for m in ENTITY:finditer(self.text) do
        local ent = m:group(1)
        if not self.entities[ent] then
            self:add(m:start(), "ENTITY",
                string.format("entity &%s; is not decoded by the renderer", ent))
        end
    end
    for m in HOME:finditer(self.text) do
        local user = m:group(1)
        if user ~= "alex" and user ~= "user" then
            self:add(m:start(), "PRIVATE", "private reference: /home/" .. user)
        end
    end
    for m in PRIVATE_NAMES:finditer(self.text) do
        self:add(m:start(), "PRIVATE", "private reference: " .. m:group(0))
    end
    for m in UUID:finditer(self.text) do
        self:add(m:start(), "PRIVATE", "private reference: " .. m:group(0))
    end
    if self.rel ~= WORKTREE_PAGE then
        for m in WORKTREE_RE:finditer(self.text) do
            self:add(m:start(), "WORKTREE",
                "worktrees are mentioned only in programming/c/toolchains.html")
        end
    end
    if not SUPER_MOD_PAGES[self.rel] then
        for m in SUPER_MOD:finditer(self.text) do
            self:add(m:start(), "SUPER-MOD",
                "call the desktop modifier Meta (D217); SUPER only in meta-key history")
        end
    end
end

function Page:check_banned_terms()
    -- Reader-facing vocabulary drift. "beginner" was retired as a level name;
    -- "progressive depths" was retired for the level model. "intermediate" is a
    -- normal English word (intermediate file/representation), so only flag the
    -- level-name form in meta/content labels, not general prose.
    local text = self.text
    local is_legacy_meta = self.rel == "knowledge/desktop/navigation/transition.html"
        or self.rel == "knowledge/networking/setup/how-networks-fit-together.html"
    for m in re.compile([[\b[Bb]eginners?\b]]):finditer(text) do
        local ctx = text:sub(math.max(1, m:start()-60), m:start()+80):lower()
        local is_meta = ctx:find('<meta name="keywords"', 1, true)
        if not (is_legacy_meta and is_meta) then
            self:add(m:start(), "VOCAB", "use novice (or a plain description) instead of beginner")
        end
    end
    for m in re.compile([[\bprogressive depths\b]], re.I):finditer(text) do
        self:add(m:start(), "VOCAB", "use progressive reading levels, not depths")
    end
end

function Page:check_explore_blocks()
    -- An Explore section should give a real command or sandbox the reader can run.
    local text = self.text
    local lower = text:lower()
    local pos = 1
    while true do
        local hs = lower:find("<h3>explore</h3>", pos, true)
        if not hs then break end
        local after = hs + #"<h3>Explore</h3>"
        -- find the next section boundary
        local candidates = {}
        for _, pat in ipairs({"<h2", "<h3", "<section", "</section", "</body"}) do
            local j = lower:find(pat, after, true)
            if j then candidates[#candidates+1] = j end
        end
        local he = #text + 1
        for i=1,#candidates do if candidates[i] < he then he = candidates[i] end end
        local block = text:sub(after, he-1)
        if not block:find("<tam%-cmd", 1, false) and not block:find("<tam%-sandbox", 1, false)
            and not block:find("<pre", 1, false) and not block:find("<code", 1, false) then
            local body = trim(block:gsub("<[^>]+>", " "):gsub("%s+", " "))
            if body ~= "" then
                self:add(hs - 1, "EXPLORE", "Explore section has no command or sandbox; add a real read-only example or remove it")
            end
        end
        pos = after
    end
end

function Page:check_skills_map()
    if not self.rel:match("skills/index%.html$") then return end
    for m in SKILLS_ROW:finditer(self.text) do
        local row = m:group(0)
        local cells = {}
        for cell in row:gmatch("<td[^>]*>(.-)</td>") do
            cells[#cells+1] = trim(cell:gsub("<[^>]+>", " "):gsub("%s+", " "))
        end
        if #cells >= 4 then
            local level_text = cells[2] or ""
            local level_num = level_text:match("%((%d)%)")
            local href = row:match('href="([^"]+)"') or row:match("href='([^']+)'")
            if level_num and href then
                local q = href:match("%?level=([123])")
                if q and q ~= level_num then
                    self:add(m:start(), "SKILLS-MAP", string.format("row declares level %s but links ?level=%s", level_num, q))
                end
            end
        end
    end
end

function Page:check_text()
    local pre, code = 0, 0
    local blocks = {} -- { tag, { {offset, verb}, ... }, { text pieces } }
    local pos = 1
    for m in TAG:finditer(self.text) do
        local ms, me = m:span(0)
        self:text_segment(pos, self.text:sub(pos, ms - 1), pre, code, blocks)
        pos = me + 1
        local g2 = m:group(2)
        if g2 ~= nil then
            local closing = m:group(1) == "/"
            local name = g2:lower()
            if name == "pre" then
                pre = pre + (closing and -1 or 1)
            elseif name == "code" then
                code = code + (closing and -1 or 1)
            end
            if BLOCKS[name] then
                if not closing then
                    blocks[#blocks + 1] = { name, {}, {} }
                else
                    for i = #blocks, 1, -1 do
                        if blocks[i][1] == name then
                            local blk = table.remove(blocks, i)
                            self:close_block(blk)
                            break
                        end
                    end
                end
            end
            if pre < 0 then pre = 0 end
            if code < 0 then code = 0 end
        end
    end
    self:text_segment(pos, self.text:sub(pos), pre, code, blocks)
    while #blocks > 0 do
        self:close_block(table.remove(blocks))
    end
end

function Page:text_segment(base, text, pre, code, blocks)
    if text == "" then return end
    if #blocks > 0 then
        local top = blocks[#blocks]
        top[3][#top[3] + 1] = text
        for m in INSTALL_WORD:finditer(text) do
            local verb = m:group(1)
            if self.stubs[verb] then
                top[2][#top[2] + 1] = { base + m:start() - 1, verb }
            end
        end
    end
    if pre == 0 and code == 0 then
        local spans = {}
        for m in DOLLAR:finditer(text) do
            local s, e = m:span(0)
            spans[#spans + 1] = { s, e }
            self:add(base + s - 1, "LATEX", "LaTeX is not rendered")
        end
        for m in BARE_LATEX:finditer(text) do
            local ms = m:start()
            local inside = false
            for i = 1, #spans do
                if spans[i][1] <= ms and ms <= spans[i][2] then
                    inside = true
                    break
                end
            end
            if not inside then
                self:add(base + ms - 1, "LATEX", "LaTeX is not rendered")
            end
        end
    end
    if pre == 0 then
        for m in INTERNAL_ID:finditer(text) do
            self:add(base + m:start() - 1, "INTERNAL-ID",
                string.format("internal identifier %s; state the reasoning instead", m:group(0)))
        end
    end
    if pre > 0 or code > 0 then
        for m in TAM_WORD:finditer(text) do
            local word = m:group(1)
            if word ~= "command" and not self.subcommands[word] then
                self:add(base + m:start() - 1, "SUBCOMMAND",
                    string.format("tam %s is not a tam subcommand", word))
            end
        end
        for m in INSTALL_WORD:finditer(text) do
            local word = m:group(1)
            if word:sub(1, 1) ~= "-" and not self.verbs[word] then
                self:add(base + m:start() - 1, "INSTALL-VERB",
                    string.format("tam install %s is not an install verb", word))
            end
        end
    end
end

function Page:close_block(block)
    local stubs = block[2]
    local pieces = block[3]
    if #stubs > 0 and not STUB_HINT:search(table.concat(pieces)) then
        for i = 1, #stubs do
            self:add(stubs[i][1], "STUB",
                string.format("tam install %s is not implemented; mark it planned", stubs[i][2]))
        end
    end
end

function Page:check_self_links()
    -- SELF-LINK: a page never links to itself. Root-relative hrefs resolve
    -- from the Guide root; compare them with this page's corpus path.
    local self_path = self.rel
    local prefix = "knowledge/"
    if self_path:sub(1, #prefix) == prefix then
        self_path = self_path:sub(#prefix + 1)
    end
    for m in ANCHOR:finditer(self.text) do
        local href = HREF:search(m:group(1) or "")
        if href then
            local target = M.normalize_href(href:group(1))
            if target ~= "" and target == self_path then
                self:add(m:start(), "SELF-LINK",
                    "link points at this page; link elsewhere or write plain text")
            end
        end
    end
end

function Page:check_quiz_italics()
    -- QUIZ-STYLE: the visible question of an expandable answer is italic, so
    -- a folded question stands apart from body text at every reading level.
    local found = M.quiz_style_findings(self.text)
    for i = 1, #found do
        self:add(found[i][1], "QUIZ-STYLE", found[i][2])
    end
end

function M.quiz_style_findings(text)
    local out = {}
    for m in DETAILS_START:finditer(text) do
        local class_m = CLASS_ATTR:search(m:group(1) or "")
        local is_quiz = false
        if class_m then
            for tok in class_m:group(1):gmatch("%S+") do
                if tok == "q" then is_quiz = true; break end
            end
        end
        if is_quiz then
            local summary = SUMMARY:search(text, m:finish(0) + 1)
            if summary then
                local inner = trim(summary:group(1))
                if inner ~= "" and not QUIZ_ITALIC:match(inner) then
                    out[#out + 1] = {
                        summary:start(),
                        "quiz question must be italicized: <summary><i>question?</i></summary>",
                    }
                end
            end
        end
    end
    return out
end

function Page:check_glossary_title()
    -- GLOSSARY-TITLE: a whole-acronym glossary title must read
    -- "ACRONYM (Meaning)" unless tools/glossary-title-allowlist.tsv
    -- records it as a product, format or standard name.
    local parts = {}
    for seg in self.rel:gmatch("[^/]+") do parts[#parts + 1] = seg end
    if #parts < 3 or parts[2] ~= "glossary" or parts[#parts] == "index.html" then
        return
    end
    local match = TITLE:search(self.text)
    if not match then return end
    local title = trim(html.unescape(match:group(1)))
    if BARE_ACRONYM_TITLE:match(title) and not self.title_allowlist[title] then
        self:add(match:start(), "GLOSSARY-TITLE",
            string.format('bare acronym title "%s"; write "ACRONYM (Meaning)" or allowlist it in tools/glossary-title-allowlist.tsv', title))
    end
end

function Page:check_first_mentions()
    -- FIRST-MENTION: each curated term's first prose mention on a
    -- content page must link to its glossary page. Glossary,
    -- bibliography and hub pages are not content pages.
    if next(self.first_mentions) == nil then return end
    local parts = {}
    for seg in self.rel:gmatch("[^/]+") do
        parts[#parts + 1] = seg
        if seg == "glossary" or seg == "bibliography" then return end
    end
    if parts[#parts] == "index.html" then return end

    local blanked = FIRST_MENTION_SKIP:sub(blank_keep_newlines, self.text)
    local links = {}
    for match in ANCHOR:finditer(blanked) do
        local href = HREF:search(match:group(1) or "")
        if href then
            local s, e = match:span(0)
            links[#links + 1] = { s, e, href:group(1) }
        end
    end
    local prose = TAG:sub(blank_keep_newlines, blanked)
    for term, target in pairs(self.first_mentions) do
        -- A target declared in the other volume's manifest is absent from a
        -- single-volume build, where its link is projected to plain text.
        local foreign = self.cross_volume and self.cross_volume[target]
            and (not self.available or not self.available[target])
        if not foreign then
            local pos = M.first_mention_pos(prose, term)
            if pos >= 0 then
                local linked = false
                for i = 1, #links do
                    if links[i][1] <= pos and pos <= links[i][2] and M.normalize_href(links[i][3]) == target then
                        linked = true
                        break
                    end
                end
                if not linked then
                    local list = self.first_mention_file and self.first_mention_file[term]
                        or "tools/first-mention-terms.tsv"
                    self:add(pos, "FIRST-MENTION",
                        string.format('first "%s" mention must link to %s; see %s', term, target, list))
                end
            end
        end
    end
end

M.Page = Page

function M.check_page(rel, text, rules, available)
    return Page.new(rel, text, rules, available):check()
end

-- Main CLI ------------------------------------------------------------------

local function print_usage(stream)
    stream:write("usage: lint-corpus.lua [-h] [--root DIR] [--review] [pages ...]\n\n")
    stream:write("Check the knowledge corpus for defects a script can catch.\n")
    stream:write("--review also checks the extended first-mention list\n")
    stream:write("(tools/first-mention-terms-extended.tsv) for a full-corpus review.\n")
end

local function is_subpath(path, parent)
    local ap = posix.abspath(path)
    local ab = posix.abspath(parent)
    if ab:sub(-1) ~= "/" then ab = ab .. "/" end
    return ap:sub(1, #ab) == ab
end

function M.main(argv)
    local ok_cli, opts = pcall(cli.parse, argv or {}, {
        flags = { help = true, review = true },
        options = { root = true },
        shorts = { h = "help" },
    })
    if not ok_cli then
        io.stderr:write("lint-corpus: " .. tostring(opts) .. "\n")
        return 2
    end
    if opts.help then
        print_usage(io.stdout)
        return 0
    end

    local root = opts.root and posix.abspath(opts.root) or posix.dirname(posix.abspath(DIR))
    local ok_rules, rules = pcall(M.load_rules, root)
    if not ok_rules then
        local msg = type(rules) == "table" and rules._source_error and rules.message or tostring(rules)
        io.stderr:write("lint-corpus: " .. msg .. "\n")
        return 2
    end
    if opts.review then
        -- Review mode: the long list is the daily short list plus the
        -- review-only extended list. The short list wins on conflict.
        for term, page in pairs(rules.first_mentions_extended or {}) do
            if rules.first_mentions[term] == nil then
                rules.first_mentions[term] = page
            end
        end
    end

    local knowledge = posix.join(root, "knowledge")
    if not posix.is_dir(knowledge) then
        io.stderr:write("lint-corpus: knowledge/: no corpus directory\n")
        return 2
    end

    local available = {}
    local walked = posix.walk_files(knowledge)
    for i = 1, #walked do
        if walked[i].path:sub(-5) == ".html" then
            available[posix.relpath(walked[i].path, knowledge)] = true
        end
    end

    local target_paths = {}
    if #opts.positional > 0 then
        for i = 1, #opts.positional do
            local p = opts.positional[i]
            local resolved = p:sub(1, 1) == "/" and p or posix.join(root, p)
            if not posix.is_file(resolved) then
                io.stderr:write(string.format("lint-corpus: %s: file not found\n", p))
                return 2
            end
            target_paths[#target_paths + 1] = resolved
        end
    else
        for rel in pairs(available) do
            target_paths[#target_paths + 1] = posix.join(knowledge, rel)
        end
        table.sort(target_paths)
    end

    local findings = {}
    for i = 1, #target_paths do
        local path = target_paths[i]
        local rel
        if is_subpath(path, knowledge) then
            rel = "knowledge/" .. posix.relpath(path, knowledge)
        else
            rel = path
        end
        local text = posix.read_file(path) or ""
        local page_findings = Page.new(rel, text, rules, available):check()
        for j = 1, #page_findings do
            findings[#findings + 1] = page_findings[j]
        end
    end

    -- Deduplicate and sort by (rel, line, rule, message)
    local seen = {}
    local unique = {}
    for i = 1, #findings do
        local f = findings[i]
        local key = f[1] .. "\0" .. tostring(f[2]) .. "\0" .. f[3] .. "\0" .. f[4]
        if not seen[key] then
            seen[key] = true
            unique[#unique + 1] = f
        end
    end
    table.sort(unique, function(a, b)
        if a[1] ~= b[1] then return a[1] < b[1] end
        if a[2] ~= b[2] then return a[2] < b[2] end
        if a[3] ~= b[3] then return a[3] < b[3] end
        return a[4] < b[4]
    end)

    for i = 1, #unique do
        local f = unique[i]
        io.stdout:write(string.format("%s:%d: %s: %s\n", f[1], f[2], f[3], f[4]))
    end
    return #unique > 0 and 1 or 0
end

local is_main = arg and arg[0] and arg[0]:match("lint%-corpus%.lua$")
if is_main then
    local argv = {}
    for i = 1, #arg do argv[i] = arg[i] end
    os.exit(M.main(argv))
end

return M
