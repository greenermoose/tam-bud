-- tests/run_parts/part4_docs_sandbox.lua
-- Port of tests/run.sh lines 3747-4679:
--   Milestone 14 (tam info), tam tldr, tam archwiki, R1 breadcrumb/location,
--   bash completions, Milestone 9 (tam ask), interactive sandbox PTY,
--   tam:start PTY, B2 (tam where), B3 (tam:search), and test_library_discovery.

local ffi = require("ffi")
local bit = require("bit")
local posix = require("posix")
local re = require("re")

local function tcp_probe(host, port, timeout_sec)
    local ok, res = pcall(posix.tcp_probe, host, port, timeout_sec)
    if ok then return res end
    -- Fallback if posix.tcp_probe hits void* pointer arithmetic bug
    timeout_sec = timeout_sec or 1.0
    local C = posix.C
    local fd = C.socket(posix.AF_INET, bit.bor(posix.SOCK_STREAM, posix.O_NONBLOCK), 0)
    if fd < 0 then return false end
    local addr = ffi.new("struct sockaddr_in")
    addr.sin_family = posix.AF_INET
    addr.sin_port = C.htons(port)
    if C.inet_pton(posix.AF_INET, host, ffi.cast("char *", addr) + 4) ~= 1 then
        C.close(fd)
        return false
    end
    local rc = C.connect(fd, addr, ffi.sizeof(addr))
    if rc == 0 then
        C.close(fd)
        return true
    end
    local pfd = ffi.new("struct pollfd[1]")
    pfd[0].fd = fd
    pfd[0].events = posix.POLLOUT
    local prc = C.poll(pfd, 1, math.floor(timeout_sec * 1000))
    local connected = prc > 0 and bit.band(pfd[0].revents, bit.bor(posix.POLLERR, posix.POLLHUP, posix.POLLNVAL)) == 0
    C.close(fd)
    return connected
end

local function is_executable(path)
    local st = posix.stat(path)
    return st ~= nil and st.is_file and bit.band(st.perm, tonumber("111", 8)) ~= 0
end

local function strip_csi(s)
    return (re.sub("\\x1b\\[[0-9;?]*[A-Za-z]", "", s))
end

local function strip_ansi(s)
    s = re.sub("\\x1b\\([A-Z0-9]", "", s)
    s = re.sub("\\x1b\\][^\\x07\\x1b]*(?:\\x07|\\x1b\\\\)", "", s)
    return (re.sub("\\x1b\\[[0-9;?]*[ -/]*[@-~]", "", s))
end

local function pty_read_until(pty, needle, timeout_sec, transform)
    local chunks = {}
    local deadline = posix.monotonic() + (timeout_sec or 3.0)
    while true do
        local rem = deadline - posix.monotonic()
        if rem <= 0 then break end
        local chunk = pty:read_available(math.min(rem, 0.25), 0.04)
        if #chunk > 0 then
            chunks[#chunks + 1] = chunk
            local combined = table.concat(chunks)
            local hay = transform and transform(combined) or combined
            if hay:find(needle, 1, true) then
                return combined, true
            end
        end
    end
    return table.concat(chunks), false
end

local function find_line_number(text, pattern)
    local lineno = 0
    for line in (text .. "\n"):gmatch("(.-)\n") do
        lineno = lineno + 1
        if re.search(pattern, line) then
            return lineno
        end
    end
    return nil
end

local function rfind_literal(haystack, needle)
    local last = nil
    local pos = 1
    while true do
        local s = haystack:find(needle, pos, true)
        if not s then break end
        last = s
        pos = s + 1
    end
    return last
end

return function(H)
    local esc = "\027"

    -- -------------------------------------------------------------------------
    -- Milestone 14: GNU Info Subsystem (tam info)
    -- -------------------------------------------------------------------------
    local infopath = H.tmp .. "/info-fixture"
    assert(posix.makedirs(infopath))
    assert(posix.write_file(infopath .. "/dir",
        "File: dir, Node: Top\n\nGNU Info Directory\n* Menu:\n* Coreutils: (coreutils). Test manual.\n"))
    assert(posix.write_file(infopath .. "/coreutils.info",
        "\031\nFile: coreutils.info, Node: Top, Next: head invocation, Up: (dir)\n\n" ..
        "GNU Coreutils\n*************\nTest manual.\n" ..
        "\031\nFile: coreutils.info, Node: head invocation, Up: Top\n\n" ..
        "head invocation\n===============\nOutput the first part of files.\nSee *note Common options::.\n"))
    assert(posix.write_file(infopath .. "/libc.info",
        "Indirect:\nlibc.info-1: 0\n\031\nTag Table:\n(Indirect)\n" ..
        "Node: Top\1270\nNode: Unconstrained Allocation\127100\n\031\nEnd Tag Table\n"))
    assert(posix.write_file(infopath .. "/libc.info-1",
        "\031\nFile: libc.info, Node: Top, Up: (dir)\n\n" ..
        "The GNU C Library Reference Manual\n**********************************\nTest split manual.\n" ..
        "\031\nFile: libc.info, Node: Unconstrained Allocation, Up: Top\n\n" ..
        "Unconstrained Allocation\n***********************\nTest split node.\n"))

    local info_env = H.env({ INFOPATH = infopath })

    -- Wrapper script bin/tam-info delegates to tam info.
    local tam_info_bin = H.root .. "/bin/tam-info"
    if is_executable(tam_info_bin) then
        local info_wrap = H.assert_ok(
            H.run({ tam_info_bin, "--pipe" }, { env = info_env }),
            "tam-info wrapper failed"
        ).stdout
        H.assert_has(info_wrap, "GNU Info Directory", "tam-info wrapper failed to render directory")
        H.pass("tam-info wrapper script executes and renders directory catalog")
    end

    -- Directory catalog rendering under --pipe
    local info_dir = H.assert_ok(H.tam({ "info", "--pipe" }, { env = info_env })).stdout
    H.assert_re(info_dir, "^Guide > Info manuals$", "tam info pipe missing location trail", re.M)
    H.assert_has(info_dir, "GNU Info Directory", "tam info --pipe missing title")
    H.assert_has(info_dir, "Coreutils", "tam info --pipe missing Coreutils")
    H.assert_has(info_dir, "info:coreutils", "tam info --pipe missing info:coreutils link")

    -- The generated Info directory supports the same interactive aside as guide pages.
    do
        local pty = H.pty_run({ "info" }, {
            rows = 30,
            cols = 100,
            env = H.env({ INFOPATH = infopath, TERM = "xterm-256color" }),
        })
        local ok, err = pcall(function()
            local closed = strip_csi(pty:read_available(2.0, 0.1))
            H.assert_has(closed, "[+] You may want to know... (-> to show)", "info aside closed prompt missing")
            H.assert_not_has(closed, "Do not rely on them", "info aside leaked body while closed")
            pty:write("*")
            local opened = strip_csi(pty:read_available(2.0, 0.1))
            H.assert_has(opened, "Do not rely on them for accuracy.", "info aside opened body missing")
            H.assert_has(opened, "Man pages", "info aside opened missing Man pages")
            H.assert_has(opened, "Tamlinux workstation.", "info aside opened missing Tamlinux workstation.")
            pty:write("q")
        end)
        pty:close(2.0)
        if not ok then error(err, 0) end
    end

    -- Manual top node rendering (coreutils)
    local info_core = H.assert_ok(H.tam({ "info", "coreutils", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_core, "GNU Coreutils", "tam info coreutils missing title")
    H.assert_has(info_core, "Node: Top", "tam info coreutils missing Node: Top")

    -- Targeted node lookup (head invocation)
    local info_head = H.assert_ok(H.tam({ "info", "coreutils", "head invocation", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_head, "Node: head invocation", "tam info coreutils 'head invocation' missing node header")
    H.assert_has(info_head, "Output the first part of files", "tam info coreutils 'head invocation' missing body text")
    H.assert_has(info_head, "info:coreutils/Common options", "tam info coreutils missing linkified cross reference")

    -- Split manual lookup (libc)
    local info_libc = H.assert_ok(H.tam({ "info", "libc", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_libc, "The GNU C Library Reference Manual", "tam info libc missing title")
    local info_libc_sub = H.assert_ok(H.tam({ "info", "libc", "Unconstrained Allocation", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_libc_sub, "Unconstrained Allocation", "tam info libc indirect subfile node lookup failed")

    -- Virtual URI routing in tam show
    local info_show = H.assert_ok(H.tam({ "show", "info:coreutils", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_show, "GNU Coreutils", "tam show info:coreutils failed")
    local info_show_node = H.assert_ok(H.tam({ "show", "info:coreutils/head invocation", "--pipe" }, { env = info_env })).stdout
    H.assert_has(info_show_node, "head invocation", "tam show info:coreutils/head invocation failed")

    -- Piped output has no escape sequences
    H.assert_not_has(info_core, esc, "piped info output contains escape sequences")

    -- Error handling
    local rc_no_man = H.tam({ "info", "nonexistent_man_xyz" }, { env = info_env }).code
    local rc_no_node = H.tam({ "info", "coreutils", "nonexistent_node_xyz" }, { env = info_env }).code
    local rc_flag = H.tam({ "info", "--unknown-flag" }, { env = info_env }).code
    local rc_args = H.tam({ "info", "a", "b", "c" }, { env = info_env }).code
    H.assert_eq(rc_no_man, 1, "expected exit 1 on nonexistent manual, got " .. tostring(rc_no_man))
    H.assert_eq(rc_no_node, 1, "expected exit 1 on nonexistent node, got " .. tostring(rc_no_node))
    H.assert_eq(rc_flag, 2, "expected exit 2 on unknown flag, got " .. tostring(rc_flag))
    H.assert_eq(rc_args, 2, "expected exit 2 on too many args, got " .. tostring(rc_args))

    -- Help output
    local info_help = H.assert_ok(H.tam({ "info", "--help" }, { env = info_env })).stdout
    H.assert_has(info_help, "tam info - browse GNU Info manuals", "tam info --help missing title")
    local info_h = H.assert_ok(H.tam({ "info", "-h" }, { env = info_env })).stdout
    H.assert_has(info_h, "Usage:", "tam info -h missing usage")
    H.assert_has(info_help, "i                         jump to root Info directory catalog", "tam info --help missing i dir")
    H.assert_has(info_help, "a/j f/;", "tam info --help missing the home-row keys")

    H.pass("tam info subcommand, node parsing, cross-references, and error handling")

    -- -------------------------------------------------------------------------
    -- Native tldr Pages Subsystem (tam tldr)
    -- -------------------------------------------------------------------------
    local tldr_fix = H.here .. "/fixtures/tldr"
    local guide_fix = H.here .. "/fixtures/guide"
    local tldr_only_env = H.env({ INFOPATH = infopath, TAM_TLDR_DIR = tldr_fix })

    local tam_tldr_bin = H.root .. "/bin/tam-tldr"
    if not is_executable(tam_tldr_bin) then
        H.fail("bin/tam-tldr is missing or not executable")
    end
    local tldr_wrap = H.assert_ok(H.run({ tam_tldr_bin, "tar", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_has(tldr_wrap, "Archiving utility", "bin/tam-tldr did not delegate to tam tldr")

    local tldr_landing = H.assert_ok(H.tam({ "tldr", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_re(tldr_landing, "^Guide > tldr pages$", "tam tldr landing missing location trail", re.M)
    H.assert_has(tldr_landing, "tam:prompt:tldr-open", "tam tldr landing missing open prompt link")
    H.assert_has(tldr_landing, "tam:prompt:tldr-keyword", "tam tldr landing missing keyword prompt link")
    H.assert_has(tldr_landing, "tam:tldr:list", "tam tldr landing missing list link")

    -- tldr landing, index edge cases, pagination, and interactive PTY
    do
        local tldr_env = H.env({
            INFOPATH = infopath,
            TAM_KNOWLEDGE_DIR = guide_fix,
            TAM_TLDR_DIR = tldr_fix,
            TERM = "xterm-256color",
        })
        local function read_tldr(args, env_override)
            return H.assert_ok(H.tam(args, { env = env_override or tldr_env })).stdout
        end

        local landing = read_tldr({ "show", "tam:tldr", "--pipe" })
        H.assert_eq(landing, read_tldr({ "tldr", "--pipe" }), "show tam:tldr --pipe differs from tldr --pipe")
        H.assert_eq(landing, read_tldr({ "tldr" }), "tldr --pipe differs from piped tldr")
        local p_stands = landing:find("TLDR stands", 1, true)
        local p_open = landing:find("Open a tldr page", 1, true)
        if not (p_stands and p_open and p_stands < p_open) then
            H.fail("TLDR stands must precede Open a tldr page")
        end
        H.assert_not_has(landing, "tam:fold:", "tldr pipe landing leaked tam:fold:")
        H.assert_has(landing, "info:dir", "tldr pipe landing missing info:dir")
        H.assert_has(landing, "C — cat\n", "tldr landing missing C — cat")
        H.assert_has(landing, "G — git-commit to gzip", "tldr landing missing G — git-commit to gzip")
        H.assert_has(landing, "tam:tldr:list?letter=g", "tldr landing missing letter=g")
        H.assert_not_has(landing, "tam:tldr:list?letter=a", "tldr landing unexpected letter=a")
        H.assert_not_has(landing, "tam:tldr:list?letter=0", "tldr landing unexpected letter=0")

        local filtered = read_tldr({ "show", "tam:tldr:list?letter=c&platform=linux", "--pipe" })
        H.assert_has(filtered, "tldr:linux/cat", "filtered tldr list missing tldr:linux/cat")
        H.assert_not_has(filtered, "tldr:common/cat", "filtered tldr list leaked tldr:common/cat")

        local listing = read_tldr({ "tldr", "--list", "--pipe" })
        local p_cat = listing:find("Print and concatenate files (GNU coreutils).", 1, true)
        local p_bar = listing:find("Browse by letter: All", 1, true)
        if not (p_cat and p_bar and p_cat < p_bar) then
            H.fail("tldr --list entries must precede Browse by letter bar")
        end

        local tmp_tldr = assert(posix.mkdtemp("tam-tldr-", H.tmp))
        local ok_tmp, err_tmp = pcall(function()
            assert(posix.makedirs(tmp_tldr .. "/pages/common"))
            assert(posix.copy_file(tldr_fix .. "/pages/common/tar.md", tmp_tldr .. "/pages/common/tar.md"))
            local tmp_env = H.env({
                INFOPATH = infopath,
                TAM_KNOWLEDGE_DIR = guide_fix,
                TAM_TLDR_DIR = tmp_tldr,
                TERM = "xterm-256color",
            })
            local missing = read_tldr({ "tldr", "--pipe" }, tmp_env)
            H.assert_has(missing, "index is unavailable", "missing tldr index notice absent")
            H.assert_has(missing, "tldr:tar", "missing tldr index should still list tldr:tar")

            local idx_path = tmp_tldr .. "/index.tsv"
            local header = "name\tplatform\tsummary\n"
            assert(posix.write_file(idx_path, header))
            local empty = read_tldr({ "tldr", "--pipe" }, tmp_env)
            for _, result in ipairs({ missing, empty }) do
                H.assert_has(result, "tam:prompt:tldr-open", "tldr missing/empty index missing open prompt")
                H.assert_not_has(result, "tam:tldr:list", "tldr missing/empty index unexpectedly linked list")
            end
            H.assert_has(empty, "index is empty", "empty tldr index notice absent")

            local rows = { header, "7z\tcommon\tArchive files\n" }
            for i = 0, 60 do
                rows[#rows + 1] = string.format("test%02d\tcommon\tFixture\n", i)
            end
            assert(posix.write_file(idx_path, table.concat(rows)))

            local numeric = read_tldr({ "tldr", "--pipe" }, tmp_env)
            H.assert_has(numeric, "0–9 — 7z", "numeric tldr index missing 0–9 — 7z")
            H.assert_has(numeric, "tam:tldr:list?letter=0", "numeric tldr index missing letter=0 link")
            H.assert_has(read_tldr({ "show", "tam:tldr:list?letter=0", "--pipe" }, tmp_env), "tldr:common/7z")

            local page = read_tldr({ "show", "tam:tldr:list?letter=t&platform=common", "--pipe" }, tmp_env)
            local next_page = "tam:tldr:list?letter=t&platform=common&offset=60"
            H.assert_has(page, next_page, "tldr paginated list missing offset=60 link")
            H.assert_not_has(page, "tldr:common/test60", "tldr first page should not include test60")
            H.assert_has(read_tldr({ "show", next_page, "--pipe" }, tmp_env), "tldr:common/test60")
        end)
        posix.rmtree(tmp_tldr)
        if not ok_tmp then error(err_tmp, 0) end

        -- Interactive PTY for tam tldr
        local pty = H.pty_run({ "tldr" }, { rows = 45, cols = 100, env = tldr_env })
        local ok_pty, err_pty = pcall(function()
            local closed, found1 = pty_read_until(pty, "[+] You may want to know...", 3.0)
            if not found1 then H.fail("tldr PTY missing closed aside:\n" .. closed) end
            H.assert_not_has(closed, "TLDR stands", "tldr PTY leaked closed aside body")

            pty:write("r")
            local out2, found2 = pty_read_until(pty, "TLDR stands", 3.0)
            if not found2 then H.fail("tldr PTY did not expand aside:\n" .. out2) end

            pty:write("a")
            local out3, found3 = pty_read_until(pty, "[+] You may want to know...", 3.0)
            if not found3 then H.fail("tldr PTY did not collapse aside:\n" .. out3) end

            pty:write("]]]]]]]f")
            local out4, found4 = pty_read_until(pty, "tldr index: G", 3.0)
            if not found4 then H.fail("tldr PTY did not navigate to tldr index: G:\n" .. out4) end
        end)
        pty:write("q")
        pty:close(3.0)
        if not ok_pty then error(err_pty, 0) end
    end

    local tldr_tar = H.assert_ok(H.tam({ "tldr", "tar", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_re(tldr_tar, "^Guide > tldr pages > tar$", "tam tldr tar missing location trail", re.M)
    H.assert_has(tldr_tar, "[-C|--directory]", "tam tldr tar missing both-form option [-C|--directory]")
    H.assert_has(tldr_tar, "tldr:gzip", "tam tldr tar missing See also link to tldr:gzip")
    H.assert_has(tldr_tar, "tam:tldr", "tam tldr tar missing link back to tam:tldr")
    H.assert_has(tldr_tar, "index.html", "tam tldr tar missing link back to Guide index.html")

    local tldr_gc = H.assert_ok(H.tam({ "tldr", "git", "commit", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_re(tldr_gc, "^Guide > tldr pages > git-commit$", "multi-word tam tldr git commit failed", re.M)
    H.assert_has(tldr_gc, "[-a|--all]", "git-commit missing [-a|--all]")
    H.assert_has(tldr_gc, "stash@{0}", "git-commit nested braces {{stash@{0}}} failed")
    H.assert_has(tldr_gc, "{{literal}}", "git-commit escaped braces \\{\\{literal\\}\\} failed")

    local tldr_cat_l = H.assert_ok(H.tam({ "tldr", "cat", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_has(tldr_cat_l, "cat (linux)", "tam tldr cat did not prefer linux section")
    H.assert_has(tldr_cat_l, "tldr:common/cat", "tam tldr cat missing alternate platform link")

    local tldr_cat_c = H.assert_ok(H.tam({ "tldr", "--platform", "common", "cat", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_has(tldr_cat_c, "cat (common)", "tam tldr --platform common cat failed")
    H.assert_has(tldr_cat_c, "tldr:linux/cat", "tam tldr common/cat missing linux/cat link")

    local tldr_alias = H.assert_ok(H.tam({ "tldr", "ll", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_has(tldr_alias, "tldr:ls", "tam tldr alias page ll did not link to tldr:ls")

    local tldr_list = H.assert_ok(H.tam({ "tldr", "--list", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_re(tldr_list, "^Guide > tldr pages > tldr index$", "tam tldr --list missing location trail", re.M)
    H.assert_has(tldr_list, "tldr:common/tar", "tam tldr --list missing tar entry")

    local tldr_kw = H.assert_ok(H.tam({ "tldr", "--search", "Archiving", "--pipe" }, { env = tldr_only_env })).stdout
    H.assert_has(tldr_kw, "tldr:common/tar", "tam tldr --search Archiving did not find tar")

    local tldr_guide_env = H.env({ INFOPATH = infopath, TAM_KNOWLEDGE_DIR = guide_fix, TAM_TLDR_DIR = tldr_fix })
    local show_tldr = H.assert_ok(H.tam({ "show", "tldr:tar", "--pipe" }, { env = tldr_guide_env })).stdout
    H.assert_re(show_tldr, "^Guide > tldr pages > tar$", "tam show tldr:tar failed", re.M)

    local show_tldr_idx = H.assert_ok(H.tam({ "show", "tam:tldr", "--pipe" }, { env = tldr_guide_env })).stdout
    H.assert_re(show_tldr_idx, "^Guide > tldr pages$", "tam show tam:tldr failed", re.M)

    local tldr_help = H.assert_ok(H.tam({ "tldr", "--help" }, { env = info_env })).stdout
    H.assert_has(tldr_help, "tam tldr - view concise command-example pages", "tam tldr --help missing title")

    local rc_tldr_miss = H.tam({ "tldr", "no-such-tldr-cmd" }, { env = tldr_only_env }).code
    local rc_tldr_flag = H.tam({ "tldr", "--bad-flag" }, { env = tldr_only_env }).code
    H.assert_eq(rc_tldr_miss, 1, "expected exit 1 on missing tldr page, got " .. tostring(rc_tldr_miss))
    H.assert_eq(rc_tldr_flag, 2, "expected exit 2 on invalid tldr flag, got " .. tostring(rc_tldr_flag))

    H.pass("tam tldr subcommand, index discovery, option formatting, and hyperlinks")

    -- -------------------------------------------------------------------------
    -- Native Arch Wiki Subsystem (tam archwiki)
    -- -------------------------------------------------------------------------
    local aw_fix = H.tmp .. "/archwiki"
    assert(posix.makedirs(aw_fix .. "/Pacman"))
    assert(posix.write_file(aw_fix .. "/Arch_Linux.html", [[<!DOCTYPE html><html><head><title>Arch Linux - ArchWiki</title></head><body>
<nav id="mw-panel-toc"><button>Toggle</button>Sidebar TOC</nav>
<div id="mw-content-text" class="mw-body-content">
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>Arch Linux uses <a href="../en/Pacman.html">pacman</a> and <a href="https://kernel.org/">Linux</a>.</p>
<p>See <a href="#Principles">Principles</a> and <a href="../Special:Categories.html">Categories</a>.</p>
</div></div>
<div id="catlinks">Category: About Arch</div>
</body></html>
]]))
    assert(posix.write_file(aw_fix .. "/Pacman.html", [[<!DOCTYPE html><html><head><title>pacman - ArchWiki</title></head><body>
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>The pacman package manager for <a href="../en/Arch_Linux.html#Principles">Arch Linux</a>,
<a href="../en/Pacman/Package_signing.html">signing</a>,
<a href="https://man.archlinux.org/man/tamtest.1">tamtest(1)</a>, and
<a href="https://man.archlinux.org/man/missing_man_xyz.8">missing(8)</a>.</p>
</div>
<div id="catlinks">Category: Package management</div>
</body></html>
]]))
    assert(posix.write_file(aw_fix .. "/Pacman/Package_signing.html", [[<!DOCTYPE html><html><head><title>Pacman/Package signing - ArchWiki</title></head><body>
<div class="mw-content-ltr mw-parser-output" lang="en" dir="ltr">
<p>Subpage for <a href="../../en/Pacman.html">pacman</a>.</p>
</div></body></html>
]]))

    local aw_man = H.tmp .. "/aw_man"
    assert(posix.makedirs(aw_man .. "/man1"))
    assert(posix.write_file(aw_man .. "/man1/tamtest.1", ".TH TAMTEST 1\n.SH NAME\ntamtest \\- test\n"))

    local aw_env = H.env({ INFOPATH = infopath, TAM_ARCHWIKI_DIR = aw_fix })

    local tam_aw_bin = H.root .. "/bin/tam-archwiki"
    if not is_executable(tam_aw_bin) then
        H.fail("bin/tam-archwiki is missing or not executable")
    end
    local aw_wrap = H.assert_ok(H.run({ tam_aw_bin, "Pacman", "--pipe" }, { env = aw_env })).stdout
    H.assert_has(aw_wrap, "pacman package manager", "bin/tam-archwiki did not delegate to tam archwiki")

    local aw_landing = H.assert_ok(H.tam({ "archwiki", "--pipe" }, { env = aw_env })).stdout
    H.assert_re(aw_landing, "^Guide > Arch Wiki$", "tam archwiki landing missing location trail", re.M)
    H.assert_has(aw_landing, "tam:prompt:archwiki-open", "tam archwiki landing missing open prompt link")
    H.assert_has(aw_landing, "tam:prompt:archwiki-keyword", "tam archwiki landing missing keyword prompt link")
    H.assert_has(aw_landing, "tam:archwiki:list", "tam archwiki landing missing list link")

    local aw_page = H.assert_ok(H.tam({ "archwiki", "Arch", "Linux", "--pipe" }, { env = aw_env })).stdout
    H.assert_re(aw_page, "^Guide > Arch Wiki > Arch Linux$", "tam archwiki Arch Linux missing location trail", re.M)
    H.assert_has(aw_page, "archwiki:Pacman", "tam archwiki Arch Linux missing rewritten archwiki:Pacman link")
    H.assert_has(aw_page, "https://kernel.org/", "tam archwiki Arch Linux missing external link")
    H.assert_not_has(aw_page, "Sidebar TOC", "tam archwiki leaked sidebar TOC")
    H.assert_not_has(aw_page, "Category: About Arch", "tam archwiki leaked catlinks footer")

    local aw_list = H.assert_ok(H.tam({ "archwiki", "--list", "--pipe" }, { env = aw_env })).stdout
    H.assert_re(aw_list, "^Guide > Arch Wiki > Arch Wiki index$", "tam archwiki --list missing location trail", re.M)
    H.assert_has(aw_list, "archwiki:Pacman", "tam archwiki --list missing Pacman")
    local aw_page_line = find_line_number(aw_list, "^- Pacman$")
    local aw_bar_line = find_line_number(aw_list, "^All A B C")
    if not (aw_page_line and aw_bar_line and aw_page_line < aw_bar_line) then
        H.fail("tam archwiki --list A-Z bar must follow the page list")
    end

    local aw_kw = H.assert_ok(H.tam({ "archwiki", "--search", "Pacman", "--pipe" }, { env = aw_env })).stdout
    H.assert_has(aw_kw, "archwiki:Pacman", "tam archwiki --search Pacman failed")

    local aw_show_env = H.env({
        INFOPATH = infopath,
        MANPATH = aw_man,
        TAM_KNOWLEDGE_DIR = guide_fix,
        TAM_ARCHWIKI_DIR = aw_fix,
    })
    local show_aw = H.assert_ok(H.tam({ "show", "archwiki:Pacman", "--pipe" }, { env = aw_show_env })).stdout
    H.assert_re(show_aw, "^Guide > Arch Wiki > pacman$", "tam show archwiki:Pacman failed", re.M)
    H.assert_has(show_aw, "man:tamtest(1)", "tam archwiki failed to rewrite local man.archlinux.org link to man:")
    H.assert_has(show_aw, "https://man.archlinux.org/man/missing_man_xyz.8", "tam archwiki failed to preserve remote link for missing man page")

    local aw_guide_env = H.env({ INFOPATH = infopath, TAM_KNOWLEDGE_DIR = guide_fix, TAM_ARCHWIKI_DIR = aw_fix })
    local show_aw_sub = H.assert_ok(H.tam({ "show", "archwiki:Pacman/Package_signing", "--pipe" }, { env = aw_guide_env })).stdout
    H.assert_has(show_aw_sub, "Subpage for", "tam show archwiki subpage failed")
    H.assert_has(show_aw_sub, "archwiki:Pacman", "tam archwiki subpage ../../en/ link rewrite failed")

    local show_aw_broken = H.assert_ok(H.tam({ "show", "tam:archwiki:broken?target=Missing_Page&from=Pacman", "--pipe" }, { env = aw_guide_env })).stdout
    H.assert_has(show_aw_broken, "Broken internal link:", "tam:archwiki:broken missing message")
    H.assert_has(show_aw_broken, "archwiki:Pacman", "tam:archwiki:broken missing return link")
    H.assert_has(show_aw_broken, "tam:archwiki:keyword?query=Missing%20Page", "tam:archwiki:broken missing keyword search link")

    local show_aw_idx = H.assert_ok(H.tam({ "show", "tam:archwiki", "--pipe" }, { env = aw_guide_env })).stdout
    H.assert_re(show_aw_idx, "^Guide > Arch Wiki$", "tam show tam:archwiki failed", re.M)

    local aw_help = H.assert_ok(H.tam({ "archwiki", "--help" }, { env = info_env })).stdout
    H.assert_has(aw_help, "tam archwiki - browse offline Arch Wiki documentation", "tam archwiki --help missing title")

    local rc_aw_miss = H.tam({ "archwiki", "No_Such_Arch_Wiki_Page" }, { env = aw_env }).code
    local rc_aw_flag = H.tam({ "archwiki", "--bad-flag" }, { env = aw_env }).code
    H.assert_eq(rc_aw_miss, 1, "expected exit 1 on missing archwiki page, got " .. tostring(rc_aw_miss))
    H.assert_eq(rc_aw_flag, 2, "expected exit 2 on invalid archwiki flag, got " .. tostring(rc_aw_flag))

    H.pass("tam archwiki subcommand, index discovery, HTML extraction, and hyperlinks")

    -- -------------------------------------------------------------------------
    -- R1 step 1: breadcrumb/location href classification characterization
    -- -------------------------------------------------------------------------
    guide_fix = H.root .. "/tests/fixtures/guide"
    local loc_guide_env = H.env({ INFOPATH = infopath, TAM_KNOWLEDGE_DIR = guide_fix })
    local loc_aw_env = H.env({ INFOPATH = infopath, TAM_KNOWLEDGE_DIR = guide_fix, TAM_ARCHWIKI_DIR = aw_fix })

    local loc_guide = H.assert_ok(H.tam({ "show", "welcome", "--pipe" }, { env = loc_guide_env })).stdout
    H.assert_re(loc_guide, "^Guide > .*Welcome", "location: guide page", re.M)
    local loc_man = H.assert_ok(H.tam({ "show", "man:ls", "--pipe" }, { env = loc_guide_env })).stdout
    H.assert_re(loc_man, "^Guide > Man pages > ", "location: man: page", re.M)
    local loc_tldr = H.assert_ok(H.tam({ "show", "tldr:tar", "--pipe" }, { env = loc_guide_env })).stdout
    H.assert_re(loc_tldr, "^Guide > tldr pages > tar$", "location: tldr: page", re.M)
    local loc_tldr_view = H.assert_ok(H.tam({ "show", "tam:tldr:tar", "--pipe" }, { env = loc_guide_env })).stdout
    H.assert_re(loc_tldr_view, "^Guide > tldr pages > ", "location: tam:tldr: page", re.M)
    local loc_tldr_landing = H.assert_ok(H.tam({ "show", "tam:tldr", "--pipe" }, { env = loc_guide_env })).stdout
    H.assert_re(loc_tldr_landing, "^Guide > tldr pages$", "location: tam:tldr landing", re.M)
    local loc_aw = H.assert_ok(H.tam({ "show", "archwiki:Arch_Linux", "--pipe" }, { env = loc_aw_env })).stdout
    H.assert_re(loc_aw, "^Guide > Arch Wiki > Arch Linux$", "location: archwiki: page", re.M)
    local loc_aw_view = H.assert_ok(H.tam({ "show", "tam:archwiki:Arch_Linux", "--pipe" }, { env = loc_aw_env })).stdout
    H.assert_re(loc_aw_view, "^Guide > Arch Wiki > ", "location: tam:archwiki: page", re.M)
    local loc_aw_landing = H.assert_ok(H.tam({ "show", "tam:archwiki", "--pipe" }, { env = loc_aw_env })).stdout
    H.assert_re(loc_aw_landing, "^Guide > Arch Wiki$", "location: tam:archwiki landing", re.M)
    local loc_info_dir = H.assert_ok(H.tam({ "show", "info:dir", "--pipe" }, { env = info_env })).stdout
    H.assert_re(loc_info_dir, "^Guide > Info manuals$", "location: info:dir", re.M)
    local loc_info_manual = H.assert_ok(H.tam({ "show", "info:coreutils", "--pipe" }, { env = info_env })).stdout
    H.assert_re(loc_info_manual, "^Guide > Info manuals > coreutils$", "location: info:manual", re.M)
    local loc_info_node = H.assert_ok(H.tam({ "show", "info:coreutils/head invocation", "--pipe" }, { env = info_env })).stdout
    H.assert_re(loc_info_node, "^Guide > Info manuals > coreutils > coreutils: head invocation$", "location: info:manual/node", re.M)
    H.pass("R1 step 1 breadcrumb/location href classification characterization")

    -- -------------------------------------------------------------------------
    -- Shell completion scripts verification (Tamlinux supports bash)
    -- -------------------------------------------------------------------------
    local bash_comp = H.root .. "/completions/bash/tam"
    H.assert_ok(H.run({ "bash", "-n", bash_comp }, { env = info_env }), "bash completion syntax error")

    local function run_bash_comp(words_expr, cword)
        local script = string.format(
            'source "%s"\nCOMP_WORDS=(%s)\nCOMP_CWORD=%d\n_tam_completions\nprintf "%%s\\n" "${COMPREPLY[@]}"\n',
            bash_comp, words_expr, cword
        )
        return H.assert_ok(H.run({ "bash", "-c", script }, { env = info_env })).stdout
    end

    local bash_test = run_bash_comp('tam ""', 1)
    for _, tok in ipairs({ "show", "info", "tldr", "archwiki", "inspect", "check", "install", "search", "--help", "--terse", "--verbose" }) do
        H.assert_has(bash_test, tok, "bash completion missing " .. tok)
    end

    local bash_install_test = run_bash_comp('tam install ""', 2)
    for _, tok in ipairs({ "plan", "apply", "verify" }) do
        H.assert_has(bash_install_test, tok, "bash completion missing install " .. tok)
    end

    local bash_inspect_flags = run_bash_comp('tam inspect ""', 2)
    H.assert_has(bash_inspect_flags, "--json", "bash completion missing inspect --json")
    H.assert_has(bash_inspect_flags, "--check", "bash completion missing inspect --check")

    local bash_inspect_check_test = run_bash_comp('tam inspect --check ""', 3)
    H.assert_has(bash_inspect_check_test, "storage_btrfs", "bash completion missing inspect --check storage_btrfs")
    H.assert_has(bash_inspect_check_test, "privilege_pkexec", "bash completion missing inspect --check privilege_pkexec")

    local bash_check_tasks = run_bash_comp('tam check ""', 2)
    H.assert_has(bash_check_tasks, "storage_root_space", "bash completion missing check storage_root_space")
    H.assert_has(bash_check_tasks, "--json", "bash completion missing check --json")

    local bash_search_test = run_bash_comp('tam search ""', 2)
    H.assert_has(bash_search_test, "--json", "bash completion missing search --json")
    H.assert_has(bash_search_test, "--pipe", "bash completion missing search --pipe")

    local bash_explain_test = run_bash_comp('tam explain ""', 2)
    H.assert_has(bash_explain_test, "--level", "bash completion missing explain --level")

    local bash_whatis_test = run_bash_comp('tam whatis ""', 2)
    H.assert_has(bash_whatis_test, "--level", "bash completion missing whatis --level")

    local bash_level_test = run_bash_comp('tam explain --level ""', 3)
    for _, tok in ipairs({ "all", "novice", "learner", "expert" }) do
        H.assert_has(bash_level_test, tok, "bash completion missing level " .. tok)
    end
    for _, lvl in ipairs({ "0", "1", "2", "3" }) do
        H.assert_re(bash_level_test, "^" .. lvl .. "$", "bash completion missing level " .. lvl, re.M)
    end

    local bash_ask_test = run_bash_comp('tam ask ""', 2)
    for _, tok in ipairs({ "--model", "--server", "--json", "--pipe" }) do
        H.assert_has(bash_ask_test, tok, "bash completion missing ask " .. tok)
    end

    local bash_info_test = run_bash_comp('tam info ""', 2)
    for _, tok in ipairs({ "coreutils", "bash", "--pipe" }) do
        H.assert_has(bash_info_test, tok, "bash completion missing info " .. tok)
    end

    local bash_tldr_test = run_bash_comp('tam tldr ""', 2)
    for _, tok in ipairs({ "tar", "--list", "--pipe" }) do
        H.assert_has(bash_tldr_test, tok, "bash completion missing tldr " .. tok)
    end

    H.pass("static bash shell auto-completion script")

    -- -------------------------------------------------------------------------
    -- Milestone 9: Grounded ask surface, offline boundary, and non-interactive refusal
    -- -------------------------------------------------------------------------
    local top_help = H.assert_ok(H.tam({ "--help" }, { env = info_env })).stdout
    H.assert_has(top_help, "tam ask", "--help missing tam ask")

    -- Bare invocation missing question
    local ask_bare = H.tam({ "ask" }, { env = info_env, merge_stderr = true })
    H.assert_eq(ask_bare.code, 2, "expected bare tam ask exit 2, got " .. tostring(ask_bare.code))
    H.assert_has(ask_bare.stdout, "missing question", "bare tam ask did not report missing question")

    -- tam ask --help / -h
    H.assert_has(H.assert_ok(H.tam({ "ask", "--help" }, { env = info_env })).stdout, "Usage:", "tam ask --help missing usage")
    H.assert_has(H.assert_ok(H.tam({ "ask", "-h" }, { env = info_env })).stdout, "Usage:", "tam ask -h missing usage")

    -- Non-interactive refusal when server is unreachable (exit code 2)
    local ask_refusal = H.tam(
        { "ask", "--server", "http://127.0.0.1:59999", "--pipe", "what is a pipeline" },
        { env = info_env, merge_stderr = true }
    )
    H.assert_eq(ask_refusal.code, 2, "expected exit 2 on unreachable server under --pipe, got " .. tostring(ask_refusal.code))
    H.assert_has(
        ask_refusal.stdout,
        "tam: ask requires a local model; run interactively to fetch or start Ollama",
        "unexpected refusal message: " .. ask_refusal.stdout
    )

    if os.getenv("TAM_TEST_SKIP_OLLAMA") == "1" then
        H.pass("tam ask live-server checks explicitly skipped for source validation")
    elseif tcp_probe("127.0.0.1", 11434, 1.0) then
        -- Grounding miss on unrelated topic
        local ask_miss_out = H.assert_ok(H.tam({ "ask", "--server", "http://127.0.0.1:11434", "what is the capital of Mars" }, { env = info_env })).stdout
        H.assert_has(ask_miss_out, "Not found in Tamlinux guide.", "missing 'Not found' in miss output")
        H.assert_has(ask_miss_out, "Sources: (none)", "missing 'Sources: (none)' in miss output")

        -- Grounding miss with --json
        local ask_json_miss = H.assert_ok(H.tam({ "ask", "--json", "--server", "http://127.0.0.1:11434", "what is the capital of Mars" }, { env = info_env })).stdout
        H.assert_has(ask_json_miss, '"grounded": false', "json miss missing grounded: false")
        H.assert_has(ask_json_miss, '"sources": []', "json miss missing empty sources array")

        -- Live inference query with default model (qwen2.5-coder:1.5b)
        local ask_live_out = H.assert_ok(H.tam({ "ask", "--pipe", "what is a pipeline" }, { env = info_env })).stdout
        H.assert_re(ask_live_out, "pipeline", "live answer missing pipeline text", re.I)
        H.assert_re(ask_live_out, "Sources:", "live answer missing Sources:", re.I)

        -- Live query with --json asserts default qwen2.5-coder:1.5b
        local ask_live_json = H.assert_ok(H.tam({ "ask", "--json", "--pipe", "what is a pipeline" }, { env = info_env })).stdout
        H.assert_has(ask_live_json, '"grounded": true', "live json missing grounded: true")
        H.assert_has(ask_live_json, "shell/pipelines.html", "live json missing shell/pipelines.html source")
        H.assert_has(ask_live_json, "qwen2.5-coder:1.5b", "live json missing qwen2.5-coder:1.5b model")

        -- Live query with explicit model override (--model llama3.2:1b)
        local ask_llama_json = H.assert_ok(H.tam({ "ask", "--model", "llama3.2:1b", "--json", "--pipe", "what is a pipeline" }, { env = info_env })).stdout
        H.assert_has(ask_llama_json, "llama3.2:1b", "explicit model json missing llama3.2:1b model")

        -- Reading question from stdin via '-'
        local ask_stdin_out = H.assert_ok(H.tam({ "ask", "--pipe", "-" }, { env = info_env, stdin = "how do I view background jobs?\n" })).stdout
        H.assert_re(ask_stdin_out, "job", "stdin answer missing job text", re.I)
        H.assert_re(ask_stdin_out, "Sources:", "stdin answer missing Sources:", re.I)

        -- Piped output has no escape sequences
        H.assert_not_has(ask_live_out, esc, "piped ask output contains escape sequences")

        H.pass("tam ask grounded retrieval, local server client, and non-interactive refusal")
    else
        H.pass("tam ask offline boundary and non-interactive refusal")
        io.stdout:write("skip - tam ask live-server checks (no Ollama at 127.0.0.1:11434)\n")
        io.stdout:flush()
    end

    -- -------------------------------------------------------------------------
    -- Shell sandbox disclosure, live cursor, virtual filesystem, and pipe rendering
    -- -------------------------------------------------------------------------
    local sb_guide = H.tmp .. "/sb_guide"
    assert(posix.copytree(H.root .. "/tests/fixtures/guide", sb_guide))
    assert(posix.copy_file(H.root .. "/tests/fixtures/sandbox.html", sb_guide .. "/sandbox.html"))

    local sb_pipe = H.assert_ok(H.tam(
        { "show", "page:sandbox.html", "--pipe" },
        { env = H.env({ TAM_KNOWLEDGE_DIR = sb_guide }) }
    )).stdout
    H.assert_has(sb_pipe, "[-] Flags Practice", "sandbox pipe missing title")
    H.assert_has(sb_pipe, "Practice commands in this sandbox", "sandbox pipe missing simulation disclaimer")
    H.assert_has(sb_pipe, "| Goals", "sandbox pipe missing goals heading")
    H.assert_has(sb_pipe, "[ ] List hidden files with ls -a", "sandbox pipe missing goal")
    H.pass("sandbox pipe shows the exercise")

    -- Interactive sandbox PTY checks
    do
        local function read_frame(pty, timeout_sec)
            return pty:read_available(timeout_sec or 3.0, 0.15)
        end

        local function cursor_position(frame)
            local moves = re.findall("\\x1b\\[(\\d+);(\\d+)H", frame)
            if #moves == 0 then
                H.fail("missing cursor position in sandbox frame")
            end
            local last = moves[#moves]
            return tonumber(last[1]), tonumber(last[2])
        end

        local function assert_input_focus(frame, prompt_column)
            local row, col = cursor_position(frame)
            local rendered_input = string.format("\027[%d;1H", row)
            local pos = rfind_literal(frame, rendered_input)
            if not pos then
                H.fail("cursor is off the drawn input row")
            end
            local tail = frame:sub(pos + #rendered_input)
            local cursor_tok = string.format("\027[%d;%dH", row, col)
            local cpos = tail:find(cursor_tok, 1, true)
            local prompt_row = cpos and tail:sub(1, cpos - 1) or tail
            H.assert_has(prompt_row, "\027[48;5;236m", "prompt has no attention tint")
            H.assert_has(strip_ansi(prompt_row), "you@tamlinux:~ $ ", "cursor is off prompt")
            H.assert_eq(col, prompt_column, string.format("cursor col mismatch at row %d", row))
            return row
        end

        local pty = H.pty_run({ "show", "page:sandbox.html" }, {
            rows = 12,
            cols = 90,
            env = H.env({
                TERM = "xterm-256color",
                TAM_KNOWLEDGE_DIR = sb_guide,
                XDG_CONFIG_HOME = H.tmp,
                XDG_STATE_HOME = H.tmp,
                XDG_DATA_HOME = H.tmp,
            }),
        })
        local ok, err = pcall(function()
            local out = read_frame(pty)
            local plain = strip_ansi(out)
            local closed = "[+] Sandbox: Flags Practice (-> to try)"
            H.assert_has(plain, closed, "sandbox initial draw missing closed prompt")
            H.assert_not_has(plain, "Goals", "sandbox initial draw leaked Goals")
            H.assert_not_has(plain, "you@tamlinux:", "sandbox initial draw leaked prompt")

            -- Navigate with the attention line, pass the sandbox, and return to open it.
            pty:write(string.rep("\027[B", 4))
            out = read_frame(pty)
            H.assert_not_has(out, "\027[3 q", "sandbox cursor shown before opening")
            H.assert_not_has(strip_ansi(out), "[-] Flags Practice", "sandbox opened prematurely")

            pty:write("\027[B\027[A\r")
            out = read_frame(pty)
            H.assert_has(strip_ansi(out), "[-] Flags Practice", "sandbox did not open")
            H.assert_has(out, "\027[3 q", "sandbox missing bar/underline cursor shape")
            H.assert_has(out, "\027[?12;25h", "sandbox missing cursor show sequence")

            local prompt_col = #" | you@tamlinux:~ $ " + 1
            local opened_row = assert_input_focus(out, prompt_col)
            local border = re.search(
                string.format("\\x1b\\[%d;1H(.*?)(?=\\x1b\\[\\d+;\\d+H)", opened_row + 1),
                out,
                re.S
            )
            if not (border and re.match(" +\\+-+\\+", strip_ansi(border:group(1)))) then
                H.fail("sandbox bottom border is offscreen")
            end
            plain = strip_ansi(out)
            H.assert_has(plain, "Playing in sandbox -- Esc to close")
            H.assert_has(plain, "Practice commands in this sandbox -- Esc to close")
            H.assert_has(plain, "Type a command, then press Return or Enter")
            H.assert_has(plain, "| Goals")
            H.assert_has(plain, "[ ] List hidden files with ls -a")

            pty:resize(24, 90)
            opened_row = assert_input_focus(read_frame(pty), prompt_col)

            -- Moving Left within input moves only the insertion point.
            pty:write("ls -a")
            out = read_frame(pty)
            assert_input_focus(out, prompt_col + 5)
            pty:write("\027[D")
            out = read_frame(pty)
            local r_left, c_left = cursor_position(out)
            H.assert_eq(r_left, opened_row, "Left arrow changed row")
            H.assert_eq(c_left, prompt_col + 4, "Left arrow did not move cursor left by 1")

            -- Running the command moves the attention line and cursor to the new prompt.
            pty:write("\r")
            out = read_frame(pty)
            plain = strip_ansi(out)
            H.assert_has(plain, ".bashrc", "sandbox ls -a missing .bashrc")
            H.assert_has(plain, "[x] List hidden files with ls -a", "sandbox goal not checked off")
            if not (out:find("38;5;81m", 1, true) or out:find(";81m", 1, true)) then
                H.fail("missing flag highlight color for -a")
            end
            if not (out:find("38;5;221m", 1, true) or out:find(";221m", 1, true)) then
                H.fail("missing command highlight color for ls")
            end
            local next_row = assert_input_focus(out, prompt_col)
            if not (next_row > opened_row) then
                H.fail("new sandbox prompt row did not advance")
            end

            -- Mutating command stays in memory.
            local real_target = H.tmp .. "/should_not_exist_on_disk"
            pty:write("touch " .. real_target .. "\r")
            read_frame(pty)
            if posix.exists(real_target) then
                H.fail("sandbox touched the real filesystem!")
            end

            -- Resize through a short viewport and keep the cursor on the active input.
            pty:resize(10, 36)
            out = read_frame(pty)
            local resized_row = assert_input_focus(out, prompt_col)
            if resized_row > 7 then
                H.fail("cursor landed below the content")
            end
            pty:write("echo " .. string.rep("x", 48))
            out = read_frame(pty)
            H.assert_eq(assert_input_focus(out, 33), resized_row, "long input shifted resized row")

            pty:resize(24, 90)
            read_frame(pty)
            pty:write("\021")

            -- Esc collapses and restores the title. Right Arrow reopens with progress.
            pty:write("\027")
            out = read_frame(pty)
            H.assert_has(strip_ansi(out), closed, "Esc did not collapse sandbox")
            H.assert_has(out, "\027[?25l", "Esc did not hide cursor")
            H.assert_has(out, "\027[2 q", "Esc did not restore cursor shape")

            pty:write("\027[C")
            out = read_frame(pty)
            H.assert_has(strip_ansi(out), "[x] List hidden files with ls -a", "Right Arrow did not preserve progress")
            assert_input_focus(out, prompt_col)

            pty:write("\027[D")
            out = read_frame(pty)
            H.assert_has(strip_ansi(out), closed, "Left Arrow on empty input did not collapse sandbox")
            H.assert_has(out, "\027[?25l", "Left Arrow collapse did not hide cursor")
            H.assert_has(out, "\027[2 q", "Left Arrow collapse did not restore cursor shape")

            pty:write("q")
        end)
        local rc = pty:close(3.0)
        if not ok then error(err, 0) end
        H.assert_eq(rc, 0, "sandbox pager exited with " .. tostring(rc))
        H.pass("interactive sandbox PTY: disclosure, cursor position, resize, progress and VFS isolation")
    end

    -- -------------------------------------------------------------------------
    -- Embedded tam:start action PTY
    -- -------------------------------------------------------------------------
    local start_guide = H.tmp .. "/start_guide"
    assert(posix.copytree(H.root .. "/tests/fixtures/guide", start_guide))
    assert(posix.write_file(start_guide .. "/start.html", [[<!DOCTYPE html>
<html>
<head><title>Start Action</title><meta name="level" content="novice"></head>
<body>
<h1>Start Action</h1>
<p>Ready to <a href="tam:start">start using</a> your workstation?</p>
</body>
</html>
]]))

    do
        local pty = H.pty_run({ "show", "page:start.html" }, {
            rows = 24,
            cols = 90,
            env = H.env({
                TERM = "xterm-256color",
                TAM_KNOWLEDGE_DIR = start_guide,
                START_MENU = H.root .. "/data/start/menu.json",
                XDG_CONFIG_HOME = H.tmp,
                XDG_STATE_HOME = H.tmp,
                XDG_DATA_HOME = H.tmp,
            }),
        })
        local ok, err = pcall(function()
            local out, found = pty_read_until(pty, "Start Action", 3.0, strip_ansi)
            if not found then H.fail("initial draw missing title: " .. strip_ansi(out)) end

            pty:write("\t")
            out, found = pty_read_until(pty, "-> tam:start", 3.0, strip_ansi)
            if not found then H.fail("Tab did not select tam:start: " .. strip_ansi(out)) end

            pty:write("\r")
            out, found = pty_read_until(pty, "Start graphical desktop shell", 3.0, strip_ansi)
            if not found then H.fail("tam start menu did not render: " .. strip_ansi(out)) end

            pty:write("\027")
            out, found = pty_read_until(pty, "Press any key to return to the guide...", 3.0, strip_ansi)
            if not found then H.fail("missing return prompt: " .. strip_ansi(out)) end

            pty:write("\r")
            out, found = pty_read_until(pty, "back from", 3.0, strip_ansi)
            if not found then H.fail("expected return status, got: " .. strip_ansi(out)) end

            pty:write("q")
        end)
        local rc = pty:close(3.0)
        if not ok then error(err, 0) end
        H.assert_eq(rc, 0, "tam:start pager exited with " .. tostring(rc))
        H.pass("tam:start PTY: suspends pager, runs built-in tam start, resumes pager")
    end

    -- -------------------------------------------------------------------------
    -- B2: tam where must not claim nonexistent paths by prefix alone.
    -- -------------------------------------------------------------------------
    do
        local b2dir = assert(posix.mkdtemp("tam-b2-", H.tmp))
        local ok, err = pcall(function()
            assert(posix.makedirs(b2dir .. "/state/manifests"))
            assert(posix.makedirs(b2dir .. "/bin"))
            assert(posix.write_file(b2dir .. "/state/active.json", '{"current":"aaaaaaaaaaaaaaaaaaaaaaaa"}\n'))
            assert(posix.write_file(
                b2dir .. "/state/manifests/aaaaaaaaaaaaaaaaaaaaaaaa.json",
                '{"usr/share/doc/tamlinux/manifest-owned.txt":{"path":"usr/share/doc/tamlinux/manifest-owned.txt"}}\n'
            ))
            local pacman_bin = b2dir .. "/bin/pacman"
            assert(posix.write_file(pacman_bin, [[#!/bin/sh
if [ "$1" = "-Qo" ]; then
  echo "pacman-fixture $3"
  exit 0
fi
exit 1
]]))
            assert(posix.chmod(pacman_bin, tonumber("755", 8)))
            assert(posix.write_file(b2dir .. "/unowned-child.txt", ""))

            local b2_env = H.env({
                TAM_STATE_DIR = b2dir .. "/state",
                PATH = b2dir .. "/bin:" .. (H.base_env.PATH or "/usr/bin:/bin"),
            })

            -- Missing child under a known cultivar directory must not be claimed.
            local res_missing = H.tam({ "where", "/usr/share/doc/tamlinux/definitely-not-real-b2" }, { env = b2_env, merge_stderr = true })
            H.assert_not_has(res_missing.stdout, "owned by tamlinux", "B2: missing child under cultivar dir claimed as owned")
            H.pass("B2: missing cultivar child is not claimed by prefix")

            -- Existing unowned child falls through to native package lookup fixture.
            local res_unowned = H.tam({ "where", b2dir .. "/unowned-child.txt" }, { env = b2_env, merge_stderr = true })
            H.assert_has(res_unowned.stdout, "pacman-fixture", "B2: existing unowned child did not use native package lookup fixture")
            H.assert_not_has(res_unowned.stdout, "owned by tamlinux", "B2: existing unowned child claimed as owned by tamlinux")
            H.pass("B2: existing unowned child uses native package lookup")

            -- Known manifest member is owned by tamlinux.
            local res_manifest = H.assert_ok(
                H.tam({ "where", "/usr/share/doc/tamlinux/manifest-owned.txt" }, { env = b2_env, merge_stderr = true }),
                "B2: tam where failed on known manifest member"
            )
            H.assert_has(res_manifest.stdout, "owned by tamlinux", "B2: known manifest member not reported as owned")
            H.pass("B2: known manifest member is reported as owned")
        end)
        posix.rmtree(b2dir)
        if not ok then error(err, 0) end
    end

    -- -------------------------------------------------------------------------
    -- B3: tam:search address parsing must preserve query boundaries.
    -- -------------------------------------------------------------------------
    local b3_env = H.env({ TAM_KNOWLEDGE_DIR = H.root .. "/tests/fixtures/guide" })

    local b3_base = H.assert_ok(H.tam({ "show", "--pipe", "tam:search?query=pipelines" }, { env = b3_env })).stdout
    local b3_frag = H.assert_ok(H.tam({ "show", "--pipe", "tam:search?query=pipelines#details" }, { env = b3_env })).stdout
    H.assert_eq(b3_frag, b3_base, "B3: fragment changed tam:search query")
    H.pass("B3: fragment does not change tam:search query")

    local b3_url = H.assert_ok(H.tam({ "show", "--pipe", "tam:search?query=https://example.invalid" }, { env = b3_env })).stdout
    H.assert_has(b3_url, "Guide Search", "B3: literal URL query misrouted")
    H.pass("B3: literal URL query reaches Guide Search")

    local b3_urlenc = H.assert_ok(H.tam({ "show", "--pipe", "tam:search?query=https%3A%2F%2Fexample.invalid" }, { env = b3_env })).stdout
    H.assert_has(b3_urlenc, "Guide Search", "B3: percent-encoded URL query misrouted")
    H.pass("B3: percent-encoded URL query reaches Guide Search")

    local b3_encdelim = H.assert_ok(H.tam({ "show", "--pipe", "tam:search?query=pipe%26line" }, { env = b3_env })).stdout
    H.assert_has(b3_encdelim, "Results for pipe&line", "B3: encoded delimiter not preserved in query")
    H.pass("B3: encoded delimiter preserved in tam:search query")

    -- B3 pager entry point: initial address with fragment reaches Guide Search.
    do
        local pty = H.pty_run({ "show", "tam:search?query=pipelines#details" }, {
            rows = 24,
            cols = 80,
            env = H.env({
                TAM_KNOWLEDGE_DIR = H.root .. "/tests/fixtures/guide",
                TERM = "xterm-256color",
            }),
        })
        local text = pty_read_until(pty, "Results for pipelines", 3.0)
        pty:write("q")
        pty:close(2.0)
        local plain = re.sub("\\x1b\\[[0-9;?]*[A-Za-z]|\\x1b\\([A-Za-z0-9]", "", text)
        H.assert_has(plain, "Results for pipelines", "B3: pager entry point missing Results for pipelines")
        H.assert_not_has(plain, "pipelines#details", "B3: pager entry point leaked #details fragment")
        H.pass("B3: pager entry point handles tam:search fragment")
    end

    io.stdout:write("All tam command tests passed.\n")
    io.stdout:flush()

    -- Final library discovery unit test
    local lib_disc_lua = H.root .. "/tests/test_library_discovery.lua"
    if posix.is_file(lib_disc_lua) then
        local res = H.run({ "luajit", lib_disc_lua }, { cwd = H.root, env = H.base_env, merge_stderr = true })
        H.assert_ok(res, "tests/test_library_discovery.lua failed")
    else
        local res = H.run({ "python3", "-B", "-m", "unittest", "-q", "tests.test_library_discovery" }, { cwd = H.root, env = H.base_env, merge_stderr = true })
        H.assert_ok(res, "tests.test_library_discovery failed")
    end
end
