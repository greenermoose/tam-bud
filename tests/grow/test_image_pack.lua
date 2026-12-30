local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local pack = require("tam_rootstock.pack")
local S = T.suite("Rootstock images")

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function text(path)
    local handle = assert(io.open(path, "rb"))
    local found = handle:read("a")
    handle:close()
    return found
end

local function fails(wanted, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. wanted)
    T.contains(tostring(reason), wanted)
end

local function image(folder)
    file(folder .. "/info", "rootstock=gentoo\nproduct=81f2818abcde\nkernel=6.18.68\n")
    for _, name in ipairs({ "root.tar.zst", "boot.tar", "BOOTX64.EFI" }) do file(folder .. "/" .. name, name) end
    assert(os.execute("cd '" .. folder .. "' && sha256sum " .. table.concat(pack.files, " ") .. " >SHA256SUMS"))
end

S.test("a whole image is read", function()
    T.with_tempdir(function(folder)
        image(folder)
        local info = pack.read_image(folder)
        T.eq(info.rootstock, "gentoo")
        T.eq(info.product, "81f2818abcde")
    end)
end)

S.test("a damaged, short or unlisted image is refused", function()
    T.with_tempdir(function(folder)
        image(folder)
        file(folder .. "/root.tar.zst", "changed")
        fails("damaged or changed", pack.read_image, folder)
        image(folder)
        assert(os.remove(folder .. "/boot.tar"))
        fails("boot.tar", pack.read_image, folder)
        image(folder)
        assert(os.execute("sed -i '/BOOTX64/d' '" .. folder .. "/SHA256SUMS'"))
        fails("does not list BOOTX64.EFI", pack.read_image, folder)
    end)
end)

S.test("one drive takes each rootstock once, all from one Tamlinux commit", function()
    T.with_tempdir(function(folder)
        local function one(name, rootstock, product)
            local at = folder .. "/" .. name
            file(at .. "/info", "rootstock=" .. rootstock .. "\nproduct=" .. product
                .. "\ninstalled_kib=1048576\nboot_kib=262144\n")
            for _, part in ipairs({ "root.tar.zst", "boot.tar", "BOOTX64.EFI" }) do file(at .. "/" .. part, part) end
            assert(os.execute("cd '" .. at .. "' && sha256sum " .. table.concat(pack.files, " ") .. " >SHA256SUMS"))
            return at
        end
        local gentoo, arch = one("g", "gentoo", "aaaa"), one("a", "arch", "aaaa")
        local images = pack.read_images({ gentoo, arch })
        T.eq(images[1].rootstock, "arch")
        T.eq(images[2].rootstock, "gentoo")
        T.eq(images[2].folder, gentoo)
        fails("two images hold arch", pack.read_images, { arch, one("a2", "arch", "aaaa") })
        fails("not aaaa", pack.read_images, { arch, one("v", "void", "bbbb") })
        fails("--image is missing", pack.read_images, nil)
        file(gentoo .. "/boot.tar", "changed")
        fails("damaged or changed", pack.read_images, { arch, gentoo })

        local plan = { swap = 1024 ^ 3, shared = 4 * 1024 ^ 3, boot = 4 * 1024 ^ 3 }
        pack.check_room(plan, images)
        plan.shared = 3 * 1024 ^ 3
        fails("the drive has 3.0 GiB", pack.check_room, plan, images)
        plan.shared, images[1].boot_kib = 4 * 1024 ^ 3, tostring(4 * 1024 ^ 2)
        fails("boot files need", pack.check_room, plan, images)
        images[1].boot_kib = nil
        fails("how large", pack.check_room, plan, images)
    end)
end)

S.test("the command line takes --image more than once", function()
    local pipe = assert(io.popen("TAM_STOCK=arch " .. (arg[-1] or "lua5.5")
        .. " grow/drive.lua image restore --image /nonexistent/a --image /nonexistent/b 2>&1"))
    local said = pipe:read("a")
    pipe:close()
    T.contains(said, "/nonexistent/a")
end)

S.test("a new drive's menu has a marked part for each system", function()
    local images = {
        { rootstock = "arch", stock = { title = "Arch Linux" } },
        { rootstock = "alpine", stock = { title = "Alpine Linux", cmdline = "rootfstype=btrfs" } },
    }
    local menu = pack.menu_config(images, "r-uuid", "forcedeth.msi=0")
    T.contains(menu, "timeout: 3\n\n# tam-bud kernels arch: start\n/Arch Linux\n")
    T.contains(menu, "rootflags=subvol=@arch ro noresume forcedeth.msi=0\n")
    T.contains(menu, "rootflags=subvol=@alpine ro noresume rootfstype=btrfs forcedeth.msi=0\n")
end)

S.test("build options are checked before anything is run", function()
    local good = { rootstock = "gentoo", work = "/w", out = "/o", ref = "origin/dev", jobs = "1" }
    pack.check_build(good)
    for field, value in pairs({ rootstock = "arch", work = "w", out = "/o;rm", ref = "a b", jobs = "0" }) do
        local bad = {}
        for key, item in pairs(good) do bad[key] = item end
        bad[field] = value
        fails("", pack.check_build, bad)
    end
    local command = pack.grow_command({ ref = "abc", git_base = "git://10.0.2.2", jobs = "1" }, "http://10.0.2.2:8093")
    T.contains(command, "TAM_SOURCE='http://10.0.2.2:8093' sh /opt/tam-bud/grow/start.sh grow --user tambuild --apply")
    T.contains(command, "--ref abc --git-base 'git://10.0.2.2' --jobs 1")
end)

S.test("a system that keeps its write settings does not stop a build", function()
    local command = require("tam_rootstock.tools").batch_writes:gsub("/proc/sys/vm", "/nonexistent")
    local pipe = assert(io.popen(command .. " 2>&1"))
    T.eq(pipe:read("a"), "The write settings stay as they are.\n")
    T.ok(pipe:close())
end)

S.test("an image holds no identity or cache", function()
    for _, path in ipairs({ "ssh_host_", "/etc/machine-id", "/root/.ssh", "seedrng", "distfiles",
        "system-connections" }) do
        T.contains(pack.scrub, path)
    end
end)

S.test("each system mounts its own subvolume and kernel folder", function()
    local fstab = pack.fstab({ root = "r-uuid", boot = "B-UUID" }, "gentoo", "extra line\n")
    T.contains(fstab, "UUID=r-uuid / btrfs noatime,subvol=@gentoo 0 0\n")
    T.contains(fstab, "/efi/gentoo /boot none bind 0 0\n")
    T.contains(fstab, "/swap/swapfile none swap sw 0 0\nextra line\n")
    local entry = pack.menu_entry("gentoo", "Gentoo Linux", "r-uuid", "forcedeth.msi=0")
    T.contains(entry, "cmdline: root=UUID=r-uuid rootflags=subvol=@gentoo ro noresume forcedeth.msi=0\n")
end)

-- The menu script on a drive holding several systems.
S.test("a system rewrites only its own part of a shared Limine menu", function()
    T.with_tempdir(function(root)
        local other = pack.menu_entry("void", "Void Linux", "r-uuid"):gsub("# tam%-bud kernels void: end",
            "/Void Linux\n    path: boot():/void/vmlinuz-1\n%0")
        file(root .. "/efi/limine.conf", "timeout: 3\n\n" .. other .. pack.menu_entry("gentoo", "Gentoo Linux", "r-uuid"))
        file(root .. "/settings", "name=gentoo\nconf=" .. root .. "/efi/limine.conf\n")
        file(root .. "/boot/vmlinuz-6.18.68", string.rep("\0", 514) .. "HdrS")
        file(root .. "/boot/initramfs-6.18.68.img", "x")
        file(root .. "/modules/6.18.68/x", "x")
        T.ok(os.execute(("TAM_SETTINGS='%s/settings' TAM_BOOT='%s/boot' TAM_MODULES='%s/modules'"
            .. " sh grow/limine-menu.sh >/dev/null"):format(root, root, root)))
        local after = text(root .. "/efi/limine.conf")
        T.contains(after, "path: boot():/gentoo/vmlinuz-6.18.68\n")
        T.contains(after, "module_path: boot():/gentoo/initramfs-6.18.68.img\n")
        T.contains(after, other)
    end)
end)

S.test("Gentoo leaves out the parts that would bring GTK or Qt", function()
    local use = require("tam_rootstock.gentoo").package_use
    for _, flag in ipairs({ "sys-auth/polkit -gtk", "media-libs/libpulse -gtk", "net-wireless/wpa_supplicant -gui",
        "app-text/poppler cairo -qt5 -qt6" }) do
        T.contains(use, flag)
    end
end)

S.test("Gentoo's isync can sign in with a token, also where it is installed", function()
    local gentoo = require("tam_rootstock.gentoo")
    local written, ran = {}, {}
    T.with_tempdir(function(root)
        file(root .. "/packaging/gentoo/profiles/repo_name", "tamlinux\n")
        gentoo.grow_packages({
            cultivar = root, source = { official = true }, run = function(command) ran[#ran + 1] = command end,
            write = function(path, content) written[path] = content end,
        })
    end)
    T.contains(written["/etc/portage/package.use/tamlinux"], "net-mail/isync sasl\n")
    -- --noreplace, which installs the other packages, would keep the old one.
    T.ok(ran[#ran]:match("%-%-oneshot %-%-newuse .*net%-mail/isync"), ran[#ran])
end)

S.test("a Gentoo image skips firmware Arch leaves out, and keeps AMD microcode", function()
    local gentoo = require("tam_rootstock.gentoo")
    local written = {}
    gentoo.image_settings({ target = "/t", run = function() end,
        write = function(path, body) written[path] = body end })
    T.eq(written["/etc/portage/package.env/tam-bud-image"], "sys-kernel/linux-firmware tam-bud-firmware\n")
    local mask = written["/etc/portage/env/tam-bud-firmware"]
    for _, path in ipairs({ "/usr/share/doc", "/lib/firmware/qcom", "/lib/firmware/ql2*_fw.bin", "/usr/lib/firmware/mellanox", "/lib/firmware/a300_pm4.fw" }) do
        T.contains(mask, path)
    end
    for _, name in ipairs({ "amd-ucode", "amdgpu", "intel", "i915", "nvidia", "brcm", "rtw89", "ath11k", "mediatek" }) do
        T.eq(mask:find("firmware/" .. name, 1, true), nil, name)
    end
end)

S.test("the new system is mounted out of sight of running services", function()
    local ran = {}
    require("tam_rootstock.prepare").mount("/mnt/new", "noatime,subvol=@void", "/dev/x2", function(command) ran[#ran + 1] = command end)
    T.eq(#ran, 1)
    T.eq(ran[1], "mkdir -p /mnt/new && mount -o noatime,subvol=@void /dev/x2 /mnt/new && mount --make-private /mnt/new")
    -- Both ways to a new drive use it, and nothing else mounts the root.
    for _, name in ipairs({ "pack", "prepare" }) do
        local source = assert(io.open("grow/lua/tam_rootstock/" .. name .. ".lua"))
        local text = source:read("a")
        source:close()
        T.contains(text, name == "pack" and "prepare.mount(target, " or "    M.mount(target, ")
        T.eq(text:find("mount -o noatime,subvol", 1, true), nil, name)
        T.eq(text:find("mount -o noatime,noinit_itable", 1, true), nil, name)
    end
end)

S.test("Gentoo's Noto keeps regular, bold and italic and skips other weights", function()
    local written = {}
    local gentoo = require("tam_rootstock.gentoo")
    T.with_tempdir(function(root)
        file(root .. "/packaging/gentoo/profiles/repo_name", "tamlinux\n")
        gentoo.grow_packages({
            cultivar = root, source = { official = true }, run = function() end,
            write = function(path, content) written[path] = content end,
        })
    end)
    T.eq(written["/etc/portage/package.env/tamlinux"], "media-fonts/noto tamlinux-noto\n")
    local masks = {}
    for mask in written["/etc/portage/env/tamlinux-noto"]:gmatch("/usr/share/fonts/noto/(%S-)\"?%s") do
        masks[#masks + 1] = "^" .. mask:gsub("%-", "%%-"):gsub("%*", ".*") .. "$"
    end
    T.eq(#masks, 8)
    local function skipped(name)
        for _, mask in ipairs(masks) do if name:match(mask) then return true end end
        return false
    end
    for _, name in ipairs({ "NotoSans-Regular.ttf", "NotoSans-BoldItalic.ttf", "NotoSansMono-Bold.ttf", "NotoSerif-Italic.ttf" }) do
        T.eq(skipped(name), false, name)
    end
    for _, name in ipairs({ "NotoSans-Light.ttf", "NotoSans-ExtraBoldItalic.ttf", "NotoSansThai-SemiCondensed.ttf", "NotoSerif-Medium.ttf" }) do
        T.eq(skipped(name), true, name)
    end
end)

return S
