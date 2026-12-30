#!/usr/bin/env lua5.5
-- Unit tests for tools/check-keybinding-reference.lua (W75).

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;"
    .. REPO .. "/../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local T = require("test")
local checker = require("check-keybinding-reference")

local S = T.suite("test_keybinding_reference")

local DEFAULTS = [[
tp.bind("Meta+k", tp.dsp.spawn("keys"), { desc = "Keybindings" })
tp.bind("Print", tp.dsp.spawn("shot"), { desc = "Screenshot" })
for tag = 1, 3 do
  tp.bind("Meta+" .. "code:" .. tostring(tag + 9), tp.dsp.tag("view", tag), { desc = "Tag" })
end
tp.mouse_bind("Meta+mouse:272", tp.dsp.mouse_move(), { desc = "Move window" })
]]

local function fixture(page)
    local work = assert(posix.mkdtemp("tam-keyref-"))
    local defaults = posix.join(work, "defaults.lua")
    local pagefile = posix.join(work, "page.html")
    assert(posix.write_file(defaults, DEFAULTS))
    assert(posix.write_file(pagefile, page))
    local errors = checker.check(defaults, pagefile)
    posix.rmtree(work)
    return table.concat(errors, "\n"), #errors
end

local function page_with(chord, kb, mouse)
    return "<html><body><p>There are " .. kb .. " keyboard binds and "
        .. mouse .. " mouse binds.</p><table><tr><td><code>" .. chord
        .. "</code></td></tr></table></body></html>"
end

S.test("loop-generated chords load with exact counts", function()
    local loaded, err = checker.load_defaults("/nonexistent.lua")
    T.eq(loaded, nil)
    T.contains(tostring(err), "cannot load defaults")

    local work = assert(posix.mkdtemp("tam-keyref-"))
    local defaults = posix.join(work, "defaults.lua")
    assert(posix.write_file(defaults, DEFAULTS))
    local got, gerr = checker.load_defaults(defaults)
    posix.rmtree(work)
    T.eq(gerr, nil)
    T.eq(#got.binds, 5)
    T.eq(#got.mouse, 1)
end)

S.test("digit alias and normalization", function()
    T.eq(checker.normalize("Meta + 1"), "meta+code:10")
    T.eq(checker.normalize("Meta+Ctrl+Shift+9"), "meta+ctrl+shift+code:18")
    T.eq(checker.normalize("Meta+BackSpace"), "meta+backspace")
    T.eq(checker.normalize("F12"), "f12")
end)

S.test("clean fixture page passes", function()
    local text, n = fixture(page_with("Meta+code:12", 5, 1))
    T.eq(n, 0, text)
end)

S.test("tag digit spelling passes against generated chords", function()
    local text, n = fixture(page_with("Meta+3", 5, 1))
    T.eq(n, 0, text)
end)

S.test("unknown chord is reported", function()
    local text, n = fixture(page_with("Meta+Ctrl+Z", 5, 1))
    T.eq(n, 1, text)
    T.contains(text, "which the shipped defaults do not bind")
end)

S.test("wrong stated count is reported", function()
    local text, n = fixture(page_with("Meta+k", 4, 1))
    T.eq(n, 1, text)
    T.contains(text, "page states 4 keyboard binds, defaults register 5")
end)

S.test("missing stated count is reported", function()
    local text, n = fixture("<html><body><code>Meta+k</code></body></html>")
    T.eq(n, 2, text)
    T.contains(text, "page states no keyboard bind count")
end)

S.test("main fails without both arguments", function()
    T.eq(checker.main({ "--page", "/nonexistent.html" }), 1)
    T.eq(checker.main({ "--defaults", "/nonexistent.lua", "--page", "/nonexistent.html" }), 1)
end)

return S
