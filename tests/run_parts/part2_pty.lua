-- tests/run_parts/part2_pty.lua: Interactive PTY pager tests (ported from run.sh lines 490-2640).
local ffi = require("ffi")
local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local re = require("tam.re")

local C = posix.C

local function split_lit(s, sep)
    local out = {}
    local pos = 1
    while true do
        local i, j = s:find(sep, pos, true)
        if not i then
            out[#out + 1] = s:sub(pos)
            break
        end
        out[#out + 1] = s:sub(pos, i - 1)
        pos = j + 1
    end
    return out
end

local function split_first(s, sep)
    local i = s:find(sep, 1, true)
    if not i then return s end
    return s:sub(1, i - 1)
end

local function rsplit_last(s, sep)
    local pos = 1
    local last_j = nil
    while true do
        local i, j = s:find(sep, pos, true)
        if not i then break end
        last_j = j
        pos = j + 1
    end
    if not last_j then return s end
    return s:sub(last_j + 1)
end

local function rfind_lit(s, needle, end_pos)
    local sub = end_pos and s:sub(1, end_pos) or s
    local pos = 1
    local last_i = nil
    while true do
        local i = sub:find(needle, pos, true)
        if not i then break end
        last_i = i
        pos = i + 1
    end
    return last_i
end

local function count_lit(s, needle)
    local n, pos = 0, 1
    while true do
        local i, j = s:find(needle, pos, true)
        if not i then break end
        n = n + 1
        pos = j + 1
    end
    return n
end

local function trim(s)
    return (s or ""):match("^%s*(.-)%s*$")
end

local function starts_with(s, prefix)
    return s:sub(1, #prefix) == prefix
end

local function first_word(s)
    return s:match("^%s*(%S+)") or ""
end

local SGR_RE = re.compile("\x1b\\[[0-9;]*m")
local ANSI_RE = re.compile("\x1b(?:\\[[0-?]*[ -/]*[@-~]|[()][0-~])")

local function strip_sgr(s)
    return SGR_RE:sub("", s)
end

local function strip_ansi(s)
    return ANSI_RE:sub("", s)
end

-- Minimal PTY wrapper supporting piped stdin while /dev/tty remains the slave PTY.
local StdinPty = {}
StdinPty.__index = StdinPty

function StdinPty:write(data)
    local ptr = ffi.cast("const char *", data)
    local off, rem = 0, #data
    while rem > 0 do
        local n = tonumber(C.write(self.fd, ptr + off, rem))
        if n > 0 then
            off = off + n
            rem = rem - n
        elseif n < 0 and (ffi.errno() == posix.EAGAIN or ffi.errno() == posix.EINTR) then
            posix.sleep(0.002)
        else
            return false
        end
    end
    return true
end

function StdinPty:read_available(timeout_sec, idle_sec)
    timeout_sec = timeout_sec or 1.5
    idle_sec = idle_sec or 0.08
    local chunks = {}
    local buf = ffi.new("char[65536]")
    local deadline = posix.monotonic() + timeout_sec
    local pfd = ffi.new("struct pollfd[1]")
    pfd[0].fd = self.fd
    pfd[0].events = posix.POLLIN
    local got_any = false
    while true do
        local now = posix.monotonic()
        if now >= deadline then break end
        local wait_s = got_any and math.min(idle_sec, deadline - now) or (deadline - now)
        local rc = C.poll(pfd, 1, math.max(1, math.floor(wait_s * 1000)))
        if rc > 0 then
            local n = tonumber(C.read(self.fd, buf, 65536))
            if n > 0 then
                chunks[#chunks + 1] = ffi.string(buf, n)
                got_any = true
            elseif n == 0 then
                break
            elseif ffi.errno() ~= posix.EAGAIN and ffi.errno() ~= posix.EINTR then
                break
            end
        elseif rc == 0 then
            if got_any then break end
        elseif ffi.errno() ~= posix.EINTR then
            break
        end
    end
    return table.concat(chunks)
end

function StdinPty:close(wait_sec)
    if self.closed then return self.exit_code or 0 end
    self.closed = true
    local st = ffi.new("int[1]")
    local deadline = posix.monotonic() + (wait_sec or 1.0)
    local reaped = false
    while posix.monotonic() < deadline do
        local r = C.waitpid(self.pid, st, posix.WNOHANG)
        if r == self.pid then reaped = true; break end
        posix.sleep(0.01)
    end
    if not reaped then
        C.kill(self.pid, posix.SIGTERM)
        posix.sleep(0.05)
        if C.waitpid(self.pid, st, posix.WNOHANG) ~= self.pid then
            C.kill(self.pid, posix.SIGKILL)
            C.waitpid(self.pid, st, 0)
        end
    end
    C.close(self.fd)
    local sig = bit.band(st[0], 0x7f)
    self.exit_code = (sig == 0) and bit.rshift(bit.band(st[0], 0xff00), 8) or -sig
    return self.exit_code
end

local function pty_spawn_stdin(argv, opts)
    opts = opts or {}
    if opts.stdin == nil then
        return proc.pty_spawn(argv, opts)
    end
    local rows = opts.rows or 24
    local cols = opts.cols or 80
    local master = C.posix_openpt(bit.bor(posix.O_RDWR, posix.O_NOCTTY))
    assert(master >= 0, "posix_openpt failed: " .. posix.strerror())
    assert(C.grantpt(master) == 0, "grantpt failed")
    assert(C.unlockpt(master) == 0, "unlockpt failed")
    local slave_name_ptr = C.ptsname(master)
    assert(slave_name_ptr ~= nil, "ptsname failed")
    local slave_name = ffi.string(slave_name_ptr)

    local ws = ffi.new("struct winsize", { rows, cols, 0, 0 })
    C.ioctl(master, posix.TIOCSWINSZ, ws)

    local in_pipe = ffi.new("int[2]")
    assert(C.pipe(in_pipe) == 0, "pipe failed")
    local data = opts.stdin
    if #data > 0 then
        local ptr = ffi.cast("const char *", data)
        local off, rem = 0, #data
        while rem > 0 do
            local n = tonumber(C.write(in_pipe[1], ptr + off, rem))
            if n > 0 then
                off = off + n
                rem = rem - n
            elseif n < 0 and ffi.errno() == posix.EINTR then
                -- retry
            else
                break
            end
        end
    end
    C.close(in_pipe[1])

    local env = opts.env
    local pid = C.fork()
    if pid < 0 then
        C.close(in_pipe[0])
        C.close(master)
        error("fork failed: " .. posix.strerror())
    elseif pid == 0 then
        C.close(master)
        C.setsid()
        local slave = C.open(slave_name, posix.O_RDWR)
        if slave < 0 then C._exit(127) end
        C.ioctl(slave, posix.TIOCSCTTY, ffi.cast("int", 0))
        C.ioctl(slave, posix.TIOCSWINSZ, ws)
        C.dup2(in_pipe[0], 0)
        C.close(in_pipe[0])
        C.dup2(slave, 1)
        C.dup2(slave, 2)
        if slave > 2 then C.close(slave) end

        local n = #argv
        local cargv = ffi.new("char*[?]", n + 1)
        local keep_a = {}
        for i = 1, n do
            local s = tostring(argv[i])
            local b = ffi.new("char[?]", #s + 1)
            ffi.copy(b, s)
            keep_a[i] = b
            cargv[i - 1] = b
        end
        cargv[n] = nil

        if env then
            local elist = {}
            for k, v in pairs(env) do
                if v ~= nil then elist[#elist + 1] = tostring(k) .. "=" .. tostring(v) end
            end
            local cenv = ffi.new("char*[?]", #elist + 1)
            local keep_e = {}
            for i = 1, #elist do
                local s = elist[i]
                local b = ffi.new("char[?]", #s + 1)
                ffi.copy(b, s)
                keep_e[i] = b
                cenv[i - 1] = b
            end
            cenv[#elist] = nil
            C.execve(argv[1], cargv, cenv)
            local _ = keep_e
        else
            C.execv(argv[1], cargv)
        end
        local _ = keep_a
        C._exit(127)
    end

    C.close(in_pipe[0])
    local fl = C.fcntl(master, posix.F_GETFL, 0)
    if fl >= 0 then
        C.fcntl(master, posix.F_SETFL, ffi.cast("int", bit.bor(fl, posix.O_NONBLOCK)))
    end
    return setmetatable({ pid = pid, fd = master, closed = false }, StdinPty)
end

return function(H)
    local fixtures = H.root .. "/tests/fixtures"
    local guide = fixtures .. "/guide"
    local tldr = fixtures .. "/tldr"

    local function check(cond, msg)
        if not cond then H.fail(msg) end
    end

    local function spawn_tam(args, corpus, opts)
        opts = opts or {}
        local env_extra = { TAM_KNOWLEDGE_DIR = corpus, TERM = "xterm-256color" }
        if opts.extra_env then
            for k, v in pairs(opts.extra_env) do env_extra[k] = v end
        end
        local argv = { H.TAM }
        for i = 1, #args do argv[#argv + 1] = args[i] end
        return pty_spawn_stdin(argv, {
            rows = opts.rows or 24,
            cols = opts.cols or 160,
            env = H.env(env_extra, opts.unset),
            stdin = opts.stdin,
        })
    end

    -- =========================================================================
    -- 1. Pager link navigation: Tab and ] forward, Shift-Tab and [ backward
    -- =========================================================================
    do
        local p = spawn_tam({ "show" }, fixtures .. "/link-cycle")
        local last_target = ""
        local function send_and_get_target(key)
            p:read_available(0.002, 0.001)
            p:write(key)
            local buf = p:read_available(0.04, 0.005)
            local lines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[22;1H")) do
                if l:find("->", 1, true) then lines[#lines + 1] = l end
            end
            if #lines == 0 then return last_target end
            local after = split_first(rsplit_last(lines[#lines], "->"), "\x1b")
            last_target = first_word(after)
            return last_target
        end

        p:read_available(0.1, 0.01)
        -- 1. ] from no selection selects the first link, exactly like Tab
        H.assert_eq(send_and_get_target("]"), "first.html", "expected first.html")
        -- 2. [ from first link wraps backward to last link, exactly like Shift-Tab
        H.assert_eq(send_and_get_target("["), "info:dir", "expected info:dir")
        -- 3. ] forward wraps back to first link
        H.assert_eq(send_and_get_target("]"), "first.html", "expected first.html")
        -- 4. Tab forward selects second link
        H.assert_eq(send_and_get_target("\t"), "second.html", "expected second.html")
        -- 5. [ circulates backward to first link
        H.assert_eq(send_and_get_target("["), "first.html", "expected first.html")
        -- 6. Shift-Tab from first link wraps backward to last link
        H.assert_eq(send_and_get_target("\x1b[Z"), "info:dir", "expected info:dir")
        -- 7. Shift-Tab variants (CSI 1;2Z, Kitty 9;2u, modifyOtherKeys 27;2;9~)
        H.assert_eq(send_and_get_target("\x1b[1;2Z"), "tam:man", "expected tam:man")
        H.assert_eq(send_and_get_target("\x1b[9;2u"), "docs/help.html", "expected docs/help.html")
        H.assert_eq(send_and_get_target("\x1b[27;2;9~"), "tam:topics", "expected tam:topics")
        -- 8. N with no search active leaves the selected link unchanged
        H.assert_eq(send_and_get_target("N"), "tam:topics", "expected tam:topics")
        -- 9. [ moves backward to previous link
        H.assert_eq(send_and_get_target("["), "tam:search", "expected tam:search")
        -- 10. ] moves forward to next link
        H.assert_eq(send_and_get_target("]"), "tam:topics", "expected tam:topics")

        p:write("q")
        p:close()
        H.pass("pager link navigation: Tab and ] forward, Shift-Tab and [ backward circulation")
    end

    -- =========================================================================
    -- 2. Pager home-row keys (D175) and Info dir rebind to i
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "nav-grid" }, fixtures)

        local function send_and_get_target(key)
            p:read_available(0.002, 0.001)
            p:write(key)
            local buf = p:read_available(0.04, 0.005)
            local lines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[22;1H")) do
                if l:find("->", 1, true) then lines[#lines + 1] = l end
            end
            if #lines == 0 then return "" end
            local after = split_first(rsplit_last(lines[#lines], "->"), "\x1b")
            return trim(split_first(after, "  "))
        end

        local function send_and_get_state(key)
            p:read_available(0.002, 0.001)
            p:write(key)
            local buf = p:read_available(0.04, 0.005)
            local lines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[23;1H")) do
                if l:find("|", 1, true) then lines[#lines + 1] = l end
            end
            local last = #lines > 0 and split_first(lines[#lines], "\x1b[K") or ""
            local pos = ""
            if last:find("|", 1, true) then
                local parts = split_lit(last, "|")
                pos = trim(parts[2] or "")
            end
            local slines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[22;1H")) do
                if l:find("]", 1, true) then slines[#slines + 1] = l end
            end
            local slast = #slines > 0 and split_first(slines[#slines], "\x1b[K") or ""
            local msg = ""
            local _end = rfind_lit(slast, "]")
            if _end then
                local _start = rfind_lit(slast, "[", _end - 1)
                if _start then
                    msg = slast:sub(_start + 1, _end - 1)
                end
            end
            return pos, msg
        end

        p:read_available(0.1, 0.01)
        -- k moves the attention line down one row; the first link row catches tl.html.
        H.assert_eq(send_and_get_target("k"), "", "first k should hit blank row")
        H.assert_eq(send_and_get_target("k"), "tl.html", "expected k to reach the first link row")

        -- ] selects next link (tr.html), [ selects previous link (tl.html); both circulate across all links.
        H.assert_eq(send_and_get_target("]"), "tr.html")
        H.assert_eq(send_and_get_target("["), "tl.html")
        H.assert_eq(send_and_get_target("["), "index.html", "expected [ to move to breadcrumb link index.html")
        H.assert_eq(send_and_get_target("["), "br.html", "expected [ to wrap backward to last link br.html")
        H.assert_eq(send_and_get_target("]"), "index.html", "expected ] to wrap forward to breadcrumb link index.html")
        H.assert_eq(send_and_get_target("]"), "tl.html", "expected ] to move to first content link tl.html")

        -- Down (d) steps across links on the row, then catches the first link on the next row; ] selects next link.
        H.assert_eq(send_and_get_target("d"), "tr.html")
        H.assert_eq(send_and_get_target("d"), "bl.html")
        H.assert_eq(send_and_get_target("]"), "br.html")
        -- Up (l, s) steps backward across links on the row, then catches the last link on the previous row.
        H.assert_eq(send_and_get_target("l"), "bl.html")
        H.assert_eq(send_and_get_target("l"), "tr.html")
        H.assert_eq(send_and_get_target("s"), "tl.html")
        H.assert_eq(send_and_get_target("s"), "", "moving off the link row deactivates the link")

        -- Bottom (c, ,) and top (x, .) jump to the ends of the page; G is retired.
        local pos, msg
        pos, _ = send_and_get_state("x")
        check(starts_with(pos, "L1 "), "expected x to reach the top, got " .. pos)
        pos, _ = send_and_get_state("c")
        check(starts_with(pos, "L4 "), "expected c to reach the bottom, got " .. pos)
        pos, _ = send_and_get_state(".")
        check(starts_with(pos, "L1 "), "expected . to reach the top, got " .. pos)
        pos, _ = send_and_get_state(",")
        check(starts_with(pos, "L4 "), "expected , to reach the bottom, got " .. pos)
        send_and_get_state("x")
        pos, _ = send_and_get_state("G")
        H.assert_eq(pos, "", "expected retired G to do nothing")

        -- Follow link: f and j are Right Arrow synonyms and follow the caught link.
        send_and_get_target("c")
        H.assert_eq(send_and_get_target("]"), "br.html")
        _, msg = send_and_get_state("f")
        H.assert_eq(msg, "cannot open br.html", "expected f to follow br.html")

        H.assert_eq(send_and_get_target("["), "bl.html")
        _, msg = send_and_get_state("j")
        H.assert_eq(msg, "cannot open bl.html", "expected j to follow bl.html")

        -- Go back: a and ; are Left Arrow synonyms (at root, reports no earlier page).
        _, msg = send_and_get_state(";")
        H.assert_has(msg, "no earlier page", "expected ; to report no earlier page")
        send_and_get_target("[")
        _, msg = send_and_get_state("a")
        H.assert_has(msg, "no earlier page", "expected a to report no earlier page")

        -- h jumps to the Guide index page (index.html).
        p:write("h")
        local buf = p:read_available(0.1, 0.01)
        H.assert_has(buf, "Link fixture index", "expected h to jump to index")

        p:write("q")
        p:close()

        -- 3. Test key i jumps to a private Info directory, independent of host packages.
        local info_fixture = H.tmp .. "/info-dir-fixture"
        posix.makedirs(info_fixture)
        posix.write_file(info_fixture .. "/dir",
            "File: dir, Node: Top\n\nGNU Info Directory\n* Menu:\n* Fixture: (fixture). Test manual.\n")
        local p2 = spawn_tam({ "show" }, guide, { extra_env = { INFOPATH = info_fixture } })
        p2:read_available(0.1, 0.01)
        p2:write("i")
        local buf2 = p2:read_available(0.04, 0.005)
        local lines = {}
        for _, l in ipairs(split_lit(buf2, "\x1b[23;1H")) do
            if l:find("|", 1, true) then lines[#lines + 1] = l end
        end
        local title = ""
        if #lines > 0 then
            title = trim(split_first(split_first(lines[#lines], "|"), "\x1b[K"))
        end
        check(title:find("GNU Info Directory", 1, true) or title:find("dir", 1, true),
            "expected Info Directory title, got " .. title)
        p2:write("q")
        p2:close()

        H.pass("pager home-row keys: s/l d/k one row, a/; back, f/j follow, x/. c/ top and bottom, g guide, i dir")
    end

    -- =========================================================================
    -- 3. Pager forward navigation
    -- =========================================================================
    do
        local p = spawn_tam({ "show" }, guide)
        local buf = p:read_available(0.1, 0.01)

        local last_title, last_target = "", ""
        local function parse_info(b)
            local lines = {}
            for _, l in ipairs(split_lit(b, "\x1b[23;1H")) do
                if l:find("|", 1, true) then lines[#lines + 1] = l end
            end
            local title = last_title
            if #lines > 0 then
                local last = strip_sgr(split_first(lines[#lines], "\x1b[K"))
                title = trim(split_first(last, "|"))
            end
            local target = last_target
            local slines = split_lit(b, "\x1b[22;1H")
            if #slines > 1 then
                local slast = strip_sgr(split_first(slines[#slines], "\x1b[K"))
                target = ""
                local r_arrow = rfind_lit(slast, "->")
                local r_bracket = rfind_lit(slast, "]")
                if r_arrow and not (r_bracket and r_bracket > r_arrow) then
                    local after = split_first(rsplit_last(slast, "->"), "\x1b")
                    target = trim(split_first(after, "  "))
                end
            end
            last_title, last_target = title, target
            return title, target
        end

        local function send_and_get_info(key)
            p:read_available(0.002, 0.001)
            p:write(key)
            local b = p:read_available(0.04, 0.005)
            return parse_info(b)
        end

        local t, tg = parse_info(buf)
        check(t == "Fixture Guide" and tg == "", "unexpected initial: " .. t .. " / " .. tg)

        -- 1. At tip of exploration and no link selected: right arrow does nothing
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Guide" and tg == "", "step 1: " .. t .. " / " .. tg)

        -- 2. Select first link (welcome.html)
        t, tg = send_and_get_info("\t")
        check(t == "Fixture Guide" and tg == "welcome.html", "step 2: " .. t .. " / " .. tg)

        -- 3. At tip of exploration with link selected: right arrow extends exploration
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Welcome" and tg == "", "step 3: " .. t .. " / " .. tg)

        -- 4. At new tip with no link selected: right arrow does nothing
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Welcome" and tg == "", "step 4: " .. t .. " / " .. tg)

        -- 5. Left arrow restores the index page and its selected link
        t, tg = send_and_get_info("\x1b[D")
        check(t == "Fixture Guide" and tg == "welcome.html", "step 5: " .. t .. " / " .. tg)

        -- 6. Arrived via left arrow with focus restored: right arrow follows welcome.html
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Welcome" and tg == "", "step 6: " .. t .. " / " .. tg)

        -- 7. On welcome.html, skip navigation links and follow the desktop link
        for _ = 1, 10 do
            t, tg = send_and_get_info("\t")
            if tg == "desktop/index.html" then break end
        end
        H.assert_eq(tg, "desktop/index.html", "desktop link not reached")
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Desktop" and tg == "", "step 7: " .. t .. " / " .. tg)

        -- 8. Multi-step left arrow: back to welcome, then back to index
        t, tg = send_and_get_info("\x1b[D")
        H.assert_eq(t, "Fixture Welcome")
        t, tg = send_and_get_info("\x1b[D")
        H.assert_eq(t, "Fixture Guide")

        -- 9. Multi-step right arrow: forward to welcome, then follow desktop
        t, tg = send_and_get_info("\x1b[C")
        H.assert_eq(t, "Fixture Welcome")
        for _ = 1, 10 do
            t, tg = send_and_get_info("\t")
            if tg == "desktop/index.html" then break end
        end
        H.assert_eq(tg, "desktop/index.html", "desktop link not reached in step 9")
        t, tg = send_and_get_info("\r")
        H.assert_eq(t, "Fixture Desktop")
        t, tg = send_and_get_info("\x1b[C")
        H.assert_eq(t, "Fixture Desktop")

        -- 10. Return to index, then select DIFFERENT link (install/index.html), right arrow extends branch
        t, tg = send_and_get_info("\x1b[D")
        H.assert_eq(t, "Fixture Welcome")
        t, tg = send_and_get_info("\x1b[D")
        H.assert_eq(t, "Fixture Guide")
        t, tg = send_and_get_info("\t")
        H.assert_eq(tg, "install/index.html")
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Installing" and tg == "", "step 10a: " .. t .. " / " .. tg)
        t, tg = send_and_get_info("\x1b[C")
        check(t == "Fixture Installing" and tg == "", "step 10b: " .. t .. " / " .. tg)

        p:write("q")
        p:close()
        H.pass("pager forward navigation: right arrow forward, referring page memory, and branch extension")
    end

    -- =========================================================================
    -- 4. Hyperlink display: no leading-space underline; wrapped continuation
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "link-wrap" }, fixtures, { cols = 150 })
        local buf = p:read_available(0.1, 0.01)

        -- 1. No unselected hyperlink underlines the leading space
        H.assert_not_has(buf, "\x1b[4m ", "unselected link underlines leading space")

        local function parse_row23_target(b)
            local lines = {}
            for _, l in ipairs(split_lit(b, "\x1b[23;1H")) do
                if l:find("->", 1, true) then lines[#lines + 1] = l end
            end
            if #lines == 0 then return "" end
            local after = split_first(rsplit_last(lines[#lines], "->"), "\x1b")
            return trim(split_first(after, "  "))
        end

        -- 2. Tab selects the first link (one.html); its label wraps two lines and both are highlighted
        p:write("\t")
        buf = p:read_available(0.04, 0.005)
        H.assert_eq(parse_row23_target(buf), "one.html", "expected one.html")
        H.assert_has(buf, "\x1b[1m", "line 1 of wrapped link not bold")
        H.assert_has(buf, "\x1b[7m", "selected link lacks reverse-video emphasis")
        H.assert_has(buf, "\x1b[7mALPHA this anchor", "spaces inside selected link lost reverse-video emphasis")
        check(count_lit(buf, "\x1b[1m") >= 2, "wrapped link continuation not highlighted")
        H.assert_not_has(buf, "\x1b[1m ", "leading space before wrapped link must not be highlighted")

        -- 3. Tab advances to the next link (two.html)
        p:write("\t")
        buf = p:read_available(0.04, 0.005)
        H.assert_eq(parse_row23_target(buf), "two.html", "expected two.html")

        -- 4. Shift-Tab returns to the wrapped link, highlighting its lines again
        p:write("\x1b[Z")
        buf = p:read_available(0.04, 0.005)
        H.assert_eq(parse_row23_target(buf), "one.html", "expected one.html after Shift-Tab")
        H.assert_has(buf, "\x1b[7m", "wrapped link not reverse-highlighted after Shift-Tab")

        p:write("q")
        p:close()
        H.pass("pager hyperlink display: selected-link reverse emphasis including spaces, leading-space protection, and wrapped continuation")
    end

    -- =========================================================================
    -- 5. Hyperlink boundary spacing
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "link-leading-space" }, fixtures, { cols = 120 })
        local buf = p:read_available(0.1, 0.01)
        H.assert_not_has(buf, "\x1b[4m ", "unselected link underlined leading space")
        H.assert_has(buf, "the desktop guide", "interior spaces in unselected link lost underline")

        p:write("\t")
        buf = p:read_available(0.04, 0.005)
        local page = split_first(buf, "\x1b[22;1H")
        H.assert_not_has(page, "\x1b[7m the", "space before hyperlink received selected reverse emphasis")
        H.assert_has(page, "\x1b[7mthe desktop guide", "interior hyperlink spaces lost selected reverse emphasis")

        p:write("q")
        p:close()
        H.pass("pager hyperlink boundary spacing: leading separator unhighlighted and interior space highlighted")
    end

    -- =========================================================================
    -- 6. Pager italic sitm CSI 3m
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "pager-italic" }, fixtures, { cols = 80 })
        local buf = p:read_available(0.1, 0.01)
        H.assert_has(buf, "\x1b[3mLarix laricina", "italic span missing sitm CSI 3m")
        p:write("q")
        p:close()
        H.pass("pager italic: sitm CSI 3m around <i> spans")
    end

    -- =========================================================================
    -- 7. In-pager text search (/), hit jumping (n/N), Esc clear, telemetry
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "shell/pipelines" }, guide)
        local buf = p:read_available(0.1, 0.01)

        -- 1. Reading telemetry
        H.assert_has(buf, "L1 1-", "status line missing position metric")
        H.assert_has(buf, "/", "status line missing /")
        H.assert_has(buf, "asdf jkl; Navigate  [] Select links  g Guidance  q Quit | ", "status line missing key hints")
        H.assert_has(buf, "123 showing All text", "status line missing lens hint")
        H.assert_not_has(buf, "/ n/N", "status line kept old hints")
        H.assert_not_has(buf, "Esc Quit", "status line kept old Esc Quit hint")
        H.assert_re(buf, "v\\d+\\.\\d+\\.\\d+ \\([^)]*\\)(?:\x1b\\(B\x1b\\[m)?\x1b\\[K", "status line missing version")

        -- 2. In-pager text search: search for "redirection"
        p:write("/redirection\r")
        buf = p:read_available(0.04, 0.005)
        H.assert_has(buf, "redirection", "search term missing from status bar message")
        H.assert_has(buf, "[", "match indicator [ missing")
        H.assert_has(buf, "]", "match indicator ] missing")
        check(buf:find("\x1b[4mRedirection", 1, true) or buf:find("\x1b[4mredirection", 1, true),
            "search hit not highlighted")

        -- 3. Next match (n)
        p:write("n")
        buf = p:read_available(0.04, 0.005)
        H.assert_has(buf, "redirection")

        -- 4. Previous match (N)
        p:write("N")
        buf = p:read_available(0.04, 0.005)
        H.assert_has(buf, "redirection")

        -- 5. Esc clears search query and highlights
        p:write("\x1b")
        buf = p:read_available(0.09, 0.005)
        check(not buf:find("\x1b[4mRedirection", 1, true) and not buf:find("\x1b[4mredirection", 1, true),
            "search highlights not cleared by Esc")

        -- 6. Miss search pattern
        p:write("/nonexistent_pattern_12345\r")
        buf = p:read_available(0.08, 0.005)
        H.assert_has(buf, "Pattern not found", "expected Pattern not found message")

        p:write("q")
        p:close()
        H.pass("in-pager text search (/), match navigation (n/N), Esc clear, and reading telemetry")
    end

    -- =========================================================================
    -- 8. Quick Guide index return (`)
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "shell/pipelines" }, guide)
        local function get_title(key)
            if key then
                p:read_available(0.002, 0.001)
                p:write(key)
            end
            local buf = p:read_available(0.05, 0.005)
            local lines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[23;1H")) do
                if l:find("|", 1, true) then lines[#lines + 1] = l end
            end
            if #lines == 0 then return "" end
            local last = strip_sgr(split_first(lines[#lines], "\x1b[K"))
            return trim(split_first(last, "|"))
        end

        H.assert_eq(get_title(), "Fixture pipelines", "unexpected initial title")
        H.assert_eq(get_title("`"), "Fixture Guide", "expected index title after backtick")
        H.assert_eq(get_title("u"), "Fixture pipelines", "expected pipelines title after u")
        H.assert_eq(get_title("`"), "Fixture Guide", "expected index title after second backtick")

        p:write("q")
        p:close()
        H.pass("pager quick Guide index return (`): immediate index jump and history push")
    end

    -- =========================================================================
    -- 9. Pager '=' address display and toggle
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "shell/pipelines" }, guide)
        local last_status, last_footer2 = "", ""
        local function get_status_line(key, timeout)
            if key then
                p:read_available(0.002, 0.001)
                p:write(key)
            end
            timeout = timeout or (key == "\x1b" and 0.09 or 0.05)
            local buf = p:read_available(timeout, 0.005)
            if buf:find("\x1b[22;1H", 1, true) then
                local part = rsplit_last(buf, "\x1b[22;1H")
                last_status = trim(strip_sgr(split_first(part, "\x1b[K")))
            end
            if buf:find("\x1b[23;1H", 1, true) then
                local part = rsplit_last(buf, "\x1b[23;1H")
                last_footer2 = trim(strip_sgr(split_first(part, "\x1b[K")))
            end
            return trim(last_status .. " | " .. last_footer2)
        end

        local status = get_status_line(nil, 0.1)
        H.assert_has(status, "L1 1-", "expected L1 position at start")

        -- 1. = shows Path = page:shell/pipelines.html
        status = get_status_line("=")
        H.assert_has(status, "Path = page:shell/pipelines.html")

        -- 2. d moves attention line, clears path
        status = get_status_line("d")
        H.assert_not_has(status, "Path = ", "expected path cleared after line down")
        H.assert_has(status, "L2 1-")

        -- 3. = shows path again on L2; Esc removes it
        status = get_status_line("=")
        H.assert_has(status, "Path = page:shell/pipelines.html")
        status = get_status_line("\x1b")
        H.assert_not_has(status, "Path = ", "expected position restored after Esc")
        H.assert_has(status, "L2 1-")

        -- 4. = twice shows and hides it
        status = get_status_line("=")
        H.assert_has(status, "Path = page:shell/pipelines.html")
        status = get_status_line("=")
        H.assert_not_has(status, "Path = ", "expected position restored after second =")
        H.assert_has(status, "L2 1-")

        -- 5. = and then following a link removes it on the new page
        status = get_status_line("=")
        H.assert_has(status, "Path = page:shell/pipelines.html")
        p:write("\x1b[Z")
        p:read_available(0.02, 0.005)
        p:write("\r")
        local buf = p:read_available(0.06, 0.005)
        local lines = {}
        for _, l in ipairs(split_lit(buf, "\x1b[22;1H")) do
            if l ~= "" then lines[#lines + 1] = l end
        end
        local last = #lines > 0 and trim(strip_sgr(split_first(lines[#lines], "\x1b[K"))) or ""
        H.assert_not_has(last, "Path = ", "expected address cleared on new page")
        H.assert_has(buf, "Fixture Guide", "expected to be on Fixture Guide")

        p:write("q")
        p:close()
        H.pass("pager address toggle (=): path display, dismissal on attention movement, Esc clear, and navigation reset")
    end

    -- =========================================================================
    -- 10. Pager search prompts (\ and /), whatis (w), quick-keys, tam search
    -- =========================================================================
    do
        local function drain(p, delay)
            return p:read_available(delay or 0.05, 0.005)
        end

        -- 1. \ shows Search in guide \, typing pipe and Enter shows Results for and Fixture pipelines
        local p = spawn_tam({ "show", "welcome" }, guide)
        drain(p, 0.15)
        p:write("\\")
        local buf = drain(p, 0.1)
        H.assert_has(buf, "Search in guide \\", "expected guide search prompt")
        p:write("pipe\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "Results for")
        H.assert_has(buf, "Fixture pipelines")
        p:write("q"); p:close()

        -- 2. / shows Search in page /
        p = spawn_tam({ "show", "welcome" }, guide)
        drain(p, 0.15)
        p:write("/")
        buf = drain(p, 0.1)
        H.assert_has(buf, "Search in page /", "expected page search prompt")
        p:write("\x1b"); drain(p, 0.1)
        p:write("q"); p:close()

        -- 2b. w shows whatis: prompt; typing argument opens glossary page; miss reports clearly
        p = spawn_tam({ "show", "welcome" }, guide)
        drain(p, 0.15)
        p:write("w")
        buf = drain(p, 0.1)
        H.assert_has(buf, "whatis: ", "expected whatis prompt")
        p:write("argument\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "Fixture Argument", "expected glossary page")
        p:write("u")
        buf = drain(p, 0.2)
        H.assert_has(buf, "Fixture Welcome", "expected return to welcome")
        p:write("w"); drain(p, 0.1)
        p:write("argumant\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "Fixture Argument", "expected fuzzy typo match")
        p:write("u"); drain(p, 0.2)
        p:write("w"); drain(p, 0.1)
        p:write("bogus\r")
        buf = drain(p, 0.2)
        H.assert_has(buf, "no glossary match", "expected miss message in status")
        H.assert_not_has(buf, "Fixture Argument", "bogus must not open glossary via short alias")
        p:write("w"); drain(p, 0.1)
        p:write("\x1b"); drain(p, 0.1)
        p:write("q"); p:close()

        -- Shared keywords must not beat the named definition in the glossary prompt.
        p = spawn_tam({ "show", "welcome" }, guide)
        drain(p, 0.15)
        p:write("w"); drain(p, 0.1)
        p:write("volt\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "Fixture volt definition")
        H.assert_not_has(buf, "Fixture Argument")
        p:write("u"); drain(p, 0.2)
        p:write("w"); drain(p, 0.1)
        p:write("electric concept\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "multiple glossary matches")
        p:write("q"); p:close()

        -- The interactive search opens the same ranked results.
        p = spawn_tam({ "search", "volt" }, guide)
        buf = drain(p, 0.3)
        local idx_volt = buf:find("Volt - Potential Difference", 1, true)
        local idx_arg = buf:find("Fixture Argument", 1, true)
        check(idx_volt and idx_arg and idx_volt < idx_arg,
            "expected Volt - Potential Difference before Fixture Argument")
        p:write("q"); p:close()

        -- 3. show quick-keys: following each link opens page search, guide search, whatis, and help overlay
        p = spawn_tam({ "show", "quick-keys" }, guide)
        drain(p, 0.15)

        p:write("\t"); drain(p, 0.05); p:write("\r")
        buf = drain(p, 0.1)
        H.assert_has(buf, "Search in page /", "expected page search prompt from link")
        p:write("\x1b"); drain(p, 0.1)

        p:write("\t"); drain(p, 0.05); p:write("\r")
        buf = drain(p, 0.1)
        H.assert_has(buf, "Search in guide \\", "expected guide search prompt from link")
        p:write("\x1b"); drain(p, 0.1)

        p:write("\t"); drain(p, 0.05); p:write("\r")
        buf = drain(p, 0.1)
        H.assert_has(buf, "whatis: ", "expected whatis prompt from link")
        p:write("\x1b"); drain(p, 0.1)

        p:write("\t"); drain(p, 0.05); p:write("\r")
        buf = drain(p, 0.1)
        H.assert_has(buf:lower(), "help", "expected help page from link")
        p:write("g"); drain(p, 0.1)
        p:write("q"); p:close()

        -- 4. tam search on a terminal opens the results page in the pager; its links follow
        p = spawn_tam({ "search", "pipe" }, guide)
        buf = drain(p, 0.3)
        H.assert_has(buf, "Results for")
        H.assert_has(buf, "Fixture pipelines")
        p:write("=")
        buf = drain(p, 0.1)
        H.assert_has(buf, "tam:search?query=pipe", "expected search address")
        p:write("\x1b"); drain(p, 0.1)
        p:write("\t")
        buf = drain(p, 0.05)
        H.assert_has(buf, "-> shell/pipelines.html", "expected result link selected")
        p:write("\r")
        buf = drain(p, 0.3)
        H.assert_has(buf, "Fixture pipelines |")
        H.assert_not_has(buf, "Results for")
        p:write("q"); p:close()

        -- 5. A search miss stays on the terminal with suggestions and a failing status
        p = spawn_tam({ "search", "zzzqqq" }, guide)
        buf = p:read_available(1.0, 0.05)
        local rc = p:close(2.0)
        H.assert_has(buf, "no topic found", "expected miss banner")
        H.assert_eq(rc, 1, "expected exit 1 on miss")

        H.pass("pager search prompts (\\ and /), quick-keys links, and tam search in the pager")
    end

    -- =========================================================================
    -- 11. Pager help page (help/index.html), keys (g and ?)
    -- =========================================================================
    do
        local p = spawn_tam({ "show", "shell/pipelines" }, guide)
        local buf = p:read_available(0.15, 0.005)
        H.assert_has(buf, "Fixture pipelines", "expected pipelines page")

        p:write("g")
        buf = p:read_available(0.1, 0.005)
        check(buf:find("Navigation Help", 1, true) or buf:lower():find("help", 1, true), "expected help page")

        p:write("k")
        p:read_available(0.05, 0.005)

        p:write("g")
        buf = p:read_available(0.1, 0.005)
        H.assert_has(buf, "Fixture pipelines", "expected return to pipelines after g")

        p:write("?")
        buf = p:read_available(0.1, 0.005)
        check(buf:find("Navigation Help", 1, true) or buf:lower():find("help", 1, true), "expected help page from ?")

        p:write("?")
        buf = p:read_available(0.1, 0.005)
        H.assert_has(buf, "Fixture pipelines", "expected return to pipelines after ?")

        p:write("q"); p:close()
        H.pass("pager help page (help/index.html) navigation and return on help keys (g and ?)")
    end

    -- =========================================================================
    -- 12. Interactive hyperlinked topics pager (tam explain topics)
    -- =========================================================================
    do
        local p = spawn_tam({ "explain", "topics" }, guide)
        local function get_status_info(key)
            if key then
                p:read_available(0.002, 0.001)
                p:write(key)
            end
            local buf = p:read_available(0.05, 0.005)
            local lines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[23;1H")) do
                if l:find("|", 1, true) then lines[#lines + 1] = l end
            end
            local title = ""
            if #lines > 0 then
                local last = strip_sgr(split_first(lines[#lines], "\x1b[K"))
                title = trim(split_first(last, "|"))
            end
            local target = ""
            local slines = {}
            for _, l in ipairs(split_lit(buf, "\x1b[22;1H")) do
                if l:find("->", 1, true) then slines[#slines + 1] = l end
            end
            if #slines > 0 then
                local slast = strip_sgr(split_first(slines[#slines], "\x1b[K"))
                local r_arrow = rfind_lit(slast, "->")
                local r_bracket = rfind_lit(slast, "]")
                if r_arrow and not (r_bracket and r_bracket > r_arrow) then
                    local after = split_first(rsplit_last(slast, "->"), "\x1b")
                    target = trim(split_first(after, "  "))
                end
            end
            return title, target
        end

        local title, target = get_status_info()
        H.assert_eq(title, "Topics A to Z", "unexpected topics title")

        title, target = get_status_info("\t")
        check(target ~= "", "expected link target to be selected by Tab")

        local title_topic = get_status_info("\r")
        check(title_topic ~= "Topics A to Z", "did not follow link into topic explanation: " .. title_topic)

        local title_back = get_status_info("u")
        H.assert_eq(title_back, "Topics A to Z", "did not return to topics page")

        local title_home = get_status_info("`")
        H.assert_eq(title_home, "Fixture Guide", "did not jump to guide index")

        p:write("q"); p:close()
        H.pass("tam explain topics: interactive pager with live hyperlinks, back, and home shortcut")
    end

    -- =========================================================================
    -- 13. Attention line, directional link catching, anchored Tab, history stack,
    --     breadcrumb-only, and Right Arrow unselected navigation (5 parts)
    -- =========================================================================
    do
        local function make_state_reader(p)
            local last_title, last_pos = "", ""
            local function get_state(timeout)
                local buf = p:read_available(timeout or 0.04, 0.005)
                local lines = {}
                for _, l in ipairs(split_lit(buf, "\x1b[23;1H")) do
                    if l:find("|", 1, true) then lines[#lines + 1] = l end
                end
                if #lines > 0 then
                    local last = strip_sgr(trim(split_first(lines[#lines], "\x1b[K")))
                    local parts = split_lit(last, "|")
                    last_title = trim(parts[1] or "")
                    last_pos = trim(parts[2] or "")
                end
                local slines = split_lit(buf, "\x1b[22;1H")
                local slast = #slines > 1 and strip_sgr(trim(split_first(slines[#slines], "\x1b[K"))) or ""
                local target = ""
                local r_arrow = rfind_lit(slast, "->")
                local r_bracket = rfind_lit(slast, "]")
                if r_arrow and not (r_bracket and r_bracket > r_arrow) then
                    local after = split_first(rsplit_last(slast, "->"), "\x1b")
                    target = trim(split_first(after, "  "))
                end
                local msg = ""
                if slast:find("[", 1, true) and slast:find("]", 1, true) then
                    msg = trim(split_first(rsplit_last(slast, "["), "]"))
                end
                local has_tint = buf:find("\x1b[48;5;236m", 1, true) ~= nil
                return last_title, last_pos, target, msg, has_tint
            end
            local function send_key(key)
                p:read_available(0.002, 0.001)
                p:write(key)
                return get_state()
            end
            return get_state, send_key
        end

        -- Part 1: Directional catching and visible retention on nav-grid
        do
            local p = spawn_tam({ "show", "nav-grid" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            local title, pos, target, msg, has_tint = get_state(0.08)
            check(has_tint, "expected attention line background tint in output buffer")
            H.assert_has(pos, "L1 1-4/4")
            H.assert_eq(target, "")

            _, pos, target = send_key("k")
            H.assert_has(pos, "L2 1-4/4"); H.assert_eq(target, "")
            _, pos, target = send_key("k")
            H.assert_has(pos, "L3 1-4/4"); H.assert_eq(target, "tl.html")
            _, pos, target = send_key("k")
            H.assert_has(pos, "L3 1-4/4"); H.assert_eq(target, "tr.html")
            _, pos, target = send_key("k")
            H.assert_has(pos, "L4 1-4/4"); H.assert_eq(target, "bl.html")
            _, pos, target = send_key("k")
            H.assert_has(pos, "L4 1-4/4"); H.assert_eq(target, "br.html")
            send_key("k") -- stays at br.html
            _, pos, target = send_key("l")
            H.assert_has(pos, "L4 1-4/4"); H.assert_eq(target, "bl.html")
            _, pos, target = send_key("l")
            H.assert_has(pos, "L3 1-4/4"); H.assert_eq(target, "tr.html")
            _, pos, target = send_key("l")
            H.assert_has(pos, "L3 1-4/4"); H.assert_eq(target, "tl.html")
            _, pos, target = send_key("l")
            H.assert_has(pos, "L2 1-4/4"); H.assert_eq(target, "")
            _, pos, target = send_key("l")
            H.assert_has(pos, "L1 1-4/4"); H.assert_eq(target, "")

            p:write("q"); p:close()
        end

        -- Part 2: Fixed breadcrumb links remain reachable while the page scrolls
        do
            local p = spawn_tam({ "show", "welcome" }, guide)
            local _, send_key = make_state_reader(p)
            p:read_available(0.08, 0.005)
            local title, _, target = send_key("\x1b[Z")
            H.assert_eq(target, "learn/index.html", "expected Learning breadcrumb")
            send_key(" ")
            title = send_key("\r")
            H.assert_eq(title, "Fixture Learning", "expected Learning after following breadcrumb")
            _, _, target = send_key("\x1b[Z")
            H.assert_eq(target, "index.html", "expected Guide breadcrumb")
            title = send_key("\r")
            H.assert_eq(title, "Fixture Guide", "expected Guide after following breadcrumb")
            p:write("q"); p:close()
        end

        -- Part 3a: Navigation history restores cursor_line, top, and selected link
        do
            local p = spawn_tam({ "show", "nav-grid" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            get_state(0.08)
            send_key("k"); send_key("k"); send_key("k"); send_key("k")
            local title, pos, target = send_key("k")
            H.assert_has(pos, "L4 1-4/4"); H.assert_eq(target, "br.html")
            _, pos = send_key("`")
            H.assert_has(pos, "L1 ")
            local _, pos_idx = send_key("k")
            H.assert_has(pos_idx, "L2 ")
            _, pos, target = send_key("\x1b[D")
            H.assert_has(pos, "L4 1-4/4"); H.assert_eq(target, "br.html")
            title = send_key("\x1b[C")
            check(title ~= "Pager fixture", "expected Right Arrow to follow restored focus, got " .. title)
            p:write("q"); p:close()
        end

        -- Part 3b: Forward navigation (\x1b[C when no link selected) restores saved line position
        do
            local p = spawn_tam({ "show", "welcome" }, guide)
            local get_state, send_key = make_state_reader(p)
            get_state(0.08)
            local _, pos_w, target_w = send_key(" ")
            check(target_w == "" and not starts_with(pos_w, "L1 "), "expected scrolled welcome with no link")
            send_key("`")
            local _, pos_i = send_key(" ")
            check(not starts_with(pos_i, "L1 "), "expected scrolled index.html")
            local title, pos_back, target_back = send_key("\x1b[D")
            H.assert_eq(title, "Fixture Welcome")
            H.assert_eq(first_word(pos_back), first_word(pos_w))
            H.assert_eq(target_back, "")
            local title_fwd, _, target_fwd = send_key("\x1b[C")
            H.assert_eq(title_fwd, "Fixture Guide")
            H.assert_eq(target_fwd, "")
            p:write("q"); p:close()
        end

        -- Part 4: Down leaves the breadcrumb on a page whose only links are breadcrumbs
        do
            local p = spawn_tam({ "show", "breadcrumb-only" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            local _, pos, target = get_state(0.08)
            check(starts_with(pos, "L1 ") and target == "", "expected L1 with no selection")
            _, pos, target = send_key("\x1b[A")
            check(starts_with(pos, "Lb ") and target == "", "expected Up from L1 to reach Lb")
            _, pos, target = send_key("\x1b[A")
            H.assert_eq(target, "index.html", "expected Up on Lb to focus breadcrumb")
            _, pos, target = send_key("\x1b[B")
            check(starts_with(pos, "Lb ") and target == "", "expected Down to return to Lb")
            _, pos, target = send_key("\x1b[B")
            check(starts_with(pos, "L1 ") and target == "", "expected Down to return to L1")
            _, pos, target = send_key("\x1b[B")
            check(starts_with(pos, "L2 ") and target == "", "expected Down to reach L2")
            _, pos, target = send_key("\x1b[A")
            check(starts_with(pos, "L1 ") and target == "", "expected Up to return to L1")
            local _, pos_mid = send_key("kk")
            check(starts_with(pos_mid, "L3 "), "expected kk to reach L3")
            _, _, target = send_key("\x1b[Z")
            H.assert_eq(target, "index.html")
            _, pos, target = send_key("\x1b[B")
            H.assert_eq(first_word(pos), first_word(pos_mid)); H.assert_eq(target, "")
            send_key("\x1b[Z")
            _, pos, target = send_key("k")
            H.assert_eq(first_word(pos), first_word(pos_mid)); H.assert_eq(target, "")
            p:write("q"); p:close()
        end

        -- Part 5a: Right arrow unselected prompt, cancellation, and next link jump on nav-grid
        do
            local p = spawn_tam({ "show", "nav-grid" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            local title, pos, target, msg = get_state(0.08)
            H.assert_has(pos, "L1 "); H.assert_eq(target, "")
            _, pos, target, msg = send_key("\x1b[C")
            H.assert_has(msg, "No forward history. Move to next link? (-> again)")
            H.assert_eq(target, "")
            _, pos, target, msg = send_key("k")
            H.assert_has(pos, "L2 "); H.assert_eq(target, ""); H.assert_eq(msg, "")
            _, pos, target, msg = send_key("\x1b[C")
            H.assert_has(msg, "No forward history. Move to next link? (-> again)")
            _, pos, target, msg = send_key("\x1b[C")
            H.assert_has(pos, "L3 "); H.assert_eq(target, "tl.html"); H.assert_eq(msg, "")
            title, _, _, msg = send_key("\x1b[C")
            check(msg:find("cannot open tl.html", 1, true) or title ~= "Nav grid",
                "expected Right Arrow to follow active link")
            p:write("q"); p:close()
        end

        -- Part 5b: Right Arrow with meta name="next" when no more links on page
        do
            local p = spawn_tam({ "show", "next-meta" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            local _, _, target = get_state(0.08)
            H.assert_eq(target, "")
            local _, _, _, msg = send_key("\x1b[C")
            H.assert_has(msg, "No forward history. Move to next link? (-> again)")
            _, _, _, msg = send_key("\x1b[C")
            H.assert_has(msg, "No more links. Open ")
            H.assert_has(msg, "? (-> again)")
            local title = send_key("\x1b[C")
            H.assert_eq(title, "Pager fixture", "expected next page open Pager fixture")
            p:write("q"); p:close()
        end

        -- Part 5c: Right Arrow with no links below and no next page
        do
            local p = spawn_tam({ "show", "breadcrumb-only" }, fixtures)
            local get_state, send_key = make_state_reader(p)
            local _, _, target = get_state(0.08)
            H.assert_eq(target, "")
            local _, _, _, msg = send_key("\x1b[C")
            H.assert_has(msg, "No forward history. Move to next link? (-> again)")
            _, _, _, msg = send_key("\x1b[C")
            H.assert_has(msg, "No more links and no next page")
            local title
            title, _, target = send_key("\x1b[C")
            H.assert_has(title, "Breadcrumb only")
            H.assert_eq(target, "")
            p:write("q"); p:close()
        end

        H.pass("attention line: charcoal tint, directional link catching, anchored Enter, and history position stack")
    end

    -- =========================================================================
    -- 14. Sub-scripts: pager_screen.lua and external_links.lua
    -- =========================================================================
    do
        local r1 = H.run({ (arg and arg[-1]) or "lua5.5", H.here .. "/pager_screen.lua", H.TAM, fixtures })
        if r1.stdout ~= "" then io.stdout:write(r1.stdout); io.stdout:flush() end
        H.assert_ok(r1, "pager PTY screen-state checks failed")

        local r2 = H.run({ (arg and arg[-1]) or "lua5.5", H.here .. "/external_links.lua", H.TAM, fixtures })
        if r2.stdout ~= "" then io.stdout:write(r2.stdout); io.stdout:flush() end
        H.assert_ok(r2, "external link checks failed")
    end

    -- =========================================================================
    -- 15. Level lens (TCK21), folds (TCK22), quiz spacing, <p>/<h1>..<h6> spacing
    -- =========================================================================
    do
        local state = H.tmp .. "/lens-state"

        local function new_pager(args, opts)
            opts = opts or {}
            local extra = {
                TAM_KNOWLEDGE_DIR = guide,
                TAM_TLDR_DIR = tldr,
                XDG_STATE_HOME = state,
                TAM_LEVEL = false,
                TERM = "xterm-256color",
            }
            if opts.env then
                for k, v in pairs(opts.env) do extra[k] = v end
            end
            local argv = { H.TAM }
            for i = 1, #args do argv[#argv + 1] = args[i] end
            local raw_pty = pty_spawn_stdin(argv, {
                rows = 24,
                cols = opts.cols or 160,
                env = H.env(extra),
                stdin = opts.stdin,
            })
            local obj = { pty = raw_pty, last_raw = "" }
            function obj:drain(timeout, quiet)
                self.last_raw = self.pty:read_available(timeout or 0.04, quiet or 0.005)
                return strip_ansi(self.last_raw)
            end
            function obj:key(k)
                self:drain(0.002, 0.001)
                self.pty:write(k)
                return self:drain(0.04, 0.005)
            end
            function obj:quit()
                self.pty:write("q")
                self.pty:close()
            end
            obj.first = obj:drain(0.08, 0.005)
            return obj
        end

        local function saved()
            local data = posix.read_file(state .. "/tamlinux/tam/level")
            if not data then return nil end
            return trim(data)
        end

        -- A fresh reader starts at All; Lb cycling 0->1->2->3->0 and 0->3->2->1->0
        local p = new_pager({ "show", "shell/pipelines" })
        H.assert_has(p.first, "Showing all text")
        H.assert_has(p.first, "0123 showing All text", "status row lacks the lens")
        H.assert_has(p.first, "L1 1-", "page did not open on its title as L1")
        local b = p:key("\x1b[A")
        H.assert_has(b, "Lb 1-", "level line is not Lb")
        b = p:key("\x1b[C"); H.assert_has(b, "Showing novice text"); H.assert_has(b, "0123 showing Novice text")
        b = p:key("f"); H.assert_has(b, "Showing learner text"); H.assert_has(b, "0123 showing Learner text")
        b = p:key("j"); H.assert_has(b, "Showing expert text"); H.assert_has(b, "0123 showing Expert text")
        b = p:key("\r"); H.assert_has(b, "Showing all text"); H.assert_has(b, "0123 showing All text")
        b = p:key("\x1b[D"); H.assert_has(b, "Showing expert text"); H.assert_has(b, "0123 showing Expert text")
        b = p:key("a"); H.assert_has(b, "Showing learner text"); H.assert_has(b, "0123 showing Learner text")
        b = p:key(";"); H.assert_has(b, "Showing novice text"); H.assert_has(b, "0123 showing Novice text")
        b = p:key("\x1b[D"); H.assert_has(b, "Showing all text"); H.assert_has(b, "0123 showing All text")
        posix.unlink(state .. "/tamlinux/tam/level")
        p:quit()

        p = new_pager({ "show", "shell/pipelines" })
        H.assert_has(p.first, "L1 1-")
        H.assert_has(p:key("\x1b[A"), "Lb 1-", "level line is not Lb")
        H.assert_has(p:key("\x1b[A"), "La 1-", "breadcrumb row is not La")
        H.assert_has(p:key("\x1b[B"), "Lb 1-", "down from breadcrumb did not return to Lb")
        H.assert_has(p:key("\x1b[B"), "L1 1-", "down from level line did not reach L1")
        for _, top in ipairs({ "x", "." }) do
            p:key("c")
            H.assert_has(p:key(top), "L1 1-", top .. " did not go to L1")
        end
        b = p:key("0")
        H.assert_has(b, "already at Level 0 All")
        check(saved() == nil, "pressing the current lens wrote state")

        -- 2 re-renders in place
        b = p:key("2")
        H.assert_has(b, "Showing learner text")
        H.assert_has(b, "Hiding novice text")
        H.assert_has(b, "Hiding expert text")
        H.assert_has(b, "Level 2 Learner: 2 sections hidden")
        H.assert_has(b, "0123 showing Learner text")
        H.assert_eq(saved(), "learner")

        -- In-page lens line cycling keeps attention visible
        local POS_RE = re.compile("L(\\d+) (\\d+)-(\\d+)/(\\d+)")
        local function assert_attention_visible(screen, expected_lens)
            H.assert_has(screen, expected_lens)
            local m = POS_RE:search(screen)
            if m then
                local ln = tonumber(m:group(1))
                local fn = tonumber(m:group(2))
                local en = tonumber(m:group(3))
                check(fn <= ln and ln <= en,
                    string.format("attention line L%d outside %d-%d", ln, fn, en))
            end
        end

        p:key(".")
        for _ = 1, 6 do p:key("k") end
        assert_attention_visible(p:key("\r"), "0123 showing Expert text"); H.assert_eq(saved(), "expert")
        assert_attention_visible(p:key("\x1b[C"), "0123 showing All text"); H.assert_eq(saved(), "all")
        assert_attention_visible(p:key("f"), "0123 showing Novice text"); H.assert_eq(saved(), "novice")
        assert_attention_visible(p:key("j"), "0123 showing Learner text"); H.assert_eq(saved(), "learner")
        assert_attention_visible(p:key("\x1b[D"), "0123 showing Novice text"); H.assert_eq(saved(), "novice")
        assert_attention_visible(p:key("a"), "0123 showing All text"); H.assert_eq(saved(), "all")
        assert_attention_visible(p:key(";"), "0123 showing Expert text"); H.assert_eq(saved(), "expert")
        assert_attention_visible(p:key("1"), "0123 showing Novice text")
        assert_attention_visible(p:key("2"), "0123 showing Learner text"); H.assert_eq(saved(), "learner")

        -- Single-level page via h
        b = p:key("h")
        H.assert_has(b, "See also -> Fixture pipelines")
        H.assert_has(b, "(not on page)")
        b = p:key("=")
        H.assert_has(b, "Path = page:index.html?level=learner")
        p:key("=")

        -- Back returns at current lens; does not undo lens
        b = p:key("\x1b[D")
        H.assert_has(b, "Fixture pipelines")
        p:key(".")
        b = p:key("3")
        H.assert_has(b, "Showing expert text"); H.assert_has(b, "0123 showing Expert text")
        b = p:key("\x1b[D")
        H.assert_not_has(b, "showing Learner text", "Back undid the lens change")
        b = p:key("=")
        H.assert_has(b, "level=expert", "Back undid the lens change")
        p:key("=")
        p:quit()

        -- Lens survives restart; link with level sets lens
        p = new_pager({ "show", "shell/pipelines" })
        H.assert_has(p.first, "Showing expert text")
        local found_novice = false
        for _ = 1, 12 do
            b = p:key("\t")
            if b:find("-> shell/pipelines.html?level=novice", 1, true) then
                found_novice = true
                break
            end
        end
        check(found_novice, "no beginner link on the page")
        b = p:key("\r")
        H.assert_has(b, "Showing novice text")
        H.assert_eq(saved(), "novice")
        p:quit()

        -- TAM_LEVEL overrides and is never written back
        p = new_pager({ "show", "shell/pipelines" }, { env = { TAM_LEVEL = "expert" } })
        H.assert_has(p.first, "Showing expert text")
        H.assert_has(p:key("2"), "Showing learner text")
        p:quit()
        H.assert_eq(saved(), "novice", "TAM_LEVEL run wrote the lens")

        -- --level overrides both for this run only
        p = new_pager({ "show", "--level", "3", "shell/pipelines" })
        H.assert_has(p.first, "Showing expert text")
        p:quit()
        H.assert_eq(saved(), "novice")

        -- Invalid state file means All, silently + distinct color highlights for 0, 1, 2, 3
        posix.write_file(state .. "/tamlinux/tam/level", "seven\n")
        p = new_pager({ "show", "shell/pipelines" })
        H.assert_has(p.first, "Showing all text")
        H.assert_has(p.last_raw, "\x1b[36m all text", "level 0 not cyan")
        H.assert_has(p.first, "Showing novice text")

        local b1 = p:key("1")
        H.assert_has(b1, "Showing novice text")
        H.assert_has(b1, "Hiding learner text")
        H.assert_has(b1, "Hiding expert text")
        H.assert_has(p.last_raw, "\x1b[32m novice text", "level 1 not green")
        H.assert_has(p.last_raw, "\x1b[33m learner text", "Hiding learner text not yellow")
        H.assert_has(p.last_raw, "\x1b[35m expert text", "Hiding expert text not magenta")

        local b2 = p:key("2")
        H.assert_has(b2, "Showing learner text")
        H.assert_has(b2, "Hiding novice text")
        H.assert_has(p.last_raw, "\x1b[33m learner text", "level 2 not yellow")
        H.assert_has(p.last_raw, "\x1b[32m novice text", "Hiding novice text not green")

        local b3 = p:key("3")
        H.assert_has(b3, "Showing expert text")
        H.assert_has(b3, "Hiding learner text")
        H.assert_has(p.last_raw, "\x1b[35m expert text", "level 3 not magenta")
        H.assert_has(p.last_raw, "\x1b[33m learner text", "Hiding learner text not yellow")

        local b0 = p:key("0")
        H.assert_has(b0, "Showing all text")
        H.assert_has(p.last_raw, "\x1b[36m all text", "level 0 not cyan")
        p:quit()

        -- One-level pages: tldr and standard input
        p = new_pager({ "show", "tldr:tar" })
        H.assert_has(p:key("2"), "Level 2 Learner set; this page has one level")
        p:quit()

        p = new_pager({ "show", "-" }, { stdin = "<html><body><h1>Piped</h1><p>Text.</p></body></html>" })
        H.assert_has(p:key("1"), "Level 1 Novice set; this page has one level")
        p:quit()

        -- Footer at widths 120, 80, 40
        for _, cols in ipairs({ 120, 80, 40 }) do
            p = new_pager({ "show", "shell/pipelines" }, { cols = cols })
            if not p.first:find("Showing novice text", 1, true) then p:key("1") end
            b = p:key("x")
            local text = p.first .. b
            local at1 = rfind_lit(text, "L1 ") or 0
            local at2 = rfind_lit(text, "Lb ") or 0
            local at = math.max(at1, at2)
            local status = at > 0 and text:sub(at) or ""
            H.assert_has(status, "0123 showing Novice text", cols .. " columns missing lens in status")
            p:quit()
        end

        -- 4..9 do nothing
        p = new_pager({ "show", "shell/pipelines" })
        H.assert_eq(p:key("4"), "", "key 4 changed the display")
        p:quit()

        -- TCK22: fold keys
        p = new_pager({ "show", "folds.html" }, { env = { TAM_LEVEL = "all" } })
        H.assert_not_has(p.first, "SECRET_ALPHA")
        H.assert_not_has(p.first, "SECRET_BETA")
        H.assert_has(p.first, "[+] Answer (-> to show)")
        H.assert_has(p.first, "[+] Model answer (-> to show)")

        b = p:key("+")
        H.assert_has(b, "Move to a [+] line to show an answer")
        H.assert_not_has(b, "SECRET_ALPHA")
        p:key("\t")
        b = p:key("+")
        H.assert_has(b, "SECRET_ALPHA")
        H.assert_has(b, "[-] Answer (<- to hide)")
        H.assert_has(b, "Quiz 1/2 revealed")
        H.assert_has(b, "| SECRET_ALPHA")
        H.assert_has(b, "+---")
        b = p:key("+")
        H.assert_not_has(b, "Quiz 0/2 revealed", "+ on a shown answer hid it")
        b = p:key("-")
        H.assert_not_has(b, "SECRET_ALPHA")
        H.assert_has(b, "[+] Answer (-> to show)")
        H.assert_has(b, "Quiz 0/2 revealed")
        H.assert_not_has(p:key("-"), "Quiz", "- on a hidden answer changed it")

        p:key("+")
        b = p:key("\x1b[D")
        H.assert_not_has(b, "SECRET_ALPHA")
        H.assert_has(b, "[+] Answer (-> to show)")
        H.assert_has(b, "Quiz 0/2 revealed")
        b = p:key("\x1b[D")
        H.assert_has(b, "no earlier page")
        H.assert_not_has(b, "SECRET_ALPHA")

        b = p:key("\x1b[C")
        H.assert_has(b, "SECRET_ALPHA"); H.assert_has(b, "[-] Answer (<- to hide)")
        b = p:key("\x1b[D")
        H.assert_not_has(b, "SECRET_ALPHA"); H.assert_has(b, "[+] Answer (-> to show)")

        b = p:key("\r")
        H.assert_has(b, "SECRET_ALPHA"); H.assert_not_has(b, "SECRET_BETA"); H.assert_has(b, "Quiz 1/2 revealed")
        b = p:key("\r")
        H.assert_not_has(b, "SECRET_ALPHA"); H.assert_has(b, "Quiz 0/2 revealed")
        b = p:key("r")
        H.assert_has(b, "SECRET_ALPHA"); H.assert_not_has(b, "SECRET_BETA")
        b = p:key("r")
        H.assert_has(b, "SECRET_BETA"); H.assert_has(b, "Quiz 2/2 revealed")
        H.assert_has(p:key("r"), "all answers shown")
        b = p:key("*")
        H.assert_not_has(b, "SECRET_ALPHA"); H.assert_not_has(b, "SECRET_BETA"); H.assert_has(b, "Quiz 0/2 revealed")
        b = p:key("*")
        H.assert_has(b, "SECRET_ALPHA"); H.assert_has(b, "SECRET_BETA"); H.assert_has(b, "Quiz 2/2 revealed")
        b = p:key("=")
        H.assert_not_has(b, "fold="); H.assert_has(b, "Path = page:folds.html")
        p:key("n")
        b = p:key("\x1b[D")
        H.assert_has(b, "[+] Answer"); H.assert_not_has(b, "SECRET_ALPHA"); H.assert_not_has(b, "SECRET_BETA")
        p:key("*")
        p:key("\x1b[C")
        b = p:key("\x1b[D")
        H.assert_not_has(b, "SECRET_ALPHA"); H.assert_not_has(b, "SECRET_BETA")
        p:quit()

        -- Stable numbering across level filtering: layered.html
        p = new_pager({ "show", "layered.html" }, { env = { TAM_LEVEL = "all" } })
        p:key("1")
        b = p:key("r")
        H.assert_has(b, "SHARED_ANSWER"); H.assert_not_has(b, "EXPERT_ANSWER"); H.assert_has(b, "Quiz 1/1 revealed")
        b = p:key("0")
        H.assert_not_has(b, "EXPERT_ANSWER")
        b = p:key("c")
        H.assert_has(b, "SHARED_ANSWER"); H.assert_not_has(b, "EXPERT_ANSWER")
        p:quit()

        -- Standard-input HTML folding
        p = new_pager({ "show", "-" }, {
            env = { TAM_LEVEL = "all" },
            stdin = '<h1>Input quiz</h1><details class="q"><summary>Input?</summary>INPUT_SECRET</details>',
        })
        H.assert_not_has(p.first, "INPUT_SECRET")
        H.assert_has(p:key("r"), "INPUT_SECRET")
        p:quit()

        -- Fold notices clear on attention movement
        p = new_pager({ "show", "folds.html" }, { env = { TAM_LEVEL = "all" } })
        p:key("\t")
        H.assert_has(p:key("+"), "Quiz 1/2 revealed")
        H.assert_not_has(p:key("d"), "Quiz 1/2 revealed")
        H.assert_has(p:key("r"), "Quiz 2/2 revealed")
        p:quit()

        -- Quiz summary/details spacing, section spacing, and box-width lens alignment
        local quiz_kb = H.tmp .. "/quiz_kb"
        posix.rmtree(quiz_kb)
        posix.copytree(guide, quiz_kb)
        posix.write_file(quiz_kb .. "/quiz.html",
            '<!doctype html><html><head><title>Quiz</title></head><body><h1>Quiz</h1>'
            .. '<section class="quiz">'
            .. '<details class="q">'
            .. '<summary><i>When you read this guide, how much detail do you want?</i></summary>'
            .. '<section data-level="novice"><code>1</code> Novice text only</section>'
            .. '<section data-level="learner"><code>2</code> Learner text only (with teaching examples for practice)</section>'
            .. '<section data-level="expert"><code>3</code> Expert text only (with usage examples as reminders)</section>'
            .. '<code>0</code> All text - you get the whole enchilada!'
            .. '</details>'
            .. '</section></body></html>')
        p = new_pager({ "show", "quiz.html" }, {
            env = { TAM_LEVEL = "all", TAM_KNOWLEDGE_DIR = quiz_kb },
            cols = 80,
        })
        H.assert_has(p.first, "When you read this guide, how much detail do you want?")
        H.assert_has(p.first, "[+] Answer (-> to show)")
        local idx_q = p.first:find("how much detail do you want?", 1, true)
        local idx_a = p.first:find("[+] Answer (-> to show)", 1, true)
        local between = p.first:sub(idx_q + #"how much detail do you want?", idx_a - 1)
        check(#between < 80 and not between:find("\n\n", 1, true), "unexpected spacing between summary and answer")
        b = p:key("r")
        local expected_lines = {
            "[-] Answer (<- to hide) -------------------------------------+",
            " |                                                           |",
            " |                                       Showing novice text |",
            " | 1 Novice text only                                        |",
            " |                                      Showing learner text |",
            " | 2 Learner text only (with teaching examples for practice) |",
            " |                                       Showing expert text |",
            " | 3 Expert text only (with usage examples as reminders)     |",
            " | 0 All text - you get the whole enchilada!                 |",
            " +-----------------------------------------------------------+",
        }
        for _, exp in ipairs(expected_lines) do
            H.assert_has(b, exp, "missing quiz box line: " .. exp)
        end
        H.assert_has(b, "1-17/17")
        p:quit()

        -- <p> and <h1>..<h6> render with one blank line before and after
        p = new_pager({ "show", "-" }, {
            env = { TAM_LEVEL = "all" },
            cols = 80,
            stdin = "<table><tr><td><code>q</code></td><td>quit</td></tr></table>\n"
                .. '<p><section class="quiz">\n'
                .. '<details class="q">\n'
                .. "<summary><i>When you read this guide, how much detail do you want?</i></summary>\n"
                .. '<section data-level="novice"><code>1</code> Novice text only</section>\n'
                .. "</details>\n"
                .. "</section></p>\n"
                .. "<p>nextline</p>",
        })
        H.assert_has(p.first, "When you read this guide, how much detail do you want?")
        H.assert_has(p.first, "[+] Answer (-> to show)")
        H.assert_has(p.first, "nextline")
        H.assert_has(p.first, "1-6/6")
        p:quit()

        local pipe_res = H.tam({ "show", "--pipe", "-" }, {
            stdin = "<h1>H1</h1><h2>H2</h2><h3>H3</h3><h4>H4</h4><h5>H5</h5><h6>H6</h6><p>Last</p>",
            env = H.env({ TAM_KNOWLEDGE_DIR = guide, XDG_STATE_HOME = state }),
        })
        H.assert_ok(pipe_res, "show --pipe - failed")
        local hlines = {}
        local raw_out = pipe_res.stdout:gsub("\n$", "")
        for _, ln in ipairs(split_lit(raw_out, "\n")) do
            hlines[#hlines + 1] = ln:gsub("%s+$", "")
        end
        local want = { "H1", "", "H2", "", "H3", "", "H4", "", "H5", "", "H6", "", "Last" }
        H.assert_eq(#hlines, #want, "heading line count mismatch")
        for i = 1, #want do
            H.assert_eq(hlines[i], want[i], "heading line " .. i .. " mismatch")
        end

        H.pass("level lens: 0-3 persist across links, Back and restarts; TAM_LEVEL and --level override; level line, markers and status row")
    end

    -- =========================================================================
    -- 16. Multi-path interactive navigation
    -- =========================================================================
    do
        local multi = H.tmp .. "/multi-path-corpus"
        local kb = multi .. "/knowledge"
        posix.makedirs(kb .. "/learn/paths")
        posix.makedirs(kb .. "/use")
        posix.write_file(kb .. "/version", "0.81.0\n")

        local function mk(title, track, parent, body, extra_meta)
            extra_meta = extra_meta or ""
            local nav = (title == "Guide") and "" or
                ('<nav aria-label="Breadcrumb"><p><a href="index.html">Guide</a> / ' .. title .. "</p></nav>")
            local topic = title:lower():gsub(" ", "-")
            return "<!doctype html><html><head><title>" .. title .. "</title>"
                .. '<meta name="topic" content="' .. topic .. '">'
                .. '<meta name="summary" content="' .. title .. ' summary">'
                .. '<meta name="level" content="novice">'
                .. '<meta name="track" content="' .. track .. '">'
                .. (parent and ('<meta name="parent" content="' .. parent .. '">') or "")
                .. extra_meta
                .. "</head><body>" .. nav .. "<h1>" .. title .. "</h1>" .. body .. "</body></html>\n"
        end

        posix.write_file(kb .. "/index.html", mk("Guide", "", nil, "<p>Root.</p>"))
        posix.write_file(kb .. "/learn/paths/alpha.html",
            mk("Alpha Track", "learn", "index.html", "<p>Alpha intro.</p>", '<meta name="kind" content="path">')
                :gsub('content="alpha%-track"', 'content="alpha"'))
        posix.write_file(kb .. "/learn/paths/beta.html",
            mk("Beta Track", "learn", "index.html", "<p>Beta intro.</p>", '<meta name="kind" content="path">')
                :gsub('content="beta%-track"', 'content="beta"'))
        posix.write_file(kb .. "/use/shared.html",
            mk("Shared Step", "use", "index.html", '<p>Common lesson. See <a href="use/detour.html">Detour</a>.</p>',
                '<meta name="paths" content="alpha:1, beta:1">'))
        posix.write_file(kb .. "/use/alpha2.html",
            mk("Alpha Two", "use", "index.html", "<p>Second alpha.</p>", '<meta name="paths" content="alpha:2">'))
        posix.write_file(kb .. "/use/beta2.html",
            mk("Beta Two", "use", "index.html", "<p>Second beta.</p>", '<meta name="paths" content="beta:2">'))
        posix.write_file(kb .. "/use/detour.html",
            mk("Detour Page", "use", "index.html", "<p>Side note.</p>"))

        local bres = H.run({ (arg and arg[-1]) or "lua5.5", "-e", string.format("os.exit(dofile(%q).main(%q))", H.root .. "/tools/build-index.lua", multi) })
        H.assert_ok(bres, "build-index.lua failed on multi-path fixture")

        local state = H.tmp .. "/mpath-state"
        local p_pty = spawn_tam({ "show", "use/shared" }, kb, {
            cols = 140,
            extra_env = { XDG_STATE_HOME = state, TAM_LEVEL = false },
        })
        local screen = strip_ansi(p_pty:read_available(0.10, 0.01))

        local function key(k)
            p_pty:read_available(0.002, 0.001)
            p_pty:write(k)
            local out = strip_ansi(p_pty:read_available(0.05, 0.008))
            screen = screen .. out
            return out
        end

        local function click_target(substr)
            for _ = 1, 12 do
                local out = key("\t")
                if out:find(substr, 1, true) then
                    return key("\r")
                end
            end
            H.fail("never saw target " .. substr .. " while tabbing:\n" .. screen:sub(1, 600))
        end

        -- 1. Unattached shared page offers Follow a path from here; picking Alpha activates it.
        H.assert_has(screen, "Follow a path from here:")
        H.assert_has(screen, "Alpha Track (Step 1 of 2)")
        H.assert_has(screen, "Beta Track (Step 1 of 2)")
        local b = click_target("use/shared.html?path=alpha")
        H.assert_has(b, "Following path: alpha")
        H.assert_has(b, "Learning path: Alpha Track (Step 1 of 2)")
        H.assert_has(b, "Next: Alpha Two")
        H.assert_has(b, "Switch course: Beta Track (Step 1 of 2)")

        -- 2. Switch course stays on same page and flips Next target to Beta Two.
        b = click_target("use/shared.html?path=beta")
        H.assert_has(b, "Following path: beta")
        H.assert_has(b, "Learning path: Beta Track (Step 1 of 2)")
        H.assert_has(b, "Next: Beta Two")

        -- 3. Follow Next: Beta Two -> keeps Beta active and shows Path complete.
        b = click_target("use/beta2.html?path=beta")
        H.assert_has(b, "Second beta.")
        H.assert_has(b, "Learning path: Beta Track (Step 2 of 2)")
        H.assert_has(b, "Path complete")

        -- 4. Left Arrow returns to Shared Step on Beta; Detour shows Active path + Resume path; Left Arrow returns.
        b = key("\x1b[D")
        H.assert_has(b, "Learning path: Beta Track (Step 1 of 2)")
        b = click_target("use/detour.html")
        H.assert_has(b, "Side note.")
        H.assert_has(b, "Active path: Beta Track (off-path page)")
        H.assert_has(b, "Resume path")
        b = key("\x1b[D")
        H.assert_has(b, "Learning path: Beta Track (Step 1 of 2)")

        p_pty:write("q"); p_pty:close()
        H.pass("multi-path PTY navigation: course picker, switch course, path continuity, and detour recovery")
    end
end
