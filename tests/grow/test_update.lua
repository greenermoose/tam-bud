local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local update = require("tam_rootstock.update")
local S = T.suite("Shared drive updates")

local function parse(...)
    return update.parse({ "update", ... })
end

local function fails(message, ...)
    local ok, reason = pcall(parse, ...)
    T.ok(not ok)
    T.contains(tostring(reason), message)
end

S.test("all three update modes and the recovery commands have separate options", function()
    T.ok(parse("--rootstock").rootstock)
    T.eq(parse("--scion", "origin/dev", "--user", "tester").ref, "origin/dev")
    local both = parse("--rootstock", "--scion", "abc123", "--user", "tester", "--apply")
    T.ok(both.rootstock and both.apply)
    T.eq(both.ref, "abc123")
    T.eq(parse("--undo", "alpine", "--apply").undo, "alpine")
    T.ok(parse("--accept").accept)
    fails("choose --rootstock", "--apply")
    fails("--scion needs a value", "--scion", "--apply")
    fails("--user needs", "--scion", "abc123")
    fails("--git-base and --jobs", "--rootstock", "--jobs", "4")
    fails("separate commands", "--rootstock", "--accept")
    fails("separate commands", "--undo", "arch", "--accept")
    fails("repeated option", "--scion", "abc", "--scion", "def")
end)

S.test("undo from USB names the drive exactly, and only undo takes a drive", function()
    local drive = { "--drive", "/dev/sda", "--size", "100", "--serial", "S1" }
    T.eq(parse("--undo", "alpine", table.unpack(drive)).drive, "/dev/sda")
    fails("--serial is missing", "--undo", "alpine", "--drive", "/dev/sda", "--size", "100")
    fails("--drive is missing", "--undo", "alpine", "--serial", "S1")
    fails("are for --undo", "--accept", table.unpack(drive))
    fails("are for --undo", "--rootstock", "--drive", "/dev/sda")
    fails("are for --undo", "--rootstock", "--passphrase-file", "/x")
end)

S.test("the settings that open another drive pass that drive's own menu", function()
    for _, name in ipairs({ "arch", "alpine", "void", "gentoo" }) do
        local stock = require("tam_rootstock." .. name)
        T.eq(update.settings(stock, "abc"), "root=UUID=abc")
        T.eq(update.settings(stock, "abc", "def"), "root=UUID=abc " .. stock.unlock:format("def"))
    end
end)

S.test("a wrong passphrase is asked again, and five are enough", function()
    local luks = require("tam_rootstock.luks")
    local said = {}
    local function log(text) said[#said + 1] = text end
    local typed, tries = { "wrong", "right" }, 0
    luks.unlock(function(text) return text == "right" end, log, function()
        tries = tries + 1
        return typed[tries]
    end)
    T.eq(tries, 2)
    T.eq(#said, 1)
    T.ok(not said[1]:find("wrong", 1, true))
    local ok, reason = pcall(luks.unlock, function() return false end, log, function() return "wrong" end)
    T.ok(not ok)
    T.contains(tostring(reason), "Nothing was changed")
end)

S.test("each rootstock runs its native package update", function()
    local function command(name)
        return update.package_command({ name = name, source = { official = true } })
    end
    T.eq(command("arch"), "pacman -Syu --noconfirm")
    T.eq(command("alpine"), "apk update && apk upgrade")
    T.eq(command("void"), "xbps-install -Suy && xbps-install -Suy")
    T.contains(command("gentoo"), "emerge --sync")
    T.contains(command("gentoo"), "-uD @world")
    T.ok(not command("gentoo"):find("-uDN", 1, true))
end)

S.test("a mirror that does not answer stops the update before any change", function()
    local asked = {}
    local function options(name, found)
        return { name = name, scion = "abc", repositories = "git://127.0.0.1:1", source = {
            official = false,
            exists = function(path) asked[#asked + 1] = path; return found end,
            url = function(path) return "http://127.0.0.1:1/" .. path end,
        } }
    end
    local ok, reason = pcall(update.reach, options("arch", false))
    T.ok(not ok)
    T.contains(tostring(reason), "the mirror does not answer")
    ok, reason = pcall(update.reach, options("void", true), true, function() return false end)
    T.ok(not ok)
    T.contains(tostring(reason), "the Git server does not answer")
    T.eq(asked[#asked], "current/musl/x86_64-musl-repodata")
    update.reach(options("gentoo", true), false, function() return true end)
end)

S.test("the pinned tam-bud grows its cultivar and never replaces a newer one", function()
    local command = update.grow_command({ name = "void", user = "tester", repositories = "git://h:1" }, "abc123")
    T.contains(command, "TAM_IMAGE=1 sh '/opt/tam-bud-pin/tam-bud/grow/start.sh' grow --user 'tester'")
    T.contains(command, "--ref abc123 --git-base 'git://h:1' --apply")
    T.ok(not update.grow_command({ name = "gentoo", user = "t", repositories = "x" }, "a"):find("TAM_IMAGE", 1, true))
    T.ok(update.replaces("0.114.1", nil))
    T.ok(update.replaces("0.114.1", "0.114.1"))
    T.ok(update.replaces("0.120.0", "0.114.1"))
    T.ok(not update.replaces("0.113.2", "0.114.1"))
end)

return S
