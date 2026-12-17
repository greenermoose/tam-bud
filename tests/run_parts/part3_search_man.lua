-- tests/run_parts/part3_search_man.lua: Port of tests/run.sh lines 2641-3746
-- Covers folds, first-time aside, explain/whatis/levels, banner ranking,
-- search, install/grow/inspect/check, man discovery/PTY/compression/encoding/cache,
-- address loader, and tag scanner.

local ffi = require("ffi")
local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local re = require("tam.re")
local json = require("tam.json")
local gzip = require("gzip")

pcall(ffi.cdef, "uid_t getuid(void);")

local function strip_ansi(s)
    s = re.sub("\27\\[[0-9;?]*[A-Za-z]", "", s)
    s = re.sub("\27\\([A-Za-z0-9]", "", s)
    s = re.sub("\27\\][^\7]*\7", "", s)
    return s
end

local function index_of(haystack, needle, label)
    local pos = haystack:find(needle, 1, true)
    if not pos then
        return nil, (label or "missing") .. " " .. string.format("%q", needle)
    end
    return pos
end

local function split_lines(s)
    local lines = {}
    local pos = 1
    local len = #s
    while pos <= len do
        local nl = s:find("\n", pos, true)
        if nl then
            local line = s:sub(pos, nl - 1)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            lines[#lines + 1] = line
            pos = nl + 1
        else
            local line = s:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            lines[#lines + 1] = line
            break
        end
    end
    return lines
end

local function has_exact_line(s, target)
    for _, line in ipairs(split_lines(s)) do
        if line == target then return true end
    end
    return false
end

local function first_line(s)
    local nl = s:find("\n", 1, true)
    return nl and s:sub(1, nl - 1) or s
end

local function drop_first_lines(s, n)
    local pos = 1
    for _ = 1, n do
        local nl = s:find("\n", pos, true)
        if not nl then return "" end
        pos = nl + 1
    end
    return s:sub(pos)
end

local function find_in_path(name, path_str)
    path_str = path_str or os.getenv("PATH") or "/usr/bin:/bin"
    for dir in path_str:gmatch("[^:]+") do
        local full = dir .. "/" .. name
        if posix.is_file(full) and posix.C.access(full, 1) == 0 then
            return full
        end
    end
    return nil
end

local function encode_utf16le_with_bom(utf8_str)
    local out = { "\255\254" }
    local i, len = 1, #utf8_str
    while i <= len do
        local b = utf8_str:byte(i)
        local cp, step
        if b < 0x80 then
            cp, step = b, 1
        elseif b < 0xe0 then
            cp = bit.bor(bit.lshift(bit.band(b, 0x1f), 6), bit.band(utf8_str:byte(i + 1) or 0, 0x3f))
            step = 2
        elseif b < 0xf0 then
            cp = bit.bor(
                bit.lshift(bit.band(b, 0x0f), 12),
                bit.lshift(bit.band(utf8_str:byte(i + 1) or 0, 0x3f), 6),
                bit.band(utf8_str:byte(i + 2) or 0, 0x3f)
            )
            step = 3
        else
            cp = bit.bor(
                bit.lshift(bit.band(b, 0x07), 18),
                bit.lshift(bit.band(utf8_str:byte(i + 1) or 0, 0x3f), 12),
                bit.lshift(bit.band(utf8_str:byte(i + 2) or 0, 0x3f), 6),
                bit.band(utf8_str:byte(i + 3) or 0, 0x3f)
            )
            step = 4
        end
        if cp <= 0xffff then
            out[#out + 1] = string.char(bit.band(cp, 0xff), bit.rshift(cp, 8))
        else
            local u = cp - 0x10000
            local hi = 0xd800 + bit.rshift(u, 10)
            local lo = 0xdc00 + bit.band(u, 0x3ff)
            out[#out + 1] = string.char(
                bit.band(hi, 0xff), bit.rshift(hi, 8),
                bit.band(lo, 0xff), bit.rshift(lo, 8)
            )
        end
        i = i + step
    end
    return table.concat(out)
end

local function list_entries_mindepth(root, min_depth)
    local found = {}
    local function walk(dir, depth)
        local entries = posix.listdir(dir)
        if not entries then return end
        for _, name in ipairs(entries) do
            local full = dir .. "/" .. name
            if depth >= min_depth then
                found[#found + 1] = full
            end
            local st = posix.lstat(full)
            if st and st.is_dir and not st.is_link then
                walk(full, depth + 1)
            end
        end
    end
    walk(root, 1)
    return found
end

local function find_html_files(dir)
    local out = {}
    for _, f in ipairs(posix.walk_files(dir)) do
        if f.rel:sub(-5) == ".html" then
            out[#out + 1] = f.path
        end
    end
    table.sort(out)
    return out
end

local function split_literal(s, sep)
    local out = {}
    local pos = 1
    local slen = #sep
    while true do
        local idx = s:find(sep, pos, true)
        if not idx then
            out[#out + 1] = s:sub(pos)
            break
        end
        out[#out + 1] = s:sub(pos, idx - 1)
        pos = idx + slen
    end
    return out
end

local function parse_info(buf)
    local chunks = split_literal(buf, "\27[23;1H")
    local lines = {}
    for _, line in ipairs(chunks) do
        if line:find("|", 1, true) then
            lines[#lines + 1] = line
        end
    end
    local last = #lines > 0 and lines[#lines] or ""
    local kpos = last:find("\27[K", 1, true)
    if kpos then last = last:sub(1, kpos - 1) end
    last = re.sub("\27\\[[0-9;]*m", "", last)
    local bar = last:find("|", 1, true)
    local title = (bar and last:sub(1, bar - 1) or last):match("^%s*(.-)%s*$")

    local slines = split_literal(buf, "\27[22;1H")
    local slast = #slines > 1 and slines[#slines] or ""
    local skpos = slast:find("\27[K", 1, true)
    if skpos then slast = slast:sub(1, skpos - 1) end
    slast = re.sub("\27\\[[0-9;]*m", "", slast)
    local target = ""
    local arrow_parts = split_literal(slast, "->")
    if #arrow_parts > 1 then
        local tail = arrow_parts[#arrow_parts]
        local epos = tail:find("\27", 1, true)
        if epos then tail = tail:sub(1, epos - 1) end
        local dpos = tail:find("  ", 1, true)
        if dpos then tail = tail:sub(1, dpos - 1) end
        target = tail:match("^%s*(.-)%s*$")
    end
    return title, target
end

return function(H)
    local fixture_guide = H.root .. "/tests/fixtures/guide"
    local guide_env = H.env({ TAM_KNOWLEDGE_DIR = fixture_guide })

    local function fixture_show(args, extra_env)
        local env = extra_env and H.env(extra_env) or guide_env
        if extra_env and not extra_env.TAM_KNOWLEDGE_DIR then
            env.TAM_KNOWLEDGE_DIR = fixture_guide
        end
        local full = { "show" }
        for i = 1, #args do full[#full + 1] = args[i] end
        return H.tam(full, { env = env })
    end

    local function welcome_cmd(args)
        return H.tam(args, {
            env = H.env({
                TAM_KNOWLEDGE_DIR = fixture_guide,
                HOME = H.tmp .. "/w_home",
                XDG_STATE_HOME = H.tmp .. "/welcome_state",
            }),
        })
    end

    -- -----------------------------------------------------------------------
    -- TCK22 pipe output & W96 depth/fold/path characterization
    -- -----------------------------------------------------------------------
    do
        local function show_ok(...)
            local args = { "show", ... }
            local res = H.assert_ok(H.tam(args, { env = guide_env }), "fold show failed")
            return res.stdout
        end

        local s = show_ok("folds.html", "--pipe")
        local i_beta = index_of(s, "Question beta?")
        local i_ans = index_of(s, "Answers")
        local i_sa = index_of(s, "SECRET_ALPHA")
        local i_sb = index_of(s, "SECRET_BETA")
        if not (i_beta and i_ans and i_sa and i_sb and i_beta < i_ans and i_ans < i_sa and i_sa < i_sb) then
            H.fail("folds pipe ordering failed:\n" .. s)
        end
        H.assert_has(s, "1. Question alpha?")
        H.assert_has(s, "1. Answer")
        H.assert_has(s, "2. Model answer")
        H.assert_not_has(s, "tam:fold:")
        H.assert_not_has(s, "(Enter)")
        H.assert_eq(show_ok("folds.html"), s, "non-terminal show did not use pipe folding")

        s = show_ok("layered.html", "--pipe", "--level", "1")
        H.assert_has(s, "SHARED_CONTENT")
        H.assert_has(s, "SHARED_ITEM")
        H.assert_has(s, "SHARED_ANSWER")
        H.assert_not_has(s, "EXPERT_")
        H.assert_not_has(s, "NESTED_DIV")
        H.assert_not_has(s, "COMMENT_")
        H.assert_has(s, "2. SHARED_QUESTION")
        H.assert_has(s, "2. Answer")

        s = show_ok("layered.html", "--pipe", "--level", "3")
        for _, block in ipairs({ "ASIDE", "PARAGRAPH", "ITEM", "PRE", "QUESTION", "ANSWER", "DIV", "TABLE" }) do
            H.assert_has(s, "EXPERT_" .. block)
        end
        H.assert_has(s, "NESTED_DIV")
        H.assert_has(s, "SHARED_ANSWER")

        -- W96 characterization: depth/fold/path query param split pipeline.
        s = show_ok("folds.html?fold=1", "--pipe")
        H.assert_has(s, "SECRET_ALPHA")
        H.assert_has(s, "SECRET_BETA")

        s = show_ok("folds.html?fold=1&level=novice", "--pipe")
        H.assert_has(s, "Fold fixture")

        s = show_ok("folds.html?path=alpha", "--pipe")
        H.assert_has(s, "Fold fixture")

        H.assert_fail(
            H.tam({ "show", "folds.html?bogus=1", "--pipe" }, { env = guide_env }),
            "expected failure for unknown depth param"
        )
    end
    H.pass("folds: pipe answers collected, non-terminal show, stable IDs and block-level filtering")

    -- -----------------------------------------------------------------------
    -- First-time aside: closed label without duplicate heading, boxed when open
    -- -----------------------------------------------------------------------
    do
        local td = assert(posix.mkdtemp("tam-aside-", H.tmp))
        local gdir = td .. "/guide"
        assert(posix.copytree(fixture_guide, gdir))
        assert(posix.write_file(gdir .. "/aside.html",
            "<!doctype html><html><head><title>Aside fixture</title></head><body>\n" ..
            "<h1>Aside fixture</h1>\n" ..
            "<aside class=\"first-time\">\n" ..
            "<p>Text goes here, with one line above and below and one space padding left and right.</p>\n" ..
            "<p>Size of box depends on longest line. Long lines do word wrapping as normal.</p>\n" ..
            "</aside>\n" ..
            "</body></html>\n"
        ))
        local pty = H.pty_run({ "show", "aside.html" }, {
            rows = 24,
            cols = 95,
            env = H.env({ TAM_KNOWLEDGE_DIR = gdir, TERM = "xterm-256color" }),
        })
        local closed = strip_ansi(pty:read_available(1.0, 0.05))
        H.assert_has(closed, "[+] You may want to know... (-> to show)")
        H.assert_not_has(closed, "New to this?")
        pty:write("*")
        local opened = strip_ansi(pty:read_available(1.0, 0.05))
        H.assert_has(opened, "[-] You may want to know... (<- to hide) ----------------------------------------------+")
        H.assert_has(opened, " | Text goes here, with one line above and below and one space padding left and right. |")
        H.assert_has(opened, " | Size of box depends on longest line. Long lines do word wrapping as normal.         |")
        H.assert_has(opened, " +-------------------------------------------------------------------------------------+")
        pty:write("q")
        pty:close(2.0)
        posix.rmtree(td)
    end
    H.pass("first-time aside: single toggle label when closed and boxed layout when open")

    -- -----------------------------------------------------------------------
    -- Explain command: curated topics, bare explain, levels, errors
    -- -----------------------------------------------------------------------
    local ex_out = H.assert_ok(H.tam({ "explain", "pipelines", "--pipe" }), "explain pipelines failed").stdout
    H.assert_has(ex_out, "Connecting programs", "explain pipelines failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", ">", "--pipe" })).stdout, "terminal/shell/pipelines.html", "explain '>' failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "|", "--pipe" })).stdout, "Connecting programs", "explain '|' failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "'|'", "--pipe" })).stdout, "Connecting programs", "explain \"'|'\" failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", '"|"', "--pipe" })).stdout, "Connecting programs", "explain '\"|\"' failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "browse", "--pipe" })).stdout, "Your Tamlinux User Guide", "explain browse failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "show", "--pipe" })).stdout, "Your Tamlinux User Guide", "explain show failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "man", "--pipe" })).stdout, "Finding instructions for programs", "explain man failed")

    -- Use track curated topics.
    H.assert_has(H.assert_ok(H.tam({ "explain", "shell", "--pipe" })).stdout, "Giving your computer written instructions", "explain shell failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "jobs", "--pipe" })).stdout, "Managing running programs", "explain jobs failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "sigkill", "--pipe" })).stdout, "Managing running programs", "explain sigkill failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "filesystem", "--pipe" })).stdout, "Files and folders", "explain filesystem failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "permissions", "--pipe" })).stdout, "Who can use a file", "explain permissions failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "desktop", "--pipe" })).stdout, "The Tamlinux Desktop", "explain desktop failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "workspaces", "--pipe" })).stdout, "Organizing windows and screens", "explain workspaces failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "resources", "--pipe" })).stdout, "How your computer uses its resources", "explain resources failed")
    local ex_lua = H.assert_ok(H.tam({ "explain", "lua", "--pipe" })).stdout
    H.assert_has(ex_lua, "Lua: a language for giving programs instructions", "explain lua failed")
    H.assert_has(ex_lua, "Levels: novice", "explain lua missing levels line")

    -- Maintain track curated topics.
    H.assert_has(H.assert_ok(H.tam({ "explain", "maintain", "--pipe" })).stdout, "System Maintenance and Reliability", "explain maintain failed")
    local ex_upd = H.assert_ok(H.tam({ "explain", "updates", "--pipe" })).stdout
    if H.trim(ex_upd) == "" then H.fail("explain updates produced no output") end
    H.assert_has(H.assert_ok(H.tam({ "explain", "rollback", "--pipe" })).stdout, "Returning to an earlier working state", "explain rollback failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "logs", "--pipe" })).stdout, "Reading messages about what happened", "explain logs failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "power", "--pipe" })).stdout, "When your computer rests or sleeps", "explain power failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "recovery", "--pipe" })).stdout, "Emergency Disaster Recovery", "explain recovery failed")

    -- Improve track curated topics.
    H.assert_has(H.assert_ok(H.tam({ "explain", "improve", "--pipe" })).stdout, "Developing Tamlinux", "explain improve failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "efficiency", "--pipe" })).stdout, "How software can wait for work efficiently", "explain efficiency failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "zram", "--pipe" })).stdout, "Making better use of working memory", "explain zram failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "terminal", "--pipe" })).stdout, "A comfortable place to type and edit text", "explain terminal failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "scripting", "--pipe" })).stdout, "Writing instructions your computer can repeat", "explain scripting failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "toolchains", "--pipe" })).stdout, "Tools for building programs", "explain toolchains failed")
    H.assert_has(H.assert_ok(H.tam({ "explain", "ai-performance", "--pipe" })).stdout, "The speed and energy use of AI on your computer", "explain ai-performance failed")

    -- Explain with - reads topic from stdin.
    local ex_stdin = H.assert_ok(H.tam({ "explain", "-", "--pipe" }, { stdin = "jobs\n" })).stdout
    H.assert_has(ex_stdin, "Managing running programs", "explain - failed to read topic from stdin")

    -- Explain usage synopsis (<= 15 lines) and exit 0.
    local ex_help = H.assert_ok(H.tam({ "explain", "--help" })).stdout
    if H.line_count(ex_help) > 15 then H.fail("explain --help exceeds 15 lines") end
    H.assert_has(ex_help, "tam explain topics", "explain --help missing topics pointer")
    H.assert_has(ex_help, "tam explain TOPIC", "explain --help missing usage")
    H.assert_has(ex_help, "tam show", "explain --help missing show pointer")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "help" })).stdout, ex_help, "explain help differs from explain --help")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "-h" })).stdout, ex_help, "explain -h differs from explain --help")

    -- Bare explain displays dynamic topic keywords catalog.
    local ex_kw = H.assert_ok(H.tam({ "explain", "--pipe" })).stdout
    H.assert_has(ex_kw, "Guide Search", "bare explain missing search entrance")
    H.assert_has(ex_kw, "All pages A", "bare explain missing secondary catalog")
    H.assert_has(ex_kw, "tam", "bare explain missing tam topic keyword")
    H.assert_has(ex_kw, "Search for a word", "bare explain missing search action")

    -- tam explain TOPIC displays a Topic Guide.
    local ex_tg_tam = H.assert_ok(H.tam({ "explain", "tam", "--pipe" })).stdout
    H.assert_has(ex_tg_tam, "Topic Guide: tam", "explain tam missing Topic Guide header")
    H.assert_has(ex_tg_tam, "The tam Command", "explain tam missing The tam Command page")
    H.assert_has(ex_tg_tam, "tamlinux/development/tam.html", "explain tam missing tamlinux/development/tam.html link")

    -- tam show tam directly displays the dedicated tam page.
    local sh_tam = H.assert_ok(H.tam({ "show", "tam", "--pipe" })).stdout
    H.assert_has(sh_tam, "The tam Command", "tam show tam missing heading")
    H.assert_re(sh_tam, "C17", "tam show tam missing C17 language", re.I)
    H.assert_re(sh_tam, "Make(file)? targets?", "tam show tam missing Make targets")
    H.assert_has(sh_tam, "libtam", "tam show tam missing libtam")
    H.assert_re(sh_tam, "develop -> test -> run -> release", "tam show tam missing release cycle", re.I)

    -- tam explain topics lists available topics and exits 0.
    local ex_topics = H.assert_ok(H.tam({ "explain", "topics", "--pipe" })).stdout
    H.assert_has(ex_topics, "Topics A to Z:", "explain topics missing heading")
    for _, tok in ipairs({
        "install", "shell", "pipelines", "jobs", "filesystem", "permissions",
        "desktop", "workspaces", "resources", "man", "guide", "  lua ",
    }) do
        H.assert_has(ex_topics, tok, "explain topics missing " .. H.trim(tok))
    end

    -- tam explain topics --terse emits one topic slug per line.
    local ex_terse = H.assert_ok(H.tam({ "explain", "topics", "--terse" })).stdout
    if not has_exact_line(ex_terse, "pipelines") then H.fail("terse topics missing pipelines") end
    if not has_exact_line(ex_terse, "jobs") then H.fail("terse topics missing jobs") end
    H.assert_not_has(ex_terse, " ", "terse output contains spaces")

    -- tam explain topics --verbose emits detailed metadata and keyword arrays.
    local ex_verbose = H.assert_ok(H.tam({ "explain", "topics", "--verbose" })).stdout
    H.assert_has(ex_verbose, "Keywords:", "verbose topics missing Keywords")
    H.assert_has(ex_verbose, "Path:", "verbose topics missing Path")
    H.assert_has(ex_verbose, "Title:", "verbose topics missing Title")
    H.assert_re(ex_verbose, "Revision: +Rev [1-9][0-9]* Last updated [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}",
        "verbose topics missing Revision line")

    -- tam explain topics lists all topics; levels apply to pages, not topics.
    local ex_expert_terse = H.assert_ok(H.tam({ "explain", "topics", "--level", "expert", "--terse" })).stdout
    if not has_exact_line(ex_expert_terse, "pipelines") then H.fail("expert terse missing pipelines") end
    if not has_exact_line(ex_expert_terse, "jobs") then H.fail("expert terse missing jobs") end

    -- Multi-word explain resolves via search fallback path.
    local ex_multi = H.assert_ok(H.tam({ "explain", "cpu", "load", "--pipe" })).stdout
    H.assert_has(ex_multi, "systems/maintenance/resources.html", "explain cpu load failed")

    -- Topic guide depth ladder: tam explain --level LEVEL TOPIC.
    local ex_tg_lvl_b = H.assert_ok(H.tam({ "explain", "--level", "novice", "pipelines", "--pipe" })).stdout
    H.assert_has(ex_tg_lvl_b, "Topic Guide: pipelines (novice Level)", "explain --level novice pipelines failed")
    H.assert_has(ex_tg_lvl_b, "terminal/shell/pipelines.html?level=novice", "explain --level novice missing link target")

    -- Unmatched topic: clear diagnostic and reference to show.
    local miss_res = H.assert_fail(H.tam({ "explain", "no_such_topic" }, { merge_stderr = true }), "unmatched topic exited 0")
    H.assert_has(miss_res.stdout, "no topic found for 'no_such_topic'", "missing clear miss diagnostic")
    H.assert_has(miss_res.stdout, "tam show", "miss diagnostic does not point to tam show")

    -- Safe input handling: arbitrary shell strings are treated strictly as data.
    local shell_res = H.assert_fail(
        H.tam({ "explain", "cat foo | grep bar; rm -rf /" }, { merge_stderr = true }),
        "shell string topic unexpectedly exited 0"
    )
    H.assert_has(shell_res.stdout, "no topic found for 'cat foo | grep bar; rm -rf /'",
        "shell metacharacters not treated as plain query data")

    -- Content-depth ladder on direct show: tam show --level LEVEL PAGE.
    local sh_lvl_b = H.assert_ok(fixture_show({ "--level", "novice", "pipelines", "--pipe" })).stdout
    H.assert_re(sh_lvl_b, "^Novice", "show --level novice pipelines failed", re.M)
    H.assert_has(sh_lvl_b, "Use a pipe to count lines", "show --level novice missing fixture content")
    if re.search("^Expert", sh_lvl_b, re.M) then H.fail("novice level contains expert section") end
    H.assert_re(sh_lvl_b, "^ +Showing novice text$", "novice level missing novice show notice", re.M)
    H.assert_re(sh_lvl_b, "^ +Hiding expert text$", "novice level missing hidden-section marker", re.M)
    H.assert_re(sh_lvl_b, "^ +Hiding learner text$", "novice level missing learner hidden-section marker", re.M)

    local sh_lvl_i = H.assert_ok(fixture_show({ "--level", "learner", "pipelines", "--pipe" })).stdout
    H.assert_re(sh_lvl_i, "^Learner", "show --level learner pipelines failed", re.M)
    H.assert_has(sh_lvl_i, "Redirection of standard error", "show --level learner missing fixture content")
    if re.search("^Novice", sh_lvl_i, re.M) then H.fail("learner level contains novice section") end
    H.assert_re(sh_lvl_i, "^ +Hiding novice text$", "learner level missing novice hidden-section marker", re.M)
    H.assert_re(sh_lvl_i, "^ +Showing learner text$", "learner level missing learner show notice", re.M)
    H.assert_re(sh_lvl_i, "^ +Hiding expert text$", "learner level missing expert hidden-section marker", re.M)

    local sh_lvl_e = H.assert_ok(fixture_show({ "--level", "expert", "pipelines", "--pipe" })).stdout
    H.assert_re(sh_lvl_e, "^Expert", "show --level expert pipelines failed", re.M)
    H.assert_has(sh_lvl_e, "Every redirection is applied", "show --level expert missing fixture content")
    if re.search("^Novice", sh_lvl_e, re.M) then H.fail("expert level contains novice section") end
    H.assert_re(sh_lvl_e, "^ +Hiding novice text$", "expert level missing novice hidden-section marker", re.M)
    H.assert_re(sh_lvl_e, "^ +Hiding learner text$", "expert level missing learner hidden-section marker", re.M)
    H.assert_re(sh_lvl_e, "^ +Showing expert text$", "expert level missing expert show notice", re.M)

    -- A page without the requested level opens under its level line, exit 0.
    local sh_banner = H.assert_ok(
        fixture_show({ "--level", "2", "welcome", "--pipe" }),
        "show --level 2 on a single-level page failed"
    ).stdout
    H.assert_re(sh_banner, "^ +Showing learner text$", "single-level page missing its right-aligned level line", re.M)
    H.assert_has(sh_banner, "Fixture Welcome", "level-line page lost its content")
    H.assert_not_has(sh_banner, "See also ->", "level line without relatives at the level must not show relatives")

    local sh_sib = H.assert_ok(
        fixture_show({ "--level", "3", "learn/index", "--pipe" }),
        "show --level 3 on the learning hub failed"
    ).stdout
    H.assert_has(sh_sib, "See also -> Fixture pipelines", "relatives line did not link a sibling at the level")
    for _, line in ipairs(split_lines(sh_sib)) do
        if line:find("See also ->", 1, true) and line:find("Welcome", 1, true) then
            H.fail("relatives line linked a child without the level")
        end
    end

    -- Exercise the ranking contract independently of live page titles and tracks.
    do
        local corpus = H.tmp .. "/banner-ranking"
        posix.rmtree(corpus)
        assert(posix.makedirs(corpus))
        assert(posix.write_file(corpus .. "/index.html",
            '<html><head><meta name="level" content="novice"></head>' ..
            '<body><h1>Banner fixture</h1><section data-level="novice">' ..
            '<h2>Novice</h2><p>Read this page.</p></section></body></html>'
        ))
        local header = "topic\tpath\ttitle\tsummary\tkeywords\tlevel\ttrack\tprereqs\trev\tupdated\n"

        local function entry(topic, title, parent, prereqs, level, track)
            local path = (topic == "current") and "index.html" or (topic .. ".html")
            return {
                row = { topic, path, title, "Summary", topic, level or "learner", track or "other", prereqs or "", "1", "2026-10-21 06:00" },
                parent = parent,
            }
        end

        local current = entry("current", "Current", "parent.html", "shell, pipes", "novice", "use")
        local parent = entry("parent", "Parent", "root.html", "shell, pipes", "learner", "use")
        local sibling = entry("sibling", "Sibling", "parent.html", "shell, pipes", "learner", "use")
        local child = entry("child", "Child", "index.html")
        local unrelated = entry("unrelated", "Unrelated", "elsewhere.html", "shell, pipes", "learner", "use")
        local wrong_level = entry("wrong-level", "Wrong level", "index.html", "", "expert")

        local function banner(entries, use_parents)
            if use_parents == nil then use_parents = true end
            local rows = { current, unrelated, wrong_level }
            for i = 1, #entries do rows[#rows + 1] = entries[i] end

            local tsv = { header }
            local ptsv = { "path\tparent\n" }
            for _, item in ipairs(rows) do
                tsv[#tsv + 1] = table.concat(item.row, "\t") .. "\n"
                ptsv[#ptsv + 1] = item.row[2] .. "\t" .. item.parent .. "\n"
            end
            assert(posix.write_file(corpus .. "/index.tsv", table.concat(tsv)))
            local sidecar = corpus .. "/index.parents.tsv"
            if use_parents then
                assert(posix.write_file(sidecar, table.concat(ptsv)))
            else
                posix.unlink(sidecar)
            end
            local res = H.assert_ok(
                H.tam({ "show", "--level", "2", "current", "--pipe" }, { env = H.env({ TAM_KNOWLEDGE_DIR = corpus }) }),
                "banner parent ranking failed"
            )
            for _, line in ipairs(split_lines(res.stdout)) do
                local trimmed = H.trim(line)
                if trimmed:sub(1, 11) == "See also ->" then
                    return trimmed
                end
            end
            return nil
        end

        H.assert_eq(banner({ parent, sibling, child }), "See also -> Child | Sibling | Parent", "banner parent ranking failed")
        H.assert_eq(banner({ parent, sibling }), "See also -> Sibling | Parent", "banner parent ranking failed")
        H.assert_eq(banner({ parent }), "See also -> Parent", "banner parent ranking failed")
        local children = {
            entry("zulu", "Zulu", "index.html", "shell"),
            entry("alpha", "Alpha", "index.html"),
            entry("beta", "Beta", "index.html", "shell"),
            entry("delta", "Delta", "index.html", "shell, pipes"),
        }
        H.assert_eq(
            banner({ parent, sibling, children[1], children[2], children[3], children[4] }),
            "See also -> Delta | Beta | Zulu",
            "banner parent ranking failed"
        )
        H.assert_eq(banner({}), nil, "banner parent ranking failed")
        H.assert_eq(banner({ parent, sibling, child }, false), nil, "banner parent ranking failed")
    end
    H.pass("level-line relatives: children, siblings, parent, tie breaks, cap and fallback")

    -- Piped output ignores the saved lens.
    assert(posix.makedirs(H.tmp .. "/pipe-lens/tamlinux/tam"))
    assert(posix.write_file(H.tmp .. "/pipe-lens/tamlinux/tam/level", "expert\n"))
    local sh_lvl_all = H.assert_ok(fixture_show({ "pipelines", "--pipe" })).stdout
    local sh_pipe_lens = H.assert_ok(fixture_show({ "pipelines", "--pipe" }, { XDG_STATE_HOME = H.tmp .. "/pipe-lens" })).stdout
    H.assert_eq(sh_pipe_lens, sh_lvl_all, "piped output followed the saved lens")

    -- Numeric and 'all' level synonyms.
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "1", "pipelines", "--pipe" })).stdout, sh_lvl_b, "show --level 1 differs from novice")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "novice", "pipelines", "--pipe" })).stdout, sh_lvl_b, "show --level novice differs from novice")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "2", "pipelines", "--pipe" })).stdout, sh_lvl_i, "show --level 2 differs from learner")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "learner", "pipelines", "--pipe" })).stdout, sh_lvl_i, "show --level learner differs from learner")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "3", "pipelines", "--pipe" })).stdout, sh_lvl_e, "show --level 3 differs from expert")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "expert", "pipelines", "--pipe" })).stdout, sh_lvl_e, "show --level expert differs from 3")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "0", "pipelines", "--pipe" })).stdout, sh_lvl_all, "show --level 0 differs from all levels")
    H.assert_eq(H.assert_ok(fixture_show({ "--level", "all", "pipelines", "--pipe" })).stdout, sh_lvl_all, "show --level all differs from all levels")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=1", "--pipe" })).stdout, sh_lvl_b, "show pipelines?level=1 differs from novice")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=novice", "--pipe" })).stdout, sh_lvl_b, "show pipelines?level=novice differs from novice")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=2", "--pipe" })).stdout, sh_lvl_i, "show pipelines?level=2 differs from learner")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=learner", "--pipe" })).stdout, sh_lvl_i, "show pipelines?level=learner differs from learner")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=3", "--pipe" })).stdout, sh_lvl_e, "show pipelines?level=3 differs from expert")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=0", "--pipe" })).stdout, sh_lvl_all, "show pipelines?level=0 differs from all levels")
    H.assert_eq(H.assert_ok(fixture_show({ "pipelines?level=all", "--pipe" })).stdout, sh_lvl_all, "show pipelines?level=all differs from all levels")

    H.assert_eq(H.assert_ok(H.tam({ "explain", "--level", "1", "pipelines", "--pipe" })).stdout, ex_tg_lvl_b, "explain --level 1 pipelines differs from novice")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "--level", "0", "pipelines", "--pipe" })).stdout, ex_out, "explain --level 0 pipelines differs from all levels")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "--level", "all", "pipelines", "--pipe" })).stdout, ex_out, "explain --level all pipelines differs from all levels")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "topics", "--level", "3", "--terse" })).stdout, ex_expert_terse, "explain topics --level 3 --terse differs from expert")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "topics", "--level", "0", "--terse" })).stdout, ex_terse, "explain topics --level 0 --terse differs from all levels")
    H.assert_eq(H.assert_ok(H.tam({ "explain", "topics", "--level", "all", "--terse" })).stdout, ex_terse, "explain topics --level all --terse differs from all levels")

    -- A selected lens still opens the shared search entrance.
    local ex_cat_expert = H.assert_ok(H.tam({ "explain", "--level", "expert" })).stdout
    H.assert_has(ex_cat_expert, "Guide Search", "expert search entrance missing heading")
    H.assert_has(ex_cat_expert, "Search for a word", "expert search entrance missing action")

    -- Invalid level argument produces non-zero exit with diagnostic.
    local bad_lvl = H.assert_fail(H.tam({ "explain", "--level", "invalid", "pipelines" }, { merge_stderr = true }),
        "explain --level invalid exited 0")
    H.assert_has(bad_lvl.stdout, "unknown level 'invalid'", "missing unknown level message")

    -- A topic lacking the requested level lists every level under its level line.
    local ex_no_exp = H.assert_ok(welcome_cmd({ "explain", "--level", "expert", "welcome", "--pipe" }),
        "explain --level expert welcome failed").stdout
    H.assert_has(ex_no_exp, "Showing expert text", "missing topic level line")

    H.pass("explain resolves curated topics, handles misses, and treats shell strings as data")

    -- -----------------------------------------------------------------------
    -- whatis subcommand: exact synonym for explain
    -- -----------------------------------------------------------------------
    H.assert_eq(H.assert_ok(H.tam({ "whatis", "pipelines", "--pipe" })).stdout, ex_out,
        "whatis pipelines differs from explain pipelines")
    H.assert_eq(H.assert_ok(H.tam({ "whatis", "--level", "novice", "pipelines", "--pipe" })).stdout, ex_tg_lvl_b,
        "whatis --level novice pipelines differs from explain")
    H.assert_eq(H.assert_ok(H.tam({ "whatis", "topics", "--pipe" })).stdout, ex_topics,
        "whatis topics differs from explain topics")
    local w_miss = H.assert_fail(H.tam({ "whatis", "no_such_topic" }, { merge_stderr = true }),
        "whatis unmatched topic exited 0")
    H.assert_has(w_miss.stdout, "no topic found for 'no_such_topic'", "whatis missing miss message")
    H.pass("whatis subcommand operates as an exact synonym for explain")

    -- -----------------------------------------------------------------------
    -- Search command: ranked search, json output, canonical queries, miss banner
    -- -----------------------------------------------------------------------
    H.assert_ok(H.tam({ "search" }), "bare search failed")
    H.assert_has(H.assert_ok(H.tam({ "search", "--help" })).stdout, "Usage:", "search --help missing usage")

    -- Lookup and search must agree even when an earlier page shares the keyword.
    do
        local path = "learn/glossary/volt.html"
        for _, query in ipairs({ "VOLT", "potential difference", ' " volt " ' }) do
            local sh = H.assert_ok(H.tam({ "show", query, "--pipe" }, { env = guide_env })).stdout
            H.assert_has(sh, "Fixture volt definition.")

            local topic = H.assert_ok(H.tam({ "whatis", query, "--pipe" }, { env = guide_env })).stdout
            local i_volt = index_of(topic, path)
            local i_arg = index_of(topic, "learn/glossary/argument.html")
            if not (i_volt and i_arg and i_volt < i_arg) then
                H.fail("whatis ranking failed for " .. query .. ":\n" .. topic)
            end

            local result = H.assert_ok(H.tam({ "search", query, "--pipe" }, { env = guide_env })).stdout
            local rlines = split_lines(result)
            local first = rlines[4] or ""
            H.assert_has(first, path, "search first hit mismatch for " .. query)

            local hits = json.decode(H.assert_ok(H.tam({ "search", "--json", query }, { env = guide_env })).stdout)
            if not (hits[1] and hits[1].page == path and (hits[1].summary or ""):find('"volt"', 1, true)) then
                H.fail("search --json mismatch for " .. query)
            end
        end

        local choices = H.assert_ok(H.tam({ "show", "--level", "novice", "electric concept", "--pipe" }, { env = guide_env })).stdout
        H.assert_has(choices, "Topic Guide: electric concept (novice Level)")
        H.assert_has(choices, path .. "?level=novice")
        H.assert_has(choices, "learn/glossary/argument.html")

        H.assert_has(
            H.assert_ok(H.tam({ "show", "voltage-unit", "--pipe" }, { env = guide_env })).stdout,
            "Fixture volt definition."
        )

        local guide = H.assert_ok(H.tam({ "show", "tam:search?query=pipelines", "--pipe" }, { env = guide_env })).stdout
        local i_p = index_of(guide, "Fixture pipelines")
        local i_a = index_of(guide, "Fixture Argument")
        if not (i_p and i_a and i_p < i_a) then
            H.fail("reference result did not rank above glossary group:\n" .. guide)
        end

        H.assert_eq(H.tam({ "search", "volt unmatchableword", "--pipe" }, { env = guide_env }).code, 1)
        H.assert_eq(H.tam({ "whatis", "volt unmatchableword", "--pipe" }, { env = guide_env }).code, 1)
    end
    H.pass("lookup and search rank canonical names above shared keywords")

    -- Canonical query: "change file owner" -> permissions page.
    local s_owner = H.assert_ok(H.tam({ "search", "change file owner" })).stdout
    H.assert_has(s_owner, "permissions", "search 'change file owner' missing permissions topic")
    H.assert_has(s_owner, "security/permissions.html", "search 'change file owner' missing permissions page")
    H.assert_has(s_owner, "Levels:", "search missing Levels indicator")
    H.assert_not_has(s_owner, "Depth", "search still says Depth")
    H.assert_has(s_owner, "track: security", "search missing track indicator")

    -- JSON output.
    local s_json = H.assert_ok(H.tam({ "search", "--json", "change file owner" })).stdout
    H.assert_has(s_json, '"topic": "permissions"', "search --json missing topic field")
    H.assert_has(s_json, '"page": "security/permissions.html"', "search --json missing page field")
    H.assert_has(s_json, '"levels":', "search --json missing levels field")
    H.assert_has(s_json, '"track": "security"', "search --json missing track field")

    -- Piped plain text has no escapes.
    local s_pipe = H.assert_ok(H.tam({ "search", "--pipe", "change file owner" })).stdout
    H.assert_not_has(s_pipe, "\27", "search piped output contains escape sequences")

    -- Derived search projection: body terms, boost order, exclusions and CLI tokens.
    do
        local search_env = H.env({ TAM_KNOWLEDGE_DIR = H.here .. "/fixtures/search" })
        local function search_pages(...)
            local argv = { "search", "--json", "--pipe", ... }
            local res = H.assert_ok(H.tam(argv, { env = search_env }))
            local hits = json.decode(res.stdout)
            local out = {}
            for i = 1, #hits do out[i] = hits[i].page end
            return out
        end

        local function eq_list(a, b, label)
            if #a ~= #b then H.fail(label .. ": length " .. #a .. " ~= " .. #b) end
            for i = 1, #a do
                if a[i] ~= b[i] then
                    H.fail(label .. ": index " .. i .. " got " .. tostring(a[i]) .. " expected " .. tostring(b[i]))
                end
            end
        end

        eq_list(search_pages("quarkbody"), { "plain.html" }, "quarkbody")
        local ranked = search_pages("quarkboost")
        eq_list({ ranked[1], ranked[2] }, { "boosted.html", "plain.html" }, "quarkboost")
        eq_list(search_pages("quarkhide"), { "plain.html" }, "quarkhide")
        eq_list(search_pages("--", "--pipe"), { "flags.html" }, "--pipe")
        eq_list(search_pages("--", "-h"), { "flags.html" }, "-h")
        eq_list(search_pages("shell.novice"), { "ids.html" }, "shell.novice")
        eq_list(search_pages("0.71.0"), { "version.html" }, "0.71.0")
        eq_list(search_pages("limine-snapper-sync"), { "hyphen.html" }, "limine-snapper-sync")
    end
    H.pass("search uses derived terms, boost, exclusions and CLI-aware tokens")

    -- Canonical queries from research/prototype.
    for _, pair in ipairs({
        { "pipe output to grep", "pipelines" },
        { "redirect stderr", "pipelines" },
        { "background a process", "jobs" },
        { "what is /etc", "filesystem" },
        { "check disk space", "resources" },
        { "multi monitor", "workspaces" },
        { "man pages", "man" },
        { "sway", "desktop/session/compositors.html" },
        { "runit", "systems/init.html" },
        { "carried patch", "tamlinux/development/patches.html" },
        { "lua", "programming/lua.html" },
    }) do
        local out = H.assert_ok(H.tam({ "search", pair[1] }), "search '" .. pair[1] .. "' failed").stdout
        H.assert_has(out, pair[2], "search '" .. pair[1] .. "' failed")
    end

    -- Out-of-corpus query produces clear miss banner and exits 1 (no auto-redirect).
    local cron_res = H.assert_fail(H.tam({ "search", "cron" }, { merge_stderr = true }),
        "search cron unexpectedly exited 0")
    H.assert_has(cron_res.stdout, "no topic found for 'cron'", "search cron missing clear miss message")
    H.assert_has(cron_res.stdout, "Top candidates:", "search cron missing candidate banner")
    H.assert_has(cron_res.stdout, "tam show", "search cron missing tam show pointer")

    -- Bounded did-you-mean for typo.
    local typo_res = H.tam({ "search", "permisions" }, { merge_stderr = true })
    H.assert_re(typo_res.stdout, "Did you mean", "search typo missing Did you mean", re.I)

    H.pass("search subcommand, corpus index retrieval, json output, and canonical query set")

    -- -----------------------------------------------------------------------
    -- Install, grow, inspect, and check commands
    -- -----------------------------------------------------------------------
    local inst_bare = H.assert_ok(H.tam({ "install" })).stdout
    H.assert_has(inst_bare, "Usage:", "bare install missing usage")
    H.assert_has(inst_bare, "tam install build", "bare install missing grow/install commands")

    local grow_help = H.assert_ok(H.tam({ "grow", "--help" })).stdout
    H.assert_has(grow_help, "Usage: tam grow", "grow --help missing usage")
    H.assert_has(grow_help, "--cultivar", "grow --help missing --cultivar")

    local inst_help = H.assert_ok(H.tam({ "install", "--help" })).stdout
    H.assert_has(inst_help, "Usage:", "install --help missing usage")
    local inst_help2 = H.assert_ok(H.tam({ "install", "help" })).stdout
    H.assert_has(inst_help2, "Usage:", "install help missing usage")
    H.assert_eq(inst_help2, inst_help, "install help differs from install --help")

    -- Retired subcommand under install reports usage error.
    local ret_res = H.assert_fail(H.tam({ "install", "inspect" }, { merge_stderr = true }), "install inspect exited 0")
    H.assert_has(ret_res.stdout, "unrecognized argument 'inspect'", "install inspect missing retirement error")

    -- Inspect subcommand: reports host facts, capabilities, profiles, and findings.
    local ins_out = H.assert_ok(H.tam({ "inspect" })).stdout
    for _, field in ipairs({
        "Host Information:", "Operating system:", "Architecture:", "Kernel release:",
        "Installation Capabilities:", "Init system:", "Package tools:", "Privilege tool:",
        "Root filesystem:", "Graphics device:", "Installation Profiles:", "Supported:", "Target base:",
        "Inspection Findings:", "privilege_pkexec", "storage_btrfs", "storage_root_space",
        "init_systemd", "graphics_card", "package_manager", "kernel_release", "Help:",
    }) do
        H.assert_has(ins_out, field, "inspect missing " .. field)
    end

    -- Cultivar resolution in inspect matches environment / isolated config.
    assert(posix.makedirs(H.config .. "/tamlinux"))
    assert(posix.write_file(H.config .. "/tamlinux/version", "7.7.7\n"))
    posix.unlink(H.config .. "/tamlinux/cultivar")

    H.assert_has(H.assert_ok(H.iso_tam({ "inspect" })).stdout, "Tamlinux cultivar: 7.7.7",
        "inspect missing cultivar version from file")
    assert(posix.write_file(H.config .. "/tamlinux/cultivar", "Incipiens\n"))
    local iso_ins = H.assert_ok(H.iso_tam({ "inspect" })).stdout
    H.assert_has(iso_ins, "Tamlinux cultivar: Incipiens 7.7.7", "inspect missing cultivar name")
    H.assert_has(iso_ins, "tamlinux_version: Tamlinux 7.7.7 is deployed for", "inspect missing deployment finding")
    local iso_ins_json = H.assert_ok(H.iso_tam({ "inspect", "--json" })).stdout
    H.assert_has(iso_ins_json, '"tamlinux_cultivar": "Incipiens"', "inspect --json missing tamlinux_cultivar")
    H.assert_has(iso_ins_json, '"tamlinux_version": "7.7.7"', "inspect --json missing tamlinux_version")

    posix.unlink(H.config .. "/tamlinux/version")
    posix.unlink(H.config .. "/tamlinux/cultivar")
    if tonumber(ffi.C.getuid()) ~= 0 then
        local iso_nd = H.assert_ok(H.iso_tam({ "inspect" })).stdout
        H.assert_re(iso_nd, "Tamlinux cultivar: not deployed for .* \\(per-user install\\)",
            "isolated inspect missing not-deployed row")
        H.assert_has(iso_nd, "[info] tamlinux_version: Tamlinux is not deployed for",
            "isolated inspect missing not-deployed finding")
        H.assert_has(H.assert_ok(H.iso_tam({ "inspect", "--json" })).stdout, '"tamlinux_version": null',
            "inspect --json version should be null")
    end
    H.assert_has(
        H.assert_ok(H.iso_tam({ "inspect" }, { extra_env = { TAMLINUX_VERSION = "8.8.8" } })).stdout,
        "8.8.8",
        "inspect ignored cultivar env"
    )

    -- Operating system identity from fixture os-release files (TAM_INSPECT_ROOT).
    local os_fixtures = H.root .. "/tests/fixtures/os-release"
    local arch_out = H.assert_ok(H.tam({ "inspect" }, { env = H.env({ TAM_INSPECT_ROOT = os_fixtures .. "/arch" }) })).stdout
    H.assert_re(arch_out, "Operating system:  Arch Linux \\(rolling\\)$", "inspect missing Arch Linux (rolling)", re.M)
    H.assert_not_has(arch_out, "OS version:", "OS version row shown without VERSION_ID")
    H.assert_has(arch_out, "[info] os_identity: os-release names the installed distribution",
        "inspect missing passing os_identity")

    local over_env = H.env({ TAM_INSPECT_ROOT = os_fixtures .. "/override" })
    local over_out = H.assert_ok(H.tam({ "inspect" }, { env = over_env })).stdout
    H.assert_re(over_out, "Operating system:  Overlay \\(arch-like\\)$", "inspect missing override name", re.M)
    H.assert_has(over_out, "OS version:        1.2.3", "inspect missing OS version row")
    H.assert_has(over_out, "ID=overlay over /usr/lib/os-release ID=arch", "inspect missing os_identity override evidence")
    local over_chk = H.tam({ "check", "os_identity" }, { env = over_env }).stdout
    H.assert_has(over_chk, '"status": "fail"', "check os_identity should fail on an override")
    H.pass("inspect operating system identity")

    -- Inspect pipe flag.
    H.assert_has(H.assert_ok(H.tam({ "inspect", "--pipe" })).stdout, "Host Information:", "inspect --pipe failed")

    -- Inspect JSON output: machine-readable findings and checks schema.
    local ins_json = H.assert_ok(H.tam({ "inspect", "--json" })).stdout
    H.assert_has(ins_json, '"schema_version": "1.0.0"', "inspect --json missing schema_version")
    H.assert_has(ins_json, '"findings":', "inspect --json missing findings")
    H.assert_has(ins_json, '"checks":', "inspect --json missing checks")
    H.assert_has(ins_json, '"id": "privilege_pkexec"', "inspect --json missing privilege_pkexec finding id")
    H.assert_has(ins_json, '"help_link":', "inspect --json missing help_link")

    -- Check contract via inspect: tam inspect --check <task_id>.
    local chk_btrfs = H.assert_ok(H.tam({ "inspect", "--check", "storage_btrfs" })).stdout
    H.assert_has(chk_btrfs, '"task_id": "storage_btrfs"', "--check storage_btrfs missing task_id")
    H.assert_has(chk_btrfs, '"status": "pass"', "--check storage_btrfs missing status pass")
    H.assert_has(chk_btrfs, '"pass": true', "--check storage_btrfs missing pass boolean")
    H.assert_has(chk_btrfs, '"fail": false', "--check storage_btrfs missing fail boolean")
    H.assert_has(chk_btrfs, '"evidence":', "--check storage_btrfs missing evidence")
    H.assert_has(chk_btrfs, '"help_ref": "systems/recovery/rollback.html"', "--check storage_btrfs missing help_ref")
    H.assert_has(chk_btrfs, '"source": "tam inspect"', "--check storage_btrfs missing source")
    H.assert_has(chk_btrfs, '"schema_version": "1.0.0"', "--check storage_btrfs missing schema_version")

    -- Check subcommand: tam check lists available checks; --json emits check array.
    local chk_list = H.assert_ok(H.tam({ "check" })).stdout
    H.assert_has(chk_list, "Available checks:", "tam check missing Available checks")
    H.assert_has(chk_list, "storage_btrfs", "tam check missing storage_btrfs")
    H.assert_has(chk_list, "privilege_pkexec", "tam check missing privilege_pkexec")

    local chk_json = H.assert_ok(H.tam({ "check", "--json" })).stdout
    H.assert_has(chk_json, '"task_id": "storage_root_space"', "tam check --json missing storage_root_space")

    -- Direct check execution: tam check <task_id>.
    local chk_space = H.assert_ok(H.tam({ "check", "storage_root_space" })).stdout
    H.assert_has(chk_space, '"task_id": "storage_root_space"', "tam check storage_root_space failed")
    H.assert_has(chk_space, '"status": "pass"', "tam check storage_root_space status not pass")
    H.assert_has(chk_space, '"source": "tam check"', "tam check storage_root_space missing source")

    -- Terse check outputs: compact task_id status lines.
    local chk_terse = H.assert_ok(H.tam({ "check", "--terse" })).stdout
    H.assert_re(chk_terse, "^privilege_pkexec pass", "check --terse missing privilege_pkexec", re.M)
    H.assert_re(chk_terse, "^storage_btrfs pass", "check --terse missing storage_btrfs", re.M)

    local chk_single_terse = H.trim(H.assert_ok(H.tam({ "check", "storage_root_space", "--terse" })).stdout)
    H.assert_eq(chk_single_terse, "storage_root_space pass", "single check --terse incorrect: " .. chk_single_terse)

    -- Privilege detect-and-degrade: when pkexec is absent from PATH.
    local no_pk_env = H.env({ PATH = H.tmp })
    local no_pk_out = H.assert_ok(H.tam({ "inspect" }, { env = no_pk_env })).stdout
    H.assert_has(no_pk_out, "privilege tool unavailable: limited inspection",
        "pkexec absence missing degrade warning finding")
    local no_pk_chk = H.tam({ "inspect", "--check", "privilege_pkexec" }, { env = no_pk_env }).stdout
    H.assert_has(no_pk_chk, '"status": "unknown"', "degraded check missing status unknown")
    H.assert_has(no_pk_chk, '"pass": false', "degraded check pass should be false")
    H.assert_has(no_pk_chk, '"severity": "warn"', "degraded check severity should be warn")

    -- Container detection in tam look / inspect (Podman, Docker, and container env var).
    local podman_root = H.tmp .. "/container-podman"
    os.execute("mkdir -p '" .. podman_root .. "/run' '" .. podman_root .. "/usr/lib'")
    assert(posix.write_file(podman_root .. "/run/.containerenv", ""))
    assert(posix.write_file(podman_root .. "/usr/lib/os-release", 'NAME="Arch Linux"\nID=arch\n'))
    local pod_env = H.env({ TAM_INSPECT_ROOT = podman_root, PATH = H.tmp })
    local pod_out = H.assert_ok(H.tam({ "look", "--pipe" }, { env = pod_env })).stdout
    H.assert_has(pod_out, "Container:         podman", "tam look missing podman container row")
    H.assert_has(pod_out, "host hardware probes do not apply", "tam look missing container hardware note")
    H.assert_has(pod_out, "[info] privilege_pkexec: pkexec check does not apply in a container",
        "tam look pkexec check should not warn in podman container")
    H.assert_has(pod_out, "[info] storage_btrfs: Btrfs snapshot check does not apply in a container",
        "tam look btrfs check should not warn in podman container")
    H.assert_has(pod_out, "[info] init_systemd: systemd init check does not apply in a container",
        "tam look systemd check should not warn in podman container")
    H.assert_has(pod_out, "[info] graphics_card: DRM graphics check does not apply in a container",
        "tam look graphics check should not warn in podman container")
    H.assert_has(pod_out, "[info] storage_devices: host hardware check does not apply in a container",
        "tam look storage_devices check should not warn in podman container")
    H.assert_has(pod_out, "[info] graphics_setup: host graphics check does not apply in a container",
        "tam look graphics_setup check should not warn in podman container")
    H.assert_has(pod_out, "[info] apple_hardware: host hardware check does not apply in a container",
        "tam look apple_hardware check should not warn in podman container")
    local pod_json = H.assert_ok(H.tam({ "look", "--json" }, { env = pod_env })).stdout
    H.assert_has(pod_json, '"container": "podman"', "tam look --json missing container podman")

    local docker_root = H.tmp .. "/container-docker"
    os.execute("mkdir -p '" .. docker_root .. "/usr/lib'")
    assert(posix.write_file(docker_root .. "/.dockerenv", ""))
    assert(posix.write_file(docker_root .. "/usr/lib/os-release", 'NAME="Arch Linux"\nID=arch\n'))
    local doc_out = H.assert_ok(H.tam({ "look", "--pipe" }, { env = H.env({ TAM_INSPECT_ROOT = docker_root }) })).stdout
    H.assert_has(doc_out, "Container:         docker", "tam look missing docker container row")
    H.assert_has(doc_out, "host hardware probes do not apply", "tam look missing docker hardware note")

    local env_c_out = H.assert_ok(H.tam({ "look", "--pipe" }, { env = H.env({ container = "oci" }) })).stdout
    H.assert_has(env_c_out, "Container:         oci", "tam look missing container env var row")
    H.pass("tam look container detection (podman, docker, env)")

    -- Unknown check diagnostic and error handling.
    local bad_chk1 = H.assert_fail(H.tam({ "inspect", "--check", "nonexistent_check" }, { merge_stderr = true }),
        "inspect --check nonexistent exited 0")
    H.assert_has(bad_chk1.stdout, "unknown check 'nonexistent_check'",
        "inspect --check nonexistent missing unknown check diagnostic")

    local bad_chk2 = H.assert_fail(H.tam({ "check", "nonexistent_check" }, { merge_stderr = true }),
        "check nonexistent exited 0")
    H.assert_has(bad_chk2.stdout, "unknown check 'nonexistent_check'",
        "check nonexistent missing unknown check diagnostic")

    -- Grow-backed install operations dispatch to the scion grow engine.
    H.assert_ok(H.tam({ "install", "status" }), "install status failed")
    H.assert_fail(H.tam({ "install", "apply" }), "install apply without --root exited 0")

    -- Argument errors under install.
    local bad_inst = H.assert_fail(H.tam({ "install", "bogus" }, { merge_stderr = true }), "install bogus exited 0")
    H.assert_has(bad_inst.stdout, "unrecognized argument", "install bogus missing error message")
    H.assert_fail(H.tam({ "install", "--help", "extra" }), "install --help extra exited 0")

    -- Argument errors under inspect and check.
    local bad_ins = H.assert_fail(H.tam({ "inspect", "extra" }, { merge_stderr = true }), "inspect extra exited 0")
    H.assert_has(bad_ins.stdout, "too many arguments", "inspect extra missing error message")
    H.assert_fail(H.tam({ "inspect", "--bogus" }), "inspect --bogus exited 0")
    local bad_ce = H.assert_fail(H.tam({ "check", "extra1", "extra2" }, { merge_stderr = true }), "check extra exited 0")
    H.assert_has(bad_ce.stdout, "too many arguments", "check extra missing error message")
    H.assert_fail(H.tam({ "check", "--bogus" }), "check --bogus exited 0")

    H.pass("install framework overview, inspect probes, check runner, and argument errors")

    -- -----------------------------------------------------------------------
    -- Man command: discovery, deterministic lookup helper, PTY, host pages
    -- -----------------------------------------------------------------------
    local man_landing = H.assert_ok(H.tam({ "man" })).stdout
    H.assert_re(man_landing, "^Guide > Man pages$", "bare man missing landing location", re.M)
    H.assert_has(man_landing, "Open a man page", "bare man missing open-page action")
    H.assert_has(man_landing, "Find by keyword", "bare man missing keyword action")
    H.assert_has(man_landing, "Browse a section", "bare man missing section action")
    local sec_link_lines = 0
    for _, line in ipairs(split_lines(man_landing)) do
        if line:find("tam:man:section?section=", 1, true) then
            sec_link_lines = sec_link_lines + 1
        end
    end
    H.assert_eq(sec_link_lines, 9, "section guide should link names only, not numbers")

    local man_help = H.assert_ok(H.tam({ "man", "--help" })).stdout
    H.assert_has(man_help, "Usage:", "man --help missing usage")
    local man_help2 = H.assert_ok(H.tam({ "man", "help" })).stdout
    H.assert_has(man_help2, "Usage:", "man help missing usage")
    H.assert_eq(man_help2, man_help, "man help differs from man --help")

    local manual_uri = H.assert_ok(H.tam({ "show", "tam:man", "--pipe" })).stdout
    H.assert_has(manual_uri, "Find by keyword", "tam:man URI did not open manual discovery")
    H.assert_has(manual_uri, "tam:man:section?section=1", "tam:man URI missing section 1 link")
    H.assert_has(manual_uri, "tam:man:section?section=9", "tam:man URI missing section 9 link")

    local search_uri = H.assert_ok(H.tam({ "show", "tam:search?query=pipe", "--pipe" })).stdout
    H.assert_has(search_uri, "Results for pipe", "tam:search URI did not return Guide results")

    -- Deterministic manual lookup helper.
    local lookup_bin = H.tmp .. "/lookup-bin"
    assert(posix.makedirs(lookup_bin))
    assert(posix.write_file(lookup_bin .. "/apropos", [[#!/bin/sh
printf '<%s>\n' "$@" >> "$TAM_TEST_APROPOS_LOG"
if [ "$1" = "-e" ]; then
    printf '%s\n' 'printf (1) - format and print data' 'printf (3) - formatted output conversion'
    exit 0
fi
if [ "$1" = "-s" ]; then
    section=$2
    [ "$3" = "-l" ] || exit 2
    [ "$section" = "9" ] && exit 16
    if [ "$section" = "bad" ]; then
        printf 'partial (bad) - should not display failed lookup output\n'
        exit 2
    fi
    i=2999
    while [ "$i" -ge 0 ]; do
        printf 'demo%04d (%s) - section browser fixture\n' "$i" "$section"
        i=$((i - 1))
    done
    printf 'Alpha (%s) - mixed case sorting fixture\n' "$section"
    printf 'alpha (%s) - mixed case sorting fixture\n' "$section"
    printf 'Zebra (%s) - mixed case sorting fixture\n' "$section"
    printf 'IO::Socket::IP (%s) - namespaced manual fixture\n' "$section"
    printf 'systemd-unit@.service (%s) - template manual fixture\n' "$section"
    printf 'long_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx (%s) - long manual name fixture\n' "$section"
    printf 'demo2999 (%s) - duplicate from a second database\n' "$section"
    exit 0
fi
if [ "$2" = "flood" ]; then
    i=0
    while [ "$i" -lt 5000 ]; do
        printf 'flood%04d (1) - bounded output fixture\n' "$i"
        i=$((i + 1))
    done
    exit 0
fi
if [ "$2" = "printf" ]; then
    printf '%s\n' 'printf (1) - format and print data'
    exit 0
fi
exit 16
]]))
    assert(posix.chmod(lookup_bin .. "/apropos", tonumber("755", 8)))

    local apropos_log = H.tmp .. "/apropos-argv.log"
    local lookup_path = lookup_bin .. ":" .. (H.base_env.PATH or "/usr/bin:/bin")
    local lookup_env = H.env({ PATH = lookup_path, TAM_TEST_APROPOS_LOG = apropos_log })

    local lookup_keyword = H.assert_ok(H.tam({ "show", "tam:man:keyword?query=printf", "--pipe" }, { env = lookup_env })).stdout
    H.assert_has(lookup_keyword, "printf(1)", "manual keyword lookup missing result")

    -- Every section/subsection must be one complete sorted document, including legacy offset URI.
    do
        local expected_names = { "Alpha", "alpha" }
        for i = 0, 2999 do
            expected_names[#expected_names + 1] = string.format("demo%04d", i)
        end
        expected_names[#expected_names + 1] = "IO::Socket::IP"
        expected_names[#expected_names + 1] = "long_" .. string.rep("x", 80)
        expected_names[#expected_names + 1] = "systemd-unit@.service"
        expected_names[#expected_names + 1] = "Zebra"

        for _, section in ipairs({ "1", "2", "3", "4", "5", "6", "7", "8", "3p" }) do
            local text = H.assert_ok(
                H.tam({ "show", "tam:man:section?section=" .. section .. "&offset=24", "--pipe" }, { env = lookup_env })
            ).stdout
            local names = re.findall("^\\s*\\[\\d+\\] man:(.+)\\(" .. section .. "\\)$", text, re.M)
            if #names ~= #expected_names then
                H.fail("section " .. section .. " count mismatch: got " .. #names .. " expected " .. #expected_names)
            end
            for i = 1, #expected_names do
                if names[i] ~= expected_names[i] then
                    H.fail("section " .. section .. " mismatch at " .. i .. ": got " .. tostring(names[i]) .. " expected " .. expected_names[i])
                end
            end
            H.assert_not_has(text, "safe lookup limit")
            H.assert_not_has(text, "More results")
            H.assert_not_has(text, "offset=")
        end
    end

    H.assert_has(
        H.assert_ok(H.tam({ "show", "tam:man:section?section=9", "--pipe" }, { env = lookup_env })).stdout,
        "No installed manual pages", "empty section message missing"
    )
    H.assert_has(
        H.assert_ok(H.tam({ "show", "tam:man:section?section=bad", "--pipe" }, { env = lookup_env })).stdout,
        "complete manual section could not be read", "failed section lookup displayed partial results"
    )
    H.assert_has(
        H.assert_ok(H.tam({ "show", "tam:man:open?query=printf", "--pipe" }, { env = lookup_env })).stdout,
        "Several installed sections match", "ambiguous manual sections were not listed"
    )
    H.assert_has(
        H.assert_ok(H.tam({ "show", "tam:man:keyword?query=flood", "--pipe" }, { env = lookup_env })).stdout,
        "Output reached the safe lookup limit", "manual lookup output limit was not reported"
    )

    local hostile_marker = H.tmp .. "/tam-lookup-injection-marker"
    local hostile_uri = "tam:man:keyword?query=%24%28touch%20" .. hostile_marker .. "%29"
    assert(posix.write_file(apropos_log, ""))
    local lookup_miss = H.assert_ok(H.tam({ "show", hostile_uri, "--pipe" }, { env = lookup_env })).stdout
    H.assert_has(lookup_miss, "No manual entries matched this keyword", "manual keyword no-hit message missing")
    if posix.exists(hostile_marker) then H.fail("manual lookup executed hostile query text") end
    local log_text = assert(posix.read_file(apropos_log))
    H.assert_has(log_text, "tam-lookup-injection-marker",
        "manual helper did not receive hostile query as one literal argv element")
    H.assert_eq(H.line_count(log_text), 2, "manual helper received split query arguments")

    local missing_apropos = H.assert_ok(
        H.tam({ "show", "tam:man:keyword?query=printf", "--pipe" }, { env = H.env({ PATH = H.tmp .. "/no-apropos" }) })
    ).stdout
    H.assert_has(missing_apropos, "apropos tool is unavailable", "missing apropos tool message missing")

    assert(posix.write_file(lookup_bin .. "/man", "#!/bin/sh\n[ \"$1\" = \"-w\" ] || exit 1\nprintf '%s\\n' \"$TAM_TEST_MAN_PAGE\"\n"))
    assert(posix.write_file(lookup_bin .. "/groff",
        "#!/bin/sh\nprintf '%s\\n' '<html><head><title>Fixture printf(1)</title></head><body><h1>Fixture printf(1)</h1><p>Loaded fixture manual.</p></body></html>'\n"))
    assert(posix.chmod(lookup_bin .. "/man", tonumber("755", 8)))
    assert(posix.chmod(lookup_bin .. "/groff", tonumber("755", 8)))
    assert(posix.write_file(H.tmp .. "/printf.1", "fixture\n"))

    local lookup_env2 = H.env({
        PATH = lookup_path,
        TAM_TEST_APROPOS_LOG = apropos_log,
        TAM_TEST_MAN_PAGE = H.tmp .. "/printf.1",
    })

    for _, page in ipairs({ "IO::Socket::IP", "systemd-unit@.service", "long_" .. string.rep("x", 80) }) do
        local opened = H.assert_ok(H.tam({ "show", "man:" .. page .. "(3)", "--pipe" }, { env = lookup_env2 })).stdout
        H.assert_has(opened, "Loaded fixture manual", "listed manual name could not be opened: " .. page)
    end

    -- Interactive PTY tests: breadcrumb focus, manual prompts, section search, Guide Search.
    do
        local pty_env = H.env({
            TAM_KNOWLEDGE_DIR = fixture_guide,
            PATH = lookup_path,
            TAM_TEST_APROPOS_LOG = apropos_log,
            TAM_TEST_MAN_PAGE = H.tmp .. "/printf.1",
        })
        local function launch(args)
            return H.pty_run(args, { rows = 24, cols = 120, env = pty_env })
        end
        local function drain(p, delay)
            delay = delay or 0.15
            local quiet = delay >= 0.2 and 0.04 or 0.015
            return p:read_available(delay, quiet)
        end

        -- 1. Fixed breadcrumb row is keyboard reachable from the first document line.
        local p = launch({ "man" })
        local title, target = parse_info(drain(p, 0.3))
        H.assert_eq(title, "Man Pages", "initial man title")
        H.assert_eq(target, "", "initial man target")

        p:write("\27[A")
        title, target = parse_info(drain(p))
        H.assert_eq(title, "Man Pages")
        H.assert_eq(target, "tam:man", "Up did not focus the last breadcrumb: " .. target)

        p:write("[")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "index.html", "[ did not move left across breadcrumbs: " .. target)

        p:write("]")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "tam:man", "] did not move right across breadcrumbs: " .. target)

        p:write("s")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "index.html", "s did not move to the previous breadcrumb: " .. target)

        p:write("d")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "tam:man", "d did not move to the next breadcrumb: " .. target)

        p:write("d")
        _, target = parse_info(drain(p))
        if target == "index.html" or target == "tam:man" then
            H.fail("d did not return from the last breadcrumb to the page: " .. target)
        end

        p:write("x\27[A")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "tam:man", "Up did not return from the document to the breadcrumb: " .. target)

        p:write("\27[Z")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "index.html", "Shift-Tab did not move to the previous breadcrumb: " .. target)

        p:write("\t")
        _, target = parse_info(drain(p))
        H.assert_eq(target, "tam:man", "Tab did not move to the next breadcrumb: " .. target)

        p:write("[\r")
        title, _ = parse_info(drain(p, 0.4))
        H.assert_eq(title, "Fixture Guide", "Enter did not follow the Guide breadcrumb: " .. title)
        p:write("q"); p:close(2.0)

        -- 2. Open a man page prompt -> ambiguous sections.
        p = launch({ "man" })
        local buf = drain(p, 0.3)
        p:write("\t\r")
        buf = buf .. drain(p)
        p:write("printf\r")
        buf = buf .. drain(p, 0.4)
        H.assert_has(buf, "Several installed sections match", "manual open prompt failed")
        p:write("q"); p:close(2.0)

        -- 3. Scrolling down to Section guide selects section link; Enter follows to section index.
        p = launch({ "man" })
        drain(p, 0.3)
        target = ""
        for _step = 1, 20 do
            p:write("d")
            buf = drain(p, 0.1)
            local _
            _, target = parse_info(buf)
            if target == "tam:man:section?section=1" then break end
        end
        H.assert_eq(target, "tam:man:section?section=1", "Section 1 link not reached by scrolling: " .. target)
        p:write("\r")
        buf = drain(p, 0.5)
        H.assert_has(buf, "Manual section 1", "section 1 did not open")

        -- Search reaches an entry far beyond former 24-row and capture limits.
        p:write("/demo2999\r")
        buf = drain(p, 0.4)
        H.assert_has(buf, "demo2999")
        H.assert_has(buf, "[1/1]")

        -- End scrolls to the alphabetical tail of the same document.
        p:write("x\27[F")
        buf = drain(p, 0.4)
        H.assert_has(buf, "Zebra(1)")

        p:write("u")
        buf = drain(p, 0.4)
        H.assert_has(buf, "Section guide")
        local _, utarget = parse_info(buf)
        H.assert_eq(utarget, "tam:man:section?section=1", "u did not restore section 1 link: " .. utarget)
        p:write("q"); p:close(2.0)

        -- 4. Guide Search prompt.
        p = launch({ "show", "tam:search" })
        buf = drain(p, 0.3)
        p:write("\t\t\r")
        buf = buf .. drain(p)
        p:write("pipe\r")
        buf = buf .. drain(p, 0.4)
        H.assert_has(buf, "Results for")
        H.assert_has(buf, "Fixture pipelines")
        p:write("q"); p:close(2.0)

        -- 5. Keyword result -> follow first hit.
        p = launch({ "show", "tam:man:keyword?query=printf" })
        buf = drain(p, 0.3)
        p:write("\t\r")
        buf = buf .. drain(p, 0.4)
        H.assert_has(buf, "Fixture printf(1)")
        H.assert_has(buf, "Loaded fixture manual")
        p:write("q"); p:close(2.0)
    end
    H.pass("manual discovery, breadcrumb keyboard focus, bounded literal helper calls, pagination, and Guide Search prompts")

    -- Pages installed on the host.
    local has_groff = find_in_path("groff", H.base_env.PATH) ~= nil
    local has_man_grep = has_groff and H.run({ "man", "-w", "grep" }).code == 0
    local has_man_fstab = has_man_grep and H.run({ "man", "-w", "5", "fstab" }).code == 0
    if has_man_fstab then
        local man_grep = H.assert_ok(H.tam({ "man", "grep", "--pipe" })).stdout
        H.assert_re(man_grep, "^Guide > Man pages > ", "tam man pipe missing location trail", re.M)
        H.assert_has(man_grep, "grep - print lines that match patterns", "tam man grep missing description")
        H.assert_has(man_grep, "man:sed(1)", "tam man grep missing hyperlinked sed(1) cross reference")
        H.assert_has(man_grep, "man:awk(1)", "tam man grep missing hyperlinked awk(1) cross reference")

        local man_fstab = H.assert_ok(H.tam({ "man", "5", "fstab", "--pipe" })).stdout
        H.assert_has(man_fstab, "static information about the filesystems", "tam man 5 fstab failed")
        local man_fstab_paren = H.assert_ok(H.tam({ "man", "fstab(5)", "--pipe" })).stdout
        H.assert_has(man_fstab_paren, "static information about the filesystems", "tam man fstab(5) failed")

        local tam_man_bin = H.root .. "/bin/tam-man"
        if posix.is_file(tam_man_bin) and posix.C.access(tam_man_bin, 1) == 0 then
            local man_wrap = H.assert_ok(H.run({ tam_man_bin, "grep", "--pipe" })).stdout
            H.assert_has(man_wrap, "man:sed(1)", "tam-man wrapper missing live hyperlinked cross reference")
            H.pass("tam-man wrapper script executes and hyperlinks manual pages")
        end

        local man_tam = H.assert_ok(H.tam({ "man", "tam", "--pipe" })).stdout
        H.assert_has(man_tam, "tam - terminal entry point", "tam man tam missing title")
        H.assert_has(man_tam, "SUBCOMMANDS", "tam man tam missing subcommands section")
    else
        io.stdout:write("skip - host manual pages (man, groff or pages unavailable)\n")
        io.stdout:flush()
    end

    -- Missing manual page reports clear diagnostic and exit 1.
    local miss_man1 = H.assert_fail(H.tam({ "man", "nonexistent_xyz" }, { merge_stderr = true }),
        "missing man page exited 0")
    H.assert_has(miss_man1.stdout, "no manual page found for 'nonexistent_xyz'",
        "missing man page diagnostic unclear")
    local miss_man2 = H.assert_fail(H.tam({ "man", "1", "nonexistent_xyz" }, { merge_stderr = true }),
        "missing section man page exited 0")
    H.assert_has(miss_man2.stdout, "in section 1", "missing section diagnostic unclear")
    H.pass("man subcommand, cross-reference hyperlinking, and error handling")

    -- -----------------------------------------------------------------------
    -- Man page compression formats & no scratch files left behind
    -- -----------------------------------------------------------------------
    local manz = H.tmp .. "/manz"
    local manz_man1 = manz .. "/man1"
    local manz_run = H.tmp .. "/manz-run"
    assert(posix.makedirs(manz_man1))
    assert(posix.makedirs(manz_run))

    local tam1_src = assert(posix.read_file(H.root .. "/man/tam.1"))
    for _, z in ipairs({ "gz", "bz2", "xz", "zst", "plain" }) do
        assert(posix.write_file(manz_man1 .. "/tamz" .. z .. ".1", tam1_src))
    end
    assert(gzip.write_file(manz_man1 .. "/tamzgz.1.gz", tam1_src))
    posix.unlink(manz_man1 .. "/tamzgz.1")
    if find_in_path("bzip2", H.base_env.PATH) then
        H.assert_ok(H.run({ "bzip2", manz_man1 .. "/tamzbz2.1" }))
    end
    if find_in_path("xz", H.base_env.PATH) then
        H.assert_ok(H.run({ "xz", manz_man1 .. "/tamzxz.1" }))
    end
    if find_in_path("zstd", H.base_env.PATH) then
        H.assert_ok(H.run({ "zstd", "-q", "--rm", manz_man1 .. "/tamzzst.1" }))
    end

    local manz_env = H.env({ MANPATH = manz, XDG_RUNTIME_DIR = manz_run })
    local want = drop_first_lines(H.assert_ok(H.tam({ "man", "tamzplain", "--pipe" }, { env = manz_env })).stdout, 3)
    H.assert_has(want, "SYNOPSIS", "plain man page did not render")
    for _, z in ipairs({ "gz", "bz2", "xz", "zst" }) do
        if posix.exists(manz_man1 .. "/tamz" .. z .. ".1." .. z) then
            local got = drop_first_lines(
                H.assert_ok(H.tam({ "man", "tamz" .. z, "--pipe" }, { env = manz_env })).stdout, 3
            )
            H.assert_eq(got, want, z .. "-compressed man page renders differently")
        end
    end
    local leftover = list_entries_mindepth(manz_run, 3)
    if #leftover > 0 then
        H.fail("man rendering left scratch files: " .. table.concat(leftover, ", "))
    end
    H.pass("man pages render alike from gzip, bzip2, xz and zstd with no scratch files left")

    -- -----------------------------------------------------------------------
    -- Manual source encoding: UTF-8, BOM, coding tag, and Latin-1 fallback
    -- -----------------------------------------------------------------------
    do
        local header = ".TH ENCODING 1\n.SH DESCRIPTION\n"
        local text_utf8 = header .. "caf\xc3\xa9 \xe2\x80\x94 d\xc3\xa9j\xc3\xa0 vu\n"
        local pages = {
            utf8 = text_utf8,
            bom = encode_utf16le_with_bom(text_utf8),
            declared = '.\\" -*- coding: windows-1252 -*-\n' .. header .. "caf\xe9 \x97 d\xe9j\xe0 vu\n",
            latin1 = header .. "caf\xe9 d\xe9j\xe0 vu\n",
        }
        for name, data in pairs(pages) do
            assert(posix.write_file(manz_man1 .. "/plain-" .. name .. ".1", data))
            assert(gzip.write_file(manz_man1 .. "/gzip-" .. name .. ".1.gz", data))
        end

        local enc_env = H.env({ MANPATH = manz, LC_ALL = "C.UTF-8" })
        for _, encoding in ipairs({ "utf8", "bom", "declared", "latin1" }) do
            local expected = (encoding == "latin1") and "caf\xc3\xa9 d\xc3\xa9j\xc3\xa0 vu" or "caf\xc3\xa9 \xe2\x80\x94 d\xc3\xa9j\xc3\xa0 vu"
            for _, source in ipairs({ "plain", "gzip" }) do
                local out = H.assert_ok(H.tam({ "man", source .. "-" .. encoding, "--pipe" }, { env = enc_env })).stdout
                H.assert_has(out, expected, source .. " " .. encoding .. " manual decoded incorrectly")
            end
        end
    end
    H.pass("manual source encoding: UTF-8, BOM, coding tag, and Latin-1 fallback")

    -- -----------------------------------------------------------------------
    -- Man page cache: one file per source, reused, refreshed on change
    -- -----------------------------------------------------------------------
    do
        local cache_root = H.tmp .. "/manz-cache"
        local cache_dir = cache_root .. "/tamlinux/tam/man"
        local cache_env = H.env({ MANPATH = manz, XDG_CACHE_HOME = cache_root })

        local first = H.assert_ok(H.tam({ "man", "tamzplain", "--pipe" }, { env = cache_env })).stdout
        local entries = find_html_files(cache_dir)
        H.assert_eq(#entries, 1, "man cache did not store one page")
        local entry_path = entries[1]
        local entry_data = assert(posix.read_file(entry_path))
        H.assert_re(first_line(entry_data), "^<!-- tam-man-cache 2 ", "man cache entry has no stamp")

        -- Downgrade stamp to v1 -> must regenerate to v2.
        local downgraded = entry_data:gsub("tam%-man%-cache 2 ", "tam-man-cache 1 ", 1)
        assert(posix.write_file(entry_path, downgraded))
        local second = H.assert_ok(H.tam({ "man", "tamzplain", "--pipe" }, { env = cache_env })).stdout
        H.assert_eq(second, first, "regenerated man page renders differently")
        entries = find_html_files(cache_dir)
        entry_path = entries[1]
        entry_data = assert(posix.read_file(entry_path))
        H.assert_re(first_line(entry_data), "^<!-- tam-man-cache 2 ", "old man cache entry was reused")

        -- Append sentinel -> valid cache entry must be reused without rewrite.
        assert(posix.write_file(entry_path, entry_data .. "\n<!-- REUSED -->\n"))
        second = H.assert_ok(H.tam({ "man", "tamzplain", "--pipe" }, { env = cache_env })).stdout
        H.assert_eq(second, first, "cached man page renders differently")
        H.assert_has(assert(posix.read_file(entry_path)), "REUSED", "valid man cache entry was rewritten")

        -- Explicit GROFF_ENCODING override bypasses cache and does not create cache dir.
        local override_dir = H.tmp .. "/man-override"
        local ov_out = H.assert_ok(H.tam({ "man", "plain-utf8", "--pipe" }, {
            env = H.env({
                GROFF_ENCODING = "latin1",
                XDG_CACHE_HOME = override_dir,
                MANPATH = manz,
                LC_ALL = "C.UTF-8",
            }),
        })).stdout
        H.assert_has(ov_out, "caf\xc3\x83\xc2\xa9", "groff encoding override was ignored")
        if posix.exists(override_dir .. "/tamlinux/tam/man") then
            H.fail("explicit groff encoding override cached a page")
        end

        -- Modify source page and bump mtime by +60s -> cache refreshes in place.
        local src_path = manz_man1 .. "/tamzplain.1"
        local src_text = assert(posix.read_file(src_path))
        local updated_src = re.sub("^\\.SH NAME$", ".SH NAME\nCACHE-CHANGED", src_text, 0, re.M)
        assert(posix.write_file(src_path, updated_src))
        local now_ts = ffi.new("struct timespec")
        posix.C.clock_gettime(posix.CLOCK_REALTIME, now_ts)
        local future_ts = ffi.new("struct timespec[2]", {
            { now_ts.tv_sec + 60, now_ts.tv_nsec },
            { now_ts.tv_sec + 60, now_ts.tv_nsec },
        })
        assert(posix.C.utimensat(posix.AT_FDCWD, src_path, future_ts, 0) == 0, "utimensat failed")

        local refreshed = H.assert_ok(H.tam({ "man", "tamzplain", "--pipe" }, { env = cache_env })).stdout
        H.assert_has(refreshed, "CACHE-CHANGED", "a changed man page was served from the cache")
        H.assert_eq(#find_html_files(cache_dir), 1, "a changed man page left a second cache file")
    end
    H.pass("man page cache: one file per source, reused, refreshed when the source changes")

    -- -----------------------------------------------------------------------
    -- One address loader: man: view, --level on views, guide paths stay inside
    -- -----------------------------------------------------------------------
    H.assert_has(H.assert_ok(H.tam({ "show", "man:", "--pipe" })).stdout, "Man pages",
        "man: did not open the Man pages view")
    H.assert_has(H.assert_ok(fixture_show({ "tam:keywords", "--level", "3", "--pipe" })).stdout, "Guide Search",
        "--level did not reach tam:keywords")
    H.assert_has(H.assert_ok(fixture_show({ "tam:explain?topic=pipelines", "--level", "3", "--pipe" })).stdout,
        "Topic Guide: pipelines (expert Level)", "--level did not reach tam:explain")
    for _, bad in ipairs({ "page:../run.sh", "page:shell/../../run.sh", "../run.sh" }) do
        H.assert_fail(fixture_show({ bad, "--pipe" }), "guide address " .. bad .. " left the guide")
    end
    H.pass("one address loader: man: view, --level on views, guide paths stay inside")

    -- -----------------------------------------------------------------------
    -- One tag scanner: attributes are name=value pairs, breadcrumb links <a> only
    -- -----------------------------------------------------------------------
    local scan_html = '<html><head><title>T</title></head><body><nav aria-label="Breadcrumb"><p><abbr title="x">G</abbr> <a href="index.html">Guide</a> / Here</p></nav><h1>T</h1><p><a data-href="wrong.html" href="right.html">one</a> and <a title="href=bad.html" href="good.html">two</a>.</p></body></html>'
    local scan_out = H.assert_ok(H.tam({ "show", "-", "--pipe" }, { env = guide_env, stdin = scan_html })).stdout
    H.assert_eq(first_line(scan_out), "Guide > Here", "breadcrumb misread around <abbr>: " .. scan_out)
    H.assert_has(scan_out, "right.html", "href lost beside data-href: " .. scan_out)
    H.assert_has(scan_out, "good.html", "href lost after a title holding href=: " .. scan_out)
    H.assert_not_has(scan_out, "wrong.html", "attribute text read as a link target: " .. scan_out)
    H.assert_not_has(scan_out, "bad.html", "attribute text read as a link target: " .. scan_out)
    H.pass("one tag scanner: attributes are name=value pairs, breadcrumb links are <a> only")
end
