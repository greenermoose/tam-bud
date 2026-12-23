local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local drive = require("tam_rootstock.drive")
local gentoo = require("tam_rootstock.gentoo")
local prepare = require("tam_rootstock.prepare")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local S = T.suite("Rootstock drive preparation")

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function fails(text, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. text)
    T.contains(tostring(reason), text)
end

-- One USB stick (sda, two partitions) and one NVMe drive (nvme0n1).
local function machine(root)
    local usb = root .. "/sys/devices/pci0/usb1/1-1/host0/block/sda"
    file(root .. "/sys/devices/pci0/usb1/1-1/serial", "STICK1\n")
    file(usb .. "/size", "60628992\n")
    file(usb .. "/ro", "0\n")
    file(usb .. "/dev", "8:0\n")
    file(usb .. "/device/model", "USB 2.0 FD      \n")
    for number = 1, 2 do
        file(("%s/sda%d/partition"):format(usb, number), number .. "\n")
        file(("%s/sda%d/dev"):format(usb, number), "8:" .. number .. "\n")
    end
    local nvme = root .. "/sys/devices/pci0/nvme/nvme0/nvme0n1"
    file(nvme .. "/size", "2000409264\n")
    file(nvme .. "/dev", "259:0\n")
    file(nvme .. "/device/serial", "  FAST9 \n")
    file(root .. "/sys/devices/virtual/block/loop0/size", "100\n")
    assert(os.execute(("mkdir -p %s/sys/block && ln -s %s %s/sys/block/sda && ln -s %s %s/sys/block/nvme0n1"
        .. " && ln -s ../devices/virtual/block/loop0 %s/sys/block/loop0"):format(root, usb, root, nvme, root, root)))
    file(root .. "/proc/self/mountinfo", "20 1 0:5 / /proc rw - proc proc rw\n")
    file(root .. "/proc/swaps", "Filename Type Size Used Priority\n")
end

local function stick(root)
    for _, item in ipairs(drive.list(root)) do if item.path == "/dev/sda" then return item end end
end

local wanted = { drive = "/dev/sda", size = "31042043904", serial = "STICK1" }

S.test("drives show size, model, serial and USB", function()
    T.with_tempdir(function(root)
        machine(root)
        local found = drive.list(root)
        T.eq(#found, 2)
        local item = stick(root)
        T.eq({ item.size, item.model, item.serial, item.usb, item.partitions, #item.uses },
            { 31042043904, "USB 2.0 FD", "STICK1", true, 2, 0 })
        T.eq(drive.select(found, wanted).path, "/dev/sda")
        for _, other in ipairs(found) do
            if other.path == "/dev/nvme0n1" then T.eq({ other.serial, other.usb }, { "FAST9", false }) end
        end
    end)
end)

S.test("a drive that does not match exactly is refused", function()
    T.with_tempdir(function(root)
        machine(root)
        local found = drive.list(root)
        fails("not 31042043905", drive.select, found, { drive = "/dev/sda", size = "31042043905", serial = "STICK1" })
        fails("not OTHER", drive.select, found, { drive = "/dev/sda", size = "31042043904", serial = "OTHER" })
        fails("--serial is missing", drive.select, found, { drive = "/dev/sda", size = "31042043904" })
        fails("no such drive", drive.select, found, { drive = "/dev/sda1", size = "1", serial = "STICK1" })
    end)
end)

S.test("a drive in use is refused", function()
    local cases = {
        { "/proc/self/mountinfo", "30 1 8:1 / /data rw shared:1 - vfat /dev/sda1 rw\n", "mounted at /data" },
        -- Btrfs reports a made-up device number; the source names the partition.
        { "/proc/self/mountinfo", "30 1 0:40 / /home rw - btrfs /dev/sda2 rw\n", "mounted at /home" },
        { "/proc/swaps", "Filename Type\n/dev/sda2 partition 1 0 -2\n", "sda2 is swap" },
        { "/sys/block/sda/sda2/holders/dm-0/x", "", "sda2 is used by dm-0" },
    }
    for _, case in ipairs(cases) do
        T.with_tempdir(function(root)
            machine(root)
            file(root .. case[1], case[2])
            fails(case[3], drive.select, drive.list(root), wanted)
        end)
    end
end)

S.test("partition names and layout", function()
    T.eq(drive.partition("/dev/sda", 3), "/dev/sda3")
    T.eq(drive.partition("/dev/nvme0n1", 3), "/dev/nvme0n1p3")
    T.contains(drive.layout({ path = "x", size = 31e9 }, 4096), "size=4096M, type=S")
    fails("too small", drive.layout, { path = "x", size = 4e9 }, 4096)
    fails("under half", drive.layout, { path = "x", size = 16e9 }, 12000)
end)

S.test("signed lists choose the plain stage3 and the newest tree", function()
    local function signed(body)
        return "junk 20990101T000000Z/stage3-amd64-openrc-20990101T000000Z.tar.xz 1\n"
            .. "-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA512\n\n" .. body
            .. "\n-----BEGIN PGP SIGNATURE-----\nx\n-----END PGP SIGNATURE-----\n"
    end
    T.eq(gentoo.stage3_path(signed("# ts\n20261220T170102Z/stage3-amd64-openrc-20261220T170102Z.tar.xz 278708540")),
        "releases/amd64/autobuilds/20261220T170102Z/stage3-amd64-openrc-20261220T170102Z.tar.xz")
    fails("no plain OpenRC stage3", gentoo.stage3_path,
        signed("20261220T170102Z/stage3-amd64-musl-openrc-20261220T170102Z.tar.xz 1"))
    fails("no signed text", source.signed_text, "plain text")
    local a, b = ("a"):rep(128), ("b"):rep(128)
    local list = gentoo.snapshots(signed(a .. "  gentoo-20261219.xz.sqfs\n" .. b .. "  gentoo-20261220.xz.sqfs\n"
        .. a .. "  gentoo-20261221.lzo.sqfs"))
    T.eq({ #list, list[1].name, list[1].sha512 }, { 2, "gentoo-20261220.xz.sqfs", b })
end)

S.test("the kernel package comes from the tree's manifest", function()
    local manifest = "DIST gentoo-kernel-6.18.6-1.amd64.gpkg.tar 5 BLAKE2B aa SHA512 11\n"
        .. "DIST gentoo-kernel-6.18.68-2.amd64.gpkg.tar 5 BLAKE2B bb SHA512 22\n"
        .. "DIST gentoo-kernel-6.18.68-2.arm64.gpkg.tar 5 BLAKE2B cc SHA512 33\n"
    local found = gentoo.kernel_package(manifest, "6.18.68")
    T.eq({ found.build, found.sha512, found.path }, { "2", "22",
        "pub/proj/dist-kernel/binpkg/amd64/6.18/gentoo-kernel-6.18.68-2.amd64.gpkg.tar" })
    fails("no prebuilt kernel", gentoo.kernel_package, manifest, "6.18.70")
end)

S.test("Limine starts a kernel that has its initramfs", function()
    local found = prepare.kernels({ "EFI", "initramfs-6.18.img", "vmlinuz-6.18", "vmlinuz-6.19" })
    T.eq(#found, 1)
    local text = prepare.limine_config("Gentoo Linux", found[1], "abcd", "forcedeth.msi=0")
    T.contains(text, "path: boot():/vmlinuz-6.18\n")
    T.contains(text, "module_path: boot():/initramfs-6.18.img\n")
    T.contains(text, "cmdline: root=UUID=abcd ro forcedeth.msi=0\n")
    T.contains(text, "forcedeth.msi=0 nomodeset\n")
end)

S.test("an empty kernel file is refused", function()
    T.with_tempdir(function(root)
        file(root .. "/empty", "")
        fails("not a Linux kernel", prepare.check_kernel, root .. "/empty")
        file(root .. "/good", ("\0"):rep(0x202) .. "HdrS")
        prepare.check_kernel(root .. "/good")
    end)
end)

S.test("names are checked", function()
    prepare.check_names({ hostname = "macpeggy", user = "fred" })
    fails("--hostname", prepare.check_names, { hostname = "a b", user = "fred" })
    fails("--user", prepare.check_names, { hostname = "a", user = "x;reboot" })
    fails("regular account", prepare.check_names, { hostname = "a", user = "root" })
end)

S.test("missing tools map to this system's packages", function()
    T.eq(tools.missing({ "sfdisk", "cc" }, function(name) return name == "cc" end), { "sfdisk" })
    T.eq(tools.plan("arch", { "sfdisk", "blkid", "cc" }), "pacman -S --noconfirm --needed util-linux gcc")
    T.eq(tools.plan("alpine", { "cc" }), "apk add build-base")
    local plan, reason = tools.plan("gentoo", { "cc" })
    T.eq(plan, nil)
    T.contains(reason, "cc is missing")
    T.contains(assert(io.popen("sh -c " .. drive.quote(tools.compiler_test))):read("a"), "compiler works")
end)

S.test("Portage does not flush the drive after every package", function()
    local text = assert(io.open("grow/lua/tam_rootstock/gentoo.lua")):read("a")
    T.eq(gentoo.environment, "FEATURES=-merge-sync ")
    -- Every emerge command starts with the settings from from().
    for line in text:gmatch("[^\n]+") do
        if line:find('"emerge ', 1, true) then
            T.ok(line:find("settings .. ", 1, true) or line:match("^%s+%.%. "), line)
        end
    end
    local pipe = assert(io.popen(gentoo.environment .. "sh -c 'echo $FEATURES'"))
    T.eq(pipe:read("l"), "-merge-sync")
    pipe:close()
    T.contains(assert(io.open("grow/lua/tam_rootstock/grow.lua")):read("a"), 'run("sync")')
end)

S.test("only a lone GeForce 9400M draws in software", function()
    local function login(cards, before)
        local found
        T.with_tempdir(function(root)
            assert(os.execute("mkdir -p " .. root .. "/sys/class/drm"))
            for index, card in ipairs(cards) do
                local device = ("%s/sys/class/drm/card%d/device"):format(root, index - 1)
                file(device .. "/vendor", card[1] .. "\n")
                file(device .. "/device", card[2] .. "\n")
            end
            file(root .. "/graphics.sh", (gentoo.graphics:gsub("/sys/class/drm", root .. "/sys/class/drm")))
            local pipe = assert(io.popen("env -i PATH=/usr/bin:/bin " .. (before or "") .. " sh -euc '. " .. root
                .. "/graphics.sh; echo ${MESA_LOADER_DRIVER_OVERRIDE:-} ${LIBGL_ALWAYS_SOFTWARE:-}"
                .. " ${GALLIUM_DRIVER:-} ${tam_old:-}${tam_card:-}'"))
            found = pipe:read("l")
            assert(pipe:close())
        end)
        return found
    end
    local old, new = { "0x10de", "0x0863" }, { "0x8086", "0x0166" }
    T.eq(login({ old }), "kms_swrast 1 llvmpipe")
    T.eq(login({ { "0x10de", "0x0861" } }), "kms_swrast 1 llvmpipe")
    T.eq(login({ old }, "GALLIUM_DRIVER=softpipe"), "kms_swrast 1 softpipe")
    T.eq(login({}), "")
    T.eq(login({ new }), "")
    T.eq(login({ old, new }), "")
    T.eq(login({ new, old }), "")
end)

S.test("the desktop user may set brightness and save networks", function()
    local ran, wrote = {}, {}
    gentoo.desktop_services({ user = "fred", run = function(c) ran[#ran + 1] = c end,
        write = function(path, text) wrote[path] = text end })
    T.contains(table.concat(ran, "\n"), "usermod -aG plugdev,video fred")
    T.eq(wrote[gentoo.graphics_file], gentoo.graphics)
end)

S.test("grow reads pins, and refuses a live system or a bad name", function()
    local grow = require("tam_rootstock.grow")
    local revision = ("a1"):rep(20)
    T.eq(grow.pin("libtam " .. ("b"):rep(40) .. "\ntam-moon " .. revision .. "\n", "tam-moon"), revision)
    fails("no revision for tam-moon", grow.pin, "tam-moon a1b2\n", "tam-moon")
    T.ok(grow.installed("/dev/sda3 / ext4 rw 0 0\n/dev/sda1 /boot vfat rw 0 0\n"))
    T.ok(not grow.installed("overlay / overlay rw 0 0\n"))
    T.ok(not grow.installed("rootfs / rootfs rw 0 0\ntmpfs / tmpfs rw 0 0\n"))
    grow.check({ user = "fred", ref = "origin/dev", jobs = "2" })
    fails("regular account", grow.check, { user = "root" })
    fails("regular account", grow.check, { user = "a;b" })
    fails("not a Git revision", grow.check, { user = "fred", ref = "--upload-pack=x" })
    fails("--jobs", grow.check, { user = "fred", jobs = "0" })
end)

return S
