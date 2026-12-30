#!/usr/bin/env lua5.5
-- Self-test suite for tam-bud/tools/lib/
local dir = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = dir .. "/?.lua;" .. dir .. "/../../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local re = require("tam.re")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local html = require("html")
local gzip = require("gzip")
local proc = require("tam.proc")
local cli = require("tam.cli")
local bit = require("bit")
local T = require("test")

local S = T.suite("tools/lib")

S.test("sha256 known vectors", function()
    T.eq(sha256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    T.eq(sha256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    T.eq(sha256.hex("hello world\n"), "a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447")
end)

S.test("json encode/decode + strict mode", function()
    local obj = { b = 2, a = "hello\n\"world\"", c = json.array({ 1, true, json.null }), e = json.array() }
    local s = json.encode(obj, { sort_keys = true, compact = true })
    T.eq(s, '{"a":"hello\\n\\"world\\"","b":2,"c":[1,true,null],"e":[]}')
    local d = json.decode(s)
    T.eq(d.a, 'hello\n"world"')
    T.eq(d.b, 2)
    T.eq(d.c[1], 1)
    T.eq(d.c[2], true)
    T.ok(d.c[3] == json.null)
    T.raises(function() json.decode('{"a":1,"a":2}', { strict_keys = true }) end, "duplicate key")
    local deep = string.rep("[", 35) .. "0" .. string.rep("]", 35)
    T.raises(function() json.decode(deep, { max_depth = 32 }) end, "nesting depth")
end)

S.test("re PCRE2 JIT lookbehind, backreference, sub", function()
    local r = re.compile([=[(?<![\w-])href\s*=\s*["']([^"']*)["']]=], re.I)
    local m = r:search('<a data-href="bad" HREF="good.html">x</a>')
    T.ok(m ~= nil)
    T.eq(m:group(1), "good.html")

    local op = re.compile([[<(code|pre)\b[^>]*>.*?</\1\s*>]], bit.bor(re.I, re.S))
    local stripped = op:sub("", "keep <code>drop\nme</code> end")
    T.eq(stripped, "keep  end")

    local slug = re.compile("^[a-z0-9][a-z0-9-]*$")
    T.ok(slug:fullmatch("foo-bar-1") ~= nil)
    T.ok(slug:fullmatch("Foo") == nil)
end)

S.test("html parser + entities + unquote", function()
    local events = {}
    html.parse('<html><meta name="topic" content="a&amp;b"/><p>Hi &mdash; &#x41;<!-- c --></p></html>', {
        handle_starttag = function(_, tag, attrs) events[#events + 1] = "S:" .. tag .. ":" .. #attrs end,
        handle_startendtag = function(_, tag, attrs)
            local d = html.attrs_dict(attrs)
            events[#events + 1] = "SE:" .. tag .. ":" .. (d.content or "")
        end,
        handle_endtag = function(_, tag) events[#events + 1] = "E:" .. tag end,
        handle_data = function(_, data) events[#events + 1] = "D:" .. data end,
        handle_comment = function(_, c) events[#events + 1] = "C:" .. c end,
    })
    T.eq(events, { "S:html:0", "SE:meta:a&b", "S:p:0", "D:Hi — A", "C: c ", "E:p", "E:html" })
    T.eq(html.unquote("foo%20bar%2Fbaz"), "foo bar/baz")
end)

S.test("posix fs, atomic_write, flock, gzip", function()
    T.with_tempdir(function(tmp)
        local p = tmp .. "/sub/file.txt"
        T.ok(posix.atomic_write(p, "hello\n"))
        T.eq(posix.read_file(p), "hello\n")
        T.ok(posix.is_file(p))
        local files = posix.walk_files(tmp)
        T.eq(#files, 1)
        T.eq(files[1].rel, "sub/file.txt")
        local locked = posix.with_flock(tmp .. "/lock", function() return 42 end)
        T.eq(locked, 42)

        local gzp = tmp .. "/test.gz"
        T.ok(gzip.write_file(gzp, "compressed payload 123"))
        T.eq(gzip.read_file(gzp), "compressed payload 123")

        T.eq(posix.which("/bin/sh"), "/bin/sh")
        T.ok(posix.which("sh") ~= nil)
        T.eq(posix.which("definitely-not-a-real-binary-xyz"), nil)
    end)
end)

S.test("proc.run, proc.run_pool, and PTY", function()
    local r = proc.run({ "/usr/bin/printf", "hello %s", "luajit" }, { capture = true })
    T.eq(r.code, 0)
    T.eq(r.stdout, "hello luajit")

    local specs = {}
    for i = 1, 8 do
        specs[i] = { argv = { "/usr/bin/echo", tostring(i) }, tag = i }
    end
    local seen = {}
    local ok = proc.run_pool(specs, 4, function(spec, res)
        T.eq(res.code, 0)
        seen[spec.tag] = res.stdout:gsub("%s+$", "")
    end)
    T.ok(ok)
    T.eq(seen[8], "8")

    local pty = proc.pty_spawn({ "/bin/sh", "-c", "printf 'PTY-OK\\n'" }, { rows = 24, cols = 80 })
    local out = pty:read_available(1.0, 0.05)
    local rc = pty:close()
    T.eq(rc, 0)
    T.contains(out, "PTY-OK")
end)

S.test("cli parser", function()
    local opts = cli.parse({ "--root", "/tmp", "--check", "--scope=a", "--scope", "b", "pos1" }, {
        flags = { check = true },
        options = { root = true },
        multi = { scope = true },
    })
    T.eq(opts.root, "/tmp")
    T.eq(opts.check, true)
    T.eq(opts.scope, { "a", "b" })
    T.eq(opts.positional, { "pos1" })
end)

if arg and arg[0] and arg[0]:match("test_lib%.lua$") then
    local ok = S.run({ verbose = true })
    os.exit(ok and 0 or 1)
end

return S
