local T = require("tam_test")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") or "")
    .. "/.local/share/tamlinux/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local void = require("tam_rootstock.void")
local S = T.suite("Void images")

local function has(list, name)
    return (" " .. table.concat(list, " ") .. " "):find(" " .. name .. " ", 1, true) ~= nil
end

S.test("the base system leaves out GRUB, the meta packages and oo7", function()
    for _, name in ipairs({ "base-system", "base-devel", "grub", "linux-headers", "dejavu-fonts-ttf",
        "linux-firmware-qualcomm", "oo7" }) do
        T.ok(not has(void.base, name), name)
    end
    for _, name in ipairs({ "base-minimal", "linux6.18", "binutils", "gcc", "make", "patch", "xz",
        "procps-ng", "wireless-regdb", "intel-ucode", "iputils" }) do
        T.ok(has(void.base, name), name)
    end
end)

S.test("firmware Arch does not install is never unpacked", function()
    for _, folder in ipairs({ "mellanox", "mrvl", "qed" }) do
        T.contains(void.noextract, "noextract=/usr/lib/firmware/" .. folder .. "/*\n")
    end
    T.ok(not void.noextract:find("intel", 1, true))
    T.ok(not void.noextract:find("ath1", 1, true))
end)

S.test("the initramfs is built for any computer", function()
    T.contains(void.dracut, 'hostonly="no"')
    for _, driver in ipairs({ "btrfs", "usb-storage", "ahci", "usbhid" }) do
        T.contains(void.dracut, " " .. driver .. " ")
    end
end)

S.test("an image build accepts Void and grows it as an image", function()
    local pack = require("tam_rootstock.pack")
    pack.check_build({ rootstock = "void", work = "/w", out = "/o" })
    T.contains(pack.grow_command({ rootstock = "void" }), "TAM_IMAGE=1 sh ")
    T.ok(not pack.grow_command({ rootstock = "gentoo" }):find("TAM_IMAGE", 1, true))
end)

S.test("mirror files are found below current/", function()
    T.eq(void.limine.path, "current/limine/limine-binary-12.12.0.tar.xz")
    T.eq(require("tam_rootstock.gentoo").limine.path, "limine/limine-binary-12.12.0.tar.xz")
end)

S.test("a finished image asks Void's own site for updates", function()
    T.eq(void.server_file, "/etc/xbps.d/00-repository-main.conf")
    T.eq(void.server(void.official),
        "repository=https://repo-default.voidlinux.org/current/musl\n"
        .. "repository=https://repo-default.voidlinux.org/current/musl/nonfree\n")
end)

S.test("the desktop takes over the network only from dhcpcd", function()
    local function words(enabled)
        local commands, kept = void.service_commands(enabled)
        return table.concat(commands, "\n"), kept
    end
    local text, kept = words({ dhcpcd = true })
    T.contains(text, "rm -f /etc/runit/runsvdir/default/dhcpcd")
    T.contains(text, "ln -sfn /etc/sv/NetworkManager /etc/runit/runsvdir/default/")
    T.contains(text, "ln -sfn /etc/sv/polkitd ")
    T.ok(not kept)
    text, kept = words({ dhcpcd = true, wpa_supplicant = true })
    T.ok(kept)
    T.ok(not text:find("NetworkManager", 1, true))
    T.ok(not text:find("dhcpcd", 1, true))
end)

S.test("chronyd sets the clock unless another service does", function()
    T.contains(table.concat(void.service_commands({}), "\n"), "test ! -d /etc/sv/chronyd || ln -sfn /etc/sv/chronyd ")
    for _, name in ipairs({ "ntpd", "openntpd", "isc-ntpd" }) do
        T.not_contains(table.concat(void.service_commands({ [name] = true }), "\n"), "chronyd")
    end
end)

S.test("the kernel hook waits for a menu and lists what is installed", function()
    T.with_tempdir(function(root)
        local function put(path, text)
            local file = assert(io.open(root .. "/" .. path, "wb"))
            assert(file:write(text))
            assert(file:close())
        end
        put("hook", void.hook)
        put("menu", '#!/bin/sh\necho "$#" >>"$(dirname "$0")/called"\n')
        assert(os.execute("chmod 755 '" .. root .. "/menu'"))
        local function run(arguments)
            return os.execute(("TAM_SETTINGS='%s/settings' TAM_CONF='%s/conf' TAM_MENU='%s/menu' sh '%s/hook' %s")
                :format(root, root, root, root, arguments))
        end
        T.ok(run("linux6.18 6.18.70_1"))
        T.ok(not io.open(root .. "/called"))
        put("settings", "name=void\n")
        T.ok(run("linux6.18 6.18.70_1"))
        local file = assert(io.open(root .. "/called"))
        -- No argument at all: the menu script looks for a kernel it is given.
        T.eq(file:read("a"), "0\n")
        file:close()
    end)
end)

return S
