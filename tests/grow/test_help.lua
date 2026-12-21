local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local fs = require("tam.posix")
local help = require("tam_grow.help")
local S = T.suite("Grow installation help")
local text = assert(fs.read_file("docs/install-help.txt"))

S.test("test_topics_cover_the_whole_file", function()
    local topics = help.topics(text)
    T.eq(#topics, 9)
    local joined = {}
    for _, topic in ipairs(topics) do joined[#joined + 1] = topic.text end
    local start = assert(text:find("1. STARTUP", 1, true))
    T.eq((table.concat(joined):gsub("\n+", "\n")), (text:sub(start):gsub("\n+", "\n")))
end)

S.test("test_topics_are_found_by_number_title_and_text", function()
    local alpine = help.render(text, "alpine")
    T.contains(alpine, "6. ALPINE LINUX WITH OPENRC")
    T.not_contains(alpine, "Podman")
    T.eq(help.render(text, "6"), alpine)
    T.eq(help.render(text, "ALPINE"), alpine)
    local void = help.render(text, "void")
    T.contains(void, "7. VOID LINUX WITH RUNIT")
    T.not_contains(void, "ALPINE")
    T.eq(help.render(text, "7"), void)
    T.contains(void, "ln -s /etc/sv/wpa_supplicant /var/service/wpa_supplicant")
    T.contains(void, "x86_64-musl")
    T.contains(void, "not ready for Void")
    T.contains(void, "gpasswd -d NAME network")
    T.contains(void, "xbps-install -S wireless-regdb")
    T.contains(help.render(text, "regulatory"), "7. VOID")
    -- The first-desktop error leads to the restart advice (K87, Slice 14).
    local gpu = help.render(text, "cannot take GPU")
    T.contains(gpu, "7. VOID")
    T.contains(gpu, "restart\nthe computer before the first desktop")
    local wifi = help.render(text, "wifi")
    T.contains(wifi, "2. NO NETWORK CONNECTION")
    T.contains(wifi, "6. ALPINE")
    T.contains(wifi, "7. VOID")
    T.eq(help.render(text, "all"), text)
    T.eq(help.render(text, "no such words"), nil)
    local count = 0
    for _ in help.render(text):gmatch("\n") do count = count + 1 end
    T.ok(count <= 24, "the topic list must fit one console screen")
end)

S.test("test_command_prints_help_and_reports_unknown_topics", function()
    local lua = arg[-1] or "lua"
    local r = P.run({ lua, "-E", "grow/main.lua", "help" })
    T.eq(r.code, 0, r.stderr)
    T.contains(r.stdout, "6. ALPINE LINUX WITH OPENRC")
    r = P.run({ lua, "-E", "grow/main.lua", "help", "no", "network" })
    T.eq(r.code, 0, r.stderr)
    T.contains(r.stdout, "2. NO NETWORK CONNECTION ON AN OLDER MAC")
    r = P.run({ lua, "-E", "grow/main.lua", "help", "zebra" })
    T.eq(r.code, 1)
    T.contains(r.stderr, "tam grow: no installation help about 'zebra'")
end)

S.test("test_installed_copy_comes_first", function()
    T.with_tempdir(function(tmp)
        assert(fs.makedirs(tmp .. "/grow"))
        assert(fs.makedirs(tmp .. "/docs"))
        assert(fs.write_file(tmp .. "/docs/install-help.txt", "source\n"))
        T.eq(help.path(tmp .. "/grow"), tmp .. "/grow/../docs/install-help.txt")
        assert(fs.write_file(tmp .. "/grow/install-help.txt", "installed\n"))
        T.eq(help.path(tmp .. "/grow"), tmp .. "/grow/install-help.txt")
    end)
end)

return S
