#!/usr/bin/env luajit
-- external_links.lua: External links: confirm, then hand off to a browser; OSC 8 hyperlinks.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. here .. "/?.lua;" .. package.path

local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local re = require("tam.re")
local ps = require("pager_screen")

local PAGE = "external-links"
local URL = "https://example.org/tam"

local function stub(dir, name, body)
    local p = posix.join(dir, name)
    assert(posix.write_file(p, body))
    assert(posix.chmod(p, tonumber("755", 8)))
    return p
end

local function wait_for(path, timeout)
    local deadline = posix.monotonic() + (timeout or 2.0)
    while posix.monotonic() < deadline do
        local st = posix.stat(path)
        if st and st.size > 0 then return true end
        posix.sleep(0.02)
    end
    return false
end

local function read_lines(path)
    local txt = posix.read_file(path) or ""
    local out = {}
    for line in txt:gmatch("[^\n]+") do out[#out + 1] = line end
    return out
end

local function eq_list(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end

local function merge(base, extra)
    local out = {}
    for k, v in pairs(base) do out[k] = v end
    for k, v in pairs(extra) do out[k] = v end
    return out
end

local Pager = {}
Pager.__index = Pager

function Pager.new(binary, fixtures, env, term, cols, page)
    term = term or "xterm-256color"
    cols = cols or 120
    page = page or PAGE
    local pty = ps.start(binary, fixtures, term, 24, cols, env, page)
    local screen = ps.Screen(24, cols)
    local initial = ps.read_available(pty, 0.3)
    screen:feed(initial)
    return setmetatable({ pty = pty, screen = screen, initial = initial }, Pager)
end

function Pager:key(data, wait)
    if #data > 0 then self.pty:write(data) end
    local raw = ps.read_available(self.pty, wait or 0.12)
    self.screen:feed(raw)
    return raw
end

function Pager:status()
    return self.screen:line(21)
end

function Pager:stop()
    ps.stop(self.pty)
end

local function manual_links(binary, fixtures)
    local url = "https://example.org/long-path/one(two)/another-very-long-component?x=1&y=2#end"
    local page = "man:link-fixture(1)"
    local work = assert(posix.mkdtemp("tam-extman-"))
    local ok, err = pcall(function()
        local out = posix.join(work, "browser-args")
        stub(work, "man", '#!/bin/sh\nprintf "%s\\n" "$TAM_TEST_MAN_PAGE"\n')
        stub(work, "groff", '#!/bin/sh\ncat "$TAM_TEST_MAN_PAGE"\n')
        stub(work, "browser-stub", '#!/bin/sh\nprintf "%s\\n" "$@" > "$TAM_TEST_OUT"\n')
        local env = {
            PATH = work .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
            WAYLAND_DISPLAY = "test",
            BROWSER = "browser-stub %s",
            TAM_TEST_OUT = out,
            TAM_TEST_MAN_PAGE = posix.join(fixtures, "man-urls.html"),
            XDG_CACHE_HOME = work, XDG_RUNTIME_DIR = work, XDG_STATE_HOME = work,
        }
        local expected = {
            url, "https://example.com/docs", "HTTP://[::1]/keep-period.",
            "https://example.org/keep-comma,", "https://example.org/a%20b(item)",
            "https://example.net/explicit", "https://example.org/code",
            "https://example.org/cell", "man:sed(1)",
        }
        local target_re = re.compile([[^\s*\[\d+\] ((?:https?://|ftp://|man:).+)$]], bit.bor(re.M, re.I))
        for _, args in ipairs({ { "show", page }, { "man", "1", "link-fixture" } }) do
            local argv = { binary }
            for i = 1, #args do argv[#argv + 1] = args[i] end
            argv[#argv + 1] = "--pipe"
            local r = proc.run(argv, {
                env = merge(env, { TAM_KNOWLEDGE_DIR = fixtures }),
                inherit_env = true, capture = true, check = true,
            })
            assert(not r.stdout:find("\x1b", 1, true), "manual pipe output carries escapes")
            local targets = target_re:findall(r.stdout)
            assert(eq_list(targets, expected), "manual targets mismatch:\n" .. r.stdout)
        end

        local p = Pager.new(binary, fixtures, env, "xterm-256color", 52, page)
        local pok, perr = pcall(function()
            p:key("\t")
            local osc_re = re.compile([[\x1b\]8;id=(tam\d+);]] .. re.escape(url) .. [[\x1b\\]])
            local osc_ids = osc_re:findall(p.initial)
            assert(#osc_ids > 1, "expected >1 OSC 8 segments")
            for i = 2, #osc_ids do assert(osc_ids[i] == osc_ids[1], "OSC 8 id mismatch") end
            p:key("\r")
            assert(p:status():find("Enter again opens it", 1, true), p:status())
            assert(not posix.exists(out), "manual link opened on first press")
            p:key("\r", 0.3)
            assert(wait_for(out), "manual link did not reach browser")
            assert(eq_list(read_lines(out), { url }), "manual URL changed before handoff")
            p:key("\t")
            assert(p:status():find("-> https://example.com/docs", 1, true), p:status())
        end)
        p:stop()
        if not pok then error(perr, 0) end
    end)
    posix.rmtree(work)
    if not ok then error(err, 0) end
end

local function main()
    local binary = posix.abspath(arg[1])
    local fixtures = posix.abspath(arg[2])
    local work = assert(posix.mkdtemp("tam-ext-"))
    local ok, err = pcall(function()
        local bin_dir = posix.join(work, "bin")
        assert(posix.makedirs(bin_dir))
        local out = posix.join(work, "args")
        stub(bin_dir, "browser-stub", '#!/bin/sh\nprintf "%s\\n" "$@" > "$TAM_TEST_OUT"\n')
        stub(bin_dir, "broken-stub", "#!/nonexistent/interpreter\n")
        stub(bin_dir, "text-stub",
            '#!/bin/sh\n' ..
            'printf "%s\\n" "$@" > "$TAM_TEST_OUT.tmp"\n' ..
            '[ -t 0 ] && [ -t 1 ] && echo tty >> "$TAM_TEST_OUT.tmp"\n' ..
            'stty -a | grep -q -- " icanon" && echo cooked >> "$TAM_TEST_OUT.tmp"\n' ..
            'echo TEXT-BROWSER-RAN\n' ..
            'mv "$TAM_TEST_OUT.tmp" "$TAM_TEST_OUT"\n')
        local path = bin_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin")
        local graphical = {
            WAYLAND_DISPLAY = "test", DISPLAY = "", PATH = path,
            BROWSER = "browser-stub --new %s", TAM_TEST_OUT = out,
        }

        local p = Pager.new(binary, fixtures, graphical)
        assert(p.initial:find("\x1b]8;id=tam", 1, true) and p.initial:find(URL .. "\x1b\\", 1, true),
            "web link is not an OSC 8 hyperlink")
        assert(not p.initial:find("ftp://example.org/file\x1b\\", 1, true))
        assert(not p.initial:find("has space\x1b\\", 1, true))
        p:key("\t")
        assert(p:status():find("-> " .. URL, 1, true), p:status())
        p:key("\r")
        assert(p:status():find("Enter again opens it in browser-stub", 1, true), p:status())
        assert(not posix.exists(out))
        p:key("N")
        assert(not p:status():find("Enter again", 1, true), p:status())
        p:key("\r")
        assert(p:status():find("Enter again opens it in browser-stub", 1, true), p:status())
        p:key("\r", 0.3)
        assert(wait_for(out), "browser did not run on second press")
        assert(eq_list(read_lines(out), { "--new", URL }))
        assert(p:status():find("opened in browser-stub", 1, true), p:status())
        posix.unlink(out)

        p:key("\t"); p:key("\r")
        assert(p:status():find("cannot open ftp: links", 1, true), p:status())
        p:key("\t"); p:key("\r")
        assert(p:status():find("cannot open malformed link", 1, true), p:status())
        p:key("\r")
        assert(not posix.exists(out))
        p:stop()

        p = Pager.new(binary, fixtures, graphical, "xterm-256color", 60)
        p:key("\t"); p:key("\r")
        assert(p:status():find("Enter again opens it in browser-stub", 1, true), p:status())
        p:stop()

        p = Pager.new(binary, fixtures, merge(graphical, { BROWSER = "no-such-browser", PATH = bin_dir }))
        p:key("\t"); p:key("\r")
        assert(p:status():find("no browser found; set BROWSER", 1, true), p:status())
        p:stop()

        p = Pager.new(binary, fixtures, merge(graphical, { BROWSER = "broken-stub" }))
        p:key("\t"); p:key("\r"); p:key("\r", 0.3)
        assert(p:status():find("cannot start broken-stub", 1, true), p:status())
        p:stop()

        local console = merge(graphical, { WAYLAND_DISPLAY = "", TAM_TEXT_BROWSER = "text-stub" })
        p = Pager.new(binary, fixtures, console)
        p:key("\t"); p:key("\r")
        assert(p:status():find("Enter again opens it in text-stub", 1, true), p:status())
        local raw = p:key("\r", 0.6)
        assert(wait_for(out), "text browser did not run")
        assert(eq_list(read_lines(out), { URL, "tty", "cooked" }))
        assert(raw:find("TEXT-BROWSER-RAN", 1, true))
        p:key("", 0.2)
        assert(p:status():find("back from text-stub", 1, true), p:status())
        local redrawn = false
        for r = 0, 22 do if p.screen:line(r):find("External links", 1, true) then redrawn = true; break end end
        assert(redrawn, "page not redrawn")
        p:key("\t")
        assert(p:status():find("-> ftp://example.org/file", 1, true), p:status())
        p:stop()

        p = Pager.new(binary, fixtures, graphical, "linux")
        assert(not p.initial:find("\x1b]8;", 1, true))
        p:stop()

        local pr = proc.run({ binary, "show", PAGE, "--pipe" }, {
            env = { TAM_KNOWLEDGE_DIR = fixtures }, inherit_env = true, capture = true, check = true,
        })
        assert(not pr.stdout:find("\x1b", 1, true))

        manual_links(binary, fixtures)
        io.stdout:write("ok - external links: confirm then open, refusals, console hand-off, OSC 8\n")
    end)
    posix.rmtree(work)
    if not ok then
        io.stderr:write("FAIL: " .. tostring(err) .. "\n")
        os.exit(1)
    end
end

main()
