local T = require("tam_test")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") or "")
    .. "/.local/share/tamlinux/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local arch = require("tam_rootstock.arch")
local pack = require("tam_rootstock.pack")
local S = T.suite("Arch image")

local function fails(wanted, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. wanted)
    T.contains(tostring(reason), wanted)
end

local function touch(path)
    assert(io.open(path, "wb")):close()
end

S.test("an Arch build names its local packages", function()
    local options = { rootstock = "arch", work = "/w", out = "/o", local_packages = "/p" }
    pack.check_build(options)
    options.local_packages = nil
    fails("--local-packages", pack.check_build, options)
    options.local_packages = "/p;rm"
    fails("--local-packages", pack.check_build, options)
    options.rootstock, options.local_packages = "plan9", "/p"
    fails("not plan9", pack.check_build, options)
end)

S.test("exactly one of each local package is wanted", function()
    T.with_tempdir(function(folder)
        fails("chromium-tamlinux", arch.local_files, folder)
        touch(folder .. "/chromium-tamlinux-1-1-x86_64.pkg.tar.zst")
        fails("ibus-tamlinux", arch.local_files, folder)
        touch(folder .. "/ibus-tamlinux-1-1-x86_64.pkg.tar.zst")
        T.eq(#arch.local_files(folder), 2)
        touch(folder .. "/ibus-tamlinux-2-1-x86_64.pkg.tar.zst")
        fails("holds 2", arch.local_files, folder)
    end)
end)

S.test("only an image build may grow Arch", function()
    T.contains(pack.grow_command({ rootstock = "arch" }), "TAM_IMAGE=1 sh /opt/tam-bud/grow/start.sh")
    T.ok(not pack.grow_command({ rootstock = "gentoo" }):find("TAM_IMAGE", 1, true))
end)

S.test("the packages leave out what was decided", function()
    local held = {}
    for _, name in ipairs(arch.packages) do held[name] = true end
    for _, name in ipairs({ "base-devel", "oo7", "chromium", "gtk3", "xdg-desktop-portal-gtk" }) do
        T.ok(not held[name], name .. " is in the image's package list")
    end
    for _, name in ipairs({ "linux-firmware", "procps-ng", "wireless-regdb" }) do
        T.ok(held[name], name .. " is missing")
    end
end)

S.test("a new image can look up names", function()
    T.contains(arch.services, "systemd-resolved.service")
    T.contains(arch.services, "NetworkManager.service")
end)

S.test("pacman reads a mirror in Arch's own layout", function()
    T.contains(arch.pacman_conf("http://host/distro/arch/"), "Server = http://host/distro/arch/$repo/os/$arch\n")
    T.contains(arch.pacman_conf("http://host/distro/arch"), "SigLevel = Required DatabaseOptional")
end)

S.test("the build reads the target's pacman hooks", function()
    T.contains(arch.pacman_conf("http://host", "/w/root/etc/pacman.d/hooks/"),
        "\nHookDir = /w/root/etc/pacman.d/hooks/\n")
end)

S.test("the initramfs is not fitted to the builder", function()
    T.ok(not arch.initcpio:find("autodetect", 1, true))
    T.contains(arch.initcpio, "btrfs")
end)

S.test("the pacman key is scrubbed and made again", function()
    T.contains(pack.systems.arch.scrub, "/etc/pacman.d/gnupg")
    T.contains(pack.systems.arch.keys, "pacman-key --init")
end)

S.test("a settings file under /etc counts, one that leads elsewhere does not", function()
    local preflight = require("tam_grow.preflight")
    T.with_tempdir(function(root)
        assert(os.execute(("mkdir -p '%s/etc/xdg' '%s/home'"):format(root, root)))
        touch(root .. "/etc/xdg/portals.conf")
        touch(root .. "/home/other.conf")
        T.ok(preflight.native_file(root, "etc/xdg/portals.conf", 4))
        assert(os.execute(("ln -s ../../home/other.conf '%s/etc/xdg/stray.conf'"):format(root)))
        T.ok(not preflight.native_file(root, "etc/xdg/stray.conf", 4))
        T.ok(not preflight.native_file(root, "usr/missing", 4))
    end)
end)

return S
